import Darwin
import SwiftUI
import UIKit

// MARK: - WebKit

/// tvOS ships WebKit but publishes no headers for it, so apps cannot link it.
/// The add-on setup browser loads it at run time; when a tvOS release removes
/// or changes it, `isAvailable` is false and the entry point stays hidden.
enum AddonSetupWebKit {
    static let isAvailable: Bool = {
        if NSClassFromString("WKWebView") != nil { return true }
        let candidates = [
            "/System/Library/Frameworks/WebKit.framework/WebKit",
            "/System/Library/PrivateFrameworks/WebKit.framework/WebKit"
        ]
        for path in candidates where dlopen(path, RTLD_NOW | RTLD_GLOBAL) != nil {
            if NSClassFromString("WKWebView") != nil { return true }
        }
        return false
    }()

    static func makeWebView() -> UIView? {
        guard isAvailable, let type = NSClassFromString("WKWebView") as? NSObject.Type else { return nil }
        return type.init() as? UIView
    }
}

// MARK: - Install links

/// What an add-on configuration page hands over when you press Install.
enum AddonSetupInstallLink {
    /// The manifest URL behind a link the page opens: `stremio://…`, a plain
    /// `…/manifest.json`, or a Stremio Web install link
    /// (`https://web.stremio.com/#/addons?addon=<encoded manifest>`).
    static func manifestURL(from url: URL) -> String? {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "stremio" {
            return url.host?.isEmpty == false ? url.absoluteString : nil
        }
        guard scheme == "http" || scheme == "https" else { return nil }
        let host = url.host?.lowercased() ?? ""
        if ["web.stremio.com", "web.strem.io", "app.strem.io"].contains(host) {
            guard let fragment = url.fragment,
                  let query = fragment.split(separator: "?", maxSplits: 1).dropFirst().first,
                  let value = URLComponents(string: "?" + query)?
                    .queryItems?.first(where: { $0.name == "addon" })?.value,
                  let inner = URL(string: value) else { return nil }
            return manifestURL(from: inner)
        }
        return url.path.lowercased().hasSuffix("/manifest.json") ? url.absoluteString : nil
    }

    /// Text a page put on the clipboard ("Copy link"), when it is a manifest link.
    static func manifestURL(fromCopiedText text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed) else { return nil }
        return manifestURL(from: url)
    }

    /// Well-known add-ons by the one word a person types or says.
    static let shortcuts: [String: String] = [
        "torrentio": "https://torrentio.strem.fun/configure",
        "comet": "https://comet.elfhosted.com/configure",
        "mediafusion": "https://mediafusion.elfhosted.com/configure",
        "aiostreams": "https://aiostreams.elfhosted.com/stremio/configure"
    ]

    /// The page to open for a typed address, so as little as possible has to be
    /// typed with the remote: `https://` is added, a bare word is a known
    /// add-on (`torrentio`) or else gets `.com`, dictated "dot"/"slash" and
    /// spaces are turned back into an address, and a manifest link opens its
    /// add-on's configuration page.
    static func pageURL(forTypedAddress text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.contains(where: \.isWhitespace) {
            for (word, mark) in [
                (" dot ", "."), (" slash ", "/"), (" colon ", ":"),
                (" tečka ", "."), (" lomítko ", "/"), (" dvojtečka ", ":")
            ] {
                value = value.replacingOccurrences(of: word, with: mark, options: .caseInsensitive)
            }
            value.removeAll(where: \.isWhitespace)
        }
        guard !value.isEmpty else { return nil }
        if value.lowercased().hasPrefix("stremio://") {
            value = "https://" + value.dropFirst("stremio://".count)
        } else if !value.contains("://") {
            value = "https://" + value
        }
        guard let schemeEnd = value.range(of: "://") else { return nil }
        let scheme = value[..<schemeEnd.lowerBound].lowercased()
        let afterScheme = value[schemeEnd.upperBound...]
        let hostEnd = afterScheme.firstIndex(where: { "/?#".contains($0) }) ?? afterScheme.endIndex
        var host = afterScheme[..<hostEnd].lowercased()
        let rest = String(afterScheme[hostEnd...])
        guard !host.isEmpty else { return nil }
        if !host.contains("."), !host.contains(":"), host != "localhost" {
            if rest.isEmpty || rest == "/", let shortcut = shortcuts[host] { return URL(string: shortcut) }
            host += ".com"
        }
        // Services in the home network (ATVloadly, a NAS…) rarely have TLS.
        let finalScheme = scheme == "https" && isLocalNetworkHost(host) ? "http" : scheme
        value = finalScheme + "://" + host + rest
        if value.lowercased().hasSuffix("/manifest.json") {
            value = String(value.dropLast("manifest.json".count)) + "configure"
        }
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }
}

/// The app (.ipa) link last clicked in the setup browser. The TV cannot keep or
/// pick files, so the browser keeps the link instead: atvloadly's Install page
/// takes it in its Link field and downloads the app itself, on the computer.
enum AddonSetupAppLink {
    static let key = "nuvio.addonSetup.appLink"
    private static let extensions: Set<String> = ["ipa", "tipa"]

    /// An http(s) link to an .ipa or .tipa file, such as a GitHub release asset.
    static func isAppLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return extensions.contains(url.pathExtension.lowercased())
    }

    static func saved(in defaults: UserDefaults = .standard) -> URL? {
        defaults.string(forKey: key).flatMap(URL.init(string:))
    }

    static func save(_ url: URL, in defaults: UserDefaults = .standard) {
        defaults.set(url.absoluteString, forKey: key)
    }

    /// The file name shown for a link: its last path part, decoded.
    static func fileName(of url: URL) -> String {
        let name = url.lastPathComponent
        return name.removingPercentEncoding ?? name
    }
}

/// The addresses last typed in the setup browser, newest first, kept per
/// profile so its start page and address sheet offer them again.
enum AddonSetupRecentAddresses {
    static let key = "nuvio.addonSetup.recentAddresses"
    static let limit = 8

    static func list(in defaults: UserDefaults = ProfileSettings.current) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    static func remember(_ url: URL, in defaults: UserDefaults = ProfileSettings.current) {
        defaults.set(adding(url.absoluteString, to: list(in: defaults)), forKey: key)
    }

    static func clear(in defaults: UserDefaults = ProfileSettings.current) {
        defaults.removeObject(forKey: key)
    }

    static func adding(_ address: String, to list: [String]) -> [String] {
        Array(([address] + list.filter { $0.caseInsensitiveCompare(address) != .orderedSame }).prefix(limit))
    }

    /// The address without its scheme, shortened for a button.
    static func label(for address: String) -> String {
        var text = address
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if text.hasSuffix("/") { text.removeLast() }
        return text.count > 64 ? String(text.prefix(61)) + "…" : text
    }
}

extension AddonSetupInstallLink {
    /// An installed add-on's configuration page, which by Stremio's convention
    /// sits next to its manifest (`…/<config>/configure`) and opens with the
    /// current configuration filled in.
    static func configurePageURL(forManifest url: URL) -> URL? {
        let text = url.absoluteString
        guard text.lowercased().hasSuffix("/manifest.json"),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return URL(string: String(text.dropLast("manifest.json".count)) + "configure")
    }

    /// `localhost`, `*.local` and private or loopback IPv4 addresses (port allowed).
    static func isLocalNetworkHost(_ hostAndPort: String) -> Bool {
        let host = hostAndPort.split(separator: ":").first.map(String.init)?.lowercased() ?? ""
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, let second): return (16...31).contains(second)
        default: return false
        }
    }
}

/// Pages saved from the setup browser's menu (ATVloadly, a debrid site…),
/// shown first on its start page and in its address sheet. Kept per profile.
enum AddonSetupBookmarks {
    struct Bookmark: Codable, Equatable {
        var title: String
        var url: String
    }

    static let key = "nuvio.addonSetup.bookmarks"

    static func list(in defaults: UserDefaults = ProfileSettings.current) -> [Bookmark] {
        guard let data = defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([Bookmark].self, from: data) else { return [] }
        return list
    }

    static func contains(_ url: URL, in defaults: UserDefaults = ProfileSettings.current) -> Bool {
        list(in: defaults).contains { $0.url == url.absoluteString }
    }

    static func add(title: String, url: URL, in defaults: UserDefaults = ProfileSettings.current) {
        save(adding(Bookmark(title: title, url: url.absoluteString), to: list(in: defaults)), in: defaults)
    }

    static func remove(_ url: URL, in defaults: UserDefaults = ProfileSettings.current) {
        save(list(in: defaults).filter { $0.url != url.absoluteString }, in: defaults)
    }

    /// Adds at the end; the same page again only updates its title.
    static func adding(_ bookmark: Bookmark, to list: [Bookmark]) -> [Bookmark] {
        var list = list
        if let index = list.firstIndex(where: { $0.url == bookmark.url }) {
            list[index].title = bookmark.title
        } else {
            list.append(bookmark)
        }
        return list
    }

    private static func save(_ list: [Bookmark], in defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }
}

// MARK: - Web view delegate

/// WebKit ends the app when a dialog's completion is released uncalled or is
/// called twice. A dialog closed with the browser, or refused because another
/// sheet is up, drops its buttons: the page then gets `ifDropped`.
private final class AddonSetupDialogAnswer<Answer> {
    private let ifDropped: Answer
    private var completion: ((Answer) -> Void)?

    init(ifDropped: Answer, _ completion: @escaping (Answer) -> Void) {
        self.ifDropped = ifDropped
        self.completion = completion
    }

    deinit { completion?(ifDropped) }

    func give(_ answer: Answer) {
        completion?(answer)
        completion = nil
    }
}

/// Navigation and UI delegate for the run-time `WKWebView`. Its methods carry
/// the WebKit selectors; WebKit only checks `respondsToSelector:`.
final class AddonSetupWebDelegate: NSObject {
    var shouldLoad: (URL) -> Bool = { _ in true }
    var openInSameView: (URLRequest) -> Void = { _ in }
    var onStart: () -> Void = {}
    var onFinish: () -> Void = {}
    var onFail: (NSError) -> Void = { _ in }
    var onAlert: (String, @escaping () -> Void) -> Void = { _, done in done() }
    var onConfirm: (String, @escaping (Bool) -> Void) -> Void = { _, done in done(false) }

    private static let protocolsAdded: Void = {
        for name in ["WKNavigationDelegate", "WKUIDelegate"] {
            if let proto = objc_getProtocol(name) {
                class_addProtocol(AddonSetupWebDelegate.self, proto)
            }
        }
    }()

    override init() {
        _ = Self.protocolsAdded
        super.init()
    }

    @objc(webView:decidePolicyForNavigationAction:decisionHandler:)
    func webView(_ webView: NSObject, decidePolicyFor action: NSObject, decisionHandler: @escaping (Int) -> Void) {
        guard let url = (action.value(forKey: "request") as? URLRequest)?.url else {
            decisionHandler(1)
            return
        }
        // WKNavigationActionPolicyCancel = 0, WKNavigationActionPolicyAllow = 1
        decisionHandler(shouldLoad(url) ? 1 : 0)
    }

    @objc(webView:didStartProvisionalNavigation:)
    func webView(_ webView: NSObject, didStartProvisionalNavigation navigation: NSObject?) {
        onStart()
    }

    @objc(webView:didFinishNavigation:)
    func webView(_ webView: NSObject, didFinish navigation: NSObject?) {
        onFinish()
    }

    @objc(webView:didFailProvisionalNavigation:withError:)
    func webView(_ webView: NSObject, didFailProvisionalNavigation navigation: NSObject?, withError error: NSError) {
        onFail(error)
    }

    @objc(webView:didFailNavigation:withError:)
    func webView(_ webView: NSObject, didFail navigation: NSObject?, withError error: NSError) {
        onFail(error)
    }

    /// `target="_blank"` and `window.open`: one view, so load it here.
    @objc(webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:)
    func webView(_ webView: NSObject, createWith configuration: NSObject, for action: NSObject, windowFeatures: NSObject) -> NSObject? {
        if let request = action.value(forKey: "request") as? URLRequest {
            openInSameView(request)
        }
        return nil
    }

    @objc(webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(_ webView: NSObject, alert message: String, frame: NSObject, completionHandler: @escaping () -> Void) {
        let answer = AddonSetupDialogAnswer(ifDropped: (), completionHandler)
        onAlert(message) { answer.give(()) }
    }

    @objc(webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func webView(_ webView: NSObject, confirm message: String, frame: NSObject, completionHandler: @escaping (Bool) -> Void) {
        let answer = AddonSetupDialogAnswer(ifDropped: false, completionHandler)
        onConfirm(message) { answer.give($0) }
    }
}

// MARK: - Browser

/// Takes the focus so the remote's presses and touch surface reach the browser.
final class AddonSetupBrowserRootView: UIView {
    weak var controller: AddonSetupBrowserViewController?

    override var canBecomeFocused: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = presses.filter { controller?.pressBegan($0.type) != true }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = presses.filter { controller?.pressEnded($0.type) != true }
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = presses.filter { controller?.pressEnded($0.type) != true }
        if !unhandled.isEmpty { super.pressesCancelled(unhandled, with: event) }
    }
}

/// Opens the keyboard for a page's text field without stealing the focus.
final class AddonSetupKeyboardField: UITextField {
    override var canBecomeFocused: Bool { false }
}

/// A macOS-style arrow. Its layer's anchor point is the arrow's tip, so the
/// view's center is exactly the point a click lands on.
final class AddonSetupPointerView: UIView {
    private static let scale: CGFloat = 2.4
    private static let inset: CGFloat = 4
    /// The classic arrow outline, tip at the origin, in 1x points.
    private static let outline: [CGPoint] = [
        CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 16.5), CGPoint(x: 4, y: 12.6),
        CGPoint(x: 6.6, y: 18.6), CGPoint(x: 9, y: 17.6), CGPoint(x: 6.5, y: 11.7),
        CGPoint(x: 12, y: 11.7)
    ]

    private static func arrowPath(scale: CGFloat, inset: CGFloat) -> UIBezierPath {
        let points = outline.map { CGPoint(x: inset + $0.x * scale, y: inset + $0.y * scale) }
        let path = UIBezierPath()
        path.move(to: points[0])
        points.dropFirst().forEach { path.addLine(to: $0) }
        path.close()
        return path
    }

    /// The same arrow as a picture `height` points tall (the remote guide's POINT).
    static func image(height: CGFloat) -> UIImage {
        let inset: CGFloat = 2
        let scale = (height - inset * 2) / 18.6
        return UIGraphicsImageRenderer(size: CGSize(width: 12 * scale + inset * 2, height: height)).image { _ in
            let path = arrowPath(scale: scale, inset: inset)
            path.lineWidth = 2
            path.lineJoinStyle = .round
            UIColor.black.setFill()
            path.fill()
            UIColor.white.setStroke()
            path.stroke()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let scale = Self.scale, inset = Self.inset
        let shape = CAShapeLayer()
        shape.path = Self.arrowPath(scale: scale, inset: inset).cgPath
        shape.fillColor = UIColor.black.cgColor
        shape.strokeColor = UIColor.white.cgColor
        shape.lineWidth = 2.5
        shape.lineJoin = .round
        layer.addSublayer(shape)

        bounds = CGRect(x: 0, y: 0, width: 12 * scale + inset * 2, height: 18.6 * scale + inset * 2)
        layer.anchorPoint = CGPoint(x: inset / bounds.width, y: inset / bounds.height)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.55
        layer.shadowRadius = 5
        layer.shadowOffset = CGSize(width: 1, height: 3)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A cut-down browser for add-on configuration pages: a pointer moved with the
/// touch surface or the arrows, a click, the TV keyboard for text fields, and
/// Install links caught and handed to Nuvio instead of opened.
/// Watches key paths of an object known only at runtime (the WKWebView), so
/// the bar follows the page's address, title and history as they change.
final class AddonSetupKeyObserver: NSObject {
    private let object: NSObject
    private let keys: [String]
    private let onChange: () -> Void

    init(object: NSObject, keys: [String], onChange: @escaping () -> Void) {
        self.object = object
        self.keys = keys
        self.onChange = onChange
        super.init()
        for key in keys { object.addObserver(self, forKeyPath: key, options: [.new], context: nil) }
    }

    deinit {
        for key in keys { object.removeObserver(self, forKeyPath: key) }
    }

    override func observeValue(
        forKeyPath keyPath: String?, of object: Any?,
        change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
    ) {
        onChange()
    }
}

/// A control in the browser's top bar. The pointer clicks it; the remote's
/// focus never goes there.
class AddonSetupBarControl: UIView {
    var action: () -> Void = {}
    var isHovered = false { didSet { if oldValue != isHovered { updateLook() } } }
    var isEnabled = true { didSet { if oldValue != isEnabled { updateLook() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .button
        updateLook()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateLook() {
        backgroundColor = UIColor(white: 1, alpha: isHovered && isEnabled ? 0.28 : 0.09)
        alpha = isEnabled ? 1 : 0.4
    }
}

final class AddonSetupBarButton: AddonSetupBarControl {
    private let imageView = UIImageView()

    init(systemImage: String, label: String) {
        super.init(frame: .zero)
        imageView.contentMode = .center
        imageView.tintColor = .white
        imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        addSubview(imageView)
        setImage(systemImage)
        accessibilityLabel = label
    }

    func setImage(_ systemImage: String) {
        imageView.image = UIImage(systemName: systemImage)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        layer.cornerRadius = bounds.height / 2
    }
}

/// The address line: the open page's address, one click away from typing a new one.
final class AddonSetupAddressBar: AddonSetupBarControl {
    private let icon = UIImageView()
    private let label = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    var isLoading = false {
        didSet { isLoading ? spinner.startAnimating() : spinner.stopAnimating() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.contentMode = .center
        icon.tintColor = UIColor(white: 0.75, alpha: 1)
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        label.font = .systemFont(ofSize: 26, weight: .regular)
        label.lineBreakMode = .byTruncatingTail
        spinner.color = .white
        spinner.hidesWhenStopped = true
        [icon, label, spinner].forEach { addSubview($0) }
    }

    /// An empty `host` is the start page, which shows `placeholder` instead.
    func show(host: String, detail: String, secure: Bool, placeholder: String) {
        let text = NSMutableAttributedString()
        if host.isEmpty {
            icon.image = UIImage(systemName: "magnifyingglass")
            text.append(NSAttributedString(string: placeholder, attributes: [.foregroundColor: UIColor(white: 0.6, alpha: 1)]))
        } else {
            icon.image = UIImage(systemName: secure ? "lock.fill" : "globe")
            text.append(NSAttributedString(string: host, attributes: [
                .foregroundColor: UIColor.white,
                .font: UIFont.systemFont(ofSize: 26, weight: .semibold)
            ]))
            if !detail.isEmpty {
                text.append(NSAttributedString(string: "   " + detail, attributes: [.foregroundColor: UIColor(white: 0.62, alpha: 1)]))
            }
        }
        label.attributedText = text
        accessibilityLabel = text.string
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        icon.frame = CGRect(x: 18, y: 0, width: 34, height: bounds.height)
        spinner.frame = CGRect(x: bounds.width - 58, y: 0, width: 40, height: bounds.height)
        label.frame = CGRect(x: 62, y: 0, width: max(0, bounds.width - 62 - 64), height: bounds.height)
    }
}

/// An installed add-on whose manifest offers a configuration page: the start
/// page lists it so its settings can be changed.
struct AddonSetupConfigurableAddon: Equatable {
    let id: String
    let name: String
    let configurePage: URL
}

final class AddonSetupBrowserViewController: UIViewController, UITextFieldDelegate {
    var onInstall: (String) -> Void = { _ in }
    /// Installed add-ons with a configuration page, listed on the start page.
    var configurableAddons: [AddonSetupConfigurableAddon] = []
    /// Install on the page of an add-on picked from the start page: updates it.
    var onReconfigure: (_ addonID: String, _ manifestURL: String) -> Void = { _, _ in }
    private var pickedAddon: AddonSetupConfigurableAddon?
    var onClose: () -> Void = {}
    /// Opens straight into typing an address (the "Install via Browser" row).
    var asksForAddressOnOpen = false
    /// Opened from an installed add-on's gear: Install updates that add-on.
    var isReconfiguring = false
    /// Off for pages that are not add-ons (atvloadly): their links are left alone.
    var installsAddons = true
    private var pageObserver: AddonSetupKeyObserver?

    private let startURL: URL?
    private let rootView = AddonSetupBrowserRootView()
    private var webView: UIView?
    private let webDelegate = AddonSetupWebDelegate()
    private let bar = UIView()
    private let addressBar = AddonSetupAddressBar()
    private let backButton = AddonSetupBarButton(systemImage: "chevron.backward", label: L10n.string("action_back", fallback: "Back"))
    private let forwardButton = AddonSetupBarButton(systemImage: "chevron.forward", label: L10n.string("addon_setup_browser_forward", fallback: "Forward"))
    private let reloadButton = AddonSetupBarButton(systemImage: "arrow.clockwise", label: L10n.string("addon_setup_browser_reload", fallback: "Reload"))
    private let homeButton = AddonSetupBarButton(systemImage: "house", label: L10n.string("addon_setup_browser_start_page", fallback: "Start Page"))
    private let bookmarkButton = AddonSetupBarButton(systemImage: "star", label: L10n.string("addon_setup_browser_add_bookmark", fallback: "Add Bookmark"))
    private let bookmarksButton = AddonSetupBarButton(systemImage: "book", label: L10n.string("addon_setup_browser_bookmarks", fallback: "Bookmarks"))
    private let moreButton = AddonSetupBarButton(systemImage: "ellipsis", label: L10n.string("addon_setup_browser_more", fallback: "More"))
    private var barControls: [AddonSetupBarControl] {
        [backButton, forwardButton, reloadButton, homeButton, addressBar, bookmarkButton, bookmarksButton, moreButton]
    }
    private let cursor = AddonSetupPointerView()
    /// Where on the page the view is, at its right edge.
    private let scrollTrack = UIView()
    private let scrollThumb = UIView()
    private var scrollObservations: [NSKeyValueObservation] = []
    private var scrollActivity = 0
    private let toast = UILabel()
    /// What the remote's buttons do, always on screen at the left edge.
    private let remoteGuide = UIView()
    private var remoteGuideItems: [(icon: UIImageView, word: UILabel)] = []
    private let keyboardField = AddonSetupKeyboardField()

    private static let barHeight: CGFloat = 84
    /// A swipe that starts faster than this (touch-surface points a second,
    /// mostly up or down) scrolls the page instead of moving the pointer.
    private static let flickSpeed: CGFloat = 1800
    private static let flickScrollFactor: CGFloat = 2
    /// The pointer's tip in the root view, so it can reach the bar too.
    private var cursorPoint = CGPoint(x: 960, y: 420)
    private var cursorPlaced = false
    private var lastPanTranslation = CGPoint.zero
    private enum PanMode { case undecided, pointer, scroll }
    private var panMode = PanMode.undecided
    private var panStartCursor = CGPoint.zero
    private var momentum: CADisplayLink?
    private var momentumVelocity: CGFloat = 0
    private var arrowStreak = 0
    private var lastArrowAt = Date.distantPast
    private var arrowRepeat: Timer?
    private var heldArrow: UIPress.PressType?
    private var editingInputType = "text"
    private var keyboardIsForAddress = false
    private var didAskForAddress = false
    private var didInstall = false
    private var toastGeneration = 0

    init(startURL: URL?) {
        self.startURL = startURL
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        rootView.controller = self
        rootView.backgroundColor = .black
        view = rootView
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] { [rootView] }

    override func viewDidLoad() {
        super.viewDidLoad()

        if let webView = AddonSetupWebKit.makeWebView() {
            webView.isUserInteractionEnabled = false
            webView.backgroundColor = .black
            webView.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                forKey: "customUserAgent"
            )
            if let scrollView = webView.value(forKey: "scrollView") as? UIScrollView {
                // The bar and the overscan are handled here; safe-area insets on the
                // page's scroll view would shift the page against the pointer.
                scrollView.contentInsetAdjustmentBehavior = .never
                scrollView.contentInset = .zero
                scrollView.showsVerticalScrollIndicator = false
                scrollView.showsHorizontalScrollIndicator = false
                scrollObservations = [
                    scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.updateScrollIndicator(scrolling: true) }
                    },
                    scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                        MainActor.assumeIsolated { self?.updateScrollIndicator(scrolling: false) }
                    }
                ]
            }
            pageObserver = AddonSetupKeyObserver(
                object: webView, keys: ["URL", "title", "canGoBack", "canGoForward", "loading"]
            ) { [weak self] in
                MainActor.assumeIsolated { self?.pageStateChanged() }
            }
            webView.setValue(webDelegate, forKey: "navigationDelegate")
            webView.setValue(webDelegate, forKey: "UIDelegate")
            rootView.addSubview(webView)
            self.webView = webView
        }

        bar.backgroundColor = UIColor(white: 0.08, alpha: 1)
        backButton.action = { [weak self] in self?.goBack() }
        forwardButton.action = { [weak self] in self?.goForward() }
        reloadButton.action = { [weak self] in _ = self?.webView?.perform(NSSelectorFromString("reload")) }
        homeButton.action = { [weak self] in self?.goHome() }
        // For add-ons the keyboard opens at once. Opened for atvloadly, the
        // bookmarks come first: its page and the latest NuvioTV release.
        addressBar.action = { [weak self] in
            guard let self else { return }
            if self.installsAddons { self.typeAddress() } else { self.promptForAddress() }
        }
        bookmarkButton.action = { [weak self] in self?.toggleBookmark() }
        bookmarksButton.action = { [weak self] in self?.showBookmarks() }
        moreButton.action = { [weak self] in self?.showMenu() }
        barControls.forEach { bar.addSubview($0) }
        rootView.addSubview(bar)

        scrollTrack.backgroundColor = UIColor(white: 1, alpha: 0.1)
        scrollTrack.isUserInteractionEnabled = false
        scrollTrack.alpha = 0
        scrollThumb.backgroundColor = UIColor(white: 1, alpha: 0.45)
        scrollTrack.addSubview(scrollThumb)
        rootView.addSubview(scrollTrack)

        remoteGuide.backgroundColor = UIColor(white: 0, alpha: 0.5)
        remoteGuide.isUserInteractionEnabled = false
        remoteGuide.alpha = Self.remoteGuideAlpha
        for entry in Self.remoteGuideEntries() {
            let icon = UIImageView(image: entry.image)
            let word = UILabel()
            word.text = entry.word
            word.font = .systemFont(ofSize: 18, weight: .semibold)
            word.textColor = UIColor(white: 1, alpha: 0.9)
            word.sizeToFit()
            // Read from the bottom up, as on a book's spine.
            word.transform = CGAffineTransform(rotationAngle: -.pi / 2)
            remoteGuide.addSubview(icon)
            remoteGuide.addSubview(word)
            remoteGuideItems.append((icon, word))
        }
        remoteGuide.isHidden = webView == nil
        rootView.addSubview(remoteGuide)

        rootView.addSubview(cursor)

        toast.font = .systemFont(ofSize: 28, weight: .semibold)
        toast.textColor = .white
        toast.textAlignment = .center
        toast.numberOfLines = 3
        toast.backgroundColor = UIColor(white: 0.12, alpha: 0.95)
        toast.layer.cornerRadius = 18
        toast.layer.masksToBounds = true
        toast.alpha = 0
        rootView.addSubview(toast)

        keyboardField.delegate = self
        keyboardField.alpha = 0.01
        keyboardField.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        keyboardField.autocorrectionType = .no
        keyboardField.autocapitalizationType = .none
        rootView.addSubview(keyboardField)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        rootView.addGestureRecognizer(pan)

        wireDelegate()

        guard webView != nil else {
            addressBar.show(
                host: "", detail: "", secure: false,
                placeholder: L10n.string("addon_setup_browser_unavailable", fallback: "This tvOS has no web engine for apps.")
            )
            return
        }
        updateTitle()
        if let startURL {
            load(URLRequest(url: startURL))
        } else {
            loadStartPage()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = rootView.bounds
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.barHeight)
        let inset: CGFloat = 80, size: CGFloat = 60, gap: CGFloat = 14
        let top = (Self.barHeight - size) / 2
        var left = inset
        for button in [backButton, forwardButton, reloadButton, homeButton] {
            button.frame = CGRect(x: left, y: top, width: size, height: size)
            left += size + gap
        }
        var right = bounds.width - inset
        for button in [moreButton, bookmarksButton, bookmarkButton] {
            right -= size
            button.frame = CGRect(x: right, y: top, width: size, height: size)
            right -= gap
        }
        addressBar.frame = CGRect(x: left + 10, y: top, width: max(0, right - left - 20), height: size)
        webView?.frame = CGRect(x: 0, y: Self.barHeight, width: bounds.width, height: bounds.height - Self.barHeight)
        if !cursorPlaced, let webView {
            cursorPoint = CGPoint(x: webView.frame.midX, y: webView.frame.minY + webView.frame.height * 0.4)
            cursorPlaced = true
        }
        layoutRemoteGuide()
        placeCursor()
        updateScrollIndicator(scrolling: false)
        layoutToast()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if asksForAddressOnOpen, !didAskForAddress, webView != nil {
            didAskForAddress = true
            promptForAddress()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopArrowRepeat()
        stopMomentum()
        _ = webView?.perform(NSSelectorFromString("stopLoading"))
    }

    // MARK: Web view

    private func wireDelegate() {
        webDelegate.shouldLoad = { [weak self] url in self?.shouldLoad(url) ?? false }
        webDelegate.openInSameView = { [weak self] request in self?.load(request) }
        webDelegate.onStart = { [weak self] in
            self?.addressBar.isLoading = true
        }
        webDelegate.onFinish = { [weak self] in
            self?.addressBar.isLoading = false
            self?.updateTitle()
            self?.evaluate(Self.clipboardHookScript)
        }
        webDelegate.onFail = { [weak self] error in
            // NSURLErrorCancelled (-999) and WebKit's "frame load interrupted" (102)
            // come from links this browser cancels on purpose.
            self?.addressBar.isLoading = false
            if error.code == NSURLErrorCancelled || error.code == 102 { self?.updateTitle(); return }
            self?.updateTitle()
            self?.showToast(error.localizedDescription, duration: 4)
        }
        webDelegate.onAlert = { [weak self] message, done in
            guard let self else { done(); return }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L10n.string("action_ok", fallback: "OK"), style: .default) { _ in done() })
            self.present(alert, animated: true)
        }
        webDelegate.onConfirm = { [weak self] message, done in
            guard let self else { done(false); return }
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L10n.string("action_ok", fallback: "OK"), style: .default) { _ in done(true) })
            alert.addAction(UIAlertAction(title: L10n.string("action_cancel", fallback: "Cancel"), style: .cancel) { _ in done(false) })
            self.present(alert, animated: true)
        }
    }

    private func shouldLoad(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "nuvio-setup" {
            handleSetupLink(url)
            return false
        }
        if installsAddons, let manifest = AddonSetupInstallLink.manifestURL(from: url) {
            install(manifest)
            return false
        }
        if AddonSetupAppLink.isAppLink(url) {
            keepAppLink(url)
            return false
        }
        // Keep to web pages (and the start page); other apps' links go nowhere here.
        return ["http", "https", "about", "data", "blob"].contains(scheme)
    }

    private func handleSetupLink(_ url: URL) {
        switch url.host?.lowercased() {
        case "address":
            promptForAddress()
        case "configure" where installsAddons:
            // The start page names its add-ons by place in the list, so no
            // manifest address (and its keys) is written into the page.
            let index = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "n" })?.value.flatMap(Int.init)
            guard let index, configurableAddons.indices.contains(index) else { return }
            let addon = configurableAddons[index]
            pickedAddon = addon
            load(URLRequest(url: addon.configurePage))
        case "copy" where installsAddons:
            let text = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "text" })?.value ?? ""
            if let manifest = AddonSetupInstallLink.manifestURL(fromCopiedText: text) {
                install(manifest)
            } else {
                showToast(L10n.string(
                    "addon_setup_browser_copied_not_addon",
                    fallback: "The page copied text that is not an add-on link."
                ))
            }
        default:
            break
        }
    }

    /// An .ipa link was clicked: keep it for atvloadly's Link field instead of
    /// downloading a file the TV could not use.
    private func keepAppLink(_ url: URL) {
        AddonSetupAppLink.save(url)
        let sheet = UIAlertController(
            title: L10n.string("addon_setup_browser_app_link_saved", fallback: "App link saved"),
            message: AddonSetupAppLink.fileName(of: url) + "\n\n" + L10n.string(
                "addon_setup_browser_app_link_hint",
                fallback: "atvloadly downloads the app from this link itself. On its Install page pick Link, then click the address field: Nuvio offers this link there."
            ),
            preferredStyle: .alert
        )
        if let server = atvloadlyServer {
            sheet.addAction(UIAlertAction(title: L10n.string("atvloadly_open_web", fallback: "Open atvloadly"), style: .default) { [weak self] _ in
                self?.load(URLRequest(url: server))
            })
        }
        sheet.addAction(UIAlertAction(title: L10n.string("action_ok", fallback: "OK"), style: .cancel))
        present(sheet, animated: true)
    }

    /// The keyboard's prompt for a new address: add-on wording only where
    /// the browser installs add-ons (not when it was opened for atvloadly).
    private var addressPrompt: String {
        installsAddons
            ? L10n.string("addon_setup_browser_address_placeholder", fallback: "Add-on address, e.g. torrentio or comet.elfhosted.com")
            : L10n.string("addon_setup_browser_web_address_placeholder", fallback: "Web address, e.g. github.com/owner/app/releases")
    }

    /// The atvloadly server set in Settings → Sideload Updates, when it is on.
    private var atvloadlyServer: URL? {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: AtvloadlyService.enabledKey) else { return nil }
        return AtvloadlyClient.serverURL(from: defaults.string(forKey: AtvloadlyService.serverKey) ?? "")
    }

    private func install(_ manifestURL: String) {
        guard !didInstall else { return }
        didInstall = true
        let host = CinemetaCatalogRepository.normalizedManifestURL(from: manifestURL)?.host ?? manifestURL
        // Install on a picked add-on's own site updates it; anywhere else it adds a new one.
        let picked = pickedAddon.flatMap { $0.configurePage.host?.lowercased() == host.lowercased() ? $0 : nil }
        if let picked {
            onReconfigure(picked.id, manifestURL)
        } else {
            onInstall(manifestURL)
        }
        let done = isReconfiguring || picked != nil
            ? L10n.string("addon_setup_browser_updated", fallback: "Add-on settings saved")
            : L10n.string("addon_setup_browser_installed", fallback: "Add-on installed")
        showToast(done + "\n" + host, duration: 2)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            self?.onClose()
        }
    }

    private func load(_ request: URLRequest) {
        _ = webView?.perform(NSSelectorFromString("loadRequest:"), with: request as NSURLRequest)
    }

    /// Home is the add-on start page, or the page the browser opened on when
    /// it is not there for add-ons (atvloadly).
    private func goHome() {
        if !installsAddons, let startURL {
            load(URLRequest(url: startURL))
        } else {
            loadStartPage()
        }
    }

    private func loadStartPage() {
        pickedAddon = nil
        let html = Self.startPageHTML(
            bookmarks: Self.bookmarksWithAtvloadly(),
            recents: AddonSetupRecentAddresses.list(),
            addons: configurableAddons
        )
        _ = webView?.perform(NSSelectorFromString("loadHTMLString:baseURL:"), with: html as NSString, with: nil)
    }

    private var currentURL: URL? { webView?.value(forKey: "URL") as? URL }

    private var canGoBack: Bool { (webView?.value(forKey: "canGoBack") as? Bool) ?? false }
    private var canGoForward: Bool { (webView?.value(forKey: "canGoForward") as? Bool) ?? false }

    private func pageStateChanged() {
        addressBar.isLoading = (webView?.value(forKey: "loading") as? Bool) ?? false
        updateTitle()
    }

    /// The open page when it is a web page (not the start page).
    private var currentWebURL: URL? {
        guard let url = currentURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    /// The address line, and the bar buttons that depend on the open page.
    private func updateTitle() {
        let pageTitle = ((webView?.value(forKey: "title") as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let url = currentWebURL
        var host = url?.host ?? ""
        if let port = url?.port { host += ":\(port)" }
        addressBar.show(
            host: host,
            detail: pageTitle,
            secure: url?.scheme?.lowercased() == "https",
            placeholder: installsAddons
                ? L10n.string("addon_setup_browser_address_hint", fallback: "Type an address or an add-on's name")
                : L10n.string("addon_setup_browser_web_address_hint", fallback: "Type a web address")
        )
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
        bookmarkButton.isEnabled = url != nil
        let bookmarked = url.map { AddonSetupBookmarks.contains($0) } == true
        bookmarkButton.setImage(bookmarked ? "star.fill" : "star")
        bookmarkButton.accessibilityLabel = bookmarked
            ? L10n.string("addon_setup_browser_remove_bookmark", fallback: "Remove Bookmark")
            : L10n.string("addon_setup_browser_add_bookmark", fallback: "Add Bookmark")
    }

    private func evaluate(_ script: String, completion: ((Any?) -> Void)? = nil) {
        guard let webView else { return }
        let handler: @convention(block) (AnyObject?, NSError?) -> Void = { result, _ in
            completion?(result)
        }
        _ = webView.perform(
            NSSelectorFromString("evaluateJavaScript:completionHandler:"),
            with: script as NSString,
            with: unsafeBitCast(handler, to: AnyObject.self)
        )
    }

    // MARK: Pointer

    func pressBegan(_ type: UIPress.PressType) -> Bool {
        stopMomentum()
        switch type {
        case .select:
            click()
        case .upArrow, .downArrow, .leftArrow, .rightArrow:
            arrowStep(type)
            startArrowRepeat(type)
        case .playPause:
            showMenu()
        case .menu:
            onClose()
        default:
            return false
        }
        return true
    }

    func pressEnded(_ type: UIPress.PressType) -> Bool {
        switch type {
        case .upArrow, .downArrow, .leftArrow, .rightArrow:
            if heldArrow == type { stopArrowRepeat() }
            return true
        case .select, .playPause, .menu:
            return true
        default:
            return false
        }
    }

    private static func direction(of type: UIPress.PressType) -> CGPoint {
        switch type {
        case .upArrow: return CGPoint(x: 0, y: -1)
        case .downArrow: return CGPoint(x: 0, y: 1)
        case .leftArrow: return CGPoint(x: -1, y: 0)
        default: return CGPoint(x: 1, y: 0)
        }
    }

    private func arrowStep(_ type: UIPress.PressType) {
        let now = Date()
        arrowStreak = now.timeIntervalSince(lastArrowAt) < 0.35 ? arrowStreak + 1 : 0
        lastArrowAt = now
        let step = min(60 + CGFloat(arrowStreak) * 30, 220)
        let direction = Self.direction(of: type)
        moveCursor(by: CGPoint(x: direction.x * step, y: direction.y * step), edgeScrollBoost: 5)
    }

    private func startArrowRepeat(_ type: UIPress.PressType) {
        stopArrowRepeat()
        heldArrow = type
        let direction = Self.direction(of: type)
        arrowRepeat = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            guard let self, self.heldArrow == type else { return }
            self.arrowRepeat = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                self?.moveCursor(by: CGPoint(x: direction.x * 22, y: direction.y * 22), edgeScrollBoost: 2)
            }
        }
    }

    private func stopArrowRepeat() {
        arrowRepeat?.invalidate()
        arrowRepeat = nil
        heldArrow = nil
    }

    /// A swipe moves the pointer; one that starts fast and mostly up or down
    /// scrolls the page instead and keeps going a little after the finger lifts.
    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: rootView)
        switch gesture.state {
        case .began:
            stopMomentum()
            lastPanTranslation = .zero
            panMode = .undecided
            panStartCursor = cursorPoint
            fallthrough
        case .changed:
            let step = CGPoint(x: translation.x - lastPanTranslation.x, y: translation.y - lastPanTranslation.y)
            lastPanTranslation = translation
            if panMode == .undecided {
                let velocity = gesture.velocity(in: rootView)
                if abs(velocity.y) > Self.flickSpeed, abs(velocity.y) > abs(velocity.x) * 2 {
                    panMode = .scroll
                    cursorPoint = panStartCursor
                    placeCursor()
                    scrollPage(by: CGPoint(x: 0, y: translation.y * Self.flickScrollFactor))
                    return
                }
                if hypot(translation.x, translation.y) > 60 { panMode = .pointer }
            }
            if panMode == .scroll {
                scrollPage(by: CGPoint(x: 0, y: step.y * Self.flickScrollFactor))
            } else {
                moveCursor(by: CGPoint(x: step.x * 1.5, y: step.y * 1.5), edgeScrollBoost: 2)
            }
        case .ended:
            if panMode == .scroll {
                startMomentum(gesture.velocity(in: rootView).y * Self.flickScrollFactor)
            }
            lastPanTranslation = .zero
            panMode = .undecided
        default:
            lastPanTranslation = .zero
            panMode = .undecided
        }
    }

    private func startMomentum(_ velocity: CGFloat) {
        stopMomentum()
        guard abs(velocity) > 200 else { return }
        momentumVelocity = velocity
        let link = CADisplayLink(target: self, selector: #selector(momentumStep(_:)))
        link.add(to: .main, forMode: .common)
        momentum = link
    }

    @objc private func momentumStep(_ link: CADisplayLink) {
        let elapsed = CGFloat(min(max(link.targetTimestamp - link.timestamp, 1.0 / 120), 1.0 / 20))
        // About 95 % of the speed is gone after a second.
        momentumVelocity *= pow(0.05, elapsed)
        guard abs(momentumVelocity) > 60 else { stopMomentum(); return }
        scrollPage(by: CGPoint(x: 0, y: momentumVelocity * elapsed))
    }

    private func stopMomentum() {
        momentum?.invalidate()
        momentum = nil
    }

    /// Moves the pointer; pushing it past an edge of the page scrolls the page.
    private func moveCursor(by delta: CGPoint, edgeScrollBoost: CGFloat) {
        guard webView != nil else { return }
        let bounds = rootView.bounds
        let edge: CGFloat = 6
        var point = CGPoint(x: cursorPoint.x + delta.x, y: cursorPoint.y + delta.y)
        var overflow = CGPoint.zero
        if point.x < edge { overflow.x = point.x - edge; point.x = edge }
        if point.x > bounds.width - edge { overflow.x = point.x - (bounds.width - edge); point.x = bounds.width - edge }
        if point.y < edge { overflow.y = point.y - edge; point.y = edge }
        if point.y > bounds.height - edge { overflow.y = point.y - (bounds.height - edge); point.y = bounds.height - edge }
        cursorPoint = point
        placeCursor()
        if overflow != .zero {
            scrollPage(by: CGPoint(x: overflow.x * edgeScrollBoost, y: overflow.y * edgeScrollBoost))
        }
    }

    private func placeCursor() {
        // The pointer's center is its tip (see AddonSetupPointerView).
        cursor.center = cursorPoint
        let control = barControl(at: cursorPoint)
        for item in barControls { item.isHovered = item === control }
        // Over the remote guide, it fades so the page under it shows.
        let overGuide = remoteGuide.frame.insetBy(dx: -30, dy: -30).contains(cursorPoint)
        let guideAlpha = overGuide ? 0.12 : Self.remoteGuideAlpha
        if remoteGuide.alpha != guideAlpha {
            UIView.animate(withDuration: 0.2) { self.remoteGuide.alpha = guideAlpha }
        }
    }

    private static let remoteGuideAlpha: CGFloat = 0.85

    /// A thin strip at the left edge, in the middle of the page area: each
    /// remote button, with its word turned sideways under it.
    private func layoutRemoteGuide() {
        let width: CGFloat = 46, padding: CGFloat = 14, iconGap: CGFloat = 6, itemGap: CGFloat = 22
        // A turned word is as tall as it was wide.
        let height = remoteGuideItems.reduce(padding * 2 - itemGap) {
            $0 + $1.icon.bounds.height + iconGap + $1.word.bounds.width + itemGap
        }
        let pageTop = Self.barHeight, pageHeight = rootView.bounds.height - Self.barHeight
        remoteGuide.frame = CGRect(x: 30, y: pageTop + (pageHeight - height) / 2, width: width, height: height)
        remoteGuide.layer.cornerRadius = width / 2
        var y = padding
        for item in remoteGuideItems {
            item.icon.center = CGPoint(x: width / 2, y: y + item.icon.bounds.height / 2)
            y += item.icon.bounds.height + iconGap
            item.word.center = CGPoint(x: width / 2, y: y + item.word.bounds.width / 2)
            y += item.word.bounds.width + itemGap
        }
    }

    /// The bar control under the pointer (bar coordinates are the root view's).
    private func barControl(at point: CGPoint) -> AddonSetupBarControl? {
        guard point.y < Self.barHeight else { return nil }
        return barControls.first { $0.frame.insetBy(dx: -6, dy: -12).contains(point) }
    }

    /// The pointer as a fraction of the page view, which the page turns into
    /// its own CSS pixels (that keeps page zoom out of the native side).
    private var normalizedCursor: (Double, Double) {
        guard let webView, webView.frame.width > 0, webView.frame.height > 0 else { return (0.5, 0.5) }
        let frame = webView.frame
        let x = min(max((cursorPoint.x - frame.minX) / frame.width, 0), 1)
        let y = min(max((cursorPoint.y - frame.minY) / frame.height, 0), 1)
        return (Double(x), Double(y))
    }

    private func scrollPage(by delta: CGPoint) {
        guard let webView, webView.bounds.width > 0, webView.bounds.height > 0 else { return }
        let (x, y) = normalizedCursor
        let dx = Double(delta.x / webView.bounds.width)
        let dy = Double(delta.y / webView.bounds.height)
        evaluate("(\(Self.scrollScript))(\(x),\(y),\(dx),\(dy))")
    }

    private func click() {
        UIView.animate(withDuration: 0.08, animations: {
            self.cursor.transform = CGAffineTransform(scaleX: 0.82, y: 0.82)
        }, completion: { _ in
            UIView.animate(withDuration: 0.12) { self.cursor.transform = .identity }
        })
        if cursorPoint.y < Self.barHeight {
            if let control = barControl(at: cursorPoint), control.isEnabled { control.action() }
            return
        }
        let (x, y) = normalizedCursor
        evaluate("(\(Self.clickScript))(\(x),\(y))") { [weak self] result in
            guard let self, let json = result as? String,
                  let data = json.data(using: .utf8),
                  let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            switch info["kind"] as? String {
            case "text":
                self.editText(
                    value: info["value"] as? String ?? "",
                    label: info["label"] as? String ?? "",
                    inputType: info["inputType"] as? String ?? "text"
                )
            case "select":
                self.choose(
                    label: info["label"] as? String ?? "",
                    multiple: info["multiple"] as? Bool ?? false,
                    options: info["options"] as? [[String: Any]] ?? []
                )
            default:
                break
            }
        }
    }

    // MARK: Text fields and choices

    private func editText(value: String, label: String, inputType: String) {
        if value.isEmpty, inputType == "url", let link = AddonSetupAppLink.saved() {
            let sheet = UIAlertController(title: label.isEmpty ? nil : label, message: nil, preferredStyle: .actionSheet)
            sheet.addAction(UIAlertAction(
                title: L10n.string("addon_setup_browser_paste_app_link", fallback: "Paste App Link") + ": " + AddonSetupAppLink.fileName(of: link),
                style: .default
            ) { [weak self] _ in
                self?.setFieldValue(link.absoluteString)
            })
            sheet.addAction(UIAlertAction(title: L10n.string("addon_setup_browser_type", fallback: "Type…"), style: .default) { [weak self] _ in
                self?.openKeyboard(value: value, label: label, inputType: inputType)
            })
            sheet.addAction(UIAlertAction(title: L10n.string("action_cancel", fallback: "Cancel"), style: .cancel))
            present(sheet, animated: true)
            return
        }
        openKeyboard(value: value, label: label, inputType: inputType)
    }

    private func openKeyboard(value: String, label: String, inputType: String) {
        keyboardIsForAddress = false
        editingInputType = inputType
        keyboardField.text = value
        keyboardField.placeholder = label
        keyboardField.isSecureTextEntry = inputType == "password"
        switch inputType {
        case "email": keyboardField.keyboardType = .emailAddress
        case "url": keyboardField.keyboardType = .URL
        case "number", "tel": keyboardField.keyboardType = .numbersAndPunctuation
        default: keyboardField.keyboardType = .default
        }
        if !keyboardField.becomeFirstResponder() {
            // Fallback when the system keyboard will not open for the hidden field.
            let alert = UIAlertController(title: label.isEmpty ? nil : label, message: nil, preferredStyle: .alert)
            alert.addTextField { field in
                field.text = value
                field.isSecureTextEntry = inputType == "password"
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
            alert.addAction(UIAlertAction(title: L10n.string("action_ok", fallback: "OK"), style: .default) { [weak self, weak alert] _ in
                self?.setFieldValue(alert?.textFields?.first?.text ?? "")
            })
            alert.addAction(UIAlertAction(title: L10n.string("action_cancel", fallback: "Cancel"), style: .cancel))
            present(alert, animated: true)
        }
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        guard textField === keyboardField else { return }
        if keyboardIsForAddress {
            keyboardIsForAddress = false
            keyboardField.isSecureTextEntry = false
            openTypedAddress(textField.text ?? "")
        } else {
            setFieldValue(textField.text ?? "")
        }
        setNeedsFocusUpdate()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    private func setFieldValue(_ value: String) {
        evaluate("(\(Self.setValueScript))(\(Self.jsString(value)))")
    }

    private func choose(label: String, multiple: Bool, options: [[String: Any]]) {
        let sheet = UIAlertController(title: label.isEmpty ? nil : label, message: nil, preferredStyle: .actionSheet)
        for (index, option) in options.enumerated() where (option["disabled"] as? Bool) != true {
            let text = option["text"] as? String ?? ""
            let selected = option["selected"] as? Bool ?? false
            sheet.addAction(UIAlertAction(title: (selected ? "✓ " : "") + text, style: .default) { [weak self] _ in
                self?.evaluate("(\(Self.selectScript))(\(index))")
            })
        }
        sheet.addAction(UIAlertAction(title: L10n.string("action_cancel", fallback: "Cancel"), style: .cancel))
        present(sheet, animated: true)
    }

    // MARK: Menu

    private func showMenu() {
        let sheet = UIAlertController(
            title: currentURL?.host ?? (installsAddons
                ? L10n.string("addon_setup_browser_title", fallback: "Configure Add-on")
                : L10n.string("addon_setup_browser_web_title", fallback: "Browser")),
            message: nil,
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: L10n.string("addon_setup_browser_open_address", fallback: "Open Address…"), style: .default) { [weak self] _ in
            self?.promptForAddress()
        })
        if let url = currentWebURL {
            let title = AddonSetupBookmarks.contains(url)
                ? L10n.string("addon_setup_browser_remove_bookmark", fallback: "Remove Bookmark")
                : L10n.string("addon_setup_browser_add_bookmark", fallback: "Add Bookmark")
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                self?.toggleBookmark()
            })
        }
        if canGoBack {
            sheet.addAction(UIAlertAction(title: L10n.string("action_back", fallback: "Back"), style: .default) { [weak self] _ in
                self?.goBack()
            })
        }
        if canGoForward {
            sheet.addAction(UIAlertAction(title: L10n.string("addon_setup_browser_forward", fallback: "Forward"), style: .default) { [weak self] _ in
                self?.goForward()
            })
        }
        sheet.addAction(UIAlertAction(title: L10n.string("addon_setup_browser_reload", fallback: "Reload"), style: .default) { [weak self] _ in
            _ = self?.webView?.perform(NSSelectorFromString("reload"))
        })
        sheet.addAction(UIAlertAction(title: L10n.string("addon_setup_browser_start_page", fallback: "Start Page"), style: .default) { [weak self] _ in
            self?.goHome()
        })
        sheet.addAction(UIAlertAction(title: L10n.string("action_close", fallback: "Close"), style: .destructive) { [weak self] _ in
            self?.onClose()
        })
        sheet.addAction(UIAlertAction(title: L10n.string("action_cancel", fallback: "Cancel"), style: .cancel))
        present(sheet, animated: true)
    }

    private func goBack() {
        guard canGoBack else { return }
        _ = webView?.perform(NSSelectorFromString("goBack"))
    }

    private func goForward() {
        guard canGoForward else { return }
        _ = webView?.perform(NSSelectorFromString("goForward"))
    }

    /// The star: saves the open page as a bookmark, or forgets it.
    private func toggleBookmark() {
        guard let url = currentWebURL else { return }
        if AddonSetupBookmarks.contains(url) {
            AddonSetupBookmarks.remove(url)
            showToast(L10n.string("addon_setup_browser_bookmark_removed", fallback: "Bookmark removed"))
        } else {
            let pageTitle = ((webView?.value(forKey: "title") as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            AddonSetupBookmarks.add(title: pageTitle.isEmpty ? (url.host ?? url.absoluteString) : pageTitle, url: url)
            showToast(L10n.string("addon_setup_browser_bookmark_added", fallback: "Bookmark added") + "\n" + (url.host ?? ""))
        }
        updateTitle()
    }

    private func showBookmarks() {
        guard !Self.bookmarksWithAtvloadly().isEmpty || !AddonSetupRecentAddresses.list().isEmpty else {
            showToast(L10n.string(
                "addon_setup_browser_no_bookmarks",
                fallback: "No bookmarks yet: the star saves the open page."
            ))
            return
        }
        promptForAddress()
    }

    /// Bookmarks and recent addresses first (one click each), else straight to the keyboard.
    private func promptForAddress() {
        let recents = AddonSetupRecentAddresses.list()
        let bookmarks = Self.bookmarksWithAtvloadly()
        guard !recents.isEmpty || !bookmarks.isEmpty else { typeAddress(); return }
        let sheet = UIAlertController(
            title: L10n.string("addon_setup_browser_open_address", fallback: "Open Address…"),
            message: nil,
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: L10n.string("addon_setup_browser_type_address", fallback: "Type an Address…"), style: .default) { [weak self] _ in
            self?.typeAddress()
        })
        for bookmark in bookmarks {
            sheet.addAction(UIAlertAction(title: "★ " + bookmark.title, style: .default) { [weak self] _ in
                guard let url = URL(string: bookmark.url) else { return }
                self?.load(URLRequest(url: url))
            })
        }
        for address in recents {
            sheet.addAction(UIAlertAction(title: AddonSetupRecentAddresses.label(for: address), style: .default) { [weak self] _ in
                self?.openTypedAddress(address, remember: true)
            })
        }
        if !recents.isEmpty {
            sheet.addAction(UIAlertAction(title: L10n.string("addon_setup_browser_clear_recent", fallback: "Clear Recent Addresses"), style: .destructive) { [weak self] _ in
                AddonSetupRecentAddresses.clear()
                if self?.currentURL == nil || self?.currentURL?.scheme == "about" { self?.loadStartPage() }
            })
        }
        sheet.addAction(UIAlertAction(title: L10n.string("action_cancel", fallback: "Cancel"), style: .cancel))
        present(sheet, animated: true)
    }

    /// The TV keyboard (which also takes dictation and typing from an iPhone),
    /// already holding `https://`.
    private func typeAddress() {
        keyboardIsForAddress = true
        keyboardField.isSecureTextEntry = false
        keyboardField.keyboardType = .URL
        keyboardField.text = "https://"
        keyboardField.placeholder = addressPrompt
        if !keyboardField.becomeFirstResponder() {
            keyboardIsForAddress = false
            promptForAddressInAlert()
        }
    }

    private func openTypedAddress(_ text: String, remember: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "https://", trimmed != "http://" else { return }
        guard let url = AddonSetupInstallLink.pageURL(forTypedAddress: text) else {
            showToast(L10n.string("addon_setup_browser_bad_address", fallback: "That is not a web address."))
            return
        }
        if remember { AddonSetupRecentAddresses.remember(url) }
        load(URLRequest(url: url))
    }

    private func promptForAddressInAlert() {
        let alert = UIAlertController(
            title: L10n.string("addon_setup_browser_open_address", fallback: "Open Address…"),
            message: installsAddons ? L10n.string(
                "addon_setup_browser_address_message",
                fallback: "An add-on's configuration page, or its manifest link."
            ) : nil,
            preferredStyle: .alert
        )
        let current = currentURL?.absoluteString ?? ""
        alert.addTextField { field in
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.text = current.hasPrefix("http") ? current : "https://"
        }
        alert.addAction(UIAlertAction(title: L10n.string("addon_setup_browser_open", fallback: "Open"), style: .default) { [weak self, weak alert] _ in
            self?.openTypedAddress(alert?.textFields?.first?.text ?? "")
        })
        alert.addAction(UIAlertAction(title: L10n.string("action_cancel", fallback: "Cancel"), style: .cancel))
        present(alert, animated: true)
    }

    // MARK: Scroll position

    private var webScrollView: UIScrollView? { webView?.value(forKey: "scrollView") as? UIScrollView }

    /// A thin bar at the page's right edge: the thumb is the visible part of
    /// the page. It brightens while the page moves and dims a moment after.
    private func updateScrollIndicator(scrolling: Bool) {
        guard let webView, let scrollView = webScrollView else { return }
        let visible = scrollView.bounds.height
        let content = scrollView.contentSize.height
        guard visible > 0, content > visible + 1 else {
            scrollTrack.alpha = 0
            return
        }
        let frame = webView.frame
        let width: CGFloat = scrolling ? 12 : 8
        let trackHeight = frame.height - 32
        let thumbHeight = max(48, trackHeight * visible / content)
        let progress = min(max(scrollView.contentOffset.y / (content - visible), 0), 1)
        let layout = {
            self.scrollTrack.frame = CGRect(x: frame.maxX - width - 14, y: frame.minY + 16, width: width, height: trackHeight)
            self.scrollTrack.layer.cornerRadius = width / 2
            self.scrollThumb.frame = CGRect(x: 0, y: (trackHeight - thumbHeight) * progress, width: width, height: thumbHeight)
            self.scrollThumb.layer.cornerRadius = width / 2
            self.scrollThumb.backgroundColor = UIColor(white: 1, alpha: scrolling ? 0.9 : 0.45)
            self.scrollTrack.alpha = 1
        }
        if scrolling {
            layout()
            scrollActivity &+= 1
            let activity = scrollActivity
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, self.scrollActivity == activity else { return }
                UIView.animate(withDuration: 0.3) { self.updateScrollIndicator(scrolling: false) }
            }
        } else if scrollActivity == 0 || scrollThumb.frame.width <= 8 {
            layout()
        }
    }

    // MARK: Remote hint

    /// A remote button drawn as on the Siri Remote: a dark round button with a white symbol.
    private static func remoteButtonImage(_ systemName: String, pointSize: CGFloat) -> UIImage? {
        let configuration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, UIColor(white: 0.3, alpha: 1)]))
        return UIImage(systemName: systemName, withConfiguration: configuration)
    }

    /// A finger between an up and a down arrow: a quick swipe on the touch surface.
    private static func swipeImage(height: CGFloat) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: height * 0.5, weight: .semibold)
        guard let finger = UIImage(systemName: "hand.point.up.fill", withConfiguration: config)?
            .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        let arrow: CGFloat = height * 0.2, gap: CGFloat = 2
        let fingerHeight = height - (arrow + gap) * 2
        let fingerWidth = finger.size.width * fingerHeight / finger.size.height
        let width = max(fingerWidth, arrow * 1.6)
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).image { _ in
            UIColor.white.setFill()
            let mid = width / 2, half = arrow * 0.8
            let up = UIBezierPath()
            up.move(to: CGPoint(x: mid, y: 0))
            up.addLine(to: CGPoint(x: mid + half, y: arrow))
            up.addLine(to: CGPoint(x: mid - half, y: arrow))
            up.close()
            up.fill()
            finger.draw(in: CGRect(x: (width - fingerWidth) / 2, y: arrow + gap, width: fingerWidth, height: fingerHeight))
            let down = UIBezierPath()
            down.move(to: CGPoint(x: mid, y: height))
            down.addLine(to: CGPoint(x: mid + half, y: height - arrow))
            down.addLine(to: CGPoint(x: mid - half, y: height - arrow))
            down.close()
            down.fill()
        }
    }

    /// What the remote does here, each with one word: POINT shows the page's
    /// own pointer arrow, the rest the remote's buttons.
    static func remoteGuideEntries() -> [(image: UIImage?, word: String)] {
        func button(_ systemName: String) -> UIImage? { remoteButtonImage(systemName, pointSize: 26) }
        return [
            (AddonSetupPointerView.image(height: 30), L10n.string("addon_setup_browser_guide_point", fallback: "POINT")),
            (button("circle.circle.fill"), L10n.string("addon_setup_browser_guide_click", fallback: "CLICK")),
            (swipeImage(height: 44), L10n.string("addon_setup_browser_guide_scroll", fallback: "SCROLL")),
            (button("playpause.circle.fill"), L10n.string("addon_setup_browser_guide_menu", fallback: "MENU")),
            (button("chevron.backward.circle.fill"), L10n.string("addon_setup_browser_guide_back", fallback: "BACK"))
        ]
    }

    // MARK: Toast

    private func showToast(_ text: String, duration: TimeInterval = 2.5) {
        showToast(attributed: NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 28, weight: .semibold), .foregroundColor: UIColor.white
        ]), duration: duration)
    }

    private func showToast(attributed text: NSAttributedString, duration: TimeInterval) {
        toastGeneration &+= 1
        let generation = toastGeneration
        toast.attributedText = text
        layoutToast()
        UIView.animate(withDuration: 0.2) { self.toast.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.toastGeneration == generation else { return }
            UIView.animate(withDuration: 0.3) { self.toast.alpha = 0 }
        }
    }

    private func layoutToast() {
        let bounds = rootView.bounds
        let maxWidth = min(bounds.width - 240, 1200)
        let size = toast.sizeThatFits(CGSize(width: maxWidth - 60, height: 200))
        let width = min(size.width + 60, maxWidth)
        let height = size.height + 36
        toast.frame = CGRect(x: (bounds.width - width) / 2, y: bounds.height - height - 70, width: width, height: height)
    }

    // MARK: Scripts

    static func jsString(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let array = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    /// Finds the element under a viewport fraction, inside open shadow roots too.
    private static let hitTestJS = """
    function nuvioHit(xn,yn){var vv=window.visualViewport;var w=vv?vv.width:innerWidth,h=vv?vv.height:innerHeight;\
    var x=(vv?vv.offsetLeft:0)+xn*w,y=(vv?vv.offsetTop:0)+yn*h;var el=document.elementFromPoint(x,y);\
    while(el&&el.shadowRoot&&el.shadowRoot.elementFromPoint){var inner=el.shadowRoot.elementFromPoint(x,y);\
    if(!inner||inner===el)break;el=inner;}return {el:el,x:x,y:y,w:w,h:h};}
    """

    private static let clickScript = """
    function(xn,yn){\(hitTestJS)var hit=nuvioHit(xn,yn),el=hit.el,x=hit.x,y=hit.y;if(!el)return '{"kind":"none"}';\
    function label(e){if(e.labels&&e.labels.length)return e.labels[0].innerText.trim();\
    return e.getAttribute('aria-label')||e.placeholder||e.name||'';}\
    var t=el.closest?el.closest('input,textarea,select,[contenteditable]'):null;\
    if(t&&t.isContentEditable===false&&t.tagName!=='INPUT'&&t.tagName!=='TEXTAREA'&&t.tagName!=='SELECT')t=null;\
    if(t&&!t.disabled&&!t.readOnly){var tag=t.tagName;\
    if(tag==='SELECT'){window.__nuvioField=t;return JSON.stringify({kind:'select',label:label(t),multiple:t.multiple,\
    options:Array.prototype.map.call(t.options,function(o){return {text:o.text,selected:o.selected,disabled:o.disabled};})});}\
    var ty=(t.type||'text').toLowerCase();\
    if(tag==='TEXTAREA'||t.isContentEditable||(tag==='INPUT'&&['checkbox','radio','button','submit','reset','file','color','range','image','hidden'].indexOf(ty)<0)){\
    window.__nuvioField=t;try{t.focus({preventScroll:true});}catch(e){}\
    return JSON.stringify({kind:'text',label:label(t),value:t.isContentEditable?t.innerText:t.value,inputType:tag==='TEXTAREA'?'textarea':ty});}}\
    var o={bubbles:true,cancelable:true,composed:true,view:window,clientX:x,clientY:y,screenX:x,screenY:y,button:0,buttons:1,\
    pointerId:1,pointerType:'mouse',isPrimary:true};\
    try{el.dispatchEvent(new PointerEvent('pointerdown',o));}catch(e){}\
    el.dispatchEvent(new MouseEvent('mousedown',o));try{if(el.focus)el.focus({preventScroll:true});}catch(e){}\
    o.buttons=0;try{el.dispatchEvent(new PointerEvent('pointerup',o));}catch(e){}\
    el.dispatchEvent(new MouseEvent('mouseup',o));\
    if(typeof el.click==='function')el.click();else el.dispatchEvent(new MouseEvent('click',o));\
    return '{"kind":"click"}';}
    """

    private static let scrollScript = """
    function(xn,yn,dxn,dyn){\(hitTestJS)var hit=nuvioHit(xn,yn),el=hit.el,dx=dxn*hit.w,dy=dyn*hit.h;\
    while(el&&el!==document.body&&el!==document.documentElement){var s=getComputedStyle(el);\
    var canY=dy!==0&&/(auto|scroll|overlay)/.test(s.overflowY)&&el.scrollHeight>el.clientHeight+1;\
    var canX=dx!==0&&/(auto|scroll|overlay)/.test(s.overflowX)&&el.scrollWidth>el.clientWidth+1;\
    if(canX||canY){var before=el.scrollTop+el.scrollLeft;el.scrollBy(dx,dy);if(el.scrollTop+el.scrollLeft!==before)return 'element';}\
    el=el.parentElement||(el.getRootNode&&el.getRootNode().host)||null;}\
    window.scrollBy(dx,dy);return 'window';}
    """

    /// Sets a page field the way typing would, so React/Vue/Svelte pages notice.
    private static let setValueScript = """
    function(v){var t=window.__nuvioField;if(!t)return false;\
    if(t.isContentEditable){t.innerText=v;t.dispatchEvent(new InputEvent('input',{bubbles:true,composed:true}));return true;}\
    var p=t.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;\
    var d=Object.getOwnPropertyDescriptor(p,'value');try{t.focus({preventScroll:true});}catch(e){}\
    if(d&&d.set)d.set.call(t,v);else t.value=v;\
    t.dispatchEvent(new InputEvent('input',{bubbles:true,composed:true,data:v,inputType:'insertText'}));\
    t.dispatchEvent(new Event('change',{bubbles:true,composed:true}));\
    t.dispatchEvent(new KeyboardEvent('keyup',{bubbles:true,composed:true}));\
    if(t.blur)t.blur();return true;}
    """

    private static let selectScript = """
    function(i){var t=window.__nuvioField;if(!t||t.tagName!=='SELECT')return false;var o=t.options[i];if(!o)return false;\
    if(t.multiple){o.selected=!o.selected;}else{var d=Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype,'value');\
    if(d&&d.set)d.set.call(t,o.value);t.selectedIndex=i;}\
    t.dispatchEvent(new Event('input',{bubbles:true,composed:true}));\
    t.dispatchEvent(new Event('change',{bubbles:true,composed:true}));return true;}
    """

    /// "Copy link" buttons: hand the copied text to Nuvio (a TV has no clipboard to paste from).
    private static let clipboardHookScript = """
    (function(){if(window.__nuvioClip)return;window.__nuvioClip=1;\
    function send(t){try{var f=document.createElement('iframe');f.style.display='none';\
    f.src='nuvio-setup://copy?text='+encodeURIComponent(String(t));document.documentElement.appendChild(f);\
    setTimeout(function(){f.remove();},1000);}catch(e){}}\
    var w=function(t){send(t);return Promise.resolve();};\
    try{if(navigator.clipboard){navigator.clipboard.writeText=w;}\
    else{Object.defineProperty(navigator,'clipboard',{value:{writeText:w,readText:function(){return Promise.resolve('');}},configurable:true});}}catch(e){}\
    var ex=document.execCommand;document.execCommand=function(cmd){if(String(cmd).toLowerCase()==='copy'){\
    var a=document.activeElement;var s=(a&&(a.tagName==='INPUT'||a.tagName==='TEXTAREA'))?a.value.substring(a.selectionStart||0,a.selectionEnd||a.value.length):String(window.getSelection());\
    send(s);return true;}return ex.apply(document,arguments);};})();
    """

    static func htmlEscaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The saved bookmarks, led by the atvloadly server from Settings → Sideload
    /// Updates when one is set there and not bookmarked already.
    static func bookmarksWithAtvloadly(
        _ bookmarks: [AddonSetupBookmarks.Bookmark] = AddonSetupBookmarks.list(),
        defaults: UserDefaults = .standard
    ) -> [AddonSetupBookmarks.Bookmark] {
        guard defaults.bool(forKey: AtvloadlyService.enabledKey),
              let server = AtvloadlyClient.serverURL(from: defaults.string(forKey: AtvloadlyService.serverKey) ?? "")
        else { return bookmarks }
        var fixed: [AddonSetupBookmarks.Bookmark] = []
        let address = server.absoluteString
        if !bookmarks.contains(where: { $0.url.hasPrefix(address) }) {
            fixed.append(AddonSetupBookmarks.Bookmark(title: "atvloadly", url: address))
        }
        // Where atvloadly installs from: the newest NuvioTV build on GitHub.
        let releases = ReleaseUpdateService.latestReleasePage.absoluteString
        let releasesFolder = releases.lowercased().replacingOccurrences(of: "/latest", with: "")
        if !bookmarks.contains(where: { $0.url.lowercased().hasPrefix(releasesFolder) }) {
            fixed.append(AddonSetupBookmarks.Bookmark(
                title: L10n.string("addon_setup_browser_latest_release", fallback: "NuvioTV Latest Release"),
                url: releases
            ))
        }
        return fixed + bookmarks
    }

    static func startPageHTML(
        bookmarks: [AddonSetupBookmarks.Bookmark],
        recents: [String],
        addons: [AddonSetupConfigurableAddon] = []
    ) -> String {
        func card(_ address: String, title: String?) -> String? {
            guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            let heading = htmlEscaped(title ?? url.host ?? "")
            let label = htmlEscaped(AddonSetupRecentAddresses.label(for: address))
            return "<a href=\"\(htmlEscaped(url.absoluteString))\"><b>\(heading)</b><span>\(label)</span></a>"
        }
        func section(_ title: String, _ cards: [String]) -> String {
            cards.isEmpty ? "" : "<h2>\(htmlEscaped(title))</h2><div class=\"grid\">\(cards.joined())</div>"
        }
        let bookmarkSection = section(
            L10n.string("addon_setup_browser_bookmarks", fallback: "Bookmarks"),
            bookmarks.compactMap { card($0.url, title: $0.title) }
        )
        let addonCards = addons.enumerated().map { index, addon in
            "<a href=\"nuvio-setup://configure?n=\(index)\"><b>\(htmlEscaped(addon.name))</b>"
                + "<span>\(htmlEscaped(addon.configurePage.host ?? ""))</span></a>"
        }
        let intro = addons.isEmpty
            ? L10n.string(
                "addon_setup_browser_start_intro_none",
                fallback: "None of your add-ons has settings to change. To add a new one, pick Other add-on… and type its address."
            )
            : L10n.string(
                "addon_setup_browser_start_intro_installed",
                fallback: "Your add-ons that have settings. Open one, change it, then press Install: Nuvio updates it."
            )
        let recentSection = section(
            L10n.string("addon_setup_browser_recent", fallback: "Recent"),
            recents.compactMap { card($0, title: nil) }
        )
        return startPageTemplate
            .replacingOccurrences(of: "{{HEADING}}", with: htmlEscaped(L10n.string("addon_setup_browser_start_heading", fallback: "Configure an add-on")))
            .replacingOccurrences(of: "{{INTRO}}", with: htmlEscaped(intro))
            .replacingOccurrences(of: "<!--ADDONS-->", with: addonCards.joined())
            .replacingOccurrences(of: "{{OTHER}}", with: htmlEscaped(L10n.string("addon_setup_browser_other_addon", fallback: "Other add-on…")))
            .replacingOccurrences(of: "{{OTHER_HINT}}", with: htmlEscaped(L10n.string("addon_setup_browser_other_addon_hint", fallback: "Type its address")))
            .replacingOccurrences(of: "<!--BOOKMARKS-->", with: bookmarkSection)
            .replacingOccurrences(of: "<!--RECENT-->", with: recentSection)
    }

    private static let startPageTemplate = """
    <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
    <style>
    body{margin:0;padding:48px 80px;background:#0d0d0f;color:#f2f2f2;font:24px -apple-system,Helvetica,sans-serif}
    h1{font-size:40px;margin:0 0 8px}p{color:#9a9aa0;margin:0 0 32px}
    .grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(440px,1fr));gap:24px}
    a{display:block;min-width:0;overflow:hidden;padding:28px 32px;border-radius:18px;background:#1c1c20;color:#fff;text-decoration:none}
    a b,a span{display:block;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
    a b{font-size:30px;margin-bottom:6px}a span{color:#9a9aa0;font-size:20px}
    a.address{background:#2b2b31}
    h2{font-size:28px;color:#c8c8cc;margin:44px 0 18px}h2:first-child{margin-top:0}.grid+h1{margin-top:48px}
    </style></head><body>
    <!--BOOKMARKS-->
    <h1>{{HEADING}}</h1>
    <p>{{INTRO}}</p>
    <div class="grid">
    <!--ADDONS-->
    <a class="address" href="nuvio-setup://address"><b>{{OTHER}}</b><span>{{OTHER_HINT}}</span></a>
    </div>
    <!--RECENT-->
    </body></html>
    """
}

// MARK: - SwiftUI

struct AddonSetupBrowserView: View {
    var startURL: URL? = nil
    var asksForAddress = false
    var isReconfiguring = false
    var installsAddons = true
    var configurableAddons: [AddonSetupConfigurableAddon] = []
    var onReconfigure: (_ addonID: String, _ manifestURL: String) -> Void = { _, _ in }
    let onInstall: (String) -> Void
    let onClose: () -> Void

    @Environment(\.phoneSettings) private var isForPhone

    var body: some View {
        if isForPhone { AddonSetupPhoneRows(browser: self) } else { AddonSetupScreen(browser: self) }
    }
}

private struct AddonSetupScreen: UIViewControllerRepresentable {
    let browser: AddonSetupBrowserView

    func makeUIViewController(context: Context) -> AddonSetupBrowserViewController {
        let controller = AddonSetupBrowserViewController(startURL: browser.startURL)
        controller.asksForAddressOnOpen = browser.asksForAddress
        controller.isReconfiguring = browser.isReconfiguring
        controller.installsAddons = browser.installsAddons
        controller.configurableAddons = browser.configurableAddons
        controller.onReconfigure = browser.onReconfigure
        controller.onInstall = browser.onInstall
        controller.onClose = browser.onClose
        return controller
    }

    func updateUIViewController(_ controller: AddonSetupBrowserViewController, context: Context) {
        controller.onInstall = browser.onInstall
        controller.onReconfigure = browser.onReconfigure
        controller.onClose = browser.onClose
    }
}

/// A phone has a browser of its own: it opens the pages there, and the link their Install button makes is pasted here.
private struct AddonSetupPhoneRows: View {
    let browser: AddonSetupBrowserView
    @State private var link = ""
    @State private var linksByAddon: [String: String] = [:]
    @State private var isNoManifest = false

    private var title: String {
        if !browser.installsAddons { return L10n.string("atvloadly_open_web", fallback: "Open atvloadly") }
        return browser.isReconfiguring
            ? L10n.string("tvos_settings_addon_configure", fallback: "Configure")
            : L10n.string("tvos_settings_addon_install_browser_title", fallback: "Install Add-on via Browser")
    }

    var body: some View {
        VStack {
            Color.clear.phoneSettingsHead(title)
            if let page = browser.startURL { Color.clear.phoneSettingsLink(page.host ?? title, to: page) }
            if browser.installsAddons {
                field($link) { browser.onInstall($0) }
                if isNoManifest {
                    Color.clear.phoneSettingsNote(L10n.string("phone_settings_addon_no_link", fallback: "That isn't the link of an add-on. It ends with manifest.json or begins with stremio://"))
                }
                Color.clear.phoneSettingsNote(L10n.string(
                    "phone_settings_addon_how",
                    fallback: "Set up the add-on on its page, copy the link of its Install button and paste it here."
                ))
            }
            if browser.asksForAddress {
                let bookmarks = AddonSetupBrowserViewController.bookmarksWithAtvloadly()
                if !bookmarks.isEmpty {
                    VStack {
                        ForEach(bookmarks, id: \.url) { Color.clear.phoneSettingsLink($0.title, to: URL(string: $0.url)) }
                    }
                    .phoneSettingsGroup(L10n.string("addon_setup_browser_bookmarks", fallback: "Bookmarks"))
                }
                ForEach(browser.configurableAddons, id: \.id) { addon in
                    VStack {
                        Color.clear.phoneSettingsLink(L10n.string("tvos_settings_addon_configure", fallback: "Configure"), to: addon.configurePage)
                        field(.init(get: { linksByAddon[addon.id] ?? "" }, set: { linksByAddon[addon.id] = $0 })) { browser.onReconfigure(addon.id, $0) }
                    }
                    .phoneSettingsGroup(addon.name)
                }
            }
        }
    }

    private func field(_ text: Binding<String>, use: @escaping (String) -> Void) -> some View {
        Color.clear.phoneSettingsField(
            L10n.string("tvos_settings_add_on_url", fallback: "Add-on URL"), text: text,
            hint: L10n.string("tvos_settings_addon_url_placeholder", fallback: "https://.../manifest.json"), keys: .url
        ) {
            isNoManifest = false
            guard !text.wrappedValue.isEmpty else { return }
            guard let manifest = AddonSetupInstallLink.manifestURL(fromCopiedText: text.wrappedValue) else { return isNoManifest = true }
            use(manifest)
            browser.onClose()
        }
    }
}
