import SwiftUI

/// 词库：完整词库下载到哪一步了。
///
/// 完整词库来自雾凇拼音全量词表 + Fcitx5 libime（GPL-3.0），已随键盘扩展一起内置；
/// 这里下载的是更新版本，下好后优先于内置的那份（见 EngineFactory.lexiconSource）。
/// 以前这一栏在首页，和「怎么添加键盘」混在一起；它其实是输入设置，挪到这里。
struct LexiconSettingsView: View {
    @EnvironmentObject private var lexicon: LexiconDownloadManager
    @EnvironmentObject private var network: NetworkMonitor

    var body: some View {
        Form {
            if let release = lexicon.catalog.first {
                Section {
                    row(release)
                        .accessibilityIdentifier("lexiconStatus")
                } header: {
                    Text("完整词库")
                } footer: {
                    Text("完整词库：约 190 万词条（雾凇全量词表 + 100 万二元语法），已随 App 内置，开箱即用；下载更新版本会覆盖内置的这份（\(ByteFormat.string(release.bytes))）。\n"
                         + "基础词库：约 6.5 万词条，基于 Android 拼音输入法词库，随 App 安装。\n"
                         + "内置的完整词库缺失或损坏时退回基础词库。基础词库收词较少，缺少近年的新词和英文词。")
                }
            }
        }
        .navigationTitle("词库")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func cellularNotice(_ release: LexiconRelease) -> some View {
        if network.isExpensive {
            Label("当前是蜂窝网络或个人热点：连上 Wi‑Fi 后会自动下载完整词库（约 \(ByteFormat.string(release.bytes))），也可以点下面的按钮用流量下载。",
                  systemImage: "antenna.radiowaves.left.and.right")
                .font(.footnote)
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func row(_ release: LexiconRelease) -> some View {
        switch lexicon.state(of: release) {
        case .downloaded:
            Label("完整词库已就绪", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .downloading(let received, let total):
            progress("正在下载完整词库", received: received, total: total)
        case .paused(let received, let total):
            VStack(alignment: .leading, spacing: 6) {
                progress("完整词库下载已暂停", received: received, total: total)
                cellularNotice(release)
                Button("继续下载") { lexicon.start(release) }
            }
        case .finishing:
            HStack(spacing: 10) {
                ProgressView()
                Text("正在校验、解压词库")
            }
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 6) {
                Label("完整词库下载失败", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(failure.message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                cellularNotice(release)
                Button("重试") { lexicon.start(release) }
                    .accessibilityIdentifier("lexiconRetry")
            }
        case .notDownloaded:
            VStack(alignment: .leading, spacing: 6) {
                if AppModel.keyboardBundlesFullLexicon {
                    Label("已内置完整词库", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("键盘包里自带完整词库，不下载也能用。下载更新版本会覆盖内置的这份。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("完整词库还没有下载")
                }
                cellularNotice(release)
                Button("下载（约 \(ByteFormat.string(release.bytes))）") { lexicon.start(release) }
                    .accessibilityIdentifier("lexiconDownload")
            }
        }
    }

    private func progress(_ title: String, received: Int64, total: Int64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            ProgressView(value: Double(received), total: Double(max(total, max(received, 1))))
            Text("\(ByteFormat.string(received)) / \(ByteFormat.string(total))")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}
