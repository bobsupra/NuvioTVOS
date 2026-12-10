// tvOS forbids child processes. NodeMobile's uv_spawn() returns -ENOSYS
// without initializing uv_process_t, and Node's ProcessWrap::Spawn marks the
// handle initialized anyway; closing it then hits uv_close's assert(0) in
// core.c:234 and aborts the app. Replace the async process launchers before
// AIOStreams loads so unavailable binaries (such as impersonate, ffprobe, or
// aiostreams-engine) fail cleanly with ENOENT in JavaScript.
import { EventEmitter } from 'node:events';
import { createRequire, syncBuiltinESMExports } from 'node:module';
import { Readable, Writable } from 'node:stream';
import util from 'node:util';

function makeSpawnError(syscall, file, spawnargs) {
  const target = String(file);
  return Object.assign(new Error(`${syscall} ${target} ENOENT`), {
    errno: -2,
    code: 'ENOENT',
    syscall: `${syscall} ${target}`,
    path: target,
    spawnargs,
  });
}

function makeStdin() {
  const stream = new Writable({
    write(_chunk, _encoding, callback) {
      callback();
    },
  });
  stream.unref = () => stream;
  stream.ref = () => stream;
  return stream;
}

function makeReadable() {
  const stream = new Readable({
    read() {
      this.push(null);
    },
  });
  stream.unref = () => stream;
  stream.ref = () => stream;
  return stream;
}

function stdioStreams(stdio) {
  if (stdio === 'ignore') return [null, null, null];
  const entries = Array.isArray(stdio) ? stdio : [];
  const disabled = (index) => entries[index] === 'ignore' || entries[index] === null;
  return [
    disabled(0) ? null : makeStdin(),
    disabled(1) ? null : makeReadable(),
    disabled(2) ? null : makeReadable(),
  ];
}

function parseSpawnArgs(args, options) {
  if (Array.isArray(args)) {
    return { args: args.map(String), options: options && typeof options === 'object' ? options : {} };
  }
  return { args: [], options: args && typeof args === 'object' ? args : {} };
}

function parseExecFileArgs(args, options, callback) {
  let argv = [];
  let opts = {};
  let cb = null;
  for (const value of [args, options, callback]) {
    if (Array.isArray(value)) argv = value.map(String);
    else if (typeof value === 'function') cb = value;
    else if (value && typeof value === 'object') opts = value;
  }
  return { args: argv, options: opts, callback: cb };
}

function parseExecArgs(options, callback) {
  let opts = {};
  let cb = null;
  for (const value of [options, callback]) {
    if (typeof value === 'function') cb = value;
    else if (value && typeof value === 'object') opts = value;
  }
  return { options: opts, callback: cb };
}

function createGuardedChild(syscall, file, args, options, callback) {
  const spawnargs = [String(file), ...args];
  const error = makeSpawnError(syscall, file, spawnargs);
  const [stdin, stdout, stderr] = stdioStreams(options.stdio);

  const child = new EventEmitter();
  child.pid = undefined;
  child.killed = false;
  child.exitCode = null;
  child.signalCode = null;
  child.spawnfile = String(file);
  child.spawnargs = spawnargs;
  child.stdin = stdin;
  child.stdout = stdout;
  child.stderr = stderr;
  child.stdio = [stdin, stdout, stderr];
  child.channel = undefined;
  child.connected = false;
  child.kill = () => false;
  child.unref = () => child;
  child.ref = () => child;
  child.disconnect = () => {};
  child.send = (_message, handleOrOptions, optionsOrCallback, maybeCallback) => {
    const cb = [handleOrOptions, optionsOrCallback, maybeCallback].find((value) => typeof value === 'function');
    if (cb) process.nextTick(() => cb(error));
    return false;
  };

  process.nextTick(() => {
    if (stdin && !stdin.destroyed) stdin.end();
    if (stdout && !stdout.readableEnded && !stdout.destroyed) stdout.push(null);
    if (stderr && !stderr.readableEnded && !stderr.destroyed) stderr.push(null);
    if (callback) {
      callback(error, '', '');
      if (child.listenerCount('error') > 0) child.emit('error', error);
    } else {
      child.emit('error', error);
    }
    child.emit('close', -2, null);
  });

  return child;
}

function promisifyExec(fn, parseArgs) {
  return (target, first, second) => {
    const parsed = parseArgs(first, second);
    let child;
    const promise = new Promise((resolve, reject) => {
      const args = 'args' in parsed ? [target, parsed.args, parsed.options] : [target, parsed.options];
      child = fn(...args, (error, stdout, stderr) => {
        if (error) {
          error.stdout = stdout;
          error.stderr = stderr;
          reject(error);
        } else {
          resolve({ stdout, stderr });
        }
      });
    });
    promise.child = child;
    return promise;
  };
}

/**
 * Replaces async process-spawning APIs on `node:child_process` with ENOENT
 * stubs so callers never invoke tvOS's uninitialized uv_spawn() path.
 */
export function installChildProcessGuard(targetModule, { sync = true, log = () => {} } = {}) {
  const childProcess = targetModule || createRequire(import.meta.url)('node:child_process');
  if (childProcess.spawn?.nuvioGuarded) return false;

  const spawn = function spawn(file, args, options) {
    const parsed = parseSpawnArgs(args, options);
    return createGuardedChild('spawn', file, parsed.args, parsed.options, null);
  };
  spawn.nuvioGuarded = true;

  const execFile = function execFile(file, args, options, callback) {
    const parsed = parseExecFileArgs(args, options, callback);
    return createGuardedChild('spawn', file, parsed.args, parsed.options, parsed.callback);
  };
  execFile[util.promisify.custom] = promisifyExec(execFile, (args, options) => parseExecFileArgs(args, options, undefined));
  execFile.nuvioGuarded = true;

  const exec = function exec(command, options, callback) {
    const parsed = parseExecArgs(options, callback);
    return createGuardedChild('exec', command, [], parsed.options, parsed.callback);
  };
  exec[util.promisify.custom] = promisifyExec(exec, (options, callback) => parseExecArgs(options, callback));
  exec.nuvioGuarded = true;

  const fork = function fork(modulePath, args, options) {
    const parsed = parseSpawnArgs(args, options);
    return createGuardedChild('fork', modulePath, parsed.args, parsed.options, null);
  };
  fork.nuvioGuarded = true;

  childProcess.spawn = spawn;
  childProcess.execFile = execFile;
  childProcess.exec = exec;
  childProcess.fork = fork;
  if (sync) syncBuiltinESMExports();
  log('child_process guarded on tvOS (no subprocesses)');
  return true;
}
