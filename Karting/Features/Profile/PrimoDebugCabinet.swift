import SwiftUI
import WebKit

struct PrimoDebugCabinet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser: WKWebView?
    @State private var log = PrimoDebugLog()
    @State private var canGoBack = false
    @State private var loading = true
    @State private var needsSignIn = false
    let cookies: [HTTPCookie]

    var body: some View {
        NavigationStack {
            PrimoDebugWebView(cookies: cookies, log: log, browser: $browser, canGoBack: $canGoBack,
                              loading: $loading, needsSignIn: $needsSignIn)
                .overlay {
                    if needsSignIn {
                        ContentUnavailableView("Кабинет Primo запросил вход", systemImage: "person.crop.circle.badge.exclamationmark",
                                               description: Text("Закройте кабинет и войдите заново через профиль Primo."))
                            .background(.background)
                    }
                }
                .overlay(alignment: .top) {
                    if loading {
                        ProgressView().padding(.top).allowsHitTesting(false)
                    }
                }
                .navigationTitle("Веб-кабинет Primo")
                .navigationBarTitleDisplayMode(.inline)
                .modifier(DebugOptionsToolbar(report: { log.report() }))
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button("Назад", systemImage: "chevron.left") { browser?.goBack() }
                            .disabled(!canGoBack)
                        Button("Главная", systemImage: "house") { browser?.load(PrimoDebugWebView.home) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                }
        }
        .privacySensitive()
    }
}

@MainActor
private final class PrimoDebugLog {
    private static let maxEntries = 160
    private var entries: [String] = []
    private var received = 0

    func report() -> String {
        (["Primo web cabinet · network diagnostics", "Events: \(received) · showing last \(entries.count)"] + entries).joined(separator: "\n")
    }

    func append(kind: String, url: URL, metadata: [String: Any] = [:]) {
        guard PrimoDebugWebView.isCabinetURL(url) else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.map(\.name) ?? []
        let method = metadata["method"] as? String ?? ""
        let status = metadata["status"] as? Int ?? 0
        let elapsed = metadata["ms"] as? Int ?? -1
        let fields = [
            keys(query + (metadata["query"] as? [String] ?? []), label: "query"),
            keys(metadata["fields"] as? [String] ?? [], label: "form"),
            keys(metadata["response"] as? [String] ?? [], label: "json")
        ]
        let knownMethods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
        var parts = [kind]
        if knownMethods.contains(method) { parts.append(method) }
        parts.append(url.path)
        if (100...599).contains(status) { parts.append("HTTP \(status)") }
        if (0...600_000).contains(elapsed) { parts.append("\(elapsed) ms") }
        parts.append(contentsOf: fields.compactMap { $0 })
        append(parts.joined(separator: " · "))
    }

    func append(_ description: String) {
        received += 1
        entries.append("\(received). \(description)")
        if entries.count > Self.maxEntries { entries.removeFirst(entries.count - Self.maxEntries) }
    }

    private func keys(_ raw: [String], label: String) -> String? {
        let clean = Set(raw.prefix(30).filter { key in
            key.range(of: #"^[A-Za-z][A-Za-z0-9_]{0,39}$"#, options: .regularExpression) != nil
                && key.range(of: #"password|passcode|pwd|token|secret|authorization|cookie|session|email|phone|credential|phpseSSID"#,
                             options: [.regularExpression, .caseInsensitive]) == nil
        }).sorted()
        return clean.isEmpty ? nil : "\(label) [\(clean.joined(separator: ", "))]"
    }
}

private struct PrimoDebugWebView: UIViewRepresentable {
    private static let host = "www.apex-timing.com"
    private static let handler = "primoNetwork"
    private static let homeURL = URL(string: "https://www.apex-timing.com/gokarts/leaderboards.php?center=51")!
    static var home: URLRequest { URLRequest(url: homeURL) }

    let cookies: [HTTPCookie]
    let log: PrimoDebugLog
    @Binding var browser: WKWebView?
    @Binding var canGoBack: Bool
    @Binding var loading: Bool
    @Binding var needsSignIn: Bool

    static func isCabinetURL(_ url: URL) -> Bool {
        isApexURL(url) && url.path.range(of: #"^/gokarts/(?:[A-Za-z_-]+/)*[A-Za-z_-]+\.php$"#, options: .regularExpression) != nil
    }

    private static func isApexURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == host && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: Self.handler)
        config.userContentController.addUserScript(WKUserScript(source: Self.diagnosticScript, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true))
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        context.coordinator.open(webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: handler)
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let view: PrimoDebugWebView
        private var opening: Task<Void, Never>?

        init(_ view: PrimoDebugWebView) { self.view = view }

        func open(_ webView: WKWebView) {
            opening = Task { @MainActor in
                for cookie in view.cookies {
                    await webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
                    guard !Task.isCancelled else { return }
                }
                view.browser = webView
                webView.load(PrimoDebugWebView.home)
            }
        }

        func stop() { opening?.cancel() }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == PrimoDebugWebView.handler, message.frameInfo.isMainFrame,
                  let frame = message.frameInfo.request.url, PrimoDebugWebView.isCabinetURL(frame),
                  let data = message.body as? [String: Any], let path = data["path"] as? String, path.count <= 160,
                  let url = URL(string: path, relativeTo: PrimoDebugWebView.homeURL),
                  let kind = data["kind"] as? String, ["XHR", "Fetch"].contains(kind) else { return }
            view.log.append(kind: kind, url: url, metadata: data)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, PrimoDebugWebView.isApexURL(url) else { return .cancel }
            if url.path == "/gokarts/login.php" {
                if action.targetFrame?.isMainFrame != false { view.needsSignIn = true }
                view.log.append("Login page intercepted · sign in through the native Primo profile")
                view.loading = false
                return .cancel
            }
            guard action.targetFrame == nil else { return .allow }
            webView.load(action.request)
            return .cancel
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard let url = response.response.url, PrimoDebugWebView.isApexURL(url) else { return .cancel }
            if response.isForMainFrame, let http = response.response as? HTTPURLResponse {
                view.log.append(kind: "Page", url: url, metadata: ["status": http.statusCode])
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            view.loading = true
            view.needsSignIn = false
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            view.loading = false
            view.canGoBack = webView.canGoBack
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            fail(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            fail(error)
        }

        private func fail(_ error: any Error) {
            view.loading = false
            if let failure = error as? URLError, failure.code != .cancelled {
                view.log.append("Navigation error · URL error \(failure.errorCode)")
            }
        }
    }
}

private extension PrimoDebugWebView {
    static let diagnosticScript = #"""
        if (location.origin === "https://www.apex-timing.com" && location.pathname.startsWith("/gokarts/")) {
            const routes = /^\/gokarts\/(?:[A-Za-z_-]+\/)*[A-Za-z_-]+\.php$/;
            const auth = /login|logout|password|token|session|forgot|register|kiosk/i;
            const safe = /^[A-Za-z][A-Za-z0-9_]{0,39}$/;
            const privateField = /password|passcode|pwd|token|secret|authorization|cookie|session|email|phone|credential|phpseSSID/i;
            const safeKeys = keys => [...new Set(keys)].filter(key => safe.test(key) && !privateField.test(key)).slice(0, 30);
            const endpoint = input => {
                const url = new URL(input, location.href);
                return url.origin === location.origin && routes.test(url.pathname) ? url : null;
            };
            const requestKeys = body => {
                if (body instanceof URLSearchParams || body instanceof FormData) return safeKeys(body.keys());
                if (typeof body !== "string" || body.length > 65536) return [];
                if (body.trim().startsWith("{")) {
                    try { return safeKeys(Object.keys(JSON.parse(body))); } catch { return []; }
                }
                return body.includes("=") ? safeKeys(new URLSearchParams(body).keys()) : [];
            };
            const shape = value => {
                const root = Array.isArray(value) ? value.find(item => item && typeof item === "object") : value;
                return root && typeof root === "object" ? safeKeys(Object.keys(root)) : [];
            };
            const send = (kind, url, method, status, started, fields, response = []) => {
                try {
                    window.webkit.messageHandlers.primoNetwork.postMessage({
                        kind, method, path: url.pathname, status, ms: Math.round(performance.now() - started),
                        query: auth.test(url.pathname) ? [] : safeKeys(url.searchParams.keys()), fields, response
                    });
                } catch {}
            };

            const opener = XMLHttpRequest.prototype.open;
            const sender = XMLHttpRequest.prototype.send;
            const requests = new WeakMap();
            XMLHttpRequest.prototype.open = function(method, input) {
                const result = opener.apply(this, arguments);
                try {
                    const url = endpoint(input);
                    if (url) requests.set(this, {url, method: String(method).toUpperCase()});
                    else requests.delete(this);
                } catch {}
                return result;
            };
            XMLHttpRequest.prototype.send = function(body) {
                const request = requests.get(this);
                if (request) {
                    const started = performance.now();
                    const canInspect = !auth.test(request.url.pathname);
                    let fields = [];
                    if (canInspect) {
                        try { fields = requestKeys(body); } catch {}
                    }
                    this.addEventListener("loadend", () => {
                        let response = [];
                        try {
                            if (canInspect && this.responseType === "json") {
                                response = shape(this.response);
                            } else if (canInspect && (!this.responseType || this.responseType === "text") &&
                                       /json/i.test(this.getResponseHeader("Content-Type") ?? "")) {
                                const text = this.responseText;
                                if (text.length <= 262144) response = shape(JSON.parse(text));
                            }
                        } catch {}
                        send("XHR", request.url, request.method, this.status, started, fields, response);
                    }, {once: true});
                }
                return sender.apply(this, arguments);
            };

            const originalFetch = window.fetch;
            window.fetch = function(input, options) {
                const pending = originalFetch.apply(this, arguments);
                try {
                    const request = input instanceof Request ? input : null;
                    const url = endpoint(request ? request.url : input);
                    if (url) {
                        const method = String(options?.method ?? request?.method ?? "GET").toUpperCase();
                        const fields = auth.test(url.pathname) ? [] : requestKeys(options?.body);
                        const started = performance.now();
                        pending.then(result => send("Fetch", url, method, result.status, started, fields),
                                     () => send("Fetch", url, method, 0, started, fields));
                    }
                } catch {}
                return pending;
            };
        }
        """#
}
