import AVFAudio
import Darwin
import Foundation
import XCTest

final class VoiceAudioChunkerTests: XCTestCase {
    private func makeTone(seconds: Double, amplitude: Int16 = 6000, freqHz: Double = 440) -> [Int16] {
        let count = Int(seconds * Double(VoiceAudioChunker.sampleRate))
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / Double(VoiceAudioChunker.sampleRate)
            samples[i] = Int16(Double(amplitude) * sin(2.0 * .pi * freqHz * t))
        }
        return samples
    }

    private func makeSilence(seconds: Double) -> [Int16] {
        [Int16](repeating: 0, count: Int(seconds * Double(VoiceAudioChunker.sampleRate)))
    }

    func testShortUtteranceIsNotSplitUntilFinish() {
        var chunker = VoiceAudioChunker()
        let speech = makeTone(seconds: 3.2)

        let mid = chunker.append(speech)
        XCTAssertTrue(mid.isEmpty, "5.5 秒以内连续短句不应提前切分，避免截断字头")

        let tail = chunker.finish()
        XCTAssertEqual(tail?.count, speech.count)
        XCTAssertEqual(chunker.bufferedSampleCount, 0)
    }

    func testPauseAfterSpeechSplitsAtSilenceMidpointWithPadding() {
        var chunker = VoiceAudioChunker()
        let speech = makeTone(seconds: 2.0)
        let silence = makeSilence(seconds: 0.60)

        let first = chunker.append(speech)
        XCTAssertTrue(first.isEmpty)

        let ready = chunker.append(silence)
        XCTAssertEqual(ready.count, 1, "说完 >=1.8 秒且停顿 >=0.48 秒时应自动切分出字")
        // 切点应在末尾静音中点附近，给第一段留出保护尾白，也给下一段留出前导静音
        XCTAssertGreaterThan(ready[0].count, speech.count)
        XCTAssertLessThan(ready[0].count, speech.count + silence.count)
        XCTAssertGreaterThan(chunker.bufferedSampleCount, 0)
        XCTAssertNil(chunker.finish(), "剩余纯静音段不应触发推理")
    }

    func testContinuousLongSpeechSplitsAtLowestEnergyValleyWithinHardCap() {
        var chunker = VoiceAudioChunker()
        // 4.6s 强语音 + 0.3s 极低谷底 + 2.1s 强语音（共 7.0s，超过 5.5s 硬上限）
        let part1 = makeTone(seconds: 4.6, amplitude: 8000)
        let valley = makeTone(seconds: 0.3, amplitude: 300)
        let part2 = makeTone(seconds: 2.1, amplitude: 8000)
        let full = part1 + valley + part2

        let ready = chunker.append(full)
        XCTAssertEqual(ready.count, 1)
        XCTAssertLessThanOrEqual(ready[0].count, VoiceAudioChunker.maxChunkSamples)
        // 切点应落在 4.6s..4.9s 的低能量谷底内
        let cutSeconds = Double(ready[0].count) / Double(VoiceAudioChunker.sampleRate)
        XCTAssertGreaterThanOrEqual(cutSeconds, 4.55)
        XCTAssertLessThanOrEqual(cutSeconds, 4.95)

        let tail = chunker.finish()
        XCTAssertNotNil(tail)
        XCTAssertEqual((ready[0].count) + (tail?.count ?? 0), full.count)
    }

    func testPureSilenceIsDroppedOnAppendAndFinish() {
        var chunker = VoiceAudioChunker()
        let ready = chunker.append(makeSilence(seconds: 7.0))
        XCTAssertTrue(ready.isEmpty)
        XCTAssertNil(chunker.finish())
    }

    func testJoinSegmentsAndMeaningfulTranscriptFilter() {
        XCTAssertFalse(VoiceAudioChunker.isMeaningfulTranscript(""))
        XCTAssertFalse(VoiceAudioChunker.isMeaningfulTranscript("。"))
        XCTAssertFalse(VoiceAudioChunker.isMeaningfulTranscript(" ，！？ "))
        XCTAssertTrue(VoiceAudioChunker.isMeaningfulTranscript("好。"))
        XCTAssertTrue(VoiceAudioChunker.isMeaningfulTranscript("OK"))

        XCTAssertEqual(
            VoiceAudioChunker.joinSegments(["今天下午开会，", "。", "记得带电脑。"]),
            "今天下午开会，记得带电脑。"
        )
        XCTAssertEqual(
            VoiceAudioChunker.joinSegments(["hello", "world"]),
            "hello world"
        )
        XCTAssertEqual(
            VoiceAudioChunker.joinSegments(["这是", "iPhone", "测试"]),
            "这是iPhone测试"
        )
    }

    func testIMESettingsVoiceASRModeDefaultsAndRoundTrips() throws {
        // 旧版 JSON 不包含 voiceASRMode 时应平滑回退为 .apple
        let legacyJSON = Data(#"{"aiMode":"local","voiceInput":true}"#.utf8)
        let legacy = try JSONDecoder().decode(IMESettings.self, from: legacyJSON)
        XCTAssertEqual(legacy.voiceASRMode, .apple)

        // 未知值不应破坏整份设置，自动回退为 .apple
        let unknownJSON = Data(#"{"aiMode":"local","voiceASRMode":"future_engine"}"#.utf8)
        let unknown = try JSONDecoder().decode(IMESettings.self, from: unknownJSON)
        XCTAssertEqual(unknown.aiMode, .local)
        XCTAssertEqual(unknown.voiceASRMode, .apple)

        // 正常写入与读回 .senseVoice
        var settings = IMESettings()
        settings.voiceASRMode = .senseVoice
        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(IMESettings.self, from: encoded)
        XCTAssertEqual(decoded.voiceASRMode, .senseVoice)
    }

    func testVoiceASRModelCatalogMetadataIsComplete() {
        let model = VoiceASRModelCatalog.defaultModel
        XCTAssertEqual(model.id, "sensevoice-small-q4k")
        XCTAssertEqual(model.bytes, 182_278_688)
        XCTAssertEqual(model.sha256?.count, 64)
        XCTAssertEqual(model.installedBytes, model.bytes)
        XCTAssertFalse(model.isXZCompressed)
        XCTAssertTrue(model.fileName.hasSuffix(".gguf"))
    }

    func testRealSenseVoiceGGUFEndToEndIfModelProvided() throws {
        guard let modelPath = ProcessInfo.processInfo.environment["IME_SENSEVOICE_TEST_MODEL"],
              !modelPath.isEmpty,
              FileManager.default.fileExists(atPath: modelPath) else {
            throw XCTSkip("未设置 IME_SENSEVOICE_TEST_MODEL，跳过真 GGUF SenseVoice 端到端测试")
        }

        // 动态加载嵌入的 AIPinyinAux.framework，验证对外 C 符号 ime_sv_* 在模拟器 arm64 上可端到端转写
        _ = AuxBridgeLoader.shared()
        typealias LoadFn = @convention(c) (UnsafePointer<CChar>, Int32) -> UnsafeMutableRawPointer?
        typealias FreeFn = @convention(c) (UnsafeMutableRawPointer?) -> Void
        typealias TranscribeFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<Int16>, Int32, UnsafePointer<CChar>?, Int32) -> UnsafeMutablePointer<CChar>?
        typealias FreeStrFn = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void

        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        let loadSym = try XCTUnwrap(dlsym(rtldDefault, "ime_sv_load"))
        let freeSym = try XCTUnwrap(dlsym(rtldDefault, "ime_sv_free"))
        let transSym = try XCTUnwrap(dlsym(rtldDefault, "ime_sv_transcribe_pcm16"))
        let freeStrSym = try XCTUnwrap(dlsym(rtldDefault, "ime_sv_free_string"))

        let svLoad = unsafeBitCast(loadSym, to: LoadFn.self)
        let svFree = unsafeBitCast(freeSym, to: FreeFn.self)
        let svTranscribe = unsafeBitCast(transSym, to: TranscribeFn.self)
        let svFreeStr = unsafeBitCast(freeStrSym, to: FreeStrFn.self)

        let bundle = Bundle(for: type(of: self))
        let wavURL = try XCTUnwrap(
            bundle.url(forResource: "voice_zh_16k", withExtension: "wav", subdirectory: "Fixtures")
                ?? bundle.url(forResource: "voice_zh_16k", withExtension: "wav")
        )
        let file = try AVAudioFile(forReading: wavURL)
        let targetFmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let fc = AVAudioFrameCount(file.length)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: fc))
        try file.read(into: buf)
        let pcm: [Int16]
        if file.processingFormat == targetFmt, let p = buf.int16ChannelData?[0] {
            pcm = Array(UnsafeBufferPointer(start: p, count: Int(buf.frameLength)))
        } else {
            let conv = try XCTUnwrap(AVAudioConverter(from: file.processingFormat, to: targetFmt))
            let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: fc + 32))
            var fed = false
            conv.convert(to: out, error: nil) { _, st in
                if fed { st.pointee = .endOfStream; return nil }
                fed = true; st.pointee = .haveData; return buf
            }
            let p = try XCTUnwrap(out.int16ChannelData?[0])
            pcm = Array(UnsafeBufferPointer(start: p, count: Int(out.frameLength)))
        }

        let handle = try XCTUnwrap(modelPath.withCString { svLoad($0, 1) }, "加载 SenseVoice GGUF 失败")
        defer { svFree(handle) }

        let rawPtr = pcm.withUnsafeBufferPointer { bufPtr in
            "auto".withCString { langPtr in
                svTranscribe(handle, bufPtr.baseAddress!, Int32(bufPtr.count), langPtr, 4)
            }
        }
        let cStr = try XCTUnwrap(rawPtr, "SenseVoice 转写返回空指针")
        defer { svFreeStr(cStr) }
        let transcript = VoiceTextNormalizer.normalize(String(cString: cStr))
        XCTAssertTrue(transcript.contains("糊涂"), "SenseVoice 端到端转写应包含「糊涂」，实际：\(transcript)")
        XCTAssertTrue(transcript.contains("公司开会"), "SenseVoice 端到端转写应包含「公司开会」，实际：\(transcript)")
    }
}
