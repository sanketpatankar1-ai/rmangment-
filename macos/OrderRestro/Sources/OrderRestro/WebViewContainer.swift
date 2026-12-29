import SwiftUI
import WebKit
import AppKit

final class WebViewController: ObservableObject {
    weak var webView: WKWebView?

    func reload() {
        webView?.reload()
    }

    func navigate(to urlString: String) {
        guard let url = URL(string: urlString) else { return }
        webView?.load(URLRequest(url: url))
    }

    func printCurrentPage() {
        guard let webView else { return }
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        let op = webView.printOperation(with: printInfo)
        if let window = webView.window {
            op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            op.run()
        }
    }
}

struct WebViewContainer: NSViewRepresentable {
    let urlString: String
    let isEmbedded: Bool
    @ObservedObject var controller: WebViewController
    var onLoadError: (String) -> Void
    var onLoadSuccess: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")

        // Bridge window.print() (including inside hidden receipt/KOT iframes) to native macOS NSPrintOperation.
        let printScriptSource = """
        (function() {
            if (window.__orderRestroPrintPatched) return;
            window.__orderRestroPrintPatched = true;
            window.print = function() {
                try {
                    window.webkit.messageHandlers.orderrestroPrint.postMessage({
                        href: window.location.href
                    });
                } catch (e) {}
            };
        })();
        """
        let printScript = WKUserScript(source: printScriptSource, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(printScript)
        config.userContentController.add(context.coordinator, name: "orderrestroPrint")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false

        controller.webView = webView
        clearStaleCacheIfVersionChanged(dataStore: config.websiteDataStore)

        if let url = URL(string: urlString) {
            context.coordinator.lastLoadedUrl = urlString
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastLoadedUrl != urlString, let url = URL(string: urlString) {
            context.coordinator.lastLoadedUrl = urlString
            webView.load(URLRequest(url: url))
        }
    }

    private func clearStaleCacheIfVersionChanged(dataStore: WKWebsiteDataStore) {
        let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "dev"
        let stampUrl = AppConfig.configDir.appendingPathComponent("webview-cache.version")
        let previous = (try? String(contentsOf: stampUrl, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard previous != version else { return }

        let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeServiceWorkerRegistrations]
        dataStore.removeData(ofTypes: types, modifiedSince: .distantPast) {
            try? FileManager.default.createDirectory(at: AppConfig.configDir, withIntermediateDirectories: true)
            try? version.write(to: stampUrl, atomically: true, encoding: .utf8)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: WebViewContainer
        var lastLoadedUrl: String?

        init(_ parent: WebViewContainer) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.onLoadSuccess()
            }
            if parent.isEmbedded {
                fillSetupTokenIfNeeded(in: webView)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.parent.onLoadError(error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.parent.onLoadError(error.localizedDescription)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "orderrestroPrint",
                  let webView = message.webView else { return }

            // If window.print() was called from an embedded receipt/KOT iframe, load & print that URL in an offscreen WKWebView
            // so the receipt prints cleanly at receipt dimensions instead of printing the entire POS dashboard.
            if let body = message.body as? [String: Any],
               let href = body["href"] as? String,
               let targetUrl = URL(string: href),
               let mainUrl = webView.url,
               href != mainUrl.absoluteString,
               (href.contains("/receipt") || href.contains("/kot")) {
                printUrlInOffscreenWebView(targetUrl, hostWindow: webView.window, dataStore: webView.configuration.websiteDataStore)
                return
            }

            let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
            printInfo.horizontalPagination = .fit
            printInfo.verticalPagination = .automatic
            let op = webView.printOperation(with: printInfo)
            if let window = webView.window {
                op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
            } else {
                op.run()
            }
        }

        private var offscreenPrintHelper: OffscreenPrintHelper?

        private func printUrlInOffscreenWebView(_ url: URL, hostWindow: NSWindow?, dataStore: WKWebsiteDataStore) {
            let helper = OffscreenPrintHelper(url: url, hostWindow: hostWindow, dataStore: dataStore) { [weak self] in
                self?.offscreenPrintHelper = nil
            }
            self.offscreenPrintHelper = helper
            helper.start()
        }

        private func fillSetupTokenIfNeeded(in webView: WKWebView) {
            guard let pageUrl = webView.url,
                  let host = pageUrl.host?.lowercased(),
                  host == "localhost" || host == "127.0.0.1",
                  pageUrl.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).hasSuffix("signup") else {
                return
            }
            let tokenFile = ServerPaths.setupTokenPath
            guard let token = try? String(contentsOf: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                  token.count >= 16,
                  token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                return
            }
            let js = """
            (function(){
              var n=0,t=setInterval(function(){
                var el=document.getElementById('setupToken');
                if(el&&!el.value){
                  var set=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set;
                  set.call(el,'\(token)');
                  el.dispatchEvent(new Event('input',{bubbles:true}));
                  clearInterval(t);
                } else if(el||++n>40){ clearInterval(t); }
              },250);
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
    }
}

@MainActor
private final class OffscreenPrintHelper: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private let url: URL
    private weak var hostWindow: NSWindow?
    private let onComplete: () -> Void

    init(url: URL, hostWindow: NSWindow?, dataStore: WKWebsiteDataStore, onComplete: @escaping () -> Void) {
        self.url = url
        self.hostWindow = hostWindow
        self.onComplete = onComplete

        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        self.webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 380, height: 600), configuration: config)
        super.init()
        self.webView.navigationDelegate = self
    }

    func start() {
        webView.load(URLRequest(url: url))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        let op = webView.printOperation(with: printInfo)
        if let window = hostWindow {
            op.runModal(for: window, delegate: self, didRun: #selector(printOperationDidRun(_:success:contextInfo:)), contextInfo: nil)
        } else {
            op.run()
            onComplete()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onComplete()
    }

    @objc private func printOperationDidRun(_ printOperation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        onComplete()
    }
}
