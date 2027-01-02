import Nudge
import SwiftUI

extension EnvironmentValues {
    /// Presses a button on a card in the room on screen (ADR 27); nil where cards can't be pressed.
    @Entry var pressCard: ((_ callId: String, _ card: UiCard, _ button: UiButton, _ values: [String: UiValue]) async throws -> Void)?
}

/// A card a tool showed in the chat (ADR 27): its blocks, fields and buttons. A press posts it,
/// and it comes back in the chat as the reader's message.
struct CardView: View {
    let tool: ToolPart
    let card: UiCard
    @Environment(\.pressCard) private var pressCard
    @Environment(\.tide) private var tide
    @State private var values: [String: UiValue] = [:]
    @State private var busy = false
    @State private var problem: String?

    private var pressed: UiPressed? { tool.pressed }
    private var done: Bool { pressed != nil && card.once }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = card.title { InkText(title).font(.headline) }
            ForEach(Array(card.blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
            if !done {
                ForEach(card.fields, id: \.name) { field in
                    FieldView(field: field, value: binding(field)).disabled(busy || pressCard == nil)
                }
            }
            if !card.buttons.isEmpty {
                HStack {
                    ForEach(card.buttons) { button in
                        if let url = button.url {
                            LinkButton(label: button.label, url: url)
                        } else {
                            Button(button.label, role: button.style == "danger" ? .destructive : nil) { press(button) }
                                .buttonStyle(button.style == "primary" ? AnyPrimitiveButtonStyle(.glassProminent) : AnyPrimitiveButtonStyle(.glass))
                                .disabled(busy || done || pressCard == nil)
                        }
                    }
                }
            }
            if let pressed {
                let label = card.buttons.first { $0.id == pressed.button }?.label ?? pressed.button
                Text("\(pressed.by) pressed “\(label)”").font(.caption).foregroundStyle(.secondary)
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
        }
        .padding(.horizontal, tide == nil ? 12 : 16)
        .padding(.vertical, tide == nil ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if let tide {
                let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
                shape.fill(tide.card).shadow(color: .black.opacity(tide.dark ? 0.4 : 0.1), radius: 12, y: 8)
                shape.strokeBorder(tide.hairline)
            } else {
                RoundedRectangle(cornerRadius: 14).fill(.fill.quaternary)
            }
        }
    }

    private func binding(_ field: UiField) -> Binding<UiValue?> {
        Binding(get: { values[field.name] }, set: { values[field.name] = $0 })
    }

    private func press(_ button: UiButton) {
        guard let pressCard else { return }
        problem = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await pressCard(tool.callId, card, button, values)
                values = [:]
            } catch let missing as MissingField {
                problem = String(localized: "Fill in “\(missing.label)”")
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// A button that opens its page once the reader says yes to the site (ADR 30); nothing reaches the room.
private struct LinkButton: View {
    let label: String
    let url: URL
    @Environment(\.openURL) private var openURL
    @State private var asking = false

    var body: some View {
        Button { asking = true } label: { Label(label, systemImage: "arrow.up.forward.square") }
            .buttonStyle(.glass)
            .confirmationDialog("Open \(url.host() ?? url.absoluteString)?", isPresented: $asking, titleVisibility: .visible) {
                Button("Open") { openURL(url) }
            } message: {
                Text(url.absoluteString)
            }
    }
}

/// An image attachment, fetched through the room; its words until it is there, or when it can't be.
private struct CardImage: View {
    let attachment: String
    let alt: String
    @Environment(\.attachmentSource) private var source
    @State private var image: Image?

    var body: some View {
        Group {
            if let image {
                image.resizable().scaledToFit().frame(maxHeight: 320).clipShape(.rect(cornerRadius: 10)).accessibilityLabel(alt)
            } else {
                Text(alt).font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: attachment) {
            guard let source, let data = try? await source.data(attachment) else { return }
            #if os(iOS)
            if let picture = UIImage(data: data) { image = Image(uiImage: picture) }
            #else
            if let picture = NSImage(data: data) { image = Image(nsImage: picture) }
            #endif
        }
    }
}

/// A button style chosen at run time.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

private struct BlockView: View {
    let block: UiBlock

    var body: some View {
        switch block {
        case .heading(let text):
            InkText(text).font(.subheadline.weight(.semibold))
        case .text(let markdown):
            InkText((try? AttributedString(
                markdown: markdown,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)))
                ?? AttributedString(markdown))
        case .keyValues(let pairs):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                    GridRow {
                        Text(pair.label).foregroundStyle(.secondary)
                        InkText(pair.value)
                    }
                }
            }
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading) {
                        InkText(item.title)
                        if let subtitle = item.subtitle { InkText(subtitle).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        case .table(let columns, let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                    GridRow { ForEach(Array(columns.enumerated()), id: \.offset) { Text($1).fontWeight(.semibold) } }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(columns.indices, id: \.self) { InkText($0 < row.count ? row[$0] : "") }
                        }
                    }
                }
            }
        case .image(let attachment, let alt):
            CardImage(attachment: attachment, alt: alt)
        case .divider:
            Divider()
        case .map(let markers, let path):
            CardMapView(markers: markers, path: path)
        case .chart(let chart):
            CardChartView(chart: chart)
        case .stats(let stats):
            CardStatsView(stats: stats)
        case .progress(let items):
            CardProgressView(items: items)
        case .timeline(let steps):
            CardTimelineView(steps: steps)
        case .event(let event):
            CardEventView(event: event)
        case .diagram(let diagram):
            CardDiagramView(diagram: diagram)
        }
    }
}

private struct FieldView: View {
    let field: UiField
    @Binding var value: UiValue?

    /// Days and times as cards send them, in the device's own time zone.
    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    private var label: String { field.optional ? String(localized: "\(field.label) (optional)") : field.label }

    var body: some View {
        switch field.type {
        case "boolean":
            Toggle(label, isOn: Binding(
                get: { if case .flag(let on) = value { on } else { false } },
                set: { value = .flag($0) }))
        case "choice":
            Picker(label, selection: Binding(
                get: { if case .text(let text) = value { text } else { "" } },
                set: { value = .text($0) })
            ) {
                Text("Choose…").tag("")
                ForEach(field.options, id: \.self) { Text($0).tag($0) }
            }
        case "choices":
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                ForEach(field.options, id: \.self) { option in
                    Toggle(option, isOn: Binding(
                        get: { if case .choices(let picked) = value { picked.contains(option) } else { false } },
                        set: { on in
                            let picked = if case .choices(let picked) = value { picked } else { [String]() }
                            // In the card's order, as the other apps send them.
                            value = .choices(field.options.filter { $0 == option ? on : picked.contains($0) })
                        }))
                }
            }
        case "range":
            let current = if case .number(let number) = value { number } else { field.min }
            VStack(alignment: .leading, spacing: 2) {
                LabeledContent(label) { Text(current.formatted()).monospacedDigit() }
                Slider(value: Binding(get: { current }, set: { value = .number($0) }), in: field.min...Swift.max(field.min, field.max), step: field.step)
                    .accessibilityLabel(label)
            }
        case "date", "time":
            let format = field.type == "date" ? "yyyy-MM-dd" : "HH:mm"
            if case .text(let text) = value, let date = Self.formatter(format).date(from: text) {
                DatePicker(
                    label,
                    selection: Binding(get: { date }, set: { value = .text(Self.formatter(format).string(from: $0)) }),
                    displayedComponents: field.type == "date" ? .date : .hourAndMinute)
            } else {
                LabeledContent(label) {
                    // Nothing is picked until they pick, so a required field isn't filled in for them.
                    Button(field.placeholder ?? String(localized: "Choose…")) { value = .text(Self.formatter(format).string(from: .now)) }
                }
            }
        default:
            TextField(label, text: Binding(
                get: {
                    switch value {
                    case .text(let text): text
                    case .number(let number): number.formatted()
                    default: ""
                    }
                },
                set: { text in
                    // A number field's text that isn't a number counts as empty.
                    if field.type == "number" { value = Double(text).map(UiValue.number) ?? .text("") } else { value = .text(text) }
                }),
                prompt: field.placeholder.map { Text($0) },
                axis: field.multiline ? .vertical : .horizontal)
            .lineLimit(field.multiline ? 3...8 : 1...1)
            .textFieldStyle(.roundedBorder)
            #if os(iOS)
            .keyboardType(field.type == "number" ? .decimalPad : .default)
            #endif
        }
    }
}
