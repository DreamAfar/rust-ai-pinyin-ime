# OmniBench-6000 本机评测报告（rust-ai-pinyin-ime）

评测时间：2026-12-28　机型：本机 8 核 CPU（纯 CPU，无 GPU）
引擎：本仓库 `HEAD`（`ime-core` / `ime-session` / `ime-ai` / `ime-llm`），词库 `data/compiled/merged_lexicon.bin`（232 MB），
Nova 模型 `platforms/ios/Resources/nova-1-gpt2.gguf`（GPT-2 v1，110 MB），后端 `NovaTreeScorer`（tree_lm 前缀树，4 线程）。

---

## 一、总成绩

| 赛道（题数） | 本机 · 规则引擎 | 本机 · +Nova GPT-2 v1 | Rime 万象 `.gram` | Nova 官方 | 知意 Feather | 流韵 FluxIME |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **A · 纯中文 23 领域整句 (2000)** | 50.25% | **82.55%** | 59.45% | 83.00% | 64.85% | 58.80% |
| **B · 困难同音重排 (2000)** | 28.25% | **37.50%** | 0.00% | 78.50% | 73.30% | 49.90% |
| **C · 端到端综合 (1400)** | **34.71%** | 34.71%¹ | 29.50% | 24.71% | 16.50% | 49.07% |
| **D · 混输与边界保护 (600)** | **20.00%** | 20.00%¹ | 11.67% | 11.83% | 15.67% | 65.33% |
| **D 保护片段保持率 (85)** | 34.12% | 34.12%¹ | 71.76% | 71.76% | 72.94% | 88.24% |
| **Micro-6000 总均分** | **36.27%** | **50.12%** | 27.87% | 60.78%² | 51.47% | 54.22% |

¹ C/D 走的是逐键组合回放（累积已上屏文本），这条路径尚未接 Nova，所以两列相同。Nova 只作用在 A/B 的整句首选上。
² 分享包里 Nova 的 60.78% 里 Track A 用的是官方 83.0% 全引擎成绩；本机同口径复现为 82.55%。

**可信度校验**：本机 Nova 在 Track A 得 82.55%，与 Nova 官方 83.00% 只差 0.45pp；
带上文 82.55% / 无上文 74.10%（增益 +8.45pp）与官方 83.0% / 74.9%（+8.1pp）同构。
说明回放链路（词库 + 编码 + Nova 打分 + 候选合并）跑的是产品真实路径，不是近似模拟。

延迟（末键按下 → 结果写入缓存，产品体感）：Track A p50 302 ms / p95 645 ms；Track B p50 116 ms / p95 405 ms。

---

## 二、逐赛道诊断

### Track A · 纯中文整句（规则 50.25% → +Nova 82.55%）

Nova 补上了 32pp，剩下 17.5% 的失分集中在专业领域与网文：

| 领域 | 规则 | +Nova |
| :--- | ---: | ---: |
| review-waimai / tech-segmentfault / medical | 60.9 / 64.4 / 58.6 | **94.3 / 93.1 / 92.0** |
| legal-cail | 37.9 | 90.8 |
| csc-lemon-enc（代码注释类） | 37.9 | **62.1** |
| csc-lemon-gam | 28.7 | **67.8** |
| novel-webnovel | 28.7 | 72.4 |
| web-fineweb / csc-lemon-nov / weibo | 48.3 / 46.0 / 50.0 | 73.6 / 71.3 / 76.7 |

规则引擎 50.25% 比万象 59.45% 低 9pp —— 这是词库/规则层本身的差距，与 Nova 无关。

### Track B · 困难同音重排（规则 28.25% → +Nova 37.50%）

**口径提醒**：B 是「给定候选表，选出正确的那一个」。本机不是从给定候选表里挑，而是从拼音**自己重新解码**，
只有解出的整串与 target 完全一致才算对，因此和 Nova 官方 78.5%（在给定表内重排）不可直接比。

分领域看得很清楚 —— Nova 对「整句候选」帮助极大，对「简拼/不完整编码」反而**有害**：

| B 子类 | 规则 | +Nova |
| :--- | ---: | ---: |
| none_full | 39.7 | **71.6** |
| normal_full | 34.8 | **81.5** |
| short_full | 35.6 | **77.9** |
| none_partial | 36.0 | **25.0** ↓ |
| normal_partial | 39.6 | **30.5** ↓ |
| short_partial | 35.4 | **27.5** ↓ |
| *_initials（纯简拼） | 10.7 ~ 19.5 | 不变 |

→ 可改进点：`nova_can_repick()` 目前的保护条件是「< 3 音节且无上文」「整串是英文词」「混输」，
**没有覆盖「输入是不完整编码（简拼/缩写）」**。partial 类被重排改坏，说明简拼态也应禁止 repick。
（AGENTS.md §4.2 第 6 条那一族规则可以直接加一条。）

### Track C · 端到端综合（34.71%）

高于 Rime(29.5) / Nova 官方(24.71)，低于 FluxIME(49.07)。

| 子类 | 本机 | 题数 |
| :--- | ---: | ---: |
| zh（纯中） | 40.5% | 1016 |
| mixed（中英混） | 31.5% | 184 |
| latin（英文/代码片段） | **8.5%** | 200 |

`latin` 几乎全灭，原因很具体：**整句英文缺大小写规范化与字母错位纠错**。

- 输入 `the door is open .` → 我们 `the door is open .`，答案 `The door is open.`（只差大小写就判错）
- 输入 `we  can  di su c s s  it  tomorrow  morning .` → 我们 `玩儿成安迪苏 CSS it tomorrow morning .`，答案 `We can discuss it tomorrow morning.`（`discuss` 的字母错位被当拼音解成中文）
- 输入 `yyds` → 我们 `永远都是`，答案 `yyds` / `YYDS` / `永远的神`（多答案里都没命中）

### Track D · 混输与边界保护（20.00%，保护片段 34.12%）

| 子类 | 本机 | 题数 |
| :--- | ---: | ---: |
| 05_纯中文拼音基准(L1 无退化) | 67.5% | 40 |
| 07_上下文依赖消歧 | 46.7% | 30 |
| 10_防幻觉与对抗性边界 | 43.3% | 30 |
| 13_增量输入与已上屏衔接 | 30.0% | 20 |
| 02_无空格粘连混输 | 13.3% | 60 |
| 06_中英高频撞词消歧 | 13.3% | 45 |
| 09_容错边界(错拼/简拼/缩写) | 13.3% | 30 |
| 12_标点符号与特殊字符 | 15.0% | 20 |
| 08_全小写专有名词规范化 | 12.0% | 25 |
| 03_开发者命令行混排 | 5.0% | 40 |
| 14_多领域长尾专有名词 | 5.0% | 20 |
| **01_日常中英混输(带空格)** | **0.0%** | 50 |
| **04_纯英文与代码(L0 零误转红线)** | **0.0%** | 50 |
| **11_数字单位与日期时间** | **0.0%** | 20 |

真实失败模式（全部可在 `eval_out/CD_rule_ctx.tsv` 复现）：

1. **2~4 字母的英文/缩写被当拼音吃掉**（损失最大的一类）
   `9pm` → `9 屏幕`；`-f` → `放`；`-d` → `的`；`up` → `淹没了`；`2 dang` → `2 当`（应为 `2 档`）
2. **纯英文/代码行整行被转中文**
   `docker compose -f docker-compose.prod.yml up -d --build`
   → `Docker compose - 放 Docker - compose . prod . 淹没了 up - 的 - - build`
3. **英文词与中文之间不补空格**：`DiscordkaiheidaliangbaValorant`
4. **数字被拆散**：`26` → `2 6`；`192.168.1.10` → `1 9 2 . 1 6 8 . 1 . 1 0`
5. **输入里的换行被吞**：多行命令的 `1. …\n2. …` 被合成一行

---

## 三、口径与「公平性」说明

- 官方口径（`score_omnibench.py`）对 C/D 用 `soft_norm`：折叠空白、全角转半角、去掉 CJK 相邻空格，但**保留大小写**。
- 本次 C/D 的输入空白被当作音节分隔符丢弃（不真敲空格），因此「中英之间该不该有空格」这类差异会被判错。
  用「去空白 + 转小写」的宽松口径复算，可量化这部分格式损失：

  | 赛道 | 官方口径 | 宽松口径 |
  | :--- | ---: | ---: |
  | C | 34.71% | 43.93% |
  | D | 20.00% | 29.67% |

  → C 有约 9pp、D 有约 10pp 属于纯格式（大小写/空格/标点位置）差异，其余是真错。
- Track B 我们不是「在给定候选表内重排」，分数天然低于官方 Nova 的 B 分，对比时请注明。

---

## 四、复现命令

```powershell
# 1) 数据转换（A/B 走整句回放，C/D 走逐键组合回放）
python scripts/omnibench_harness.py to-tsv <分享包>\omnibench_6000.jsonl eval_out\omnibench_A.tsv  --tracks A
python scripts/omnibench_harness.py to-tsv <分享包>\omnibench_6000.jsonl eval_out\omnibench_B.tsv  --tracks B
python scripts/omnibench_harness.py to-tsv <分享包>\omnibench_6000.jsonl eval_out\omnibench_CD.tsv --tracks C D

# 2) 规则引擎
cargo build --release --manifest-path tools\rust-replay\Cargo.toml
tools\rust-replay\target\release\rust-replay.exe eval_out\omnibench_A.tsv eval_out\A_rule_ctx.tsv pinyin off ctx 0
tools\rust-replay\target\release\rust-replay.exe eval_out\omnibench_B.tsv eval_out\B_rule_ctx.tsv pinyin off ctx 0
tools\rust-replay\target\release\compose_replay.exe eval_out\omnibench_CD.tsv eval_out\CD_rule_ctx.tsv ctx 0

# 3) 加 Nova（进程内 tree_lm）：先编 nova_tree_shim.dll
scripts\build_nova_tree_shim.ps1 -OutDir eval_out\shim
$env:NOVA_EVAL_NOVA='1'; $env:NOVA_EVAL_NOVA_INPROC='1'; $env:NOVA_EVAL_NOVA_ENGINE='gpt2'
$env:NOVA_EVAL_NOVA_BACKEND='tree'; $env:NOVA_EVAL_NOVA_THREADS='4'
$env:NOVA_EVAL_NOVA_MODEL_PATH=(Resolve-Path platforms\ios\Resources\nova-1-gpt2.gguf)
$env:NOVA_EVAL_NOVA_CHARMAP=(Resolve-Path crates\ime-ai\assets\nova-gpt2-charmap.tsv)
$env:IME_NOVA_TREE_SHIM=(Resolve-Path eval_out\shim)
tools\rust-replay\target\release\rust-replay.exe eval_out\omnibench_A.tsv eval_out\A_nova_ctx.tsv pinyin off ctx 0

# 4) 打分 / 出报表
python scripts\omnibench_harness.py to-preds eval_out\A_nova_ctx.tsv eval_out\preds_A_nova_ctx.jsonl
python scripts\omnibench_report.py --data eval_out\omnibench_6000.jsonl "规则=eval_out\preds_all_rule.jsonl" "+Nova=eval_out\preds_all_nova.jsonl"
```

---

## 五、本次顺带修掉的两个崩溃（C/D 里有 12 题含非 ASCII 输入，其中两处会 panic）

跑 C/D 时进程 panic 两次，都是「按字节切字符串切到多字节字符中间」：

1. `crates/ime-core/src/lib.rs`（长音节补齐那段）：`&input[start_pos..cand_end]` 在输入含 `£` 时 panic
   （`end byte index 6 is not a char boundary; it is inside '£'`）。已改为只取字符边界。
2. `crates/ime-session/src/lib.rs` `process_key` 的 `VirtualKey::Char(ch)` 分支：非 ASCII 字符（`£`/`¥`/`°`/`這`）
   会直接进拼音缓冲区并触发上面的崩溃。已改为非 ASCII 直接 `PassThrough`（交给宿主原样写入）。

回归：`cargo test -p ime-core --lib` 64 passed / `cargo test -p ime-session --lib` 116 passed，均 0 failed。

---

## 六、下一步建议（按性价比排序）

1. **B 的 partial/initials 保护**：`nova_can_repick()` 增加「输入是不完整编码（简拼/缩写/未成型）」时不提权 —— 现在 partial 类被 Nova 从 36% 拖到 25%。
2. **短英文/数字 token 保护**：2~4 字母紧邻中文或数字时（`9pm`/`-f`/`up`/`2 dang`）不应被当拼音解码；这是 D 赛道 01/03/04/11 四个子类全灭的主因。
3. **英文大小写规范化 + 字母错位纠错**：C 的 latin 子类（200 题）现在 8.5%，是最容易补的一块。
4. **混输输出补空格**：中文与英文词之间按 target 习惯插入单空格（官方 soft_norm 会吃掉 CJK 侧空格，但 ASCII 之间不会）。
5. **数字与多行保护**：数字串不拆开、输入换行保留。