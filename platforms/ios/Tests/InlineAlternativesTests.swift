import XCTest

/// 短词常显备选的显示条件与宽度：经典候选栏仍只给 1-4 字、备选 2-3 个时展开；
/// 星语整句模式放宽为有备选即内联，按词长封顶（默认首选 + 备选合计 8 / 7 / 5 / 4 个，即备选 7 / 6 / 4 / 3 个）。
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

    func testNovaShortBlockWithPoolShowsInline() {
        // 单字 / 2 / 3 / 4 字词：整句只有一个词块、池里至少 1 项即内联常显
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(textLength: 1, blockCount: 1, poolCount: 1))
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(textLength: 2, blockCount: 1, poolCount: 1))
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(textLength: 3, blockCount: 1, poolCount: 4))
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(textLength: 4, blockCount: 1, poolCount: 3))
    }

    func testNovaInlineRejectsMultiBlockLongAndEmptyPool() {
        // 多词块整句不内联（点词块展开浮层）
        XCTAssertFalse(NovaChipMetrics.showsInlineAlternatives(textLength: 1, blockCount: 2, poolCount: 2))
        // 5 字以上、池里没有备选都不内联
        XCTAssertFalse(NovaChipMetrics.showsInlineAlternatives(textLength: 5, blockCount: 1, poolCount: 2))
        XCTAssertFalse(NovaChipMetrics.showsInlineAlternatives(textLength: 1, blockCount: 1, poolCount: 0))
    }

    // MARK: 整段输入同时是英文词时的候选表备选池（小鹤 ios → iOS + 戳死/戳伤/啜菽）

    func testNovaInlinePoolFillsChineseForWholeInputEnglish() {
        let ios = [candidate("iOS"), candidate("戳死"), candidate("戳伤"), candidate("啜菽")]
        XCTAssertTrue(NovaInlinePool.hasWholeInputAsciiCandidate(rawInput: "ios", candidates: ios))
        // 英文是首选时，备选是候选表里的中文读法（顺序照引擎）
        XCTAssertEqual(NovaInlinePool.candidates(ios).map(\.text), ["戳死", "戳伤", "啜菽"])
        XCTAssertEqual(NovaInlinePool.candidates(ios).map(\.index), [1, 2, 3])

        // 中文词频更高、英文落到备选：英文自动出现在备选第一位，不需要额外搬运
        let chineseTop = [candidate("戳死"), candidate("iOS"), candidate("戳伤")]
        XCTAssertTrue(NovaInlinePool.hasWholeInputAsciiCandidate(rawInput: "ios", candidates: chineseTop))
        XCTAssertEqual(NovaInlinePool.candidates(chineseTop).map(\.text), ["iOS", "戳伤"])

        // 纯英文多候选：与 PC 候选表一致，全显示
        let rust = [candidate("Rust"), candidate("rustic"), candidate("rusty"), candidate("rust")]
        XCTAssertTrue(NovaInlinePool.hasWholeInputAsciiCandidate(rawInput: "rust", candidates: rust))
        XCTAssertEqual(NovaInlinePool.candidates(rust).map(\.text), ["rustic", "rusty", "rust"])

        // 与整段输入无关的编码不受影响（保持原有词块备选口径）
        XCTAssertFalse(NovaInlinePool.hasWholeInputAsciiCandidate(rawInput: "nihao", candidates: ios))
        XCTAssertFalse(NovaInlinePool.hasWholeInputAsciiCandidate(rawInput: nil, candidates: ios))
        XCTAssertEqual(NovaInlinePool.candidates([]).count, 0)
        // 与首选同文的重复候选不再进备选
        XCTAssertEqual(NovaInlinePool.candidates([candidate("iOS"), candidate("iOS"), candidate("戳死")]).map(\.text),
                       ["戳死"])
    }

    func testNovaInlineAlternativeLimitByTextLength() {
        // 默认首选 + 备选合计 8 / 7 / 5 / 4 个 → 备选上限 7 / 6 / 4 / 3 个
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 1), 7)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 2), 6)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 3), 4)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 4), 3)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 0), 0)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 5), 0)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeTotal(forTextLength: 1), 8)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeTotal(forTextLength: 2), 7)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeTotal(forTextLength: 3), 5)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeTotal(forTextLength: 4), 4)
    }

    func testNovaInlineTotalsFollowSettingsAndOneDisablesInline() {
        var custom = IMESettings()
        custom.novaInlineSingleTotal = 10
        custom.novaInlineDoubleTotal = 3
        custom.novaInlineTripleTotal = 1
        custom.novaInlineQuadTotal = 6
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 1, settings: custom), 9)
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 2, settings: custom), 2)
        // 合计 1 表示只显示首选、该词长不内联
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 3, settings: custom), 0)
        XCTAssertFalse(NovaChipMetrics.showsInlineAlternatives(
            textLength: 3, blockCount: 1, poolCount: 4, settings: custom))
        XCTAssertEqual(NovaChipMetrics.inlineAlternativeLimit(forTextLength: 4, settings: custom), 5)
        XCTAssertTrue(NovaChipMetrics.showsInlineAlternatives(
            textLength: 4, blockCount: 1, poolCount: 3, settings: custom))
    }

    func testNovaInlineAndProbabilitySettingsDecodeClampAndRoundTrip() throws {
        let legacy = try JSONDecoder().decode(IMESettings.self, from: Data("{}".utf8))
        XCTAssertTrue(legacy.showCandidateProbability)
        XCTAssertEqual(legacy.novaInlineSingleTotal, 8)
        XCTAssertEqual(legacy.novaInlineDoubleTotal, 7)
        XCTAssertEqual(legacy.novaInlineTripleTotal, 5)
        XCTAssertEqual(legacy.novaInlineQuadTotal, 4)

        let high = try JSONDecoder().decode(
            IMESettings.self,
            from: Data("{\"novaInlineSingleTotal\":99,\"novaInlineDoubleTotal\":99,\"novaInlineTripleTotal\":99,\"novaInlineQuadTotal\":99}".utf8))
        XCTAssertEqual(high.novaInlineSingleTotal, IMESettings.novaInlineTotalRange.upperBound)
        XCTAssertEqual(high.novaInlineDoubleTotal, IMESettings.novaInlineTotalRange.upperBound)
        XCTAssertEqual(high.novaInlineTripleTotal, IMESettings.novaInlineTotalRange.upperBound)
        XCTAssertEqual(high.novaInlineQuadTotal, IMESettings.novaInlineTotalRange.upperBound)

        let low = try JSONDecoder().decode(
            IMESettings.self,
            from: Data("{\"novaInlineSingleTotal\":0,\"novaInlineDoubleTotal\":-3,\"novaInlineTripleTotal\":\"x\",\"novaInlineQuadTotal\":true}".utf8))
        XCTAssertEqual(low.novaInlineSingleTotal, IMESettings.novaInlineTotalRange.lowerBound)
        XCTAssertEqual(low.novaInlineDoubleTotal, IMESettings.novaInlineTotalRange.lowerBound)
        // 类型读不懂的字段回退默认值
        XCTAssertEqual(low.novaInlineTripleTotal, 5)
        XCTAssertEqual(low.novaInlineQuadTotal, 4)

        var custom = IMESettings()
        custom.showCandidateProbability = false
        custom.novaInlineSingleTotal = 6
        custom.novaInlineDoubleTotal = 5
        custom.novaInlineTripleTotal = 3
        custom.novaInlineQuadTotal = 2
        let decoded = try JSONDecoder().decode(IMESettings.self, from: JSONEncoder().encode(custom))
        XCTAssertFalse(decoded.showCandidateProbability)
        XCTAssertEqual(decoded.novaInlineSingleTotal, 6)
        XCTAssertEqual(decoded.novaInlineDoubleTotal, 5)
        XCTAssertEqual(decoded.novaInlineTripleTotal, 3)
        XCTAssertEqual(decoded.novaInlineQuadTotal, 2)
    }
}
