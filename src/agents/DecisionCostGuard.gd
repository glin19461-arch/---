## M3 · 游戏日成本闸门（决策路径专用）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 职责：**在发请求之前**，按"本游戏日累计真调次数"判断该不该继续调 LLM。
##
## 契约与红线依据：
##   - `MANUAL.md:143`（S5 判据）+ **REQ-029 / REQ-032**（2026-10-04）成本红线 ——
##       **随「参与者数」缩放**：上限 = ¥0.037 × **参与者数** / 游戏日（目标 = 上限 ÷ 1.2）
##       🔴 **参与者数 = 居民数 + 非居民参与者数**（`REQ-032`：上乙后玩家会引发居民的额外决策
##          ⇒ 「世界里只有居民会花钱」的前提不再成立）。
##       当前 **10 居民档**：**无玩家在场** ⇒ 上限 ¥0.370 / `block_calls()` **94**；
##                          **玩家在场**   ⇒ 上限 ¥0.407 / `block_calls()` **104**。
##       （5 居民档：目标 ≤ ¥0.154 / 上限 ≤ ¥0.185）
##   - `docs/提示词/M3-Agent认知层.md:395-415` 成本红线正文（已同步 REQ-029）
##   - `docs/流程/审批/M3-方案审批意见-第4步.md` §四.2：**禁止**用"配额 7 次/居民"当总预算
##       —— 它**不含 T2**（同地点日程切换），会漏算
##
## 🔴 日调用量有三个不同的数，别混（10 居民档）：
##     · **结构性上界（只看日程）** = T3(2)+T4(1)+T5(2)+T7(2) = 7/人/日 × 10 = 70
##                             + T2 同地点块切换（E-6 档 ≈50）= **120/日**
##     · **Σ配额上界**（`frequency_budget`：16/人/日）= **160/日** —— **取不到**
##       （T5 有 cooldown、T8 有 per-pair 冷却）
##       ⚠️ 2026-10-09（`W-C39` 点③）：此处此前写 "15/人/日 = 150/日" —— **已过期**
##          （T3 配额 2→1 后为 16/人/日）。现读 `config/decision_rules.json`
##          的 `frequency_budget.expected_calls_per_day_per_agent`（勿抄本注释）。
##     · **E-6 实测日均 ≈ 72/日**（逐日 63~79；1449 次 ÷ 20 游戏日，M0 E-6 报告 §4）
##   ⇒ **本类不按这些"上界"守线，而是按 `block_calls()` 守线** ——
##     判「有没有破线」只看 `block_calls() × COST_PER_CALL_CNY`，不看 Σ配额。
##   ⚠️ **结构性上界 120 > `block_calls()`** ⇒ 理论上最坏情况会有拒发；
##      但 E-6 实测**逐日峰值 79 < 该值**，且 E-6 期间 `reason=budget` 被拒 **0 次**
##      ⇒ **自然速率下不会触发**。⇒ 但这是"没跑到"，不是"证明它安全"（见 3c 本步的教训）。
##
## 🔴 单次成本常量现在是 **E-6 真机实测**（10 人档）—— 见 `COST_PER_CALL_CNY` 注释。
##    🔴 **不解析 `llm_calls.jsonl` 的 `cost_cny` 字段** ——
##    (a) Mock 下它恒 0；(b) **真机行上它也没被写入**（E-6 那批 1499 行 `cost_cny` 全为 0）
##    ⇒ 读它 = 恒 0 假绿。**要成本就按 `tokens` × `config/llm_config.json` 的 pricing 现算。**
##
## 🔴 与 M1 的 ¥10 / ¥30 是**两套尺度**，不要混：
##    M1 的 `quota.daily_cost_warn_cny` / `daily_cost_hard_stop_cny` 按**现实日**累计
##    （防死循环烧钱）；本类按**游戏日**累计（验收红线）。
##    一个游戏日 = 300 现实秒（`world_config.reality_seconds_per_game_day`）。
class_name DecisionCostGuard
extends RefCounted


## 单次成本（元）—— 🔴 **混合口径**（decision + dialogue 加权），不是单一模板的价。
##
## 口径演进（每次都是**实测**，不是推算）：
##   · 5 人档真机实测 = ¥0.0027548（阶段 0 探针，`data/logs/_m3_cost_probe.json`）
##   · 10 人档 / **纯 decision 模板** = ¥0.0038692（E-6：¥5.6065 ÷ 1449 次，20 游戏日）
##   · 10 人档 / **decision + dialogue 混合** = **¥0.0039059**（T9 长跑：¥5.7885 ÷ 1482 次）
##
## 🔴 **为什么 +0.95%**：T9 旁听反应走的是 `dialogue.tmpl`（比 `decision.tmpl` 多一个
##    `partner_overheard` 块 + `history` 末条）⇒ 拉高了均值。
##    ⇒ **守线要按混合口径取**，否则 T9 一开就把理论上限顶破 0.29%（M0 裁决 T9 §3 实测）。
##
## 出处：`docs/流程/裁决/M0-裁决-T9旁听反应.md` §3/§5 ｜ 复算方法同 E-6 的逐笔求和。
##
## 🔴 **别用"token 比例 × 基准单价"反推本值** —— 会算错：
##    本地 `estimate_tokens` 低估约 30%（估算 1067~1405 vs API 实际 `tokens.in` **均值 ≈1644**）
##    ⇒ 用 1405 反推得 ¥0.00340、用 1067 反推得 ¥0.00339，都**低于**实测。
##    **本常量是"真实花费 ÷ 真实次数"，不是从 token 推算的。**
##    （10 次探针，`data/logs/_m3_cost_probe.json`；见 `docs/流程/裁决/M0-裁决-C第2步M5铺量与成本破线.md` §2.1）
##
## 🔴 **现测指令**（下次重估单价时跑；⚠️ `llm_calls.jsonl` 跨运行累积，
##    **必须先减去起跑基线行数**，否则会把旧跑的调用算进来）：
##    ```
##    python -c "
##    import json,collections
##    P,Q=2e-6,8e-6; s=n=0; ins=[]
##    for l in open('data/logs/llm_calls.jsonl',encoding='utf-8'):
##        r=json.loads(l); t=r.get('tokens') or {}
##        if r.get('ok') and r.get('provider')=='deepseek':
##            s+=t.get('in',0)*P+t.get('out',0)*Q; n+=1; ins.append(t.get('in',0))
##    print('n=%d 总额=%.4f 单次=%.7f in均值=%.1f'%(n,s,s/n,sum(ins)/n))"
##    ```
const COST_PER_CALL_CNY := 0.0039059

## ============================================================
## REQ-029 的三个系数 —— **公式的唯一来源**
## ============================================================
## 🔴 2026-10-04（W-C19 · 守线动态化）：三个阈值**不再是常量，改运行期按公式算**。
##    理由（派单 §1）：`REQ-029` 原文就是公式，常量只是**手工缓存** ⇒ 实现没追认契约；
##    今天是**一天内改了 3 次**（134→109→95→94），每次要同步 5 处（漏过一次 ⇒ 假红）；
##    且用户已定 **Q10：人口会变** ⇒ 常量方案在人口动态下**直接失效**。
const DAILY_COST_UP_CNY_PER_RESIDENT := 0.037    # 上限 = 本系数 × 居民数
const DAILY_COST_TARGET_DIVISOR := 1.2           # 目标 = 上限 ÷ 本值
const WARN_RATIO_OF_BLOCK := 0.83                # WARN = ceil(BLOCK × 本值)

## ---- 记忆化（⚠️ `agent_count` 必须有：`snapshot()` 走 HUD，可能**每帧**被调）----
##
## 🔴 **`agent_count` 记忆化是安全的**：它只在**两次运行之间**变（读 config 得到），
##    同一进程内不变 ⇒ 进程内缓存 = 正确。
## 🔴 **副作用（要如实知道）**：**同一进程内改 config 不会即时生效**，要重开进程。
##    ⇒ 这正是 RV（把 `agent_count` 改成 7、**跑一次**）能证明"守线自动跟着变"的前提。
##
## 🔴🔴 **但 `block_calls()` / `daily_cost_up_cny()` 现在【不记忆化】**（2026-10-04 · `W-C24`）：
##    分母里已含**非居民参与者**，而后者将来会跟着 Q10（人口动态）变 ⇒
##    与其在**两个**地方各自缓存、不如只缓存真正稳定的那个（config 来的 `agent_count`），
##    剩下一步运行期加法的开销可忽略。
static var _agent_count_memo: int = -1

## 🔴🔴 W-C91（P8-S1）：**运行期居民数**（人口动态后 config 不再等于真相）。
##
## 0 = 未接管 ⇒ 退回读 config（老行为，纯配置环境/单测不受影响）。
## `AgentManager.build()` 与将来的人口变动（到来/离开/死亡）都必须调 `set_live_agent_count()`，
## 否则护栏会按**历史上线时的人数**算上限 —— 加人 ⇒ 该拒的没拒（超支）；
## 减人 ⇒ 该放的被拒（居民行为静默变少，而且断言可能全绿）。
static var _live_agent_count: int = 0

## 接管居民数（人口变动时调用）。传 0 或负数 ⇒ 退回读 config。
static func set_live_agent_count(n: int) -> void:
	_live_agent_count = maxi(n, 0)


## 放弃接管，回到读 config（**单测用**：验配置口径时先调它，别让上一个用例的人数漏进来）。
static func clear_live_agent_count() -> void:
	_live_agent_count = 0


## 当前居民数：**运行期接管值优先**，否则读 `config/world_config.json`。
static func agent_count() -> int:
	if _live_agent_count > 0:
		return _live_agent_count
	if _agent_count_memo < 0:
		_agent_count_memo = WorldConfigLoader.as_int(
				WorldConfigLoader.load_world_config().get("agent_count", 0), 0)
	return _agent_count_memo


## 🔴 **非居民参与者数**（`REQ-032`）—— 世界里"非居民但会引发决策"的实体数。
##
## 当前 = **1**（世界上有一个玩家）。
##
## 🔴🔴 **不按"玩家有没有位置"算** —— 这是 **2026-10-04 实测纠正**：
##    长跑（5 日）实测发现 `T2_schedule` **有 10 条 `target=player`**，其中一位居民**在自己铺子里**
##    （离玩家 ≈2900 px）却写下「**门口站个生面孔**」并**对着玩家说话**。
##    根因：`PromptBuilder.render_resident_list()` **只给 id(name)、不给距离**，而 `others` **无条件含玩家**
##    ⇒ **玩家只要在名单里就能被选为目标、与有没有位置无关**。
##    ⇒ 若按"有位置才算"，会在"名单里有、位置还没置位"的窗口期**低估预算**。
##    ⚠️ 这一条**不是 bug 修复**，是**口径修正**；而「居民隔着半个镇说话」**已修复** ——
##    `W-C29`（2026-10-04）让 `PromptBuilder.render_resident_list()` **渲染距离**
##    （`others[*].distance_tiles`），居民不再"看不见玩家在哪却照样对着他说话"。
##    🔴 但**本函数的计数口径不变**：玩家**仍在** `others` 里、**仍可能被选为目标**
##    （渲染距离只是让 LLM 知道远近，不改变"名单里有他"这个事实）。
## ⚠️ Q10 引入更多非居民参与者时，改成运行期计数 —— **调用点不用动**。
static func non_resident_participants() -> int:
	return 1


## 🔴 **参与者数** = 居民数 + 非居民参与者数。**`REQ-032` 的分母，唯一来源。**
static func participants() -> int:
	return agent_count() + non_resident_participants()

## 本日**硬闸门**（REQ-029）：`floor(上限 ÷ 单价)`。
##
## 🔴 **为什么是 floor**：`allow()` 的判据是 `<` ⇒ **实际放行 `block_calls()` 次**
##    ⇒ 必须 `block_calls() × COST_PER_CALL_CNY ≤ 上限`。**取大 1 就破线。**
## 🔴 **为什么运行期算**：居民数动态（Q10）+ 参与者数随即变（`REQ-032`）⇒ 常量方案"一变就错"。
##    现档验算（10 居民）：**无玩家** `floor(0.370 ÷ 0.0039059) = floor(94.73) = **94**`
##    ⇒ `94 × 0.0039059 = ¥0.367155 ≤ ¥0.370` ✅；取 95 ⇒ `¥0.371061` **> ¥0.370** ❌。
##    **玩家在场** `floor(0.407 ÷ 0.0039059) = floor(104.20) = **104**`
##    ⇒ `104 × 0.0039059 = ¥0.406214 ≤ ¥0.407` ✅；取 105 ⇒ `¥0.410120` **> ¥0.407** ❌。
static func block_calls() -> int:
	return int(floor(daily_cost_up_cny() / COST_PER_CALL_CNY))

## 本日**警告线**：`ceil(block_calls() × 0.83)` → 越过即 `push_warning`（不阻断）。
## 🔴 必须 `< block_calls()`，否则"没警告就先拒"（断言不变量专抓）。
static func warn_calls() -> int:
	return int(ceil(float(block_calls()) * WARN_RATIO_OF_BLOCK))

## 上限（元 / 游戏日）= `¥0.037 × 参与者数`（`REQ-029` + `REQ-032`）。**判据本体。**
static func daily_cost_up_cny() -> float:
	return DAILY_COST_UP_CNY_PER_RESIDENT * float(participants())

## 目标（元 / 游戏日）= 上限 ÷ 1.2。
static func daily_cost_target_cny() -> float:
	return daily_cost_up_cny() / DAILY_COST_TARGET_DIVISOR

## 观测用日调用量基线（**不参与判定**，只进 `snapshot()` 供对照）
## 🔴 口径（M0 裁决 §2.3）：**与 `warn_calls()` 同源**。
##    ⚠️ 它**不等于**结构性上界（10 人档 ≈ 120 = 7×10 + T2 50），
##    也**不等于**实测日均。它表达的是「本日**允许量级**的上沿」。
static func expected_calls_per_day() -> int:
	return warn_calls()


## 本游戏日累计的真调次数（全局，全体居民合计）
var _calls_total: int = 0
## 每居民子计数（仅观测，**不参与拒发判定**）
var _calls_by_agent: Dictionary = {}
## 当前游戏日
var _day: int = -1
## 本日是否已发过警告（防刷屏 —— 只警告一次）
var _warned: bool = false


# ============================================================
# 查询
# ============================================================

## 是否允许再发一次请求。
## 🔴 本函数**不推进状态**（纯查询），调用方在真正发出后再 `note_call()`。
##
## 🔴 判据是 **`<`**（不是 `<=`）。原因是**调用时序**：`allow()` 在 `note_call()` **之前**被调，
##    所以它看到的是「**已发次数**」，而不是「即将发出的第几次」（下表以 10 人档 94 为例）：
##      第 94 次请求前：`_calls_total == 93` → `93 < 94` → 放行 → 发完变成 94 次（¥0.367155）
##      第 95 次请求前：`_calls_total == 94` → `94 < 94` → **拒发**
##    ⇒ 实际最多放行 **94 次 = ¥0.367155 ≤ ¥0.370** ✅
##
## 🔴 若写成 `<=`：第 95 次请求前 `94 <= 94` = true → **放行** → 95 次 = **¥0.371061 破上限** ❌
##    这正是 M0 验收裁决 §四.1 抓到的 off-by-one。**根因是 M0 措辞自相矛盾**
##    （同文件 §3.4 写「≤65」、§4.2 写「>65 拒发」，已自纠），**不是执行错误**。
##
## 🔴 判据的最高依据是「**成本不破上限**」（REQ-029：¥0.037 × 居民数），不是任何一处措辞
##    —— 措辞会自相矛盾，成本不会。
## 🔴 **2026-10-04（守线动态化）**：`block_calls()` 是**运行期按公式算的**（不是常量），
##    所以居民数一变，这里自动跟着变 —— 不需要任何人同步任何常量。
func allow(day: int) -> bool:
	_sync_day(day)
	return _calls_total < block_calls()


## 本日是否已越过警告线（`warn_calls()`）。调用方据此 push_warning 一次。
## ✅ 83% 口径（`warn_calls = ceil(block_calls × 0.83)`）落在**目标线下方** ——
##    即"警告"发出时尚未破目标线，符合告警的本意。
##    （注：BLOCK=109 那档因 `0.83 < 1/1.2 = 0.8333`，警告曾落在目标线**上方**；
##      现档取整回落到下方。两者都合规，口径未变 —— M0 裁决 §2.3。）
func should_warn(day: int) -> bool:
	_sync_day(day)
	return _calls_total >= warn_calls() and not _warned


## 标记"警告已发"（避免每 tick 刷屏）
func mark_warned() -> void:
	_warned = true


## 记一次**真调**（只在请求真正发出后调用，即 `rid > 0`）。
func note_call(day: int, agent_id: String = "") -> void:
	_sync_day(day)
	_calls_total += 1
	if agent_id != "":
		_calls_by_agent[agent_id] = int(_calls_by_agent.get(agent_id, 0)) + 1


## 本日预计成本（元）—— 按 `COST_PER_CALL_CNY` 推算。
## ✅ 该单价是 **实测级混合口径**（decision + dialogue 加权）；见其注释的出处与现测指令。
func estimated_cost(day: int) -> float:
	_sync_day(day)
	return float(_calls_total) * COST_PER_CALL_CNY


func calls_total() -> int:
	return _calls_total


func calls_of(agent_id: String) -> int:
	return int(_calls_by_agent.get(agent_id, 0))


## 观测快照（挂到 `get_ui_state()` 的 `cost_guard` 子树）
## 🔴 2026-10-04：三个门限**全部现算**（`block_calls()` 等）—— 不再读常量。
func snapshot() -> Dictionary:
	var blk := block_calls()
	return {
		"day": _day,
		"calls_total": _calls_total,
		"calls_by_agent": _calls_by_agent.duplicate(true),
		"estimated_cost_yuan": float(_calls_total) * COST_PER_CALL_CNY,
		"warn_calls": warn_calls(),
		"block_calls": blk,
		"warned": _warned,
		# 🔴 与 `allow()` 同口径：`allow()` 在 `_calls_total >= block_calls()` 时返 false
		#    （即"已满额"，第 block_calls() 次发完后就封）。写成 `>` 会让 HUD 显示"还能发"但实际已拒。
		"blocked": _calls_total >= blk,
		"expected_calls_per_day": expected_calls_per_day(),
		# 🆕 REQ-029 的两个元金额（HUD / 观测可直读，省得再算）
		"daily_cost_up_yuan": daily_cost_up_cny(),
		"daily_cost_target_yuan": daily_cost_target_cny(),
		"agent_count": agent_count(),
		# 🆕 REQ-032：分母的两个分量（观测/HUD 可直读，省得再推）
		"non_resident_participants": non_resident_participants(),
		"participants": participants(),
	}


## 跨日归零。测试用（正常由 `_sync_day` 自动触发）。
func reset() -> void:
	_calls_total = 0
	_calls_by_agent = {}
	_day = -1
	_warned = false


# ============================================================
# 内部
# ============================================================

## 发现跨日 → 本日计数与警告标记归零。
## 🔴 判据是**游戏日变化**，不是"新的一天开始了"的时间点 —— 与 TriggerJudge.day_rolled_over 同口径。
func _sync_day(day: int) -> void:
	if _day == day:
		return
	_day = day
	_calls_total = 0
	_calls_by_agent = {}
	_warned = false
