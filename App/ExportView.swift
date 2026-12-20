import SwiftUI
import WebKit

/// Instagram's own data export page. The user requests and downloads the archive there;
/// a downloaded ZIP is handed to the app. Nothing on the page is clicked automatically.
struct ExportView: UIViewRepresentable {
    let onArchive: (Result<URL, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onArchive) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.customUserAgent = InstagramSession.userAgent
        web.load(URLRequest(url: URL(string: "https://accountscenter.instagram.com/info_and_permissions/dyi/")!))
        return web
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        let onArchive: (Result<URL, Error>) -> Void
        private var target: URL?
        init(_ f: @escaping (Result<URL, Error>) -> Void) { onArchive = f }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.shouldPerformDownload ? .download : .allow)
        }
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let type = response.response.mimeType ?? ""
            decisionHandler(type.contains("zip") || type == "application/octet-stream" ? .download : .allow)
        }
        // Links that open a new window load in the same view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            webView.load(action.request)
            return nil
        }
        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }
        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }
        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
            let file = FileManager.default.temporaryDirectory.appending(path: "instagram-export.zip")
            try? FileManager.default.removeItem(at: file)
            target = file
            completionHandler(file)
        }
        func downloadDidFinish(_ download: WKDownload) {
            if let target { onArchive(.success(target)) }
        }
        func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
            onArchive(.failure(error))
        }
    }
}
