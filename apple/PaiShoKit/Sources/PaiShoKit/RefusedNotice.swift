import SwiftUI

/// What a refused invitation shows: that it was refused, what to do, and the
/// ways to get a new one.
struct RefusedNotice: View {
    /// Scan a new invitation. Nil on a Mac, which has no scanner.
    var onScan: (() -> Void)?
    var onPaste: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AcceptOutcome.refusedMessage)
                .font(.headline)
                .foregroundStyle(.red)
            Text("Ask for a new one. An invitation works once, for 5 minutes.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if let onScan {
                    Button("Scan a new one", action: onScan)
                        .buttonStyle(.borderedProminent)
                }
                PasteButton(payloadType: String.self) { strings in
                    let text = (strings.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    Task { @MainActor in onPaste(text) }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("refused")
    }
}
