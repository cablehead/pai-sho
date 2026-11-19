#if os(iOS)
import SwiftUI

/// Add a peer on a phone or an iPad: the invitation (scanned, pasted or typed), a name for the
/// peer, then Accept. The sheet waits for the peer's answer. A refused
/// invitation keeps it open, says so, and offers a new one; pai-sho has kept
/// nothing of it.
struct AcceptSheet: View {
    let store: PeerStore
    @State var invite: String
    /// Close this sheet and scan a new invitation
    var onScan: () -> Void
    @State private var name = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var refused = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool

    private var handle: String { DaemonClient.handle(fromPasted: invite) }

    /// What the peer is called while we wait for it.
    private var joining: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "peer" : trimmed
    }

    var body: some View {
        NavigationStack {
            Form {
                if refused {
                    Section {
                        RefusedNotice(onScan: onScan) { pasted in
                            invite = pasted
                            refused = false
                        }
                    }
                }
                Section("Invitation") {
                    TextField("Invitation", text: $invite, prompt: Text("Paste an invitation"), axis: .vertical)
                        .labelsHidden()
                        .font(.body.monospaced())
                        .lineLimit(3...6)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("invite")
                        .onChange(of: invite) { if !handle.isEmpty { refused = false } }
                }
                Section("Name") {
                    TextField("Name", text: $name, prompt: Text("What to call this peer"))
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .focused($nameFocused)
                        .onSubmit(accept)
                        .accessibilityIdentifier("name")
                }
                if busy {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Joining \(joining)...")
                        }
                    } footer: {
                        Text("Waiting for it to answer.")
                    }
                }
                if let problem {
                    Section {
                        Text(problem).foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(busy)
            .navigationTitle("Add a peer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Accept", action: accept)
                            .disabled(handle.isEmpty)
                    }
                }
            }
            .onAppear { nameFocused = !handle.isEmpty }
        }
    }

    private func accept() {
        guard !busy, !handle.isEmpty else { return }
        busy = true
        problem = nil
        refused = false
        Task {
            do {
                switch try await store.accept(handle: handle, name: name) {
                case .refused:
                    // The code is spent or expired. Clear it, so Accept waits
                    // for a new one.
                    invite = ""
                    refused = true
                case .joined, .pending, .sent:
                    dismiss()
                }
            } catch {
                problem = error.localizedDescription
            }
            busy = false
        }
    }
}
#endif
