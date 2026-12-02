// Turns a stream of tiny horizontal scroll deltas into discrete "steps".
//
// A Logitech MX thumb wheel has no detents. One flick of the thumb arrives as
// a burst of 5-30 small scroll events, so acting on every event would skip
// across several tabs at once. The stepper accumulates distance in one
// direction and emits a single step once the distance crosses `threshold`,
// then ignores input for `cooldown` seconds so the user can see where they
// landed. A pause longer than `idleReset` starts a fresh gesture.
//
// Pure value type with no system dependencies so it can be exercised by
// `herdr-thumbwheel self-test` without a mouse attached.

enum Step: Equatable {
    case previous
    case next
}

struct StepperSettings {
    /// Accumulated scroll distance (in points) needed to emit one step.
    var threshold: Double = 20
    /// Seconds after a step during which further input is swallowed but ignored.
    var cooldown: Double = 0.22
    /// A gap this long between events ends the current gesture.
    var idleReset: Double = 0.25
    /// Emit at most one step per gesture (flick-to-move) instead of
    /// one step per `threshold` of travel (roll-to-move).
    var onePerGesture: Bool = false
}

struct Stepper {
    var settings: StepperSettings

    private(set) var accumulated: Double = 0
    private var lastEventAt: Double = -.infinity
    private var lastStepAt: Double = -.infinity
    private var firedThisGesture = false

    init(settings: StepperSettings) {
        self.settings = settings
    }

    /// True when the next event at time `t` would start a new gesture.
    func isNewGesture(at t: Double) -> Bool {
        t - lastEventAt > settings.idleReset
    }

    /// Feed one scroll delta. Positive means "next" (towards later tabs),
    /// negative means "previous". Returns a step when one should fire.
    mutating func feed(delta: Double, at t: Double) -> Step? {
        if isNewGesture(at: t) {
            accumulated = 0
            firedThisGesture = false
        }
        lastEventAt = t

        guard delta != 0 else { return nil }
        if settings.onePerGesture && firedThisGesture { return nil }
        if t - lastStepAt < settings.cooldown { return nil }

        // Reversing direction mid-gesture discards travel in the old direction,
        // so a wobble of the thumb never fires the opposite way unexpectedly.
        if accumulated != 0 && (accumulated > 0) != (delta > 0) {
            accumulated = 0
        }
        accumulated += delta

        guard abs(accumulated) >= settings.threshold else { return nil }
        let step: Step = accumulated > 0 ? .next : .previous
        accumulated = 0
        lastStepAt = t
        firedThisGesture = true
        return step
    }
}

/// Picks the neighbour of `current` in a list of `count` items.
/// Returns nil when there is nowhere to go.
func neighbourIndex(current: Int, count: Int, step: Step, wrap: Bool) -> Int? {
    guard count > 1, current >= 0, current < count else { return nil }
    let offset = step == .next ? 1 : -1
    let raw = current + offset
    if wrap { return ((raw % count) + count) % count }
    return (0..<count).contains(raw) ? raw : nil
}
