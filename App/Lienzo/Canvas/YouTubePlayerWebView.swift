import AppKit
import SwiftUI
import WebKit

/// WKWebView playing one YouTube video (see `YouTubeEmbed` and `YouTubePlayerCoordinator` in
/// App/Shared/Canvas/VideoPlayerLayer.swift).
struct YouTubePlayerWebView: NSViewRepresentable {
    let videoId: String
    let onFailure: (YouTubeEmbed.Failure) -> Void

    func makeCoordinator() -> YouTubePlayerCoordinator { YouTubePlayerCoordinator(onFailure: onFailure) }

    func makeNSView(context: Context) -> WKWebView {
        let webView = YouTubeEmbed.makeWebView(coordinator: context.coordinator)
        YouTubeEmbed.load(videoId: videoId, in: webView, onFailure: onFailure)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.onFailure = onFailure
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: YouTubePlayerCoordinator) {
        YouTubeEmbed.tearDown(webView)
    }
}
