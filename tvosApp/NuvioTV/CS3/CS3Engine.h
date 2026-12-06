#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// SkyStream's CloudStream engine, running in the embedded OpenJDK Zero VM (CS3Bridge).
///
/// Adapted from SkyStream's packages/cs3_engine/ios/Classes/Cs3EnginePlugin.m (GPL-3.0),
/// without Flutter: the same VM start, the same worker threads and the same JSON protocol
/// (`{"id", "method", "params"}` in, `{"id", "result"}` or `{"id", "error"}` out).
///
/// A process gets one VM: it can't be stopped and started again.
@interface CS3Engine : NSObject

/// `javaHome` holds the Java class library (downloaded by Nuvio: the VM finds it through
/// CS3_JAVA_HOME); `engineDir` holds the engine's jars; `dataDir` is where the engine keeps
/// its data (converted plugins, plugin settings).
- (instancetype)initWithJavaHome:(NSString *)javaHome engineDir:(NSString *)engineDir dataDir:(NSString *)dataDir;

/// Sends one JSON request. The VM starts with the first one. `completion` gets the JSON
/// response on the main queue.
- (void)send:(NSString *)request completion:(void (^)(NSString *response))completion;

/// Lets the VM collect its garbage (System.gc()) and give back the heap it no longer
/// needs, when it runs.
- (void)collectGarbage;

/// Whether the VM was started (or a start failed).
@property(nonatomic, readonly) BOOL started;

/// Why the VM didn't start, when it didn't.
@property(nonatomic, readonly, nullable) NSString *startError;

/// The engine's events (JSON lines with an "event" key), on the main queue.
@property(nonatomic, copy, nullable) void (^onEvent)(NSString *event);

@end

NS_ASSUME_NONNULL_END
