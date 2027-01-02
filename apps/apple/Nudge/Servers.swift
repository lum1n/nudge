// The servers this device owns (ADR 11), with a server token each, and the exe.dev token servers
// are made with. The list is kept at home too, so every device of the person's sees it. The addresses are in the user defaults, the tokens in the keychain like the
// player tokens; none is sent to a server but the one it belongs to.
import Foundation
import Nudge
import Observation

@MainActor @Observable
final class Servers {
    /// The addresses of the servers this device signed in to as an owner.
    private(set) var owned: [String]
    /// This device's place in a home's Wired network, over which it then reaches that server.
    private(set) var device: WiredDevice?

    @ObservationIgnored private let defaults = UserDefaults.standard
    private static let ownedKey = "servers"
    private static let atHomeKey = "servers.atHome"

    init() {
        owned = (defaults.stringArray(forKey: Self.ownedKey) ?? []).sorted()
        // Before anything is sent: what is for a server this device reaches over Wired goes that way.
        setWiredDirectory(path: Self.wiredDirectory().path)
        device = wiredDevice()
    }

    /// Where the device's Wired key is kept, out of backups: it is this device's alone.
    private static func wiredDirectory() -> URL {
        var directory = URL.applicationSupportDirectory.appending(path: "Nudge/wired", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        return directory
    }

    /// Puts this device in the network `server` holds; it must reach the server now.
    func connectDevice(_ server: String, name: String) async throws {
        defer { device = wiredDevice() }
        _ = try await client(server).connectThisDevice(server: server, name: name)
    }

    /// Takes this device out of the network again, also when the server can't be reached.
    func disconnectDevice(_ server: String) async throws {
        defer { device = wiredDevice() }
        try await client(server).disconnectThisDevice()
    }

    /// Whether `server` is the one this device reaches over Wired.
    func isOverWired(_ server: String) -> Bool {
        device?.server == server.trimmingCharacters(in: ["/"])
    }

    /// The server's own API, signed in as an owner when this device has a server token for it.
    func client(_ server: String) throws -> ServerClient {
        try ServerClient(server: server, tokens: tokens(server), clientName: "nudge-apple", platform: Push.platformName)
    }

    /// Keeps a server token, as setup and signing in as an owner give one; nil when the client
    /// stored it already.
    func remember(_ server: String, token: String? = nil) {
        if let token { tokens(server).set(token: token) }
        guard !owned.contains(server) else { return }
        owned = (owned + [server]).sorted()
        save()
    }

    /// Signs this device out of a server's own API, as far as it can be reached.
    func forget(_ server: String) async {
        // While it is an owner still: the server takes the device off its list.
        if isOverWired(server) { try? await disconnectDevice(server) }
        try? await client(server).signOut()
        tokens(server).set(token: nil)
        owned.removeAll { $0 == server }
        save()
    }

    /// Whether the server was on the list at home when this device last looked, so one gone from
    /// there was taken off on another device, rather than not put there yet.
    func wasAtHome(_ server: String) -> Bool {
        (defaults.stringArray(forKey: Self.atHomeKey) ?? []).contains(server.trimmingCharacters(in: ["/"]))
    }

    /// The servers on the list at home, as it just said.
    func setAtHome(_ servers: Set<String>) {
        defaults.set(servers.map { $0.trimmingCharacters(in: ["/"]) }.sorted(), forKey: Self.atHomeKey)
    }

    /// The owned server that holds a Wired network (other than `except`), if any: the home that
    /// new servers join. With `holding`, only one whose network has that member.
    func wiredRoot(except: String? = nil, holding member: String? = nil) async -> String? {
        for server in owned where server != except {
            guard let client = try? client(server), let state = try? await client.wired(), state.state == .root
            else { continue }
            if let member, !state.members.contains(where: { $0.name == member }) { continue }
            return server
        }
        return nil
    }

    /// The exe.dev token the person pasted, to make and remove servers with.
    var exeToken: String? {
        get { KeychainTokens(service: "nudge-exe", account: "exe.dev").get() }
        set { KeychainTokens(service: "nudge-exe", account: "exe.dev").set(token: newValue) }
    }

    /// The app's SSH key for exe.dev, made the first time. Signing in adds it to the person's
    /// account, and the exe.dev token is signed with it.
    func exeKey() throws -> String {
        let store = KeychainTokens(service: "nudge-exe", account: "key")
        if let key = store.get() { return key }
        let key = try exeNewKey().privateKey
        store.set(token: key)
        return key
    }

    private func tokens(_ server: String) -> KeychainTokens {
        KeychainTokens(service: "nudge-server", account: server.trimmingCharacters(in: ["/"]))
    }

    private func save() {
        defaults.set(owned, forKey: Self.ownedKey)
    }
}
