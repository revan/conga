import Testing

@testable import CongaCore

@Suite struct PreviewCheckTests {
    @Test func opaqueIsNotBlank() {
        #expect(!PreviewCheck.isBlank(alphas: [UInt8](repeating: 255, count: 64)))
    }

    @Test func slightlyTransparentIsNotBlank() {
        // A terminal with a 0.97 background opacity.
        #expect(!PreviewCheck.isBlank(alphas: [UInt8](repeating: 247, count: 64)))
    }

    @Test func transparentIsBlank() {
        #expect(PreviewCheck.isBlank(alphas: [UInt8](repeating: 0, count: 64)))
    }

    @Test func titleBarOverNothingIsBlank() {
        let alphas = [UInt8](repeating: 255, count: 8) + [UInt8](repeating: 0, count: 56)
        #expect(PreviewCheck.isBlank(alphas: alphas))
    }

    @Test func mostlyDrawnIsNotBlank() {
        let alphas = [UInt8](repeating: 255, count: 40) + [UInt8](repeating: 0, count: 24)
        #expect(!PreviewCheck.isBlank(alphas: alphas))
    }

    @Test func emptyIsBlank() {
        #expect(PreviewCheck.isBlank(alphas: [UInt8]()))
    }
}
