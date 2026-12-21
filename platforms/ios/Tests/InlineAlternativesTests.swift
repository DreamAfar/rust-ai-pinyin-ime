import XCTest

/// 短词常显备选的显示条件与宽度：只给 1-4 字、且备选 2-3 个时展开，避免长候选挤爆候选栏。
final class InlineAlternativesTests: XCTestCase {
    private func candidate(_ text: String) -> IMECandidate {
        IMECandidate(text: text, preedit: text, consumedLen: text.count, tag: "", aiBoosted: false)
    }

    private func alternatives(_ texts: [String]) -> [IMECandidateAlternative] {
        texts.map { IMECandidateAlternative(text: $0, confidence: 0, from: nil) }
    }

    func testShortCandidatesWithTwoOrThreeAlternativesShowInline() {
        XCTAssertTrue(CandidateCell.showsInlineAlternatives(
            candidate: candidate("在"), alternatives: alternatives(["再", "载"])))
        XCTAssertTrue(CandidateCell.showsInlineAlternatives(
            candidate: candidate("你好"), alternatives: alternatives(["您号", "泥好", "你号"])))
        XCTAssertTrue(CandidateCell.showsInlineAlternatives(
            candidate: candidate("感觉应该"), alternatives: alternatives(["感觉因该", "感觉印该"])))
    }

    func testLongOrSparseOrDenseAlternativesStayClassic() {
        XCTAssertFalse(CandidateCell.showsInlineAlternatives(
            candidate: candidate("五个字的词组"), alternatives: alternatives(["备选一", "备选二"])))
        XCTAssertFalse(CandidateCell.showsInlineAlternatives(
            candidate: candidate("在"), alternatives: alternatives(["再"])))
        XCTAssertFalse(CandidateCell.showsInlineAlternatives(
            candidate: candidate("在"), alternatives: alternatives(["再", "载", "灾", "宰"])))
    }

    func testInlineAlternativesDefaultsOnAndLegacyConfigFallsBack() throws {
        XCTAssertTrue(IMESettings().inlineAlternatives)
        let decoded = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertTrue(decoded.inlineAlternatives)
    }

    func testInlineWidthIsWiderThanBase() {
        let cand = candidate("在")
        let two = alternatives(["再", "载"])
        XCTAssertGreaterThan(
            CandidateCell.width(for: cand, isFirst: true, landscape: false, alternatives: two),
            CandidateCell.width(for: cand, isFirst: true, landscape: false))
    }

    /// 星语词块：单字不应被最小宽度撑出比两字词组更宽的左右留白。
    func testNovaSingleCharChipHasSamePaddingAsTwoCharChip() {
        let font = UIFont.systemFont(ofSize: 17, weight: .medium)
        let shareFont = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let one = NovaChipMetrics.width(text: "斗", share: "100%", font: font, shareFont: shareFont)
        let two = NovaChipMetrics.width(text: "日进", share: "100%", font: font, shareFont: shareFont)
        XCTAssertLessThan(one, two)
        // 单字左右合计留白应约 10pt，不再是最早的 42pt 最小宽带来的约 25pt
        XCTAssertLessThanOrEqual(one, 38)
    }

    func testNovaChipWithoutShareIsNarrowerThanWithShare() {
        let font = UIFont.systemFont(ofSize: 17, weight: .medium)
        let shareFont = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let withShare = NovaChipMetrics.width(text: "斗", share: "100%", font: font, shareFont: shareFont)
        let withoutShare = NovaChipMetrics.width(text: "斗", share: "", font: font, shareFont: shareFont)
        XCTAssertLessThan(withoutShare, withShare)
    }

    // MARK: 星语整句模式短词内联备选

    private func block(_ text: String, altCount: Int) -> IMECandidateBlock {
        let alts = (0..<altCount).map { IMECandidateAlternative(text: "备\($0)", confidence: 0, from: nil) }
        return IMECandidateBlock(text: text, start: 0, end: text.count, confidence: 0,
                                 pinned: false, focused: false, corrected: false,
                                 uncertain: false, alternatives: alts)
    }

    func testNovaShortBlockWithTwoOrThreeAlternativesShowsInline() {
        // 单字 / 2 / 3 / 4 字词，备选 2-3 个，且整句只有一个词块 → 内联常显
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(block: block("的", altCount: 2), blockCount: 1))
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(block: block("你好", altCount: 3), blockCount: 1))
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(block: block("房地产", altCount: 2), blockCount: 1))
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(block: block("春暖花开", altCount: 3), blockCount: 1))
    }

    func testNovaInlineRejectsMultiBlockLongAndSparseDense() {
        // 多词块整句不内联（点词块展开浮层）
        XCTAssertFalse(NovaChipMetrics.showsInlineAlternatives(block: block("的", altCount: 2), blockCount: 2))
        // 5 字以上、备选 1 个或 4 个都不内联
        XCTAssertFalse(NovaChipMetrics.showsInlineAlternatives(block: block("五个字的词组", altCount: 2), blockCount: 1))
        XCTAssertFalse(NovaChipMetrics.showsInlineAlternatives(block: block("的", altCount: 1), blockCount: 1))
        XCTAssertFalse(NovaChipMetrics.showsInlineAlternatives(block: block("的", altCount: 4), blockCount: 1))
    }
}
