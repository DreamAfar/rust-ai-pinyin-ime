import Foundation

/// 键盘往宿主输入框写字的最小接口。
/// 键盘里由 UITextDocumentProxy 包一层实现（见 ProxyTextOutput），测试里用记录型假实现。
protocol TextOutput: AnyObject {
    /// 光标前的文本。系统只给一小段（两三百字），也可能是 nil
    var documentContextBeforeInput: String? { get }
    /// 输入框里当前选中的文字，没有选中时为 nil。键盘扩展只能读宿主已有的选区，复制/剪切靠它。
    var selectedText: String? { get }
    func insertText(_ text: String)
    func deleteBackward()
    /// 移动宿主输入框光标位置（负值向左，正值向右），用于长按空格触控板
    func adjustTextPosition(byCharacterOffset offset: Int)
}

extension TextOutput {
    /// 默认「没有选中」：编辑常用语的缓冲、测试假实现都不需要选区概念
    var selectedText: String? { nil }
}
