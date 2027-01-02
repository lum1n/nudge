// The signed-in account and its clients: the player's home, one assistant on one server, and the
// assistants they joined from there (ADR 10). Tokens are in the keychain, each client's views and
// outbox in a SQLite file of its own. Push registration goes through here too.
import Foundation
import Nudge
import Observation
import SwiftUI

/// An assistant the app is signed in to: the home is kept in the user defaults, the assistants
/// joined from it too, and the tokens in the keychain.
struct Account: Codable, Equatable, Hashable {
    var server: String
    var assistant: String
    /// The assistant's display name, for titles.
    var assistantName: String
    /// Signed in as a person of its own there, not joined from home: a standalone server, outside
    /// the person's cluster, which home's memberships never name.
    var standalone: Bool?

    var isStandalone: Bool { standalone == true }

    var keychainAccount: String { "\(server)|\(assistant)" }

    func isAt(server: String, assistant: String) -> Bool {
        self.server.trimmingCharacters(in: ["/"]) == server.trimmingCharacters(in: ["/"])
            && self.assistant == assistant
    }
}

/// A room of one of the signed-in assistants. As a string, for `@SceneStorage` and for the
/// windows that open on one room: the account and the room, split by a unit separator.
struct RoomRef: Hashable, Codable, RawRepresentable {
    var account: String
    var room: String

    init(account: String, room: String) {
        self.account = account
        self.room = room
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        self.init(account: String(parts[0]), room: String(parts[1]))
    }

    var rawValue: String { "\(account)\u{1F}\(room)" }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let ref = RoomRef(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a room: \(raw)"))
        }
        self = ref
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A signed-in assistant with its client and the views every screen needs.
@MainActor @Observable
final class Session {
    let account: Account
    let client: NudgeClient
    let connection: Observed<ConnectionStatus>
    let roomList: Observed<RoomListUpdate>
    /// Who the player is there, once the server said.
    var me: MeInfo?
    /// Which native pushes the server sends; nil until asked, or when it sends none.
    var pushPlatforms: PushPlatforms?
    /// The values only the player sees, for the app to cover until they are held. In memory only,
    /// never in the cache on disk.
    private(set) var privateValues: [String] = []
    @ObservationIgnored var registeredToken: String?
    /// What the server knows the device by: the APNs token, or the relay's handle for it.
    @ObservationIgnored var registeredDevice: String?

    init(account: Account, client: NudgeClient) {
        self.account = account
        self.client = client
        client.connect()
        connection = client.observeConnectionState()
        roomList = client.observeRoomListState()
    }

    /// The server no longer takes this device's token here (4401).
    var signedOut: Bool {
        if case .closed(code: 4401, _) = connection.value { return true }
        return false
    }

    /// Reads the private values again; the ones it has stay when the server can't be reached.
    func loadPrivateValues() async {
        if let values = try? await client.privateValues() { setPrivateValues(values) }
    }

    func setPrivateValues(_ values: [PrivateValue]) {
        let values = values.map(\.value)
        if values != privateValues { privateValues = values }
    }

    func close() {
        connection.close()
        roomList.close()
        client.disconnect()
        privateValues = []
    }
}

/// By the object, as sheets about one session need.
extension Session: Identifiable {}

@MainActor @Observable
final class AppModel {
    /// The player's home.
    private(set) var session: Session?
    /// The assistants the player joined from home, that this device is signed in to.
    private(set) var places: [Session] = []
    /// Where the player joined, as their home says; nil until it did, or without federation there.
    private(set) var memberships: Memberships?
    /// Whether the home has federation: false once it said it hasn't, nil until it said.
    private(set) var homeFederation: Bool?
    /// The app's open windows, each with its own room.
    private(set) var windows: [WindowState] = []
    /// A room a notification opened before any window was there, for the first one.
    @ObservationIgnored private var pendingOpen: RoomRef?
    /// Whether the sockets are open; nil until a window said.
    @ObservationIgnored private var active: Bool?
    /// Why the app signed out on its own, for the sign-in screen.
    var signedOutBecause: String?
    /// The servers this device owns, and the exe.dev token it makes new ones with.
    let servers = Servers()
    /// When the app last left the screen, on the clock that runs while the device sleeps.
    @ObservationIgnored private var inactiveSince: ContinuousClock.Instant?
    /// Speech to text for the composer, on this device.
    let speech = Speech()
    /// Where the player is, told to home while the app is open, if they turned it on.
    let location = LocationSharing()
    /// The places the device watches for reminders when the player gets there, if they turned it on.
    let geofences = Geofences()

    var account: Account? { session?.account }
    var client: NudgeClient? { session?.client }
    var connection: Observed<ConnectionStatus>? { session?.connection }
    /// Who the player is at home.
    var me: MeInfo? { session?.me }
    var pushPlatforms: PushPlatforms? { session?.pushPlatforms }

    /// Every signed-in assistant, home first.
    var sessions: [Session] { (session.map { [$0] } ?? []) + places }

    @ObservationIgnored private var deviceToken: String?
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var rejoining: Set<String> = []
    @ObservationIgnored private let defaults = UserDefaults.standard
    private static let accountKey = "account"
    private static let placesKey = "places"

    init() {
        if let data = defaults.data(forKey: Self.accountKey),
            let account = try? JSONDecoder().decode(Account.self, from: data)
        {
            start(account)
        }
    }

    func session(for account: String) -> Session? {
        sessions.first { $0.account.keychainAccount == account }
    }

    /// Trades a pairing code for a token, and signs in.
    func signIn(server: String, assistant: Assistant, code: String) async throws {
        let account = Account(server: server, assistant: assistant.name, assistantName: assistant.displayName)
        let tokens = KeychainTokens(account: account.keychainAccount)
        let client = try NudgeClient(config: config(for: account), tokens: tokens)
        let entered = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if entered.hasPrefix("nudge_") {
            // A token from `nudge token <player>` signs in as it is; checked before it is kept.
            tokens.set(token: entered)
            do {
                _ = try await client.me()
            } catch {
                tokens.set(token: nil)
                throw error
            }
        } else {
            _ = try await client.pair(code: entered)
        }
        defaults.set(try JSONEncoder().encode(account), forKey: Self.accountKey)
        signedOutBecause = nil
        start(account, client: client)
        Push.requestPermission()
    }

    /// Sets a server up with what the wizard asked (ADR 11), and signs in as its owner. Signed out,
    /// its new assistant becomes the person's home. Signed in at home, it is started from there:
    /// home vouches for the person, so its first player is them and its owner their address. With
    /// federation it is joined from home at once, landing on that player; without, it stays
    /// standalone, and can join the cluster later (`joinCluster`).
    func setUpServer(_ server: String, choices: SetupChoices) async throws -> SetUpServer {
        if session != nil, choices.federation, let problem = homeProblem { throw problem }
        var choices = choices
        if let home = session, memberships?.address != nil {
            do {
                choices.homeAssertion = try await home.client.ownerAssertion(server: server.trimmingCharacters(in: ["/"]))
            } catch {
                // A standalone server home can't vouch for becomes a home of its own instead.
                if choices.federation { throw error }
            }
        }
        let done = try await setUp(server: server, choices: choices, clientName: "nudge-apple", platform: Push.platformName)
        servers.remember(server, token: done.serverToken)
        if session != nil, !choices.federation {
            let account = Account(
                server: server, assistant: done.assistant,
                assistantName: choices.displayName ?? done.assistant, standalone: true)
            KeychainTokens(account: account.keychainAccount).set(token: done.token)
            if let place = open(account) {
                places.append(place)
                savePlaces()
            }
            return .standalone
        }
        if session != nil {
            // The owner API invites and joins from here on; the setup player's token isn't needed.
            var setupConfig = config(for: Account(server: server, assistant: done.assistant, assistantName: done.assistant))
            setupConfig.cachePath = nil
            try? await NudgeClient(config: setupConfig, tokens: MemoryTokens(done.token)).signOut()
            try await joinFromHome(server: server, assistant: done.assistant)
            return .joined
        }
        let account = Account(server: server, assistant: done.assistant, assistantName: choices.displayName ?? done.assistant)
        KeychainTokens(account: account.keychainAccount).set(token: done.token)
        defaults.set(try JSONEncoder().encode(account), forKey: Self.accountKey)
        signedOutBecause = nil
        start(account)
        Push.requestPermission()
        return .home
    }

    /// Who can reach the home as other servers do: at its federation address once it has one,
    /// else where this device reaches it. Nil while signed out.
    var homeReach: Reach? {
        guard let home = session else { return nil }
        if let address = memberships?.address, let at = address.firstIndex(of: "@"),
            let slash = address.lastIndex(of: "/"), at < slash
        {
            let server = String(address[address.index(after: at)..<slash])
            return reach(server: server.contains("://") ? server : "https://\(server)")
        }
        return reach(server: home.account.server)
    }

    /// Why the home can't join assistants on other servers yet, if it can't.
    var homeProblem: ServerProblem? {
        guard session != nil else { return nil }
        if homeReach == .private { return .privateHome }
        if homeFederation == false { return .noFederation }
        return nil
    }

    /// Turns federation on at home, at the address this device reaches it, so the person can join
    /// assistants elsewhere. Needs them to be an admin there.
    func turnOnFederation() async throws {
        guard let home = session else { return }
        try await setHomeAddress(home.account.server.trimmingCharacters(in: ["/"]))
    }

    /// Moves the home's federation address to its Wired one, `http://nudge.<name>.wired`, which
    /// every server in its Wired network reaches, with no port open at home. The address is the
    /// home's identity: assistants joined from the old one have to be joined again.
    func useWiredAddress(name: String) async throws {
        try await setHomeAddress("http://nudge.\(name).wired")
    }

    /// Sets the address other servers know the home by: federation's `server`, turned on.
    private func setHomeAddress(_ server: String) async throws {
        guard let home = session else { return }
        try await setFederationAddress(of: home.client, server)
        memberships = try await home.client.memberships()
        homeFederation = true
    }

    /// Turns federation on for the assistant `client` is signed in to, at `server`, the address
    /// other servers know it by. Needs the player to be an admin there.
    private func setFederationAddress(of client: NudgeClient, _ server: String) async throws {
        let setups = try await client.extensionSetups()
        guard let federation = setups.first(where: { $0.from.hasSuffix("federation") }) else {
            throw ServerProblem.noFederationExtension
        }
        _ = try await client.saveExtensionSetups(
            extensions: setups
                .filter { $0.configured || $0.from == federation.from }
                .map { setup in
                    setup.from == federation.from
                        ? setup.saved(enabled: true, settings: setup.settings.merging(["server": .string(server)]) { _, new in new }, rooms: setup.rooms)
                        : setup.saved(enabled: setup.enabled, settings: setup.settings, rooms: setup.rooms)
                })
    }

    /// Whether a standalone assistant was started from this person's home, so it can join their
    /// cluster: its player there is them, by their address. Independent ones never can.
    func canJoinCluster(_ place: Session) -> Bool {
        guard place.account.isStandalone, let address = memberships?.address else { return false }
        return place.me?.player.address == address
    }

    /// Joins a standalone assistant started from home to the person's cluster (ADR 11): turns its
    /// federation on at the address this device reaches it by, and joins it from home, which lands
    /// on the same player, so its rooms and history stay. From then on it is one of home's
    /// memberships, on all their devices.
    func joinCluster(_ place: Session) async throws {
        guard let home = session, canJoinCluster(place) else { return }
        if let homeProblem { throw homeProblem }
        let server = place.account.server
        try await setFederationAddress(of: place.client, server.trimmingCharacters(in: ["/"]))
        try await ensureReachesHome(server)
        let old = KeychainTokens(account: place.account.keychainAccount).get()
        let joined = try await join(from: home, server: server, assistant: place.account.assistant)
        if let at = places.firstIndex(where: { $0 === place }) {
            places[at] = joined
        } else {
            places.append(joined)
        }
        savePlaces()
        place.close()
        // The standalone token is the same player's; the joined one replaced it in the keychain.
        if let old {
            var oldConfig = config(for: place.account)
            oldConfig.cachePath = nil
            try? await NudgeClient(config: oldConfig, tokens: MemoryTokens(old)).signOut()
        }
        await syncPlaces()
    }

    /// The home's name in its Wired network, `box` for `nudge.box.wired`, when its address is a
    /// Wired one.
    var homeWiredName: String? {
        guard homeReach == .wired, let address = memberships?.address, let at = address.firstIndex(of: "@"),
            let slash = address.lastIndex(of: "/"), at < slash
        else { return nil }
        let server = String(address[address.index(after: at)..<slash])
        guard let host = URL(string: server.contains("://") ? server : "http://\(server)")?.host() else { return nil }
        let labels = host.split(separator: ".")
        return labels.count == 3 ? String(labels[1]) : nil
    }

    /// Makes sure `server` reaches the home as other servers do: in the home's Wired network for a
    /// home on Wired, which this device puts it in when it owns the server holding that network.
    private func ensureReachesHome(_ server: String) async throws {
        switch homeReach {
        case .wired:
            guard let name = homeWiredName else { return }
            let owner = try servers.client(server)
            if let state = try? await owner.wired(), state.state == .root || state.state == .member {
                if state.members.contains(where: { $0.name == name }) { return }
                throw ServerProblem.wiredElsewhere
            }
            guard let root = await servers.wiredRoot(except: server, holding: name) else {
                throw ServerProblem.needsWired
            }
            _ = try await servers.client(root).connectWired(other: owner, otherUrl: server)
            // It joins in the background, for up to two minutes while home reaches its relay.
            for _ in 0..<75 {
                let state = try await owner.wired()
                if state.state == .member { return }
                if state.state != .starting {
                    throw NudgeError.Status(status: 502, detail: state.error ?? "The server didn't join home's Wired network.")
                }
                try await Task.sleep(for: .seconds(2))
            }
            throw NudgeError.Status(status: 504, detail: "The server is still joining home's Wired network. Try again in a minute.")
        default:
            break
        }
    }

    /// Whether this device is signed in to that assistant, as home or joined from it.
    func isSignedIn(server: String, assistant: String) -> Bool {
        sessions.contains { $0.account.isAt(server: server, assistant: assistant) }
    }

    /// Joins an assistant on a server this device owns from home, as its owner: invites the home's
    /// address, joins, and makes that guest an admin there; the server makes the person an owner by
    /// their address, so deleting the assistant later leaves them its owner. A home on Wired needs
    /// the server in its network, which this does when it can.
    func joinFromHome(server: String, assistant: String) async throws {
        guard session != nil else { return }
        if let homeProblem { throw homeProblem }
        guard let address = memberships?.address else { throw ServerProblem.noFederation }
        let owner = try servers.client(server)
        try await ensureReachesHome(server)
        // At the address this device knows the server by, which the link may write otherwise.
        _ = try await owner.invite(assistant: assistant, address: address)
        try await join(JoinLink(server: server, assistant: assistant))
        guard let place = places.first(where: { $0.account.isAt(server: server, assistant: assistant) }) else {
            throw ServerProblem.notJoined
        }
        let guest = try await place.client.me().player.id
        _ = try await owner.addOwner(assistant: assistant, playerId: guest, admin: true)
        // An admin now: Settings shows its extensions and invites.
        place.me = (try? await place.client.me()) ?? place.me
        // On the list at home, for the person's other devices; the next sync puts it there otherwise.
        if let home = session,
            let listed = try? await home.client.addOwnedServer(server: server.trimmingCharacters(in: ["/"]))
        {
            servers.setAtHome(Set(listed.map(\.server)))
        }
    }

    /// Makes an assistant on a server this device owns. One that is "for me" is joined from home
    /// at once, so its rooms show beside the home's and the person is its first admin.
    func createAssistant(on server: String, _ new: NewAssistant) async throws -> MadeAssistant {
        if case .me = new.madeFor {
            if let homeProblem { throw homeProblem }
            try await ensureReachesHome(server)
        }
        let made = try await servers.client(server).createAssistant(new: new)
        if let link = made.joinLink.flatMap(URL.init(string:)).flatMap(JoinLink.init) {
            try await join(link)
        }
        return made
    }

    /// Removes a server made on exe.dev, with everything on it: leaves its assistants joined from
    /// home, takes it out of home's Wired network, deletes the VM, and forgets it here.
    func removeExeServer(_ server: String) async throws {
        guard let token = servers.exeToken, let vm = exeVmName(server) else { throw ServerProblem.notOnExe }
        for membership in memberships?.memberships ?? []
        where membership.server.trimmingCharacters(in: ["/"]) == server.trimmingCharacters(in: ["/"]) {
            try? await leave(membership)
        }
        // Out of home's Wired network first, so a new server at this address can take its name.
        if let state = try? await servers.client(server).wired(), state.state == .member, let name = state.name,
            let root = await servers.wiredRoot(except: server, holding: name)
        {
            _ = try? await servers.client(root).removeWiredMember(name: name)
        }
        try await ExeClient(token: token).delete(name: vm)
        try await removeServer(server)
    }

    /// Takes a server off the person's list at home and signs this device out of it; their other
    /// devices follow when they next look. They stay its owner, and nothing on the server changes.
    func removeServer(_ server: String) async throws {
        if let home = session {
            do {
                try await home.client.removeOwnedServer(server: server.trimmingCharacters(in: ["/"]))
            } catch NudgeError.Status(404, _) {
                // Not on the list, or no federation at home: there is nothing to take off.
            }
        }
        await servers.forget(server)
    }

    /// The servers the person joined assistants on from home that this device doesn't manage:
    /// ones they may own but took off their list, or that it couldn't sign in to.
    var joinedServers: [String] {
        let owned = Set(servers.owned.map { $0.trimmingCharacters(in: ["/"]) })
        let joined = (memberships?.memberships ?? []).map { $0.server.trimmingCharacters(in: ["/"]) }
        return Set(joined).subtracting(owned).sorted()
    }

    /// Signs this device in to a server as its owner, with home vouching for them, and puts it back
    /// on their list at home; throws why not, as when they aren't its owner.
    func manageServer(_ server: String) async throws {
        guard let home = session else { throw ServerProblem.noFederation }
        let assertion = try await home.client.ownerAssertion(server: server)
        // The client keeps the server token it gets.
        _ = try await servers.client(server).signInFromHome(assertion: assertion)
        servers.remember(server)
        do {
            let listed = try await home.client.addOwnedServer(server: server)
            servers.setAtHome(Set(listed.map(\.server)))
        } catch NudgeError.Status(404, _) {
            // No federation at home: this device keeps it to itself.
        }
    }

    /// Matches the servers this device owns to the person's list at home (ADR 11): signs in to the
    /// ones another device put there, with an assertion from home; puts there the ones only this
    /// device knew, when their owner is the person at home; and forgets the ones taken off elsewhere.
    private func syncServers(_ home: Session) async {
        guard let address = memberships?.address, let listed = try? await home.client.ownedServers(),
            session === home
        else { return }
        var atHome = Set(listed.map { $0.server.trimmingCharacters(in: ["/"]) })
        let homeServer = home.account.server.trimmingCharacters(in: ["/"])
        for server in servers.owned {
            let key = server.trimmingCharacters(in: ["/"])
            if atHome.contains(key) || key == homeServer { continue }
            if servers.wasAtHome(key) {
                await servers.forget(server)
                continue
            }
            // Set up before owners had addresses, this device may be signed in as the setup's
            // player, beside the owner its home vouches for.
            let client = try? servers.client(server)
            guard let owner = try? await client?.info().owner else { continue }
            if owner.address != address {
                guard let owners = try? await client?.owners(), owners.contains(where: { $0.address == address })
                else { continue }
            }
            if (try? await home.client.addOwnedServer(server: key)) != nil {
                atHome.insert(key)
            }
        }
        for owned in listed {
            let local = servers.owned.first { $0.trimmingCharacters(in: ["/"]) == owned.server }
            if let local {
                // Still signed in, unless its token was revoked, as with the player it was through.
                do {
                    _ = try await servers.client(local).info()
                    continue
                } catch NudgeError.Status(401, _) {
                } catch {
                    continue
                }
            }
            let server = local ?? owned.server
            do {
                let assertion = try await home.client.ownerAssertion(server: owned.server)
                // The client keeps the server token it gets.
                _ = try await servers.client(server).signInFromHome(assertion: assertion)
                servers.remember(server)
            } catch {
                // Unreachable for now, or no longer theirs: tried again next time.
            }
        }
        servers.setAtHome(atHome)
    }

    /// Signs in to the home's server as its owner, when the player is one; quietly not otherwise.
    private func signInAsOwner(_ home: Session) async {
        let server = home.account.server
        guard !servers.owned.contains(server),
            let token = KeychainTokens(account: home.account.keychainAccount).get()
        else { return }
        do {
            // The client keeps the server token it gets.
            _ = try await servers.client(server).signIn(assistant: home.account.assistant, playerToken: token)
            servers.remember(server)
        } catch {
            // Not an owner, or an older server without the server API.
        }
    }

    /// Forgets the tokens, the device's push registrations and the cached views, everywhere.
    func signOut(because reason: String? = nil) async {
        guard let session else { return }
        // Cleared first: revoking the token closes the socket with 4401, which mustn't sign out
        // a second time.
        let places = places
        self.session = nil
        location.client = nil
        geofences.client = nil
        self.places = []
        memberships = nil
        homeFederation = nil
        for window in windows { window.forgetRooms() }
        signedOutBecause = reason
        defaults.removeObject(forKey: Self.accountKey)
        defaults.removeObject(forKey: Self.placesKey)
        for place in places { await forget(place) }
        await forget(session)
    }

    /// A window opened: it takes the room a notification opened before it was there.
    func register(_ window: WindowState) {
        guard !windows.contains(where: { $0 === window }) else { return }
        windows.append(window)
        if let pendingOpen {
            window.selectedRoom = pendingOpen
            self.pendingOpen = nil
        }
    }

    /// A window closed: the sockets stay open while another is still on screen.
    func unregister(_ window: WindowState) {
        windows.removeAll { $0 === window }
        setActive(isActive)
    }

    /// Whether any window is on screen, or about to be.
    var isActive: Bool { windows.contains { $0.phase != .background } }

    /// The rooms shown in windows the player has in front of them.
    var visibleRooms: Set<RoomRef> {
        Set(windows.filter { $0.phase == .active }.compactMap(\.selectedRoom))
    }

    /// Deletes a shared room for everyone; the windows on it leave it. The room list drops it
    /// once the server has.
    func deleteRoom(_ room: String, at session: Session) async throws {
        try await session.client.deleteRoom(room: room)
        let ref = RoomRef(account: session.account.keychainAccount, room: room)
        for window in windows { window.forget(ref) }
    }

    /// The window a tapped notification opens its room in: the one in front.
    private var frontWindow: WindowState? {
        windows.first { $0.phase == .active } ?? windows.first { $0.phase == .inactive } ?? windows.first
    }

    /// The socket is closed while the app is in the background, so the server pushes instead.
    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        if active {
            // Away this long, the device may have slept or changed networks, and its Wired
            // connection goes nowhere.
            let stale = servers.device != nil && inactiveSince.map { $0.duration(to: .now) > .seconds(20) } ?? false
            if stale {
                Task {
                    await refreshWired()
                    if self.active { resume() }
                }
            } else {
                resume()
            }
        } else {
            inactiveSince = .now
            for session in sessions { session.client.disconnect() }
        }
        location.setActive(active)
        // On leaving too: a reminder set just now is watched from then on.
        Task { await geofences.sync() }
    }

    private func resume() {
        for session in sessions {
            session.client.connect()
            session.client.retryNow()
        }
        Task { await syncPlaces() }
        // Another device may have hidden a value meanwhile.
        for session in sessions { Task { await session.loadPrivateValues() } }
    }

    /// From the push service: register it with every server once signed in.
    func didRegisterForPush(deviceToken: Data) {
        self.deviceToken = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { for session in sessions { await registerDevice(session) } }
    }

    /// The session a push is for: by the `account` it carries, or, from a server that sends none,
    /// by the assistant's name, which two servers may share.
    private func session(forPush account: String?, assistant: String?) -> Session? {
        if let account, let session = sessions.first(where: { $0.client.pushAccount() == account }) {
            return session
        }
        return sessions.first(where: { assistant == nil || $0.account.assistant == assistant })
    }

    /// A tapped notification: open its room, at the assistant it came from.
    func open(account: String?, assistant: String?, room: String?) {
        guard let room, let session = session(forPush: account, assistant: assistant) else { return }
        let ref = RoomRef(account: session.account.keychainAccount, room: room)
        if let window = frontWindow {
            window.selectedRoom = ref
        } else {
            pendingOpen = ref
        }
    }

    /// Whether the room a notification is about is on screen, in any window in front.
    func showing(account: String?, assistant: String?, room: String?) -> Bool {
        guard let room, let session = session(forPush: account, assistant: assistant) else { return false }
        return visibleRooms.contains(RoomRef(account: session.account.keychainAccount, room: room))
    }

    /// A `nudge://pair` link: sign in with it, or ask first when signed in elsewhere. A
    /// `nudge://join` link: ask to join that assistant from home. A `nudge://sign-in` link: ask to
    /// sign in the browser that shows it. The window the link opened in asks.
    func handle(_ url: URL, in window: WindowState) {
        if let link = PairingLink(url) { window.pendingLink = link }
        if let link = JoinLink(url) { window.pendingJoin = link }
        if let link = SignInLink(url) { window.pendingSignIn = link }
    }

    /// Signs in the browser that shows `link`'s QR code as the player, at an assistant on the server
    /// the link names, home first; returns that assistant's name. A browser may reach the server by
    /// another address than this device, so the other assistants are asked too: only the server that
    /// made the QR code knows its request, and the others answer 404 or 401.
    func approveSignIn(_ link: SignInLink) async throws -> String {
        let sessions = (session.map { [$0] } ?? []) + places
        let named = sessions.filter {
            $0.account.server.trimmingCharacters(in: ["/"]) == link.server.trimmingCharacters(in: ["/"])
        }
        for candidate in named + sessions.filter({ place in !named.contains { $0 === place } }) {
            do {
                try await candidate.client.approveSignIn(request: link.request)
                return candidate.account.assistantName
            } catch NudgeError.Status(let status, _) where status == 401 || status == 404 {
                continue
            }
        }
        throw SignInProblem.unknown(host: URL(string: link.server)?.host() ?? link.server)
    }

    /// Joins the assistant a link names, with the home vouching for the player; an admin there
    /// must have invited their address.
    func join(_ link: JoinLink) async throws {
        guard let home = session else { return }
        if home.account.isAt(server: link.server, assistant: link.assistant) {
            throw JoinProblem.home
        }
        if !places.contains(where: { $0.account.isAt(server: link.server, assistant: link.assistant) }) {
            let joined = try await join(from: home, server: link.server, assistant: link.assistant)
            // A sync may have joined it meanwhile; both tokens work, and the keychain has the newer.
            if places.contains(where: { $0.account.isAt(server: link.server, assistant: link.assistant) }) {
                joined.close()
            } else {
                places.append(joined)
                savePlaces()
            }
        }
        memberships = try? await home.client.memberships()
    }

    /// Starts or stops carrying the player's own memory to an assistant they joined.
    func carryMemory(_ membership: Membership, _ carry: Bool) async throws {
        guard let home = session else { return }
        _ = try await home.client.carryMemory(server: membership.server, assistant: membership.assistant, carry: carry)
        memberships = try await home.client.memberships()
    }

    /// Stops the home sending the player's profile and memory there, and signs this device out of it.
    func leave(_ membership: Membership) async throws {
        guard let home = session else { return }
        try await home.client.leave(server: membership.server, assistant: membership.assistant)
        let gone = places.filter { $0.account.isAt(server: membership.server, assistant: membership.assistant) }
        places.removeAll { place in gone.contains { $0 === place } }
        savePlaces()
        for place in gone { await forget(place) }
        memberships = try? await home.client.memberships()
    }

    /// Signs this device out of a standalone assistant; nothing at home changes.
    func signOut(of place: Session) async {
        places.removeAll { $0 === place }
        savePlaces()
        await forget(place)
    }

    private func start(_ account: Account, client existing: NudgeClient? = nil) {
        guard let session = open(account, client: existing) else { return }
        self.session = session
        // Only home learns where the player is, never the assistants they joined.
        location.client = session.client
        geofences.client = session.client
        // The assistants joined, as this device last knew them, until home says.
        places = savedPlaces().compactMap { place in
            KeychainTokens(account: place.keychainAccount).get() == nil ? nil : open(place)
        }
        Push.registerIfAllowed()
        Task { await syncPlaces() }
        Task { await signInAsOwner(session) }
    }

    /// A client of `account`, connected, its player and pushes asked for.
    private func open(_ account: Account, client existing: NudgeClient? = nil) -> Session? {
        let client: NudgeClient
        if let existing {
            client = existing
        } else {
            guard let made = try? NudgeClient(
                config: config(for: account), tokens: KeychainTokens(account: account.keychainAccount))
            else { return nil }
            client = made
        }
        let session = Session(account: account, client: client)
        Task { await session.loadPrivateValues() }
        Task {
            session.me = try? await client.me()
            session.pushPlatforms = try? await client.pushPlatforms()
            await registerDevice(session)
        }
        return session
    }

    /// Matches the assistants this device is in to the memberships at home: joins the ones it
    /// isn't in yet (a membership needs no invite again), and signs out of ones left elsewhere.
    private func syncPlaces() async {
        guard let home = session, !syncing else { return }
        syncing = true
        defer { syncing = false }
        // Only these may have been left elsewhere: one joined while home answers isn't in its answer.
        let before = places
        let found: Memberships
        do {
            found = try await home.client.memberships()
        } catch NudgeError.Status(404, _) {
            // No federation at home: nobody joined anything from there.
            memberships = nil
            homeFederation = false
            return
        } catch {
            return
        }
        guard session === home else { return }
        memberships = found
        homeFederation = true
        let gone = before.filter { place in
            !place.account.isStandalone && places.contains { $0 === place }
                && !found.memberships.contains { place.account.isAt(server: $0.server, assistant: $0.assistant) }
        }
        places.removeAll { place in gone.contains { $0 === place } }
        for membership in found.memberships
        where !places.contains(where: { $0.account.isAt(server: membership.server, assistant: membership.assistant) }) {
            guard let joined = try? await join(from: home, server: membership.server, assistant: membership.assistant)
            else { continue }
            // Joined meanwhile too: both tokens work, and the keychain has the newer.
            if places.contains(where: { $0.account.isAt(server: membership.server, assistant: membership.assistant) }) {
                joined.close()
            } else {
                places.append(joined)
            }
        }
        savePlaces()
        for place in gone { await forget(place) }
        await rejoinSignedOut()
        await syncServers(home)
    }

    /// Joins again, with a fresh assertion from home, the assistants whose token stopped working
    /// there: home still has their memberships, so they need no invite. One left elsewhere stays
    /// signed out.
    func rejoinSignedOut() async {
        guard let home = session else { return }
        for place in places
        where place.signedOut && !place.account.isStandalone && !rejoining.contains(place.account.keychainAccount) {
            let key = place.account.keychainAccount
            rejoining.insert(key)
            defer { rejoining.remove(key) }
            guard let fresh = try? await join(from: home, server: place.account.server, assistant: place.account.assistant),
                session === home, let at = places.firstIndex(where: { $0 === place })
            else { continue }
            places[at] = fresh
            // Its token is gone already, so there is nothing to sign out.
            place.close()
        }
    }

    /// Signs in to an assistant with the home's assertion.
    private func join(from home: Session, server: String, assistant: String) async throws -> Session {
        let name = (try? await listAssistants(server: server))?.first { $0.name == assistant }?.displayName
        let account = Account(server: server, assistant: assistant, assistantName: name ?? assistant)
        let client = try NudgeClient(
            config: config(for: account), tokens: KeychainTokens(account: account.keychainAccount))
        _ = try await client.join(assertion: try await home.client.vouchFor(server: server, assistant: assistant))
        return open(account, client: client)!
    }

    /// Signs a session out on its server, as far as it can be reached, and drops what is kept of it.
    private func forget(_ session: Session) async {
        if let device = session.registeredDevice {
            try? await session.client.unregisterDevice(token: device)
        }
        try? await session.client.signOut()
        session.close()
        KeychainTokens(account: session.account.keychainAccount).set(token: nil)
        try? FileManager.default.removeItem(at: cacheURL(for: session.account))
    }

    /// Registers the APNs token with a server: directly when it sends to this app itself, else
    /// through the push relay this build knows, if the server sends through it too. Pushes from
    /// the relay are sealed for the device's key, which the notification service extension opens.
    private func registerDevice(_ session: Session) async {
        guard let deviceToken, deviceToken != session.registeredToken, let pushPlatforms = session.pushPlatforms
        else { return }
        let client = session.client
        do {
            if pushPlatforms.apns {
                try await client.registerDevice(platform: .apns, token: deviceToken, environment: Push.environment)
                session.registeredDevice = deviceToken
            } else {
                guard let relay = Push.relay,
                    pushPlatforms.relays.contains(where: { $0.trimmingCharacters(in: ["/"]) == relay })
                else { return }
                let handle = try await registerWithRelay(
                    relay: relay, platform: .apns, token: deviceToken, environment: Push.environment)
                try await client.registerRelayDevice(
                    relay: relay, handle: handle, deviceKey: PushKey.loadOrCreate().publicKey)
                session.registeredDevice = handle
            }
            session.registeredToken = deviceToken
        } catch {
            // Tried again on the next start or token.
        }
    }

    private func savedPlaces() -> [Account] {
        defaults.data(forKey: Self.placesKey).flatMap { try? JSONDecoder().decode([Account].self, from: $0) } ?? []
    }

    private func savePlaces() {
        defaults.set(try? JSONEncoder().encode(places.map(\.account)), forKey: Self.placesKey)
    }

    private func config(for account: Account) -> ClientConfig {
        ClientConfig(
            server: account.server, assistant: account.assistant, clientName: "nudge-apple",
            clientVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
            platform: Push.platformName, cachePath: cacheURL(for: account).path)
    }

    private func cacheURL(for account: Account) -> URL {
        let directory = URL.applicationSupportDirectory.appending(path: "Nudge", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = account.keychainAccount.unicodeScalars
            .map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return directory.appending(path: "\(name).sqlite")
    }
}

enum JoinProblem: LocalizedError {
    case home

    var errorDescription: String? { "That is your home." }
}

enum SignInProblem: LocalizedError {
    case unknown(host: String)

    var errorDescription: String? {
        switch self {
        case .unknown(let host):
            "That code has expired or was used, or none of your assistants is on \(host). Reload the sign-in page for a new one."
        }
    }
}

/// How setting a server up ended for this device.
enum SetUpServer: Equatable {
    /// Its assistant is the person's home now.
    case home
    /// Joined from home.
    case joined
    /// Outside the person's cluster: signed in to as a person of its own.
    case standalone
}

enum ServerProblem: LocalizedError {
    case noFederation
    case noFederationExtension
    case privateHome
    case needsWired
    case wiredElsewhere
    case notJoined
    case notOnExe

    var errorDescription: String? {
        switch self {
        case .noFederation: "Your home has no federation yet, so it can't join assistants on other servers."
        case .noFederationExtension: "Your home's server has no federation extension to turn on. Update it first."
        case .privateHome: "This device reaches your home at a local address, which other servers can't reach. Sign in to your home at its public address, or hold a Wired network at home and use its address: under Settings → Servers, open your home's server."
        case .needsWired: "Your home is on Wired, but none of your servers here holds its network. Open your home under Settings → Servers and hold a network there, then try again."
        case .wiredElsewhere: "This server is in another Wired network. Turn Wired off on it under Settings → Servers, then try again: it joins your home's."
        case .notJoined: "Joining the assistant from home didn't work."
        case .notOnExe: "This server isn't one this device made on exe.dev."
        }
    }
}

/// The exe.dev VM a server runs on, from its address: `robin` for `https://robin.exe.xyz`.
func exeVmName(_ server: String) -> String? {
    guard let host = URL(string: server)?.host(), host.hasSuffix(".exe.xyz") else { return nil }
    let name = host.dropLast(".exe.xyz".count)
    return name.isEmpty || name.contains(".") ? nil : String(name)
}

extension NudgeError {
    /// What to tell the user.
    var explanation: String {
        switch self {
        case .Status(let status, let detail):
            status == 401
                ? "That didn't work. A pairing code works once, for ten minutes: ask an admin for a new one. A token works until it is revoked."
                : detail
        case .Network(let detail): "Can't reach the server: \(detail)"
        case .Decode(let detail): "The server's answer made no sense: \(detail)"
        case .Config(let detail): detail
        }
    }
}

func explain(_ error: Error) -> String {
    (error as? NudgeError)?.explanation ?? error.localizedDescription
}
