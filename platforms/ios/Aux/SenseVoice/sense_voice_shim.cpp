#include "sense_voice_shim.h"
#include "sense-voice.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>
#ifdef __APPLE__
#include <malloc/malloc.h>
#endif

namespace {

// 低于 100 ms（1600 采样点 @ 16 kHz）不足以构成有效音节，直接跳过避免极短张量触发边界退化。
constexpr int32_t kMinSamplesPerDecode = 1600;
// 兜底安全上限：10 秒 @ 16 kHz。正常调用侧已控制在 ≤ 5.5 秒，避免超长音频撑爆 177 MiB 键盘内存红线。
constexpr int32_t kMaxSamplesPerDecode = 16000 * 10;

struct ImeSenseVoiceHandle {
    sense_voice_context *ctx = nullptr;
    std::mutex mu;
};

/// 剔除 SenseVoice 词表里的特殊控制标签（如 `<|zh|>`, `<|NEUTRAL|>`, `<|Speech|>`, `<|withitn|>`）
std::string strip_special_tags(const std::string &raw) {
    std::string out;
    out.reserve(raw.size());
    size_t i = 0;
    while (i < raw.size()) {
        if (i + 1 < raw.size() && raw[i] == '<' && raw[i + 1] == '|') {
            size_t end = raw.find("|>", i + 2);
            if (end != std::string::npos) {
                i = end + 2;
                continue;
            }
        }
        out.push_back(raw[i]);
        i += 1;
    }
    return out;
}

} // namespace

extern "C" {

__attribute__((visibility("default")))
void *ime_sv_load(const char *model_path, int32_t use_itn) {
    if (!model_path || model_path[0] == '\0') {
        return nullptr;
    }
    try {
        sense_voice_context_params params = sense_voice_context_default_params();
        params.use_gpu = false;
        params.use_itn = (use_itn != 0);
        params.flash_attn = false;

        sense_voice_context *ctx = sense_voice_small_init_from_file_with_params(model_path, params);
        if (!ctx) {
            return nullptr;
        }
        auto *handle = new ImeSenseVoiceHandle();
        handle->ctx = ctx;
        return static_cast<void *>(handle);
    } catch (...) {
        return nullptr;
    }
}

__attribute__((visibility("default")))
void ime_sv_free(void *raw_handle) {
    if (!raw_handle) {
        return;
    }
    auto *handle = static_cast<ImeSenseVoiceHandle *>(raw_handle);
    {
        std::lock_guard<std::mutex> lock(handle->mu);
        if (handle->ctx) {
            sense_voice_free(handle->ctx);
            handle->ctx = nullptr;
        }
    }
    delete handle;
#ifdef __APPLE__
    // 立即归还空闲堆块给系统，避免后续本地 LLM 语音整理阶段与残留堆页叠加触碰 177 MiB 红线
    malloc_zone_pressure_relief(nullptr, 0);
#endif
}

__attribute__((visibility("default")))
char *ime_sv_transcribe_pcm16(void *raw_handle,
                              const int16_t *samples,
                              int32_t n_samples,
                              const char *lang,
                              int32_t n_threads) {
    if (!raw_handle || !samples || n_samples < kMinSamplesPerDecode) {
        return nullptr;
    }
    try {
    auto *handle = static_cast<ImeSenseVoiceHandle *>(raw_handle);
    std::lock_guard<std::mutex> lock(handle->mu);
    if (!handle->ctx || !handle->ctx->state) {
        return nullptr;
    }

    const int32_t clamped = std::min(n_samples, kMaxSamplesPerDecode);
    // SenseVoice.cpp 的 fbank 前端按 Int16 幅度（[-32768, 32767]）计算特征，不能除以 32768。
    std::vector<double> pcm(static_cast<size_t>(clamped));
    for (int32_t i = 0; i < clamped; ++i) {
        pcm[static_cast<size_t>(i)] = static_cast<double>(samples[i]);
    }

    const char *lang_code = (lang && lang[0] != '\0') ? lang : "auto";
    int lang_id = sense_voice_lang_id(lang_code);
    if (lang_id < 0) {
        lang_id = sense_voice_lang_id("auto");
    }
    handle->ctx->language_id = lang_id;
    handle->ctx->state->duration = static_cast<float>(clamped) / 16000.0f;
    handle->ctx->state->ids.clear();
    handle->ctx->state->result_all.clear();

    sense_voice_full_params wparams = sense_voice_full_default_params(SENSE_VOICE_SAMPLING_GREEDY);
    wparams.language = lang_code;
    wparams.n_threads = n_threads > 0 ? n_threads : 4;
    wparams.print_progress = false;
    wparams.print_timestamps = false;

    const int rc = sense_voice_full_parallel(handle->ctx, wparams, pcm, clamped, 1);
    if (rc != 0) {
        return nullptr;
    }

    std::string raw_text;
    const auto &ids = handle->ctx->state->ids;
    for (size_t i = 4; i < ids.size(); ++i) {
        const int id = ids[i];
        if (i > 0 && ids[i - 1] == id) {
            continue;
        }
        if (id > 0) {
            auto it = handle->ctx->vocab.id_to_token.find(id);
            if (it != handle->ctx->vocab.id_to_token.end()) {
                raw_text += it->second;
            }
        }
    }

    const std::string cleaned = strip_special_tags(raw_text);
    char *result = static_cast<char *>(std::malloc(cleaned.size() + 1));
    if (!result) {
        return nullptr;
    }
    std::memcpy(result, cleaned.c_str(), cleaned.size() + 1);
    return result;
    } catch (...) {
        return nullptr;
    }
}

__attribute__((visibility("default")))
void ime_sv_free_string(char *text) {
    std::free(text);
}

} // extern "C"
