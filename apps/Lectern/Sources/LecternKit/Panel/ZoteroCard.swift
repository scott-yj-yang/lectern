import SwiftUI

/// Zotero/OpenReader activity: it always goes first, the audiobook waits.
struct ZoteroCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Card {
            CardLabel(title: "Zotero", detail: detail)
            Text(explanation)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var zotero: ZoteroInfo? { state.status?.zotero }

    private var detail: String {
        guard let z = zotero else { return "" }
        if z.active { return z.queued > 0 ? "reading now · \(z.queued) queued" : "reading now" }
        guard let ago = z.lastRequestSAgo else { return "idle" }
        return "idle · last sentence \(Format.ago(ago))"
    }

    private var explanation: String {
        if zotero?.active == true, state.currentJob?.isHeldForZotero == true {
            return "You're reading: the audiobook is paused and picks up after a minute of quiet."
        }
        return "Always goes first; the audiobook pauses while you read."
    }
}

#Preview {
    ZoteroCard().environment(PreviewData.appState()).padding().frame(width: 348)
}
