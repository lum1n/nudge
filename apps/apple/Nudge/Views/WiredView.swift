import Nudge
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// A server's Wired: an encrypted network between the person's servers that needs no open port at
/// home. Home holds the network; a server with a public HTTPS address, such as one on exe.dev,
/// joins it and serves a relay there, through which they reach each other. A server too old for it
/// says so, with a check for the release that has it.
struct WiredSection: View {
    @Environment(AppModel.self) private var model
    let server: String
    @State private var state: WiredState?
    /// Another owned server that holds a network this one can join, once looked up.
    @State private var root: String?
    @State private var busy = false
    /// Whether this device is joining the network.
    @State private var connecting = false
    @State private var problem: String?
    /// Why the server can't run Wired, when it answered that it can't.
    @State private var unsupported: String?
    @State private var turningOff = false
    /// The Wired name to make the home's address, while asking.
    @State private var usingAddress: String?
    /// The member to remove from the network, while asking.
    @State private var removing: String?
    /// The name this server takes in the network, as the owner typed it; the server's own until then.
    @State private var name = ""

    var body: some View {
        // Always one section, so the task below runs: on a view with nothing in it, it wouldn't.
        Section {
            if let unsupported {
                Text(unsupported).foregroundStyle(.secondary)
                Button(busy ? "Checking…" : "Check for updates", systemImage: "arrow.down.circle") {
                    Task { await checkUpdates() }
                }
                .disabled(busy)
            } else if let state {
                row(state)
            } else if problem == nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking Wired…").foregroundStyle(.secondary)
                }
            }
            if let problem {
                Text(problem).foregroundStyle(unsupported == nil ? Color.red : Color.secondary)
            }
        } header: {
            Text("Wired")
        } footer: {
            Text("Your servers reach each other over Wired, encrypted, with no port open at home: home holds the network, and servers with a public address join it.")
        }
        .alert("Turn off Wired here?", isPresented: $turningOff) {
            Button("Turn off", role: .destructive) {
                Task { await act { try await model.servers.client(server).disableWired() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(state?.state == .root
                ? "Your servers stop reaching each other through this network."
                : "This server leaves the network, and stops reaching your other servers through it.")
        }
        .alert(
            "Use http://nudge.\(usingAddress ?? "").wired as your home's address?",
            isPresented: Binding(get: { usingAddress != nil }, set: { if !$0 { usingAddress = nil } })
        ) {
            Button("Use it") {
                if let name = usingAddress {
                    Task { await perform { try await model.useWiredAddress(name: name) } }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your other servers then reach your home over Wired. Your home's address is who it is to other assistants: the ones you joined from home have to be joined again.")
        }
        .alert(
            "Remove \(removing ?? "") from the network?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let name = removing {
                    Task { await act { try await model.servers.client(server).removeWiredMember(name: name) } }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if state?.members.contains(where: { $0.name == removing && $0.device }) == true {
                Text("It can't reach this server over Wired any more, and has to be connected again. Do this when it's lost or sold, and sign it out too.")
            } else {
                Text("It no longer reaches your servers over Wired, and can't join again with its key. A new server can then use the name.")
            }
        }
        .task(id: state?.state == .starting) {
            await read()
            while state?.state == .starting, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await read()
            }
        }
        // The list of members shows this device joining and leaving.
        .onChange(of: model.servers.device) { Task { await read() } }
    }

    /// Whether this server has a public HTTPS address, which joining needs: it serves its relay there.
    private var isPublic: Bool { server.hasPrefix("https://") }

    /// The name the owner typed, or nil to keep the server's own.
    private var picked: String? {
        let typed = name.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty || typed == state?.name ? nil : typed
    }

    private var nameIsValid: Bool { picked.map(isWiredName) ?? true }

    /// A name Wired accepts as it is: 1–63 lowercase letters, digits and dashes, not starting or
    /// ending with a dash.
    private func isWiredName(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/) != nil
    }

    @ViewBuilder private func row(_ state: WiredState) -> some View {
        switch state.state {
        case .off, .error:
            if state.state == .error {
                Text(state.error ?? "Wired stopped.").foregroundStyle(.secondary)
                Button("Turn off Wired", role: .destructive) { turningOff = true }.disabled(busy)
            }
            LabeledContent("Name") {
                TextField(state.name ?? "box", text: $name)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
            }
            if let picked, !isWiredName(picked) {
                Text("Lowercase letters, digits and dashes, such as box.")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Text("Others reach it at http://nudge.\(picked ?? state.name ?? "box").wired")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let root, isPublic {
                Button("Join \(host(root))'s network", systemImage: "point.3.connected.trianglepath.dotted") {
                    Task { await join(root) }
                }
                .disabled(busy || !nameIsValid)
            }
            Button("Hold a network here", systemImage: "network") {
                Task { await act { try await model.servers.client(server).enableWired(name: picked) } }
            }
            .disabled(busy || !nameIsValid)
            if root == nil, isPublic {
                Text("Or join one: hold a network on your home server first, then come back here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .unavailable:
            Text("This server's release has no Wired.").foregroundStyle(.secondary)
        case .starting:
            HStack {
                ProgressView().controlSize(.small)
                Text("Starting Wired…")
            }
        case .root, .member:
            Label(
                state.state == .root ? "Holds the network as \(state.name ?? "this server")" : "In the network as \(state.name ?? "this server")",
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
            ForEach(state.members.filter { $0.name != state.name }, id: \.name) { member in
                memberLabel(member)
                    .swipeActions {
                        // This device is taken out in its own section, which also tells the device.
                        if state.state == .root, !isThisDevice(member) {
                            Button("Remove", role: .destructive) { removing = member.name }
                        }
                    }
            }
            if state.state == .root, state.members.contains(where: { !$0.anchor && !$0.device }) {
                Text("Swipe a server to remove it, as when it's gone: a new server can then take its name.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if state.state == .root, state.relays.isEmpty {
                Text("No server with a public address has joined yet: open one of them here and join this network.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // A server with a public address is reached from anywhere as it is, and without a relay
            // the device wouldn't find home from elsewhere.
            if state.state == .root, !state.relays.isEmpty, !isPublic, model.servers.device == nil {
                Button(connecting ? "Connecting…" : "Reach it from this device anywhere", systemImage: "link") {
                    Task { await connectDevice() }
                }
                .disabled(busy)
                Text("This device joins the network, and then talks to this server over Wired: at home, and away from it with no VPN.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let name = state.name {
                Text("Others reach it at http://nudge.\(name).wired")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if isHome, model.homeReach != .wired {
                    Button("Use as your home's address", systemImage: "house") { usingAddress = name }
                        .disabled(busy)
                }
            }
            Button("Turn off Wired", role: .destructive) { turningOff = true }.disabled(busy)
        }
    }

    @ViewBuilder private func memberLabel(_ member: WiredMember) -> some View {
        if member.anchor {
            Label("\(member.name) (holds it)", systemImage: "server.rack")
        } else if isThisDevice(member) {
            Label("\(member.name) (this device)", systemImage: "iphone.and.ipad")
        } else if member.device {
            Label("\(member.name) (a phone or computer)", systemImage: "iphone.and.ipad")
        } else {
            Label(member.name, systemImage: "server.rack")
        }
    }

    private func isThisDevice(_ member: WiredMember) -> Bool {
        model.servers.isOverWired(server) && model.servers.device?.name == member.name
    }

    private func connectDevice() async {
        connecting = true
        defer { connecting = false }
        await perform { try await model.servers.connectDevice(server, name: thisDeviceName()) }
    }

    /// Whether this server is where the person's home is.
    private var isHome: Bool {
        guard let home = model.account?.server else { return false }
        return home.trimmingCharacters(in: ["/"]) == server.trimmingCharacters(in: ["/"])
    }

    private func read() async {
        do {
            show(try await model.servers.client(server).wired())
            if state?.state == .off || state?.state == .error {
                root = await model.servers.wiredRoot(except: server)
            }
        } catch NudgeError.Status(404, _) {
            state = nil
            unsupported = "This server's Nudge is older than Wired. It installs new releases itself; check for one now."
        } catch {
            problem = explain(error)
        }
    }

    /// Home lists this server's relay and this server joins with home's invite, which stays in the app.
    private func join(_ root: String) async {
        await act {
            try await model.servers.client(root).connectWired(
                other: try model.servers.client(server), otherUrl: server, name: picked)
        }
    }

    /// Asks the server for a newer release, which it installs and restarts into when updates are
    /// automatic; then Wired is read again.
    private func checkUpdates() async {
        busy = true
        defer { busy = false }
        do {
            let updates = try await model.servers.client(server).checkUpdates()
            problem = updates.error
                ?? updates.available.map { "Installing \($0). The server restarts in a minute; come back then." }
                ?? "No newer release yet."
        } catch {
            problem = explain(error)
        }
    }

    private func act(_ action: () async throws -> WiredState) async {
        busy = true
        defer { busy = false }
        do {
            show(try await action())
        } catch {
            problem = explain(error)
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await action()
            problem = nil
        } catch {
            problem = explain(error)
        }
    }

    private func show(_ next: WiredState) {
        unsupported = nil
        state = next
        problem = nil
        if next.state == .root || next.state == .member { name = "" }
    }

    private func host(_ server: String) -> String {
        URL(string: server)?.host() ?? server
    }
}

/// This device in the server's Wired network: how it is connected, and disconnecting it. Shown
/// also when the server can't be reached, when going back to its own address may be what helps.
struct WiredDeviceSection: View {
    @Environment(AppModel.self) private var model
    let server: String
    @State private var path: WiredPath?
    @State private var busy = false
    @State private var problem: String?
    @State private var asking = false

    var body: some View {
        Section("This device") {
            VStack(alignment: .leading) {
                Label("This device talks to this server over Wired", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Group {
                    switch path {
                    case .direct: Text("Connected directly")
                    case .relay: Text("Connected through a relay, which sees only encrypted data")
                    case nil: Text("Connects when it's needed")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if let problem { Text(problem).foregroundStyle(.red) }
            Button("Disconnect this device", role: .destructive) { asking = true }.disabled(busy)
        }
        .alert("Disconnect this device?", isPresented: $asking) {
            Button("Disconnect", role: .destructive) { Task { await disconnect() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This device then reaches this server only at \(server): on the same network as the server, or through a VPN.")
        }
        .task {
            while !Task.isCancelled {
                path = await wiredPath()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func disconnect() async {
        busy = true
        defer { busy = false }
        do {
            try await model.servers.disconnectDevice(server)
        } catch {
            problem = explain(error)
        }
    }
}

/// What this device is called in the network: iOS gives apps only its model, such as "iPhone".
@MainActor private func thisDeviceName() -> String {
    #if os(iOS)
    UIDevice.current.name
    #else
    Host.current().localizedName ?? "Mac"
    #endif
}
