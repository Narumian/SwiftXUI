import Testing
@testable import XRender

@Test func keyModifierStateCombinesPhysicalAndSoftwareSources() {
    let state = KeyModifierState()
    state.setPhysical(.shift)
    state.setSoftware(.command)

    #expect(state.snapshot.physical == .shift)
    #expect(state.snapshot.software == .command)
    #expect(state.snapshot.effective == [.shift, .command])
}

@Test func physicalKeyDownClearsLatchedSoftwareModifiers() {
    let state = KeyModifierState()
    state.setPhysical(.shift)
    state.setSoftware(.option)

    state.physicalKeyDown()

    #expect(state.snapshot.physical == .shift)
    #expect(state.snapshot.software.isEmpty)
    #expect(state.snapshot.effective == .shift)
}

@Test func clearingModifierStateResetsBothSources() {
    let state = KeyModifierState()
    state.setPhysical(.control)
    state.setSoftware(.command)

    state.clear()

    #expect(state.snapshot.effective.isEmpty)
}
