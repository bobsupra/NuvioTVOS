import assert from 'node:assert/strict';
import * as childProcessESM from 'node:child_process';
import { once } from 'node:events';
import { createInterface } from 'node:readline';
import test from 'node:test';
import util from 'node:util';
import { installChildProcessGuard } from '../../tvosApp/NuvioTV/AIOInstaller/child-process-guard.mjs';
import { installFfprobeBridge } from '../../tvosApp/NuvioTV/AIOInstaller/ffprobe-bridge.mjs';

test('guard stub handles AIOStreams spawn/readline/stdin pattern cleanly with ENOENT', async () => {
  const target = {};
  assert.equal(installChildProcessGuard(target, { sync: false }), true);
  assert.equal(installChildProcessGuard(target, { sync: false }), false);

  const child = target.spawn('impersonate', ['--flag'], {
    stdio: ['pipe', 'pipe', 'pipe', 'ipc'],
    windowsHide: true,
  });

  const stdoutLines = [];
  const stderrLines = [];
  const rlOut = createInterface({ input: child.stdout });
  const rlErr = createInterface({ input: child.stderr });
  const outClosed = once(rlOut, 'close');
  const errClosed = once(rlErr, 'close');
  rlOut.on('line', (line) => stdoutLines.push(line));
  rlErr.on('line', (line) => stderrLines.push(line));

  child.stdin.write('token\n');
  child.unref();
  child.channel?.unref();
  for (const stream of [child.stdin, child.stdout, child.stderr]) {
    stream?.unref?.();
  }
  assert.equal(child.kill(), false);

  const [error] = await once(child, 'error');
  assert.equal(error.code, 'ENOENT');
  assert.equal(error.path, 'impersonate');
  assert.deepEqual(error.spawnargs, ['impersonate', '--flag']);

  await Promise.all([outClosed, errClosed]);
  assert.deepEqual(stdoutLines, []);
  assert.deepEqual(stderrLines, []);
});

test('guard handles stdio ignore, execFile, exec, fork, and promisify', async () => {
  const target = {};
  installChildProcessGuard(target, { sync: false });

  const ignored = target.spawn('aiostreams-engine', ['serve'], { stdio: 'ignore' });
  assert.equal(ignored.stdin, null);
  assert.equal(ignored.stdout, null);
  assert.equal(ignored.stderr, null);
  const [ignoredErr] = await once(ignored, 'error');
  assert.equal(ignoredErr.code, 'ENOENT');

  await new Promise((resolve) => {
    target.execFile('ffprobe', ['-version'], { timeout: 1000 }, (error, stdout, stderr) => {
      assert.equal(error.code, 'ENOENT');
      assert.equal(stdout, '');
      assert.equal(stderr, '');
      resolve();
    });
  });

  await assert.rejects(
    util.promisify(target.execFile)('ffprobe', ['-version']),
    (error) => error.code === 'ENOENT' && error.stdout === '' && error.stderr === '',
  );

  await assert.rejects(
    util.promisify(target.exec)('echo hi'),
    (error) => error.code === 'ENOENT' && error.stdout === '' && error.stderr === '',
  );

  const forked = target.fork('/nonexistent.mjs', ['--arg']);
  const [forkErr] = await once(forked, 'error');
  assert.equal(forkErr.code, 'ENOENT');
});

test('syncBuiltinESMExports updates live ESM imports and composes with ffprobe-bridge', async () => {
  assert.equal(installChildProcessGuard(undefined, { sync: true }), true);
  assert.equal(childProcessESM.spawn.nuvioGuarded, true);
  assert.equal(childProcessESM.execFile.nuvioGuarded, true);
  assert.equal(childProcessESM.exec.nuvioGuarded, true);
  assert.equal(childProcessESM.fork.nuvioGuarded, true);

  const spawned = childProcessESM.spawn('impersonate', []);
  const [spawnErr] = await once(spawned, 'error');
  assert.equal(spawnErr.code, 'ENOENT');

  assert.equal(installFfprobeBridge('http://127.0.0.1:1/ffprobe'), true);
  await assert.rejects(
    util.promisify(childProcessESM.execFile)('ffprobe', ['-version']),
    (error) => error.code === 'ENOENT',
  );
});
