import Foundation

// "Learn all (guided)" and "Re-learn a control…" of a listed controller's Developer menu (docs/plans/omega-plan.md, O7i-2). What is learned is the key
// of each learnable group (`description.learnableGroups`); both ride on the per-control learn of `ListedMappingModel` (`beginLearn(of:)`, `receive(input:)`),
// and both need Mapping on and the engine's mirror up. Nothing is sent to the controller.

/// The walk of Learn all: the first control of each learnable group, in the description's order (the drawing's order, left to right), the one being
/// waited for (or whose result is on show), and how each ended.
struct LearnWalk: Equatable {
    enum Outcome: Equatable {
        /// A key was learned (or learned again).
        case learned
        /// Skipped, refused or timed out, and the group has no key.
        case skipped
        /// Skipped, refused or timed out, and the group's key from before stays.
        case kept
    }

    let controls: [String]
    var index = 0
    var outcomes: [Int: Outcome] = [:]
    /// The control's wait is running; false while its result is on show before the next one starts.
    var waiting = true

    var count: Int { controls.count }
    var current: String { controls[index] }
    var canGoBack: Bool { index > 0 }

    func total(_ outcome: Outcome) -> Int { outcomes.values.filter { $0 == outcome }.count }
}

extension ListedMappingModel {
    // MARK: What can start

    /// The controller has keys to learn at all (only then do the two items mean anything for it).
    var hasLearnTools: Bool { !description.learnableGroups.isEmpty }

    /// Both start Mapping if it is off, so what is needed is that it can be on (or is), this copy owns the engine, and the engine's mirror is up.
    private var learnToolsReady: Bool { hasLearnTools && !displayOnly && mirrorUp && (isRemapping || canBeginRemapping) }

    var isWalking: Bool { walk != nil }
    var canStartLearnAll: Bool { learnToolsReady && walk == nil && !isRelearning }
    var canBeginRelearn: Bool { learnToolsReady && walk == nil && !isRelearning }

    // MARK: Learn all (guided)

    /// Turns Mapping on if it is not, then walks the groups from the first. Refused (false) when `canStartLearnAll` is not.
    @discardableResult
    func startLearnAll() -> Bool {
        guard canStartLearnAll else { return false }
        if !isRemapping { guard beginRemapping() else { return false } }
        let controls = description.learnableGroups.compactMap(\.first)
        guard !controls.isEmpty else { return false }
        walk = LearnWalk(controls: controls)
        beginWalkStep(0)
        return true
    }

    /// Skip: this control keeps what it has and the next one starts at once (during the pause, the next starts without waiting it out).
    func skipWalkStep() {
        guard let w = walk else { return }
        if w.waiting {
            stopLearnWait()
            recordStepEnd(learned: false)
        }
        beginWalkStep(w.index + 1)
    }

    /// Back: the previous control's turn again (what it had learned before stays until the new answer replaces it).
    func backWalkStep() {
        guard let w = walk, w.canGoBack else { return }
        if w.waiting { stopLearnWait() }
        beginWalkStep(w.index - 1)
    }

    /// Cancel, Escape, Mapping going off, the mirror going, a pick of the menu: the walk ends; what was learned stays.
    func endLearnAll() {
        guard walk != nil else { return }
        walk = nil
        walkTimer?.cancel()
        walkTimer = nil
        stopLearnWait()
        learnHint = nil
    }

    /// The control's wait ended (a key learned, a refusal, the time out); called by the learn itself. Its result stays on show for `walkPause`, then the
    /// next control starts.
    func walkStepEnded(learned: Bool) {
        guard let w = walk, w.waiting else { return }
        recordStepEnd(learned: learned)
        let step = w.index
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let now = self.walk, now.index == step, !now.waiting else { return }
                self.beginWalkStep(step + 1)
            }
        }
        walkTimer?.cancel()
        walkTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + walkPause, execute: work)
    }

    /// Notes how the current step ended and puts the walk into its pause.
    private func recordStepEnd(learned didLearn: Bool) {
        guard var w = walk else { return }
        if didLearn {
            w.outcomes[w.index] = .learned
        } else {
            let group = description.learnableGroup(of: w.current) ?? []
            let hasKey = learned.usage(ofGroup: group).map(LearnedKeys.isKeyUsage) ?? false
            w.outcomes[w.index] = hasKey ? .kept : .skipped
        }
        w.waiting = false
        walk = w
    }

    /// Step `n`: its wait starts with the walk's words; past the last one the walk ends with its summary. Before the first it is the first again.
    private func beginWalkStep(_ n: Int) {
        walkTimer?.cancel()
        walkTimer = nil
        guard var w = walk else { return }
        if n >= w.count {
            let summary = KeyLearning.walkSummaryText(learned: w.total(.learned), skipped: w.total(.skipped), kept: w.total(.kept))
            walk = nil
            stopLearnWait()
            learnHint = summary
            return
        }
        w.index = max(0, n)
        w.outcomes[w.index] = nil
        w.waiting = true
        walk = w
        beginLearn(of: w.current)
        guard learning != nil else { endLearnAll(); return }       // the mirror or Mapping went in the meantime: nothing can arrive
        learnHint = KeyLearning.walkWaitingText(index: w.index, count: w.count, name: learnName(w.current))
    }

    // MARK: Re-learn a control…

    /// Turns Mapping on if it is not, and the mode on: a click on a paddle or side button learns its key again. Refused (false) when `canBeginRelearn` is not.
    @discardableResult
    func beginRelearn() -> Bool {
        guard canBeginRelearn else { return false }
        if !isRemapping { guard beginRemapping() else { return false } }
        learnHint = nil
        isRelearning = true
        return true
    }

    /// The item again, Escape, Done, Mapping going off: the mode ends, and a wait it started with it.
    func endRelearn() {
        guard isRelearning else { return }
        isRelearning = false
        stopLearnWait()
        learnHint = nil
    }

    /// A click on control `id` while Re-learn is on: its learn starts; another control says it has nothing to learn.
    func relearnClick(_ id: String) {
        guard isRelearning, !displayOnly else { return }
        if description.learnableGroup(of: id) != nil {
            beginLearn(of: id)
        } else {
            stopLearnWait()
            learnHint = KeyLearning.nothingToLearnText(layout.control(id: id)?.label ?? id, description: description)
        }
    }

    // MARK: Both

    /// Escape on the page: the walk or the mode ends (and the wait with it), else a plain Learn's wait ends.
    func escapeLearn() {
        if isRelearning { endRelearn() } else { cancelLearn() }
    }

    /// Mapping or the mirror went, or GDHub ▸ Developer was unticked: neither the walk nor Re-learn goes on.
    func endLearnTools() {
        endLearnAll()
        endRelearn()
    }

    /// The page shows the Learn row (the walk's buttons, Re-learn's Done, or a plain wait's Escape).
    var learnToolsShown: Bool { walk != nil || isRelearning || isLearning }
}
