import SwiftUI
import WebKit
import TrackerCore

/// Login happens on instagram.com itself inside a web view: the app never sees the password.
/// Only the session cookies are used afterwards, and they stay in the web view's own storage.
struct LoginView: View {
    let onLoggedIn: () -> Void
    @State private var loading = true
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            LoginWebView(onLoggedIn: onLoggedIn, loading: $loading, failure: $failure)
                .id(attempt)
            if let failure {
                VStack(spacing: 12) {
                    Text("Страница входа не загрузилась").font(.headline)
                    Text(failure).font(.footnote).multilineTextAlignment(.center)
                    Text("Проверьте интернет и VPN.").font(.footnote)
                    Button("Повторить") { self.failure = nil; loading = true; attempt += 1 }
                }
                .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding()
            } else if loading {
                ProgressView("Загрузка Instagram…")
            }
        }
    }
}

private struct LoginWebView: UIViewRepresentable {
    let onLoggedIn: () -> Void
    @Binding var loading: Bool
    @Binding var failure: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(onLoggedIn) { isLoading, message in loading = isLoading; failure = message }
    }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        // The default web view identifier has no Safari part, and Instagram may serve it a blank page.
        web.customUserAgent = InstagramSession.userAgent
        context.coordinator.web = web
        // Instagram can sign in without loading a new page, so watch the cookies as well.
        web.configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        context.coordinator.watchURL(of: web)
        web.load(URLRequest(url: URL(string: "https://www.instagram.com/accounts/login/")!))
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        let onLoggedIn: () -> Void
        weak var web: WKWebView?
        private var done = false
        private var urlWatch: NSKeyValueObservation?

        func watchURL(of web: WKWebView) {
            urlWatch = web.observe(\.url) { [weak self] _, _ in DispatchQueue.main.async { self?.check() } }
        }

        // Links such as "Forgot password" may ask for a new window; open them in the same view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            webView.load(action.request)
            return nil
        }
        let status: (Bool, String?) -> Void
        init(_ f: @escaping () -> Void, status: @escaping (Bool, String?) -> Void) {
            onLoggedIn = f
            self.status = status
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { status(false, nil); check() }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            fail(error)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail(error) }

        private func fail(_ error: Error) {
            // A cancelled load means another navigation replaced it, which is not a failure.
            if (error as NSError).code != NSURLErrorCancelled { status(false, error.localizedDescription) }
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { check() }

        private func check() {
            guard !done, let store = web?.configuration.websiteDataStore.httpCookieStore else { return }
            store.getAllCookies { [weak self] cookies in
                // The session cookie can appear while Instagram still shows a code or a security check.
                guard let self, !self.done, let path = self.web?.url?.path,
                      !InstagramPage.isLogin(path), !InstagramPage.isChallenge(path) else { return }
                let names = Set(cookies.filter { $0.domain.contains("instagram.com") }.map(\.name))
                if names.contains("sessionid"), names.contains("ds_user_id") {
                    self.done = true
                    DispatchQueue.main.async { self.onLoggedIn() }
                }
            }
        }
    }
}

enum InstagramSession {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    /// The numeric id of the signed-in account, or nil when there is no session.
    static func userID() async -> String? {
        let ig = await WKWebsiteDataStore.default().httpCookieStore.allCookies().filter { $0.domain.contains("instagram.com") }
        guard ig.contains(where: { $0.name == "sessionid" }) else { return nil }
        return ig.first(where: { $0.name == "ds_user_id" })?.value
    }

    static func logout() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                               for: records.filter { $0.displayName.contains("instagram") })
    }

    /// A refused request, with enough detail to tell which step failed. Contains no cookies.
    struct Failure: LocalizedError {
        let step: String
        let status: Int
        let message: String
        let cause: Error
        var errorDescription: String? {
            "\(cause.localizedDescription)\n[\(step): HTTP \(status) \(message)]"
        }
    }

    private static func get(_ url: URL, _ step: String, _ page: InstagramPage) async throws -> Data {
        let r = try await page.fetch(url)
        do {
            try Instagram.check(status: r.status, body: r.data)
            if InstagramPage.isLogin(r.path) { throw Instagram.APIError.notLoggedIn }
            if InstagramPage.isChallenge(r.path) { throw Instagram.APIError.checkpoint }
        } catch {
            // Say what answered: after a redirect the status belongs to another page.
            let json = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any]
            var note = json?["message"] as? String ?? (r.data.isEmpty ? "пустой ответ" : json == nil ? "не JSON" : "")
            if r.path != url.path(percentEncoded: true) { note += ", ответила страница \(r.path)" }
            throw Failure(step: step, status: r.status, message: note, cause: error)
        }
        return r.data
    }

    /// Downloads the full follower list. Pauses between pages to stay below Instagram's rate limits.
    /// `username` is nil when the page does not show it.
    static func fetchFollowers(firstPages: Int? = nil, stopAbove: Int? = nil, progress: @escaping @MainActor (Int) -> Void) async throws -> (userID: String, username: String?, list: [Follower]) {
        guard let id = await userID() else { throw Instagram.APIError.notLoggedIn }
        let web = await InstagramPage()
        try await web.open()
        let username = await web.username(of: id)
        var got = 0
        let page: (String?) async throws -> Instagram.Page = { cursor in
            try Task.checkCancellation()
            if cursor != nil { try await Task.sleep(nanoseconds: UInt64.random(in: 1_200_000_000...2_500_000_000)) }
            let page = try Instagram.parseFollowersPage(try await get(Instagram.followersURL(userID: id, maxID: cursor), "подписчики", web))
            got += page.users.count
            if let stopAbove, got > stopAbove { throw Instagram.APIError.largeAccount(stopAbove) }
            await progress(got)
            return page
        }
        let list: [Follower]
        if let firstPages { list = try await Instagram.loadFirst(pages: firstPages, fetch: page) }
        else { list = try await Instagram.loadAll(fetch: page) }
        return (id, username, list)
    }
}

/// An instagram.com page kept off screen. API calls run inside it as ordinary same-site requests,
/// with the browser's own cookies and headers.
@MainActor
final class InstagramPage: NSObject, WKNavigationDelegate {
    private let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    private var waiting: CheckedContinuation<Void, Error>?

    func open() async throws {
        web.navigationDelegate = self
        web.customUserAgent = InstagramSession.userAgent
        var request = URLRequest(url: URL(string: "https://www.instagram.com/")!)
        request.timeoutInterval = 30
        try await withCheckedThrowingContinuation { c in
            waiting = c
            web.load(request)
        }
        // Instagram may send a signed-out or flagged session elsewhere; no API call is needed to see that.
        let path = web.url?.path ?? ""
        if Self.isLogin(path) { throw Instagram.APIError.notLoggedIn }
        if Self.isChallenge(path) { throw Instagram.APIError.checkpoint }
    }

    nonisolated static func isLogin(_ path: String) -> Bool { path.hasPrefix("/accounts/login") }
    nonisolated static func isChallenge(_ path: String) -> Bool {
        path.hasPrefix("/challenge") || path.hasPrefix("/auth_platform") || path.hasPrefix("/accounts/suspended")
    }

    /// Calls the Objective-C method directly. The Swift version of callAsyncJavaScript needs libswiftWebKit.dylib,
    /// which the iOS 18.5 simulator does not have: the app was killed at launch there.
    private func run(_ script: String, _ arguments: [String: Any]) async throws -> Any? {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Any?, Error>) in
            web.__callAsyncJavaScript(script, arguments: arguments, inFrame: nil, in: .defaultClient) { value, error in
                if let error { c.resume(throwing: error) } else { c.resume(returning: value) }
            }
        }
    }

    /// The name the page gives for this exact id, if any.
    func username(of id: String) async -> String? {
        let script = """
        const html = document.documentElement.innerHTML;
        const m = html.match(new RegExp('"(?:id|pk)":"' + id + '"[^{}]*?"username":"([\\\\w.]+)"'))
            || html.match(new RegExp('"username":"([\\\\w.]+)"[^{}]*?"(?:id|pk)":"' + id + '"'));
        return m ? m[1] : null;
        """
        return (try? await run(script, ["id": id])) as? String
    }

    struct Response {
        let status: Int
        let data: Data
        /// Path that finally answered, after redirects.
        let path: String
    }

    func fetch(_ url: URL) async throws -> Response {
        let script = """
        const id = document.documentElement.innerHTML.match(/"APP_ID":"(\\d+)"/);
        const csrf = document.cookie.match(/csrftoken=([^;]+)/);
        const stop = new AbortController();
        setTimeout(() => stop.abort(), 30000);
        const r = await fetch(path, {credentials: "include", signal: stop.signal, headers: {
            "X-IG-App-ID": id ? id[1] : fallbackID,
            "X-CSRFToken": csrf ? csrf[1] : "",
            "X-Requested-With": "XMLHttpRequest"}});
        return [r.status, await r.text(), new URL(r.url).pathname];
        """
        // Path and query exactly as built, including the trailing slash Instagram requires.
        let address = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let path = address.percentEncodedPath + (address.percentEncodedQuery.map { "?" + $0 } ?? "")
        let result = try await run(script, ["path": path, "fallbackID": Instagram.appID])
        guard let parts = result as? [Any], parts.count == 3,
              let status = parts[0] as? Int, let body = parts[1] as? String, let final = parts[2] as? String else {
            throw Instagram.APIError.badResponse("пустой ответ страницы")
        }
        return Response(status: status, data: Data(body.utf8), path: final)
    }

    private func finish(_ error: Error?) {
        guard let c = waiting else { return }
        waiting = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(Instagram.APIError.badResponse("страница закрылась из-за нехватки памяти"))
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(error) }
}
