import UIKit
import WebKit

/// Shows the waiting room's page. It is see-through until the page says that there is a line, so someone who can
/// go straight on only sees a spinner, and only when that takes a moment.
final class InlineViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    enum Answer: Equatable {
        case admitted(pass: String, seconds: TimeInterval)
        case open, closed, unavailable
    }

    /// What the page tells us. The messages are in src/room/app.ts.
    struct Message: Decodable {
        let type: String
        let pass: String?
        let seconds: TimeInterval?
    }

    private let address: URL
    private let patience: TimeInterval
    private var done: ((Answer) -> Void)?
    private var giveUp: Timer?
    private(set) var shown = false
    private(set) var web: WKWebView!
    private let content = UIView()
    private let spinner = UIActivityIndicatorView(style: .large)

    init(address: URL, patience: TimeInterval = 10, done: @escaping (Answer) -> Void) {
        self.address = address
        self.patience = patience
        self.done = done
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        // The page is always light.
        overrideUserInterfaceStyle = .light
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let setup = WKWebViewConfiguration()
        setup.userContentController.add(Ear(self), name: "InlineApp")
        web = WKWebView(frame: .zero, configuration: setup)
        web.navigationDelegate = self
        web.uiDelegate = self

        let close = UIButton(type: .system)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold)), for: .normal)
        close.tintColor = .black
        close.accessibilityLabel = NSLocalizedString("Close", bundle: Bundle(for: UIApplication.self), comment: "")
        close.addAction(UIAction { [weak self] _ in self?.settle(.closed) }, for: .touchUpInside)

        content.alpha = 0
        // Not only see-through: VoiceOver would still read it.
        content.accessibilityElementsHidden = true
        for (inside, outside) in [(content, view!), (spinner, view!), (web, content), (close, content)] as [(UIView, UIView)] {
            inside.translatesAutoresizingMaskIntoConstraints = false
            outside.addSubview(inside)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: safe.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            close.topAnchor.constraint(equalTo: content.topAnchor),
            close.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            close.widthAnchor.constraint(equalToConstant: 48),
            close.heightAnchor.constraint(equalToConstant: 48),
            web.topAnchor.constraint(equalTo: close.bottomAnchor),
            web.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        load()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            if let self, !self.shown { self.spinner.startAnimating() }
        }
        giveUp = Timer.scheduledTimer(withTimeInterval: patience, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle(.unavailable) }
        }
    }

    private func load() {
        var page = URLComponents(url: address, resolvingAgainstBaseURL: false)!
        page.queryItems = [URLQueryItem(name: "app", value: "1")]
        web.load(URLRequest(url: page.url!))
    }

    private func show() {
        guard !shown else { return }
        shown = true
        giveUp?.invalidate()
        spinner.stopAnimating()
        content.accessibilityElementsHidden = false
        UIView.animate(withDuration: 0.15) {
            self.view.backgroundColor = .white
            self.content.alpha = 1
        }
        UIAccessibility.post(notification: .screenChanged, argument: web)
    }

    /// Gives the answer once, and leaves.
    private func settle(_ answer: Answer) {
        guard let done else { return }
        self.done = nil
        giveUp?.invalidate()
        web?.stopLoading()
        guard presentingViewController != nil, !isBeingDismissed else { return done(answer) }
        // Answered after it is gone, so the app can show something of its own straight away.
        dismiss(animated: shown) { done(answer) }
    }

    /// The app itself may close what is on the screen.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        DispatchQueue.main.async { if self.presentingViewController == nil { self.settle(.closed) } }
    }

    // MARK: What the page says

    func hear(_ text: String) {
        guard let message = try? JSONDecoder().decode(Message.self, from: Data(text.utf8)) else { return }
        switch message.type {
        case "waiting": show()
        case "admitted":
            if let pass = message.pass, !pass.isEmpty, let seconds = message.seconds { settle(.admitted(pass: pass, seconds: seconds)) }
        case "open": settle(.open)
        case "unavailable": settle(.unavailable)
        default: break
        }
    }

    /// The web view holds on to whoever listens, so it gets this instead of the whole screen.
    private final class Ear: NSObject, WKScriptMessageHandler {
        private weak var page: InlineViewController?
        init(_ page: InlineViewController) { self.page = page }

        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.frameInfo.isMainFrame, let text = message.body as? String { page?.hear(text) }
        }
    }

    // MARK: Loading

    /// Only the waiting room opens here. Any other link opens in the browser.
    func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, let frame = action.targetFrame, !frame.isMainFrame || isHome(url) else {
            if let url = action.request.url, ["https", "mailto"].contains(url.scheme) { UIApplication.shared.open(url) }
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    private func isHome(_ url: URL) -> Bool { url.scheme == address.scheme && url.host == address.host && url.port == address.port }

    func webView(_: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let failed = response.isForMainFrame && ((response.response as? HTTPURLResponse)?.statusCode ?? 200) >= 400
        decisionHandler(failed ? .cancel : .allow)
        if failed { loadingFailed() }
    }

    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        // Stopped by the checks above, which take care of it themselves.
        if (error as NSError).domain != "WebKitErrorDomain", (error as? URLError)?.code != .cancelled { loadingFailed() }
    }

    private func loadingFailed() {
        guard shown else { return settle(.unavailable) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.done != nil { self?.load() }
        }
    }

    /// iOS may stop the page to save memory. Loading it again gives back the same place.
    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        load()
    }
}
