import SwiftUI
import UIKit
import WebKit

/// WKWebView playing one YouTube video inline (youtube-nocookie IFrame player; see `YouTubeEmbed`
/// and `YouTubePlayerCoordinator` in App/Shared/Canvas/VideoPlayerLayer.swift).
struct YouTubePlayerWebView: UIViewRepresentable {
    let videoId: String
    let onFailure: (YouTubeEmbed.Failure) -> Void

    func makeCoordinator() -> YouTubePlayerCoordinator { YouTubePlayerCoordinator(onFailure: onFailure) }

    func makeUIView(context: Context) -> WKWebView {
        let webView = YouTubeEmbed.makeWebView(coordinator: context.coordinator)
        YouTubeEmbed.load(videoId: videoId, in: webView, onFailure: onFailure)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onFailure = onFailure
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: YouTubePlayerCoordinator) {
        YouTubeEmbed.tearDown(webView)
    }
}
