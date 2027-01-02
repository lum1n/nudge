import Nudge
import SwiftUI

/// A pending approval in the room, decided here: what it asks for typed in (a secret one in a
/// secure field), and what the app does first with this device's exe.dev token, such as making a
/// VM. What is typed is only held while the card shows, sent with the yes, and cleared once sent.
/// A failure shows on the card and the approval stays pending, to try again or deny.
/// One that may be approved always (`ruleLabel`) also offers that, saying what it covers. It has no
/// background: on the iPhone the composer's surface holds it and it speaks larger, elsewhere a card
/// of glass.
struct PendingApprovalCard: View {
    let approval: Approval
    /// Approves with the inputs, or denies; with `always`, also approves that kind of action
    /// in the room from then on. What it throws shows on the card.
    let decide: (_ approve: Bool, _ inputs: [String: String]?, _ always: Bool) async throws -> Void
    /// In a surface of a given height: hears the height it would like. With less, what it says
    /// scrolls and the buttons stay in reach.
    private var wants: ((CGFloat) -> Void)?
    @State private var detailsHeight: CGFloat = 0
    @State private var buttonsHeight: CGFloat = 0
    @Environment(AppModel.self) private var model
    /// Kept free beside the title, for the surface's own button.
    @ScaledMetric private var aside = 64.0
    @State private var values: [String: String] = [:]
    /// What the client action gave, once it ran: trying again then only approves.
    @State private var actionInputs: [String: String]?
    @State private var hasExeToken = true
    @State private var busy = false
    @State private var progress: String?
    @State private var problem: String?

    init(
        approval: Approval, wants: ((CGFloat) -> Void)? = nil,
        decide: @escaping (_ approve: Bool, _ inputs: [String: String]?, _ always: Bool) async throws -> Void
    ) {
        self.approval = approval
        self.wants = wants
        self.decide = decide
    }

    var body: some View {
        Group {
            if let wants {
                VStack(spacing: 12) {
                    ScrollView {
                        details.padding(.horizontal, 8).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: detailsHeight)
                    buttons.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { buttonsHeight = $0 }
                }
                .onChange(of: detailsHeight + buttonsHeight, initial: true) { _, height in wants(height + 12) }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    details
                    buttons
                }
            }
        }
        // Again each time it shows: the token may have been added in Settings meanwhile.
        .onAppear { hasExeToken = model.servers.exeToken != nil }
    }

    /// What it asks for, and how it goes.
    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            if wants == nil {
                Label("Needs approval", systemImage: "hand.raised.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.orange)
                InkText(approval.summary)
            } else {
                // A long one is read rather than glanced at.
                InkText(approval.summary)
                    .font(approval.summary.count > 90 ? .headline : .title3.bold())
                    .padding(.trailing, aside)
                    .accessibilityHint(Text("Needs approval"))
            }
            // With a client action, the app fills the inputs in itself, such as the VM it made.
            ForEach(approval.clientAction == nil ? approval.inputs : [], id: \.name) { input in
                VStack(alignment: .leading, spacing: 4) {
                    let label = input.optional ? String(localized: "\(input.label) (optional)") : input.label
                    Group {
                        if input.secret {
                            SecureField(label, text: value(input.name))
                        } else {
                            TextField(label, text: value(input.name))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .disabled(busy)
                    if let description = input.description {
                        Text(description).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if blocked {
                Text("This is done with your exe.dev account. Add your exe.dev token first, under Settings › Servers › Make a server on exe.dev, then come back to approve.")
                    .font(.caption)
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
            if let progress {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(progress).font(.caption)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Side by side, or under each other where the text is too large for that.
    @ViewBuilder private var buttons: some View {
        if wants == nil {
            GlassEffectContainer(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { choices }
                    VStack(spacing: 8) { choices }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            // No glass on the glass of the surface.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { choices }
                VStack(spacing: 8) { choices }
            }
        }
    }

    private var prominent: AnyPrimitiveButtonStyle {
        wants == nil ? AnyPrimitiveButtonStyle(.glassProminent) : AnyPrimitiveButtonStyle(.plain)
    }
    private var quiet: AnyPrimitiveButtonStyle {
        wants == nil ? AnyPrimitiveButtonStyle(.glass) : AnyPrimitiveButtonStyle(.plain)
    }

    @ViewBuilder private func face(_ title: LocalizedStringKey, _ symbol: String, prominent: Bool = false) -> some View {
        if wants == nil { Label(title, systemImage: symbol) } else { Pill(title: title, prominent: prominent) }
    }

    @ViewBuilder private var choices: some View {
        Button { send(true) } label: {
            face(approveTitle, approval.clientAction == nil ? "checkmark" : "cloud", prominent: true)
        }
        .buttonStyle(prominent)
        .disabled(busy || missing || blocked)
        Button(role: .destructive) { send(false) } label: { face("Deny", "xmark") }
            .buttonStyle(quiet)
            .disabled(busy)
        if let rule = alwaysRule {
            // Says in full what a standing yes covers before anyone gives one.
            Menu {
                Button { send(true, always: true) } label: {
                    Label("Always approve \(rule) in this room", systemImage: "checkmark.seal")
                }
            } label: {
                face("Always…", "checkmark.seal")
            }
            .menuIndicator(.hidden)
            .buttonStyle(quiet)
            .disabled(busy)
            .help("Always approve \(rule) in this room")
        }
    }

    /// What "Always approve" would cover, when it may be offered: never with inputs or a client
    /// action, since a person has to supply those each time.
    private var alwaysRule: String? {
        guard approval.inputs.isEmpty, approval.clientAction == nil else { return nil }
        return approval.ruleLabel
    }

    /// An action on the device, and no exe.dev token here to do it with.
    private var blocked: Bool { approval.clientAction != nil && actionInputs == nil && !hasExeToken }

    /// A required input left empty.
    private var missing: Bool {
        approval.clientAction == nil && approval.inputs.contains { !$0.optional && (values[$0.name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private var approveTitle: LocalizedStringKey {
        switch approval.clientAction {
        case .exeNew(let name, _, _)?: "Launch VM \(name)"
        case .exeRm(let name)?: "Delete VM \(name)"
        case nil: "Approve"
        }
    }

    private func value(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }

    private func send(_ approve: Bool, always: Bool = false) {
        guard !busy else { return }
        busy = true
        problem = nil
        Task {
            defer {
                busy = false
                progress = nil
            }
            do {
                guard approve else {
                    try await decide(false, nil, false)
                    return
                }
                var inputs = values.filter { !$0.value.isEmpty }
                if let action = approval.clientAction {
                    if actionInputs == nil {
                        guard let token = model.servers.exeToken else {
                            hasExeToken = false
                            return
                        }
                        progress = switch action {
                        case .exeNew: String(localized: "Making the VM…")
                        case .exeRm: String(localized: "Deleting the VM…")
                        }
                        actionInputs = try await ExeClient(token: token)
                            .runClientAction(action: action, privateKey: try? model.servers.exeKey())
                    }
                    inputs.merge(actionInputs ?? [:]) { _, done in done }
                }
                progress = String(localized: "Approving…")
                // Sent once, then gone from here, whatever the answer.
                defer { values = [:] }
                try await decide(true, inputs.isEmpty ? nil : inputs, always)
            } catch {
                problem = explain(error)
            }
        }
    }
}

/// A large flat button's face, as wide as it may be, for a surface that is glass already.
private struct Pill: View {
    @Environment(\.tide) private var tide
    @Environment(\.isEnabled) private var enabled
    let title: LocalizedStringKey
    let prominent: Bool

    var body: some View {
        Text(title)
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(prominent ? tide?.onAccent ?? .white : tide?.ink ?? .primary)
            .background(prominent ? tide?.accent ?? .accentColor : tide?.fill ?? .primary.opacity(0.08), in: .capsule)
            .contentShape(.capsule)
            .opacity(enabled ? 1 : 0.5)
    }
}
