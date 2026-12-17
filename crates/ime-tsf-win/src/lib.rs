//! `ime-tsf-win`: Windows TSF (Text Services Framework) 输入法外壳与 COM 导出接口
//!
//! 功能：
//! 1. **TSF 按键事件处理器 (`TsfKeySession`)**：
//!    状态机本体已抽到平台无关的 `ime-session` crate（`KeySession`），这里以类型别名与 re-export 保持原有导出不变。
//! 2. **焦点应用程序场景感知 (`detect_scene_from_process`)**：同上，实现位于 `ime-session`。
//! 3. **候选框 UI 视图模型 (`CandidateWindowViewModel`)**：同上，实现位于 `ime-session`。
//! 4. **Windows COM DLL 标准导出函数**：
//!    提供 `DllGetClassObject`, `DllCanUnloadNow`, `DllRegisterServer`, `DllUnregisterServer` 导出入口。

pub mod tsf_com;
pub use tsf_com::{
    activate_tsf_profile_for_current_user, ensure_appcontainer_dir_acl,
    invalidate_tsf_active_cache, is_our_tip_active_in_tsf, is_shell_appcontainer_host,
    is_tsf_com_registered, send_tsf_ipc, TsfIpcRequest, TsfIpcResponse, TSF_IPC_PORT,
    WM_APP_TSF_SHIFT_ARMED, WM_APP_TSF_TIP_STATE, WM_APP_TSF_UI_LESS,
};

pub use ime_session::{
    detect_scene_from_process, smart_chinese_punctuation, win32_vk_to_ascii,
    win32_vk_to_punct_ascii, CandidateWindowViewModel, ImePersistentConfig, KeyAction, KeySession,
    SmartPunctuationContext, VirtualKey,
};

/// 历史名称：Windows 侧沿用 `TsfKeySession`，与 `ime_session::KeySession` 完全相同
pub type TsfKeySession = KeySession;

use std::ffi::c_void;

/// 输入法唯一 CLSID: `{8E7A9C12-4F5B-4D8A-9E2C-1B3D5F7A9E01}`
pub const IME_CLSID_STR: &str = "{8E7A9C12-4F5B-4D8A-9E2C-1B3D5F7A9E01}";
/// 输入法 Profile GUID: `{9F8B0D23-5A6C-4E9B-AF3D-2C4E6F8B0A12}`
pub const IME_PROFILE_GUID_STR: &str = "{9F8B0D23-5A6C-4E9B-AF3D-2C4E6F8B0A12}";

// ============================================================================
// Windows COM / TSF 标准 DLL 导出函数（供 regsvr32.exe 与系统 CTF 加载器调用）
// ============================================================================

#[no_mangle]
pub unsafe extern "system" fn DllGetClassObject(
    rclsid: *const c_void,
    riid: *const c_void,
    ppv: *mut *mut c_void,
) -> i32 {
    tsf_com::com_dll_get_class_object(rclsid, riid, ppv)
}

#[no_mangle]
pub extern "system" fn DllCanUnloadNow() -> i32 {
    tsf_com::com_dll_can_unload_now()
}

#[no_mangle]
pub unsafe extern "system" fn DllRegisterServer() -> i32 {
    #[cfg(target_os = "windows")]
    {
        tsf_com::com_dll_register_server()
    }
    #[cfg(not(target_os = "windows"))]
    {
        0
    }
}

#[no_mangle]
pub unsafe extern "system" fn DllUnregisterServer() -> i32 {
    #[cfg(target_os = "windows")]
    {
        tsf_com::com_dll_unregister_server()
    }
    #[cfg(not(target_os = "windows"))]
    {
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_tsf_com_class_factory_and_interfaces() {
        unsafe {
            assert_eq!(DllCanUnloadNow(), tsf_com::S_OK);

            // 1. 获取 IClassFactory
            let mut cf_ptr: *mut c_void = std::ptr::null_mut();
            let hr = DllGetClassObject(
                &tsf_com::CLSID_RUST_AI_IME as *const _ as *const c_void,
                &tsf_com::IID_ICLASS_FACTORY as *const _ as *const c_void,
                &mut cf_ptr,
            );
            assert_eq!(hr, tsf_com::S_OK);
            assert!(!cf_ptr.is_null());

            // 2. 通过 TsfTextServiceCom::new_boxed 验证 ITfTextInputProcessorEx 与 ITfKeyEventSink 双接口转换
            let tip = tsf_com::TsfTextServiceCom::new_boxed();
            assert_eq!(DllCanUnloadNow(), tsf_com::S_FALSE);

            let unk_vtbl = *(tip as *mut *const tsf_com::IUnknownVtbl);
            let mut sink_ptr: *mut c_void = std::ptr::null_mut();
            let hr_sink = ((*unk_vtbl).query_interface)(
                tip as *mut c_void,
                &tsf_com::IID_ITF_KEY_EVENT_SINK,
                &mut sink_ptr,
            );
            assert_eq!(hr_sink, tsf_com::S_OK);
            assert!(!sink_ptr.is_null());

            // 从 sink_ptr 再 QueryInterface 回 ITfTextInputProcessorEx
            let sink_unk_vtbl = *(sink_ptr as *mut *const tsf_com::IUnknownVtbl);
            let mut tip_ex_ptr: *mut c_void = std::ptr::null_mut();
            let hr_tip = ((*sink_unk_vtbl).query_interface)(
                sink_ptr,
                &tsf_com::IID_ITF_TEXT_INPUT_PROCESSOR_EX,
                &mut tip_ex_ptr,
            );
            assert_eq!(hr_tip, tsf_com::S_OK);
            assert_eq!(tip_ex_ptr, tip as *mut c_void);

            // 验证 ITfCompositionSink 子接口转换与回转
            let mut comp_sink_ptr: *mut c_void = std::ptr::null_mut();
            let hr_comp = ((*unk_vtbl).query_interface)(
                tip as *mut c_void,
                &tsf_com::IID_ITF_COMPOSITION_SINK,
                &mut comp_sink_ptr,
            );
            assert_eq!(hr_comp, tsf_com::S_OK);
            assert!(!comp_sink_ptr.is_null());
            let comp_unk_vtbl = *(comp_sink_ptr as *mut *const tsf_com::IUnknownVtbl);
            let mut tip_from_comp: *mut c_void = std::ptr::null_mut();
            assert_eq!(
                ((*comp_unk_vtbl).query_interface)(
                    comp_sink_ptr,
                    &tsf_com::IID_ITF_TEXT_INPUT_PROCESSOR_EX,
                    &mut tip_from_comp,
                ),
                tsf_com::S_OK
            );
            assert_eq!(tip_from_comp, tip as *mut c_void);

            // 释放全部引用后 DllCanUnloadNow 应恢复 S_OK
            ((*unk_vtbl).release)(tip_from_comp);
            ((*comp_unk_vtbl).release)(comp_sink_ptr);
            ((*unk_vtbl).release)(tip_ex_ptr);
            ((*sink_unk_vtbl).release)(sink_ptr);
            assert_eq!(((*unk_vtbl).release)(tip as *mut c_void), 0);
            assert_eq!(DllCanUnloadNow(), tsf_com::S_OK);
        }
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn test_windows_tsf_thread_mgr_and_compartments_vtable_exactness() {
        #[link(name = "ole32")]
        extern "system" {
            fn CoInitializeEx(pv_reserved: *mut c_void, dw_co_init: u32) -> i32;
            fn CoUninitialize();
            fn CoCreateInstance(
                rclsid: *const tsf_com::GUID,
                p_unk_outer: *mut c_void,
                dw_cls_context: u32,
                riid: *const tsf_com::GUID,
                ppv: *mut *mut c_void,
            ) -> i32;
        }
        unsafe {
            let hr_init = CoInitializeEx(std::ptr::null_mut(), 0x2);
            let mut tm: *mut tsf_com::ITfThreadMgr = std::ptr::null_mut();
            let hr = CoCreateInstance(
                &tsf_com::CLSID_TF_THREAD_MGR,
                std::ptr::null_mut(),
                1,
                &tsf_com::IID_ITF_THREAD_MGR,
                &mut tm as *mut *mut _ as *mut *mut c_void,
            );
            assert_eq!(hr, tsf_com::S_OK, "CoCreateInstance(CLSID_TF_ThreadMgr) failed");
            assert!(!tm.is_null());

            let mut tid: u32 = 0;
            assert_eq!(((*(*tm).lp_vtbl).activate)(tm, &mut tid), tsf_com::S_OK);
            assert_ne!(tid, 0);

            // 验证 ITfCompartmentMgr + ITfCompartment::SetValue (slot 3) & GetValue (slot 4) + VARIANT 布局
            assert!(tsf_com::set_compartment_i32(
                tm as *mut c_void,
                tid,
                &tsf_com::GUID_COMPARTMENT_KEYBOARD_OPENCLOSE,
                1
            ));
            assert_eq!(
                tsf_com::get_compartment_i32(
                    tm as *mut c_void,
                    &tsf_com::GUID_COMPARTMENT_KEYBOARD_OPENCLOSE
                ),
                Some(1)
            );

            // 验证 CreateDocumentMgr (slot 5) + SetFocus (slot 8) + GetFocus (slot 7) + KEYBOARD_DISABLED / EMPTYCONTEXT
            let mut doc_mgr: *mut c_void = std::ptr::null_mut();
            assert_eq!(
                ((*(*tm).lp_vtbl).create_document_mgr)(tm, &mut doc_mgr),
                tsf_com::S_OK
            );
            assert!(!doc_mgr.is_null());

            assert!(tsf_com::set_compartment_i32(
                doc_mgr,
                tid,
                &tsf_com::GUID_COMPARTMENT_KEYBOARD_DISABLED,
                1
            ));
            assert_eq!(
                tsf_com::get_compartment_i32(
                    doc_mgr,
                    &tsf_com::GUID_COMPARTMENT_KEYBOARD_DISABLED
                ),
                Some(1)
            );
            assert!(tsf_com::set_compartment_i32(
                doc_mgr,
                tid,
                &tsf_com::GUID_COMPARTMENT_EMPTYCONTEXT,
                1
            ));
            assert_eq!(
                tsf_com::get_compartment_i32(doc_mgr, &tsf_com::GUID_COMPARTMENT_EMPTYCONTEXT),
                Some(1)
            );

            let _ = ((*(*tm).lp_vtbl).set_focus)(tm, doc_mgr);
            let mut focused: *mut c_void = std::ptr::null_mut();
            assert_eq!(((*(*tm).lp_vtbl).get_focus)(tm, &mut focused), tsf_com::S_OK);
            if !focused.is_null() {
                let f_vtbl = *(focused as *mut *const tsf_com::IUnknownVtbl);
                ((*f_vtbl).release)(focused);
            }

            let dm_vtbl = *(doc_mgr as *mut *const tsf_com::IUnknownVtbl);
            ((*dm_vtbl).release)(doc_mgr);
            let _ = ((*(*tm).lp_vtbl).deactivate)(tm);
            ((*(*tm).lp_vtbl).base.release)(tm as *mut c_void);
            if hr_init == 0 || hr_init == 1 {
                CoUninitialize();
            }
        }
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn test_windows_tsf_ui_less_mode_and_candidate_list_ui_element() {
        use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
        use std::sync::Mutex;

        #[link(name = "ole32")]
        extern "system" {
            fn CoInitializeEx(pv_reserved: *mut c_void, dw_co_init: u32) -> i32;
            fn CoUninitialize();
            fn CoCreateInstance(
                rclsid: *const tsf_com::GUID,
                p_unk_outer: *mut c_void,
                dw_cls_context: u32,
                riid: *const tsf_com::GUID,
                ppv: *mut *mut c_void,
            ) -> i32;
        }
        #[link(name = "oleaut32")]
        extern "system" {
            fn SysStringLen(bstr: *mut u16) -> u32;
        }

        unsafe fn bstr_to_string_and_free(bstr: *mut u16) -> String {
            assert!(!bstr.is_null());
            let len = SysStringLen(bstr) as usize;
            let slice = std::slice::from_raw_parts(bstr, len);
            let s = String::from_utf16_lossy(slice);
            tsf_com::SysFreeString(bstr);
            s
        }

        #[repr(C)]
        struct MockGameSink {
            lp_vtbl: *const tsf_com::ITfUIElementSinkVtbl,
            ref_count: AtomicU32,
            ui_mgr: *mut tsf_com::ITfUIElementMgr,
            begin_id: AtomicU32,
            end_called: AtomicBool,
            update_count: AtomicU32,
            observed_desc: Mutex<String>,
            observed_cands: Mutex<Vec<String>>,
            observed_sel: AtomicU32,
            observed_page_cnt: AtomicU32,
            observed_cur_page: AtomicU32,
            observed_flags: AtomicU32,
            observed_doc_mgr_ok: AtomicBool,
            observed_guid_ok: AtomicBool,
        }

        unsafe extern "system" fn mock_qi(
            this: *mut c_void,
            riid: *const tsf_com::GUID,
            ppv: *mut *mut c_void,
        ) -> i32 {
            let iid = &*riid;
            if *iid == tsf_com::IID_IUNKNOWN || *iid == tsf_com::IID_ITF_UI_ELEMENT_SINK {
                *ppv = this;
                mock_add_ref(this);
                tsf_com::S_OK
            } else {
                *ppv = std::ptr::null_mut();
                tsf_com::E_NOINTERFACE
            }
        }
        unsafe extern "system" fn mock_add_ref(this: *mut c_void) -> u32 {
            (*(this as *mut MockGameSink))
                .ref_count
                .fetch_add(1, Ordering::SeqCst)
                + 1
        }
        unsafe extern "system" fn mock_release(this: *mut c_void) -> u32 {
            let prev = (*(this as *mut MockGameSink))
                .ref_count
                .fetch_sub(1, Ordering::SeqCst);
            if prev == 1 {
                drop(Box::from_raw(this as *mut MockGameSink));
                0
            } else {
                prev - 1
            }
        }
        unsafe extern "system" fn mock_begin(
            this: *mut c_void,
            dw_id: u32,
            pb_show: *mut i32,
        ) -> i32 {
            let sink = &*(this as *mut MockGameSink);
            sink.begin_id.store(dw_id, Ordering::SeqCst);
            // 模拟守望先锋 / DXUT `ImeUi.cpp`：抑制外部 Win32 候选窗，由游戏自绘候选列表
            *pb_show = 0;
            tsf_com::S_OK
        }
        unsafe extern "system" fn mock_update(this: *mut c_void, dw_id: u32) -> i32 {
            let sink = &*(this as *mut MockGameSink);
            sink.update_count.fetch_add(1, Ordering::SeqCst);
            let mut elem_unk: *mut c_void = std::ptr::null_mut();
            if ((*(*sink.ui_mgr).lp_vtbl).get_ui_element)(sink.ui_mgr, dw_id, &mut elem_unk)
                == tsf_com::S_OK
                && !elem_unk.is_null()
            {
                let unk_vtbl = *(elem_unk as *mut *const tsf_com::IUnknownVtbl);
                let mut cand_ptr: *mut c_void = std::ptr::null_mut();
                if ((*unk_vtbl).query_interface)(
                    elem_unk,
                    &tsf_com::IID_ITF_CANDIDATE_LIST_UI_ELEMENT,
                    &mut cand_ptr,
                ) == tsf_com::S_OK
                    && !cand_ptr.is_null()
                {
                    let vtbl = *(cand_ptr as *mut *const tsf_com::ITfCandidateListUIElementVtbl);

                    let mut desc_bstr: *mut u16 = std::ptr::null_mut();
                    assert_eq!(((*vtbl).get_description)(cand_ptr, &mut desc_bstr), tsf_com::S_OK);
                    *sink.observed_desc.lock().unwrap() = bstr_to_string_and_free(desc_bstr);

                    let mut guid = tsf_com::GUID {
                        data1: 0,
                        data2: 0,
                        data3: 0,
                        data4: [0; 8],
                    };
                    assert_eq!(((*vtbl).get_guid)(cand_ptr, &mut guid), tsf_com::S_OK);
                    sink.observed_guid_ok.store(
                        guid == tsf_com::GUID_RUST_AI_CANDIDATE_UI_ELEMENT,
                        Ordering::SeqCst,
                    );

                    let mut flags = 0u32;
                    assert_eq!(((*vtbl).get_updated_flags)(cand_ptr, &mut flags), tsf_com::S_OK);
                    sink.observed_flags.store(flags, Ordering::SeqCst);

                    let mut dm: *mut c_void = std::ptr::null_mut();
                    if ((*vtbl).get_document_mgr)(cand_ptr, &mut dm) == tsf_com::S_OK && !dm.is_null() {
                        sink.observed_doc_mgr_ok.store(true, Ordering::SeqCst);
                        let dm_vtbl = *(dm as *mut *const tsf_com::IUnknownVtbl);
                        ((*dm_vtbl).release)(dm);
                    }

                    let mut count = 0u32;
                    assert_eq!(((*vtbl).get_count)(cand_ptr, &mut count), tsf_com::S_OK);
                    let mut sel = 0u32;
                    assert_eq!(((*vtbl).get_selection)(cand_ptr, &mut sel), tsf_com::S_OK);
                    sink.observed_sel.store(sel, Ordering::SeqCst);

                    // 模拟 DXUT 两段式 GetPageIndex(NULL, 0, &cnt) -> GetPageIndex(buf, cnt, &cnt)
                    let mut page_cnt = 0u32;
                    assert_eq!(
                        ((*vtbl).get_page_index)(cand_ptr, std::ptr::null_mut(), 0, &mut page_cnt),
                        tsf_com::S_OK
                    );
                    sink.observed_page_cnt.store(page_cnt, Ordering::SeqCst);
                    if page_cnt > 0 {
                        let mut pages = vec![99u32; page_cnt as usize];
                        let mut page_cnt2 = 0u32;
                        assert_eq!(
                            ((*vtbl).get_page_index)(
                                cand_ptr,
                                pages.as_mut_ptr(),
                                page_cnt,
                                &mut page_cnt2
                            ),
                            tsf_com::S_OK
                        );
                        assert_eq!(pages[0], 0);
                    }

                    let mut cur_page = 99u32;
                    assert_eq!(((*vtbl).get_current_page)(cand_ptr, &mut cur_page), tsf_com::S_OK);
                    sink.observed_cur_page.store(cur_page, Ordering::SeqCst);

                    let mut list = Vec::new();
                    for i in 0..count {
                        let mut s_bstr: *mut u16 = std::ptr::null_mut();
                        assert_eq!(((*vtbl).get_string)(cand_ptr, i, &mut s_bstr), tsf_com::S_OK);
                        list.push(bstr_to_string_and_free(s_bstr));
                    }
                    *sink.observed_cands.lock().unwrap() = list;

                    ((*vtbl).base.release)(cand_ptr);
                }
                ((*unk_vtbl).release)(elem_unk);
            }
            tsf_com::S_OK
        }
        unsafe extern "system" fn mock_end(this: *mut c_void, _dw_id: u32) -> i32 {
            (*(this as *mut MockGameSink))
                .end_called
                .store(true, Ordering::SeqCst);
            tsf_com::S_OK
        }

        static MOCK_SINK_VTBL: tsf_com::ITfUIElementSinkVtbl = tsf_com::ITfUIElementSinkVtbl {
            base: tsf_com::IUnknownVtbl {
                query_interface: mock_qi,
                add_ref: mock_add_ref,
                release: mock_release,
            },
            begin_ui_element: mock_begin,
            update_ui_element: mock_update,
            end_ui_element: mock_end,
        };

        unsafe {
            let hr_init = CoInitializeEx(std::ptr::null_mut(), 0x2);
            let mut tm: *mut tsf_com::ITfThreadMgr = std::ptr::null_mut();
            assert_eq!(
                CoCreateInstance(
                    &tsf_com::CLSID_TF_THREAD_MGR,
                    std::ptr::null_mut(),
                    1,
                    &tsf_com::IID_ITF_THREAD_MGR,
                    &mut tm as *mut *mut _ as *mut *mut c_void,
                ),
                tsf_com::S_OK
            );
            let mut tid: u32 = 0;
            assert_eq!(((*(*tm).lp_vtbl).activate)(tm, &mut tid), tsf_com::S_OK);

            // 获取真实 Windows msctf.dll 的 ITfUIElementMgr 与 ITfSource
            let mut ui_mgr: *mut tsf_com::ITfUIElementMgr = std::ptr::null_mut();
            assert_eq!(
                ((*(*tm).lp_vtbl).base.query_interface)(
                    tm as *mut c_void,
                    &tsf_com::IID_ITF_UI_ELEMENT_MGR,
                    &mut ui_mgr as *mut *mut _ as *mut *mut c_void,
                ),
                tsf_com::S_OK
            );
            assert!(!ui_mgr.is_null());

            // 场景 1：无 UIElementSink（普通桌面应用）-> BeginUIElement 必须保持 bShow == TRUE
            let elem1 = tsf_com::TsfCandidateListUIElementCom::new_boxed();
            (*elem1).update_data(vec!["奖券运行".into(), "降权".into()], 0, std::ptr::null_mut());
            let mut b_show1: i32 = 1;
            let mut id1: u32 = u32::MAX;
            assert_eq!(
                ((*(*ui_mgr).lp_vtbl).begin_ui_element)(
                    ui_mgr,
                    elem1 as *mut c_void,
                    &mut b_show1,
                    &mut id1,
                ),
                tsf_com::S_OK
            );
            assert_ne!(b_show1, 0, "Desktop app without UIElementSink must keep bShow=TRUE");
            assert_eq!(((*(*ui_mgr).lp_vtbl).end_ui_element)(ui_mgr, id1), tsf_com::S_OK);
            ((*(*elem1).lp_vtbl).base.release)(elem1 as *mut c_void);

            // 场景 2：挂载模拟守望先锋 ITfUIElementSink -> BeginUIElement 返回 bShow == FALSE，
            // 且 UpdateUIElement / GetUIElement / GetString / GetPageIndex / EndUIElement 全链路真实通过 msctf.dll！
            let mut doc_mgr: *mut c_void = std::ptr::null_mut();
            assert_eq!(((*(*tm).lp_vtbl).create_document_mgr)(tm, &mut doc_mgr), tsf_com::S_OK);
            let _ = ((*(*tm).lp_vtbl).set_focus)(tm, doc_mgr);

            let mut tf_src: *mut tsf_com::ITfSource = std::ptr::null_mut();
            assert_eq!(
                ((*(*tm).lp_vtbl).base.query_interface)(
                    tm as *mut c_void,
                    &tsf_com::IID_ITF_SOURCE,
                    &mut tf_src as *mut *mut _ as *mut *mut c_void,
                ),
                tsf_com::S_OK
            );
            let mock_sink = Box::into_raw(Box::new(MockGameSink {
                lp_vtbl: &MOCK_SINK_VTBL,
                ref_count: AtomicU32::new(1),
                ui_mgr,
                begin_id: AtomicU32::new(u32::MAX),
                end_called: AtomicBool::new(false),
                update_count: AtomicU32::new(0),
                observed_desc: Mutex::new(String::new()),
                observed_cands: Mutex::new(Vec::new()),
                observed_sel: AtomicU32::new(99),
                observed_page_cnt: AtomicU32::new(0),
                observed_cur_page: AtomicU32::new(99),
                observed_flags: AtomicU32::new(0),
                observed_doc_mgr_ok: AtomicBool::new(false),
                observed_guid_ok: AtomicBool::new(false),
            }));
            let mut cookie: u32 = u32::MAX;
            assert_eq!(
                ((*(*tf_src).lp_vtbl).advise_sink)(
                    tf_src,
                    &tsf_com::IID_ITF_UI_ELEMENT_SINK,
                    mock_sink as *mut c_void,
                    &mut cookie,
                ),
                tsf_com::S_OK
            );

            let elem2 = tsf_com::TsfCandidateListUIElementCom::new_boxed();
            let dm_vtbl = *(doc_mgr as *mut *const tsf_com::IUnknownVtbl);
            ((*dm_vtbl).add_ref)(doc_mgr);
            (*elem2).update_data(
                vec!["你好".into(), "拟好".into(), "泥嚎".into()],
                1,
                doc_mgr,
            );
            let mut b_show2: i32 = 1;
            let mut id2: u32 = u32::MAX;
            assert_eq!(
                ((*(*ui_mgr).lp_vtbl).begin_ui_element)(
                    ui_mgr,
                    elem2 as *mut c_void,
                    &mut b_show2,
                    &mut id2,
                ),
                tsf_com::S_OK
            );
            assert_eq!(b_show2, 0, "Fullscreen game sink must suppress external window (bShow=FALSE)");
            assert_eq!((*mock_sink).begin_id.load(Ordering::SeqCst), id2);

            assert_eq!(((*(*ui_mgr).lp_vtbl).update_ui_element)(ui_mgr, id2), tsf_com::S_OK);
            assert_eq!((*mock_sink).update_count.load(Ordering::SeqCst), 1);
            assert_eq!(
                *(*mock_sink).observed_desc.lock().unwrap(),
                "Rust AI Pinyin Candidate List"
            );
            assert!((*mock_sink).observed_guid_ok.load(Ordering::SeqCst));
            assert_eq!((*mock_sink).observed_flags.load(Ordering::SeqCst), tsf_com::TF_CLUIE_ALL);
            assert!((*mock_sink).observed_doc_mgr_ok.load(Ordering::SeqCst));
            assert_eq!(
                *(*mock_sink).observed_cands.lock().unwrap(),
                vec!["你好".to_string(), "拟好".to_string(), "泥嚎".to_string()]
            );
            assert_eq!((*mock_sink).observed_sel.load(Ordering::SeqCst), 1);
            assert_eq!((*mock_sink).observed_page_cnt.load(Ordering::SeqCst), 1);
            assert_eq!((*mock_sink).observed_cur_page.load(Ordering::SeqCst), 0);

            assert_eq!(((*(*ui_mgr).lp_vtbl).end_ui_element)(ui_mgr, id2), tsf_com::S_OK);
            assert!((*mock_sink).end_called.load(Ordering::SeqCst));

            let _ = ((*(*tf_src).lp_vtbl).unadvise_sink)(tf_src, cookie);
            ((*(*tf_src).lp_vtbl).base.release)(tf_src as *mut c_void);
            mock_release(mock_sink as *mut c_void);
            ((*(*elem2).lp_vtbl).base.release)(elem2 as *mut c_void);
            ((*dm_vtbl).release)(doc_mgr);
            ((*(*ui_mgr).lp_vtbl).base.release)(ui_mgr as *mut c_void);
            let _ = ((*(*tm).lp_vtbl).deactivate)(tm);
            ((*(*tm).lp_vtbl).base.release)(tm as *mut c_void);
            if hr_init == 0 || hr_init == 1 {
                CoUninitialize();
            }
        }
    }
}
