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
        // The default web view identifier has no Safari part, and Instagram may serve it a blank page.
        web.customUserAgent = InstagramSession.userAgent
        context.coordinator.web = web
        // Instagram can sign in without loading a new page, so watch the cookies as well.
        web.configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        web.load(URLRequest(url: URL(string: "https://www.instagram.com/accounts/login/")!))
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        let onLoggedIn: () -> Void
        weak var web: WKWebView?
        private var done = false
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
                guard let self, !self.done else { return }
                let names = Set(cookies.filter { $0.domain.contains("instagram.com") }.map(\.name))
                if names.contains("sessionid"), names.contains("ds_user_id") {
                    self.done = true
                    DispatchQueue.main.async { self.onLoggedIn() }
                }
            }
        }
    }
}

struct IGCredentials {
    let userID: String
    let csrf: String
    let cookieHeader: String
}

enum InstagramSession {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static func credentials() async -> IGCredentials? {
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let ig = all.filter { $0.domain.contains("instagram.com") }
        guard let uid = ig.first(where: { $0.name == "ds_user_id" })?.value,
              ig.contains(where: { $0.name == "sessionid" }) else { return nil }
        let csrf = ig.first(where: { $0.name == "csrftoken" })?.value ?? ""
        let header = ig.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        return IGCredentials(userID: uid, csrf: csrf, cookieHeader: header)
    }

    static func logout() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                               for: records.filter { $0.displayName.contains("instagram") })
    }

    private static func request(_ url: URL, _ c: IGCredentials) -> URLRequest {
        var r = URLRequest(url: url)
        r.timeoutInterval = 30
        // Send exactly the web view's cookies; otherwise URLSession mixes in its own.
        r.httpShouldHandleCookies = false
        r.setValue(c.cookieHeader, forHTTPHeaderField: "Cookie")
        r.setValue(c.csrf, forHTTPHeaderField: "X-CSRFToken")
        r.setValue(Instagram.appID, forHTTPHeaderField: "X-IG-App-ID")
        r.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        r.setValue("https://www.instagram.com/", forHTTPHeaderField: "Referer")
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return r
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

    private static func get(_ url: URL, _ step: String, _ c: IGCredentials) async throws -> Data {
        let (data, resp) = try await URLSession.shared.data(for: request(url, c))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        do { try Instagram.check(status: status, body: data) } catch {
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw Failure(step: step, status: status, message: json?["message"] as? String ?? "", cause: error)
        }
        return data
    }

    /// Downloads the full follower list. Pauses between pages to stay below Instagram's rate limits.
    static func fetchFollowers(progress: @escaping @MainActor (Int, Int) -> Void) async throws -> (profile: Instagram.Profile, list: [Follower]) {
        guard let c = await InstagramSession.credentials() else { throw Instagram.APIError.notLoggedIn }
        let profile = try Instagram.parseProfile(try await get(Instagram.profileURL(userID: c.userID), "профиль", c))
        var got = 0
        let list = try await Instagram.loadAll { cursor in
            if cursor != nil { try await Task.sleep(nanoseconds: UInt64.random(in: 1_200_000_000...2_500_000_000)) }
            let page = try Instagram.parseFollowersPage(try await get(Instagram.followersURL(userID: c.userID, maxID: cursor), "подписчики", c))
            got += page.users.count
            await progress(got, profile.followers)
            return page
        }
        return (profile, list)
    }
}
