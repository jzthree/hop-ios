import SwiftUI

/// Messages waiting for the agent's turn to end — a briefing reply, another
/// agent's `hop send`, a Tab-queued line — held by hop and typed only when
/// the turn is over. Shown over the terminal's top, never over its input
/// box, as hop web's QueueCard.tsx. Collapsed, it is a chip with the count.
struct QueueCard: View {
    let items: [QueuedMessage]
    let agent: String
    @Binding var collapsed: Bool
    /// "now" | "edit" | "retry" | "cancel"; returns a notice or nil.
    let act: (String, String, String?) async -> String?
    let notice: (String) -> Void

    @State private var editing: String?
    @State private var draft = ""
    @State private var busy: String?

    var body: some View {
        if collapsed {
            // Folded (the default): one row — the count and the first message.
            Button { collapsed = false } label: {
                HStack(spacing: 6) {
                    Image(systemName: "hourglass")
                    Text("\(items.count) queued").fontWeight(.semibold).monospacedDigit()
                    if let q = items.first {
                        Text("· \(q.from ?? "you"): \(q.message)")
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail)
                    }
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                }
                .font(.caption)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(items.count) queued — show")
            .accessibilityIdentifier("queue chip")
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "hourglass").font(.caption)
                Text(items.count == 1 ? "1 message queued" : "\(items.count) messages queued")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button { collapsed = true } label: {
                    Image(systemName: "chevron.up").font(.caption.weight(.semibold))
                }
                .accessibilityLabel("Hide queued messages")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items.prefix(5)) { q in row(q) }
                    if items.count > 5 {
                        Text("and \(items.count - 5) more, shown as these go")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: 360, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.secondary.opacity(0.25)))
        .accessibilityIdentifier("queue card")
    }

    @ViewBuilder private func row(_ q: QueuedMessage) -> some View {
        let trouble = q.failed || q.paused != nil
        VStack(alignment: .leading, spacing: 4) {
            Text("from \(q.from ?? "you") · \(q.state(agent: agent))")
                .font(.caption2)
                .foregroundStyle(trouble ? Color.orange : Color.secondary)
            if editing == q.id {
                TextField("Message", text: $draft, axis: .vertical)
                    .font(.caption.monospaced())
                    .lineLimit(2...8)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Save") { run(q.id) { await act("edit", q.id, draft) }; editing = nil }
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel", role: .cancel) { editing = nil }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered).controlSize(.small)
            } else {
                Text(q.message).font(.caption.monospaced()).lineLimit(4)
                HStack(spacing: 6) {
                    if q.failed {
                        Button("Try again") { run(q.id) { await act("retry", q.id, nil) } }
                            .buttonStyle(.borderedProminent).tint(.hopPurple)
                    } else if q.paused != "mixed" {
                        Button("Send now") { run(q.id) { await act("now", q.id, nil) } }
                            .buttonStyle(.bordered)
                    }
                    if q.paused != "mixed" {
                        Button("Edit") { draft = q.message; editing = q.id }.buttonStyle(.bordered)
                    }
                    Button(q.paused == "mixed" ? "Dismiss" : "Cancel", role: .destructive) {
                        run(q.id) { await act("cancel", q.id, nil) }
                    }
                    .buttonStyle(.bordered)
                }
                .font(.caption.weight(.semibold))
                .controlSize(.small)
                .disabled(busy == q.id || q.sending)
            }
        }
    }

    private func run(_ id: String, _ f: @escaping () async -> String?) {
        busy = id
        Task {
            if let n = await f() { notice(n) }
            busy = nil
        }
    }
}
