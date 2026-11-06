import Testing

@testable import CongaCore

@Suite struct TapSwitchTests {
    @Test func switchesOnlyWhenTheStateChanges() {
        var tap = TapSwitch()
        #expect(tap.set(false) == nil)
        #expect(tap.set(true) == true)
        #expect(tap.set(true) == nil)
        #expect(tap.set(false) == false)
        #expect(tap.set(false) == nil)
    }

    /// Switching a tap off can deliver a "tap disabled" event; answering it must not switch the
    /// tap again, or each answer brings another event.
    @Test func leavesATapOffWhenDisabledWhileNotWanted() {
        var tap = TapSwitch()
        _ = tap.set(true)
        #expect(tap.set(false) == false)
        #expect(tap.disabled(wanted: false) == nil)
        #expect(tap.disabled(wanted: false) == nil)
        #expect(!tap.isEnabled)
    }

    @Test func reenablesATapTheSystemDisabledWhileWanted() {
        var tap = TapSwitch()
        _ = tap.set(true)
        #expect(tap.disabled(wanted: true) == true)
        #expect(tap.isEnabled)
        #expect(tap.set(true) == nil)
    }
}
