import SwiftUI
import WebKit

struct WebAudioTrial: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let view = WKWebView(frame: .zero, configuration: config)
        if let url = Bundle.main.url(forResource: "WebAudioTrial", withExtension: "html") {
            view.loadFileURL(url, allowingReadAccessTo: url)
        } else {
            view.loadHTMLString("Falta WebAudioTrial.html en el paquete.", baseURL: nil)
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: ()) {
        view.evaluateJavaScript("stopTrial()")
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.stopLoading()
    }
}
