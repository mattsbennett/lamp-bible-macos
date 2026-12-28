import LampCore
import SwiftUI

/// The line at the head of a dictionary's articles that says its pictures can
/// be downloaded, and how the download is going.
struct PictureEditionOfferRow: View {
    let edition: LampPictureEdition
    let download: OfferedModuleDownload
    let start: () -> Void
    /// Tells VoiceOver. A test listens instead.
    var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    var body: some View {
        PictureEditionOfferLine(
            edition: edition, state: download.state, start: start, cancel: download.cancel, announce: announce)
    }
}

/// The row as it draws one state. An article sits below it, so at any one
/// width every state is given the same height: that of two lines of text,
/// which the longest failure needs in a narrow pane.
struct PictureEditionOfferLine: View {
    let edition: LampPictureEdition
    let state: OfferedModuleDownload.State
    let start: () -> Void
    let cancel: () -> Void
    let announce: (String) -> Void
    @Environment(\.locale) private var locale
    /// The same line can be on screen in several panes at once. Only the one
    /// whose button was pressed tells VoiceOver how the download goes.
    @State private var wasAskedHere = false

    /// Where the buttons go beside the text rather than under it. It is one
    /// width for every state, or a failure would move the article below.
    static let sideBySideWidth: CGFloat = 400

    var body: some View {
        ViewThatFits(in: .horizontal) {
            keepingItsHeight(alignment: .leading) { text, controls in
                HStack(spacing: 12) { text; controls }
            }
            .frame(minWidth: Self.sideBySideWidth, idealWidth: Self.sideBySideWidth, maxWidth: .infinity, alignment: .leading)
            keepingItsHeight(alignment: .topLeading) { text, controls in
                VStack(alignment: .leading, spacing: 6) { text; controls }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(.caption)
        .buttonStyle(.lampSecondary)
        .controlSize(.small)
        // An article's own text can be selected, and this isn't part of it.
        .textSelection(.disabled)
        .onChange(of: announcement) { _, announcement in
            guard let announcement else { wasAskedHere = false; return }
            if wasAskedHere { announce(announcement) }
            // The next try can be asked for in another pane.
            if case .failed = state { wasAskedHere = false }
        }
    }

    private func keepingItsHeight(
        alignment: Alignment, @ViewBuilder _ arranged: (_ text: AnyView, _ controls: AnyView) -> some View
    ) -> some View {
        ZStack(alignment: alignment) {
            arranged(AnyView(Text(verbatim: " \n ")), AnyView(downloadButton)).hidden()
            arranged(
                // The words alone: a button's label keeps its own colour.
                AnyView(Text(Self.text(for: state, of: edition, locale: locale)).foregroundStyle(Color.lampSecondaryText)),
                AnyView(HStack(spacing: 12) { controls }))
        }
    }

    private var downloadButton: some View {
        Button("Download Pictures", systemImage: "photo.on.rectangle") {
            wasAskedHere = true
            start()
        }
        .fixedSize()
        .accessibilityLabel("Download pictures for \(edition.download.name)")
    }

    @ViewBuilder private var controls: some View {
        switch state {
        case .idle, .failed:
            downloadButton
        case .downloading(let fraction):
            ProgressView(value: min(max(fraction, 0), 1))
                .frame(width: 120)
                .accessibilityLabel("Downloading pictures for \(edition.download.name)")
            cancelButton
        case .waiting:
            cancelButton
        case .installing:
            ProgressView().accessibilityHidden(true)
        }
    }

    private var cancelButton: some View {
        Button("Cancel", action: cancel)
            .fixedSize()
            .accessibilityLabel("Cancel downloading pictures for \(edition.download.name)")
    }

    /// Changes with the kind of state alone, so a download's progress isn't
    /// read out at every step: the bar has it for whoever asks.
    private var announcement: String? { Self.announcement(for: state, of: edition, locale: locale) }

    static func announcement(
        for state: OfferedModuleDownload.State, of edition: LampPictureEdition, locale: Locale
    ) -> String? {
        state == .idle ? nil : text(for: state, of: edition, locale: locale)
    }

    static func text(
        for state: OfferedModuleDownload.State, of edition: LampPictureEdition, locale: Locale
    ) -> String {
        switch state {
        case .idle:
            let count = edition.pictureCount.formatted(.number.locale(locale))
            let megabytes = Int((Double(edition.download.size) / 1_000_000).rounded()).formatted(.number.locale(locale))
            return "\(count) \(edition.pictureCount == 1 ? "picture" : "pictures") · \(megabytes) MB download"
        case .downloading: return "Downloading pictures…"
        case .waiting: return "Waiting to add the pictures…"
        case .installing: return "Adding the pictures…"
        case .failed(let sentence): return sentence
        }
    }
}
