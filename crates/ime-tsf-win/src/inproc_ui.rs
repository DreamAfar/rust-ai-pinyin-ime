//! 宿主进程内候选窗（照抄星语 Weasel/Nova 的 in-process UI 路线）
//!
//! 星语在 AppContainer / Immersive 宿主里不在桌面服务进程画 topmost 浮窗，
//! 而是在 TSF DLL 所在进程内创建以输入窗口为 owner 的 popup，因此天然处于
//! 同一个 DWM Z 序带，开始菜单/搜索面板不会再盖住候选窗。
//!
//! 本模块只负责「显示/隐藏 + 定位 + GDI 绘制」，输入仍由中央服务处理；
//! 普通桌面宿主通过 IPC 响应拿到候选数据，Immersive 宿主通过 WM_COPYDATA
//! 推送拿到候选数据（AppContainer 进程不能连 127.0.0.1 回环）。

#![cfg(target_os = "windows")]

use crate::tsf_com::{TsfCandidateOverlay, TSF_IPC_PORT};
use std::ffi::c_void;
use std::mem::zeroed;
use std::ptr::null;
use std::sync::Mutex;

type Hwnd = isize;

const WS_POPUP: u32 = 0x8000_0000;
const WS_CLIPSIBLINGS: u32 = 0x0400_0000;
const WS_EX_TOOLWINDOW: u32 = 0x0000_0080;
const WS_EX_NOACTIVATE: u32 = 0x0800_0000;
const WS_EX_TOPMOST: u32 = 0x0000_0008;

const SWP_NOSIZE: u32 = 0x0001;
const SWP_NOACTIVATE: u32 = 0x0010;
const SWP_NOZORDER: u32 = 0x0004;

const WM_DESTROY: u32 = 0x0002;
const WM_PAINT: u32 = 0x000F;
const WM_ERASEBKGND: u32 = 0x0014;
const WM_COPYDATA: u32 = 0x004A;
const WM_LBUTTONDOWN: u32 = 0x0201;

/// 服务向 DLL 推送「候选窗数据 + 锚点」的窗口消息。
pub const WM_APP_TSF_OVERLAY_PUSH: u32 = 0x8000 + 0x7E;
/// DLL 向服务注册进程内候选窗 HWND 的窗口消息（w_param=PID, l_param=HWND）。
pub const WM_APP_TSF_OVERLAY_REGISTER: u32 = 0x8000 + 0x7F;

const MONITOR_DEFAULTTONEAREST: u32 = 0x0000_0002;
const DEFAULT_CHARSET: u8 = 134; // GB2312_CHARSET

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct Point {
    x: i32,
    y: i32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct Rect {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
}

#[repr(C)]
struct PaintStruct {
    hwnd: Hwnd,
    hdc: isize,
    f_erase: i32,
    rc_paint: Rect,
    f_restore: i32,
    f_inc_update: i32,
    reserved: [u8; 8],
}

#[repr(C)]
struct CopyDataStruct {
    dw_data: usize,
    cb_data: u32,
    lp_data: *mut c_void,
}

#[repr(C)]
struct LogFontW {
    height: i32,
    width: i32,
    escapement: i32,
    orientation: i32,
    weight: i32,
    italic: u8,
    underline: u8,
    strike_out: u8,
    charset: u8,
    out_precision: u8,
    clip_precision: u8,
    quality: u8,
    pitch_and_family: u8,
    face_name: [u16; 32],
}

#[repr(C)]
struct WndClassExW {
    cb_size: u32,
    style: u32,
    lpfn_wnd_proc: Option<unsafe extern "system" fn(Hwnd, u32, usize, isize) -> isize>,
    cb_cls_extra: i32,
    cb_wnd_extra: i32,
    h_instance: isize,
    h_icon: isize,
    h_cursor: isize,
    hbr_background: isize,
    lpsz_menu_name: *const u16,
    lpsz_class_name: *const u16,
    h_icon_sm: isize,
}

#[link(name = "user32")]
extern "system" {
    fn RegisterClassExW(lpwcx: *const WndClassExW) -> u16;
    fn CreateWindowExW(
        dw_ex_style: u32,
        lp_class_name: *const u16,
        lp_window_name: *const u16,
        dw_style: u32,
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        hwnd_parent: Hwnd,
        h_menu: isize,
        h_instance: isize,
        lp_param: *mut c_void,
    ) -> Hwnd;
    fn DestroyWindow(hwnd: Hwnd) -> i32;
    fn ShowWindow(hwnd: Hwnd, cmd: i32) -> i32;
    fn SetWindowPos(hwnd: Hwnd, after: Hwnd, x: i32, y: i32, cx: i32, cy: i32, flags: u32) -> i32;
    fn MoveWindow(hwnd: Hwnd, x: i32, y: i32, w: i32, h: i32, repaint: i32) -> i32;
    fn InvalidateRect(hwnd: Hwnd, rect: *const Rect, erase: i32) -> i32;
    fn BeginPaint(hwnd: Hwnd, ps: *mut PaintStruct) -> isize;
    fn EndPaint(hwnd: Hwnd, ps: *const PaintStruct) -> i32;
    fn GetClientRect(hwnd: Hwnd, rect: *mut Rect) -> i32;
    fn FillRect(hdc: isize, rect: *const Rect, brush: isize) -> i32;
    fn Rectangle(hdc: isize, left: i32, top: i32, right: i32, bottom: i32) -> i32;
    fn SetTextColor(hdc: isize, color: u32) -> u32;
    fn SetBkMode(hdc: isize, mode: i32) -> i32;
    fn SelectObject(hdc: isize, obj: isize) -> isize;
    fn TextOutW(hdc: isize, x: i32, y: i32, text: *const u16, len: i32) -> i32;
    fn GetStockObject(index: i32) -> isize;
    fn MonitorFromRect(rect: *const Rect, flags: u32) -> isize;
    fn GetMonitorInfoW(monitor: isize, info: *mut MonitorInfo) -> i32;
    fn GetDpiForWindow(hwnd: Hwnd) -> u32;
    fn GetForegroundWindow() -> Hwnd;
    fn FindWindowW(class_name: *const u16, window_name: *const u16) -> Hwnd;
    fn PostMessageW(hwnd: Hwnd, msg: u32, w_param: usize, l_param: isize) -> i32;
    fn GetSystemMetrics(index: i32) -> i32;
}

#[link(name = "gdi32")]
extern "system" {
    fn CreateFontIndirectW(lplf: *const LogFontW) -> isize;
    fn DeleteObject(obj: isize) -> i32;
    fn CreateSolidBrush(color: u32) -> isize;
}

#[link(name = "kernel32")]
extern "system" {
    fn GetModuleHandleExW(flags: u32, module_name: *const u16, module: *mut isize) -> i32;
}

#[repr(C)]
struct MonitorInfo {
    cb_size: u32,
    rc_monitor: Rect,
    rc_work: Rect,
    flags: u32,
}

/// 服务推送过来的完整负载，JSON 编码后走 WM_COPYDATA。
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct OverlayPush {
    pub overlay: Option<TsfCandidateOverlay>,
    pub anchor_x: i32,
    pub anchor_y: i32,
    pub owner_hint: usize,
}

struct OverlayState {
    hwnd: Hwnd,
    owner: Hwnd,
    anchor: (i32, i32),
    overlay: TsfCandidateOverlay,
    font: isize,
    font_bold: isize,
}

impl Default for OverlayState {
    fn default() -> Self {
        Self {
            hwnd: 0,
            owner: 0,
            anchor: (0, 0),
            overlay: TsfCandidateOverlay::default(),
            font: 0,
            font_bold: 0,
        }
    }
}

static OVERLAY: std::sync::LazyLock<Mutex<OverlayState>> =
    std::sync::LazyLock::new(|| Mutex::new(OverlayState::default()));

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn make_font(bold: bool) -> isize {
    let mut lf: LogFontW = unsafe { zeroed() };
    lf.height = -16;
    lf.weight = if bold { 700 } else { 400 };
    lf.charset = DEFAULT_CHARSET;
    lf.quality = 5; // CLEARTYPE_QUALITY
    let face = wide(if bold { "Microsoft YaHei UI" } else { "Microsoft YaHei UI" });
    for (dst, src) in lf.face_name.iter_mut().zip(face.iter()) {
        *dst = *src;
    }
    unsafe { CreateFontIndirectW(&lf) }
}

fn work_area_for(x: i32, y: i32) -> Rect {
    let pt = Point { x, y };
    let mut r = Rect {
        left: 0,
        top: 0,
        right: unsafe { GetSystemMetrics(0) },
        bottom: unsafe { GetSystemMetrics(1) },
    };
    unsafe {
        let mon = MonitorFromRect(
            &Rect {
                left: x,
                top: y,
                right: x + 1,
                bottom: y + 1,
            },
            MONITOR_DEFAULTTONEAREST,
        );
        if mon != 0 {
            let mut mi: MonitorInfo = zeroed();
            mi.cb_size = std::mem::size_of::<MonitorInfo>() as u32;
            if GetMonitorInfoW(mon, &mut mi) != 0 {
                r = mi.rc_work;
            }
        }
        let _ = pt;
    }
    r
}

fn overlay_size(overlay: &TsfCandidateOverlay, scale: i32) -> (i32, i32) {
    let count = overlay.candidates.len().min(9).max(1) as i32;
    let w = (168 + 22 * scale).min(440 * scale / 100);
    let h = (34 + count * 32 + 8) * scale / 100;
    (w, h)
}

fn place_window(hwnd: Hwnd, anchor: (i32, i32), size: (i32, i32)) {
    if hwnd == 0 {
        return;
    }
    let wa = work_area_for(anchor.0, anchor.1);
    let mut x = anchor.0;
    let mut y = anchor.1 + 10;
    if y + size.1 > wa.bottom {
        y = anchor.1 - size.1 - 8;
    }
    if y < wa.top {
        y = wa.top + 2;
    }
    x = x.clamp(wa.left + 2, (wa.right - size.0 - 2).max(wa.left + 2));
    unsafe {
        SetWindowPos(
            hwnd,
            0,
            x,
            y,
            0,
            0,
            SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOZORDER,
        );
    }
}

unsafe extern "system" fn overlay_wnd_proc(
    hwnd: Hwnd,
    msg: u32,
    _w_param: usize,
    l_param: isize,
) -> isize {
    match msg {
        WM_PAINT => {
            let mut ps: PaintStruct = zeroed();
            let hdc = BeginPaint(hwnd, &mut ps);
            if hdc != 0 {
                let state = OVERLAY.lock().unwrap();
                paint(hdc, hwnd, &state);
            }
            EndPaint(hwnd, &ps);
            0
        }
        WM_ERASEBKGND => 1,
        WM_COPYDATA => {
            if l_param != 0 {
                let cd = &*(l_param as *const CopyDataStruct);
                if cd.cb_data > 0 && !cd.lp_data.is_null() {
                    let bytes = std::slice::from_raw_parts(
                        cd.lp_data as *const u8,
                        cd.cb_data as usize,
                    );
                    if let Ok(text) = std::str::from_utf8(bytes) {
                        if let Ok(push) = serde_json::from_str::<OverlayPush>(text) {
                            update_overlay(
                                push.overlay.unwrap_or_default(),
                                (push.anchor_x, push.anchor_y),
                                push.owner_hint as Hwnd,
                            );
                        }
                    }
                }
            }
            1
        }
        WM_LBUTTONDOWN => 0,
        WM_DESTROY => {
            if let Ok(mut state) = OVERLAY.lock() {
                if state.font != 0 {
                    DeleteObject(state.font);
                }
                if state.font_bold != 0 {
                    DeleteObject(state.font_bold);
                }
                state.font = 0;
                state.font_bold = 0;
                state.hwnd = 0;
            }
            0
        }
        _ => 0,
    }
}

unsafe fn paint(hdc: isize, hwnd: Hwnd, state: &OverlayState) {
    let mut rc: Rect = zeroed();
    if GetClientRect(hwnd, &mut rc) == 0 {
        return;
    }
    let w = (rc.right - rc.left).max(1);
    let _h = (rc.bottom - rc.top).max(1);
    let brush = CreateSolidBrush(0xF8FAFC); // RGB(248,250,253) 作为 COLORREF r|g<<8|b<<16
    FillRect(hdc, &rc, brush);
    DeleteObject(brush);
    Rectangle(hdc, rc.left, rc.top, rc.right, rc.bottom);

    SetBkMode(hdc, 1 /* TRANSPARENT */);
    let old_font = SelectObject(hdc, state.font);
    SetTextColor(hdc, 0x006050); // 暗青色预编辑
    let pre = wide(&state.overlay.preedit);
    TextOutW(hdc, 12, 8, pre.as_ptr(), pre.len() as i32);

    let old_bold = SelectObject(hdc, state.font_bold);
    for (i, cand) in state.overlay.candidates.iter().take(9).enumerate() {
        let y = 38 + i as i32 * 32;
        if i == state.overlay.selected {
            let hi = Rect {
                left: 6,
                top: y - 3,
                right: w - 6,
                bottom: y + 27,
            };
            let hl = CreateSolidBrush(0xE4F3FA);
            FillRect(hdc, &hi, hl);
            DeleteObject(hl);
            SetTextColor(hdc, 0x1A6B8A);
        } else {
            SetTextColor(hdc, 0x202020);
        }
        let num = wide(&format!("{}. {}", i + 1, cand));
        TextOutW(hdc, 14, y, num.as_ptr(), num.len() as i32);
    }
    SelectObject(hdc, old_bold);
    SelectObject(hdc, old_font);
}

fn ensure_window(owner: Hwnd, _scale: i32) -> Hwnd {
    let mut state = OVERLAY.lock().unwrap();
    if state.hwnd != 0 && state.owner == owner {
        return state.hwnd;
    }
    if state.hwnd != 0 {
        unsafe {
            DestroyWindow(state.hwnd);
        }
        state.hwnd = 0;
    }
    let class_name = wide("RustAiTsfInProcCandV1");
    // 钉住 DLL：进程内候选窗的 WndProc 在 DLL 里，宿主 CoFreeUnusedLibraries
    // 不能在我们还持有窗口时把代码卸掉（星语 in-process UI 同理）。
    let mut dll_handle = 0isize;
    unsafe {
        GetModuleHandleExW(
            0x0000_0001 | 0x0000_0004, // PIN | FROM_ADDRESS
            overlay_wnd_proc as *const u16,
            &mut dll_handle,
        );
    }
    let mut wc: WndClassExW = unsafe { zeroed() };
    wc.cb_size = std::mem::size_of::<WndClassExW>() as u32;
    wc.style = 3;
    wc.lpfn_wnd_proc = Some(overlay_wnd_proc);
    wc.h_instance = dll_handle;
    wc.h_cursor = unsafe { GetStockObject(0x7F00 /* IDC_ARROW */) };
    wc.hbr_background = unsafe { GetStockObject(0 /* WHITE_BRUSH */) };
    wc.lpsz_class_name = class_name.as_ptr();
    unsafe {
        RegisterClassExW(&wc);
        let hwnd = CreateWindowExW(
            WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TOPMOST,
            class_name.as_ptr(),
            wide("RustAI TSF In-Proc Candidate").as_ptr(),
            WS_POPUP | WS_CLIPSIBLINGS,
            0,
            0,
            10,
            10,
            owner,
            0,
            dll_handle,
            std::ptr::null_mut(),
        );
        state.hwnd = hwnd;
        state.owner = owner;
        state.font = make_font(false);
        state.font_bold = make_font(true);
    }
    state.hwnd
}

/// 普通桌面宿主：IPC 响应带回候选数据，直接刷新进程内候选窗。
pub fn update_from_ipc(overlay: TsfCandidateOverlay, anchor: (i32, i32), owner: Hwnd) {
    update_overlay(overlay, anchor, owner);
}

/// 更新候选窗内容与位置。owner 变化时重建窗口（对齐星语 `_MakeUIWindow`）。
pub fn update_overlay(overlay: TsfCandidateOverlay, anchor: (i32, i32), owner_hint: Hwnd) {
    let owner = if owner_hint != 0 {
        owner_hint
    } else {
        unsafe { GetForegroundWindow() }
    };
    // 拼写中但候选尚未算出时也要显示窗口（至少能看到拼音），
    // 否则用户会经历一段「按了键什么都没有」的空窗期。
    if !overlay.visible {
        hide();
        return;
    }
    let dpi = if owner != 0 {
        unsafe { GetDpiForWindow(owner) }
    } else {
        96
    };
    let scale = if dpi == 0 { 100 } else { (dpi * 100 / 96) as i32 };
    let hwnd = ensure_window(owner, scale);
    if hwnd == 0 {
        return;
    }
    let size = overlay_size(&overlay, scale);
    unsafe {
        MoveWindow(hwnd, 0, 0, size.0, size.1, 0);
        ShowWindow(hwnd, 5 /* SW_SHOW */);
    }
    if let Ok(mut state) = OVERLAY.lock() {
        state.overlay = overlay;
        state.anchor = anchor;
    }
    place_window(hwnd, anchor, size);
    unsafe {
        InvalidateRect(hwnd, null(), 1);
    }
    notify_service_registration(hwnd);
}

pub fn hide() {
    let hwnd = OVERLAY.lock().map(|s| s.hwnd).unwrap_or(0);
    if hwnd != 0 {
        unsafe {
            ShowWindow(hwnd, 0 /* SW_HIDE */);
        }
    }
}

/// Immersive/AppContainer 宿主不会走 TSF 按键路径（按键由全局钩子接管），
/// 但仍需在激活时建好进程内窗口并向服务注册，才能让服务把候选推过来。
pub fn ensure_registered() {
    let hwnd = OVERLAY.lock().map(|s| s.hwnd).unwrap_or(0);
    if hwnd != 0 {
        notify_service_registration(hwnd);
        return;
    }
    let owner = unsafe { GetForegroundWindow() };
    let w = ensure_window(owner, 100);
    if w != 0 {
        unsafe {
            ShowWindow(w, 0 /* SW_HIDE */);
        }
        notify_service_registration(w);
    }
}

/// 把本进程内候选窗 HWND 注册给中央服务，供 Immersive 宿主走 WM_COPYDATA 推送。
fn notify_service_registration(hwnd: Hwnd) {
    if hwnd == 0 {
        return;
    }
    let class_name = wide("RustAiGlobalImeCandOverlayV1");
    let service_hwnd = unsafe { FindWindowW(class_name.as_ptr(), null()) };
    if service_hwnd != 0 {
        unsafe {
            PostMessageW(
                service_hwnd,
                WM_APP_TSF_OVERLAY_REGISTER,
                std::process::id() as usize,
                hwnd,
            );
        }
    }
}

/// 兼容旧调用点：供外部查询服务 IPC 端口（避免常量重复）。
pub const fn ipc_port() -> u16 {
    TSF_IPC_PORT
}
