#import "CS3Engine.h"

// JNI's headers of the OpenJDK the VM is built from (GPL-2.0 with the Classpath Exception).
#import "jni.h"
#include <stdlib.h>

// The Zero interpreter keeps Java frames on the native stack, and GCD workers get only
// 512 KB, so every JNI call runs on one of these 8 MB threads. Requests only pass through
// them (the engine answers later, see Reply), so a few are enough.
static const NSUInteger kJvmStackSize = 8 * 1024 * 1024;
static const NSUInteger kWorkerCount = 2;

static JavaVM *gVM;
static jclass gEntry;
static jmethodID gStart;
static jmethodID gSubmit;
static __weak CS3Engine *gEngine;

// Requests the engine has not answered yet, by token.
static NSMutableDictionary<NSNumber *, void (^)(NSString *)> *gPending;
static int64_t gNextToken;

#pragma mark - JNI helpers

// UTF-16 in and out: JNI's "UTF" calls use modified UTF-8, which mangles emoji.
static jstring JStringFrom(JNIEnv *env, NSString *string) {
  NSUInteger length = string.length;
  unichar *buffer = malloc(MAX(length, 1) * sizeof(unichar));
  [string getCharacters:buffer range:NSMakeRange(0, length)];
  jstring result = (*env)->NewString(env, buffer, (jsize)length);
  free(buffer);
  return result;
}

static NSString *NSStringFrom(JNIEnv *env, jstring string) {
  if (string == NULL) return nil;
  const jchar *chars = (*env)->GetStringChars(env, string, NULL);
  NSString *result = [NSString stringWithCharacters:chars length:(NSUInteger)(*env)->GetStringLength(env, string)];
  (*env)->ReleaseStringChars(env, string, chars);
  return result;
}

static NSString *PendingExceptionMessage(JNIEnv *env) {
  jthrowable thrown = (*env)->ExceptionOccurred(env);
  if (thrown == NULL) return nil;
  (*env)->ExceptionClear(env);
  jclass throwable = (*env)->FindClass(env, "java/lang/Throwable");
  jmethodID toString = (*env)->GetMethodID(env, throwable, "toString", "()Ljava/lang/String;");
  jstring text = (jstring)(*env)->CallObjectMethod(env, thrown, toString);
  NSString *message = NSStringFrom(env, text) ?: @"unknown Java exception";
  (*env)->ExceptionClear(env);
  // Worker threads stay attached for the life of the app, so their local references add up.
  if (text) (*env)->DeleteLocalRef(env, text);
  (*env)->DeleteLocalRef(env, throwable);
  (*env)->DeleteLocalRef(env, thrown);
  return message;
}

static NSString *ErrorResponse(NSString *type, NSString *message) {
  NSDictionary *body = @{@"id" : [NSNull null], @"error" : @{@"type" : type, @"message" : message ?: @""}};
  NSData *data = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

#pragma mark - Natives the engine calls

/// EmbeddedEntry.emit: an event from the engine, on one of its own threads.
static void JNICALL Emit(JNIEnv *env, jclass entry, jstring event) {
  NSString *message = NSStringFrom(env, event);
  if (message == nil) return;
  dispatch_async(dispatch_get_main_queue(), ^{
    CS3Engine *engine = gEngine;
    if (engine.onEvent) engine.onEvent(message);
  });
}

/// EmbeddedEntry.reply: the engine's answer to a submitted request, on one of its own threads.
static void JNICALL Reply(JNIEnv *env, jclass entry, jlong token, jstring response) {
  NSString *message = NSStringFrom(env, response);
  void (^completion)(NSString *) = nil;
  @synchronized(gPending) {
    completion = gPending[@(token)];
    [gPending removeObjectForKey:@(token)];
  }
  if (completion != nil) completion(message ?: ErrorResponse(@"JavaException", @"empty response"));
}

#pragma mark - VM start-up

static NSArray<NSString *> *EngineJars(NSString *engineDir) {
  NSMutableArray<NSString *> *jars = [NSMutableArray array];
  for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:engineDir error:nil]) {
    if ([name hasSuffix:@".jar"]) [jars addObject:[engineDir stringByAppendingPathComponent:name]];
  }
  return [jars sortedArrayUsingSelector:@selector(compare:)];
}

/// Creates the VM on the calling (big-stack) thread and starts the engine. Returns an error message or nil.
static NSString *StartVM(NSString *javaHome, NSString *engineDir, NSString *dataDir) {
  NSFileManager *files = [NSFileManager defaultManager];
  if (![files fileExistsAtPath:[javaHome stringByAppendingPathComponent:@"lib/modules"]]) {
    return [NSString stringWithFormat:@"no Java class library in %@", javaHome];
  }
  NSArray<NSString *> *jars = EngineJars(engineDir);
  if (jars.count == 0) return [NSString stringWithFormat:@"no engine jars in %@", engineDir];
  // The VM reads its Java home from here instead of next to its framework
  // (CS3Bridge's vm/patches/cs3-java-home.patch).
  setenv("CS3_JAVA_HOME", javaHome.fileSystemRepresentation, 1);

  NSArray<NSString *> *optionStrings = @[
    [@"-Djava.class.path=" stringByAppendingString:[jars componentsJoinedByString:@":"]],
    // java.logging and jdk.unsupported run from the boot class path, outside their modules.
    [NSString stringWithFormat:@"-Xbootclasspath/a:%@/extras/java.logging.jar:%@/extras/jdk.unsupported.jar",
                               javaHome, javaHome],
    @"--add-exports=java.base/jdk.internal.access=ALL-UNNAMED",
    @"--add-exports=java.base/jdk.internal.misc=ALL-UNNAMED",
    @"--add-exports=java.base/jdk.internal.loader=ALL-UNNAMED",
    @"--add-exports=java.base/jdk.internal.logger=ALL-UNNAMED",
    @"--add-exports=java.base/jdk.internal.reflect=ALL-UNNAMED",
    @"--add-exports=java.base/sun.util.logging=ALL-UNNAMED",
    [@"-Djava.io.tmpdir=" stringByAppendingString:NSTemporaryDirectory()],
    [@"-Duser.home=" stringByAppendingString:dataDir],
    @"-Dfile.encoding=UTF-8",
    @"-Djava.awt.headless=true",
    @"-XX:+UseSerialGC",
    // A collection gives back what the heap no longer needs (CS3Runtime releases memory
    // before playback).
    @"-XX:MinHeapFreeRatio=10",
    @"-XX:MaxHeapFreeRatio=30",
    @"-Xss8m",
    @"-Xms64m",
    @"-Xmx512m",
  ];
  JavaVMOption *options = calloc(optionStrings.count, sizeof(JavaVMOption));
  for (NSUInteger i = 0; i < optionStrings.count; i++) {
    options[i].optionString = strdup(optionStrings[i].UTF8String);
  }
  JavaVMInitArgs args = {JNI_VERSION_1_8, (jint)optionStrings.count, options, JNI_FALSE};
  JNIEnv *env = NULL;
  jint created = JNI_CreateJavaVM(&gVM, (void **)&env, &args);
  for (NSUInteger i = 0; i < optionStrings.count; i++) free(options[i].optionString);
  free(options);
  if (created != JNI_OK) {
    gVM = NULL;
    return [NSString stringWithFormat:@"JNI_CreateJavaVM failed (%d)", created];
  }

  jclass entry = (*env)->FindClass(env, "dev/akash/cs3engine/jvm/EmbeddedEntry");
  if (entry == NULL) return PendingExceptionMessage(env) ?: @"EmbeddedEntry not found";
  gEntry = (*env)->NewGlobalRef(env, entry);
  gStart = (*env)->GetStaticMethodID(env, gEntry, "start", "(Ljava/lang/String;Ljava/lang/String;)V");
  gSubmit = (*env)->GetStaticMethodID(env, gEntry, "submit", "(JLjava/lang/String;)V");
  JNINativeMethod natives[] = {
      {(char *)"emit", (char *)"(Ljava/lang/String;)V", (void *)Emit},
      {(char *)"reply", (char *)"(JLjava/lang/String;)V", (void *)Reply},
  };
  if ((*env)->RegisterNatives(env, gEntry, natives, 2) != JNI_OK) {
    return PendingExceptionMessage(env) ?: @"EmbeddedEntry's native methods could not be registered";
  }
  // "ios": to the engine, tvOS is the same platform (a JVM with stand-ins, the app's browser).
  (*env)->CallStaticVoidMethod(env, gEntry, gStart, JStringFrom(env, dataDir), JStringFrom(env, @"ios"));
  return PendingExceptionMessage(env);
}

static JNIEnv *AttachedEnv(void) {
  JNIEnv *jni = NULL;
  if ((*gVM)->GetEnv(gVM, (void **)&jni, JNI_VERSION_1_8) != JNI_OK) {
    (*gVM)->AttachCurrentThread(gVM, (void **)&jni, NULL);
  }
  return jni;
}

#pragma mark - Engine

@implementation CS3Engine {
  NSString *_javaHome;
  NSString *_engineDir;
  NSString *_dataDir;
  NSCondition *_condition;
  NSMutableArray<dispatch_block_t> *_queue;
  NSString *_startError;
  BOOL _started;
}

- (instancetype)initWithJavaHome:(NSString *)javaHome engineDir:(NSString *)engineDir dataDir:(NSString *)dataDir {
  if ((self = [super init])) {
    gEngine = self;
    gPending = [NSMutableDictionary dictionary];
    _javaHome = [javaHome copy];
    _engineDir = [engineDir copy];
    _dataDir = [dataDir copy];
    _condition = [[NSCondition alloc] init];
    _queue = [NSMutableArray array];
    for (NSUInteger i = 0; i < kWorkerCount; i++) {
      NSThread *thread = [[NSThread alloc] initWithTarget:self selector:@selector(runWorker) object:nil];
      thread.stackSize = kJvmStackSize;
      thread.name = [NSString stringWithFormat:@"cs3-jvm-%lu", (unsigned long)i];
      [thread start];
    }
  }
  return self;
}

- (void)runWorker {
  while (YES) {
    [_condition lock];
    while (_queue.count == 0) [_condition wait];
    dispatch_block_t job = _queue.firstObject;
    [_queue removeObjectAtIndex:0];
    [_condition unlock];
    job();
  }
}

- (void)enqueue:(dispatch_block_t)job {
  [_condition lock];
  [_queue addObject:job];
  [_condition signal];
  [_condition unlock];
}

- (void)send:(NSString *)request completion:(void (^)(NSString *))completion {
  void (^onMain)(NSString *) = ^(NSString *response) {
    dispatch_async(dispatch_get_main_queue(), ^{
      completion(response);
    });
  };
  __weak CS3Engine *weakSelf = self;
  [self enqueue:^{
    CS3Engine *strongSelf = weakSelf;
    NSString *error = [strongSelf ensureStarted];
    if (error != nil || gVM == NULL) {
      onMain(ErrorResponse(@"EngineStartError", error ?: @"the VM did not start"));
      return;
    }
    // Workers stay attached once they have run a job; the creating thread already is.
    JNIEnv *jni = AttachedEnv();
    int64_t token;
    @synchronized(gPending) {
      token = ++gNextToken;
      gPending[@(token)] = onMain;
    }
    jstring jRequest = JStringFrom(jni, request);
    (*jni)->CallStaticVoidMethod(jni, gEntry, gSubmit, (jlong)token, jRequest);
    (*jni)->DeleteLocalRef(jni, jRequest);
    NSString *exception = PendingExceptionMessage(jni);
    if (exception != nil) {
      @synchronized(gPending) {
        [gPending removeObjectForKey:@(token)];
      }
      onMain(ErrorResponse(@"JavaException", exception));
    }
  }];
}

- (void)collectGarbage {
  @synchronized(self) {
    if (!_started || _startError != nil) return;
  }
  [self enqueue:^{
    if (gVM == NULL) return;
    JNIEnv *jni = AttachedEnv();
    jclass system = (*jni)->FindClass(jni, "java/lang/System");
    if (system != NULL) {
      jmethodID gc = (*jni)->GetStaticMethodID(jni, system, "gc", "()V");
      if (gc != NULL) (*jni)->CallStaticVoidMethod(jni, system, gc);
      (*jni)->DeleteLocalRef(jni, system);
    }
    PendingExceptionMessage(jni);
  }];
}

- (BOOL)started {
  @synchronized(self) {
    return _started;
  }
}

- (NSString *)startError {
  @synchronized(self) {
    return _startError;
  }
}

/// The first job to arrive creates the VM on its own (big-stack) worker thread.
- (NSString *)ensureStarted {
  @synchronized(self) {
    if (!_started) {
      [[NSFileManager defaultManager] createDirectoryAtPath:_dataDir withIntermediateDirectories:YES attributes:nil error:nil];
      _startError = StartVM(_javaHome, _engineDir, _dataDir);
      _started = YES;
    }
    return _startError;
  }
}

@end
