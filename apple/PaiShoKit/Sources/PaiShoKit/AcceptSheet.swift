#if os(iOS)
import SwiftUI

/// Add a peer on a phone or an iPad: the invitation (scanned, pasted or typed), a name for the
/// peer, then Accept.
struct AcceptSheet: View {
    let store: PeerStore
    @State var invite: String
    @State private var name = ""
    @State private var busy = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameFocused: Bool

    private var handle: String { DaemonClient.handle(fromPasted: invite) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Invitation") {
                    TextField("Invitation", text: $invite, prompt: Text("Paste an invitation"), axis: .vertical)
                        .labelsHidden()
                        .font(.body.monospaced())
                        .lineLimit(3...6)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("invite")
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
        Task {
            do {
                try await store.accept(handle: handle, name: name)
                dismiss()
            } catch {
                problem = error.localizedDescription
            }
            busy = false
        }
    }
}
#endif
