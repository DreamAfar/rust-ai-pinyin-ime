import UIKit

/// 手指按在行 / 格子上也能拖动滚动的 UIScrollView。
///
/// `UIScrollView` 默认**不取消**落在 `UIControl` 上的触摸：候选格、剪贴板行、常用语行、
/// 快捷设置磁贴全是 `UIControl`（要它们自己的点按 / 高亮），而它们又几乎铺满整块滚动区 ——
/// 于是手指永远落在某个 `UIControl` 上，一拖就被它吃掉，滚动永远起不来。
/// 表现是「这个列表划不动」，而不是「滚不动」：点在行与行之间的缝上反而能滚。
///
/// 覆盖 `touchesShouldCancel(in:)` 返回 true 之后，拖动超过阈值时滚动视图会取消那个
/// `UIControl` 的触摸，正常接管成滚动；轻点（没超过阈值）仍然照常触发点按。
final class TouchCancellingScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}
