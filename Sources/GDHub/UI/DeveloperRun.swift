import SwiftUI
import AppKit

// The views of a Developer run (docs/plans/developer-mode-plan.md, "UI pieces"): the instruction box with its ring, the
// live strip, the step chips and the result table, plus the value types the drawing uses for its purple overlay.

// MARK: - Pure helpers

/// The arithmetic of the ring, kept apart from the view so it can be tested.
enum DevRingMath {
    /// Share of the step's window still to run, 0...1 (1 = full). `sinceStamp` is how long ago the instruction was
    /// stamped; nil total = no countdown for this instruction.
    static func remaining(totalNs: UInt64?, elapsedNs: UInt64?, sinceStamp: TimeInterval) -> Double? {
        guard let total = totalNs, total > 0 else { return nil }
        let elapsed = Double(elapsedNs ?? 0) / 1e9 + max(sinceStamp, 0)
        return min(max(1 - elapsed / (Double(total) / 1e9), 0), 1)
    }

    /// The whole seconds to show in the middle (rounded up, so "1" stays until the window ends).
    static func secondsLeft(totalNs: UInt64?, elapsedNs: UInt64?, sinceStamp: TimeInterval) -> Int? {
        guard let total = totalNs, total > 0 else { return nil }
        let left = Double(total) / 1e9 - (Double(elapsedNs ?? 0) / 1e9 + max(sinceStamp, 0))
        return max(Int(left.rounded(.up)), 0)
    }
}

extension DevVerdict {
    /// The word in the result column.
    var label: String {
        switch self {
        case .pass: return "Pass"
        case .fail: return "Fail"
        case .skipped: return "Skipped"
        case .inconclusive(let why): return why.hasPrefix("cannot judge:") ? "Cannot judge" : "Inconclusive"
        case .invalid: return "Invalid"
        // Lower case and grey: a step that records the receiver judges nothing (mockup v7).
        case .recorded: return "recorded"
        }
    }
}

extension DevChip.Status {
    var symbol: String {
        switch self {
        case .pending: return ""
        case .current: return "● "
        case .passed: return "✓ "
        case .failed: return "✗ "
        case .skipped: return "– "
        case .inconclusive: return "? "
        case .recorded: return ""
        }
    }

    /// A finished step that can be run again from its chip.
    var canRerun: Bool { self == .failed || self == .inconclusive }
}

/// What the drawing needs from the session, as a value: the views that draw the controllers do not observe the session.
struct DevOverlay: Equatable {
    var highlights: [String: DevHighlight] = [:]
    var isPaused = false
    var isRunning = false
    var pad: PadDecodedState?
    /// What the input monitor lights (a listed controller's page): the control a signal belongs to filled orange, the controls that send the
    /// same signal outlined by a dashed orange line. Apart from `highlights`, which are the purple of a Developer step.
    var lit: [String: DevLit] = [:]

    init(highlights: [String: DevHighlight] = [:], isPaused: Bool = false, isRunning: Bool = false, pad: PadDecodedState? = nil,
         lit: [String: DevLit] = [:]) {
        self.highlights = highlights; self.isPaused = isPaused; self.isRunning = isRunning; self.pad = pad; self.lit = lit
    }

    @MainActor init(_ s: DevSession) {
        highlights = s.highlights
        isPaused = s.isPaused
        isRunning = s.isRunning
        pad = s.padState
    }

    func control(_ c: ControlLayout.Control) -> DevControlOverlay {
        let h = highlights[c.id]
        var pad: DevPadOverlay?
        if let state = self.pad, h == .wanted || h == .linked { pad = DevPadOverlay(control: c, state: state) }
        return DevControlOverlay(highlight: h, paused: isPaused, dimmed: isRunning && h == nil, pad: pad)
    }

    /// The control the loupe follows: the first wanted one in layout order.
    func wantedControl(in layout: ControlLayout) -> ControlLayout.Control? {
        layout.controls.first { highlights[$0.id] == .wanted }
    }
}

/// Which views the drawing shows while a step is on: the view of each wanted control first, then the views of the
/// linked output controls (paddle -> D-pad, SAX -> A/B/X). Empty = show all views (rest steps, idle, finished). A control
/// that is not on the drawing yet has no view to show: it is skipped (a step that wants only such controls shows the grid).
enum DevFocus {
    static func sides(overlay: DevOverlay?, layout: ControlLayout) -> [ControlLayout.Side] {
        guard let overlay, overlay.isRunning else { return [] }
        var out: [ControlLayout.Side] = []
        for state in [DevHighlight.wanted, .linked] {
            for c in layout.controls where c.isPlaced && overlay.highlights[c.id] == state && !out.contains(c.view) {
                out.append(c.view)
            }
        }
        // Wanted controls on two or more views and linked on a third: too much to show; fall back to the grid.
        let wantedSides = Set(layout.controls.filter { $0.isPlaced && overlay.highlights[$0.id] == .wanted }.map(\.view))
        if wantedSides.isEmpty || out.count > 2 { return [] }
        return out
    }
}

/// How one control is dressed for the run.
struct DevControlOverlay {
    var highlight: DevHighlight?
    var paused = false
    /// A run is active and this control has nothing to do with the step.
    var dimmed = false
    var pad: DevPadOverlay?
}

/// The virtual pad's state for one control, in the drawing's own coordinates.
struct DevPadOverlay: Equatable {
    /// -1...1, x to the right, y DOWN (like `ControlMapping.stickPosition`; the pad's Y is up-positive).
    var stick: CGPoint?
    var trigger: Double?
    var pressed = false

    init(control c: ControlLayout.Control, state: PadDecodedState) {
        switch c.kind {
        case .stick:
            let which: PadStick = c.id.hasPrefix("right") ? .right : .left
            let p = state.position(of: which)
            stick = CGPoint(x: p.x, y: -p.y)
        case .trigger:
            trigger = state.value(of: c.id == "rt" ? .right : .left)
        default:
            let items = state.items
            pressed = items.contains { $0.layoutControlID == c.id } || (c.id == "start" && state.guide)
        }
    }
}

// MARK: - Instruction box

/// The text box of a row that asks for one (`DevTemplate.typingBox`): it takes the keyboard focus when the run begins and at every step, and is emptied
/// at every step, so what is in it is what arrived during the step in front of the owner.
struct DevTypingBox: View {
    let step: Int?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Type here: G1's key lands in this box", text: $text)
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 360)
            .focused($focused)
            .onAppear { focused = true }
            .onChange(of: step) { _, _ in text = ""; focused = true }
            .accessibilityIdentifier("dev.typingBox")
            .padding(.top, 4)
    }
}

/// Observes the session for the views that draw a run.
struct DevInstructionBox: View {
    @ObservedObject var session: DevSession
    /// The owner's own words for the open question, the text box's focus, and the "Something else" the words go with.
    @State private var typed = ""
    @FocusState private var typing: Bool
    @State private var other: String?

    var body: some View {
        let tint = session.isGo && !session.isPaused ? Color.green : DevPalette.purple
        HStack(spacing: 14) {
            DevRing(instruction: session.instruction, paused: session.isPaused, tint: tint)
                .frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.instruction.title.isEmpty ? "Get ready…" : session.instruction.title)
                    .font(.title3.weight(.bold))
                if !session.instruction.detail.isEmpty {
                    Text(session.instruction.detail).foregroundStyle(.secondary)
                }
                askAnswers
                // The key silence's check: a box that holds the keyboard focus, so G1's key lands in it and the owner sees what the Mac received.
                if session.typingBoxShown { DevTypingBox(step: session.currentStepIndex) }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                // Back is always there, also for a run that changes the controller: the step it lands on does its ops again
                // (they are idempotent), and consent already given stays given. Not offered while ops are in flight (the
                // core ignores it then) nor while the controller is being put back.
                // While the owner types, the arrows and Esc belong to the text box, not to Back, Skip and Stop.
                Button { session.back() } label: { Text("↶ " + session.backLabel) }
                    .keyboardShortcut(typing ? nil : KeyboardShortcut(.leftArrow, modifiers: []))
                    .disabled(!session.canGoToPreviousStep && !session.isRunning)
                    .help("During a step: redo it; before it starts: previous step (←)")
                Button { session.skip() } label: { Text("Skip →") }
                    .keyboardShortcut(typing ? nil : KeyboardShortcut(.rightArrow, modifiers: []))
                    .help(session.ask?.isConsent == true
                          ? "Same as Stop: the run ends and anything changed on the controller is put back (→)"
                          : "Skip this step; it is marked skipped (→)")
                // A question, the ops in flight and the power step cannot be paused.
                if !session.isDialogueStep {
                    Button { session.isPaused ? session.resume() : session.pause() } label: {
                        Text(session.isPaused ? "▶ Resume" : "❚❚ Pause")
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    .help("Pause for a call or a break and resume from the same step (Space)")
                }
                // No key for Stop: an Esc pressed by accident ended a 20-minute run (owner, 2026-11-30).
                Button { session.stop() } label: { Text("■ Stop") }
                    .help("End the run now; the table shows the steps done so far. A run that does not change the controller can be continued afterwards")
            }
        }
        // A new question (or none: Back, Skip, the next step) starts with an empty box.
        .onChange(of: session.ask?.step) { _, _ in clearTyped() }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(DevPalette.purpleSoft.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(DevPalette.purple, lineWidth: 1))
        .padding(.horizontal)
    }

    /// One button per answer of the open question, and (not on the consent ask) a text box for the owner's own words (owner,
    /// 2026-11-30: "just allow me to type it answer"). "Something else" opens the box instead of answering: the words go with
    /// it ("Something else: …"), and Return on an empty box answers "Something else" alone. The consent ask has Go on and Stop.
    @ViewBuilder private var askAnswers: some View {
        if let ask = session.ask {
            VStack(alignment: .leading, spacing: 6) {
                DevFlowLayout(spacing: 8) {
                    ForEach(Array(ask.choices.enumerated()), id: \.offset) { i, choice in
                        Button(choice) {
                            if !ask.isConsent, Self.opensTextBox(choice) {
                                other = choice
                                typing = true
                                session.typingStarted()
                            } else {
                                session.answer(choice)
                            }
                        }
                        .accessibilityIdentifier("dev.ask.\(i)")
                    }
                }
                if !ask.isConsent {
                    HStack(spacing: 6) {
                        TextField(other.map { "\($0): what did you see? Press Return to send" } ?? "Or type what you saw, then press Return",
                                  text: $typed)
                            .textFieldStyle(.roundedBorder)
                            .focused($typing)
                            .onSubmit { submitTyped() }
                            .onChange(of: typed) { _, now in if !now.isEmpty { session.typingStarted() } }
                            .accessibilityIdentifier("dev.ask.typed")
                        Button("Send") { submitTyped() }
                            .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && other == nil)
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    /// The buttons that open the text box rather than answer at once.
    static func opensTextBox(_ choice: String) -> Bool { choice == "Something else" || choice == "Somewhere else" }

    private func submitTyped() {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            session.answerTyped(other.map { "\($0): \(words)" } ?? words)
        } else if let other {
            session.answer(other)
        }
        clearTyped()
    }

    private func clearTyped() {
        typed = ""
        other = nil
        typing = false
    }
}

/// The countdown ring: drains from the step's real length; steady with "❚❚" while paused.
struct DevRing: View {
    let instruction: DevInstruction
    let paused: Bool
    var tint: Color = DevPalette.purple

    var body: some View {
        let hasCountdown = (instruction.ringTotalNs ?? 0) > 0
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: paused || !hasCountdown)) { context in
            let since = paused ? 0 : context.date.timeIntervalSince(instruction.stampedAt)
            let remaining = DevRingMath.remaining(totalNs: instruction.ringTotalNs, elapsedNs: instruction.ringElapsedNs, sinceStamp: since)
            let secs = DevRingMath.secondsLeft(totalNs: instruction.ringTotalNs, elapsedNs: instruction.ringElapsedNs, sinceStamp: since)
            ZStack {
                Circle().stroke(Color.gray.opacity(0.3), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: remaining ?? 1)
                    .stroke(tint.opacity(remaining == nil ? 0.35 : 1), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if paused {
                    Text("❚❚").font(.system(size: 14, weight: .heavy))
                } else if let secs {
                    Text("\(secs)").font(.system(size: 20, weight: .heavy).monospacedDigit())
                }
            }
        }
        .accessibilityLabel(paused ? "Paused" : "Time left")
    }
}

// MARK: - Live strip

struct DevLiveStrip: View {
    @ObservedObject var session: DevSession

    var body: some View {
        let live = session.live
        HStack(spacing: 16) {
            item("path", live?.target ?? "–")
            item("armed", live?.armed ?? "–")
            item("frames in", String(format: "%.0f/s", live?.framesPerSecond ?? 0))
            item("pad reports", "\(live?.padReports ?? 0)")
            item("changed", "\(live?.padChanged ?? 0)")
            item("expected", "\(live?.expectedChanges ?? 0)")
            if let ok = live?.parityOkBucket {
                item("parity", "\(ok) ok / \(live?.parityMismatches ?? 0) off")
            }
            HStack(spacing: 4) {
                Text("pad matched").foregroundStyle(.secondary)
                Text("\(session.matchedCount)").bold().foregroundStyle(session.matchedCount == 1 ? Color.primary : Color.orange)
                if session.matchedCount != 1 { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            .help("Virtual pads the reader found; exactly one is expected")
            Spacer(minLength: 0)
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.vertical, 5)
        .padding(.horizontal, 9)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal)
    }

    private func item(_ name: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(.secondary)
            Text(value).bold()
        }
    }
}

// MARK: - Listening run

/// The live line of a listening run (mockup omega-discovery, section 2): what is being listened to, then on its own line what moved.
struct DevListenStrip: View {
    @ObservedObject var session: DevSession

    var body: some View { DevListenStripContent(live: session.live?.listen ?? DevListenLive()) }
}

/// The strip as a value of what it shows, so a test can lay it out.
struct DevListenStripContent: View {
    let live: DevListenLive

    /// The words of the items, as drawn: "listening SCUF …", "ids 1B1C:3A29", "interfaces 2", "reports in 250/s", "others holding it 3".
    static func items(_ l: DevListenLive) -> [(name: String, value: String)] {
        [("listening", l.product.isEmpty ? "–" : l.product),
         ("ids", l.ids.isEmpty ? "–" : l.ids),
         ("interfaces", "\(l.interfaces)"),
         ("reports in", String(format: "%.0f/s", l.reportsPerSecond)),
         ("others holding it", "\(l.holders)")]
    }

    /// The most lines the second line takes; the full text is its tooltip (and the run's report has all of it).
    static let movedLineLimit = 5

    /// The text of the second line; "nothing yet" until a press-class bit moves.
    static func movedText(_ l: DevListenLive) -> String { l.whatMoved.isEmpty ? "nothing yet" : l.whatMoved }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            DevFlowLayout(spacing: 16) {
                ForEach(Array(Self.items(live).enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 4) {
                        Text(item.name).foregroundStyle(.secondary)
                        Text(item.value).bold()
                    }
                }
            }
            // Its own line, wrapping: the longest form names several bytes that move by themselves.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("what moved").foregroundStyle(.secondary)
                // Bounded: at the narrowest width SwiftUI measures (the window's minimum size) a text that may grow without limit
                // is as tall as it has words, which made the page's minimum height larger than any screen (owner, 2026-12-05).
                Text(Self.movedText(live)).bold().lineLimit(Self.movedLineLimit).fixedSize(horizontal: false, vertical: true)
                    .help(Self.movedText(live))
                Spacer(minLength: 0)
            }
            .accessibilityIdentifier("listen.moved")
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.vertical, 5)
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal)
    }
}

/// Where the drawing would be: the step's title large, what to do, and a short "seen this step" list. Shown on a listed controller's page
/// while a listening run is on, also while a step waits for its gate (so the owner sees what to do and why nothing has started).
/// Every part is bounded, so the page's minimum height never depends on how much a step has seen.
struct DevListenWords: View {
    @ObservedObject var session: DevSession

    /// The most lines of "Seen this step" (the newest ones; the older ones are the table's and the report's).
    static let maxSeenLines = 6
    /// The most lines of the title and of one seen line.
    static let titleLineLimit = 3
    static let seenLineLimit = 2

    /// "step 3 of 9" (nil before the first step).
    static func position(index: Int?, of total: Int) -> String? {
        guard let index, total > 0 else { return nil }
        return "step \(index + 1) of \(total)"
    }

    /// The seen lines that are drawn: the last `maxSeenLines`, with a first line saying how many older ones are left out.
    static func shownSeen(_ seen: [String]) -> [String] {
        guard seen.count > maxSeenLines else { return seen }
        let left = seen.count - (maxSeenLines - 1)
        return ["\(left) earlier lines not shown"] + seen.suffix(maxSeenLines - 1)
    }

    /// The lines under "Seen this step": nil when no run is on; before the step's first live refresh (it waits for its gate) there is
    /// still the list, saying that nothing has moved yet.
    static func seenLines(_ live: DevListenLive?, running: Bool) -> [String]? {
        guard running else { return nil }
        guard let seen = live?.seen, !seen.isEmpty else { return ["Nothing moved yet."] }
        return shownSeen(seen)
    }

    var body: some View {
        let live = session.live?.listen
        let seen = Self.seenLines(live, running: session.isRunning)
        VStack(alignment: .leading, spacing: 6) {
            Text(session.instruction.title.isEmpty ? "Get ready…" : session.instruction.title)
                .font(.system(size: 28, weight: .heavy))
                .lineLimit(Self.titleLineLimit)
                .fixedSize(horizontal: false, vertical: true)
            if !session.instruction.detail.isEmpty {
                Text(session.instruction.detail).foregroundStyle(.secondary)
                    .lineLimit(Self.seenLineLimit).fixedSize(horizontal: false, vertical: true)
            }
            if let p = Self.position(index: session.currentStepIndex, of: session.chips.first?.chips.count ?? 0) {
                Text(p).foregroundStyle(.secondary)
            }
            if let waiting = live?.waiting, !waiting.isEmpty {
                Text(waiting).foregroundStyle(.orange).lineLimit(1)
                    .accessibilityIdentifier("listen.waiting")
            }
            if let seen {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Seen this step").font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(seen.enumerated()), id: \.offset) { _, line in
                        Text("• " + line).lineLimit(Self.seenLineLimit).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 4)
                .accessibilityIdentifier("listen.seen")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, 20)
        .accessibilityIdentifier("listen.words")
    }
}

/// "Seen this step" in one line, for a listening run on a page that has a drawing (the instruction box above says what to do): the newest
/// line of what GDHub saw, how many more there are, and all of them in the tooltip. Nothing when no listening run is on.
struct DevSeenLine: View {
    @ObservedObject var session: DevSession

    /// The one line: the newest of the seen lines, and how many others there are.
    static func text(_ lines: [String]) -> String {
        guard let last = lines.last else { return "Nothing moved yet." }
        return lines.count > 1 ? "\(last) (+\(lines.count - 1) more)" : last
    }

    var body: some View {
        if session.isRunning, session.isListeningRun, let lines = DevListenWords.seenLines(session.live?.listen, running: true) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Seen this step").font(.caption).foregroundStyle(.secondary)
                Text(Self.text(lines)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .help(lines.joined(separator: "\n"))
            .padding(.horizontal, 20)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("listen.seen")
        }
    }
}

// MARK: - Chips

/// Wraps its children onto as many lines as the width needs.
struct DevFlowLayout: Layout {
    var spacing: CGFloat = 5
    /// The narrowest width it measures itself for. SwiftUI asks for the minimum size with a zero width (it sets the window's minimum
    /// size from it), and one line per child there made the strip as tall as it has items.
    static let narrowest: CGFloat = 320

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(max(proposal.width ?? .infinity, Self.narrowest), subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(bounds.width, subviews)
        for (i, p) in result.points.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (points, CGSize(width: maxX, height: y + rowHeight))
    }
}

struct DevChips: View {
    @ObservedObject var session: DevSession

    var body: some View {
        let canRerun = !session.isRunning && session.finishedWithResults && !session.usesController
        VStack(alignment: .leading, spacing: 4) {
            ForEach(session.chips) { row in
                HStack(alignment: .top, spacing: 8) {
                    if session.chips.count > 1 {
                        Text(row.target.shortName).font(.caption.weight(.semibold)).foregroundStyle(DevPalette.purple)
                            .frame(width: 96, alignment: .leading)
                    }
                    // One line that scrolls sideways (the owner's rule, 2026-11-11: no block of step names above the
                    // controller). A chip is the step's number; its name is the tooltip and the table's Step column.
                    if let words = row.standDown {
                        // A pass the driver cannot take is not run: one grey chip in place of the steps.
                        Text("stood down")
                            .font(.caption)
                            .padding(.horizontal, 8).padding(.vertical, 1)
                            .foregroundStyle(DevPalette.skipped)
                            .background(DevPalette.skipped.opacity(0.18), in: Capsule())
                            .overlay(Capsule().stroke(DevPalette.skipped.opacity(0.5), lineWidth: 1))
                            .help(words)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal, showsIndicators: true) {
                                HStack(spacing: 4) {
                                    ForEach(row.chips) { chip in
                                        chipView(chip, pass: row.pass, canRerun: canRerun && chip.status.canRerun)
                                            .id(chip.index)
                                    }
                                }
                                .padding(.bottom, 9)                 // room for the scroll bar under the chips
                            }
                            .onChange(of: row.chips.first(where: { $0.status == .current })?.index) { current in
                                if let current { withAnimation { proxy.scrollTo(current, anchor: .center) } }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal)
    }

    @ViewBuilder private func chipView(_ chip: DevChip, pass: Int, canRerun: Bool) -> some View {
        // A pass that proves less than it claims (the hiding check could not judge) is amber.
        let color = chip.caveat ? DevPalette.inconclusive : DevPalette.color(for: chip.status)
        let label = Text(DevChips.label(chip))
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(chip.status == .pending ? Color.secondary : color)
            .background(color.opacity(chip.status == .pending ? 0.12 : 0.22), in: Capsule())
            .overlay(Capsule().stroke(color.opacity(chip.status == .current ? 1 : 0.5), lineWidth: chip.status == .current ? 1.5 : 1))
        if canRerun {
            Button { session.rerun(index: chip.index, pass: pass) } label: { label }
                .buttonStyle(.plain)
                .help("Run \(chip.index + 1). \(chip.title) again")
        } else {
            label.help("\(chip.index + 1). \(chip.title)" + (chip.caveat
                ? (chip.status == .recorded ? " (no press reached the app before the step moved on)"
                                            : " (passed; the hiding of the controller's own button could not be judged)") : ""))
        }
    }

    /// "✓ 7": the status symbol and the step's number, as in the table's first column.
    static func label(_ chip: DevChip) -> String { chip.status.symbol + "\(chip.index + 1)" }
}

// MARK: - Result table

struct DevResultTable: View {
    @ObservedObject var session: DevSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Table(session.rows) {
                TableColumn("#") { r in Text("\(r.index + 1)").monospacedDigit() }.width(28)
                TableColumn("Step") { r in Text(r.title) }.width(min: 90, ideal: 130)
                TableColumn("Expected") { r in Text(r.expected).lineLimit(2) }.width(min: 80, ideal: 140)
                TableColumn("Seen") { r in Text(r.seen).lineLimit(2).help(r.seen) }.width(min: 100, ideal: 220)
                TableColumn("Loss") { r in Text(r.loss).monospacedDigit() }.width(52)
                TableColumn("Onset") { r in Text(r.onset).monospacedDigit() }.width(68)
                TableColumn("Frames") { r in Text(r.frames).monospacedDigit() }.width(54)
                TableColumn("Result") { r in
                    Text(r.verdict?.label ?? "–")
                        .fontWeight(.semibold)
                        .foregroundStyle(r.caveat ? DevPalette.inconclusive : DevPalette.color(for: r.verdict))
                        .help(r.help)
                }.width(min: 72, ideal: 90)
            }
            .frame(height: min(CGFloat(session.rows.count) * 28 + 34, 230))
            HStack(spacing: 10) {
                if let url = session.lastReportURL {
                    Button("Save report") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .help("Show the report file in Finder")
                    Text(url.lastPathComponent).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                let failed = session.failedCount()
                if failed > 0 && !session.isRunning && !session.usesController {
                    Button("Re-run failed (\(failed))") { session.rerunFailed() }
                }
                // A run that was stopped goes on from where it stopped; the results so far stay.
                let left = session.unfinishedSteps()
                if let first = left.first, !session.isRunning, !session.usesController {
                    Button("Continue from step \(first + 1) (\(left.count) left)") { session.continueRun() }
                        .help("Runs the steps the run did not finish and keeps the results it has")
                        .accessibilityIdentifier("dev.continue")
                }
                Spacer()
            }
        }
        .padding(.horizontal)
    }
}

/// Everything above the drawing in Developer mode.
struct DevPanel: View {
    @ObservedObject var session: DevSession
    /// Leaves Developer mode (stops a run first). Shown in the bar at the top, which is never cut off.
    var onDone: () -> Void = {}

    var body: some View {
        VStack(spacing: 8) {
            DeveloperBar(session: session, onDone: onDone)
            if session.isRunning || session.prompt != nil {
                DevInstructionBox(session: session)
            }
            if session.isRunning {
                if session.isListeningRun { DevListenStrip(session: session) } else { DevLiveStrip(session: session) }
            }
            if !session.chips.isEmpty {
                DevChips(session: session)
            }
        }
    }
}

/// Re-renders its content when the session changes, with a value snapshot for the drawing; nil when the mode is off.
struct DevObserved<Content: View>: View {
    let session: DevSession?
    let content: (DevOverlay?) -> Content

    init(session: DevSession?, @ViewBuilder content: @escaping (DevOverlay?) -> Content) {
        self.session = session
        self.content = content
    }

    var body: some View {
        if let session {
            Inner(session: session, content: content)
        } else {
            content(nil)
        }
    }

    private struct Inner: View {
        @ObservedObject var session: DevSession
        let content: (DevOverlay?) -> Content
        var body: some View { content(DevOverlay(session)) }
    }
}
