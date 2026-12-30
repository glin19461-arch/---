## M3 · 触发判定（T1~T7）—— 层次2
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 职责：**只判断"该不该触发"，不做决策、不产 Intent、不写世界。**
## 判定结果由 `DecisionRouter` 裁决（按 priority + 配额取一条）。
##
## 契约依据（逐条对照，不凭记忆）：
##   - `config/decision_rules.json` 的 `rules`（**dict，7 个键**，不是数组）
##   - `docs/架构说明.md §2.1` 触发条件表
##   - `docs/契约/日志schema.md §4.1` 链根分类（判定"自发/受配额"的唯一权威）
##   - `src/contract/Types.gd`（TRIGGERS / CONFLICT_ACTIONS / SECONDS_PER_GAME_DAY）
##
## 🔴 硬约束：
##   1. 全 static、**无成员变量** —— 判定是纯逻辑
##   2. **不得有副作用** —— 不写世界、不改自身状态、不发信号
##      （`evaluate` 内部会**只读**地调 GameState 取数据，读不算副作用）
##   3. 阈值一律从 `rules`（config）读，**不硬编码**
##
## ============================================================
## 🔴 时间口径：一律用「累计游戏秒」，不用「当日秒」
## ============================================================
## 契约 `IWorld.gd:36` 写明 `game_seconds` 是**当日秒 0..86399，每天归零**。
## 凡跨日比较（T5 冷却 3600s、T4 阻塞 1800s）用当日秒会算出负数 → 判定错乱。
## 统一口径：`abs_seconds(day, gsec) = day * 86400 + gsec`
##
## ============================================================
## 🔴 两套命名：config 的"规则 id" ≠ 契约的"trigger 值"
## ============================================================
##   config rule id            契约 Types.TRIGGERS
##   T1_player_dialogue   →    T1_player
##   T2_schedule_transition →  T2_schedule
##   T3_social_conflict   →    T3_conflict
##   T4_schedule_blocked  →    T4_blocked
##   T5_valuable_encounter →   T5_encounter
##   T6_daily_summary     →    T6_summary
##   T7_seed_response     →    T7_seed
## M3 产出 Intent 时填的是**右边的值**（契约要求 ∈ Types.TRIGGERS）。
## `RULE_TO_TRIGGER` 是这两套命名之间**唯一的桥**。
class_name TriggerJudge
extends RefCounted


## config rule id → 契约 trigger 值（见文件头）
const RULE_TO_TRIGGER := {
	"T1_player_dialogue": "T1_player",
	"T2_schedule_transition": "T2_schedule",
	"T3_social_conflict": "T3_conflict",
	"T4_schedule_blocked": "T4_blocked",
	"T5_valuable_encounter": "T5_encounter",
	"T6_daily_summary": "T6_summary",
	"T7_seed_response": "T7_seed",
	"T8_addressed": "T8_addressed",
	# 🔴 2026-10-04（L2 跨第三方 · W-C11）：trigger 与 rule id **同名**（同 T8 惯例，M0 裁决）。
	"T9_overheard": "T9_overheard",
	# 🔴 2026-10-04（P1「乙」第 2 步）：同上，rule id == trigger（M0 裁决）。
	"T10_approach_player": "T10_approach_player",
}

## 🔴 **旁听标记**的键名（2026-10-04 · T9）。
##
## `AgentManager._on_event_committed` 把同一条 dialogue 分发给**在场的第三人**时，
## 在 `push_event()` 的**载荷字典**里打上这个键（值 `true`）⇒ `judge_t9` 才认它。
##
## 🔴 **它不是 `EventRecord` 字段、不进日志、不进契约** —— 只是感知流里的一次性标记。
##    为什么要标记而不是"看 target≠我 就行"：那样**任何**对话事件都可能被 T9 认领，
##    包括将来别的原因喂进来的 dialogue ⇒ 语义会糊。标记让"这条是旁听来的"是**显式**的。
const OVERHEARD_MARKER := "is_overheard"

## 🔴 "自发"规则集合 —— 只有这些进配额计数器。
## 判据权威：`docs/契约/日志schema.md §4.1`（链根 == "spontaneous" 的即 T3/T4/T5/T7）。
## config 里只有这四条有 `max_trigger_per_day`，与该集合**完全吻合**（三处独立印证）。
## T1(player) / T2(schedule) / T6(schedule) / local_rule(schedule) 一律**不受配额**。
const SPONTANEOUS_RULES := [
	"T3_social_conflict", "T4_schedule_blocked",
	"T5_valuable_encounter", "T7_seed_response",
]

## T4 的"本地失败"阈值：连续被拒次数（主对话裁决 Q3：≥2）
const LOCAL_FAIL_STREAK_THRESHOLD := 2


# ============================================================
# 入口
# ============================================================

## 判定本 tick 命中的全部触发。
##
## 入参：
##   view            —— `IWorld.get_agent_view(agent_id)` 的返回
##   resident        —— `IWorld.get_resident(agent_id)` 的返回（读 schedule / relations）
##   prev_state      —— **调用方维护**的状态包（见下）
##   events_this_tick—— 本 tick 感知到的事件（EventRecord 数组）
##   rules           —— config/decision_rules.json 解析结果（整个 config 或 `rules` 子字典都可）
##
## `prev_state` 字段（🔴 **由调用方 ResidentAgent 维护，TriggerJudge 只读不写**）：
##   "schedule_index": int     上一 tick 的日程块下标；-1 = 尚未初始化
##   "day": int                上一 tick 的游戏日
##   "summarized_day": int     最后一次生成日报的 day；0 = 从未
##   "trigger_counts": {}      {"T3_social_conflict": 2, ...} **当日**各规则已触发次数
##   "last_trigger_abs": {}    {"T5_valuable_encounter": <累计游戏秒>} 各规则上次触发时刻（per-agent 兜底）
##   "last_trigger_abs_by_target": {}  {"T5_valuable_encounter": {"res_04": <累计秒>}} **对同一对象**的上次触发
##                                    （🔴 2026-10-10 `W-C73`：per-target 冷却；读不到则回退 per-agent）
##   "player_acquainted": bool 是否跟玩家聊过（`_player_dialogue` 非空）⇒ 是则 T5 不再招呼玩家
##   "blocked_since_abs": int  T4 阻塞起点（累计游戏秒）；-1 = 未阻塞
##   "local_fail_streak": int  本地路径连续被拒次数（T4 的 requires_local_failure）
##
## 返回：命中列表 `[{rule, trigger, priority, reason, context}, ...]`，按 priority 降序
##      （同 priority 按 rule 字典序，保证**可复现**）。
##      **返回空数组 = 本 tick 无触发**（正常结果，不是错误）。
static func evaluate(view: Dictionary, resident: Dictionary,
		prev_state: Dictionary, events_this_tick: Array,
		rules: Dictionary, only_timed: bool = false) -> Array:
	var out: Array = []
	if view.is_empty() or resident.is_empty():
		return out

	var rmap := _rules_map(rules)
	var st: Dictionary = prev_state if prev_state is Dictionary else {}
	var events: Array = events_this_tick if events_this_tick is Array else []

	var my_id := str(view.get("agent_id", ""))
	var self_state: Dictionary = view.get("self_state", {})
	var my_location := str(self_state.get("location", ""))

	var day := int((view.get("time", {}) as Dictionary).get("day", 1))
	var gsec := int((view.get("time", {}) as Dictionary).get("game_seconds", 0))
	var cur_abs := abs_seconds(day, gsec)

	# 🔴 2026-10-09（W-C67 · 「到点类触发」不受本地日程遮蔽）：`only_timed = true`
	#    ⇒ **只评估到点类规则**（判据 = 规则配置里有 `at_game_seconds`），其余全跳过。
	#    调用方 = `DecisionRouter.route_decision()` 的「层次 0」（见那里的说明）。
	if only_timed:
		_append_if(out, judge_t6(st, rmap, day, gsec))
		out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if int(a.get("priority", 0)) == int(b.get("priority", 0)):
				return str(a.get("rule", "")) < str(b.get("rule", ""))
			return int(a.get("priority", 0)) > int(b.get("priority", 0)))
		return out

	# ---- T1 玩家对话（最高优先级，不受配额）----
	_append_if(out, judge_t1(my_id, events, rmap))

	# ---- T8 被搭话（🆕 2026-10-03，居民对居民；配额自制，见 judge_t8 注释）----
	_append_if(out, judge_t8(my_id, events, st, rmap))

	# ---- T9 旁听反应（🆕 2026-10-04，L2 跨第三方；配额自制，见 judge_t9 注释）----
	_append_if(out, judge_t9(my_id, events, st, rmap))

	# ---- T3 社交冲突（同地点感知）----
	var actor_locs := _actor_locations(events, my_id)
	_append_if(out, judge_t3(my_id, my_location, events, actor_locs, st, rmap))

	# ---- T5 高价值偶遇（距离判定走 IWorld.get_nearby_agents，不自算坐标）----
	var t5_cfg := _rule_cfg(rmap, "T5_valuable_encounter")
	var t5_radius := int(t5_cfg.get("max_distance_tiles", 2))
	var nearby: Array = GameState.get_nearby_agents(my_id, t5_radius)
	var t5_hit := judge_t5(my_id, nearby, resident.get("relations", {}), st, rmap, cur_abs)
	# 🔴 2026-10-09（`W-C42`）：T5 的 `cause` 在**这里**补（不在 `judge_t5` 里），
	#    因为 `judge_t5` 是**纯逻辑**（只吃 `nearby` 的 **id 列表**，拿不到显示名），
	#    而显示名要查 `GameState`。若把查询塞进 `judge_t5` ⇒ 它就不再纯、单测也得起 GameState。
	#    ⇒ 分工：`judge_t5` 出 `reason`（诊断，含 id/门槛）；本处按 `context.target` 补 `cause`（人话）。
	if not t5_hit.is_empty():
		t5_hit["cause"] = _t5_cause(str((t5_hit.get("context", {}) as Dictionary).get("target", "")))
	_append_if(out, t5_hit)

	# ---- T10 主动靠近玩家（🆕 2026-10-04，P1 乙；配额自制，见 judge_t10 注释）----
	# 🔴 半径与 T5 **分开算**：`approach_radius_tiles` 缺省回落 T5 的值
	#    （"主动找" 若将来想看得更远，就改这一个 config 键；不许偷偷用两套在场定义）。
	var t10_cfg := _rule_cfg(rmap, "T10_approach_player")
	var t10_radius := int(t10_cfg.get("approach_radius_tiles", t5_radius))
	var nearby_t10: Array = GameState.get_nearby_agents(my_id, t10_radius)
	_append_if(out, judge_t10(my_id, nearby_t10, st, rmap, cur_abs))

	# ---- T7 种子响应 ----
	_append_if(out, judge_t7(view, st, rmap))

	# ---- T4 日程阻塞（需 T4 配置 + 调用方状态）----
	_append_if(out, judge_t4(st, rmap, cur_abs))

	# ---- T2 日程块切换（含跨日特判）----
	_append_if(out, judge_t2(resident, st, rmap, day))

	# ---- T6 每日总结 ----
	_append_if(out, judge_t6(st, rmap, day, gsec))

	# 排序：priority 降序，同 priority 按 rule 字典序（可复现）
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.get("priority", 0)) == int(b.get("priority", 0)):
			return str(a.get("rule", "")) < str(b.get("rule", ""))
		return int(a.get("priority", 0)) > int(b.get("priority", 0)))
	return out


# ============================================================
# 各规则判定（全部 static、无副作用、可单独测）
# ============================================================

## T1 玩家对话：本 tick 有发给**我**的玩家输入。
## 契约：T1 是链根，`trigger == "T1_player"`，`always_trigger`，**不受配额**。
static func judge_t1(my_id: String, events: Array, rules: Dictionary) -> Dictionary:
	var cfg := _rule_cfg(rules, "T1_player_dialogue")
	if not _enabled(cfg, rules, "T1_player_dialogue"):
		return {}
	for ev in events:
		if not (ev is Dictionary):
			continue
		var e: Dictionary = ev
		if str(e.get("trigger", "")) != "T1_player":
			continue
		if str(e.get("target", "")) != my_id:
			continue
		return _hit("T1_player_dialogue", cfg, "玩家对「%s」说话了" % my_id,
				{"event_id": str(e.get("event_id", ""))})
	return {}


## T8 被搭话：本 tick 有一条 dialogue 事件，是**别人对我**说的。
##
## 🔴 `caused_by` 的来源就是这里出的 `context.event_id` —— 契约 §3.1 第 2 行。
## 🔴 `_quota_ok` 不能用来查 T8 的配额（见下方"坑 A"）：它只对 `SPONTANEOUS_RULES`
##    生效，T8 不在里面 ⇒ 直接返回 true。⇒ T8 的配额**必须自己实现**。
##
## 契约依据：`docs/契约/接口定义.md §8.4`（接线图）+ §8.5（T8 定位=口径乙，非 L1）。
## 事件字段（M0 实读 `日志schema.md §2.1` + `IntentExecutor.gd:90`）：
##   `event_type` / `trigger` / `actor` / `actor_name` / `target` / `content`。
##   判据一律用 `actor` / `target`（id），**不用** `actor_name`（显示名）。
static func judge_t8(my_id: String, events: Array, prev_state: Dictionary,
		rules: Dictionary) -> Dictionary:
	var cfg := _rule_cfg(rules, "T8_addressed")
	if not _enabled(cfg, rules, "T8_addressed"):
		return {}
	# 🔴 坑 A：配额自定义。`_quota_ok()` 对 T8 恒返回 true（T8 不在 SPONTANEOUS_RULES）
	#    ⇒ 若不在这里手工查，config 的 `max_trigger_per_day: 2` 永远不生效
	#    ⇒ T8 无限触发 ⇒ 成本失控。断言 B-6 专抓这条。
	var cap := int(cfg.get("max_trigger_per_day", 0))
	if cap > 0:
		var counts: Dictionary = prev_state.get("trigger_counts", {})
		if int(counts.get("T8_addressed", 0)) >= cap:
			return {}
	for ev in events:
		if not (ev is Dictionary):
			continue
		var e: Dictionary = ev
		if str(e.get("event_type", "")) != "dialogue":
			continue
		var actor := str(e.get("actor", ""))
		if actor == "" or actor == my_id:
			continue   # 自己说的话不算"被搭话"
		if str(e.get("target", "")) != my_id:
			continue   # 说给别人听的不算
		return _hit("T8_addressed", cfg,
				"%s 对我说话了" % str(e.get("actor_name", actor)),
				{
					"event_id": str(e.get("event_id", "")),
					"actor": actor,
					# 🔴 D-1（2026-10-03）：多带这 2 个键 —— 下游 `_handle_llm_route()` 走
					#    `build_dialogue_pack()`，它需要「谁在说 / 说了什么」喂给
					#    `dialogue.tmpl` 的 `partner` 块（= `partner_name` / `partner_line`）。
					#    不加 ⇒ 居民拿到的 prompt 里没有"有人刚跟你说话"⇒ 必然去干活
					#    （这正是 D-1 第 1 步要修的接线缺口）。
					#    两个键的值在 dialogue 事件里**本来就有**（`日志schema.md §2.1`），
					#    这里只是搬进 context，**不新增数据结构**。
					"actor_name": str(e.get("actor_name", actor)),
					"content": str(e.get("content", "")),
				})
	return {}


## T9 旁听反应：**在场的第三人**听到 A 对 B 说话 ⇒ 插一句。
##
## 🔴 2026-10-04 新增（L2 跨第三方 · W-C11）。与 `judge_t8` **镜像**，判据只有两处差别：
##    ① 要 `target != my_id`（说的是**别人**）—— 这就是与 T8 的**天然互斥**判据
##       （T8 要 `target == my_id`）⇒ 同一条对话**不会被双重计费**；
##    ② 事件必须带 `OVERHEARD_MARKER`（由 `AgentManager` 喂旁观者时打上）。
##
## 🔴 **为什么必须有它**：`judge_t8` 只认"直接对我说的话"，而居民回应时 `target` 恒为说话人
##    ⇒ A↔B 死循环，**结构上不可能出现第三人** ⇒ L2 的 `min_actors=3` 永远过不去。
##    E-6 实测：28 条链长 3~5 的链**全被 `too_few_actors` 正确否掉**。
##
## 🔴 **`caused_by` 必须来自 `context.event_id`**（= C **听到的那条** dialogue 的 id），
##    与 T8 走**完全同一条**管道 ⇒ 不需要第二处"把 id 传下去"的代码
##    （契约 `接口定义.md §8.4`：第二处传递逻辑 = 第二个会漂的点）。
##    契约依据：`日志schema.md §3.1` 的 T9 行（2026-10-04 M0 新增）。
##
## 🔴 **坑 A（与 T8 同）**：`T9_overheard` **不在 `SPONTANEOUS_RULES`** ⇒ `_quota_ok()` 恒返 true
##    ⇒ 配额**必须在这里手工查**。T8 曾因漏实现 ⇒ 无限触发 ⇒ 成本失控（断言 B-6 专抓）。
##
## 链路形态（M0 已裁决：**星形算通过**）：
##   A 的 T5 对话（链根, spontaneous）
##      ├─ B 的 T8 回应（caused_by = A 的对话）
##      └─ C 的 T9 旁听（caused_by = A 的对话）   ← 本规则
##   ⇒ 子图 actor = {A,B,C} = 3 ⇒ `min_actors=3` 通过。
static func judge_t9(my_id: String, events: Array, prev_state: Dictionary,
		rules: Dictionary) -> Dictionary:
	var cfg := _rule_cfg(rules, "T9_overheard")
	if not _enabled(cfg, rules, "T9_overheard"):
		return {}
	var cap := int(cfg.get("max_trigger_per_day", 0))
	if cap > 0:
		var counts: Dictionary = prev_state.get("trigger_counts", {})
		if int(counts.get("T9_overheard", 0)) >= cap:
			return {}
	for ev in events:
		if not (ev is Dictionary):
			continue
		var e: Dictionary = ev
		if str(e.get("event_type", "")) != "dialogue":
			continue
		# 🔴 只认"旁听喂进来的"那条 —— 被直接搭话的归 T8（marker 只在喂旁观者时打）
		if not bool(e.get(OVERHEARD_MARKER, false)):
			continue
		var actor := str(e.get("actor", ""))
		if actor == "" or actor == my_id:
			continue   # 自己说的话不算"旁听"
		if str(e.get("target", "")) == my_id:
			continue   # 🔴 对我说的话归 T8（互斥判据，别删）
		return _hit("T9_overheard", cfg,
				"我听到 %s 对 %s 说话" % [
					str(e.get("actor_name", actor)),
					str(e.get("target_name", str(e.get("target", ""))))],
				{
					"event_id": str(e.get("event_id", "")),
					"actor": actor,
					# 与 T8 同口径：这 3 个键喂 `dialogue.tmpl` 的 `partner` 块
					"actor_name": str(e.get("actor_name", actor)),
					"content": str(e.get("content", "")),
					# 🔴 旁听专用：模板要区分「对我说」与「对**别人**说」
					#    （M0 裁决 R5：`partner` 块的措辞不能复用 ⇒ 归 M5 改模板；
					#     M3 只负责把这两个键传下去 + `build_dialogue_pack(..., is_overheard)`）
					"target": str(e.get("target", "")),
					"target_name": str(e.get("target_name", "")),
				})
	return {}


## T10 主动靠近玩家：**居民主动找玩家说话**（P1「乙」第 2 步；用户 Q-B 裁定"做"）。
##
## 🔴 **作用域只到「玩家」**（M0 裁决）—— 不做通用的"居民主动找人"（那是另一个量级，且会与 T5 重叠）。
##
## 触发条件（三条同时）：
##   ① 玩家在**我附近**（`get_nearby_agents` 已含玩家；半径见 `evaluate()` 的 `approach_radius_tiles`）
##   ② 本游戏日我**还没**主动找过玩家（`max_trigger_per_day`，本档 = 1）
##   ③ per-agent 冷却已过（`cooldown_game_sec`；**读不到就不限**，与 T5 的"缺省 3600"不同 ——
##      因为 T10 的配额已经是 1/日，再加一层隐式缺省只会让行为不可预测）
##
## 🔴 **半径口径**：`approach_radius_tiles` **缺省回落到 T5 的 `max_distance_tiles`**
##    ⇒ 避免出现**两套"在场"定义**（同 T9 的 `overhear_radius_tiles` 那条规矩）。
##
## 🔴 **`caused_by` = `""`（主动发起，无前因）** —— 与 T8/T9（被动反应，`caused_by` 恒非空）**本质不同**。
##    由此引出一个**契约级问题，本步不擅自改、已上报 M0**：
##    它在 `EmergenceDetector.classify_root_cause()` 里落 `_ => "system"` 分支
##    ⇒ **当前不算 L1 链根**（L1 只认 `spontaneous` / `seed`）。
##    但语义上 T10 **是**"居民主动发起的事情"（与 T5/T7 同类）⇒
##    要不要把它加进 `日志schema.md §4.1` 的 `spontaneous` 行，是**改 L1/L2 成功标准**的决定
##    （会同时动 M6 的检测器）⇒ **必须 M0 裁**。
##    ⚠️ 在裁定之前：**T10 的事件既不进 L1、也不会出现在 L2 的链里**
##      （它自己是根、没有父指针 ⇒ 不会被任何链收进去）。
##
## 🔴 **坑 A（同 T8/T9）**：T10 **不在 `SPONTANEOUS_RULES`** ⇒ `_quota_ok()` 恒返 true
##    ⇒ 配额**必须在这里手工查**（T8 曾漏实现 ⇒ 无限触发 ⇒ 成本失控）。
static func judge_t10(_my_id: String, nearby_ids: Array, prev_state: Dictionary,
		rules: Dictionary, cur_abs: int) -> Dictionary:
	var cfg := _rule_cfg(rules, "T10_approach_player")
	if not _enabled(cfg, rules, "T10_approach_player"):
		return {}
	if not nearby_ids.has(ContractTypes.PLAYER_ID):
		return {}          # 玩家不在场 ⇒ 没得找
	# 配额（🔴 手工查 —— 见"坑 A"）
	var cap := int(cfg.get("max_trigger_per_day", 0))
	if cap > 0:
		var counts: Dictionary = prev_state.get("trigger_counts", {})
		if int(counts.get("T10_approach_player", 0)) >= cap:
			return {}
	# 冷却：**按对象**（`W-C75` 步骤③ 改）。
	## 🔴 为什么改 per-target：T10 的对象**恒是玩家**（上面的 `nearby_ids.has(PLAYER_ID)` 已定）
	##   ⇒ per-agent 与 per-target 在 T10 上等价；但改用 per-target 之后，
	##   **`T1`（玩家主动说了一句）可以在"对玩家"那个键上留下时刻** ⇒ 玩家刚跟他说完话，
	##   他短时间内不会又"主动搭话"（真机实测：15:10 玩家「你好」→ 15:13 T10「刚才没问完」）。
	## 🔴 读不到 per-target 时**回退 per-agent**（过渡兼容，见 `_last_trigger_abs_for`）。
	var cd := int(cfg.get("cooldown_game_sec", 0))
	if cd > 0:
		var last_abs := _last_trigger_abs_for(prev_state, "T10_approach_player",
				ContractTypes.PLAYER_ID)
		if last_abs >= 0 and (cur_abs - last_abs) < cd:
			return {}
	# 🔴 2026-10-09（`W-C42`）：T10 的 `reason` 本就人话 ⇒ `cause` 与之同义（略去 `⇒` 符号）。
	#    ⚠️ **必须给**：闸门已改为读 `cause`（不再读 `reason`）——
	#    漏给 ⇒ T10 的起因块**消失**（这是本单引入的回归，RV 会钉死）。
	return _hit("T10_approach_player", cfg,
			"玩家就在附近 ⇒ 主动过去搭句话",
			{"target": ContractTypes.PLAYER_ID, "is_player": true},
			"新来的邻居就在附近，我想过去搭句话")


## T2 日程块切换。##
## 🔴 跨日特判（主对话裁决 §2）：`schedule_index` 是**当日**下标，跨日从 N 跳回 0，
##    直接做 `start_sec` 差分会得到负数 → 每个游戏日漏判一次。
##    处理：`prev_state.day != cur_day` → **视为"新一天第一块"，算一次块切换**。
##    同日 → `blocks[cur].start_sec - blocks[prev].start_sec >= min_block_gap`。
static func judge_t2(resident: Dictionary, prev_state: Dictionary, rules: Dictionary, cur_day: int) -> Dictionary:
	var cfg := _rule_cfg(rules, "T2_schedule_transition")
	if not _enabled(cfg, rules, "T2_schedule_transition"):
		return {}
	# 首次运行 / 未初始化 → 无历史，不触发
	if prev_state.is_empty():
		return {}
	var prev_idx := int(prev_state.get("schedule_index", -1))
	if prev_idx < 0:
		return {}

	var sched: Dictionary = resident.get("schedule", {})
	var blocks: Array = sched.get("blocks", [])
	var cur_idx := int(sched.get("current_index", -1))
	if cur_idx < 0 or cur_idx >= blocks.size():
		return {}

	# ---- 跨日特判 ----
	var prev_day := int(prev_state.get("day", 0))
	if prev_day != cur_day:
		return _hit("T2_schedule_transition", cfg,
				"跨日（day %d → %d），新一天第一块" % [prev_day, cur_day],
				{"prev_index": prev_idx, "cur_index": cur_idx, "cross_day": true})

	# ---- 同日：块变了 + 间隔够 ----
	if cur_idx == prev_idx:
		return {}
	if prev_idx >= blocks.size():
		return {}
	var gap := int((blocks[cur_idx] as Dictionary).get("start_sec", 0)) \
			- int((blocks[prev_idx] as Dictionary).get("start_sec", 0))
	var need := int(cfg.get("min_block_gap_game_sec", 600))
	if gap < need:
		return {}
	return _hit("T2_schedule_transition", cfg,
			"日程块切换（%d → %d，间隔 %d 游戏秒 ≥ %d）" % [prev_idx, cur_idx, gap, need],
			{"prev_index": prev_idx, "cur_index": cur_idx, "gap_game_sec": gap, "cross_day": false})


## T3 社交冲突：感知到**别人**的冲突动作（同地点）且重要性 ≥ min_importance。
##
## 🔴 关键：`event_type == "conflict"` **⟺** `action ∈ CONFLICT_ACTIONS`
##    （`IntentExecutor._derive_event_type` 就是这么映射的），所以**不需要动作名**
##    （EventRecord 里本来也没存动作名）。
## `actor_locations`: {actor_id: location} —— 由 evaluate 从 GameState 只读取好传入，
##    这样本函数保持纯逻辑、可单测。
static func judge_t3(my_id: String, my_location: String, events: Array,
		actor_locations: Dictionary, prev_state: Dictionary, rules: Dictionary) -> Dictionary:
	var cfg := _rule_cfg(rules, "T3_social_conflict")
	if not _enabled(cfg, rules, "T3_social_conflict"):
		return {}
	var min_imp := int(cfg.get("min_importance", 7))
	for ev in events:
		if not (ev is Dictionary):
			continue
		var e: Dictionary = ev
		if str(e.get("event_type", "")) != "conflict":
			continue
		var actor := str(e.get("actor", ""))
		if actor == "" or actor == my_id:
			continue   # 契约写"**对方** intent"，自己的冲突不算感知
		# 同地点感知（主对话裁决 Q2；config 未定义范围，属实现自由度）
		var a_loc := str(actor_locations.get(actor, ""))
		if my_location == "" or a_loc != my_location:
			continue
		var imp := int((e.get("extra", {}) as Dictionary).get("importance", 0))
		if imp < min_imp:
			continue
		if not _quota_ok(prev_state, "T3_social_conflict", cfg, rules):
			return {}
		# 🔴 2026-10-09（`W-C42`）：`cause` 是**人话**（会逐字进 LLM prompt），
		#    ⇒ 用 `actor_name` 显示名，**不带**地点 id / 门槛数 / `%d ≥ %d` 这类诊断残留。
		var actor_name := str(e.get("actor_name", actor))
		return _hit("T3_social_conflict", cfg,
				"同地点（%s）感知到 %s 的冲突，重要性 %d ≥ %d" % [my_location, actor, imp, min_imp],
				{"actor": actor, "importance": imp, "event_id": str(e.get("event_id", ""))},
				"就在我跟前，%s 跟人起了争执" % actor_name)
	return {}


## T4 日程阻塞：阻塞已持续 ≥ blocked_min_game_sec，且本地确实解决不了。
##
## 两个条件都来自**调用方状态**（主对话裁决 Q3）：
##   `blocked_since_abs`  —— 阻塞起点（累计游戏秒）；-1 = 未阻塞
##   `local_fail_streak`  —— 本地路径连续被拒次数（`submit_intent` 返回 "" 的次数）
static func judge_t4(prev_state: Dictionary, rules: Dictionary, cur_abs: int) -> Dictionary:
	var cfg := _rule_cfg(rules, "T4_schedule_blocked")
	if not _enabled(cfg, rules, "T4_schedule_blocked"):
		return {}
	var since := int(prev_state.get("blocked_since_abs", -1))
	if since < 0:
		return {}
	var need := int(cfg.get("blocked_min_game_sec", 1800))
	var elapsed := cur_abs - since
	if elapsed < need:
		return {}
	# requires_local_failure：本地确实解决不了才升级
	if bool(cfg.get("requires_local_failure", false)):
		var streak := int(prev_state.get("local_fail_streak", 0))
		if streak < LOCAL_FAIL_STREAK_THRESHOLD:
			return {}
	if not _quota_ok(prev_state, "T4_schedule_blocked", cfg, rules):
		return {}
	# 🔴 2026-10-09（`W-C42`）：`cause` 人话版 —— T4 的语义就是"想去做某事却一直没做成"。
	#    ⚠️ 不含"游戏秒""本地连续失败 N 次"这类内部诊断词（那是 `reason` 的活）。
	return _hit("T4_schedule_blocked", cfg,
			"阻塞已持续 %d 游戏秒 ≥ %d，且本地连续失败 %d 次" % [elapsed, need, int(prev_state.get("local_fail_streak", 0))],
			{"elapsed_game_sec": elapsed, "blocked_since_abs": since},
			"我想去做一件事，可一直没能成行，已经拖了好一阵子了")


## T5 高价值偶遇：附近（≤ max_distance_tiles 格）有 affinity ≥ min_affinity 的居民。
##   距离由 `evaluate` 调 `IWorld.get_nearby_agents` 得出（**radius 单位是格，零换算**），
##   本函数只做纯逻辑判定。
static func judge_t5(_my_id: String, nearby_ids: Array, relations: Dictionary,
		prev_state: Dictionary, rules: Dictionary, cur_abs: int) -> Dictionary:
	var cfg := _rule_cfg(rules, "T5_valuable_encounter")
	if not _enabled(cfg, rules, "T5_valuable_encounter"):
		return {}
	var min_aff := int(cfg.get("min_affinity", 30))

	# 🔴🔴 2026-10-10（`W-C73` 第③层）：**对已经聊过的玩家，不再触发 T5 招呼**。
	##   语义：T5 对玩家的意义是「**附近没有熟人时，才会注意到你**」（见下方注释）——
	##     那是**陌生人**的语义。跟玩家聊过一轮之后，他就不是陌生人了 ⇒ 再"招呼"就成了
	##     反复问「新来的吧」（用户 2026-10-10 实测）。
	##   判据：`prev_state["player_acquainted"]`（由 `ResidentAgent._advance_prev_state()`
	##     在 `_player_dialogue` 非空时置 true）。⚠️ 只剔除**玩家**这一路 ——
	##     居民之间的 T5（熟人偶遇）**不受影响**。
	var player_acquainted := bool(prev_state.get("player_acquainted", false))

	var best_id := ""
	var best_aff := -99999
	for oid in nearby_ids:
		var others := str(oid)
		var rel: Dictionary = relations.get(others, {}) if relations.has(others) else {}
		var aff := int(rel.get("affinity", 0))
		# 🔴 2026-10-04（P1 · 居民感知玩家）：**玩家不受 `min_affinity` 约束**。
		##
		## 事实：`relations` 里**没有 `player` 条目**（`agents_config` 的 `initial_relations`
		##   只列 res_01..res_10）⇒ `affinity` 落到缺省 **0** ⇒ 在 `min_affinity = 30` 下
		##   **玩家会被永久滤掉**（= 派单 §1 说的"静默走默认值"）。
		## 处置：玩家的门槛视为**恒满足**，但**仍以 affinity = 0 参与"选谁"的比较**
		##   ⇒ 附近**有**熟人（aff ≥ 30）时**熟人优先**；附近没有熟人时才轮到玩家。
		##   ⇒ 语义正好是「**附近没有熟人时，才会注意到你**」，且**天然限流**
		##     （T5 本身 2 次/人/日 + 冷却，见下）。
		## 🔴🔴 2026-10-10（`W-C73`）：冷却**已改为按对象分别记**（见下方；）
		##   ⇒ "碰见玩家"与"碰见熟人"**不再互相连坐**（旧注释说的"共享名额"已不成立）。
		##   ⚠️ 但**当日配额** `trigger_counts` 仍**是 per-agent**（该居民当天的 2 个 T5 名额
		##   仍被玩家与熟人共享）—— 这是**有意**的：不要把玩家做成"第 11 个居民"式的
		##   独立账户（`M0-方案-P1乙` §2 的 M2 约束同源）。
		if others == ContractTypes.PLAYER_ID:
			# 🔴 已聊过 ⇒ 玩家不再是"陌生人" ⇒ 跳过（不选他做 T5 目标）
			if player_acquainted:
				continue
		elif aff < min_aff:
			continue
		if aff > best_aff:
			best_aff = aff
			best_id = others
	if best_id == "":
		return {}

	# 冷却：cur_abs - last_abs >= cooldown_game_sec（**累计秒**，跨日安全）
	# 🔴🔴 2026-10-10（`W-C73` 第②层）：**先查"对同一对象"的冷却**（per-target），
	#    没有该对象记录时**回退**到旧的 per-agent 冷却（过渡兼容 / 老 prev_state）。
	##   为什么：旧口径下「跟 A 聊过」会把「遇到 B」也一起冷却掉（per-agent）⇒ 语义不对。
	##   现改为**每对关系**独立冷却 ⇒ 跟 A 聊完、马上遇到 B，B 仍能触发。
	var cd := int(cfg.get("cooldown_game_sec", 3600))
	var last_abs := _last_trigger_abs_for(prev_state, "T5_valuable_encounter", best_id)
	if last_abs >= 0 and (cur_abs - last_abs) < cd:
		return {}

	if not _quota_ok(prev_state, "T5_valuable_encounter", cfg, rules):
		return {}
	var radius := int(cfg.get("max_distance_tiles", 2))
	# 🔴 命中理由分两套写 —— 玩家那套**不能**说 "affinity 0 ≥ 30"（那是句假话）
	var reason := ""
	if best_id == ContractTypes.PLAYER_ID:
		reason = "偶遇**玩家**（在 %d 格内；🔴 玩家不在 relations 表里，不受好感门槛 %d 约束）" % [radius, min_aff]
	else:
		reason = "偶遇 %s（affinity %d ≥ %d，距离 ≤%d 格）" % [best_id, best_aff, min_aff, radius]
	return _hit("T5_valuable_encounter", cfg, reason,
			{"target": best_id, "affinity": best_aff, "cooldown_ok": true})


## T6 每日总结：到点（at_game_seconds）且今天还没总结过。**不受配额**。
static func judge_t6(prev_state: Dictionary, rules: Dictionary, cur_day: int, cur_gsec: int) -> Dictionary:
	var cfg := _rule_cfg(rules, "T6_daily_summary")
	if not _enabled(cfg, rules, "T6_daily_summary"):
		return {}
	# 首次运行 → 无历史，不触发（主对话要求的边界行为）
	if prev_state.is_empty():
		return {}
	var at := int(cfg.get("at_game_seconds", 79200))
	if cur_gsec < at:
		return {}
	var done_day := int(prev_state.get("summarized_day", 0))
	if done_day == cur_day:
		return {}
	return _hit("T6_daily_summary", cfg,
			"到点 %d 秒（当前 %d），且 day %d 尚未总结" % [at, cur_gsec, cur_day],
			{"at_game_seconds": at, "cur_game_seconds": cur_gsec})


## T7 种子响应：感知到当日注入的种子。
##
## ⚠️⚠️ **已知降级（不是 bug）** ⚠️⚠️
##   契约意图（config T7 note）：`requires_perception = true` 表示
##     "必须『**身处该地点**或经他人转述』才算感知到，不是全镇无条件知悉"。
##   现状能力：`config/seed_events.json` 的全部 24 个种子字段是
##     `{id, category, desc, weight}` —— **没有任何地点字段**。
##   ⇒ **"该地点"无从比较**，按地点感知**无法实现**。
##
##   本函数采用的降级口径（主对话 2026-10-02 批准）：
##     感知 = `view.daily_seed` 非空（该 agent 拿到了当日种子）
##   🔴 **实际后果**：`GameState.get_agent_view().daily_seed` 对**所有 agent 返回同一份**
##     （`GameState.gd` 里是 `_daily_seed.duplicate(true)`）⇒
##     **`requires_perception` 当前恒真，等价于"当日有种子"，全镇居民无差别。**
##     ⚠️ 2026-10-09（`W-C39` 点③）：此前写死 "5 个居民" —— **已过期**（现档 10，
##        `config/world_config.json` → `agent_count`）。改为"全镇居民"，不再随人数漂。
##   完整实现需要"种子的地点"（M5 给种子加 place 字段，或契约改这条语义）。
##   已登记进契约缺口合并窗口第 5 项。**M3 不自己造"种子地点表"**（那是第二份事实来源）。
static func judge_t7(view: Dictionary, prev_state: Dictionary, rules: Dictionary) -> Dictionary:
	var cfg := _rule_cfg(rules, "T7_seed_response")
	if not _enabled(cfg, rules, "T7_seed_response"):
		return {}
	var seed: Dictionary = view.get("daily_seed", {})
	if seed.is_empty():
		return {}
	if not _quota_ok(prev_state, "T7_seed_response", cfg, rules):
		return {}
	return _hit("T7_seed_response", cfg,
			"感知到当日种子「%s」（降级口径：daily_seed 非空）" % str(seed.get("id", "")),
			{"seed_id": str(seed.get("id", "")), "degraded": true})


# ============================================================
# 配额（只对"自发"规则计数 —— 契约 §4.1）
# ============================================================

## 该规则当日配额是否还有余量。
## 🔴 T1/T2/T6 **不在 SPONTANEOUS_RULES 里 ⇒ 一律不检查配额**（玩家想聊几次就几次）。
## 🔴 配额是 **per-agent** 的（`frequency_budget.expected_calls_per_day_per_agent`
##    是"每居民每日"，不是全局）。
##    ⚠️ 2026-10-09（`W-C39` 点③）：此处此前写死 "=13" —— **已过期**（现档 16）。
##       改为**不写数值**、只指路，避免再漂：现读
##       `python -c "import json;print(json.load(open('config/decision_rules.json'))['frequency_budget']['expected_calls_per_day_per_agent'])"`
static func _quota_ok(prev_state: Dictionary, rule_id: String, cfg: Dictionary, _rules: Dictionary) -> bool:
	if not SPONTANEOUS_RULES.has(rule_id):
		return true
	if not cfg.has("max_trigger_per_day"):
		return true
	var cap := int(cfg.get("max_trigger_per_day", 0))
	if cap <= 0:
		return true
	var counts: Dictionary = prev_state.get("trigger_counts", {})
	var used := int(counts.get(rule_id, 0))
	return used < cap


## 当日是否已跨日（供调用方决定要不要清 trigger_counts）—— 纯查询，不改状态
static func day_rolled_over(prev_state: Dictionary, cur_day: int) -> bool:
	if prev_state.is_empty():
		return true
	return int(prev_state.get("day", -1)) != cur_day


# ============================================================
# 工具
# ============================================================

## 🔴 累计游戏秒（**唯一**的跨日时刻口径）
static func abs_seconds(day: int, game_seconds: int) -> int:
	return day * ContractTypes.SECONDS_PER_GAME_DAY + game_seconds


## config 的 `rules` 是 dict（7 个键）。这里容错：整个 config 或 rules 子字典都收。
static func _rules_map(cfg: Dictionary) -> Dictionary:
	if cfg.has("rules") and cfg["rules"] is Dictionary:
		return cfg["rules"]
	return cfg


static func _rule_cfg(rules: Dictionary, rule_id: String) -> Dictionary:
	# 🔴 必须先解包：本类头声明 "整个 config 或 `rules` 子字典都可"，
	#    `evaluate()` 走 `_rules_map()`，但 `judge_*()` 是 public 的、也可能被直接调用。
	#    曾经这里直接用 `rules.get(rule_id)` ⇒ 传整个 config 时取到 {} ⇒ `_enabled` 返 false
	#    ⇒ **静默返回空**（只 push_warning），表现为"所有正例都不触发"。
	#    [反向验证 R1 已做：改回不解包 → 20 条正例报红、退出码 1；还原后 265/0/0]
	var rmap := _rules_map(rules)
	var r: Variant = rmap.get(rule_id, {})
	return r if r is Dictionary else {}


static func _enabled(cfg: Dictionary, rules: Dictionary, rule_id: String) -> bool:
	if cfg.is_empty():
		push_warning("TriggerJudge: config 里找不到规则「%s」" % rule_id)
		return false
	return bool(cfg.get("enabled", true))


static func _last_trigger_map(prev_state: Dictionary) -> Dictionary:
	var m: Variant = prev_state.get("last_trigger_abs", {})
	return m if m is Dictionary else {}


## 🔴🔴 2026-10-10（`W-C73` 第②层）：**「对同一对象」的上次触发时刻**（per-target 冷却）。
##
## 结构：`prev_state["last_trigger_abs_by_target"][rule_id][target_id] = <累计游戏秒>`
##   （由 `ResidentAgent._note_trigger()` 写；本函数只读）。
##
## 回退顺序（**必须**保留旧 per-agent 兜底，否则老 `prev_state` 会"冷却失效"⇒ 变相放宽）：
##   ① per-target 有该对象记录 ⇒ 用它；
##   ② 没有 ⇒ 回退到 per-agent `last_trigger_abs[rule_id]`（过渡兼容）；
##   ③ 都没有 ⇒ -1（= 从未触发过 ⇒ 不冷却）。
static func _last_trigger_abs_for(prev_state: Dictionary, rule_id: String, target_id: String) -> int:
	var by_target: Variant = prev_state.get("last_trigger_abs_by_target", {})
	if by_target is Dictionary:
		var per_rule: Variant = (by_target as Dictionary).get(rule_id, {})
		if per_rule is Dictionary and (per_rule as Dictionary).has(target_id):
			return int((per_rule as Dictionary).get(target_id, -1))
	# 回退：旧口径（per-agent）
	return int(_last_trigger_map(prev_state).get(rule_id, -1))


## 造一条命中记录（含 rule id 与契约 trigger 值）
##
## 🔴🔴 2026-10-09（`W-C42`）：**起因口径分离** —— `reason` 与 `cause` 是**两个不同的东西**：
##    · `reason`（**诊断口径**）—— 给开发者/路由看的，**可以**含裸 id / 门槛数 / 内部术语。
##      落点：`DecisionRouter.route_decision()` 的 `route_result["reason"]`（诊断日志）。
##    · `cause`（**LLM 起因口径**）—— **人话**，会**逐字进 LLM 的 prompt**
##      （`decision.tmpl` 的 `【你此刻被叫住的原因】` 块）。**不得**含裸 id / 门槛数 / 英文键名。
##    ⇒ 为什么必须分开：此前二者**共用 `reason` 一个字段**，而 T3 那句
##      `"同地点（home_1）感知到 res_02 的冲突，重要性 9 ≥ 5"` 正**原样发给 LLM**
##      ⇒ 人话里混着"res_02""9 ≥ 5" = 噪音（`W-C42`）。
##    ⚠️ `cause` **允许为空** —— 空值 ⇒ `trigger_reason` 块整块不发出（`PromptBuilder` 已保证）。
##      只有"语义靠起因承载"的 trigger 才需要给 `cause`。
static func _hit(rule_id: String, cfg: Dictionary, reason: String, context: Dictionary,
		cause: String = "") -> Dictionary:
	return {
		"rule": rule_id,
		"trigger": str(RULE_TO_TRIGGER.get(rule_id, "")),
		"priority": int(cfg.get("priority", 0)),
		"reason": reason,
		"cause": cause,
		"context": context,
	}


static func _append_if(out: Array, hit: Dictionary) -> void:
	if not hit.is_empty():
		out.append(hit)


## 🔴 2026-10-09（`W-C42`）：T5 的 **LLM 起因口径**（人话）。
##
## 为什么单独一个函数：`judge_t5` 是纯逻辑（只吃 id 列表）⇒ 拿不到显示名；
##   而 `cause` 要的是"老周"而不是 `res_04`。本函数只做"id → 人话"这一层翻译。
## `id` 三种情形：
##   · 玩家 ⇒ "你"（`cause` 是**以居民第一人称**写给 LLM 的，见 `decision.tmpl` 的块措辞）；
##   · 居民 ⇒ 显示名（读 `GameState.get_resident().name`，取不到回落 id）；
##   · 其它/空 ⇒ 空串（⇒ `trigger_reason` 块整块不发，不硬凑）。
static func _t5_cause(id: String) -> String:
	if id == "":
		return ""
	if id == ContractTypes.PLAYER_ID:
		return "路上碰到了你，想过去打个招呼"
	var r: Dictionary = GameState.get_resident(id)
	var nm := str(r.get("name", id)) if not r.is_empty() else id
	# ⚠️ 措辞刻意**不带** affinity / 距离 / 格数 —— 那些是 `reason`（诊断）的事。
	return "路上碰到了 %s，关系不错，想聊两句" % nm


## 收集本 tick 事件里各 actor 的所在地点。
## 放在这里而不是 judge_t3 里，是为了让 judge_t3 保持纯逻辑、可单测。
##
## 🔴🔴 2026-10-09（`W-C41` 修复 · 丙方案）：**优先读事件自带的 `actor_location`**。
##
##    **为什么改**（旧实现的系统性偏差）：本函数原先**实时**读 `GameState.get_resident(actor)`
##    ⇒ 与 `judge_t3` 的 `my_location`（取自 **on_tick 开头的 view 快照**）**取快照的时机不一致**。
##    而 `AgentManager._on_tick_advanced()` 是**逐个**调 `on_tick` 的 ⇒ 排在**前面**的 actor
##    已经走完本 tick 的日程（**已被送走**）⇒ 我判定的那一刻读到的**不是**他发事件时的位置
##    ⇒ **真机上「同地点」几乎永不成立**（P2 收口时 T3 产率仅 **0.0414/日**，比阈值问题严重得多）。
##
##    **修法**：位置**在事件落成那一刻**就写进事件（契约 `日志schema.md §2.1` 的 `actor_location`，
##    由 M2 `IntentExecutor` 生产）⇒ 本函数直接读事件字段，与事件**同源同时刻**，错位从结构上消失。
##
##    **降级兜底**：事件没有 `actor_location` 键、或为 `""`（= 未知）时，**回落到实时读**——
##    ⚠️ 这是**过渡期兼容**（老日志 / 手工构造的测试事件），不是"两条路都算数"。
##    契约语义明确：`""` = **未知**，与"某地点"严格分开；运行时**优先信事件自带的那个**。
static func _actor_locations(events: Array, my_id: String) -> Dictionary:
	var out: Dictionary = {}
	for ev in events:
		if not (ev is Dictionary):
			continue
		var actor := str((ev as Dictionary).get("actor", ""))
		if actor == "" or actor == my_id or out.has(actor):
			continue
		# 🔴 优先：事件自带的、与事件同时刻的位置（`W-C41` 修复的正路）。
		var loc := str((ev as Dictionary).get("actor_location", ""))
		if loc == "":
			# 降级：老事件没有该字段 ⇒ 实时读（保留旧行为，不是"新路径"）。
			var r: Dictionary = GameState.get_resident(actor)
			loc = str((r.get("state", {}) as Dictionary).get("location", "")) if not r.is_empty() else ""
		out[actor] = loc
	return out
