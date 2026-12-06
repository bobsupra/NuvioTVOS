#import "CS3WebHost.h"

#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <os/proc.h>

#pragma mark - WebKit, as far as this file uses it

// tvOS's SDK has no WebKit headers; the system has WebKit. Its classes are looked up by name and
// reached through these declarations of the methods used, so nothing links against WebKit.

@protocol CS3WKWebView <NSObject>
- (instancetype)initWithFrame:(CGRect)frame configuration:(id)configuration;
- (id)configuration;
- (void)setNavigationDelegate:(nullable id)delegate;
- (void)setCustomUserAgent:(nullable NSString *)agent;
- (nullable id)loadRequest:(NSURLRequest *)request;
- (void)evaluateJavaScript:(NSString *)script
         completionHandler:(nullable void (^)(id _Nullable result, NSError *_Nullable error))handler;
- (void)stopLoading;
@end

@protocol CS3WKConfiguration <NSObject>
- (void)setWebsiteDataStore:(id)store;
- (id)userContentController;
- (id)preferences;
@optional
- (void)setMediaTypesRequiringUserActionForPlayback:(NSUInteger)types;
- (void)setAllowsInlineMediaPlayback:(BOOL)allows;
@end

@protocol CS3WKDataStore <NSObject>
/// A class method of WKWebsiteDataStore.
- (id)defaultDataStore;
- (id)httpCookieStore;
@end

@protocol CS3WKCookieStore <NSObject>
- (void)getAllCookies:(void (^)(NSArray<NSHTTPCookie *> *cookies))handler;
@end

@protocol CS3WKUserContentController <NSObject>
- (void)addUserScript:(id)script;
- (void)addScriptMessageHandler:(id)handler name:(NSString *)name;
- (void)removeScriptMessageHandlerForName:(NSString *)name;
@end

@protocol CS3WKUserScript <NSObject>
- (instancetype)initWithSource:(NSString *)source
                 injectionTime:(NSInteger)injectionTime
              forMainFrameOnly:(BOOL)forMainFrameOnly;
@end

@protocol CS3WKScriptMessage <NSObject>
- (id)body;
@end

@protocol CS3WKNavigationAction <NSObject>
- (NSURLRequest *)request;
@end

@protocol CS3WKPreferences <NSObject>
@optional
- (void)setInactiveSchedulingPolicy:(NSInteger)policy;
@end

static Class WK(NSString *name) { return NSClassFromString(name); }

/// A desktop Safari's agent, for sites whose check won't clear with WebKit's own tvOS agent.
static NSString *const kSafariAgent =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Safari/605.1.15";

/// Headers a page load doesn't take from the engine: the browser sends its own (SkyStream's rule).
static NSSet<NSString *> *OwnedByTheBrowser(void) {
  return [NSSet setWithArray:@[ @"user-agent", @"cookie", @"host", @"content-length" ]];
}

#pragma mark - Scripts

/// Reports what the page's scripts can see of its requests: Resource Timing entries, fetch and
/// XMLHttpRequest calls, and the sources of media and frames as they are set. WebKit tells the app
/// nothing of a page's requests; the navigation delegate sees frames only. After SkyStream's
/// challenge_browser capture script (GPL-3.0), with fetch and XHR added.
static NSString *const kCaptureScript = @"(function(){\n"
    "  if (window.__cs3Capture) return; window.__cs3Capture = true;\n"
    "  var seen = {};\n"
    "  function post(url, method){\n"
    "    try { if (!url) return; url = new URL(String(url), location.href).href; } catch (e) { return; }\n"
    "    if (!/^https?:/.test(url)) return;\n"
    "    var key = (method || '') + ' ' + url; if (seen[key]) return; seen[key] = true;\n"
    "    try { window.webkit.messageHandlers.cs3cap.postMessage({url: url, method: method || null}); } catch (e) {}\n"
    "  }\n"
    "  try { new PerformanceObserver(function(list){ list.getEntries().forEach(function(e){ post(e.name); }); })\n"
    "        .observe({type: 'resource', buffered: true}); } catch (e) {}\n"
    "  try { var f = window.fetch; if (f) window.fetch = function(input, init){\n"
    "    try { post(typeof input === 'string' ? input : (input && input.url),\n"
    "               (init && init.method) || (input && input.method) || 'GET'); } catch (e) {}\n"
    "    return f.apply(this, arguments); }; } catch (e) {}\n"
    "  try { var open = XMLHttpRequest.prototype.open; XMLHttpRequest.prototype.open = function(m, u){\n"
    "    try { post(u, m); } catch (e) {} return open.apply(this, arguments); }; } catch (e) {}\n"
    "  function scan(node){\n"
    "    if (!node || !node.querySelectorAll) return;\n"
    "    if (node.src) post(node.src);\n"
    "    node.querySelectorAll('video, audio, source, iframe').forEach(function(e){ post(e.src); });\n"
    "  }\n"
    "  new MutationObserver(function(changes){ changes.forEach(function(c){\n"
    "    if (c.type === 'attributes') post(c.target.src);\n"
    "    c.addedNodes && c.addedNodes.forEach(scan); }); })\n"
    "    .observe(document, {subtree: true, childList: true, attributes: true, attributeFilter: ['src']});\n"
    "  if (document.documentElement) scan(document.documentElement);\n"
    "})();";

/// Starts a player that waits for a click: CloudStream's WebViewResolver pages often hold their stream
/// until the player plays (JW Player, video.js, a bare video), and a hidden page gets no click. Three
/// tries after the document is ready, in every frame; each says what it did (a note for the log).
static NSString *const kNudgeScript = @"(function(){\n"
    "  if (window.__cs3Nudge) return; window.__cs3Nudge = true;\n"
    "  function note(text){ try { window.webkit.messageHandlers.cs3cap.postMessage({note: text}); } catch (e) {} }\n"
    "  function nudge(round){\n"
    "    var acted = [];\n"
    "    try { if (typeof window.jwplayer === 'function') { var p = window.jwplayer();\n"
    "      if (p && typeof p.play === 'function') { try { p.setMute(true); } catch (e) {} p.play(); acted.push('jwplayer'); } } } catch (e) {}\n"
    "    try { if (window.videojs && window.videojs.getPlayers) { var ps = window.videojs.getPlayers();\n"
    "      for (var k in ps) { if (ps[k]) { ps[k].muted(true); var r0 = ps[k].play(); if (r0 && r0.catch) r0.catch(function(){}); acted.push('videojs'); } } } } catch (e) {}\n"
    "    try { document.querySelectorAll('video').forEach(function(v){ v.muted = true; var r = v.play();\n"
    "      if (r && r.catch) r.catch(function(){}); acted.push('video'); }); } catch (e) {}\n"
    "    try { var b = document.querySelector('.jw-icon-display, .jw-display-icon-container, .vjs-big-play-button, .plyr__control--overlaid, '\n"
    "        + '.play-button, .playbutton, #play, #playbutton, [aria-label=\"Play\"], button[title=\"Play\"]');\n"
    "      if (b) { b.click(); acted.push('click ' + (b.id || String(b.className).split(' ')[0] || b.tagName)); } } catch (e) {}\n"
    "    var where = location.host + (window === window.top ? '' : ' (frame)');\n"
    "    note('nudge ' + round + ' ' + where + ': ' + (acted.length ? acted.join(', ') : 'no player') + ', title \"' + String(document.title).slice(0, 60) + '\"');\n"
    "  }\n"
    "  [1500, 4000, 8000].forEach(function(ms, i){ setTimeout(function(){ nudge(i + 1); }, ms); });\n"
    "})();";

/// Where a page stands when nothing it asked for was the request wanted: for the log.
static NSString *const kStateScript = @"JSON.stringify({title: String(document.title).slice(0, 80), href: location.href,\n"
    "  videos: document.querySelectorAll('video').length, frames: document.querySelectorAll('iframe').length,\n"
    "  text: (document.body ? document.body.innerText : '').replace(/\\s+/g, ' ').slice(0, 120)})";

/// What the page shows now: whether it's a bot check (Cloudflare's or DDoS-Guard's), and Turnstile,
/// whose box may want a click.
static NSString *const kGlanceScript = @"(function(){\n"
    "  var t = document.title || '', html = document.documentElement ? document.documentElement.innerHTML.slice(0, 300000) : '';\n"
    "  var check = /just a moment|checking your browser|attention required|un instant|einen moment|bir dakika|un momento|ddos-guard/i.test(t)\n"
    "    || typeof window._cf_chl_opt !== 'undefined' || html.indexOf('/cdn-cgi/challenge-platform/h/') >= 0\n"
    "    || !!document.querySelector('#challenge-form, #challenge-stage, #cf-challenge-running');\n"
    "  var box = !!document.querySelector(\"iframe[src*='challenges.cloudflare.com'], .cf-turnstile, #turnstile-wrapper\");\n"
    "  var blocked = /sorry, you have been blocked|access denied/i.test(t + ' ' + html.slice(0, 4000));\n"
    "  return JSON.stringify({ready: document.readyState, title: t.slice(0, 80), href: location.href, check: check, box: box, blocked: blocked});\n"
    "})()";

static NSString *JSONText(id _Nullable value) {
  if (value == nil || value == [NSNull null]) return @"null";
  NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingFragmentsAllowed error:nil];
  return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"null";
}

static NSDictionary *ParseJSON(id _Nullable text) {
  if (![text isKindOfClass:NSString.class]) return nil;
  id object = [NSJSONSerialization JSONObjectWithData:[(NSString *)text dataUsingEncoding:NSUTF8StringEncoding]
                                              options:0
                                                error:nil];
  return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static NSString *Seconds(NSDate *since) {
  return [NSString stringWithFormat:@"%.1f s", -since.timeIntervalSinceNow];
}

static NSString *Short(NSString *text, NSUInteger length) {
  return text.length <= length ? text : [[text substringToIndex:length] stringByAppendingString:@"…"];
}

static BOOL CookieMatchesHost(NSHTTPCookie *cookie, NSString *host) {
  NSString *domain = cookie.domain.lowercaseString;
  if ([domain hasPrefix:@"."]) domain = [domain substringFromIndex:1];
  host = host.lowercaseString;
  return [host isEqualToString:domain] || [host hasSuffix:[@"." stringByAppendingString:domain]];
}

/// The window the hidden pages live in, behind the app's own view: in a window and not hidden,
/// WebKit runs them as it runs a page someone looks at.
static UIWindow *HostWindow(void) {
  UIWindow *fallback = nil;
  for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
    if (![scene isKindOfClass:UIWindowScene.class]) continue;
    for (UIWindow *window in ((UIWindowScene *)scene).windows) {
      if (window.isKeyWindow) return window;
      if (fallback == nil) fallback = window;
    }
  }
  return fallback;
}

#pragma mark - Memory

NSInteger CS3MemoryUsedMB(void) {
  task_vm_info_data_t info;
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1;
  return (NSInteger)(info.phys_footprint / (1024 * 1024));
}

NSInteger CS3MemoryAvailableMB(void) {
  return (NSInteger)(os_proc_available_memory() / (1024 * 1024));
}

#pragma mark - A hidden page

@class CS3Page;

/// The page's script messages, without the content controller keeping the page alive.
@interface CS3WeakHandler : NSObject
@property(nonatomic, weak) CS3Page *page;
@end

@interface CS3Page : NSObject
/// Each request the page made (with capture on), as far as WebKit and the page's scripts show it.
@property(nonatomic, copy, nullable) void (^onCaptured)(NSString *url, NSString *_Nullable method);
/// The main frame finished loading (nil) or failed.
@property(nonatomic, copy, nullable) void (^onLoaded)(NSError *_Nullable error);
/// What the page's own scripts of ours report (the nudges).
@property(nonatomic, copy, nullable) void (^onNote)(NSString *note);
@property(nonatomic, readonly) BOOL loadedOnce;
- (instancetype)initCapturing:(BOOL)capture agent:(nullable NSString *)agent;
- (void)load:(NSString *)url headers:(NSDictionary<NSString *, NSString *> *)headers;
- (void)evaluate:(NSString *)script completion:(void (^)(id _Nullable result, NSString *_Nullable error))completion;
- (void)cookiesForHost:(NSString *)host completion:(void (^)(NSArray<NSHTTPCookie *> *cookies))completion;
- (void)close;
- (void)captured:(NSString *)url method:(nullable NSString *)method;
- (void)noted:(NSString *)note;
@end

@implementation CS3WeakHandler
- (void)userContentController:(id)controller didReceiveScriptMessage:(id<CS3WKScriptMessage>)message {
  NSDictionary *body = [message.body isKindOfClass:NSDictionary.class] ? message.body : nil;
  NSString *url = [body[@"url"] isKindOfClass:NSString.class] ? body[@"url"] : nil;
  NSString *method = [body[@"method"] isKindOfClass:NSString.class] ? body[@"method"] : nil;
  if (url) [self.page captured:url method:method];
  if ([body[@"note"] isKindOfClass:NSString.class]) [self.page noted:body[@"note"]];
}
@end

@implementation CS3Page {
  id<CS3WKWebView> _web;
  BOOL _capture;
  BOOL _closed;
}

- (instancetype)initCapturing:(BOOL)capture agent:(NSString *)agent {
  if ((self = [super init])) {
    _capture = capture;
    id<CS3WKConfiguration> configuration = [[WK(@"WKWebViewConfiguration") alloc] init];
    // The default store: a clearance one page earns serves the next.
    id<CS3WKDataStore> stores = (id<CS3WKDataStore>)WK(@"WKWebsiteDataStore");
    [configuration setWebsiteDataStore:[stores defaultDataStore]];
    if ([configuration respondsToSelector:@selector(setMediaTypesRequiringUserActionForPlayback:)]) {
      [configuration setMediaTypesRequiringUserActionForPlayback:0];
    }
    if ([configuration respondsToSelector:@selector(setAllowsInlineMediaPlayback:)]) {
      [configuration setAllowsInlineMediaPlayback:YES];
    }
    // WebKit slows down pages nobody sees; a hidden page is still working (none = 2).
    id<CS3WKPreferences> preferences = [configuration preferences];
    if ([preferences respondsToSelector:@selector(setInactiveSchedulingPolicy:)]) {
      [preferences setInactiveSchedulingPolicy:2];
    }
    if (capture) {
      id<CS3WKUserContentController> content = [configuration userContentController];
      // At document start (0), in every frame.
      id<CS3WKUserScript> script = [[WK(@"WKUserScript") alloc] initWithSource:kCaptureScript
                                                                 injectionTime:0
                                                              forMainFrameOnly:NO];
      [content addUserScript:script];
      // At document end (1), in every frame: the player may be in one.
      [content addUserScript:[[WK(@"WKUserScript") alloc] initWithSource:kNudgeScript injectionTime:1 forMainFrameOnly:NO]];
      CS3WeakHandler *handler = [CS3WeakHandler new];
      handler.page = self;
      [content addScriptMessageHandler:handler name:@"cs3cap"];
    }
    _web = [[WK(@"WKWebView") alloc] initWithFrame:CGRectMake(0, 0, 1280, 720) configuration:configuration];
    [_web setNavigationDelegate:self];
    if (agent) [_web setCustomUserAgent:agent];
    UIView *view = (UIView *)_web;
    view.userInteractionEnabled = NO;
    [HostWindow() insertSubview:view atIndex:0];
  }
  return self;
}

- (void)load:(NSString *)url headers:(NSDictionary<NSString *, NSString *> *)headers {
  NSURL *address = [NSURL URLWithString:url];
  if (address == nil) {
    if (self.onLoaded) self.onLoaded([NSError errorWithDomain:@"CS3" code:1 userInfo:@{NSLocalizedDescriptionKey : @"bad URL"}]);
    return;
  }
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:address];
  NSSet *owned = OwnedByTheBrowser();
  [headers enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
    if ([name isKindOfClass:NSString.class] && [value isKindOfClass:NSString.class] && ![owned containsObject:name.lowercaseString]) {
      [request setValue:value forHTTPHeaderField:name];
    }
  }];
  [_web loadRequest:request];
}

- (void)evaluate:(NSString *)script completion:(void (^)(id, NSString *))completion {
  if (_closed) {
    completion(nil, @"closed");
    return;
  }
  [_web evaluateJavaScript:script
         completionHandler:^(id result, NSError *error) {
           completion(result, error ? (error.userInfo[@"WKJavaScriptExceptionMessage"] ?: error.localizedDescription) : nil);
         }];
}

- (void)cookiesForHost:(NSString *)host completion:(void (^)(NSArray<NSHTTPCookie *> *))completion {
  id<CS3WKDataStore> stores = (id<CS3WKDataStore>)WK(@"WKWebsiteDataStore");
  id<CS3WKCookieStore> store = [[stores defaultDataStore] httpCookieStore];
  [store getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
    NSMutableArray *mine = [NSMutableArray array];
    for (NSHTTPCookie *cookie in cookies) {
      if (CookieMatchesHost(cookie, host)) [mine addObject:cookie];
    }
    completion(mine);
  }];
}

- (void)captured:(NSString *)url method:(NSString *)method {
  if (!_closed && _capture && self.onCaptured) self.onCaptured(url, method);
}

- (void)noted:(NSString *)note {
  if (!_closed && self.onNote) self.onNote(note);
}

- (void)close {
  if (_closed) return;
  _closed = YES;
  self.onCaptured = nil;
  self.onLoaded = nil;
  self.onNote = nil;
  [_web stopLoading];
  [_web setNavigationDelegate:nil];
  if (_capture) {
    id<CS3WKConfiguration> configuration = [_web configuration];
    [(id<CS3WKUserContentController>)[configuration userContentController] removeScriptMessageHandlerForName:@"cs3cap"];
  }
  [(UIView *)_web removeFromSuperview];
}

#pragma mark WKNavigationDelegate

- (void)webView:(id)webView
    decidePolicyForNavigationAction:(id<CS3WKNavigationAction>)action
                    decisionHandler:(void (^)(NSInteger policy))decisionHandler {
  NSURLRequest *request = action.request;
  if (request.URL.absoluteString.length > 0) [self captured:request.URL.absoluteString method:request.HTTPMethod];
  decisionHandler(1);  // WKNavigationActionPolicyAllow
}

- (void)webView:(id)webView didFinishNavigation:(id)navigation {
  _loadedOnce = YES;
  if (self.onLoaded) self.onLoaded(nil);
}

- (void)webView:(id)webView didFailNavigation:(id)navigation withError:(NSError *)error {
  if (self.onLoaded) self.onLoaded(error);
}

- (void)webView:(id)webView didFailProvisionalNavigation:(id)navigation withError:(NSError *)error {
  if (self.onLoaded) self.onLoaded(error);
}

- (void)webViewWebContentProcessDidTerminate:(id)webView {
  if (self.onLoaded) {
    self.onLoaded([NSError errorWithDomain:@"CS3" code:2 userInfo:@{NSLocalizedDescriptionKey : @"the page's web process ended"}]);
  }
}

@end

#pragma mark - A bot check, cleared

/// What a clearance attempt ended with.
@interface CS3Clearance : NSObject
@property(nonatomic) BOOL cleared;
@property(nonatomic) BOOL checkSeen;
@property(nonatomic) BOOL boxSeen;
@property(nonatomic) BOOL blocked;
@property(nonatomic, copy) NSDictionary<NSString *, NSString *> *cookies;
@property(nonatomic, copy) NSString *userAgent;
@property(nonatomic, copy) NSString *why;
@end

@implementation CS3Clearance
@end

/// Loads a site in a hidden page and watches it: a check comes and goes (cleared, with a new
/// cf_clearance for Cloudflare's), or none comes (the site turned away plain clients only: the
/// browser's cookies and agent are what get through), or time runs out.
@interface CS3Solve : NSObject
- (instancetype)initWithURL:(NSString *)url agent:(nullable NSString *)agent limit:(NSTimeInterval)limit;
- (void)run:(void (^)(CS3Clearance *clearance))completion;
@end

@implementation CS3Solve {
  NSString *_url;
  NSString *_host;
  NSString *_agent;
  NSTimeInterval _limit;
  CS3Page *_page;
  NSDate *_start;
  NSString *_before;
  NSInteger _quiet;
  NSInteger _settled;
  BOOL _cloudflare;
  CS3Clearance *_result;
  void (^_completion)(CS3Clearance *);
}

- (instancetype)initWithURL:(NSString *)url agent:(NSString *)agent limit:(NSTimeInterval)limit {
  if ((self = [super init])) {
    _url = url;
    _host = [NSURL URLWithString:url].host ?: url;
    _agent = agent;
    _limit = limit;
    _result = [CS3Clearance new];
  }
  return self;
}

- (void)run:(void (^)(CS3Clearance *))completion {
  _completion = completion;
  _start = [NSDate date];
  _page = [[CS3Page alloc] initCapturing:NO agent:_agent];
  // The clearance held before: a check that clears leaves a new one.
  [_page cookiesForHost:_host
             completion:^(NSArray<NSHTTPCookie *> *cookies) {
               for (NSHTTPCookie *cookie in cookies) {
                 if ([cookie.name isEqualToString:@"cf_clearance"]) self->_before = cookie.value;
               }
               [self->_page load:self->_url headers:@{}];
               [self tickAfter:1.0];
             }];
}

- (void)tickAfter:(NSTimeInterval)delay {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [self tick];
  });
}

- (void)tick {
  if (_completion == nil) return;
  if (-_start.timeIntervalSinceNow > _limit) {
    _result.why = _result.blocked ? @"a block page" : _result.boxSeen ? @"the check wants a click" : _result.checkSeen ? @"still checking" : @"the page didn't settle";
    [self finish];
    return;
  }
  [_page evaluate:kGlanceScript
       completion:^(id value, NSString *error) {
         NSDictionary *glance = ParseJSON(value);
         if (glance == nil) {  // between documents
           [self tickAfter:0.5];
           return;
         }
         if ([glance[@"blocked"] boolValue]) self->_result.blocked = YES;
         if ([glance[@"check"] boolValue]) {
           self->_result.checkSeen = YES;
           if ([glance[@"title"] rangeOfString:@"DDoS-Guard" options:NSCaseInsensitiveSearch].location == NSNotFound) {
             self->_cloudflare = YES;
           }
           if ([glance[@"box"] boolValue]) self->_result.boxSeen = YES;
           self->_settled = 0;
           [self tickAfter:0.5];
           return;
         }
         if ([glance[@"ready"] isEqual:@"loading"]) {
           [self tickAfter:0.5];
           return;
         }
         if (!self->_result.checkSeen) {
           if (++self->_quiet >= 3) {
             self->_result.cleared = YES;
             self->_result.why = @"no check in the browser";
             [self finish];
           } else {
             [self tickAfter:0.5];
           }
           return;
         }
         [self->_page cookiesForHost:self->_host
                          completion:^(NSArray<NSHTTPCookie *> *cookies) {
                            NSString *now = nil;
                            for (NSHTTPCookie *cookie in cookies) {
                              if ([cookie.name isEqualToString:@"cf_clearance"]) now = cookie.value;
                            }
                            BOOL fresh = !self->_cloudflare || (now != nil && ![now isEqualToString:self->_before ?: @""]);
                            // Two settled looks in a row: a check that loops comes back.
                            if (fresh && ++self->_settled >= 2) {
                              self->_result.cleared = YES;
                              self->_result.why = @"cleared";
                              [self finish];
                            } else {
                              [self tickAfter:0.5];
                            }
                          }];
       }];
}

- (void)finish {
  void (^completion)(CS3Clearance *) = _completion;
  _completion = nil;
  if (!_result.cleared) {
    [_page close];
    completion(_result);
    return;
  }
  [_page cookiesForHost:_host
             completion:^(NSArray<NSHTTPCookie *> *cookies) {
               NSMutableDictionary *values = [NSMutableDictionary dictionary];
               for (NSHTTPCookie *cookie in cookies) values[cookie.name] = cookie.value;
               self->_result.cookies = values;
               [self->_page evaluate:@"navigator.userAgent"
                          completion:^(id agent, NSString *error) {
                            self->_result.userAgent = [agent isKindOfClass:NSString.class] ? agent : (self->_agent ?: @"");
                            [self->_page close];
                            completion(self->_result);
                          }];
             }];
}

@end

#pragma mark - A request from inside a page

@interface CS3InPageFetch : NSObject
- (instancetype)initWithURL:(NSString *)url
                     origin:(NSString *)origin
                       init:(NSDictionary *)init
                      agent:(nullable NSString *)agent
                      token:(long long)token;
- (void)run:(void (^)(NSDictionary *_Nullable answer, NSString *why))completion;
@end

@implementation CS3InPageFetch {
  NSString *_origin;
  NSString *_agent;
  NSString *_runScript;
  NSString *_readScript;
  CS3Page *_page;
  NSDate *_start;
  void (^_completion)(NSDictionary *, NSString *);
}

- (instancetype)initWithURL:(NSString *)url origin:(NSString *)origin init:(NSDictionary *)init agent:(NSString *)agent token:(long long)token {
  if ((self = [super init])) {
    _origin = origin;
    _agent = agent;
    _runScript = [NSString stringWithFormat:
        @"(function(){ window.__cs3f = window.__cs3f || {}; var id = %lld; window.__cs3f[id] = null;\n"
         "fetch(%@, %@).then(function(r){ var h = {}; r.headers.forEach(function(v, k){ h[k] = v; });\n"
         "  return r.text().then(function(b){ window.__cs3f[id] = {status: r.status, url: r.url, headers: h, body: b}; }); })\n"
         ".catch(function(e){ window.__cs3f[id] = {error: String(e)}; }); return true; })()",
        token, JSONText(url), JSONText(init)];
    _readScript = [NSString stringWithFormat:@"JSON.stringify(window.__cs3f && window.__cs3f[%lld])", token];
  }
  return self;
}

- (void)run:(void (^)(NSDictionary *, NSString *))completion {
  _completion = completion;
  _start = [NSDate date];
  _page = [[CS3Page alloc] initCapturing:NO agent:_agent];
  [_page load:_origin headers:@{}];
  [self after:1.0 do:@selector(waitForPage)];
}

- (void)after:(NSTimeInterval)delay do:(SEL)step {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (self->_completion == nil) return;
    if (step == @selector(waitForPage)) [self waitForPage];
    else [self poll];
  });
}

/// The site's page, settled and past any check.
- (void)waitForPage {
  if (-_start.timeIntervalSinceNow > 25) {
    [self end:nil why:@"the site's page didn't load"];
    return;
  }
  [_page evaluate:kGlanceScript
       completion:^(id value, NSString *error) {
         NSDictionary *glance = ParseJSON(value);
         if (glance == nil || [glance[@"check"] boolValue] || [glance[@"ready"] isEqual:@"loading"]) {
           [self after:0.5 do:@selector(waitForPage)];
           return;
         }
         [self->_page evaluate:self->_runScript
                    completion:^(id started, NSString *runError) {
                      if (runError) [self end:nil why:Short(runError, 60)];
                      else [self after:0.3 do:@selector(poll)];
                    }];
       }];
}

- (void)poll {
  if (-_start.timeIntervalSinceNow > 45) {
    [self end:nil why:@"no answer in time"];
    return;
  }
  [_page evaluate:_readScript
       completion:^(id value, NSString *error) {
         NSDictionary *answer = ParseJSON(value);
         if (answer[@"error"]) [self end:nil why:Short([answer[@"error"] description], 60)];
         else if (answer[@"status"]) [self end:answer why:@""];
         else [self after:0.3 do:@selector(poll)];
       }];
}

- (void)end:(NSDictionary *)answer why:(NSString *)why {
  void (^completion)(NSDictionary *, NSString *) = _completion;
  if (completion == nil) return;
  _completion = nil;
  [_page close];
  completion(answer, why);
}

@end

#pragma mark - The host

@implementation CS3WebHost {
  CS3Engine *_engine;
  NSString *_loadError;
  BOOL _loaded;
  NSString *_webKitInfo;
  NSMutableArray<NSString *> *_report;
  /// The agent pages use: nil (WebKit's own) unless a check cleared only with Safari's.
  NSString *_agent;
  BOOL _agentSettled;
  /// Solves running, by host: the rids waiting for each.
  NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *_solving;
  /// When a host's check last failed: asked again soon after, the answer is the same.
  NSMutableDictionary<NSString *, NSDate *> *_failed;
  NSMutableSet *_running;
  int64_t _nextId;
}

- (instancetype)initWithEngine:(CS3Engine *)engine {
  if ((self = [super init])) {
    _engine = engine;
    _report = [NSMutableArray array];
    _solving = [NSMutableDictionary dictionary];
    _failed = [NSMutableDictionary dictionary];
    _running = [NSMutableSet set];
    _webKitInfo = @"not loaded";
  }
  return self;
}

- (NSString *)webKitInfo {
  return _webKitInfo;
}

- (void)note:(NSString *)line {
  [_report addObject:line];
  if (self.log) self.log([@"web: " stringByAppendingString:line]);
}

- (NSArray<NSString *> *)takeReport {
  NSArray *lines = [_report copy];
  [_report removeAllObjects];
  return lines;
}

- (NSString *)loadWebKit {
  if (_loaded) return nil;
  NSMutableArray<NSString *> *errors = [NSMutableArray array];
  NSString *from = nil;
  if (WK(@"WKWebView") != Nil) {
    from = @"already loaded";
  } else {
    for (NSString *path in @[ @"/System/Library/Frameworks/WebKit.framework/WebKit",
                               @"/System/Library/PrivateFrameworks/WebKit.framework/WebKit" ]) {
      void *handle = dlopen(path.UTF8String, RTLD_NOW | RTLD_GLOBAL);
      if (handle != NULL && WK(@"WKWebView") != Nil) {
        from = path;
        break;
      }
      const char *error = dlerror();
      [errors addObject:[NSString stringWithFormat:@"%@: %s", path, error ?: "no WKWebView"]];
    }
  }
  if (from == nil) {
    _loadError = [@"no WebKit: " stringByAppendingString:[errors componentsJoinedByString:@"; "]];
    _webKitInfo = _loadError;
    return _loadError;
  }
  NSBundle *bundle = [NSBundle bundleForClass:WK(@"WKWebView")];
  _webKitInfo = [NSString stringWithFormat:@"WebKit %@ (%@)",
                                           bundle.infoDictionary[@"CFBundleVersion"] ?: @"?", from];
  _loaded = YES;
  return nil;
}

#pragma mark Engine calls

- (void)engine:(NSString *)method params:(NSDictionary *)params completion:(void (^)(id result))completion {
  NSDictionary *request = @{@"id" : @(1000000 + ++_nextId), @"method" : method, @"params" : params};
  NSData *data = [NSJSONSerialization dataWithJSONObject:request options:0 error:nil];
  [_engine send:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
     completion:^(NSString *response) {
       if (completion == nil) return;
       NSDictionary *object = ParseJSON(response);
       completion(object[@"result"]);
     }];
}

- (void)reply:(NSNumber *)rid with:(NSDictionary *)fields {
  NSMutableDictionary *params = [fields mutableCopy];
  params[@"rid"] = rid;
  [self engine:@"webReply" params:params completion:nil];
}

#pragma mark Events

- (BOOL)handleEvent:(NSDictionary<NSString *, id> *)event {
  if (![event[@"event"] isEqual:@"webRequest"]) return NO;
  NSNumber *rid = event[@"rid"];
  NSString *op = [event[@"op"] isKindOfClass:NSString.class] ? event[@"op"] : @"solve";
  NSString *url = [event[@"url"] isKindOfClass:NSString.class] ? event[@"url"] : @"";
  NSString *host = [NSURL URLWithString:url].host ?: url;
  if (rid == nil) return YES;
  if (!_loaded && ![op isEqual:@"page"] && ![op isEqual:@"navigate"] && ![op isEqual:@"closePage"]) {
    [self note:[NSString stringWithFormat:@"%@ %@: no browser (%@)", op, host, _loadError ?: @"WebKit not loaded"]];
    [self reply:rid with:@{}];
    return YES;
  }
  if ([op isEqual:@"solve"]) {
    [self solve:rid url:url];
  } else if ([op isEqual:@"resolve"]) {
    [self resolve:rid event:event];
  } else if ([op isEqual:@"fetch"]) {
    [self fetch:rid event:event];
  } else if ([op isEqual:@"eval"]) {
    [self reply:rid with:@{}];
  } else {
    [self note:[NSString stringWithFormat:@"%@: an extension screen's page, not shown here", op]];
  }
  return YES;
}

#pragma mark solve

- (void)solve:(NSNumber *)rid url:(NSString *)url {
  NSString *host = [NSURL URLWithString:url].host ?: url;
  NSDate *failedAt = _failed[host];
  if (failedAt != nil && -failedAt.timeIntervalSinceNow < 120) {
    [self reply:rid with:@{}];
    return;
  }
  NSMutableArray *waiting = _solving[host];
  if (waiting != nil) {  // the same site's check, already being cleared: one answer for both
    [waiting addObject:rid];
    return;
  }
  _solving[host] = [NSMutableArray arrayWithObject:rid];
  NSDate *start = [NSDate date];
  if (self.log) self.log([NSString stringWithFormat:@"web: solve %@…", host]);
  NSString *first = _agent;
  [self clear:url
          agent:first
     completion:^(CS3Clearance *clearance) {
       if (clearance.cleared || self->_agentSettled || first != nil) {
         [self solved:host url:url clearance:clearance agent:first start:start];
         return;
       }
       // WebKit's own tvOS agent didn't get through: a desktop Safari's, once.
       [self clear:url
               agent:kSafariAgent
          completion:^(CS3Clearance *second) {
            [self solved:host url:url clearance:second agent:kSafariAgent start:start];
          }];
     }];
}

- (void)clear:(NSString *)url agent:(NSString *)agent completion:(void (^)(CS3Clearance *))completion {
  CS3Solve *solve = [[CS3Solve alloc] initWithURL:url agent:agent limit:25];
  [_running addObject:solve];
  [solve run:^(CS3Clearance *clearance) {
    [self->_running removeObject:solve];
    completion(clearance);
  }];
}

- (void)solved:(NSString *)host url:(NSString *)url clearance:(CS3Clearance *)clearance agent:(NSString *)agent start:(NSDate *)start {
  NSArray<NSNumber *> *rids = _solving[host] ?: @[];
  [_solving removeObjectForKey:host];
  NSString *agentName = agent == nil ? @"WebKit's agent" : @"Safari's agent";
  if (!clearance.cleared) {
    _failed[host] = [NSDate date];
    for (NSNumber *rid in rids) [self reply:rid with:@{}];
    [self note:[NSString stringWithFormat:@"solve %@: not cleared in %@ (%@)", host, Seconds(start), clearance.why]];
    return;
  }
  _agent = agent;
  _agentSettled = YES;
  for (NSNumber *rid in rids) {
    [self reply:rid with:@{@"cookies" : clearance.cookies ?: @{}, @"userAgent" : clearance.userAgent ?: @"", @"earned" : @YES}];
  }
  NSString *how = clearance.checkSeen ? @"check cleared" : @"no check in the browser";
  NSString *took = Seconds(start);
  // Whether a plain request (Apple's network stack, not the engine's Java one) gets through with it.
  NSURL *address = [NSURL URLWithString:url];
  if (address == nil) {
    [self note:[NSString stringWithFormat:@"solve %@: %@ in %@, %@", host, how, took, agentName]];
    return;
  }
  NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:address];
  request.HTTPShouldHandleCookies = NO;
  [request setValue:clearance.userAgent forHTTPHeaderField:@"User-Agent"];
  NSMutableArray *pairs = [NSMutableArray array];
  [clearance.cookies enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
    [pairs addObject:[NSString stringWithFormat:@"%@=%@", name, value]];
  }];
  [request setValue:[pairs componentsJoinedByString:@"; "] forHTTPHeaderField:@"Cookie"];
  request.timeoutInterval = 15;
  NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
  [[session dataTaskWithRequest:request
              completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
                NSString *plain = error ? Short(error.localizedDescription, 40)
                                        : [NSString stringWithFormat:@"%ld%@", (long)http.statusCode,
                                                                     [http valueForHTTPHeaderField:@"cf-mitigated"] ? @" (check again)" : @""];
                dispatch_async(dispatch_get_main_queue(), ^{
                  [self note:[NSString stringWithFormat:@"solve %@: %@ in %@, %@, %lu cookies; plain request with it: %@",
                                                        host, how, took, agentName,
                                                        (unsigned long)clearance.cookies.count, plain]];
                });
                [session finishTasksAndInvalidate];
              }] resume];
}

#pragma mark resolve

- (void)resolve:(NSNumber *)rid event:(NSDictionary *)event {
  NSString *url = event[@"url"];
  NSString *host = [NSURL URLWithString:url].host ?: url;
  NSDictionary *headers = [event[@"headers"] isKindOfClass:NSDictionary.class] ? event[@"headers"] : @{};
  NSString *script = [event[@"script"] isKindOfClass:NSString.class] ? event[@"script"] : nil;
  double timeoutMs = [event[@"timeoutMs"] isKindOfClass:NSNumber.class] ? [event[@"timeoutMs"] doubleValue] : 30000;
  NSDate *start = [NSDate date];
  if (self.log) self.log([NSString stringWithFormat:@"web: resolve %@…", host]);

  CS3Page *page = [[CS3Page alloc] initCapturing:YES agent:_agent];
  [_running addObject:page];
  NSMutableArray<NSArray *> *queue = [NSMutableArray array];
  __block BOOL busy = NO, done = NO, scripting = NO;
  __block NSInteger seen = 0, notes = 0;
  __block NSString *found = nil;
  __block NSString *state = nil;
  __weak CS3Page *weakPage = page;

  void (^finish)(void) = ^{
    if (done) return;
    done = YES;
    CS3Page *strongPage = weakPage;
    [strongPage close];
    if (strongPage) [self->_running removeObject:strongPage];
    [self reply:rid with:@{}];
    [self note:[NSString stringWithFormat:@"resolve %@: %@ in %@, %ld requests seen%@", host,
                                          found ? [@"found " stringByAppendingString:Short(found, 70)] : @"nothing matched",
                                          Seconds(start), (long)seen, state ? [@"; page " stringByAppendingString:state] : @""]];
  };
  __block void (^pump)(void);
  void (^pumpOnce)(void) = ^{
    if (busy || done || queue.count == 0) return;
    NSArray *next = queue.firstObject;
    [queue removeObjectAtIndex:0];
    busy = YES;
    NSMutableDictionary *params = [@{@"rid" : rid, @"url" : next[0]} mutableCopy];
    if (next.count > 1) params[@"method"] = next[1];
    [self engine:@"webCaptured"
          params:params
      completion:^(id result) {
        busy = NO;
        if ([result respondsToSelector:@selector(boolValue)] && [result boolValue]) {
          found = next[0];
          finish();
        } else if (pump) {
          pump();
        }
      }];
  };
  pump = pumpOnce;
  page.onCaptured = ^(NSString *captured, NSString *method) {
    if (done) return;
    seen++;
    // What the page asked for, for the log: whether the request the extension waits for came at all.
    if (seen <= 60 && self.log) {
      self.log([NSString stringWithFormat:@"web: resolve %@ saw %@%@", host, method ? [method stringByAppendingString:@" "] : @"",
                                         Short(captured, 200)]);
    }
    [queue addObject:method ? @[ captured, method ] : @[ captured ]];
    pumpOnce();
    if (script == nil || scripting) return;
    scripting = YES;
    [weakPage evaluate:script
            completion:^(id value, NSString *error) {
              scripting = NO;
              if (!done) [self engine:@"webScript" params:@{@"rid" : rid, @"result" : JSONText(value)} completion:nil];
            }];
  };
  page.onLoaded = ^(NSError *error) {
    if (error && !weakPage.loadedOnce && error.code != -999) {  // -999: a load cut short by the next
      if (self.log) self.log([NSString stringWithFormat:@"web: resolve %@: %@", host, error.localizedDescription]);
    }
  };
  page.onNote = ^(NSString *text) {
    if (++notes <= 12 && self.log) self.log([NSString stringWithFormat:@"web: resolve %@: %@", host, Short(text, 160)]);
  };
  [page load:url headers:headers];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeoutMs / 1000.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (done) {
      pump = nil;
      return;
    }
    // Nothing it asked for was the request wanted: where the page stands, for the log, then the end.
    __block BOOL ended = NO;
    void (^end)(void) = ^{
      if (ended) return;
      ended = YES;
      finish();
      pump = nil;
    };
    [weakPage evaluate:kStateScript
            completion:^(id value, NSString *error) {
              NSDictionary *seenState = ParseJSON(value);
              if (seenState) {
                state = [NSString stringWithFormat:@"\"%@\" (%@ videos, %@ frames) %@", seenState[@"title"], seenState[@"videos"],
                                                   seenState[@"frames"], Short([seenState[@"text"] description], 80)];
              }
              end();
            }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), end);
  });
}

#pragma mark fetch

/// A request from inside a page of [url]'s site: the page loads its origin first (clearing a check
/// if one shows), then runs fetch() there with the page's cookies and network stack.
- (void)fetchInPage:(NSString *)url
             method:(NSString *)method
            headers:(NSDictionary *)headers
               body:(nullable NSString *)body
         completion:(void (^)(NSDictionary *_Nullable answer, NSString *why))completion {
  NSURL *address = [NSURL URLWithString:url];
  if (address.host == nil) {
    completion(nil, @"bad URL");
    return;
  }
  NSString *origin = [NSString stringWithFormat:@"%@://%@%@/", address.scheme, address.host,
                                                address.port ? [NSString stringWithFormat:@":%@", address.port] : @""];
  NSMutableDictionary *sent = [NSMutableDictionary dictionary];
  NSString *referrer = nil;
  for (NSString *name in headers) {
    NSString *lower = name.lowercaseString;
    if ([lower isEqualToString:@"referer"]) {
      referrer = headers[name];
    } else if (![OwnedByTheBrowser() containsObject:lower] && ![lower isEqualToString:@"origin"]) {
      sent[name] = headers[name];
    }
  }
  NSMutableDictionary *init =
      [@{@"method" : method ?: @"GET", @"headers" : sent, @"credentials" : @"include", @"redirect" : @"follow"} mutableCopy];
  if (body.length > 0) init[@"body"] = body;
  if (referrer) init[@"referrer"] = referrer;
  CS3InPageFetch *fetch = [[CS3InPageFetch alloc] initWithURL:url origin:origin init:init agent:_agent token:++_nextId];
  [_running addObject:fetch];
  [fetch run:^(NSDictionary *answer, NSString *why) {
    [self->_running removeObject:fetch];
    completion(answer, why);
  }];
}

- (void)fetch:(NSNumber *)rid event:(NSDictionary *)event {
  NSString *url = event[@"url"];
  NSString *host = [NSURL URLWithString:url].host ?: url;
  NSDictionary *headers = [event[@"headers"] isKindOfClass:NSDictionary.class] ? event[@"headers"] : @{};
  NSString *body = [event[@"body"] isKindOfClass:NSString.class] ? event[@"body"] : nil;
  NSString *method = [event[@"method"] isKindOfClass:NSString.class] ? event[@"method"] : @"GET";
  NSDate *start = [NSDate date];
  [self fetchInPage:url
             method:method
            headers:headers
               body:body
         completion:^(NSDictionary *answer, NSString *why) {
           if (answer == nil) {
             [self reply:rid with:@{}];
             [self note:[NSString stringWithFormat:@"fetch %@: failed in %@ (%@)", host, Seconds(start), why]];
             return;
           }
           [self reply:rid
                  with:@{@"status" : answer[@"status"], @"url" : answer[@"url"] ?: url,
                         @"headers" : answer[@"headers"] ?: @{}, @"body" : answer[@"body"] ?: @""}];
           [self note:[NSString stringWithFormat:@"fetch %@: %@ in %@", host, answer[@"status"], Seconds(start)]];
         }];
}

#pragma mark Self-test

- (void)selfTest:(void (^)(NSArray<NSString *> *, BOOL))completion {
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  NSString *error = [self loadWebKit];
  if (error != nil) {
    completion(@[ [@"✗ " stringByAppendingString:error] ], NO);
    return;
  }
  [lines addObject:[@"✓ " stringByAppendingString:_webKitInfo]];

  CS3Page *page = [[CS3Page alloc] initCapturing:YES agent:nil];
  [_running addObject:page];
  NSMutableSet<NSString *> *captured = [NSMutableSet set];
  page.onCaptured = ^(NSString *url, NSString *method) {
    for (NSString *mark in @[ @"cs3-fetch", @"cs3-xhr", @"cs3-video", @"cs3-frame" ]) {
      if ([url containsString:mark]) [captured addObject:mark];
    }
  };
  NSDate *start = [NSDate date];
  __block BOOL loaded = NO;
  __block BOOL passed = YES;
  void (^finish)(void) = ^{
    [page close];
    [self->_running removeObject:page];
    completion(lines, passed);
  };

  void (^inPage)(void) = ^{
    NSDate *fetchStart = [NSDate date];
    [self fetchInPage:@"https://example.com/"
               method:@"GET"
              headers:@{}
                 body:nil
           completion:^(NSDictionary *answer, NSString *why) {
             BOOL ok = [answer[@"status"] integerValue] == 200;
             passed = passed && ok;
             [lines addObject:ok ? [NSString stringWithFormat:@"✓ request from inside a page: 200 in %@", Seconds(fetchStart)]
                                 : [NSString stringWithFormat:@"✗ request from inside a page: %@", answer[@"status"] ?: why]];
             finish();
           }];
  };

  void (^afterLoad)(void) = ^{
    [page evaluate:@"navigator.userAgent + ' | ' + navigator.platform"
        completion:^(id agent, NSString *jsError) {
          BOOL js = [agent isKindOfClass:NSString.class];
          passed = passed && js;
          [lines addObject:js ? [@"✓ JavaScript: " stringByAppendingString:Short(agent, 150)]
                              : [@"✗ JavaScript: " stringByAppendingString:jsError ?: @"no result"]];
          NSString *probe =
              @"document.cookie = 'cs3test=ok; path=/; max-age=600';"
               "fetch('/cs3-fetch').catch(function(){});"
               "var x = new XMLHttpRequest(); x.open('GET', '/cs3-xhr'); x.send();"
               "var v = document.createElement('video'); v.src = 'https://example.com/cs3-video.m3u8'; document.body.appendChild(v);"
               "var f = document.createElement('iframe'); f.src = 'https://example.com/cs3-frame'; document.body.appendChild(f);"
               "true";
          [page evaluate:probe
              completion:^(id done, NSString *probeError) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                  [page cookiesForHost:@"example.com"
                            completion:^(NSArray<NSHTTPCookie *> *cookies) {
                              BOOL cookie = NO;
                              for (NSHTTPCookie *c in cookies) cookie = cookie || [c.name isEqualToString:@"cs3test"];
                              [lines addObject:cookie ? @"✓ cookies: the page's cookie is in the browser's store"
                                                      : @"✗ cookies: the page's cookie isn't in the browser's store"];
                              passed = passed && cookie;
                              NSArray *marks = [[captured allObjects] sortedArrayUsingSelector:@selector(compare:)];
                              BOOL capture = [captured containsObject:@"cs3-fetch"] && [captured containsObject:@"cs3-video"];
                              passed = passed && capture;
                              [lines addObject:[NSString stringWithFormat:@"%@ request capture: %lu of 4 (%@)", capture ? @"✓" : @"✗",
                                                                          (unsigned long)marks.count,
                                                                          marks.count ? [marks componentsJoinedByString:@", "] : @"none"]];
                              inPage();
                            }];
                });
              }];
        }];
  };

  page.onLoaded = ^(NSError *loadError) {
    if (loaded) return;
    loaded = YES;
    if (loadError) {
      passed = NO;
      [lines addObject:[@"✗ page: " stringByAppendingString:loadError.localizedDescription]];
      finish();
      return;
    }
    [lines addObject:[NSString stringWithFormat:@"✓ page: example.com in %@", Seconds(start)]];
    afterLoad();
  };
  [page load:@"https://example.com/" headers:@{}];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    if (loaded) return;
    loaded = YES;
    passed = NO;
    [lines addObject:@"✗ page: example.com didn't load in 20 s"];
    finish();
  });
}

@end
