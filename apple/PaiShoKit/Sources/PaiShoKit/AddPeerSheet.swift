#if os(macOS)
import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Add Peer: the two ways to connect another device, side by side. This Mac's
/// own invitation, for the other device to scan or paste, and a box for an
/// invitation the other device made.
struct AddPeerSheet: View {
    let store: PeerStore
    /// Fills the box, when the sheet opens with an invitation.
    let invite: String
    /// Opens showing a refusal, as after a dead code.
    var refused = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 20) {
            HStack(alignment: .top, spacing: 24) {
                InviteSide(client: store.client)
                    .frame(maxWidth: .infinity)
                Divider()
                AcceptSide(store: store, invite: invite, refused: refused)
                    .frame(maxWidth: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 640)
    }
}

/// Asks the daemon for a one-time invitation and shows it as a QR code, with
/// a button to copy it and how long it stays valid. The daemon keeps an
/// invitation for 5 minutes.
private struct InviteSide: View {
    let client: DaemonClient
    @State private var name = ""
    @State private var state: Phase = .asking
    @State private var copied = false

    enum Phase {
        case asking
        case ready(invite: String, image: NSImage, expires: Date)
        case failed(String)
    }

    static let validity: TimeInterval = 5 * 60

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SideHeading(title: "Invite a device", words: "Scan this with Pai Sho on the other device, or copy it and paste it there.")
            Group {
                switch state {
                case .asking:
                    ProgressView("Asking pai-sho for an invitation...")
                case .ready(let invite, let image, let expires):
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        ready(invite: invite, image: image, left: timeLeft(until: expires, at: context.date))
                    }
                case .failed(let message):
                    failed(message)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 250)
            HStack {
                TextField("Name", text: $name, prompt: Text("Its name (optional)"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await ask() } }
                    .accessibilityIdentifier("invite-name")
                Button("New Invitation") { Task { await ask() } }
            }
        }
        .task { await ask() }
    }

    private func ready(invite: String, image: NSImage, left: String?) -> some View {
        VStack(spacing: 10) {
            Image(nsImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .frame(width: 180, height: 180)
                .padding(8)
                .background(.white)
                .opacity(left == nil ? 0.15 : 1)
                .accessibilityLabel("QR code of the invitation")
            if let left {
                Text("Works once, for \(left)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Text("Expired. Make a new invitation.")
                    .foregroundStyle(.red)
            }
            Button(copied ? "Copied" : "Copy Invitation") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(invite, forType: .string)
                copied = true
            }
            .disabled(left == nil)
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("pai-sho did not make an invitation.")
                .font(.headline)
            Text(message)
            Text("Run this in a terminal instead. It prints the same QR code:")
            Text("pai-sho invite --qr")
                .font(.body.monospaced())
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func ask() async {
        state = .asking
        copied = false
        do {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let invite = try await client.invite(name: trimmed.isEmpty ? nil : trimmed)
            guard let image = Self.qrImage(invite) else {
                state = .failed("Could not draw a QR code of the invitation.")
                return
            }
            state = .ready(invite: invite, image: image, expires: Date().addingTimeInterval(Self.validity))
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// `text` as a QR code, one pixel per module plus a quiet zone; the view
    /// scales it up without smoothing.
    static func qrImage(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Takes up an invitation another device made, and waits for its answer. A
/// refused invitation is said so here, with a button to paste a new one.
private struct AcceptSide: View {
    let store: PeerStore
    @State private var invite: String
    @State private var name = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var refused: Bool
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?

    enum Field { case invite, name }

    init(store: PeerStore, invite: String, refused: Bool) {
        self.store = store
        _invite = State(initialValue: invite)
        _refused = State(initialValue: refused)
    }

    private var handle: String { DaemonClient.handle(fromPasted: invite) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SideHeading(title: "Use an invitation", words: "If the other device made the invitation, paste it here.")
            TextField("Invitation", text: $invite, prompt: Text("Paste an invitation"), axis: .vertical)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .lineLimit(5, reservesSpace: true)
                .autocorrectionDisabled()
                .focused($focus, equals: .invite)
                .onChange(of: invite) { if !handle.isEmpty { refused = false } }
                .accessibilityIdentifier("invite")
            HStack {
                TextField("Name", text: $name, prompt: Text("Its name (optional)"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .name)
                    .accessibilityIdentifier("name")
                Button("Add", action: accept)
                    .keyboardShortcut(.defaultAction)
                    .disabled(handle.isEmpty)
                    .accessibilityIdentifier("add")
            }
            if busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for it to answer...")
                }
            }
            if refused {
                RefusedNotice { invite = $0 }
            }
            if let problem {
                Text(problem)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(busy)
        .onAppear { focus = handle.isEmpty ? .invite : .name }
    }

    private func accept() {
        guard !busy, !handle.isEmpty else { return }
        busy = true
        problem = nil
        refused = false
        Task {
            do {
                if case .refused = try await store.accept(handle: handle, name: name) {
                    // The code is spent or expired. Clear it, so Add waits
                    // for a new one.
                    invite = ""
                    refused = true
                } else {
                    dismiss()
                }
            } catch {
                problem = error.localizedDescription
            }
            busy = false
        }
    }
}

private struct SideHeading: View {
    let title: String
    let words: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            Text(words)
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The minutes and seconds from `now` until `expires`, or nil once it has
/// passed.
func timeLeft(until expires: Date, at now: Date) -> String? {
    let left = Int(expires.timeIntervalSince(now).rounded(.up))
    guard left > 0 else { return nil }
    return "\(left / 60):\(String(format: "%02d", left % 60))"
}
#endif
