import Nudge
import SwiftUI

/// A room beside the sidebar: its timeline, and the composer in a bar under it. On the iPhone,
/// `TideView` shows it instead.
struct RoomView: View {
    @Environment(WindowState.self) private var window
    let room: RoomModel
    let me: String?
    /// The assistant's display name, over its answers.
    let assistant: String
    /// How its robot looks.
    let look: RobotLook
    /// Folded like a laptop or a tent: the fold runs across the room.
    @State private var tabletop = false
    /// How far the robot leans back with the hinge: effects only, never layout.
    @State private var lean = Angle.zero
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    /// Where the activity and the browser open beside the transcript rather than over it: on iOS
    /// at regular width, such as the iPhone Duo's inner display and the iPad. On the Mac the
    /// activity is an inspector, and the browser a sheet.
    private var beside: Bool {
        #if os(iOS)
        sizeClass == .regular
        #else
        false
        #endif
    }

    private var state: RoomState? { room.state }

    var body: some View {
        @Bindable var window = window
        arranged
            #if os(iOS)
            // The fold, while there is one: it runs across the room when folded like a laptop.
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.reservedRegions(kind: .division).contains { $0.frame.width > $0.frame.height }
            } action: { tabletop = $0 }
            #endif
            .navigationTitle(state?.room?.name ?? "")
            .navigationSubtitle(room.locationNote(me: me))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Activity", systemImage: "list.bullet.rectangle") { window.activity.toggle() }
                        .help("Tool calls, nudges, watches and approvals")
                    Button("Room", systemImage: "info.circle") { window.info = true }
                }
            }
            .sheet(isPresented: $window.info) {
                RoomInfoView(client: room.client, roomId: room.roomId, observed: room.observed)
            }
            .sheet(isPresented: Binding(get: { window.browser && !beside }, set: { window.browser = $0 })) {
                PanelSheet { BrowserView(client: room.client, roomId: room.roomId) }
            }
            // Behind the transcript: from the right on macOS. Beside it on a wide iPhone or an
            // iPad, in the arrangement.
            .inspector(isPresented: Binding(get: { window.activity && !beside }, set: { window.activity = $0 })) {
                ActivityView(observed: room.observed)
                    .inspectorColumnWidth(min: 300, ideal: 380, max: 560)
                    #if os(iOS)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    #endif
            }
            .modifier(RoomUpkeep(room: room))
    }

    /// The room with the activity or the browser beside it, where there is room: flat, a split;
    /// folded like a book, each on its own half. Without a panel, or compact, just the room.
    @ViewBuilder private var arranged: some View {
        #if os(iOS)
        if panelBeside {
            ArrangementView {
                content
            } secondary: {
                panel
            }
            .arrangementViewStyle(.split)
        } else {
            content
        }
        #else
        content
        #endif
    }

    /// The activity or the browser is open beside the transcript.
    private var panelBeside: Bool { beside && (window.activity || window.browser) }

    /// The panel beside the transcript, with a button to close it: the activity has the room's
    /// Activity button for that.
    @ViewBuilder private var panel: some View {
        if window.browser {
            VStack(spacing: 0) {
                HStack {
                    Text("Browser").font(.headline)
                    Spacer()
                    Button("Close", systemImage: "xmark") { window.browser = false }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                }
                .padding([.horizontal, .top])
                BrowserView(client: room.client, roomId: room.roomId)
            }
        } else {
            ActivityView(observed: room.observed)
        }
    }

    @ViewBuilder private var content: some View {
        if let state, state.status == .gone {
            RoomGone(reason: state.reason)
        } else if tabletop && room.empty && state?.room != nil && !panelBeside {
            #if os(iOS)
            // Folded like a laptop or a tent, with nothing said yet: the robot on the upper half,
            // to see from a distance, and the composer on the lower one, to touch.
            ArrangementView {
                greeting
            } secondary: {
                VStack {
                    Spacer(minLength: 0)
                    bar
                }
            }
            .arrangementViewStyle(.split.axes(.vertical))
            #endif
        } else {
            // The timeline scrolls under a floating glass bar: what waits for approval, the live
            // status, and the composer, sampled as one glass surface.
            RoomTimeline(room: room, me: me, assistant: assistant, look: look) { greeting }
                .safeAreaBar(edge: .bottom) { bar }
        }
    }

    /// The empty room's big robot, leaning with the hinge.
    private var greeting: some View {
        VStack(spacing: 12) {
            AvatarView(mood: room.mood, appearance: look, size: 160, level: room.level)
                .rotation3DEffect(lean, axis: (x: 1, y: 0, z: 0), perspective: 0.4)
            Text("Say hello to \(assistant).").foregroundStyle(.secondary)
        }
        #if os(iOS)
        .onHingeChange { _, context in
            // No hinge: a device that doesn't fold.
            if let hinge = context.hinge, hinge.status == .partiallyOpen {
                // Up to 20° back as the phone closes from flat (180°) towards 90°.
                lean = .degrees(min(max((180 - hinge.angle.degrees) / 90, 0), 1) * 20)
            } else {
                lean = .zero
            }
        }
        #endif
    }

    /// What waits for approval, the live status, and the composer.
    private var bar: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                // Asked for by a tool and waiting: the activity shows them once decided.
                ForEach(room.approvals, id: \.id) { approval in
                    // Its own errors show on the card, which stays to try again.
                    PendingApprovalCard(approval: approval) { approve, inputs, always in
                        try await room.decide(approval, approve, inputs, always: always)
                    }
                    .padding(14)
                    .glassEffect(.regular.tint(.orange.opacity(0.25)), in: .rect(cornerRadius: 22))
                }
                if !room.empty {
                    Presence(
                        mood: room.mood, look: look, level: room.level, status: state?.live?.status,
                        label: room.moodLabel)
                } else if let status = state?.live?.status {
                    LiveStatusView(status: status)
                }
                AttachmentChips(drafts: room.attachments, imagesToModel: state?.room?.imagesToModel == true)
                Composer(room: room)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .animation(.smooth, value: state?.approvals.map(\.status))
    }
}

/// The message field and Send, or Stop while the assistant answers and the field is empty; the
/// button morphs between the two.
struct Composer: View {
    @Bindable var room: RoomModel
    @FocusState private var focused: Bool
    @Namespace private var glass

    /// Stop in place of Send: while the assistant answers, with nothing typed or attached.
    private var showsStop: Bool { room.running && room.draft.isEmpty && room.attachments.drafts.isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            AttachButton(drafts: room.attachments)
            if room.canBePrivate {
                Toggle(isOn: $room.secret) {
                    Image(systemName: room.secret ? "lock.fill" : "lock.open").frame(width: 24, height: 24)
                }
                .toggleStyle(.button)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .accessibilityLabel(room.secret ? "Private: only you see it and the answer" : "Send privately")
            }
            HStack(alignment: .bottom, spacing: 4) {
                TextField(room.secret && room.canBePrivate ? "Private message" : "Message", text: $room.draft, axis: .vertical)
                    .lineLimit(1...8)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .padding(.vertical, 11)
                    #if os(macOS)
                    .onKeyPress(.return, phases: .down) { press in
                        // Return sends; Shift-Return starts a new line.
                        if press.modifiers.contains(.shift) { return .ignored }
                        room.send()
                        return .handled
                    }
                    #endif
                MicButton(room: room).padding(.bottom, 5)
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
            if showsStop {
                Button(action: room.stop) {
                    Image(systemName: "stop.fill").frame(width: 24, height: 24)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .tint(.red)
                .controlSize(.large)
                .glassEffectID("action", in: glass)
                .accessibilityLabel("Stop")
                .keyboardShortcut(".", modifiers: .command)
            } else {
                Button(action: room.send) {
                    Image(systemName: "arrow.up").fontWeight(.semibold).frame(width: 24, height: 24)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .disabled(room.nothingToSend)
                .glassEffectID("action", in: glass)
                .accessibilityLabel("Send")
            }
        }
        .animation(.smooth, value: showsStop)
        .modifier(DictationUpkeep(room: room))
    }
}

/// Keeps a composer's draft in step with its room's dictation: what the player says goes after what
/// they typed, written out on this device.
struct DictationUpkeep: ViewModifier {
    let room: RoomModel

    func body(content: Content) -> some View {
        content
            .onChange(of: room.dictation.text) { _, heard in room.heard(heard) }
            .onChange(of: room.dictation.phase) { _, phase in
                if phase == .idle { room.finishedDictating() }
            }
            .onChange(of: room.draft) { _, draft in room.drafted(draft) }
    }
}

/// The mic, its download's progress, or the dictation going on with the language it hears.
struct MicButton: View {
    @Environment(AppModel.self) private var model
    let room: RoomModel
    var size: CGFloat = 30
    @State private var offerDownload = false
    @State private var problem: String?

    private var dictation: Dictation { room.dictation }

    var body: some View {
        let speech = model.speech
        Group {
            if let progress = speech.downloading[speech.modelId] {
                ProgressView(value: progress)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .frame(width: size, height: size)
                    .accessibilityLabel("Downloading the speech model")
            } else {
                HStack(spacing: 2) {
                    if dictation.phase == .listening, let language = dictation.language {
                        Text(language.uppercased())
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                    Button(action: tap) {
                        Group {
                            switch dictation.phase {
                            case .idle:
                                Image(systemName: "mic")
                            case .loading, .finishing:
                                ProgressView().controlSize(.small)
                            case .listening:
                                Image(systemName: "mic.fill")
                                    .foregroundStyle(.red)
                                    .scaleEffect(1 + 0.25 * CGFloat(dictation.level))
                                    .animation(.easeOut(duration: 0.1), value: dictation.level)
                            }
                        }
                        .frame(width: size, height: size)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dictation.phase == .idle ? "Dictate" : "Stop dictating")
                }
            }
        }
        .confirmationDialog("Dictate on this device?", isPresented: $offerDownload, titleVisibility: .visible) {
            Button("Download \(megabytes(model.speech.model?.bytes ?? 0))") {
                Task {
                    await model.speech.download(model.speech.modelId)
                    if model.speech.ready { dictate() } else { problem = model.speech.problem }
                }
            }
        } message: {
            Text("Nudge writes out what you say on this device, so your voice never leaves it. It needs a speech model for that (\(model.speech.model?.name ?? "")), downloaded once. Settings has others.")
        }
        .alert("Dictation stopped", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
    }

    private func tap() {
        switch dictation.phase {
        case .idle:
            if model.speech.ready { dictate() } else { offerDownload = true }
        case .loading, .listening:
            dictation.stop()
        case .finishing:
            break
        }
    }

    private func dictate() {
        Task {
            do { try await room.dictate(model.speech) } catch { problem = error.localizedDescription }
        }
    }
}

/// The robot, live, by the composer, and a word on what it is doing: the live status when there is
/// one.
struct Presence: View {
    let mood: Mood
    let look: RobotLook
    let level: (@MainActor () -> Double)?
    let status: Status?
    let label: String

    var body: some View {
        HStack(spacing: 8) {
            AvatarView(mood: mood, appearance: look, size: 40, level: level)
            if let status {
                LiveStatusView(status: status)
            } else if !label.isEmpty {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .animation(.smooth, value: label)
    }
}

/// Retrying after a model error, or compacting a long conversation.
struct LiveStatusView: View {
    let status: Status

    var body: some View {
        HStack(spacing: 6) {
            switch status {
            case .retrying(let attempt, _, let error):
                ProgressView().controlSize(.small)
                Text("Trying again (\(attempt)): \(error)").lineLimit(2)
            case .compacting:
                ProgressView().controlSize(.small)
                Text("Summarizing the conversation so far…")
            case .compactionFailed(let error):
                Image(systemName: "exclamationmark.triangle")
                Text("Couldn't summarize: \(error)").lineLimit(2)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A panel of the room's on its own, as a sheet with Done.
struct PanelSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content.toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 600)
        #endif
    }
}
