import LienzoCore
import SwiftUI

/// Display helpers shared by link and video cards.
enum LinkDisplay {
    /// Host without `www.` ("example.com"), or nil for URLs without a host.
    static func domain(of urlString: String?) -> String? {
        guard let urlString, let host = URL(string: urlString)?.host, !host.isEmpty else { return nil }
        return host.lowercased().hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Title to show for a link/video card: its title, else the URL without scheme.
    static func title(of content: ItemContent, fallback: String) -> String {
        if let title = content.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        guard let url = content.url, !url.isEmpty else { return fallback }
        var trimmed = url
        for prefix in ["https://", "http://"] where trimmed.lowercased().hasPrefix(prefix) {
            trimmed = String(trimmed.dropFirst(prefix.count))
        }
        if trimmed.lowercased().hasPrefix("www.") { trimmed = String(trimmed.dropFirst(4)) }
        return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    }

    /// Preview image URL of a link card (og:image), if it is a valid http(s) URL.
    static func previewURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    /// Thumbnail of a YouTube card: stored `imageURL`, else the standard thumbnail of the video id.
    static func videoThumbnailURL(_ content: ItemContent) -> URL? {
        if let stored = previewURL(content.imageURL) { return stored }
        let id = content.videoId ?? content.url.flatMap(YouTube.videoId(from:))
        return id.flatMap { URL(string: YouTube.thumbnailURL($0)) }
    }

    /// True for links to PDF files (`contentType` written by the preview; a `.pdf` URL while loading).
    static func isPDF(_ content: ItemContent) -> Bool {
        if let type = content.contentType?.lowercased() { return type.hasPrefix("application/pdf") }
        guard let url = content.url, let path = URL(string: url)?.path.lowercased() else { return false }
        return path.hasSuffix(".pdf") || (ArXiv.paperId(from: url) != nil && ArXiv.isPDF(url))
    }

    /// "YouTube · <channel>" (older cards kept the channel in `summary`).
    static func videoSource(_ content: ItemContent) -> String {
        let channel = [content.channel, content.summary]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return channel.map { "YouTube · \($0)" } ?? "YouTube"
    }

    /// First non-nil source that has not failed (in this view or in the image pipeline).
    static func firstUsable(_ candidates: [URL?], excluding failed: Set<URL>) -> URL? {
        candidates.lazy.compactMap { $0 }.first { !failed.contains($0) && !ImagePipeline.shared.hasFailed($0) }
    }

    /// Aspect ratio (width / height) of link preview images (Open Graph recommends 1.91:1; the core
    /// estimates `w * 0.52` for the image area).
    static let previewAspectRatio: CGFloat = 1.91
}

/// Link card: preview image, site and domain, title and summary. Double-click opens the browser
/// (handled by the card chrome). Auto height: the card is measured after rendering.
///
/// The image is the stored copy (`imageAssetId`, works offline and after a `.lienzo` import), else the
/// remote `imageURL`; without an image the site icon (`iconAssetId`) is drawn next to the title. PDFs
/// show the top of their rendered first page. While the preview loads (`isLoading`) the image area shows
/// a loading state, so the card appears at once with its final shape.
struct LinkCardView: View {
    let itemId: String
    let content: ItemContent
    let preview: LinkPreviewInfo?
    let width: CGFloat
    let scale: CGFloat
    var isLoading = false

    /// Larger than a note's text (13), so the title leads the card.
    static let titleSize: CGFloat = 16

    /// Image sources that failed to load (the next candidate is tried).
    @State private var failedSources: Set<URL> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let source = imageSource {
                imageArea(source)
            } else if isLoading {
                loadingArea
            }
            VStack(alignment: .leading, spacing: 5) {
                if let icon = iconSource {
                    HStack(alignment: .top, spacing: 10) {
                        siteIcon(icon)
                        VStack(alignment: .leading, spacing: 3) {
                            siteLine(glyph: false)
                            title
                        }
                    }
                } else {
                    siteLine(glyph: true)
                    title
                }
                if let summary = content.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let domain = LinkDisplay.domain(of: content.url) {
                    HStack(spacing: 3) {
                        Text(domain)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.selection)
                }
            }
            .padding(Theme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, minHeight: CardMetrics.minAutoHeight, alignment: .topLeading)
    }

    private var isPDF: Bool { LinkDisplay.isPDF(content) }

    /// Stored preview first, then the remote image it came from.
    private var imageSource: URL? {
        LinkDisplay.firstUsable([preview?.imageFile, LinkDisplay.previewURL(content.imageURL)], excluding: failedSources)
    }

    /// The site icon, only for cards without a preview image.
    private var iconSource: URL? {
        guard imageSource == nil, !isLoading else { return nil }
        return LinkDisplay.firstUsable([preview?.iconFile], excluding: failedSources)
    }

    private func imageArea(_ source: URL) -> some View {
        Color.primary.opacity(0.04)
            .aspectRatio(LinkDisplay.previewAspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                PipelineImage(url: source, maxPixel: ImagePipeline.pixelSize(forPoints: width * max(1, min(scale, 2))),
                              loadedAccessibilityID: AccessibilityID.cardPreviewImage(itemId)) {
                    Spinner(color: Theme.secondaryText.opacity(0.6))
                } failure: {
                    Color.clear.onAppear { failedSources.insert(source) }
                }
                // A PDF shows the top of its first page (title, authors), a picture its center.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isPDF ? .top : .center)
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if isPDF {
                    Text("PDF")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.red.opacity(0.85)))
                        .padding(8)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.cardBorder).frame(height: 0.5) }
    }

    /// Same shape as the image area, so the card does not jump when a preview image arrives.
    private var loadingArea: some View {
        Color.primary.opacity(0.04)
            .aspectRatio(LinkDisplay.previewAspectRatio, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                VStack(spacing: 8) {
                    Spinner(color: Theme.secondaryText.opacity(0.7))
                    Text("Obteniendo vista previa…")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.cardBorder).frame(height: 0.5) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Obteniendo vista previa")
            .accessibilityIdentifier(AccessibilityID.cardPreviewLoading(itemId))
    }

    private func siteIcon(_ source: URL) -> some View {
        PipelineImage(url: source, maxPixel: ImagePipeline.pixelSize(forPoints: 34 * max(1, min(scale, 2))), contentMode: .fit,
                      loadedAccessibilityID: AccessibilityID.cardSiteIcon(itemId), loadedAccessibilityLabel: "Icono del sitio") {
            Color.clear
        } failure: {
            Color.clear.onAppear { failedSources.insert(source) }
        }
        .frame(width: 34, height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 0.5))
    }

    private func siteLine(glyph: Bool) -> some View {
        HStack(spacing: 5) {
            if glyph {
                Image(systemName: isPDF ? "doc.richtext" : "globe")
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(siteText)
                .lineLimit(1)
                .truncationMode(.tail)
            if isLoading, imageSource != nil {
                Spinner(size: 9, lineWidth: 1.5)
                    .accessibilityIdentifier(AccessibilityID.cardPreviewLoading(itemId))
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Theme.secondaryText)
    }

    private var title: some View {
        Text(LinkDisplay.title(of: content, fallback: "Enlace"))
            .font(.system(size: Self.titleSize, weight: .semibold))
            .foregroundStyle(Color.primary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(AccessibilityID.cardTitle(itemId))
    }

    /// "Site name · domain" (site name alone when it already is the domain); "PDF · domain" for PDFs
    /// whose site name is the host.
    private var siteText: String {
        let domain = LinkDisplay.domain(of: content.url)
        if let site = content.siteName?.trimmingCharacters(in: .whitespaces), !site.isEmpty {
            let normalizedSite = site.lowercased().hasPrefix("www.") ? String(site.dropFirst(4)) : site
            if let domain, normalizedSite.lowercased() != domain.lowercased() { return "\(site) · \(domain)" }
            return isPDF ? "PDF · \(normalizedSite)" : normalizedSite
        }
        if isPDF { return domain.map { "PDF · \($0)" } ?? "PDF" }
        return domain ?? "Enlace"
    }
}

/// YouTube card: thumbnail with a play button (the inline player is a screen-space overlay, see
/// `VideoPlayerLayer`), then title and "YouTube · <channel> · Abrir en YouTube". Fixed height
/// `w * 9/16 + 56`. The thumbnail is the stored copy (`imageAssetId`), else `imageURL` / the standard
/// thumbnail of the video id.
struct VideoCardView: View {
    let itemId: String
    let content: ItemContent
    var preview: LinkPreviewInfo? = nil
    let width: CGFloat
    let scale: CGFloat
    /// The inline player is showing over the thumbnail.
    let isPlaying: Bool
    /// The preview (title, channel, stored thumbnail) is being fetched.
    var isLoading = false
    let onPlay: () -> Void
    let onOpenExternal: () -> Void

    static let footerHeight: CGFloat = 56

    @State private var failedSources: Set<URL> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            thumbnail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            footer
                .padding(.horizontal, Theme.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.footerHeight)
        }
    }

    private var thumbnailSource: URL? {
        LinkDisplay.firstUsable([preview?.imageFile, LinkDisplay.videoThumbnailURL(content)], excluding: failedSources)
    }

    private var darkGradient: some View {
        LinearGradient(colors: [Color(white: 0.18), Color(white: 0.08)], startPoint: .top, endPoint: .bottom)
    }

    private var thumbnail: some View {
        ZStack {
            Color.black
            if let source = thumbnailSource {
                PipelineImage(url: source, maxPixel: ImagePipeline.pixelSize(forPoints: width * max(1, min(scale, 2))),
                              loadedAccessibilityID: AccessibilityID.cardPreviewImage(itemId)) {
                    darkGradient
                } failure: {
                    darkGradient.onAppear { failedSources.insert(source) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            } else {
                darkGradient
            }
            LinearGradient(colors: [.black.opacity(0.0), .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
            if !isPlaying {
                Button(action: onPlay) {
                    ZStack {
                        Circle()
                            .fill(.black.opacity(0.55))
                            .frame(width: 54, height: 54)
                        Circle()
                            .strokeBorder(.white.opacity(0.85), lineWidth: 2)
                            .frame(width: 54, height: 54)
                        Image(systemName: "play.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: 2)
                    }
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Reproducir aquí")
                .accessibilityLabel("Reproducir video")
                .accessibilityIdentifier(AccessibilityID.cardPlay(itemId))
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(LinkDisplay.title(of: content, fallback: "Video"))
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier(AccessibilityID.cardTitle(itemId))
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Image(systemName: "play.rectangle.fill")
                        .foregroundStyle(Color.red.opacity(0.85))
                    Text(LinkDisplay.videoSource(content))
                        .lineLimit(1)
                    if isLoading {
                        Spinner(size: 9, lineWidth: 1.5)
                            .accessibilityIdentifier(AccessibilityID.cardPreviewLoading(itemId))
                    }
                }
                .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 4)
                Button(action: onOpenExternal) {
                    HStack(spacing: 2) {
                        Text("Abrir en YouTube")
                        Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .bold))
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.selection)
                .help("Abrir el video en el navegador")
                .accessibilityIdentifier(AccessibilityID.cardOpenExternal(itemId))
            }
            .font(.system(size: 11))
        }
    }
}

/// Image card: the asset image filling the card (the card keeps the image's aspect ratio).
struct ImageCardView: View {
    let itemId: String
    let info: ImageCardInfo?
    let width: CGFloat
    let scale: CGFloat

    var body: some View {
        ZStack {
            Color.primary.opacity(0.05)
            PipelineImage(url: info?.assetURL, maxPixel: ImagePipeline.pixelSize(forPoints: width * max(0.25, min(scale, 2)))) {
                Spinner()
            } failure: {
                missing
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .accessibilityElement()
        .accessibilityLabel(info?.title ?? "Imagen")
        .accessibilityIdentifier(AccessibilityID.cardImage(itemId))
    }

    private var missing: some View {
        VStack(spacing: 6) {
            Image(systemName: "photo")
                .font(.system(size: 28))
                .foregroundStyle(Theme.secondaryText)
            Text(info?.title ?? "Imagen")
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
            Text("No se encuentra el archivo")
                .font(.system(size: 10))
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(Theme.cardPadding)
    }
}
