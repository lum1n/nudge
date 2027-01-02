import Nudge
import SwiftUI

/// The model a provider's new assistant starts with, until the owner picks another.
private let defaultModels = ["anthropic": "claude-sonnet-5", "openai": "gpt-6.1-sol", "opencode-go": "gpt-6-luna"]

/// How a provider is written, for the ones people know by name.
private func providerName(_ id: String) -> String {
    ["anthropic": "Anthropic", "openai": "OpenAI", "opencode-go": "OpenCode Go"][id] ?? id.prefix(1).uppercased() + id.dropFirst()
}

private func host(_ server: String) -> String {
    URL(string: server)?.host() ?? server
}

/// The servers this device owns (ADR 11), and making another on exe.dev.
struct ServersView: View {
    @Environment(AppModel.self) private var model
    /// The player's address at home, to join new assistants from there.
    let address: String?
    @State private var newServer: NewServer?
    /// The joined server being signed in to as an owner.
    @State private var managing: String?
    /// Why signing in to a joined server as its owner didn't work, by server.
    @State private var problems: [String: String] = [:]

    var body: some View {
        Form {
            if !model.servers.owned.isEmpty {
                Section("Yours") {
                    ForEach(model.servers.owned, id: \.self) { server in
                        NavigationLink { ServerView(server: server, address: address) } label: {
                            Label(host(server), systemImage: "server.rack")
                        }
                    }
                }
            }
            if !model.joinedServers.isEmpty {
                Section {
                    ForEach(model.joinedServers, id: \.self) { server in
                        Button { Task { await manage(server) } } label: {
                            VStack(alignment: .leading) {
                                Label(host(server), systemImage: "server.rack").foregroundStyle(.primary)
                                Text(managing == server ? "Signing in…" : problems[server] ?? "Manage this server")
                                    .font(.caption)
                                    .foregroundStyle(problems[server] == nil ? Color.secondary : .red)
                            }
                        }
                        .disabled(managing != nil)
                    }
                } header: {
                    Text("Joined from home")
                } footer: {
                    Text("You have rooms on these. If one is yours, manage it here: your home vouches for you.")
                }
            }
            Section {
                Button("Make a server on exe.dev", systemImage: "cloud") { newServer = .exe }
            } header: {
                Text("New")
            } footer: {
                Text("A small server in your exe.dev account, with an HTTPS address.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Servers")
        .sheet(item: $newServer) { NewServerView(start: $0) }
    }

    private func manage(_ server: String) async {
        managing = server
        defer { managing = nil }
        do {
            try await model.manageServer(server)
            problems[server] = nil
        } catch {
            problems[server] = explain(error)
        }
    }
}

/// One server: its updates, its assistants, the model keys set on it, its Wired, its backups and
/// its recovery kit; removing it, for one made on exe.dev.
private struct ServerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let server: String
    let address: String?
    @State private var info: ServerInfo?
    @State private var keys: [ProviderKey] = []
    @State private var problem: String?
    @State private var settingKey: String?
    @State private var newKey = ""
    @State private var askingPassphrase = false
    @State private var passphrase = ""
    @State private var kit: String?
    @State private var removing = false
    @State private var confirm = ""
    @State private var checking = false
    /// What the last check for updates found.
    @State private var updateNote: String?

    var body: some View {
        Form {
            if let problem {
                Section { Text(problem).foregroundStyle(.red) }
            }
            // Also when the server can't be reached, which may be why.
            if model.servers.isOverWired(server) { WiredDeviceSection(server: server) }
            if let info {
                Section("Assistants") {
                    ForEach(info.assistants, id: \.name) { assistant in
                        NavigationLink {
                            AssistantView(server: server, assistant: assistant, changed: reload)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(assistant.settings.displayName)
                                Text(assistant.running ? assistantNote(assistant) : "Not running: check the server's log")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    NavigationLink {
                        NewAssistantView(server: server, keys: keys, address: address, changed: reload)
                    } label: {
                        Label("New assistant", systemImage: "plus")
                    }
                }
                WiredSection(server: server)
                MapsSection(server: server)
                BackupsSection(server: server)
                Section("Model keys") {
                    ForEach(keys, id: \.provider) { key in
                        Button {
                            if key.source != .env { settingKey = key.provider }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(providerName(key.provider)).foregroundStyle(.primary)
                                Text(keySource(key)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(key.source == .env)
                    }
                }
                Section("Server") {
                    if let updates = info.updates {
                        Toggle(isOn: Binding(
                            get: { updates.automatic },
                            set: { on in Task { await act { _ = try await model.servers.client(server).setUpdates(automatic: on) } } }
                        )) {
                            VStack(alignment: .leading) {
                                Text("Update automatically")
                                Text("Version \(updates.current). " + (updates.error ?? updates.available.map { "\($0) is out" } ?? "Installs new releases itself"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button(checking ? "Checking…" : "Check for updates now", systemImage: "arrow.down.circle") {
                            Task { await checkUpdates() }
                        }
                        .disabled(checking)
                        if let updateNote {
                            Text(updateNote).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button { askingPassphrase = true } label: {
                        VStack(alignment: .leading) {
                            Label("Recovery kit", systemImage: "lock")
                            Text("The backup key, sealed with a passphrase").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let kit {
                        ShareLink(item: kit, subject: Text("Nudge recovery kit for \(host(server))")) {
                            Label("Keep the recovery kit", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                Section {
                    Button("Remove from my servers", role: .destructive) {
                        Task {
                            do {
                                try await model.removeServer(server)
                                dismiss()
                            } catch {
                                problem = explain(error)
                            }
                        }
                    }
                } footer: {
                    Text("Your devices stop managing it. You stay its owner, and nothing on the server changes.")
                }
                if let vm = exeVmName(server), model.servers.exeToken != nil {
                    Section {
                        Button("Remove this server", role: .destructive) { removing = true }
                    } footer: {
                        Text("Deletes \(vm) from your exe.dev account, with its assistants, their history and the backups on it.")
                    }
                }
            } else if problem == nil {
                ProgressView()
            }
        }
        .formStyle(.grouped)
        .navigationTitle(host(server))
        .task { await act {} }
        // This device reaches the server another way once it joins or leaves its network.
        .onChange(of: model.servers.device) { Task { await act {} } }
        .alert(
            "\(providerName(settingKey ?? "")) key",
            isPresented: Binding(get: { settingKey != nil }, set: { if !$0 { settingKey = nil; newKey = "" } })
        ) {
            SecureField("Key", text: $newKey)
            Button("Save") {
                if let provider = settingKey {
                    let entered = newKey.trimmed
                    Task { await act { _ = try await model.servers.client(server).setKey(provider: provider, key: entered, assistant: nil) } }
                }
            }
            .disabled(newKey.trimmed.isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("For every assistant here. Tried once before it is kept.")
        }
        .alert("Recovery kit", isPresented: $askingPassphrase) {
            SecureField("Passphrase, 8 characters or more", text: $passphrase)
            Button("Make it") {
                let entered = passphrase
                passphrase = ""
                Task { await act { kit = try await model.servers.client(server).recoveryKit(passphrase: entered) } }
            }
            .disabled(passphrase.count < 8)
            Button("Cancel", role: .cancel) { passphrase = "" }
        } message: {
            Text("With it and a backup, everything on this server can be brought back. Keep it away from the server, and the passphrase in your password manager.")
        }
        .alert("Remove \(host(server))?", isPresented: $removing) {
            TextField(exeVmName(server) ?? "", text: $confirm)
                .autocorrectionDisabled()
            Button("Remove", role: .destructive) {
                confirm = ""
                Task {
                    do {
                        try await model.removeExeServer(server)
                        dismiss()
                    } catch {
                        problem = explain(error)
                    }
                }
            }
            .disabled(confirm.trimmed != exeVmName(server))
            Button("Cancel", role: .cancel) { confirm = "" }
        } message: {
            Text("Everything on it goes for good, and nothing is kept: make a recovery kit and download a backup first if you need one. Type \(exeVmName(server) ?? "") to remove it.")
        }
    }

    /// Its model, and whether this device is in it.
    private func assistantNote(_ assistant: ServerAssistant) -> String {
        let joined = model.session == nil || model.isSignedIn(server: server, assistant: assistant.name)
        return assistant.settings.model.modelId + (joined ? "" : " · Not joined from home")
    }

    private func keySource(_ key: ProviderKey) -> String {
        switch key.source {
        case .env: "From the server's environment (\(key.variables.joined(separator: ", ")))"
        case .server: "Set here, for every assistant. Tap to change it."
        case .assistant: "Set for one assistant"
        case .none: "None yet. Tap to add your key."
        }
    }

    /// Asks the server for a newer release now, rather than at its hourly check: it installs it and
    /// restarts into it when it updates automatically.
    private func checkUpdates() async {
        checking = true
        defer { checking = false }
        await act {
            let state = try await model.servers.client(server).checkUpdates()
            updateNote = state.error ?? state.available.map { version in
                state.automatic
                    ? "Installing \(version). The server restarts in a minute; come back then."
                    : "\(version) is out. Turn on Update automatically to install it."
            } ?? "No newer release yet."
        }
    }

    private func reload() async throws {
        let client = try model.servers.client(server)
        info = try await client.info()
        keys = try await client.keys(assistant: nil)
    }

    /// Runs a change, then reads the server again.
    private func act(_ action: () async throws -> Void) async {
        do {
            try await action()
            try await reload()
            problem = nil
        } catch {
            problem = explain(error)
        }
    }
}

/// A new assistant: its name, its model, and who it is for.
private struct NewAssistantView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let server: String
    let keys: [ProviderKey]
    let address: String?
    let changed: () async throws -> Void
    @State private var name = ""
    @State private var provider: String
    @State private var modelId: String
    @State private var forMe: Bool
    @State private var person = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var made: MadeAssistant?

    init(server: String, keys: [ProviderKey], address: String?, changed: @escaping () async throws -> Void) {
        self.server = server
        self.keys = keys
        self.address = address
        self.changed = changed
        let first = keys.first { $0.source != .none }?.provider ?? "anthropic"
        _provider = State(initialValue: first)
        _modelId = State(initialValue: defaultModels[first] ?? "")
        _forMe = State(initialValue: address != nil)
    }

    private var ready: [String] { keys.filter { $0.source != .none }.map(\.provider) }

    /// Whether the home can join it now: it has federation, at an address this server reaches.
    private var homeCanJoin: Bool { model.homeProblem == nil }

    var body: some View {
        Form {
            if let made {
                if let pairing = made.pairing {
                    Section {
                        if let link = URL(string: pairing.link) {
                            ShareLink(item: link, message: Text("Your assistant on Nudge")) {
                                Label("Send the link", systemImage: "square.and.arrow.up")
                            }
                        }
                    } header: {
                        Text("\(made.assistant.settings.displayName) is ready for \(person.trimmed)")
                    } footer: {
                        Text("Send them this link, or have them type the code \(pairing.code) in the Nudge app. It works once, for ten minutes.")
                    }
                } else {
                    Section {
                        Text("You joined it from home: its rooms are beside your own.")
                    } header: {
                        Text("\(made.assistant.settings.displayName) is ready")
                    }
                }
            } else {
                Section {
                    TextField("Its name", text: $name)
                } footer: {
                    Text("In its address: \(slugOf(name).isEmpty ? "…" : slugOf(name))")
                }
                Section("Model") {
                    Picker("Provider", selection: $provider) {
                        ForEach(["anthropic", "openai", "opencode-go"], id: \.self) { option in
                            Text(providerName(option) + (ready.contains(option) ? "" : " (add a key on the server first)"))
                                .tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .onChange(of: provider) { _, option in modelId = defaultModels[option] ?? "" }
                    TextField("Model id", text: $modelId)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
                Section("Who is it for?") {
                    Picker("Who is it for?", selection: $forMe) {
                        if model.session != nil {
                            Text("Me: I join it from my home, and keep one sign-in").tag(true)
                        }
                        Text("Someone else: it is their home, and they are its admin").tag(false)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if !forMe {
                        TextField("Their name", text: $person)
                    }
                }
                if forMe {
                    HomeFederationSection()
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red) }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(busy)
        .navigationTitle("New assistant")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if made != nil {
                    Button("Done") { dismiss() }
                } else if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Make it") { Task { await create() } }
                        .disabled(slugOf(name).isEmpty || modelId.trimmed.isEmpty || (forMe ? !homeCanJoin : person.trimmed.isEmpty))
                }
            }
        }
    }

    private func create() async {
        busy = true
        defer { busy = false }
        do {
            let madeFor: AssistantFor = if forMe, let address = model.memberships?.address ?? address {
                .me(address: address)
            } else {
                .someonesHome(displayName: person.trimmed)
            }
            made = try await model.createAssistant(
                on: server,
                NewAssistant(
                    name: slugOf(name),
                    settings: AssistantSettings(
                        displayName: name.trimmed, model: ModelChoice(provider: provider, modelId: modelId.trimmed),
                        timeZone: nil, instructions: nil, budget: nil),
                    madeFor: madeFor))
            problem = nil
            try? await changed()
        } catch {
            problem = explain(error)
        }
    }
}

/// One style or autonomy level in its picker, with what it means; the server's default is marked.
private struct MannerChoice: View {
    let label: LocalizedStringKey
    let hint: LocalizedStringKey
    var isDefault = false

    var body: some View {
        VStack(alignment: .leading) {
            HStack(spacing: 4) {
                Text(label)
                if isDefault {
                    Text(verbatim: "·").foregroundStyle(.secondary)
                    Text("Default").foregroundStyle(.secondary)
                }
            }
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// An assistant's settings, and deleting it.
private struct AssistantView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let server: String
    let assistant: ServerAssistant
    let changed: () async throws -> Void
    @State private var displayName: String
    @State private var chosenModel: ModelChoice
    /// The server's model catalog; nil until read, and on an older server that has none.
    @State private var catalog: [ServerModelProvider]?
    @State private var instructions: String
    /// Nil until picked: the server's default, concise and balanced.
    @State private var style: AssistantStyle?
    @State private var autonomy: AssistantAutonomy?
    @State private var deleting = false
    @State private var confirm = ""
    @State private var problem: String?
    @State private var joining = false

    init(server: String, assistant: ServerAssistant, changed: @escaping () async throws -> Void) {
        self.server = server
        self.assistant = assistant
        self.changed = changed
        _displayName = State(initialValue: assistant.settings.displayName)
        _chosenModel = State(initialValue: assistant.settings.model)
        _instructions = State(initialValue: assistant.settings.instructions ?? "")
        _style = State(initialValue: assistant.settings.style)
        _autonomy = State(initialValue: assistant.settings.autonomy)
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $displayName)
            }
            Section {
                ModelPicker(catalog: catalog, chosen: $chosenModel) { provider, key in
                    let client = try model.servers.client(server)
                    _ = try await client.setKey(provider: provider, key: key, assistant: nil)
                    await loadCatalog()
                }
            } header: {
                Text("Model")
            } footer: {
                Text("Changing only the model switches it at once: the assistant keeps running, and the next answer comes from the new model. Other changes restart it.")
            }
            Section {
                TextField("Instructions", text: $instructions, axis: .vertical)
                    .lineLimit(3...12)
            } header: {
                Text("Instructions")
            } footer: {
                Text("Said to the model before every conversation")
            }
            Section {
                Picker("Style", selection: Binding(get: { style ?? .concise }, set: { style = $0 })) {
                    MannerChoice(label: "Concise", hint: "The answer first, in as few words as do the job.", isDefault: true)
                        .tag(AssistantStyle.concise)
                    MannerChoice(label: "Balanced", hint: "The answer, then the context that helps act on it.")
                        .tag(AssistantStyle.balanced)
                    MannerChoice(label: "Detailed", hint: "The answer, then the reasons, sources and trade-offs.")
                        .tag(AssistantStyle.detailed)
                }
                .pickerStyle(.inline)
            }
            Section {
                Picker("Autonomy", selection: Binding(get: { autonomy ?? .balanced }, set: { autonomy = $0 })) {
                    MannerChoice(label: "Cautious", hint: "Says what it will do and waits before longer work or changes.")
                        .tag(AssistantAutonomy.cautious)
                    MannerChoice(
                        label: "Balanced", hint: "Asks only when a wrong guess is costly or the request is unclear.",
                        isDefault: true)
                        .tag(AssistantAutonomy.balanced)
                    MannerChoice(label: "Independent", hint: "Makes the calls itself, also on bigger tasks, and finishes the job.")
                        .tag(AssistantAutonomy.independent)
                }
                .pickerStyle(.inline)
            } footer: {
                Text("Actions the tools ask approval for still wait for you at every level.")
            }
            if let problem {
                Section { Text(problem).foregroundStyle(.red) }
            }
            if model.session != nil, !model.isSignedIn(server: server, assistant: assistant.name) {
                HomeFederationSection()
                Section {
                    Button(joining ? "Joining…" : "Join it from home", systemImage: "person.badge.plus") {
                        Task { await join() }
                    }
                    .disabled(joining || model.homeProblem != nil)
                } footer: {
                    Text("Its rooms show beside your home's, and you are its admin and an owner of this server.")
                }
            }
            Section {
                Button("Delete this assistant", role: .destructive) { deleting = true }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(assistant.settings.displayName)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(displayName.trimmed.isEmpty || chosenModel.modelId.trimmed.isEmpty)
            }
        }
        .task { await loadCatalog() }
        .alert("Delete \(assistant.settings.displayName)?", isPresented: $deleting) {
            TextField(assistant.name, text: $confirm)
                .autocorrectionDisabled()
            Button("Delete", role: .destructive) {
                Task { await act { _ = try await model.servers.client(server).deleteAssistant(name: assistant.name) } }
            }
            .disabled(confirm.trimmed != assistant.name)
            Button("Cancel", role: .cancel) { confirm = "" }
        } message: {
            Text("Its rooms, history and memory go. The server keeps a backup for 30 days. Type \(assistant.name) to delete it.")
        }
    }

    private func join() async {
        joining = true
        defer { joining = false }
        do {
            try await model.joinFromHome(server: server, assistant: assistant.name)
            problem = nil
            try? await changed()
        } catch {
            problem = explain(error)
        }
    }

    /// Older servers have no catalog (404); the model id is typed then.
    private func loadCatalog() async {
        catalog = try? await model.servers.client(server).models(assistant: assistant.name)
    }

    private func save() async {
        let picked = ModelChoice(provider: chosenModel.provider, modelId: chosenModel.modelId.trimmed)
        var settings = assistant.settings
        settings.displayName = displayName.trimmed
        settings.model = picked
        settings.instructions = instructions.trimmed.isEmpty ? nil : instructions.trimmed
        settings.style = style
        settings.autonomy = autonomy
        var onlyModel = assistant.settings
        onlyModel.model = picked
        await act {
            let client = try model.servers.client(server)
            if settings == assistant.settings {
                return
            } else if settings == onlyModel {
                // The model alone switches live; anything else reopens the assistant.
                _ = try await client.setModel(name: assistant.name, model: picked)
            } else {
                _ = try await client.updateAssistant(name: assistant.name, settings: settings)
            }
        }
    }

    /// Runs a change, then goes back to the server, read again.
    private func act(_ action: () async throws -> Void) async {
        do {
            try await action()
            try? await changed()
            dismiss()
        } catch {
            problem = explain(error)
        }
    }
}
