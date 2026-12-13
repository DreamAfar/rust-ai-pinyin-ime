import Foundation

/// 面向本地非流式离线语音引擎（SenseVoice-Small）的 16 kHz Int16 PCM 安全分段器。
///
/// 设计目标：
/// 1. **内存安全（177 MiB 红线）**：单段严格不超过 `maxChunkSamples`（5.5 秒），将 SenseVoice
///    前向激活峰值稳控在约 75–85 MiB（含键盘常驻约 110 MiB ≪ 177 MiB）；
/// 2. **短句零截断**：5.5 秒以内的常见口语不经过 Silero VAD 硬切，避免丢失开头 200–300 ms 字头；
/// 3. **停顿自然出字**：连续说话中停顿 ≥ 0.48 秒时在静音中点切分，保留两侧约 240 ms 保护边距；
/// 4. **长语音能量谷底切分**：一口气说满 5.5 秒无明显停顿时，在末尾 1.5 秒内寻找最安静的 100 ms 谷底切开；
/// 5. **静音过滤**：纯静音片段不送入推理，防止模型输出孤立标点幻觉（如 `。`）。
struct VoiceAudioChunker {
    static let sampleRate = 16_000
    /// 单次送入模型的硬上限：5.5 秒（88,000 samples ≈ 176 KiB）
    static let maxChunkSamples = Int(5.5 * Double(sampleRate))
    /// 允许触发「停顿出字」的最小累计时长：1.8 秒
    static let minPauseSplitSamples = Int(1.8 * Double(sampleRate))
    /// 判定自然停顿所需的连续低能量时长：0.48 秒
    static let pauseSilenceSamples = Int(0.48 * Double(sampleRate))
    /// 触及硬上限时，回溯寻找最安静谷底的窗口宽度：1.5 秒
    static let valleySearchWindowSamples = Int(1.5 * Double(sampleRate))
    /// 能量窗口长度：100 ms
    static let valleyFrameSamples = Int(0.10 * Double(sampleRate))
    /// 尾段过短（< 150 ms）直接忽略
    static let minFinalSamples = Int(0.15 * Double(sampleRate))

    /// 归一化（/ 32768）静音判定 RMS 阈值
    static let silenceRMSThreshold: Float = 0.012
    /// 判定片段内包含真实人声的最低峰值（约 -34 dBFS）与最低有效 RMS
    static let speechPeakThreshold: Int16 = 600
    static let speechRMSThreshold: Float = 0.004

    private var pending: [Int16] = []

    init() {
        pending.reserveCapacity(Self.maxChunkSamples + 4096)
    }

    var bufferedSampleCount: Int { pending.count }

    /// 追加一段 16 kHz 单声道 Int16 PCM 采样，返回所有已就绪可立即送入 SenseVoice 推理的分段。
    mutating func append(_ samples: [Int16]) -> [[Int16]] {
        guard !samples.isEmpty else { return [] }
        pending.append(contentsOf: samples)

        var ready: [[Int16]] = []

        // 1) 硬上限循环保护：无论一次塞入多少采样，每段都不会超过 maxChunkSamples
        while pending.count >= Self.maxChunkSamples {
            let cut = findLowestEnergyCut(in: pending, limit: Self.maxChunkSamples)
            let segment = Array(pending[0..<cut])
            pending.removeFirst(cut)
            if Self.containsSpeech(segment) {
                ready.append(segment)
            }
        }

        // 2) 自然停顿切分：累计 >= 1.8 秒且末尾持续静音 >= 0.48 秒时在静音中点切分
        if pending.count >= Self.minPauseSplitSamples,
           Self.isTrailingSilence(pending, length: Self.pauseSilenceSamples) {
            let cut = pending.count - (Self.pauseSilenceSamples / 2)
            if cut >= Self.minFinalSamples {
                let prefix = Array(pending[0..<cut])
                if Self.containsSpeech(prefix) {
                    ready.append(prefix)
                    pending.removeFirst(cut)
                } else {
                    // 纯静音积攒太久：保留一小段前导静音即可，避免缓冲区无限拖着死静音
                    let keep = min(pending.count, Self.pauseSilenceSamples / 2)
                    pending.removeFirst(pending.count - keep)
                }
            }
        }

        return ready
    }

    /// 结束收音并冲刷剩余缓冲区。若尾段长度足够且包含真实人声则返回，否则返回 nil。
    mutating func finish() -> [Int16]? {
        guard !pending.isEmpty else { return nil }
        let remaining = pending
        pending.removeAll(keepingCapacity: false)
        guard remaining.count >= Self.minFinalSamples, Self.containsSpeech(remaining) else {
            return nil
        }
        return remaining
    }

    /// 丢弃所有缓冲采样。
    mutating func reset() {
        pending.removeAll(keepingCapacity: false)
    }

    // MARK: - 文本拼接与过滤

    /// 过滤模型在静音/噪声下可能产出的纯标点输出（如单个 `。` 或 `,`）。
    static func isMeaningfulTranscript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                return true
            }
            return CharacterSet.alphanumerics.contains(scalar)
        }
    }

    /// 拼接多段 SenseVoice 转写结果：相邻两段均为英文/数字边界时补一个空格，中文边界直接拼接。
    static func joinSegments(_ segments: [String]) -> String {
        var result = ""
        for raw in segments {
            let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isMeaningfulTranscript(piece) else { continue }
            if !result.isEmpty,
               let last = result.unicodeScalars.last,
               let first = piece.unicodeScalars.first,
               isASCIIAlnum(last),
               isASCIIAlnum(first) {
                result.append(" ")
            }
            result.append(piece)
        }
        return result
    }

    // MARK: - 能量分析

    static func containsSpeech(_ samples: [Int16]) -> Bool {
        guard !samples.isEmpty else { return false }
        var maxPeak: Int32 = 0
        var sumSq: Double = 0
        for s in samples {
            let absVal = abs(Int32(s))
            if absVal > maxPeak { maxPeak = absVal }
            let norm = Double(s) / 32768.0
            sumSq += norm * norm
        }
        guard maxPeak >= Int32(speechPeakThreshold) else { return false }
        let rms = Float(sqrt(sumSq / Double(samples.count)))
        return rms >= speechRMSThreshold
    }

    private static func isTrailingSilence(_ samples: [Int16], length: Int) -> Bool {
        guard samples.count >= length, length > 0 else { return false }
        let start = samples.count - length
        let subFrame = 640 // 40 ms
        var offset = start
        while offset < samples.count {
            let end = min(offset + subFrame, samples.count)
            if rms(samples, start: offset, end: end) >= silenceRMSThreshold {
                return false
            }
            offset = end
        }
        return true
    }

    /// 在 `[limit - valleySearchWindowSamples, limit]` 中找平均能量最低的 100 ms 窗口中点。
    private func findLowestEnergyCut(in samples: [Int16], limit: Int) -> Int {
        let windowStart = max(Self.minFinalSamples, limit - Self.valleySearchWindowSamples)
        let frame = Self.valleyFrameSamples
        let step = frame / 2
        guard limit - windowStart >= frame else { return limit }

        var bestCut = limit
        var bestRMS = Float.greatestFiniteMagnitude
        var pos = windowStart
        while pos + frame <= limit {
            let e = Self.rms(samples, start: pos, end: pos + frame)
            if e < bestRMS {
                bestRMS = e
                bestCut = pos + frame / 2
            }
            pos += step
        }
        return bestCut
    }

    private static func rms(_ samples: [Int16], start: Int, end: Int) -> Float {
        let count = end - start
        guard count > 0 else { return 0 }
        var sumSq: Double = 0
        for i in start..<end {
            let norm = Double(samples[i]) / 32768.0
            sumSq += norm * norm
        }
        return Float(sqrt(sumSq / Double(count)))
    }

    private static func isASCIIAlnum(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x30...0x39).contains(v) || (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
    }
}
