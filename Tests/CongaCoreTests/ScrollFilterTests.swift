import Testing

@testable import CongaCore

@Suite struct ScrollFilterTests {
    private let began = 1, changed = 2, ended = 4
    private let momentumBegin = 1, momentumContinue = 2, momentumEnd = 3

    /// Feeds `events`, as (phase, momentum phase), at `time`, and returns which were dropped.
    private func drops(_ filter: inout ScrollFilter, _ events: [(Int, Int)], at time: Double = 0) -> [Bool] {
        events.map { filter.dropsScroll(phase: $0.0, momentumPhase: $0.1, at: time) }
    }

    @Test func passesEverythingWhenNotBlocking() {
        var filter = ScrollFilter()
        let dropped = drops(&filter, [(began, 0), (changed, 0), (0, momentumContinue)])
        #expect(dropped == [false, false, false])
        let r1 = filter.dropsGesture(at: 0)
        #expect(!r1)
        #expect(!filter.isActive)
    }

    @Test func dropsEverythingWhileBlocking() {
        var filter = ScrollFilter()
        filter.isBlocking = true
        #expect(drops(&filter, [(began, 0), (changed, 0), (0, 0)]) == [true, true, true])
        let r2 = filter.dropsGesture(at: 0)
        #expect(r2)
    }

    @Test func dropsTheRestOfTheScrollAndItsMomentumAfterUnblocking() {
        var filter = ScrollFilter()
        filter.isBlocking = true
        filter.isBlocking = false
        let r3 = filter.dropsGesture(at: 0)
        #expect(!r3)
        let dropped = drops(
            &filter,
            [
                (changed, 0), (ended, 0), (0, momentumBegin), (0, momentumContinue),
            ])
        #expect(dropped == [true, true, true, true])
        #expect(filter.isActive)
    }

    @Test func theEndOfTheMomentumEndsTheDrain() {
        var filter = ScrollFilter()
        filter.isBlocking = true
        filter.isBlocking = false
        #expect(drops(&filter, [(0, momentumContinue), (0, momentumEnd)]) == [true, true])
        #expect(!filter.isActive)
        #expect(drops(&filter, [(changed, 0)]) == [false])
    }

    /// Gesture events come with every touch, scrolling or not; a drain that no scroll ends
    /// must still end, or the tap stays in the way of every touch.
    @Test func aDrainEndsOnItsOwnAfterTheLongestMomentum() {
        var filter = ScrollFilter()
        filter.isBlocking = true
        filter.isBlocking = false
        let r4 = filter.dropsGesture(at: 100)
        #expect(!r4)
        #expect(filter.isActive)
        #expect(drops(&filter, [(0, momentumContinue)], at: 100 + ScrollFilter.maximumDrain - 0.1) == [true])
        let r5 = filter.dropsGesture(at: 100 + ScrollFilter.maximumDrain)
        #expect(!r5)
        #expect(!filter.isActive)
        #expect(drops(&filter, [(0, momentumContinue)], at: 104) == [false])
    }

    @Test func eachCloseStartsAFreshDrain() {
        var filter = ScrollFilter()
        filter.isBlocking = true
        filter.isBlocking = false
        _ = filter.dropsGesture(at: 0)
        _ = filter.dropsGesture(at: ScrollFilter.maximumDrain)
        #expect(!filter.isActive)
        filter.isBlocking = true
        filter.isBlocking = false
        #expect(drops(&filter, [(changed, 0)], at: 50) == [true])
        #expect(filter.isActive)
    }

    @Test func aNewScrollEndsTheDrain() {
        var filter = ScrollFilter()
        filter.isBlocking = true
        filter.isBlocking = false
        let dropped = drops(&filter, [(0, momentumContinue), (ScrollFilter.phaseMayBegin, 0), (changed, 0)])
        #expect(dropped == [true, false, false])
        #expect(!filter.isActive)
    }

    @Test func aMouseWheelEndsTheDrain() {
        var filter = ScrollFilter()
        filter.isBlocking = true
        filter.isBlocking = false
        #expect(drops(&filter, [(0, 0), (changed, 0)]) == [false, false])
    }

    @Test func unblockingWhenNotBlockedDrainsNothing() {
        var filter = ScrollFilter()
        filter.isBlocking = false
        #expect(drops(&filter, [(changed, 0)]) == [false])
    }
}
