#import <Foundation/Foundation.h>

#import "CS3Engine.h"

NS_ASSUME_NONNULL_BEGIN

/// The app's browser for the engine, on tvOS: WebKit's WKWebView, which tvOS has but its SDK
/// doesn't offer, loaded at run time.
///
/// It answers the engine's `webRequest` events as SkyStream's app does:
/// - `solve`: a bot check (Cloudflare's), cleared in a hidden page; the answer is the site's
///   cookies and the browser's User-Agent;
/// - `resolve`: CloudStream's WebViewResolver; a hidden page whose requests go back to the engine
///   (`webCaptured`) until it has the one it wants;
/// - `fetch`: a request sent from inside one of the site's pages.
/// Pages of extension screens (`page`, `navigate`, `closePage`, `eval`) aren't shown here.
@interface CS3WebHost : NSObject

- (instancetype)initWithEngine:(CS3Engine *)engine;

/// Loads WebKit. Nil when it's there, else why not.
- (nullable NSString *)loadWebKit;

/// Where WebKit came from and its version, once loaded.
@property(nonatomic, readonly) NSString *webKitInfo;

/// Answers one of the engine's events if it is a `webRequest`; returns whether it was.
- (BOOL)handleEvent:(NSDictionary<NSString *, id> *)event;

/// Runs the browser's own checks (a page, JavaScript, cookies, the request capture, an in-page
/// request); `completion` gets one line per check and whether all passed.
- (void)selfTest:(void (^)(NSArray<NSString *> *lines, BOOL passed))completion;

/// What the browser did for the engine since the last call, then starts counting again:
/// one short line per operation.
- (NSArray<NSString *> *)takeReport;

/// Lines for the app's log.
@property(nonatomic, copy, nullable) void (^log)(NSString *line);

@end

/// The app's memory: what it uses (phys_footprint) and what tvOS still lets it take, in MB.
NSInteger CS3MemoryUsedMB(void);
NSInteger CS3MemoryAvailableMB(void);

NS_ASSUME_NONNULL_END
