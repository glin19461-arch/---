## M3 · 三层决策路由（完整版）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 三层：
##   层次1 本地规则    —— 零成本。走路 / 需求衰减 / 日程推进。**不走 LLM**。
##   层次2 触发判定    —— 零成本。判断 T1~T7 里哪条被满足（`TriggerJudge`）。
##   层次3 LLM 决策    —— 花钱。层次2 命中才走。
##
## 🔴 第 3 步范围：**打通到"决定该走 LLM"为止，不真调 LLM**。
##    `llm_enabled` 恒 false ⇒ `route == ROUTE_LLM` 只表示"若 LLM 开着我会调"。
##    第 3 步的硬指标仍是"零 LLM 调用"（llm_calls.jsonl 行数不变）。
##
## 🔴 第 4 步：`llm_enabled` 由 `ResidentAgent.llm_enabled` 决定（默认仍 false）。
##    `decide_by_llm()` 填实为**返回请求计划**（不自己发请求，见该函数注释）。
##
## 这个类是**纯路由器**：它自己不决策、不调 LLM、不碰世界，
## 只回答"这一 tick，这个 agent 该走哪条路"。
class_name DecisionRouter
extends RefCounted


## 路由结果
const ROUTE_LOCAL := "local"    # 层次1：本地规则有产出（零成本）
const ROUTE_LLM := "llm"        # 层次1 无产出 + 层次2 命中 → 决定走 LLM
const ROUTE_NONE := "none"      # 本地无话说 且 无触发

var local_enabled: bool = true
var triggers_enabled: bool = true     # 🔴 第 3 步起启用层次2
## 🔴 第 3 步恒 false —— 本步不真调 LLM。第 4 步才置 true。
##    它的存在是让"决定调"与"真调"这两件事在代码里是**分开的**。
var llm_enabled: bool = false

## 🔴 观测计数器：`decide_local()` 被调用了几次。
##    用途：验收⑧断言"每个 tick 本地决策只发生 1 次"（防重复决策）。
##    它只计数，不参与任何判定 —— 不影响路由结果。
var decide_local_calls: int = 0

var _rules: Dictionary = {}


func configure(rules: Dictionary) -> void:
	_rules = rules if rules is Dictionary else {}


# ============================================================
# 路由主入口
# ============================================================

## 完整路由决策（主入口）。
##
## 入参：
##   local_decision   —— **调用方已算好的**本地决策结果（避免重复决策）
##                       就是 `LocalRules.decide(view, resident, rules)` 的返回
##   prev_state       —— 调用方维护的状态包（透传给 TriggerJudge）
##   events_this_tick —— 本 tick 感知到的事件
##
## 返回：
##   {
##     "route": "local"|"llm"|"none",
##     "llm_candidate": bool,   # 是否"若 LLM 开着则调"（第3步恒不真调）
##     "rule": "",              # 命中的 config rule id（如 T5_valuable_encounter）
##     "trigger": "",           # 契约 trigger 值（如 T5_encounter）—— 填 Intent.trigger 用
##     "priority": 0,
##     "reason": "",
##     "context": {},           # 🔴 命中规则的上下文（含感知到的 event_id）—— 供 M3 填 Intent.caused_by
##     "candidates": [],        # 全部命中（按 priority 降序），便于观测
##   }
func route_decision(view: Dictionary, resident: Dictionary, local_decision: Dictionary,
		prev_state: Dictionary, events_this_tick: Array = []) -> Dictionary:
	var result := {
		"route": ROUTE_NONE,
		"llm_candidate": false,
		"rule": "",
		"trigger": "",
		"priority": 0,
		"reason": "",
		# 🔴 2026-10-03（M0 · caused_by 生产路径）：命中规则的 `context` 必须带出来。
		#    原因：`TriggerJudge._hit()` 已把"感知到的事件的 event_id"放进 `context`
		#    （T1 见 TriggerJudge.gd:164、T3 见 :246），但此前本函数只取 rule/trigger/
		#    priority/reason 四项，**把 context 丢了** ⇒ M3 拿不到上一跳 ⇒ 契约要求的
		#    `Intent.caused_by` 只能硬编码 ""（`日志schema.md` §3.1）⇒ L2 永远判 0。
		#    修：原样带出（深拷贝，防调用方改到候选表）。
		"context": {},
		"candidates": [],
	}
	if view.is_empty() or resident.is_empty():
		return result

	# ---- 🔴 层次0：到点类触发（**不受本地日程遮蔽**）----
	# 🔴🔴 2026-10-09（W-C67）：修复真机实测抓到的缺口 ——
	#    `T6_daily_summary`（22:00「每日总结」）**永远轮不到被评估**：
	#    22:00 是"回家/洗漱/睡觉"的日程密集时段 ⇒ 层次1 的本地规则**每 tick 都有产出**
	#    ⇒ 下面的层次1 早退 ⇒ T6 **连候选列表都进不去**（不是"被高优先级挤掉"）。
	#    实机证据：990 tick 真机跑，10 个居民**只有 4 个**产出 reflection
	#    （落在 tick 961/967/968/976 —— 恰好那几个 tick 本地空转的人）；且全库
	#    `llm_calls.jsonl` 24185 行里 `daily_summary` **总共 4 次 = 就那一次** ⇒ 此前从未真机跑通。
	#
	#    **为什么"到点类"要特殊照顾**：它的语义是「**到了这个时刻，我必然要做这件事**」
	#    （写日记/总结）—— 与「日程移动」正交（总结**不改世界动作**，只产 reflection，
	#    见 `ResidentAgent :480` 的 `kind=="summary"` 注释）。被日程遮蔽 = **该日永久丢失**
	#    （`summarized_day` 是**去重**不是**保底**，不延后重试）。
	#
	#    判据 = **规则配置里有 `at_game_seconds`**（现读 config，**不硬编码 `T6`**）——
	#    将来新增任何"到点类"规则只要带这个键，自动获得同样的待遇。
	if local_enabled and not local_decision.is_empty():
		var due: Array = evaluate_timed(view, resident, prev_state, events_this_tick)
		if not due.is_empty():
			var dtop: Dictionary = due[0]
			result["route"] = ROUTE_LLM
			result["llm_candidate"] = true
			result["rule"] = str(dtop.get("rule", ""))
			result["trigger"] = str(dtop.get("trigger", ""))
			result["priority"] = int(dtop.get("priority", 0))
			result["reason"] = str(dtop.get("reason", ""))
			# 🔴 2026-10-09（`W-C42`）：`cause`（LLM 起因）也要带出来 —— 否则
			#    `decide_by_llm()` 读不到它 ⇒ 走"到点类"路线时起因永远丢。
			result["cause"] = str(dtop.get("cause", ""))
			result["context"] = (dtop.get("context", {}) as Dictionary).duplicate(true)
			result["candidates"] = due
			# 🔴 不改 `local_decision` 的任何状态：这一 tick 走 LLM（总结），
			#    **日程该动还是照动** —— 由 M2 各自的落地路径决定（总结不产生 Intent）。
			return result

	# ---- 层次1：本地规则有产出 → 零成本，到此为止 ----
	if local_enabled and not local_decision.is_empty():
		result["route"] = ROUTE_LOCAL
		result["reason"] = "本地规则有产出，零成本处理"
		return result

	# ---- 层次2：触发判定 ----
	if not triggers_enabled:
		return result
	var hits: Array = evaluate_triggers(view, resident, prev_state, events_this_tick)
	result["candidates"] = hits
	if hits.is_empty():
		result["reason"] = "本地无产出，且无触发命中"
		return result

	# 取 priority 最高的一条（TriggerJudge 已按 priority 降序 + rule 字典序排好）
	var top: Dictionary = hits[0]
	result["route"] = ROUTE_LLM
	result["llm_candidate"] = true
	result["rule"] = str(top.get("rule", ""))
	result["trigger"] = str(top.get("trigger", ""))
	result["priority"] = int(top.get("priority", 0))
	result["reason"] = str(top.get("reason", ""))
	# 🔴 2026-10-09（`W-C42`）：`cause` 与 `reason` **不是一回事**（拆开的两条口径）。
	result["cause"] = str(top.get("cause", ""))
	# 🔴 把命中规则的 context 原样带出（含感知到的 event_id）。
	#    见本函数文档注释里"context 必须带出来"的说明。
	result["context"] = (top.get("context", {}) as Dictionary).duplicate(true)

	# 🔴 第 3 步到此为止：即使 llm_candidate = true，也**不发起任何 LLM 请求**。
	#    真正发请求在 `decide_by_llm()`（第 4 步实现）。
	return result


## 便捷包装：只返回路由通道名。
## 🔴 `events_this_tick` 是**带默认值的追加参数** —— 兼容裁决定版的 4 参调用，
##    但要正确判定 T1/T3（依赖事件），调用方应把本 tick 事件传进来。
func route(view: Dictionary, resident: Dictionary, local_decision: Dictionary,
		prev_state: Dictionary, events_this_tick: Array = []) -> String:
	var d := route_decision(view, resident, local_decision, prev_state, events_this_tick)
	return str(d.get("route", ROUTE_NONE))


## 本地决策（避免调用方各写一份，导致两处逻辑漂）
## 🔴 `route_decision()` **不会**再调这个 —— 本地结果必须由调用方传入，
##    否则同一 tick 会决策两次。计数器 `decide_local_calls` 就是给验收断这个的。
func decide_local(view: Dictionary, resident: Dictionary) -> Dictionary:
	decide_local_calls += 1
	if not local_enabled:
		return {}
	return LocalRules.decide(view, resident, _rules)


# ============================================================
# 层次2 触发判定（转调 TriggerJudge）
# ============================================================

## 第 3 步**真实实现**（第 1 步这里是 push_warning 占位）。
## 返回命中的触发列表（可能多条），按 priority 降序。
func evaluate_triggers(view: Dictionary, resident: Dictionary,
		prev_state: Dictionary, events_this_tick: Array) -> Array:
	return TriggerJudge.evaluate(view, resident, prev_state, events_this_tick, _rules)


## 🔴 2026-10-09（W-C67）：**只评估「到点类」触发**（规则配置里有 `at_game_seconds`）。
## 用途 = `route_decision()` 的「层次 0」—— 到点类不受本地日程遮蔽（详见那里的长注释）。
## 位置与 `evaluate_triggers` **紧邻且同签名风格**：将来若要加"只评估某类"的口径，
## 应该往这里加参数，而不是在 `route_decision` 里手写判别。
func evaluate_timed(view: Dictionary, resident: Dictionary,
		prev_state: Dictionary, events_this_tick: Array) -> Array:
	return TriggerJudge.evaluate(view, resident, prev_state, events_this_tick, _rules, true)


# ============================================================
# 层次3（第 4 步实现）
# ============================================================

## 层次3 LLM 决策 —— **第 4 步实现**。
##
## 🔴 **本函数是纯路由器的一部分：它只负责"把命中包装成请求计划"，不自己发请求。**
##    为什么不在路由器里发：`request()` 是异步的，回调必须回到**持有 pending 状态
##    的那个 ResidentAgent** 身上（否则回调找不到"这次请求是为谁发的"）。
##    路由器是**无状态的**（每次 `configure()` 都重建 rules），把 pending 挂这里
##    会在多 agent 共享路由器时串线。
##
## 所以这里返回的是一个**请求计划**（plan），由 `ResidentAgent._handle_llm_route()`
## 拿去做成本闸门 + 组装 prompt + 真正 `request()`：
##   {
##     "ok": bool,           # 是否可发（路由/配置层面；不含成本闸门）
##     "rule": "...",        # 命中的 config rule id
##     "trigger": "...",     # 契约 trigger 值
##     "priority": int,
##     "reason": "...",      # 路由**诊断**口径（可含裸 id / 门槛数，只进日志）
##     "cause": "...",       # 🔴 2026-10-09（`W-C42`）**LLM 起因**口径（**人话**，进 prompt）
##     "temperature": float, # 由 trigger 决定（T3 用高温）
##   }
##
## 🔴🔴 2026-10-04（`W-C30` 甲-A · M0 裁决 §2.4）：**本计划里原有 `prompt_hint` 字段，已删。**
##    理由：它与 `reason` **赋的是同一个值**（`str(hit.get("reason",""))`）⇒ 两份重复 = 两处漂移源；
##    且它**全库零消费方**（`grep -rn prompt_hint src/` 当时只剩注释/默认值/赋值三处）。
##
## 🔴🔴 2026-10-09（`W-C42`）：**`reason` 的"双身份"已废除 —— 拆成 `reason`（诊断）+ `cause`（LLM）。**
##    历史：`W-C30` 当时把二者**合并**到 `reason`（理由：`prompt_hint` 与 `reason` 赋值相同 ⇒ 去重）。
##    但后来发现**合并是错的**：诊断口径**需要**裸 id/门槛数（排查用），
##    而这些**进了 LLM prompt 就是噪音**（T3 的 `"…res_02…9 ≥ 5"`）。
##    ⇒ 现在按**消费者**拆字段：`reason` → 日志；`cause` → prompt。
##      ⚠️ 这不是"又改回去了"—— `prompt_hint` 当年是**同值的冗余副本**（删得对）；
##      现在的 `cause` 是**不同内容的另一次表达**（人话 vs 诊断），是**拆分**不是还原。
##
## 🔴 `hit` 为空 / 不合法 → `ok = false`（调用方必须走兜底，不得裸发）。
func decide_by_llm(_view: Dictionary, _resident: Dictionary, hit: Dictionary) -> Dictionary:
	var plan := {
		"ok": false,
		"rule": "",
		"trigger": "",
		"priority": 0,
		"reason": "",
		# 🔴 2026-10-09（`W-C42`）：`cause` = **LLM 起因口径**（人话），与 `reason`（诊断口径）分开。
		"cause": "",
		"temperature": 0.4,
	}
	if not llm_enabled:
		# 路由层自己也是封顶的 —— 即使有人绕过 llm_enabled 直接调，也不放行
		plan["reason"] = "路由器 llm_enabled=false（第 3 步及以前的行为）"
		return plan
	if hit.is_empty():
		plan["reason"] = "无触发命中 → 无 LLM 决策任务"
		return plan

	var trigger := str(hit.get("trigger", ""))
	if trigger == "":
		plan["reason"] = "命中缺少 trigger 字段"
		return plan

	plan["ok"] = true
	plan["rule"] = str(hit.get("rule", ""))
	plan["trigger"] = trigger
	plan["priority"] = int(hit.get("priority", 0))
	# 🔴 2026-10-04（`W-C30` 甲-A）：`reason` = **路由诊断口径**
	#    （`route_decision` 的 `:112` 把它带进 `route_result["reason"]`，进诊断日志）。
	# 🔴🔴 2026-10-09（`W-C42`）：**拆出 `cause`（LLM 起因口径）** —— 不再是"一个字段两处共用"。
	#    为什么拆：`reason` 是**给开发者看**的（可以含裸 id / 门槛数 / 内部术语），
	#    而它此前**同时**被喂进 LLM 的 `trigger_reason` 块 ⇒ T3 那句
	#    `"同地点（plaza）感知到 res_02 的冲突，重要性 9 ≥ 5"` 原样进了 prompt = 噪音。
	#    ⇒ 现在：
	#      · `reason` → 只进诊断日志（`route_result["reason"]`）；
	#      · `cause`  → 只给 prompt（`ResidentAgent._handle_llm_route` 读它，
	#        经闸门白名单筛"语义靠起因承载"的 trigger，再传 `build_pack`）。
	#    ⚠️ `cause` 允许为空（该 trigger 的语义不靠起因承载）⇒ 空串 ⇒ 块整块不发。
	plan["reason"] = str(hit.get("reason", ""))
	plan["cause"] = str(hit.get("cause", ""))
	# 🔴 与 ResidentAgent._temperature_for 同口径：T3 冲突用高温
	plan["temperature"] = 0.8 if trigger == "T3_conflict" else 0.4
	return plan
