import Nudge
import SwiftUI

/// About a room: its lists, documents, connectors, MCP servers, browser, desktop and project, who is in it,
/// what the assistant remembers here, its nudges, what it always approves, which extensions it uses,
/// and what the model saw.
struct RoomInfoView: View {
    @Environment(\.dismiss) private var dismiss
    let client: NudgeClient
    let roomId: String
    /// The room's view, kept by the room screen.
    let observed: ObservedRoom?
    @State private var extensions: [RoomExtension]?
    @State private var personal: PersonalDetails?
    /// What the room approves without asking; nil until loaded, or when the server can't say.
    @State private var rules: [ApprovalRule]?
    @State private var newFact = ""
    /// Asking before images go to the model as they are.
    @State private var confirmingImages = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                // The panels of the extensions the room has on.
                let on = Set((extensions ?? []).filter(\.enabled).map(\.name))
                if !on.isDisjoint(with: ["lists", "documents", "connectors", "mcp", "browser", "desktop", "projects"]) {
                    Section("In this room") {
                        if on.contains("lists") {
                            NavigationLink { ListsView(client: client, roomId: roomId) } label: {
                                Label("Lists", systemImage: "checklist")
                            }
                        }
                        if on.contains("documents") {
                            NavigationLink { DocumentsView(client: client, roomId: roomId) } label: {
                                Label("Documents", systemImage: "doc.text")
                            }
                        }
                        if on.contains("connectors") {
                            NavigationLink { ConnectorsView(client: client, roomId: roomId) } label: {
                                Label("Connectors", systemImage: "point.3.connected.trianglepath.dotted")
                            }
                        }
                        if on.contains("mcp") {
                            NavigationLink { McpServersView(client: client, roomId: roomId) } label: {
                                Label("MCP servers", systemImage: "server.rack")
                            }
                        }
                        if on.contains("browser") {
                            NavigationLink { BrowserView(client: client, roomId: roomId) } label: {
                                Label("Browser", systemImage: "globe")
                            }
                        }
                        if on.contains("desktop") {
                            NavigationLink { DesktopView(client: client, roomId: roomId) } label: {
                                Label("Desktop", systemImage: "desktopcomputer")
                            }
                        }
                        if on.contains("projects") {
                            NavigationLink { ProjectPanelView(client: client, roomId: roomId) } label: {
                                Label("Project", systemImage: "hammer")
                            }
                        }
                    }
                }
                if let room = state?.room {
                    Section("Members") {
                        ForEach(room.members, id: \.id) { Text($0.displayName) }
                    }
                }
                Section {
                    ForEach(state?.memory ?? [], id: \.id) { fact in
                        VStack(alignment: .leading, spacing: 2) {
                            InkText(fact.text)
                            if let source = source(of: fact) {
                                Text(source).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .contextMenu {
                            Button("Forget", systemImage: "trash", role: .destructive) { forget(fact) }
                        }
                        .swipeActions {
                            Button("Forget", role: .destructive) { forget(fact) }
                        }
                    }
                    TextField("Remember…", text: $newFact).onSubmit(remember)
                } header: {
                    Text("Memory")
                } footer: {
                    Text("What the assistant knows in this room.")
                }
                // Whether the assistant knows where the player is here: always in their own room
                // once a device shared it; in a shared room only once they turn it on.
                if let personal, let kind = state?.room?.kind {
                    switch kind {
                    case .personal:
                        Section {
                            Label(
                                personal.location == nil ? "Not shared" : "The assistant knows where you are here",
                                systemImage: "location")
                        } header: {
                            Text("Location")
                        } footer: {
                            Text("Turn on Share where I am in your profile to change it.")
                        }
                    case .shared:
                        let on = personal.locationRooms.contains(roomId)
                        Section {
                            Toggle(isOn: Binding(get: { on }, set: { shareLocation($0) })) {
                                Label("Let the assistant know where I am here", systemImage: "location")
                            }
                        } header: {
                            Text("Location")
                        } footer: {
                            Text(
                                "Anyone here can then ask about what is near you. Everyone sees that you share it; the place stays hidden from them and the model."
                                    + (on && personal.location == nil ? " Your devices haven't shared where you are yet." : ""))
                        }
                    default:
                        EmptyView()
                    }
                }
                // Consent, as for the extensions: anyone in the room may change it, never the model.
                if let room = state?.room {
                    Section {
                        Toggle(isOn: Binding(
                            get: { room.imagesToModel },
                            set: { on in if on { confirmingImages = true } else { setImages(false) } }
                        )) {
                            Label("Send images to the model", systemImage: "photo")
                        }
                    } header: {
                        Text("Images")
                    } footer: {
                        Text(room.imagesToModel
                            ? "Images attached here reach the model's provider as they are. Redaction reads text, not pictures, so whatever they show goes along. Everyone in the room sees this is on."
                            : "The model gets each attachment's name, type and size, not the picture.")
                    }
                }
                if let nudges = state?.nudges, !nudges.isEmpty {
                    Section("Nudges") {
                        ForEach(nudges, id: \.id) { nudge in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    InkText(nudge.message)
                                    Text(date(nudge.fireAt), format: .dateTime.weekday().day().month().hour().minute())
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Cancel", role: .destructive) { cancel(nudge) }
                                    .buttonStyle(.glass)
                                    .controlSize(.small)
                            }
                        }
                    }
                }
                // Standing yeses, from "Always approve" on an approval: anyone here may remove one.
                if let rules, !rules.isEmpty {
                    Section {
                        ForEach(rules, id: \.key) { rule in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.label.prefix(1).uppercased() + rule.label.dropFirst())
                                    Text("Set by \(rule.by.displayName)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Remove", role: .destructive) { forget(rule) }
                                    .buttonStyle(.glass)
                                    .controlSize(.small)
                            }
                        }
                    } header: {
                        Text("Always approved")
                    } footer: {
                        Text("These run here without asking. A turn that read a web page, an email or other outside content still asks.")
                    }
                }
                Section {
                    if let extensions {
                        ForEach(extensions, id: \.name) { ext in
                            Toggle(isOn: Binding(get: { ext.enabled }, set: { set(ext, $0) })) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ext.name)
                                    if let description = ext.description {
                                        Text(description).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } else {
                        ProgressView()
                    }
                } header: {
                    Text("Extensions")
                }
                Section {
                    NavigationLink("What the model saw") {
                        ModelView(client: client, roomId: roomId)
                    }
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(state?.room?.name ?? "Room")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Send images to the model?", isPresented: $confirmingImages, titleVisibility: .visible) {
                Button("Send images") { setImages(true) }
            } message: {
                Text("Images sent in this room will reach the model's provider as they are, with whatever they show: faces, addresses, card numbers. It is on for everyone here.")
            }
            .task { await loadExtensions() }
            .task { personal = try? await client.personal() }
            .task { rules = try? await client.approvalRules(room: roomId) }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private var state: RoomState? { observed?.value }

    private func source(of fact: Fact) -> String? {
        if let owner = fact.owner { return "\(owner.displayName)'s own" }
        if let by = fact.by { return "Added by \(by.displayName)" }
        return nil
    }

    private func loadExtensions() async {
        do {
            extensions = try await client.roomExtensions(room: roomId)
        } catch {
            problem = explain(error)
        }
    }

    private func remember() {
        let text = newFact.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        newFact = ""
        // The room's view brings the fact.
        run { _ = try await client.remember(room: roomId, text: text) }
    }

    private func forget(_ fact: Fact) {
        run { try await client.forget(room: roomId, factId: fact.id) }
    }

    private func forget(_ rule: ApprovalRule) {
        run {
            try await client.forgetApprovalRule(room: roomId, key: rule.key)
            rules?.removeAll { $0.key == rule.key }
        }
    }

    private func cancel(_ nudge: RoomNudge) {
        run { try await client.cancelNudge(nudgeId: nudge.id) }
    }

    private func shareLocation(_ shared: Bool) {
        run { personal = try await client.shareLocationIn(room: roomId, shared: shared) }
    }

    /// The change comes back through the room's view.
    private func setImages(_ allowed: Bool) {
        run { _ = try await client.setRoomImages(room: roomId, allowed: allowed) }
    }

    private func set(_ ext: RoomExtension, _ enabled: Bool) {
        run {
            let changed = try await client.setRoomExtension(room: roomId, extension: ext.name, enabled: enabled)
            extensions = extensions?.map { $0.name == changed.name ? changed : $0 }
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                problem = nil
            } catch {
                problem = explain(error)
            }
        }
    }
}

/// The room's conversation as the model got it: placeholders where private values were.
struct ModelView: View {
    let client: NudgeClient
    let roomId: String
    @State private var messages: [ModelMessage]?
    @State private var problem: String?

    var body: some View {
        List {
            if let problem { Text(problem).foregroundStyle(.red) }
            ForEach(Array((messages ?? []).enumerated()), id: \.offset) { _, message in
                VStack(alignment: .leading, spacing: 4) {
                    Text(role(message.role)).font(.caption.bold()).foregroundStyle(.secondary)
                    Text(message.text).font(.callout.monospaced()).textSelection(.enabled)
                }
            }
        }
        .overlay { if messages == nil && problem == nil { ProgressView() } }
        .navigationTitle("What the model saw")
        .task {
            do {
                messages = try await client.modelView(room: roomId)
            } catch {
                problem = explain(error)
            }
        }
    }

    private func role(_ role: ModelRole) -> String {
        switch role {
        case .system: "System"
        case .user: "Messages"
        case .assistant: "Assistant"
        case .toolResult: "Tool result"
        }
    }
}
