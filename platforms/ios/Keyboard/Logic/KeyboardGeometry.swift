import CoreGraphics
import Foundation

/// 折叠屏姿态判定（不依赖 UIKit，便于单元测试覆盖各机型与姿态）
enum KeyboardPosture {
    /// 判断当前是否处于折叠屏展开内屏（如 iPhone Duo）：
    /// - iPhone Duo 展开内屏：默认书本态 `951×669pt`、旋转 90° 后 `669×951pt`，横纵 SizeClass 均为 `.regular`；
    /// - iPhone Duo 合盖外屏竖屏：`466×678pt`（`compact × regular`），保持常规单块键盘；
    /// - 直板机与合盖外屏横屏：`verticalSizeClass == .compact`，走紧凑横屏布局；
    /// - 兜底：若宿主应用未升级新 SDK 上报 `regular` 横向 SizeClass，但在非紧凑竖高下宽度已达 `≥ 580pt`，同样视作展开内屏。
    static func isUnfolded(horizontalIsRegular: Bool, verticalIsCompact: Bool, width: CGFloat) -> Bool {
        if verticalIsCompact {
            return false
        }
        if horizontalIsRegular {
            return true
        }
        return width >= 580
    }
}

/// 按键排布：给定键位和可用区域，算出每个键的可见框和触摸框。
/// 触摸框把键之间的缝也分给相邻的键，手指落在缝里也有反应。
enum KeyboardGeometry {
    struct Metrics: Equatable {
        /// 左右边距（横屏时再加上安全区）
        var sideInset: CGFloat
        /// 键与键的水平间距
        var gap: CGFloat
        /// 上下两行键之间的间距
        var rowGap: CGFloat

        // 行距的默认值。KeyboardView 实际按行高的两成取（竖屏行高 54 时 11、横屏 40 时 8），
        // 键高约占行高的八成，和系统键盘相近（54 里键高 42）
        static let portrait = Metrics(sideInset: 3, gap: 6, rowGap: 11)
        static let landscape = Metrics(sideInset: 3, gap: 6, rowGap: 8)
    }

    struct SplitMetrics: Equatable {
        /// 左右半区离屏幕边缘（扣除安全区后）的外边距
        var outerInset: CGFloat = 8
        /// 半区内部左右内边距（半区底板边缘到键帽的距离）
        var bankPadding: CGFloat = 6
        /// 键与键的水平间距
        var gap: CGFloat = 6
        /// 上下两行键之间的间距
        var rowGap: CGFloat = 10
        /// 单侧半区最大宽度（避免在 951pt 书本展开态下把键拉得过宽导致拇指够不到内侧键）
        var maxBankWidth: CGFloat = 336
        /// 左右半区之间的最小空白中缝宽度（避开折叠中轴折痕）
        var minCenterGap: CGFloat = 72
        /// 内侧边缘键向中缝延伸的容错触摸宽度
        var innerTouchSlop: CGFloat = 14
        /// 非对称左右安全区（iPhone Duo 铰链与屏下角落镜头可能导致左右安全区不对称）
        var leftSafeInset: CGFloat = 0
        var rightSafeInset: CGFloat = 0
    }

    struct KeyFrame: Equatable {
        let row: Int
        let index: Int
        let frame: CGRect
        let touchFrame: CGRect
    }

    struct SplitLayoutResult: Equatable {
        let leftBankFrame: CGRect
        let rightBankFrame: CGRect
        let frames: [KeyFrame]
    }

    /// 一个字母键宽：第一行十个键刚好排满
    static func unitWidth(totalWidth: CGFloat, metrics: Metrics) -> CGFloat {
        max(1, (totalWidth - 2 * metrics.sideInset - 9 * metrics.gap) / 10)
    }

    /// 分离键盘单侧半区的一个字母键宽：每侧第一行五个键刚好排满
    static func splitUnitWidth(bankWidth: CGFloat, metrics: SplitMetrics) -> CGFloat {
        max(1, (bankWidth - 2 * metrics.bankPadding - 4 * metrics.gap) / 5)
    }

    static func layout(rows: [[KeySpec]], in bounds: CGRect, metrics: Metrics) -> [KeyFrame] {
        guard !rows.isEmpty, bounds.width > 0, bounds.height > 0 else { return [] }
        let unit = unitWidth(totalWidth: bounds.width, metrics: metrics)
        let pitch = bounds.height / CGFloat(rows.count)
        let keyHeight = max(1, pitch - metrics.rowGap)
        var result: [KeyFrame] = []

        for (r, row) in rows.enumerated() {
            let rowTop = bounds.minY + CGFloat(r) * pitch
            let widths = keyWidths(row, totalWidth: bounds.width, sideInset: metrics.sideInset, gap: metrics.gap, unit: unit)
            let used = widths.reduce(0, +) + CGFloat(max(0, row.count - 1)) * metrics.gap
            // 没有弹性键的行（如第二行字母）居中
            var x = bounds.minX + max(metrics.sideInset, (bounds.width - used) / 2)
            if row.contains(where: { $0.width == .flexible }) { x = bounds.minX + metrics.sideInset }

            for (i, width) in widths.enumerated() {
                let frame = CGRect(x: x, y: rowTop + metrics.rowGap / 2, width: width, height: keyHeight)
                // 触摸框：左右各分一半缝；行首行尾的键一直延伸到边上
                let left = i == 0 ? bounds.minX : x - metrics.gap / 2
                let right = i == widths.count - 1 ? bounds.maxX : x + width + metrics.gap / 2
                let touch = CGRect(x: left, y: rowTop, width: right - left, height: pitch)
                result.append(KeyFrame(row: r, index: i, frame: frame, touchFrame: touch))
                x += width + metrics.gap
            }
        }
        return result
    }

    /// 折叠屏展开态两侧分离排布：左半区贴紧左侧安全区、右半区贴紧右侧安全区，中间留出中缝供拇指舒展。
    static func layoutSplit(rows: [SplitRowSpec], in bounds: CGRect, metrics: SplitMetrics) -> SplitLayoutResult {
        guard !rows.isEmpty, bounds.width > 0, bounds.height > 0 else {
            return SplitLayoutResult(leftBankFrame: .zero, rightBankFrame: .zero, frames: [])
        }
        let leftOriginX = bounds.minX + metrics.leftSafeInset + metrics.outerInset
        let rightMaxX = bounds.maxX - metrics.rightSafeInset - metrics.outerInset
        let usableWidth = max(1, rightMaxX - leftOriginX)
        let minValley = min(usableWidth * 0.45, max(metrics.minCenterGap, (usableWidth * 0.12).rounded()))
        let bankWidth = max(60, min(metrics.maxBankWidth, floor((usableWidth - minValley) / 2)))

        let plateTop = bounds.minY + 2
        let plateHeight = max(0, bounds.height - 4)
        let leftBank = CGRect(x: leftOriginX, y: plateTop, width: bankWidth, height: plateHeight)
        let rightBank = CGRect(x: max(leftBank.maxX, rightMaxX - bankWidth), y: plateTop, width: bankWidth, height: plateHeight)
        let valleyMidX = (leftBank.maxX + rightBank.minX) / 2

        let unit = splitUnitWidth(bankWidth: bankWidth, metrics: metrics)
        let pitch = bounds.height / CGFloat(rows.count)
        let keyHeight = max(1, pitch - metrics.rowGap)
        var result: [KeyFrame] = []

        for (r, splitRow) in rows.enumerated() {
            let rowTop = bounds.minY + CGFloat(r) * pitch

            // 左半区（index: 0 ..< left.count）
            let leftWidths = keyWidths(
                splitRow.left,
                totalWidth: leftBank.width,
                sideInset: metrics.bankPadding,
                gap: metrics.gap,
                unit: unit,
                minFlexibleUnitRatio: 0.9
            )
            let leftUsed = leftWidths.reduce(0, +) + CGFloat(max(0, splitRow.left.count - 1)) * metrics.gap
            var lx = leftBank.minX + max(metrics.bankPadding, (leftBank.width - leftUsed) / 2)
            if splitRow.left.contains(where: { $0.width == .flexible }) {
                lx = leftBank.minX + metrics.bankPadding
            }
            for (i, width) in leftWidths.enumerated() {
                let frame = CGRect(x: lx, y: rowTop + metrics.rowGap / 2, width: width, height: keyHeight)
                let touchLeft = i == 0 ? bounds.minX : lx - metrics.gap / 2
                let touchRight = i == leftWidths.count - 1
                    ? min(valleyMidX, leftBank.maxX + metrics.innerTouchSlop)
                    : lx + width + metrics.gap / 2
                let touch = CGRect(x: touchLeft, y: rowTop, width: max(0, touchRight - touchLeft), height: pitch)
                result.append(KeyFrame(row: r, index: i, frame: frame, touchFrame: touch))
                lx += width + metrics.gap
            }

            // 右半区（index: left.count ..< left.count + right.count）
            let rightWidths = keyWidths(
                splitRow.right,
                totalWidth: rightBank.width,
                sideInset: metrics.bankPadding,
                gap: metrics.gap,
                unit: unit,
                minFlexibleUnitRatio: 0.9
            )
            let rightUsed = rightWidths.reduce(0, +) + CGFloat(max(0, splitRow.right.count - 1)) * metrics.gap
            var rx = rightBank.minX + max(metrics.bankPadding, (rightBank.width - rightUsed) / 2)
            if splitRow.right.contains(where: { $0.width == .flexible }) {
                rx = rightBank.minX + metrics.bankPadding
            }
            let baseIndex = splitRow.left.count
            for (i, width) in rightWidths.enumerated() {
                let frame = CGRect(x: rx, y: rowTop + metrics.rowGap / 2, width: width, height: keyHeight)
                let touchLeft = i == 0
                    ? max(valleyMidX, rightBank.minX - metrics.innerTouchSlop)
                    : rx - metrics.gap / 2
                let touchRight = i == rightWidths.count - 1 ? bounds.maxX : rx + width + metrics.gap / 2
                let touch = CGRect(x: touchLeft, y: rowTop, width: max(0, touchRight - touchLeft), height: pitch)
                result.append(KeyFrame(row: r, index: baseIndex + i, frame: frame, touchFrame: touch))
                rx += width + metrics.gap
            }
        }

        return SplitLayoutResult(leftBankFrame: leftBank, rightBankFrame: rightBank, frames: result)
    }

    private static func keyWidths(_ row: [KeySpec],
                                  totalWidth: CGFloat,
                                  sideInset: CGFloat,
                                  gap: CGFloat,
                                  unit: CGFloat,
                                  minFlexibleUnitRatio: CGFloat = 1.0) -> [CGFloat] {
        let gaps = CGFloat(max(0, row.count - 1)) * gap
        var fixed: CGFloat = 0
        var flexibleCount = 0
        for spec in row {
            switch spec.width {
            case .unit(let u): fixed += u * unit
            case .flexible: flexibleCount += 1
            }
        }
        let remaining = totalWidth - 2 * sideInset - gaps - fixed
        let flexible = flexibleCount > 0 ? max(unit * minFlexibleUnitRatio, remaining / CGFloat(flexibleCount)) : 0
        return row.map { spec in
            switch spec.width {
            case .unit(let u): return u * unit
            case .flexible: return flexible
            }
        }
    }
}

/// 按键区的纯触摸状态机：支持多指连打提前提交、上划选数字/标点、滑回取消上划、横向滑向邻键换键、长按空格触控板移动光标。
/// 不依赖 UIKit，方便直接对坐标序列做单元测试。
struct KeyboardTouchTracker {
    /// 落在所有 touchFrame 之外（如分离键盘中间的空白折痕区）时的最大吸附距离（pt）：
    /// 保留键帽边缘微偏容错，同时避免手指误碰宽幅中缝空白区时触发远处的按键
    static let maxFallbackSnapDistance: CGFloat = 28
    /// 长按空格尚未激活触控板前允许的微移阈值（pt）：横向宽容拇指肚自然滚动（18pt），纵向严控跨行误滑（14pt）
    static let trackpadCancelDistanceX: CGFloat = 18
    static let trackpadCancelDistanceY: CGFloat = 14
    /// 空格上横向划动**立即**进入光标模式的位移阈值（pt）。
    /// 比长按的取消阈值小一点：手指一横着走就进，不用先等 0.35s 长按计时器。
    /// 但不能太小：快速连打时空格键上一点横向滚动很常见，10pt 就会把一次空格点按吞成触控板、
    /// 期间其它手指按下的字母还会被整段忽略（用户感觉「按了没反应」）。14pt 仍是一横就进
    static let trackpadSlideActivateDistance: CGFloat = 14
    /// 空格横划判向要求的横向优势（横向至少是纵向的 1.6 倍），避免斜着带一点横移就进触控板
    static let trackpadSlideHorizontalRatio: CGFloat = 1.6
    /// 字母键上划 / 下划判向要求的纵向优势：纵向位移至少是横向的 1.5 倍。
    /// 否则从一行斜着滑向上一行的键（如 c → d，纵向 / 横向约 1.3）会被误判成上划标点，换键失败
    static let swipeVerticalDominanceRatio: CGFloat = 1.5
    /// 触控板模式下横向每滑动多少 pt 移动一格光标（空闲态逐字，组合态由 KeyboardView 放宽为按音节步进）
    static let defaultTrackpadStepWidth: CGFloat = 10

    /// 删除键按住后横向滑多少 pt 进入「滑动删除」（不到这个位移仍算普通长按连删）
    static let deleteSlideActivateDistance: CGFloat = 12
    /// 滑动删除的基准灵敏度：每滑这么多 pt 删一个字。
    /// 取 10pt 是因为删除键贴在右边缘，往右滑只有四十来 pt 的余量，太粗的话根本还不回几个字
    static let deleteSlideStepWidth: CGFloat = 10
    /// 删除键竖向滑多少（相对键高）触发上滑清空 / 下滑撤销
    static let deleteVerticalActivateRatio: CGFloat = 0.45
    /// 滑动速度对删除量的放大上限：同样一段位移，划得越快删得越多
    static let deleteSlideMaxBoost: CGFloat = 2.5
    /// 低于这个速度（pt/s）不加速，到这个速度吃满放大倍数
    static let deleteSlideBoostStartSpeed: CGFloat = 500
    static let deleteSlideBoostFullSpeed: CGFloat = 2200
    /// 一次触摸事件里最多还原几个字。还原不加速，再加这道上限，避免手指一抖吐出好几个字
    static let deleteSlideMaxRestorePerEvent = 2

    struct Preview: Equatable {
        let keyIndex: Int
        let action: KeyAction
    }

    struct Outcome: Equatable {
        var didTouchDown = false
        var triggered: [KeyAction] = []
        var preview: Preview? = nil
        var hidePreview = false
        var forwardGlobe = false
        var startBackspaceRepeat = false
        var stopBackspaceRepeat = false
        var startSpaceTrackpad = false
        var cancelSpaceTrackpad = false
        var trackpadActivated = false
        var trackpadEnded = false
        var trackpadCursorDelta = 0
        /// 删除键横向滑动：正数还原（右滑）、负数删除（左滑），单位是字符
        var deleteSteps = 0
        /// 刚进入横向滑动删除（用于触感提示、停掉长按连删）
        var deleteSlideBegan = false
        /// 删除键上滑：清空拼音组合与输入框内容
        var clearAll = false
        /// 删除键下滑：撤销刚才删除 / 清空的内容
        var undoAll = false
        /// 删除手势结束（抬手），调用方据此结束撤销批次
        var deleteSessionEnded = false
        /// 空格弧滑：本帧确认了左右手方向，调用方据此弹出扇形菜单
        var arcFanActivatedSide: SpaceArcFanSide? = nil
        /// 空格弧滑进行中（含刚确认那一帧）：本帧的触点，供命中与高亮
        var arcFanPoint: CGPoint? = nil
        /// 空格弧滑的起手点（按下空格处），横屏据此定位扇形圆心
        var arcFanStart: CGPoint? = nil
        /// 空格弧滑当前方向（每帧都带，调用方据此重画）
        var arcFanActiveSide: SpaceArcFanSide? = nil
        /// 空格弧滑抬手：调用方据此执行命中格的动作并收起菜单
        var arcFanEndedSide: SpaceArcFanSide? = nil
    }

    /// 删除键按住后滑动的方向锁定：竖向一旦触发就锁住，直到抬手
    private enum BackspaceSwipe: Equatable {
        case none
        case up
        case down
    }

    /// 字符键的划动方向。上划和下划共用一个槽：同一根手指不可能同时往两边划，
    /// 用两个布尔量迟早会出现「既上划又下划」的非法状态
    private enum SwipeDirection: Equatable {
        case none
        case up
        case down
    }

    private struct TrackedTouch {
        var keyIndex: Int
        var anchorPoint: CGPoint
        var lastPoint: CGPoint
        var swipe: SwipeDirection = .none
        var consumed: Bool
        /// 删除键专用：是否已进入横向滑动删除
        var deleteSliding = false
        /// 删除键专用：竖向滑动的锁定状态
        var deleteSwipe: BackspaceSwipe = .none
        /// 滑动删除上一次采样的横坐标与时刻（算速度用）
        var deleteLastX: CGFloat = 0
        var deleteLastTime: TimeInterval?
        /// 还没攒够一个字符的位移余量
        var deleteRemainder: CGFloat = 0
        /// 空格弧滑的左右手判定状态（连续同号帧确认）
        var arcFanResolver = SpaceArcFanResolver()
        /// 扇形菜单已经弹出的那一侧
        var arcFanSide: SpaceArcFanSide? = nil
    }

    var specs: [KeySpec] = []
    var frames: [KeyboardGeometry.KeyFrame] = []
    /// 触控板每步横向滑动阈值（pt）
    var trackpadStepWidth: CGFloat = KeyboardTouchTracker.defaultTrackpadStepWidth
    /// 空格弧滑是否启用（设置关掉后空格上滑交还给原有手势）
    var arcFanEnabled = false
    /// 弧滑起手判向所需的位移（pt），由视图按键盘高度传入
    var arcFanActivationDistance: CGFloat = 44
    private var tracked: [AnyHashable: TrackedTouch] = [:]
    private var pendingSpaceTrackpadID: AnyHashable?
    private var activeTrackpadTouchID: AnyHashable?
    private var trackpadLastX: CGFloat = 0
    private var trackpadRemainderX: CGFloat = 0

    /// 显式初始化器。
    ///
    /// 下面几个内部状态是 `private`，自动合成的逐成员初始化器会跟着变成 `private`，
    /// 只有同一个文件里能调 —— 单元测试 target 里 `KeyboardTouchTracker(specs:frames:)`
    /// 就编译不过（报「argument passed to call that takes no arguments」）。
    /// 生产代码只用 `KeyboardTouchTracker()`，那个默认初始化器是 internal，所以一直没暴露。
    /// 这里把测试需要的那几个参数显式开放出来，参数都有默认值，`KeyboardTouchTracker()` 照旧可用。
    init(
        specs: [KeySpec] = [],
        frames: [KeyboardGeometry.KeyFrame] = [],
        trackpadStepWidth: CGFloat = KeyboardTouchTracker.defaultTrackpadStepWidth
    ) {
        self.specs = specs
        self.frames = frames
        self.trackpadStepWidth = trackpadStepWidth
    }

    var isTrackpadActive: Bool { activeTrackpadTouchID != nil }

    var pressedKeyIndices: Set<Int> {
        if isTrackpadActive { return [] }
        return Set(tracked.values.filter { !$0.consumed || specs[$0.keyIndex].action == .backspace || specs[$0.keyIndex].action == .shift || specs[$0.keyIndex].action == .globe }.map(\.keyIndex))
    }

    /// 字母键上划 / 下划的位移阈值。
    ///
    /// 以前取键高的 38%（竖屏 43pt 键高只有 16pt ≈ 2.7mm），快速连打时拇指自然滚动、上下漂移
    /// 十几 pt 非常常见，手指还在键帽里就把这次点按锁成上划数字 / 标点：中文模式下还会顺带
    /// 把当前拼音整句提交，用户看到的就是「漏键 / 打出来的不是这个字母」。
    /// 现在提高到键高的 56%（竖屏 24pt、横屏 20pt），并且**必须真的滑出键帽顶边**才认（见 `move`），
    /// 手指留在键帽内的任何抖动都只算点按。
    var swipeUpActivateDistance: CGFloat {
        let keyHeight = frames.first?.frame.height ?? 42
        return max(20, (keyHeight * 0.56).rounded())
    }

    var swipeUpCancelDistance: CGFloat {
        max(8, (swipeUpActivateDistance * 0.55).rounded())
    }

    /// 下划的阈值与上划一致：同一个手势的两个方向，手感必须对称
    var swipeDownActivateDistance: CGFloat { swipeUpActivateDistance }
    var swipeDownCancelDistance: CGFloat { swipeUpCancelDistance }

    /// 删除键上滑清空 / 下滑撤销的纵向阈值
    var deleteVerticalActivateDistance: CGFloat {
        let keyHeight = frames.first?.frame.height ?? 42
        return max(16, (keyHeight * Self.deleteVerticalActivateRatio).rounded())
    }

    func keyIndex(at point: CGPoint) -> Int? {
        if let hit = frames.firstIndex(where: { $0.touchFrame.contains(point) }) { return hit }
        guard let nearest = frames.indices.min(by: { distance(point, frames[$0].frame) < distance(point, frames[$1].frame) }) else {
            return nil
        }
        let maxDistSquared = Self.maxFallbackSnapDistance * Self.maxFallbackSnapDistance
        return distance(point, frames[nearest].frame) <= maxDistSquared ? nearest : nil
    }

    private func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    private func effectiveAction(for state: TrackedTouch) -> KeyAction {
        let spec = specs[state.keyIndex]
        switch state.swipe {
        case .up: return spec.swipeUpAction ?? spec.action
        case .down: return spec.swipeDownAction ?? spec.action
        case .none: return spec.action
        }
    }

    private func preview(for index: Int, direction: SwipeDirection = .none) -> Preview? {
        guard index < specs.count, specs[index].showsPreview else { return nil }
        let spec = specs[index]
        let action: KeyAction
        switch direction {
        case .up: action = spec.swipeUpAction ?? spec.action
        case .down: action = spec.swipeDownAction ?? spec.action
        case .none: action = spec.action
        }
        return Preview(keyIndex: index, action: action)
    }

    mutating func begin(id: AnyHashable, at point: CGPoint) -> Outcome {
        var out = Outcome()
        // 光标触控板激活期间忽略其他手指的误触，防止拖动光标时误打字
        guard !isTrackpadActive else { return out }
        guard let index = keyIndex(at: point), index < specs.count else { return out }
        let spec = specs[index]

        // 第二指按下时立即取消空格长按倒计时，避免双手快速连打误入触控板
        if pendingSpaceTrackpadID != nil {
            pendingSpaceTrackpadID = nil
            out.cancelSpaceTrackpad = true
        }

        // 多指连打：新手指按下时，先让还按着的字符键按当前姿态（普通或已上划）生效
        for (otherID, state) in tracked where !state.consumed && specs[state.keyIndex].showsPreview {
            tracked[otherID]?.consumed = true
            out.triggered.append(effectiveAction(for: state))
        }

        tracked[id] = TrackedTouch(keyIndex: index, anchorPoint: point, lastPoint: point, consumed: false)
        out.didTouchDown = true
        switch spec.action {
        case .globe:
            out.forwardGlobe = true
            out.hidePreview = true
        case .shift:
            tracked[id]?.consumed = true
            out.triggered.append(.shift)
            out.hidePreview = true
        case .backspace:
            tracked[id]?.consumed = true
            out.triggered.append(.backspace)
            out.startBackspaceRepeat = true
            out.hidePreview = true
        case .space:
            pendingSpaceTrackpadID = id
            out.startSpaceTrackpad = true
            out.hidePreview = true
        default:
            if let p = preview(for: index) {
                out.preview = p
            } else {
                out.hidePreview = true
            }
        }
        return out
    }

    /// 长按空格达到阈值后激活触控板模式；若手指已抬起、移出容错半径或被其他按键打断则返回空结果
    mutating func activateSpaceTrackpad() -> Outcome {
        var out = Outcome()
        guard let id = pendingSpaceTrackpadID,
              var state = tracked[id],
              !state.consumed,
              state.keyIndex < specs.count,
              specs[state.keyIndex].action == .space else {
            pendingSpaceTrackpadID = nil
            return out
        }
        pendingSpaceTrackpadID = nil
        state.consumed = true
        tracked[id] = state
        activeTrackpadTouchID = id
        trackpadLastX = state.lastPoint.x
        trackpadRemainderX = 0
        out.trackpadActivated = true
        out.hidePreview = true
        return out
    }

    mutating func move(id: AnyHashable, to point: CGPoint, at time: TimeInterval? = nil) -> Outcome {
        var out = Outcome()
        if id == activeTrackpadTouchID {
            let dx = point.x - trackpadLastX
            trackpadLastX = point.x
            trackpadRemainderX += dx
            let step = max(1, trackpadStepWidth)
            let steps = Int((trackpadRemainderX / step).rounded(.towardZero))
            if steps != 0 {
                trackpadRemainderX -= CGFloat(steps) * step
                out.trackpadCursorDelta = steps
            }
            if tracked[id] != nil {
                tracked[id]?.lastPoint = point
            }
            return out
        }
        guard !isTrackpadActive else { return out }
        guard var state = tracked[id] else { return out }
        // 删除键在按下时就被标记为 consumed（连删已经启动），这里必须排在 consumed 判断之前
        if specs[state.keyIndex].action == .backspace {
            state.lastPoint = point
            tracked[id] = state
            return moveBackspace(id: id, to: point, at: time)
        }
        // 扇形菜单已弹出：这次触摸已被消费（不再输入空格 / 不进触控板），
        // 但每一帧触点还要报给视图做命中与高亮，所以排在 consumed 判断之前。
        if let fanSide = state.arcFanSide {
            state.lastPoint = point
            tracked[id] = state
            out.arcFanActiveSide = fanSide
            out.arcFanPoint = point
            return out
        }
        guard !state.consumed else { return out }
        state.lastPoint = point
        tracked[id] = state
        let spec = specs[state.keyIndex]
        if spec.action == .globe {
            out.forwardGlobe = true
            return out
        }
        if id == pendingSpaceTrackpadID {
            let rawDx = point.x - state.anchorPoint.x
            let rawDy = point.y - state.anchorPoint.y
            let dx = abs(rawDx)
            let dy = abs(rawDy)
            // 横着划就**立刻**进光标模式，不必等 0.35s 长按计时器：空格键上左右划动是最自然的
            // 「移光标」手势，等长按才响应会让人以为没反应、手指已经划出去一截了光标才动。
            // 要求横向明显占优（1.6 倍），纵向为主的拖动交给弧滑 / 取消逻辑。
            //
            // 必须排在弧滑判向之前：真实手指横划时几乎都会带一点向上漂移
            // （rawDy < 0 且弦的横向偏离很大），先判向会把移光标误弹成扇形菜单。
            //
            // 还有别的手指按着（双手连打）时不进触控板：长按激活本来就会被第二指按下取消，
            // 横划激活也该一样 —— 否则空格被吞掉，后续按下的字母还会因为触控板激活被整段忽略
            let otherFingerDown = tracked.count > 1
            if !otherFingerDown, dx >= Self.trackpadSlideActivateDistance,
               dx > dy * Self.trackpadSlideHorizontalRatio {
                var activated = activateSpaceTrackpad()
                // 长按计时器由视图层负责停：顺手报一次「取消」，否则它稍后还会再试着激活一次
                activated.cancelSpaceTrackpad = true
                if activated.trackpadActivated, let anchor = tracked[id]?.anchorPoint {
                    // 把已经划出去的距离立刻折算成光标位移，否则「亮起来了但没动」
                    trackpadLastX = anchor.x
                    let step = max(1, trackpadStepWidth)
                    let steps = Int((rawDx / step).rounded(.towardZero))
                    trackpadRemainderX = rawDx - CGFloat(steps) * step
                    activated.trackpadCursorDelta = steps
                }
                return activated
            }
            // 空格弧形上滑：按住空格往上带弧度划，弹出左右镜像的扇形菜单。
            // 判向交给 SpaceArcFanResolver：起手滑够 0.2h、弦的横向偏离连续三帧同号才认。
            // 方向没定之前不显示菜单，也不能被下面「纵向位移过大就取消」拦掉。
            //
            // 注意「起手段」：resolver 在位移不足 activationDistance 时会清零 pending，
            // 真机上两帧之间只移动几个点，手指从 14pt 滑到 0.2h 这段必然经过
            // 「还没 pending、但 dy 已超过取消阈值」的区域。只要是在向上划就保留
            // pendingSpaceTrackpadID（只停长按计时器），否则下一帧就掉出这个分支、
            // 后面永远进不了判向 —— 这正是扇形菜单一直弹不出来的原因。
            if arcFanEnabled, -rawDy > 0 {
                if let side = state.arcFanResolver.resolve(
                    start: state.anchorPoint, current: point,
                    activationDistance: arcFanActivationDistance) {
                    // 方向确认：这次手势归扇形菜单，不再进触控板 / 不再输入空格。
                    state.arcFanSide = side
                    state.consumed = true
                    tracked[id] = state
                    pendingSpaceTrackpadID = nil
                    out.cancelSpaceTrackpad = true
                    out.hidePreview = true
                    out.arcFanActivatedSide = side
                    out.arcFanActiveSide = side
                    out.arcFanPoint = point
                    out.arcFanStart = state.anchorPoint
                    return out
                }
                if state.arcFanResolver.isPending || dy > Self.trackpadCancelDistanceY {
                    // 还在攒方向，或者已明显上划但位移还没够判向阈值：
                    // 暂存状态、停掉 0.35s 长按计时器（慢速弧滑别中途误进触控板），
                    // 并且**不能**清掉 pendingSpaceTrackpadID、也不能标 consumed，
                    // 后续帧还得靠这个分支继续喂给 resolver 攒够三帧同号。
                    tracked[id] = state
                    out.cancelSpaceTrackpad = true
                    return out
                }
            }
            if dx > Self.trackpadCancelDistanceX || dy > Self.trackpadCancelDistanceY {
                pendingSpaceTrackpadID = nil
                out.cancelSpaceTrackpad = true
            }
            return out
        }

        let dx = point.x - state.anchorPoint.x
        let dy = point.y - state.anchorPoint.y

        switch state.swipe {
        case .up:
            // 已处于上划状态：除非重新滑回键帽，否则锁定当前键的上划符号（即使滑入上一行或候选栏也不换键）
            if -dy < swipeUpCancelDistance {
                state.swipe = .none
                tracked[id] = state
                out.preview = preview(for: state.keyIndex)
            } else {
                return out
            }
        case .down:
            // 下划同理：锁定之后往下滑也不换到下一行的键，滑回键帽才取消
            if dy < swipeDownCancelDistance {
                state.swipe = .none
                tracked[id] = state
                out.preview = preview(for: state.keyIndex)
            } else {
                return out
            }
        case .none:
            // 上划 / 下划必须同时满足：位移够大、纵向明显占优、而且手指真的滑出了键帽。
            // 最后一条是快速连打的关键：手指还在键帽里（只是上下漂了一点）就永远只算点按这个键，
            // 不会被锁成数字 / 标点，也不会提前 return 掉后面的换键判断
            let keyFrame = frames[state.keyIndex].frame
            if spec.swipeUpAction != nil,
               -dy >= swipeUpActivateDistance,
               -dy >= abs(dx) * Self.swipeVerticalDominanceRatio,
               point.y < keyFrame.minY {
                state.swipe = .up
                tracked[id] = state
                out.preview = preview(for: state.keyIndex, direction: .up)
                return out
            }
            if spec.swipeDownAction != nil,
               dy >= swipeDownActivateDistance,
               dy >= abs(dx) * Self.swipeVerticalDominanceRatio,
               point.y > keyFrame.maxY {
                state.swipe = .down
                tracked[id] = state
                out.preview = preview(for: state.keyIndex, direction: .down)
                return out
            }
            // 朝上方 / 下方直滑途中，不切到相邻行的键。只在那个方向真的绑了动作、且纵向明显占优时才拦 ——
            // 方向空着的时候，向下滑换到下一行键仍然照旧可用；斜着滑向上一行的键（纵向/横向 < 1.5）
            // 也不拦，照常换键，不会被当成上划
            if spec.swipeUpAction != nil, dy < -4, -dy >= abs(dx) * Self.swipeVerticalDominanceRatio { return out }
            if spec.swipeDownAction != nil, dy > 4, dy >= abs(dx) * Self.swipeVerticalDominanceRatio { return out }
        }

        // 横向或向下滑到别的字符键时换键（带 3pt 边界防抖，避免按在键缝附近轻微晃动时误跳邻键）
        guard spec.showsPreview,
              !frames[state.keyIndex].touchFrame.insetBy(dx: -3, dy: 0).contains(point),
              let index = keyIndex(at: point), index != state.keyIndex,
              specs[index].showsPreview else { return out }
        state.keyIndex = index
        state.anchorPoint = point
        state.swipe = .none
        tracked[id] = state
        out.preview = preview(for: index)
        return out
    }

    /// 删除键按住后的滑动：上滑清空、下滑撤销、横向按位移与速度删除 / 还原。
    /// 竖向一旦触发就锁住（不会既清空又删除）；横向进入滑动删除后停掉长按连删，免得两种删除叠加。
    private mutating func moveBackspace(id: AnyHashable, to point: CGPoint, at time: TimeInterval?) -> Outcome {
        var out = Outcome()
        guard var state = tracked[id] else { return out }
        let dx = point.x - state.anchorPoint.x
        let dy = point.y - state.anchorPoint.y

        // 已经在横向滑动删除 / 还原时，从这里开始只认横向。
        //
        // 以前这里还会继续判竖向，后果是手指右滑途中往下沉一点、或者右滑到头往回带一下
        // （dx 变小，dy 相对占优）就满足 `dy >= abs(dx)`，被当成「下滑撤销整批」，
        // 手势立刻锁死、之后的右滑全都不响应 —— 用户感觉像手指被松开了。
        // 横向滑动一旦开始就是不可逆的意图，竖向必须让路。
        if !state.deleteSliding {
            if state.deleteSwipe != .none {
                // 已经触发清空 / 撤销：这一下不再产生别的动作，直到抬手
                return out
            }
            let threshold = deleteVerticalActivateDistance
            // 竖向要明显比横向陡（约 56°）才算数：斜着滑、或者按住后手往下沉，
            // 都不该触发清空 / 撤销
            if -dy >= threshold, -dy > abs(dx) * 1.5 {
                state.deleteSwipe = .up
                tracked[id] = state
                out.clearAll = true
                out.stopBackspaceRepeat = true
                out.hidePreview = true
                return out
            }
            if dy >= threshold, dy > abs(dx) * 1.5 {
                state.deleteSwipe = .down
                tracked[id] = state
                out.undoAll = true
                out.stopBackspaceRepeat = true
                out.hidePreview = true
                return out
            }
        }

        if !state.deleteSliding {
            guard abs(dx) >= Self.deleteSlideActivateDistance, abs(dx) > abs(dy) else { return out }
            state.deleteSliding = true
            // 从按下的位置起算，进入滑动模式前那一段位移也算删除量，用户不会觉得「先白滑了一截」
            state.deleteLastX = state.anchorPoint.x
            state.deleteLastTime = time
            state.deleteRemainder = 0
            out.deleteSlideBegan = true
            out.stopBackspaceRepeat = true
            out.hidePreview = true
        }

        let segment = point.x - state.deleteLastX
        var seconds: CGFloat = 0
        if let time, let last = state.deleteLastTime, time > last {
            seconds = CGFloat(time - last)
        }
        state.deleteLastX = point.x
        state.deleteLastTime = time

        // 速度放大：同一段位移，划得越快删得越多（慢滑 1 倍，快滑最多 2.5 倍）。
        //
        // **只放大「删」，不放大「还原」**：右滑还原是精确对位的操作，用户划一下就想回一个字。
        // 以前这里两个方向都乘 boost，快速右滑一下会连还 2~3 个字，把更早以前删掉的内容也一起
        // 捞回来 —— 用户看到的就是「有时会恢复成之前删除的文字」，而且快慢不同结果还不一样。
        var boost: CGFloat = 1
        if segment < 0, seconds > 0 {
            let speed = abs(segment) / seconds
            let span = Self.deleteSlideBoostFullSpeed - Self.deleteSlideBoostStartSpeed
            let ratio = min(max((speed - Self.deleteSlideBoostStartSpeed) / span, 0), 1)
            boost = 1 + (Self.deleteSlideMaxBoost - 1) * ratio
        }
        state.deleteRemainder += segment * boost
        let steps = Int((state.deleteRemainder / Self.deleteSlideStepWidth).rounded(.towardZero))
        if steps != 0 {
            state.deleteRemainder -= CGFloat(steps) * Self.deleteSlideStepWidth
            // 一次事件里累计的还原量再兜一道：手指抖动 / 帧率抖动下也别一口气吐好几个字
            out.deleteSteps = steps > 0 ? min(steps, Self.deleteSlideMaxRestorePerEvent) : steps
        }
        tracked[id] = state
        return out
    }

    mutating func end(id: AnyHashable, trigger: Bool = true) -> Outcome {
        var out = Outcome()
        if id == pendingSpaceTrackpadID {
            pendingSpaceTrackpadID = nil
            out.cancelSpaceTrackpad = true
        }
        if id == activeTrackpadTouchID {
            activeTrackpadTouchID = nil
            trackpadRemainderX = 0
            out.trackpadEnded = true
        }
        guard let state = tracked.removeValue(forKey: id) else { return out }
        let spec = specs[state.keyIndex]
        if spec.action == .backspace {
            out.stopBackspaceRepeat = true
            out.deleteSessionEnded = true
        }
        if let fanSide = state.arcFanSide {
            // 弧滑抬手：执行命中格动作（由视图算）并收起菜单；这次触摸不输入空格。
            out.arcFanEndedSide = fanSide
            out.arcFanPoint = state.lastPoint
            out.arcFanStart = state.anchorPoint
            out.hidePreview = true
        } else if spec.action == .globe {
            out.forwardGlobe = true
        } else if trigger, !state.consumed, !state.arcFanResolver.isPending {
            // 判向进行到一半就抬手：用户是在试弧滑，不要把这次触摸当成空格上屏
            out.triggered.append(effectiveAction(for: state))
        }
        if !tracked.values.contains(where: { specs[$0.keyIndex].showsPreview && !$0.consumed }) {
            out.hidePreview = true
        }
        return out
    }

    mutating func cancelAll() {
        tracked.removeAll()
        pendingSpaceTrackpadID = nil
        activeTrackpadTouchID = nil
        trackpadRemainderX = 0
    }
}
