import WebKit

/// Draws one page a session serves, in a browser nobody sees, and gives back the picture.
///
/// The window it needs is never put on screen, so WebKit takes the page for hidden: no
/// animation frames, no entrances, and a page that fades in would be photographed blank.
/// `awake` says otherwise to the page, and `settle` runs its finite animations to the end.
///
/// - The address is this Mac's loopback at one port. A redirect, a script or a frame that
///   leaves it is stopped before a request goes out, and the picture is refused.
/// - A store of its own that is thrown away: no cookies, no sign-ins, nothing kept.
/// - Everything has a time limit, and `ShowInbox` runs one at a time.
final class ShowPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    struct Shot { var image: CGImage; var title: String; var cut: Bool }
    typealias Done = (Result<Shot, ShowRequest.Refusal>) -> Void

    /// In points. A longer page is cut here, and the agent is told.
    static let tallest = 6_000
    var loadLimit: TimeInterval = 15, limit: TimeInterval = 35

    private let port: Int, path: String, size: NSSize, full: Bool
    private var done: Done?
    private var web: WKWebView?
    private var window: NSWindow?
    private var shown = false, settling = false, cut = false
    private var timers: [DispatchWorkItem] = []

    init(port: Int, path: String, width: Int, height: Int, full: Bool) {
        self.port = port; self.path = path; self.full = full
        size = NSSize(width: width, height: height)
    }

    func take(_ done: @escaping Done) {
        guard let url = ShowRequest.pageURL(port: port, path: path) else { done(.failure(.init("That is not a path on this Mac"))); return }
        self.done = done
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        if #available(macOS 14.0, *) { c.preferences.inactiveSchedulingPolicy = .none }
        c.userContentController.addUserScript(WKUserScript(source: Self.awake, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: c)
        web.navigationDelegate = self
        web.uiDelegate = self
        // Never ordered in. A web view in no window at all does not draw.
        let w = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.isExcludedFromWindowsMenu = true
        w.contentView = web
        self.web = web; window = w
        // A page that streams for ever never finishes loading, but it can be looked at.
        after(loadLimit) { [weak self] in
            guard let self, !self.settling else { return }
            self.shown ? self.settle() : self.finish(.failure(.init("localhost:\(self.port) did not answer in \(Int(self.loadLimit)) seconds")))
        }
        after(limit) { [weak self] in self?.finish(.failure(.init("The page took too long to draw"))) }
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: loadLimit))
    }

    private func after(_ s: TimeInterval, _ f: @escaping () -> Void) {
        let w = DispatchWorkItem(block: f)
        timers.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: w)
    }

    private func finish(_ r: Result<Shot, ShowRequest.Refusal>) {
        guard let d = done else { return }
        done = nil
        timers.forEach { $0.cancel() }; timers = []
        web?.navigationDelegate = nil; web?.uiDelegate = nil
        web?.stopLoading()
        web?.configuration.userContentController.removeAllUserScripts()
        window?.contentView = nil
        window?.close()
        web = nil; window = nil
        d(r)
    }

    // MARK: - Where it may go

    /// Nil when it may; otherwise why not.
    static func refusal(for url: URL?, mainFrame: Bool, port: Int) -> String? {
        if ShowRequest.isPage(url, port: port) { return nil }
        // A frame made from the page's own text goes nowhere.
        if !mainFrame, ["about", "blob", "data"].contains(url?.scheme?.lowercased() ?? "") { return nil }
        let to = PhoneSnapshot.cut(PhoneSnapshot.plain(url?.host ?? url?.scheme ?? "another address"), 60) + (url?.port.map { ":\($0)" } ?? "")
        return "The page leads to \(to). Only localhost:\(port) can be shown"
    }

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // No frame: a new window, which it does not get.
        guard let frame = a.targetFrame else { decisionHandler(.cancel); return }
        let why = Self.refusal(for: a.request.url, mainFrame: frame.isMainFrame, port: port)
        decisionHandler(why == nil ? .allow : .cancel)
        if let why, frame.isMainFrame { finish(.failure(.init(why))) }
    }

    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        guard r.isForMainFrame else { decisionHandler(r.canShowMIMEType ? .allow : .cancel); return }
        let status = (r.response as? HTTPURLResponse)?.statusCode ?? 0
        guard ShowRequest.isPage(r.response.url, port: port), (200..<400).contains(status), r.canShowMIMEType else {
            decisionHandler(.cancel)
            finish(.failure(.init(status >= 400 ? "The page answered \(status), so it was not shown" : "There is no page to show at that address")))
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ w: WKWebView, didReceive c: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Never a password from the person's own store.
        completionHandler(.rejectProtectionSpace, nil)
    }

    @available(macOS 12.0, *)
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    func webView(_ w: WKWebView, didCommit n: WKNavigation!) { shown = true }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { settle() }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { failed(e) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { failed(e) }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { finish(.failure(.init("The page crashed while it was drawn"))) }

    private func failed(_ e: Error) {
        // One navigation giving way to the next one is not a failure.
        guard (e as NSError).code != NSURLErrorCancelled else { return }
        finish(.failure(.init("localhost:\(port) could not be opened: \(e.localizedDescription)")))
    }

    // MARK: - The picture

    /// Loaded; now fonts, pictures and a quiet moment, then full height, then once more,
    /// because the first drawing is what makes lazy parts of a page load.
    private func settle() {
        guard !settling else { return }
        settling = true
        quiet { [weak self] title, height in
            guard let self, let web = self.web else { return }
            if self.full {
                self.cut = height > Self.tallest
                let h = CGFloat(min(max(height, Int(self.size.height)), Self.tallest))
                self.window?.setContentSize(NSSize(width: self.size.width, height: h))
                web.frame = NSRect(x: 0, y: 0, width: self.size.width, height: h)
            }
            self.draw { [weak self] _ in
                self?.quiet { [weak self] again, _ in
                    self?.draw { [weak self] image in
                        guard let self else { return }
                        guard let image else { self.finish(.failure(.init("The page could not be drawn"))); return }
                        self.finish(.success(Shot(image: image, title: again.isEmpty ? title : again, cut: self.cut)))
                    }
                }
            }
        }
    }

    private func draw(_ then: @escaping (CGImage?) -> Void) {
        let c = WKSnapshotConfiguration()
        c.afterScreenUpdates = true
        web?.takeSnapshot(with: c) { image, _ in then(image?.cgImage(forProposedRect: nil, context: nil, hints: nil)) }
    }

    /// Asked from a world of its own, so the page cannot answer in its place.
    private func quiet(_ then: @escaping (String, Int) -> Void) {
        web?.callAsyncJavaScript(Self.settled, arguments: [:], in: nil, in: .defaultClient) { r in
            let o = (try? r.get()) as? [String: Any]
            then(o?["title"] as? String ?? "", (o?["height"] as? NSNumber)?.intValue ?? 0)
        }
    }

    private static let awake = """
    window.requestAnimationFrame = f => setTimeout(() => f(performance.now()), 16);
    window.cancelAnimationFrame = i => clearTimeout(i);
    Object.defineProperty(document, 'visibilityState', { get: () => 'visible' });
    Object.defineProperty(document, 'hidden', { get: () => false });
    """

    private static let settled = """
    const wait = ms => new Promise(r => setTimeout(r, ms));
    const within = (p, ms) => Promise.race([p, wait(ms)]);
    await within(document.fonts.ready, 4000);
    await within(Promise.all([...document.images].filter(i => !i.complete && i.loading !== 'lazy').map(i =>
      new Promise(r => { i.addEventListener('load', r); i.addEventListener('error', r); }))), 4000);
    let last = performance.now();
    const seen = new MutationObserver(() => { last = performance.now(); });
    seen.observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
    const end = performance.now() + 4000;
    while (performance.now() < end && performance.now() - last < 400) await wait(100);
    seen.disconnect();
    for (const a of document.getAnimations()) { try { a.finish(); } catch (e) {} }
    const d = document.documentElement, b = document.body;
    return { title: String(document.title || ''), height: Math.max(d ? d.scrollHeight : 0, b ? b.scrollHeight : 0) };
    """
}
