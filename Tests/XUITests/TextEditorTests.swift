import Testing
@testable import XUI

/// Each letter 10 wide.
private func measure(_ text: String, _ size: Double, _ font: TextFont) -> Size { _measure(text, size, font) }
nonisolated(unsafe) private let _measure: TextMeasurer = { text, size, _ in Size(width: Double(text.count) * 10, height: size * 1.2) }

@Test func textOfSeveralLinesKeepsItsNewLines() {
    var state = TextEditing(text: "ab", multiline: true)
    state.apply(.insert("\r\nc\td"))
    #expect(state.text == "ab\nc d")
    var single = TextEditing(text: "ab")
    single.apply(.insert("\nc"))
    #expect(single.text == "ab c")
}

@Test func wordsWrapAfterTheLastSpaceAndLongRunsBreakWhereTheLineEnds() {
    // 5 letters to a line.
    let lines = TextWrap.lines(Array("ab cd ef\nあいうえおかき"), width: 50, fontSize: 10, font: .ui, measure: measure)
    #expect(lines == [0..<6, 6..<8, 9..<14, 14..<16])
    #expect(TextWrap.lines([], width: 50, fontSize: 10, font: .ui, measure: measure) == [0..<0])
    #expect(TextWrap.lines(Array("a\n"), width: 50, fontSize: 10, font: .ui, measure: measure) == [0..<1, 2..<2])
}

@Test func theCaretAtABreakIsOnTheLineThatStartsThere() {
    let lines = [0..<6, 6..<8]
    #expect(TextWrap.line(of: 6, in: lines) == 1)
    #expect(TextWrap.line(of: 3, in: lines) == 0)
    #expect(TextWrap.line(of: 8, in: lines) == 1)
}

@Test func upAndDownInOneLineGoToItsEnds() {
    var state = TextEditing(text: "abc", caret: 1)
    state.apply(.move(.down, extend: false))
    #expect(state.caret == 3)
    state.apply(.move(.up, extend: false))
    #expect(state.caret == 0)
}
