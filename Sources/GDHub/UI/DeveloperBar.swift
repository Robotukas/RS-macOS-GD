import SwiftUI
import AppKit

/// Colours of Developer mode: purple is "this mode"; green, red, amber and grey are the verdicts.
enum DevPalette {
    static let purple = Color(red: 0xc7 / 255, green: 0x7d / 255, blue: 0xff / 255)
    static let purpleSoft = Color(red: 0x2d / 255, green: 0x1f / 255, blue: 0x3a / 255)
    static let pass = Color.green
    static let fail = Color.red
    static let inconclusive = Color(red: 1.0, green: 0.72, blue: 0.2)
    static let skipped = Color.gray
    /// A record step stored what the receiver sent, or a question was answered: the step is done, so green like a pass (owner,
    /// 2026-11-30: "mark green which ones are done"; mockup v7 had grey). A press step that ran out with no press is amber
    /// instead (`DevRunCore.noPressRecorded`).
    static let recorded = Color.green

    static func color(for highlight: DevHighlight) -> Color {
        switch highlight {
        case .wanted, .linked, .restOutline: return purple
        case .passed: return pass
        case .failed: return fail
        case .skipped: return skipped
        case .inconclusive: return inconclusive
        case .recorded: return recorded
        }
    }

    static func color(for verdict: DevVerdict?) -> Color {
        switch verdict {
        case .pass?: return pass
        case .fail?, .invalid?: return fail
        case .inconclusive?: return inconclusive
        case .skipped?, nil: return skipped
        case .recorded?: return recorded
        }
    }

    static func color(for status: DevChip.Status) -> Color {
        switch status {
        case .pending: return skipped
        case .current: return purple
        case .passed: return pass
        case .failed: return fail
        case .skipped: return skipped
        case .inconclusive: return inconclusive
        case .recorded: return recorded
        }
    }
}

extension DevTarget {
    /// The segmented picker's short label (the long `displayName` is the tooltip).
    var shortName: String {
        switch self {
        case .engine: return "App"
        case .shadow: return "App + driver check"
        case .driver: return "Driver"
        case .inApp: return "In-app"
        }
    }
}

/// The bar above the drawing while Developer mode is on: Record on, Template, Start / Stop, and the notes.
struct DeveloperBar: View {
    @ObservedObject var session: DevSession
    var onDone: () -> Void = {}
    /// The popover with the selected template's whole notes (opened from the one-line note).
    @State private var showNotes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                targetControl
                Divider().frame(height: 16)
                templateControl
                Spacer(minLength: 8)
                startStop
                Button("Developer ✓ Done", action: onDone)
                    .help("Leave Developer mode (a run in progress is stopped first)")
                    .accessibilityIdentifier("developer.done")
            }
            notes
            if let prompt = session.prompt {
                DevPromptStrip(session: session, prompt: prompt)
            }
        }
        .font(.callout)
        .padding(10)
        .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(DevPalette.purple.opacity(0.45), lineWidth: 1))
        .padding(.horizontal)
    }

    // MARK: Record on

    @ViewBuilder private var targetControl: some View {
        // The label never wraps ("Driven by" on two lines made the bar taller and squeezed its neighbours).
        Text("Driven by").foregroundStyle(.secondary).lineLimit(1).fixedSize()
        if let note = session.pathsNote {
            // A `paths` template switches paths itself, so the choice is not the user's. Short of width, this is cut, not the labels.
            Text(note).foregroundStyle(DevPalette.purple).lineLimit(1).truncationMode(.tail).help(note)
        } else if session.targets.isEmpty {
            Text("No path available").foregroundStyle(.secondary)
        } else {
            Picker("Record on", selection: $session.selectedTarget) {
                ForEach(session.targets) { t in
                    Text(t.shortName).tag(Optional(t)).help(t.displayName)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(session.isRunning)
            .help(session.selectedTarget?.displayName ?? "")
        }
    }

    // MARK: Template

    /// The template picker's width range: the longest row title ("5. Volume keys under a remap: …") fits at the top, a narrow bar cuts it.
    static let pickerMinWidth: CGFloat = 70
    static let pickerMaxWidth: CGFloat = 460

    private var templateControl: some View {
        HStack(spacing: 6) {
            Text("Template").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            Picker("Template", selection: $session.selectedTemplateID) {
                let numbers = Self.numbers(session.templates)
                ForEach(Self.sections(session.templates, controllerName: session.deviceName)) { section in
                    Section(section.title) {
                        ForEach(section.entries) { e in
                            Text(Self.rowLabel(e, number: numbers[e.id])).tag(Optional(e.id))
                        }
                    }
                }
            }
            .labelsHidden()
            // Short of width, the picker's title is what gets cut (down to `pickerMinWidth`); its menu still lists the whole titles.
            .frame(minWidth: Self.pickerMinWidth, maxWidth: Self.pickerMaxWidth)
            .layoutPriority(-1)
            .disabled(session.isRunning || session.templates.isEmpty)
            Button("Reload") { session.reloadTemplates() }
                .fixedSize()
                .disabled(session.isRunning)
                .help("Read the templates again (dev-scripts folder)")
        }
    }

    /// The number each template shows in the picker: 1, 2, 3… down the list as it is drawn (the controller's rows, "Every
    /// controller", local), so "template 7" in a message is row 7 on screen. The list is one controller's, so each starts at 1.
    static func numbers(_ entries: [DevTemplateEntry]) -> [String: Int] {
        var out: [String: Int] = [:]
        for (i, e) in sections(entries, controllerName: "").flatMap(\.entries).enumerated() { out[e.id] = i + 1 }
        return out
    }

    /// One picker row: "7. Volume keys under a remap: …", with " (problem)" when the template cannot run.
    static func rowLabel(_ e: DevTemplateEntry, number: Int?) -> String {
        let name = e.isRunnable ? e.title : e.title + " (problem)"
        return number.map { "\($0). \(name)" } ?? name
    }

    /// Entries grouped by where they come from, in the order built-in, local override, local.
    static func groups(_ entries: [DevTemplateEntry]) -> [(source: DevTemplateSource, entries: [DevTemplateEntry])] {
        let order: [DevTemplateSource] = [.builtIn, .localOverride, .local]
        return order.compactMap { src in
            let items = entries.filter { $0.source == src }
            return items.isEmpty ? nil : (src, items)
        }
    }

    /// One heading of the picker and its rows.
    struct PickerSection: Identifiable {
        var title: String
        var entries: [DevTemplateEntry]
        var id: String { title }
    }

    static let everyControllerTitle = "Every controller"
    static let localTitle = "Local"

    /// The picker's sections, each only when it has rows: the controller's own rows (built-in, then local overrides of them, under its
    /// name), "Every controller" (rows with `device: "any"`, whatever their source), and "Local". The list holds one controller's
    /// entries already (`DevTemplates.load(device:)`); this only orders and names them.
    static func sections(_ entries: [DevTemplateEntry], controllerName: String) -> [PickerSection] {
        let everyone = entries.filter { $0.template?.isForEveryController == true }
        let own = entries.filter { $0.template?.isForEveryController != true }
        let result = [
            PickerSection(title: controllerName, entries: groups(own.filter { $0.source != .local }).flatMap(\.entries)),
            PickerSection(title: everyControllerTitle, entries: groups(everyone).flatMap(\.entries)),
            PickerSection(title: localTitle, entries: own.filter { $0.source == .local }),
        ]
        return result.filter { !$0.entries.isEmpty }
    }

    // MARK: Start / Stop

    @ViewBuilder private var startStop: some View {
        if session.isRestoring {
            // The controller is being given back: neither Start nor Stop until the report is written.
            Label("Putting the controller back…", systemImage: "arrow.uturn.backward")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("dev.restoring")
        } else if session.isRunning {
            Button { session.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                .tint(.red)
                .buttonStyle(.borderedProminent)
                .help("End the run now; the table shows the steps done so far (Esc)")
        } else {
            Button { session.start() } label: { Label("Start", systemImage: "play.fill") }
                .tint(.green)
                .buttonStyle(.borderedProminent)
                .disabled(!session.canStart)
                .help(session.startBlockReason ?? "Start the run")
        }
    }

    // MARK: Notes

    @ViewBuilder private var notes: some View {
        if !session.isRunning, let why = session.startBlockReason {
            HStack(spacing: 8) {
                Text(why).foregroundStyle(.orange)
                if why == "Engine not running" {
                    Button("Restart engine") { session.restartEngine() }
                }
            }
        }
        ForEach(Array(session.templateProblems.enumerated()), id: \.offset) { _, problem in
            Text(problem).font(.caption).foregroundStyle(.red)
        }
        if let hint = session.hint {
            Text(hint).font(.caption).foregroundStyle(.secondary)
        } else if !session.isRunning && session.startBlockReason == nil && !session.finishedWithResults {
            let notes = session.templateNotes
            if notes.isEmpty {
                Text("Who drives the controller is switched for you when the run starts and put back when it ends.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                templateNotesLine(notes)
            }
        }
        if let error = session.error {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }
}

extension DeveloperBar {
    /// The selected template's notes on one line (the picks and what to do afterwards), cut at the end of the bar; a click
    /// opens the whole text in a popover, and hovering shows it as a tooltip. Never taller than a line.
    func templateNotesLine(_ notes: String) -> some View {
        Button { showNotes.toggle() } label: {
            HStack(spacing: 6) {
                Text(DevTemplate.notesHead(notes)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Text("All notes").underline().layoutPriority(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(.caption).foregroundStyle(.secondary)
        .help(notes)
        .accessibilityIdentifier("developer.notes")
        .popover(isPresented: $showNotes, arrowEdge: .bottom) {
            ScrollView {
                Text(notes).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(width: 440, height: 240)
        }
    }
}

/// "Run anyway" / "Re-arm for this run": an inline question, not a modal.
private struct DevPromptStrip: View {
    @ObservedObject var session: DevSession
    let prompt: DevPrompt

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(confirmTitle) { session.answerRunAnyway() }
            Button("Cancel") { session.cancelPrompt() }
        }
        .padding(8)
        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
    }

    private var text: String {
        switch prompt {
        case .runAnyway(let status): return status
        case .rearmLatched(let reason): return reason
        }
    }

    private var confirmTitle: String {
        switch prompt {
        case .runAnyway: return "Run anyway"
        case .rearmLatched: return "Re-arm for this run"
        }
    }
}
