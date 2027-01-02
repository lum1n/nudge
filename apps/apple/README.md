# Nudge for iPhone, iPad and Mac

The Nudge app for iOS 27.1 and macOS 26 (and later), in SwiftUI, on the Swift package in [`clients/apple`](../../clients/apple) (the Rust core through UniFFI). Bundle id `app.nudge.dev`.

- Sign in with a pairing code (`nudge pair <player>` on the server) or by opening a `nudge://pair?…` link. The token goes in the keychain.
- No server yet: "Make one on exe.dev" (signing in to exe.dev in the app: it asks for your email and mails a link that adds the app's own key to your account; key and token stay in the keychain) or "Set up one I started" runs the setup wizard (ADR 11): its address, the one-time setup code, the assistant's name, a model with your key or one running on the server, your name and nightly backups. The app signs in to the new assistant as your home and to the server as its owner; set up while signed in already, the new assistant is joined from home instead, you its admin and the server's owner. That needs federation at home, which the app checks first and can turn on.
- Settings → Servers, for the servers you own (the app signs in as owner of its home's server when you are one): each one's assistants (edit, switch the model live from the server's catalog, delete, join from home, or new: for you, joined from home, or someone else's home with their pairing link), its model keys, automatic updates, the recovery kit, removing one made on exe.dev, and making another there. **Reach it from this device anywhere** puts the device in the Wired network a home server holds; everything for that server then goes over it, from any network (ADR 34).
- On the iPhone, everything is behind the composer (Tide, `Nudge/Tide/`): one glass surface at the bottom. Swipe it sideways to go from room to room, each with its own draft, files and private switch. Pull it up for the drawer: the rooms with something to approve, the rooms of each assistant, what is coming up in all of them, activity, About this room and Settings. What you write while it is open looks for something in it, or asks when you send it. For a private message the surface turns dark (light in dark mode). An action waiting for approval grows out of it, and *Later* puts it off. The line above it says what matters now, and a tap goes there; the dots in a thin strip under the composer, one for each room, open the drawer without a drag, as does the grabber on the composer. A room that is at work when you leave it becomes a drop beside the composer, until you go back.
- Rooms: a sidebar on the Mac, the iPad and the iPhone Duo's inner display, the drawer on the iPhone. A room's context menu opens it in a window of its own where the device has several, and each window keeps its own room. Each row shows when the assistant is answering and how many actions wait for approval.
- A `nudge://sign-in` link, from the QR code on the web UI's sign-in page, asks and then signs that browser in as you.
- Signed in at home, the app joins other assistants too: a `nudge://join` link from an admin there asks first, and the assistants joined from home on another device follow on their own. Their rooms are listed under each one's name. Settings shows your address, where you joined (take your own memory there or not, leave from the context menu) and your profile: picture, name, time zone, language, notifications and extensions' settings.
- A room: the timeline as it streams (text, thinking, tool calls), approvals to approve or deny (or always approve, where the approval offers it), fired nudges, messages on their way (with Retry and Dismiss when one fails), Stop, and earlier messages on demand. Views and unsent messages are cached, so the app opens offline and sends what waited once it's back.
- The assistant's robot, drawn as on the web (`Nudge/Avatar/`, a port of `apps/web/src/avatar`): big in an empty room, small and live by the composer with a word on what it is doing (thinking, using a tool, answering, waiting for an approval, trying again, dozing), listening along while you dictate, and still beside the assistant's name on each answer in the sidebar layout. Still for Reduce Motion.
- Dictation: the mic in the message field writes out what you say after what you typed, in whichever of your languages you speak (Norwegian and English to start with), switching between them from one sentence to the next. It runs whisper on the device, on the GPU, so your voice never leaves it; the first tap offers to download the speech model (NB-Whisper from the National Library of Norway, with OpenAI's base model to tell the languages apart: 235 MB). Settings → Speech picks another model (every language) and your languages.
- Privacy in shared rooms: the lock by the message field sends a message only you see, with its answer; others see that you sent one. Values someone else keeps to themselves show as *hidden*. Your own are under ink until you hold them, and covered again when you let go; copying a message with one in it asks first. The app keeps those values in memory only. Labels inside maps, charts and diagrams are not covered. Under Settings, "Only you see" hides an address, a name or a number in every room, and forgets one for good. A running tool shows what it is doing, such as the browser's `Clicking "Search"…`.
- Attachments: photos and files from the message field, photos scaled down before they are uploaded. **Send images to the model**, in About this room, lets the model see the pictures themselves. Cards from tools (choices, forms, maps, charts, timelines) are drawn with the app's own controls.
- Lists, documents (upload, download, delete, find by name) and connectors (API keys, typed and never shown again, the local network, read paths), over the extensions' panels, and the room's members, memory, nudges, extensions and what the model saw.
- The room's browser, live, from About this room or from "Open the room's browser to log in" when the assistant needs a login: tap to click, drag to scroll, type into the page, Take control from whoever has it, Done (and Remember, to save the login), and the saved logins.
- The room's desktop, live, from About this room when the room has the desktop on: watch the assistant use its apps, or Take control and tap to click (double tap, and a long press for a right click), drag to scroll or, with Drag to select, to select and move things, type into the window you tapped, start the apps it allows and bring its windows to the front. On a Mac a drag selects by default, hovering moves the pointer, and keys typed on the screen go to it, Command as Control.
- The room's project, with Pause and Resume, and its MCP servers, with their keys and sign-ins, from About this room when the extension is on.
- Settings: for admins, the assistant's extensions (on or off, their settings as a form drawn from each one's schema, and the rooms they are on in), your own memory and whether it's shared, this month's spend, notifications, sign out.
- Liquid Glass for what you control: the composer's surface on the iPhone, elsewhere the bar with the composer (Send morphs into Stop), actions waiting for approval and the live status; buttons, badges and drops. What is said has none: your messages have a plain tint, and answers are text on the page. Toolbars, sidebars and sheets get the system's glass on their own. The ribbon behind the iPhone's composer (`Tide.metal`) moves with the robot and your voice; the conversation fades out before it reaches it, so text stays readable. Tide's colours follow the assistant's robot (`TidePalette.swift`), and change where text in them couldn't be read. The ribbon is still for Reduce Motion and off in Low Power Mode.
- Notifications through APNs when an answer is ready or an action waits for approval in a room you don't have open. The app disconnects in the background so the server knows to push. Tapping one opens the room.

## Build

On a Mac with Xcode 27.1, [XcodeGen](https://github.com/yonaskolb/XcodeGen) 2.45.1 or later (`brew install xcodegen`), CMake (`brew install cmake`, for whisper.cpp) and Rust from [rustup](https://rustup.rs):

```bash
scripts/setup.sh
```

It adds the Apple Rust targets that are missing, builds the Rust core for iOS, the simulator and macOS (`clients/apple/scripts/build.sh --xcframework`), writes `Nudge.xcodeproj` from `project.yml` and opens it. Run it again after the Rust core changes; after adding files or changing `project.yml`, `scripts/setup.sh --project-only` only writes the project. `--no-open` leaves Xcode closed. Pick your team under Signing & Capabilities (or set `DEVELOPMENT_TEAM` in `project.yml`); the Nudge-iOS and Nudge-macOS schemes build the two apps.

To try it without a real model: `pnpm build` in the repository, then `node packages/server/scripts/faux-server.ts`. It prints the server's address and a pairing code for Bo; the simulator and the Mac reach it at that address.

## iPhone Duo

The app adapts as the iPhone Duo opens and closes:

- Closed, the outer display is a compact iPhone: the app looks as on any iPhone, with everything behind the composer, and the activity and the browser open as sheets. What you were writing stays when it opens or closes.
- Open, the inner display is regular width: the sidebar sits beside the room, and the activity or the browser opens beside the transcript in an `ArrangementView`. Folded like a book, each gets its own half; closed again, the browser goes back to a sheet.
- Folded like a laptop or a tent in an empty room, the robot sits on the upper half and the composer on the lower one. The robot leans back with the hinge (an effect, never layout).
- On the inner display, "Open in New Window" in a room's context menu opens a second window. A notification is held back only for a room shown in a window in front; the sockets stay open while any window is.

Try it with the iPhone Duo simulator in Xcode 27.1 (its controls open, close and fold it), Split View beside Safari, and iPhone Mirroring on macOS 27. App Store Connect needs screenshots of both displays for the "Made for iPhone Duo" badge: 1398×2034 (outer) and 2007×2853 (inner).

## Languages

The app speaks English and Norwegian (bokmål), whichever comes first in the device's languages. The English text is in the Swift code itself (`Text("…")`, `Button("…")` and the like), and the Norwegian in the String Catalog `Nudge/Localizable.xcstrings`. Xcode adds new strings to the catalog on each build, marked as new, and marks ones the code no longer uses as stale: translate them in Xcode's catalog editor. Text passed on as a `String` (a variable, or text joined with `+`) is shown as it is, untranslated.

## Push

The server sends to APNs itself, so it needs an APNs key: in the Apple Developer account, Keys → create a key with Apple Push Notifications service, download the `.p8`, and note its key id and your team id. Then in the settings of the server's push extension (see the repository's README):

```json
"apns": { "keyFile": "apns-key.p8", "keyId": "ABC123DEFG", "teamId": "XYZ987TEAM", "bundleId": "app.nudge.dev" }
```

A server without the key can still reach the app through a push relay (`packages/relay`) that has it. Set `NUDGE_PUSH_RELAY` in project.yml to the relay's address: when a server lists that relay in its push extension's `relays`, the app registers its APNs token with the relay and gives the server the relay's handle and a key of its own, kept in a keychain group it shares with its notification service extension (`NotificationService/`). Those pushes arrive as "New message" with the real one sealed for that key, and the extension opens it before it is shown. Both need the keychain group, so set a team.

Builds run from Xcode register as `sandbox` devices and get their pushes through Apple's sandbox; release builds through production. One key serves both. The simulator gets no pushes from APNs.
