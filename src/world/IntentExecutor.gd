## M2 · Intent 执行器
##
## 🔴 归属模块：M2（世界状态层）
##
## 职责：把 M3 提交的 Intent 校验后落成事件，并更新世界状态。
##
## 🔴 架构上的关键点（契约 接口定义.md §2.4）：
##    M3 **不得直接修改任何状态字段**。一切改变必须经 submit_intent 由本类校验后执行。
##    这样「LLM 无权修改世界」是**架构上做不到**，而不是靠自觉。
##
## 校验分三层，缺一不可：
##   1. 结构层 —— ContractTypes.validate_intent()（字段齐全 / 动作白名单 / payload 形态）
##   2. 语义层 —— target 该填地点还是居民（契约 数据结构.md §3.1.1，这张表是实测出来的）
##   3. 存在层 —— agent_id / target 引用的东西真的存在
##
## 校验失败一律返回 {ok:false, error:"..."}，由 GameState 打 WARNING 并返回 ""。
## **不抛异常、不崩溃** —— 契约硬要求。
##
## 🔴 本类不持有任何全局引用（不直接摸 WorldClock）：
##    tick 粒度、当前时间全部由 ctx 传入。这样它是个纯逻辑类，可以单独喂参数测。
class_name IntentExecutor
extends RefCounted


## 契约 §3.1.1 的 target 语义表，落到代码里。
## 🔴 不放进 ContractTypes：那是契约文件，只有主对话能改。
const PLACE_TARGET_ACTIONS := ["move_to", "work"]
const OPTIONAL_TARGET_ACTIONS := ["eat", "sleep", "observe"]     # 空 / 地点（observe 还可填居民）
const NO_TARGET_ACTIONS := ["wait"]                              # 必须为空

## 日志schema.md §4.1：这四类触发算"自发"，链根根因为 spontaneous
const SPONTANEOUS_TRIGGERS := ["T3_conflict", "T4_blocked", "T5_encounter", "T7_seed"]

## 🔴🔴 W-C63（2026-10-07，M2）：「**来源判别**」用的**日程标记**。
##
## `LocalRules._decide_scheduled_move()`（M3）造 `move_to` 时把 `payload.thought` 写成
## `"日程：<activity>"`（`LocalRules.gd:181-182`）—— 那是**日程来源**唯一的结构信号。
##
## 🔴 契约 `M0-契约-W-C63-停留宽限（含W-C61丙）` §1.3 明写：**按来源区分，不许按 `call_type`**
##    （§2 的教训：`T8/T9` 也标 `call_type == "dialogue"`，字面接线会把"玩家专属额度"白送给 NPC）。
##
## ⚠️ 它是**约定字符串**（M3 与 M2 的隐含接口），已如实登记在交付报告 §X：若 M3 改了这个前缀，
##    本判别会**静默失效**（宽限全部生效 ⇒ 日程被过度让路）—— 所以 `verify_world_checks.gd`
##    有一条**与 `LocalRules` 现读对撞**的断言（不是把前缀再抄一遍）。
const SCHEDULE_THOUGHT_PREFIX := "日程："

var graph: PlaceGraph = null
var needs_cfg: Dictionary = {}

## 走路速度（**格 / 游戏分钟**）。🔴 由 `GameState` 从 `world_config.json` 读入并注入。
##
## 🔴 本类**不给默认值**（默认 0.0 = 走不动）：
##    config 缺这个字段时"谁都走不动"是**响亮**的失败，
##    而"代码里 2.9 / config 里另一个值"是**静默**的错 —— 后者正是项目那条
##    「镜像常量必然漂」的坑（见 `.workbuddy/memory/MEMORY.md`）。
##
## ⚠️ 单位口径（派单 §2.2 写死）：**游戏时间**口径，不是现实秒。
##    用现实秒算会让**加速档失效**（倍速 N ⇒ 游戏时间 ×N ⇒ 每 tick 现实时长 ÷N）。
var walk_speed_cells_per_game_min: float = 0.0

## 🔴🔴 W-C63「停留宽限」时长 N（**游戏分钟**口径）。由 `GameState` 从
##    `world_config.json` 的 `busy_grace_game_minutes` 读入并注入（同 `walk_speed` 的先例）。
##
## 语义（契约 `M0-契约-W-C63-停留宽限（含W-C61丙）` §1.2/§1.3）：
##    落一条【**非日程来源**】的 `move_to` 时，把该居民 `state.busy_until_tick` 设成
##    **预计到达 tick + N**；`LocalRules._decide_scheduled_move()` 在该 tick 之前
##    **不得改他的移动目标** ⇒ 他"到了那儿能待一会儿"，不再"一到站就被日程零停顿叫回去"。
##    真因见 `docs/报告/M2-报告-W-C62真机往返序列.md` §4.1（四臂实验 + `file:line`）。
##
## 🔴 单位口径：**游戏分钟**（不是现实秒 —— 同 `W-C61` 教训）。
##    换算到 tick 用 `60.0 / tick_granularity_sec`（当前 gran=60 ⇒ 数值上等于 tick 数），
##    ⚠️ **刻意不写死 1:1** —— 若 M5 改 `tick_granularity_sec`，这里自动跟着变。
##
## 🔴 本类**不给默认值**（0.0 = **完全不设宽限** = 退回 `W-C62` 的旧行为）：
##    "config 缺字段 ⇒ 没修好"是**响亮**的失败（往返频率不降）；
##    而"代码里 120 / config 里另一个值"是**静默**的错（项目那条「镜像常量必然漂」的坑）。
##    ⚠️ 与 `walk_speed` 的区别：速度 0 ⇒ **谁也走不动**（灾难，故 `GameState` 对它 err）；
##       本值 0 ⇒ 只是"没修"，故 `GameState` 对它只 **warn**。
var busy_grace_game_min: float = 0.0

## 🔴🔴 W-C98d（2026-11-29）：「想吃但没开门」之后的**重试冷却** = **1 游戏小时**（游戏秒口径）。
##
## 为什么需要它（真机 13500 tick 实测，W-C98b 的回归）：
##   M3 的夜间节流原把「上次没吃上」记在 `state.current_activity == "找吃的"` 里 ——
##   那是**显示用字段**，任何别的动作都会把它冲掉。W-C98b 让「饿了但店关门」的人
##   落到睡眠分支（回家睡觉）之后，`move_to` 把活动改成「赶路」⇒ 节流标记每 2 tick 丢一次
##   ⇒ 老陈一夜 **150 条**「想吃饭，但没开门」（间隔恰为 2 tick：失败 → 回家 → 失败 → 回家……），
##   且睡觉只能隔一 tick 睡一次（恢复减半）。
## ⇒ 「上次失败」必须落在**只有这条路径会写、只有吃上才会清**的字段上（`state.eat_retry_after_tick`）。
##    写入方 = 本类（M2，失败发生的那一刻）；读取方 = `LocalRules._eat_on_cooldown()`（M3，只比较）。
##    同 `busy_until_tick` 的先例：M2 算截止 tick，M3 不需要知道 tick 粒度。
##
## 🔴 这是**单位换算**（60 分 × 60 秒），不是可调参数；换算到 tick 用 `3600 / tick_granularity_sec`
##    （**不写死 60**：M5 改粒度时自动跟着变）。
const EAT_RETRY_GAME_SEC := 3600

## 🔴 **私有实现细节**：agent_id → 当前这段移动的折线与进度。
##    契约 `数据结构.md §2` 只认 `state.moving_to` —— **路径与进度不进契约**，
##    否则就是把实现细节暴露给消费方（那也是"让实现猜"的反面）。
##    结构：{dest, points: Array[Vector2i], total: float, travelled: float,
##           next: int（缺省 1）, along: float（缺省 0.0）}
var _moves: Dictionary = {}

## 🔴 **私有实现细节**（`W-C53`）：本 tick 被玩家请求「停」的 agent_id 集合。
##
## **生命周期 = 一个 tick**：`advance_movement()` 跑完就清空 ⇒ 想继续停就**每 tick 再请求一次**。
##
## 🔴 为什么选这种"易失"语义，而不是粘性（请求一次就一直停到某个信号）：
##   ① 契约**没有定义**「对话何时结束」（`M0-契约-W-C53` §2 明写那是 M3 的事）
##      ⇒ M2 手里**没有**一个可靠的"恢复"信号可用；
##   ② **失败方向必须 open**：M4 漏调 / 崩了 / 取消了选中 ⇒ 他**自己接着走**；
##      而粘性语义的失败方向是**永久停住**（死锁）—— 且那死锁**只有靠 M3 尚未落地的
##      对话逻辑才解得开**（正是派单 §3 指明的最大风险点）。
##   ③ 判据④ 的字面就是「**不再请求后**他能继续走完」—— 语义本来就锚在"请求"上。
##
##    ⇒ **代价（如实登记）**：M4 必须在选中期间**每帧请求**
##      （`select_resident()` 里调一次**不够** —— 只停 1 个游戏 tick）。
var _stop_requests: Dictionary = {}

## 🔴 W-C108：实体墙脚矩形缓存（**格坐标**）—— 随 graph / 地点数惰性重建，
##    寻路绕障与落点避让共用同一份几何（单一事实源 = `WorldObstacles`）。
var _solids_cells: Array = []
var _solids_graph_ref: Object = null
var _solids_place_count: int = -1

## 🔴 W-C113：沿街行走开关 —— **默认关**。
##    测试里 `IntentExecutor.new()` 裸建的全部保持旧行为（途经点锚点折线）；
##    只有 `GameState` 装配时（town_roads.json 有街道）才 `enable_street_routing`。
var street_routing := false
var street_grid_size := Vector2i(400, 300)
##    街道掩码的实体余量 == `_build_points` 里 `route_around_obstacles` 的 1.4：
##    掩码已扣过实体 ⇒ 街段**不可能**再被同口径的绕障器判"被堵"（不二次绕障）。
const STREET_CLEARANCE_CELLS := 1.4
var _street_mask: PackedByteArray = PackedByteArray()
var _street_graph_ref: Object = null
var _street_place_count: int = -1


## 打开沿街行走（grid_size = 世界格数，由 GameState 按 map.width/height 注入）。
func enable_street_routing(grid_size: Vector2i) -> void:
	street_grid_size = grid_size
	street_routing = true
	_street_graph_ref = null   # 让掩码缓存按新口径惰性重建


# ============================================================
# 主入口
# ============================================================

## 返回：
##   { ok: true,  event: EventRecord（event_id 留空，由 GameState 填） }
##   { ok: false, error: "原因" }
## ctx = { tick, day, game_seconds, game_time, tick_granularity_sec }
func execute(intent: Dictionary, residents: Dictionary, ctx: Dictionary) -> Dictionary:
	# ---- 1. 结构层 ----
	var sv: Dictionary = ContractTypes.validate_intent(intent)
	if not bool(sv.get("ok", false)):
		return _reject(str(sv.get("error", "结构非法")))

	var action := str(intent.get("type", ""))
	var agent_id := str(intent.get("agent_id", ""))
	var target := str(intent.get("target", ""))
	var payload: Dictionary = intent.get("payload", {})

	# ---- 存在层（agent）----
	if not residents.has(agent_id):
		return _reject("未知居民: %s" % agent_id)

	# ---- 语义层（target 该填地点还是居民）----
	var sem: Dictionary = _check_target_semantics(action, target, residents)
	if not bool(sem.get("ok", false)):
		return _reject(str(sem.get("error", "target 语义非法")))

	# ---- 存在层（target 指向的东西）----
	if target != "":
		var expects_resident := ContractTypes.RESIDENT_TARGET_ACTIONS.has(action) \
			or (action == "observe" and residents.has(target))
		if expects_resident:
			# 🔴 同一件事的第二道（契约点名的第 ③ 道防线）。语义层放行了 player，
			#    这里必须一起放行，否则前面那个例外白开 —— 两道独立校验，缺一即静默拒绝。
			if not residents.has(target) and target != ContractTypes.PLAYER_ID:
				return _reject("未知居民: %s" % target)
		elif not graph.has_place(target):
			return _reject("未知地点: %s" % target)

	var resident: Dictionary = residents[agent_id]
	var tick := WorldConfigLoader.as_int(ctx.get("tick", 0), 0)
	var game_seconds := WorldConfigLoader.as_int(ctx.get("game_seconds", 0), 0)
	# 🔴 W-C63：tick 粒度**必须由 ctx 传入**（本类不摸 `WorldClock`，见文件头）。
	#    用途 = 把「停留宽限 N（游戏分钟）」换算成 tick、并估「预计到达 tick」。
	#    缺失 ⇒ 0 ⇒ `_grant_busy_grace()` 直接跳过（**退回旧行为**，不是"设成 0 tick"）。
	var tick_granularity_sec := WorldConfigLoader.as_int(ctx.get("tick_granularity_sec", 0), 0)

	# ---- 落成事件 ----
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["tick"] = tick
	ev["day"] = WorldConfigLoader.as_int(ctx.get("day", 1), 1)
	ev["game_seconds"] = game_seconds
	ev["game_time"] = WorldConfigLoader.as_string(ctx.get("game_time", ""), "")
	ev["actor"] = agent_id
	ev["actor_name"] = str(resident.get("name", agent_id))

	# 🔴 trigger 在契约里没有承载字段（Intent 结构里没有它），当前恒为 ""。
	#    这里按可选键读取 —— 将来契约给 Intent 补上 trigger，改动只在这一行。
	var trigger := WorldConfigLoader.as_string(intent.get("trigger", ""), "")
	ev["trigger"] = trigger
	ev["caused_by"] = str(intent.get("caused_by", ""))
	ev["event_type"] = _derive_event_type(action, trigger)

	# 🔴 2026-10-09（W-C40）：「哪个动作产生的这条事件」= `Intent.type`。
	#    为什么必须落进事件：`event_type` 只有粗类（`argue_with` 与 `avoid` **都**映成
	#    `"conflict"`，另有 6 个动作全塌进 `"action"`）⇒ **动作在事件流里不可区分**
	#    ⇒ 曾被迫靠 `content` 里的字符串痕迹去猜（见契约 `日志schema.md §2.1` 的说明）。
	#    `action` 允许为空串（非动作类事件），但**本函数只处理动作 Intent**
	#    ⇒ 这里恒为 `ACTION_WHITELIST` 内的合法动作名（`validate_intent` 已把过关）。
	ev["action"] = action

	# 🔴 2026-10-09（W-C40 / `W-C41` 同窗口）：「actor 在事件发生那一刻的地点」。
	#    为什么必须落进事件（`W-C41` 根因）：`judge_t3` 判「同地点」时，`my_location`
	#    取自 **on_tick 开头的 view 快照**，而 `_actor_locations()` **实时读 GameState**；
	#    而 `AgentManager._on_tick_advanced()` **逐个**调 on_tick ⇒ actor 排前面时
	#    **已被日程送走** ⇒ 真机上「同地点」几乎永不成立。
	#    ⇒ 正解（丙方案）：位置**就在这里、与事件同时刻**写死，判定时直接读事件字段。
	#    ⚠️ **取自 `resident`（本 tick 开头的 view 快照所对应的 resident 结构）** ——
	#    与 `ev["actor"]` 同源，二者必然自洽。
	var actor_location := str((resident.get("state", {}) as Dictionary).get("location", ""))
	ev["actor_location"] = actor_location

	if target == "":
		ev["target"] = ""
		ev["target_name"] = ""
	elif residents.has(target):
		ev["target"] = target
		ev["target_name"] = str(residents[target].get("name", target))
	elif target == ContractTypes.PLAYER_ID:
		# 🔴 玩家**不在** `residents` 里（那张表只含其他居民），所以下面那个 `else`
		#    会走 `graph.place_name("player")` ⇒ 未知 id ⇒ 返回 **`""`**
		#    （`PlaceGraph.gd:123-126`）⇒ `target_name` 为空。
		#    契约 `日志schema.md:76` 允许 `""`（不算违约），但 M3 那边的对话称谓
		#    已定为 `ContractTypes.PLAYER_DISPLAY_NAME`（唯一来源；2026-10-04 起无第二份定义）。
		#    ⚠️ 判据「当前不触发的缺陷按缺陷处理」：当下无消费方，但 M4 画对话线会踩。
		ev["target"] = target
		ev["target_name"] = ContractTypes.PLAYER_DISPLAY_NAME
	else:
		ev["target"] = target
		ev["target_name"] = graph.place_name(target)

	# relation_delta（🔴 2026-10-03 E1 议题更新）：数据源 = `Intent.payload` 的两个 delta。
	#
	# 契约 `数据结构.md §5.1.4` 三条硬规则：
	#   ① 方向是「actor 对 target」**单向**（B 对 A 的感受由 B 自己给）；
	#   ② **只在 target 是真实居民时有意义** —— 空 / 地点 / `player` ⇒ 一律 `{}`；
	#   ③ 缺省 0，两个都是 0 时也写 `{}`（不是 `{target:{0,0}}`）。
	#
	# 🔴 M2 在这里**自己再判一次 target 是不是真实居民**，不假设 M3 一定带对了。
	#    本文件是"世界的守门人"（文件头：LLM 无权修改世界）——
	#    即使 M3 疏忽地给地点带了 delta，这里也**不该**把它写进日志。
	#    判据见技能 `godot-verify-assertions §4⑧c`：两层各有独立网，
	#    "M3 有没有带对"（E-3）与"M2 会不会照单全收"（E-4d）必须**分开验**。
	#    `residents` 就是"真实居民"的定义 —— `player` 不在表里（所以天然被排除）。
	var rd: Dictionary = {}
	if residents.has(target):
		var aff := ContractTypes.clamp_affinity_delta(
			WorldConfigLoader.as_int(payload.get("affinity_delta", 0), 0))
		var fam := ContractTypes.clamp_familiarity_delta(
			WorldConfigLoader.as_int(payload.get("familiarity_delta", 0), 0))
		if aff != 0 or fam != 0:
			rd[target] = {"affinity": aff, "familiarity": fam}
	ev["relation_delta"] = rd
	# llm_tokens / latency_ms：同样没有承载字段，恒 0。
	# 契约 日志schema.md §2.1 对本地规则事件的要求就是 {"in":0,"out":0} / 0。
	ev["llm_tokens"] = {"in": 0, "out": 0}
	ev["latency_ms"] = 0

	# extra：契约允许各模块自由放调试信息（分析时忽略）。
	# payload.thought 契约写明"仅写日志，不影响任何逻辑" —— 放这里最合适。
	var extra: Dictionary = {
		"intent_id": str(intent.get("intent_id", "")),
		"issued_at_tick": WorldConfigLoader.as_int(intent.get("issued_at_tick", 0), 0),
	}
	var thought := str(payload.get("thought", ""))
	if thought != "":
		extra["thought"] = thought
	var dur := WorldConfigLoader.as_int(payload.get("duration_sec", 0), 0)
	if dur > 0:
		extra["duration_sec"] = dur
	# importance 越界不拒绝，夹到边界继续（契约 §3.2 明确规定）
	extra["importance"] = ContractTypes.clamp_importance(
		WorldConfigLoader.as_int(payload.get("importance", 0), 0))

	# ---- 🔴🔴 W-C77e（L2-b · Q3）：**隐式放弃跟随** ----
	#    LLM 决策（trigger != "local_rule"）做出任何"离开型"动作（move_to 去别处 / work /
	#    eat / sleep / wait / avoid）⇒ 清掉 `state.intention`（不再跟）。
	#    🔴 本地规则（trigger == "local_rule"）**永不**清除 —— 身体需求不是"意愿"（见 Types 注释）。
	#    🔴 社交动作（talk_to / argue_with / comfort / observe）不清 —— 跟着也能聊天。
	if trigger != "local_rule" and not ContractTypes.INTENTION_KEEPING_ACTIONS.has(action):
		(resident.get("state", {}) as Dictionary).erase("intention")

	# ---- 应用状态 + 生成 content ----
	var applied: Dictionary = _apply(action, resident, target, payload, residents, ev, extra,
		game_seconds, tick, tick_granularity_sec, str(ctx.get("player_location", "")))
	if not bool(applied.get("ok", true)):
		return _reject(str(applied.get("error", "状态更新失败")))

	ev["content"] = str(applied.get("content", ""))
	ev["extra"] = extra

	return {"ok": true, "event": ev, "error": ""}


# ============================================================
# 校验
# ============================================================

func _check_target_semantics(action: String, target: String, residents: Dictionary) -> Dictionary:
	if NO_TARGET_ACTIONS.has(action):
		if target != "":
			return _err("动作 %s 的 target 必须为空" % action)
		return {"ok": true}

	if PLACE_TARGET_ACTIONS.has(action):
		if target == "":
			return _err("动作 %s 需要地点 target" % action)
		if not graph.has_place(target):
			return _err("动作 %s 的 target 必须是地点 id，收到「%s」" % [action, target])
		return {"ok": true}

	if ContractTypes.RESIDENT_TARGET_ACTIONS.has(action):
		if target == "":
			return _err("动作 %s 需要居民 target" % action)
		# 🔴 放行玩家的**唯一例外**（本函数 = 契约点名的「防 LLM 编 ID」第 ② 道防线）。
		#    玩家不在 `residents` 里（那张表只含其他居民），但它是合法的对话对象
		#    —— T1 玩家对话要求居民把 `talk_to` 的 target 填成玩家。
		#    只开 `ContractTypes.PLAYER_ID` 这一个值；放宽成「任意非空字符串」= 拆防线。
		if not residents.has(target) and target != ContractTypes.PLAYER_ID:
			return _err("动作 %s 的 target 必须是居民 id，收到「%s」" % [action, target])
		return {"ok": true}

	if OPTIONAL_TARGET_ACTIONS.has(action):
		if target == "":
			return {"ok": true}
		if action == "observe":
			# 🔴 契约 §3.1.1：observe 的 target 允许居民 id（实测模型会输出
			#    {"action":"observe","target":"res_03"} 表达"观察某人"，不得判非法）。
			if graph.has_place(target) or residents.has(target):
				return {"ok": true}
			return _err("observe 的 target 既不是地点也不是居民：「%s」" % target)
		if not graph.has_place(target):
			return _err("动作 %s 的 target 必须是地点 id 或空，收到「%s」" % [action, target])
		return {"ok": true}

	return _err("动作 %s 的 target 语义未定义" % action)


func _derive_event_type(action: String, trigger: String) -> String:
	# 契约 日志schema.md §2.2
	if ContractTypes.CONFLICT_ACTIONS.has(action):
		return "conflict"
	if action == "talk_to":
		return "dialogue"
	if SPONTANEOUS_TRIGGERS.has(trigger):
		return "spontaneous"
	return "action"


# ============================================================
# 状态更新
# ============================================================

## 返回 { ok, content, error }
func _apply(
	action: String,
	resident: Dictionary,
	target: String,
	payload: Dictionary,
	residents: Dictionary,
	ev: Dictionary,
	extra: Dictionary,
	game_seconds: int,
	tick: int,
	tick_granularity_sec: int,
	## 🔴 **W-C77d（L2-a）**：玩家**所在地点 id**（玩家位置未就绪时为 `""`）。
	##    为什么必须显式传进来：玩家**不在** `residents` 表里（结构事实），
	##    而「避开玩家 / 走向玩家」都需要知道"玩家现在在哪" —— 那是**世界**的信息，不是居民表的。
	##    由 `GameState._make_ctx()` 填 `ctx["player_location"]`（`ctx` 是内部参数，**不属契约**）。
	player_location: String = ""
) -> Dictionary:
	var name := str(resident.get("name", "?"))
	var state: Dictionary = resident.get("state", {})
	var runtime: Dictionary = resident.get("runtime", {})
	var cur_place := str(state.get("location", ""))

	# 非对话类动作默认结束上一段对话
	if not (action == "talk_to" or action == "argue_with" or action == "comfort"):
		runtime["conversation_partner"] = ""

	match action:
		"move_to", "work":
			var pname := graph.place_name(target)
			var dest: Dictionary = _try_move(resident, target, residents)
			extra["destination"] = target
			if bool(dest.get("blocked", false)):
				# 契约 §3.2：路径不可达**不拒绝 Intent**，落成事件后原地等待
				extra["path_blocked"] = true
				state["current_activity"] = "原地待着"
				return _ok_content("%s 想去%s，但路走不通，只能原地待着" % [name, pname])
			# 🔴 W-C63：给【非日程来源】的移动落一条「停留宽限」（见 `busy_grace_game_min`）。
			#    ⚠️ 放在 `blocked` 之后 —— 路都不通、根本没动，谈不上"到那儿待一会儿"。
			_grant_busy_grace(state, payload, dest, tick, tick_granularity_sec)
			state["current_activity"] = "赶路" if action == "move_to" else "干活"
			return _ok_content("%s 动身前往%s" % [name, pname])

		"talk_to":
			var dlg := str(payload.get("dialogue", ""))
			runtime["conversation_partner"] = target
			_touch_relation(resident, target, ev)
			state["current_activity"] = "交谈"
			return _ok_content(dlg)

		"argue_with":
			var dlg2 := str(payload.get("dialogue", ""))
			runtime["conversation_partner"] = target
			_touch_relation(resident, target, ev)
			state["current_activity"] = "争吵"
			if dlg2 != "":
				return _ok_content(dlg2)
			return _ok_content("%s 跟%s吵了起来" % [name, _name_of(residents, target)])

		"comfort":
			var dlg3 := str(payload.get("dialogue", ""))
			runtime["conversation_partner"] = target
			_touch_relation(resident, target, ev)
			state["current_activity"] = "安慰"
			if dlg3 != "":
				return _ok_content(dlg3)
			return _ok_content("%s 在安慰%s" % [name, _name_of(residents, target)])

		"wait":
			var dur := WorldConfigLoader.as_int(payload.get("duration_sec", 0), 0)
			if dur <= 0:
				dur = ContractTypes.DEFAULT_WAIT_SEC
			extra["wait_sec"] = dur
			state["current_activity"] = "等待"
			return _ok_content("%s 在原地等着（%d 游戏秒）" % [name, dur])

		"eat":
			var food := target
			if food == "":
				food = graph.nearest_with_tag(cur_place, "food", true, game_seconds)
			if food == "":
				extra["path_blocked"] = true
				state["current_activity"] = "找吃的"
				# 🔴 W-C98d：记下「下一次可以重试的 tick」= 现在 + 1 游戏小时。
				#    ⚠️ 刻意**不复用** `current_activity` 当冷却标记 —— 它是显示用字段，
				#       M3 的下一条动作（回家睡觉）会把它改掉 ⇒ 冷却每 2 tick 丢一次（见常量注释）。
				#    ⚠️ 粒度缺失/非法 ⇒ 算不出 tick ⇒ **不写**（= 退回"每 tick 重试"的旧行为，
				#       而不是写一个猜的值）。生产路径 `_make_ctx()` 恒带粒度。
				var retry_ticks := _eat_retry_ticks(tick_granularity_sec)
				if retry_ticks > 0:
					state["eat_retry_after_tick"] = tick + retry_ticks
				return _ok_content("%s 想吃饭，但附近没有开着门的吃食铺子" % name)
			_try_move(resident, food, residents)
			var red := WorldConfigLoader.as_float(needs_cfg.get("eat_hunger_reduction", 35.0), 35.0)
			var hunger := WorldConfigLoader.as_int(state.get("hunger", 0), 0)
			state["hunger"] = WorldConfigLoader.clamp_int(hunger - int(round(red)), 0, 100)
			state["current_activity"] = "吃饭"
			# 🔴 W-C98d：吃上了 ⇒ 冷却解除（缺键 = 无冷却；别留一个过期值让人误读）。
			state.erase("eat_retry_after_tick")
			extra["destination"] = food
			return _ok_content("%s 去%s吃了一顿" % [name, graph.place_name(food)])

		"sleep":
			var home := target
			if home == "":
				home = graph.home_of(str(resident.get("id", "")))
			if home == "":
				# 🔴 W-C96：运行期新人的住宿在 schedule.home_place（老居民仍走 Place.owner）。
				home = str((resident.get("schedule", {}) as Dictionary).get("home_place", ""))
			if home == "":
				state["current_activity"] = "歇着"
				return _ok_content("%s 想睡觉，但没地方睡" % name)
			_try_move(resident, home, residents)
			state["current_activity"] = "睡觉"
			extra["destination"] = home
			return _ok_content("%s 回家睡觉去了" % name)

		"follow":
			# 🔴🔴 W-C77e（L2-b）：**跟随** —— 应玩家「跟着我」，或自发想跟在某人身边。
			#    落两件事：① `state.intention` 记下跟随关系（M3 层次1 的 follow_player 规则据此
			#    在**零 LLM 成本**下持续跟随）；② 对方不在本地点 ⇒ **立即动身**（与 avoid 同一套落点解析）。
			#    🔴 何时"停"由模型自己决定（用户 Q3）：做出"离开型"动作 ⇒ 上面隐式放弃清字段；
			#    「太累了歇脚」= wait ⇒ 清；歇完还想跟 ⇒ 模型再发一次 follow 即可。
			var f_tgt_place := ""
			if residents.has(target):
				f_tgt_place = str((((residents[target] as Dictionary).get("state", {}) as Dictionary).get("location", "")))
			elif target == ContractTypes.PLAYER_ID:
				f_tgt_place = player_location
			# 🔴 W-C77f③：落 started_game_sec —— pack 里据此显示"已跟多久"，
			#    LocalRules 据此做超时兜底（模型知道时长才可能"自己决定回去"——小满案）。
			state["intention"] = {"kind": "follow", "target": target, "started_game_sec": int(game_seconds)}
			if f_tgt_place != "" and f_tgt_place != cur_place:
				var f_dest: Dictionary = _try_move(resident, f_tgt_place, residents)
				if not bool(f_dest.get("blocked", false)):
					extra["destination"] = f_tgt_place
					# 🔴 与 avoid 不同：follow **不清**自己刚写下的 intention（KEEPING 含 follow）
					return _ok_content("%s 答应跟着%s，动身追了上去" % [name, _name_of(residents, target)])
			return _ok_content("%s 现在跟着%s" % [name, _name_of(residents, target)])

		"avoid":
			var tgt_place := ""
			if residents.has(target):
				var tstate: Dictionary = residents[target].get("state", {})
				tgt_place = str(tstate.get("location", ""))
			# 🔴🔴 **W-C77d（L2-a，2026-10-13 真机实证）**：**玩家不在 `residents` 表里**
			#    ⇒ 上面那个分支对 `target == "player"` **恒为 false** ⇒ `tgt_place` 恒 `""`
			#    ⇒ 下面 `tgt_place != ""` 恒不成立 ⇒ **`avoid` 对着玩家永远不移动**。
			#    真机表现（用户录像）：气泡显示「（避开了你）」、`simulation.jsonl` 记
			#      「小林 有意避开了新来的邻居」，**但人一动不动** —— 玩家看到的就是"说了却不做"。
			#    ⇒ 玩家所在地点改从 `ctx["player_location"]` 取（`GameState._make_ctx()` 填）。
			#    ⚠️ 未就绪（玩家位置还没设过）⇒ 仍是 `""` ⇒ **不移动**（与旧行为一致，不是崩溃）。
			elif target == ContractTypes.PLAYER_ID:
				tgt_place = player_location
			if tgt_place != "" and tgt_place == cur_place:
				var away := graph.farthest_neighbor_from(cur_place, tgt_place)
				if away != "":
					_try_move(resident, away, residents)
					extra["destination"] = away
					state["current_activity"] = "避开"
					return _ok_content("%s 看见%s就换了个地方待着" % [name, _name_of(residents, target)])
			state["current_activity"] = "避开"
			return _ok_content("%s 有意避开了%s" % [name, _name_of(residents, target)])

		"observe":
			state["current_activity"] = "观望"
			if residents.has(target):
				extra["observed"] = target
				return _ok_content("%s 在留意%s" % [name, _name_of(residents, target)])
			if graph.has_place(target):
				extra["observed_place"] = target
				return _ok_content("%s 在%s打量着四周" % [name, graph.place_name(target)])
			return _ok_content("%s 在打量四周" % name)

	return _reject("动作 %s 没有状态处理分支（不应发生）" % action)


## 移动 —— 🔴 W-C48③ 起，本函数**只负责"启动 / 恢复一段移动"**，不再一步到位。
##
##   · 路径不通 ⇒ **不改任何状态**，返回 `{blocked: true}`（原有约束，保留）
##   · 通     ⇒ `state.moving_to = place_id`；`state.location` **保持出发地**（契约 §2）；
##             折线与进度存进本类的私有 `_moves`（不进契约视图）
##
## 🔴 与旧版的差别（契约 `数据结构.md §2.1`）：旧版"算出路径 → **只用来判通不通** →
##    `location`/`position` 直接设成目的地" = **逻辑层就是传送**。现在位置由
##    `advance_movement()` 逐 tick 推进，**到达那一刻才**改 `location`。
func _try_move(resident: Dictionary, place_id: String, residents: Dictionary = {}) -> Dictionary:
	var state: Dictionary = resident.get("state", {})
	var agent_id := str(resident.get("id", ""))
	var cur := str(state.get("location", ""))
	if not graph.has_place(place_id):
		return {"blocked": true}

	# ---- 🔴 打断语义 ①：**同目标 ⇒ 幂等**（不动已有进度）----
	# 为什么必须有（这是 **livelock 守门项**，不是"顺手加的整洁"）：
	#   `LocalRules._decide_scheduled_move()`（M3）在"人还没到"时**每 tick 重发
	#   同一个 `move_to`** —— 它只比 `location`，不看 `moving_to`。
	#   若这里重算路径并把进度清零 ⇒ 居民**永远走不到**（现象 = "所有人一直在路上"，
	#   极难归因）。M0 方案 §11.5⑤ 已登记"⑤ M3 日程判定：承认人可能在路上"，
	#   在那之前 **M2 侧必须自己扛住重发**。
	if _moves.has(agent_id) \
			and str(state.get("moving_to", "")) == place_id \
			and str((_moves[agent_id] as Dictionary).get("dest", "")) == place_id:
		return {"blocked": false, "started": false, "resumed": true}

	var path := graph.find_path(cur, place_id)
	if path.is_empty():
		# 路径不通 ⇒ **一个字段都不改**（含 `moving_to` / `position`）。
		# 契约 §3.2：不可达**不拒绝 Intent**，落成事件后原地等待。
		return {"blocked": true}

	# ---- 打断语义 ②：异目标（或本来没在移动）⇒ 清旧的、**从当前位置**重算 ----
	# 折线起点用"他**现在**站的地方"，不是出发地中心 —— 保证位置**连续**
	# （否则会瞬间弹回出发地）。逻辑归属 `location` 全程仍是出发地（契约 §2.1③）。
	var pts := _build_points(path, place_id, agent_id, state,
			_positions_of(residents, agent_id))
	if pts.is_empty():
		return {"blocked": true}
	var total := _polyline_length(pts)
	if total <= 0.0:
		# 零长 ⇒ 他**已经站在终点的落点上**（最常见：同地点内再 `move_to` 一次）。
		# 没有可走的路程 ⇒ 直接落位、**不进入"移动中"**（契约：`moving_to == ""` 就是不在移动）。
		_moves.erase(agent_id)
		_arrive(state, place_id, pts)
		return {"blocked": false, "started": false, "arrived": true}

	_moves[agent_id] = {
		"dest": place_id,
		"points": pts,
		"total": total,
		# 🔴 进度 = **float**，每 tick 只加不减。派单 §2.2：**不许每 tick 取整** ——
		#    取整会把"不足一格"的余量丢掉 ⇒ 系统性变慢。
		"travelled": 0.0,
	}
	state["moving_to"] = place_id
	var cur_pos: Variant = state.get("position", [])
	if not (cur_pos is Array and (cur_pos as Array).size() == 2):
		state["position"] = [int((pts[0] as Vector2i).x), int((pts[0] as Vector2i).y)]
	# 🔴 W-C63：把轴向折线带出去 —— `_apply()` 逐段求 ETA、估「预计到达 tick」
	#    （停留宽限 = 预计到达 tick + N）。**只在这里带**：其余返回路径要么没启动移动
	#    （`blocked`）、要么幂等重发（`resumed`，宽限早在启动时定了）、要么零长（0.0）。
	return {"blocked": false, "started": true, "points": pts}


## 🔴🔴 W-C63（M2）：落「**停留宽限**」—— 见 `busy_grace_game_min` 的语义说明。
##
## 只对**【非日程来源】**的移动生效：
##   · **来源判别** = `payload.thought` 是否以 `SCHEDULE_THOUGHT_PREFIX` 开头
##     （日程由 `LocalRules._decide_scheduled_move()` 造，`thought = "日程：…"`）；
##   · 🔴 **不许**用 `call_type` 判（契约 §1.3 / §2 教训）。
##
## 只在**真的（可能）开始了一段移动**时写：`started`（已动身）或 `arrived`
##   （零长 ⇒ 他已经在落点上，`预计到达 tick` = 现在）。`blocked` / `resumed` 都不写 ——
##   `resumed` 是"同一目标的重发"（宽限在启动那一次就定了），写它只会**重复置同一个值**。
##
## 🔴 **为什么这套写法不会造成"永不回"**（判据③ 明令禁止的形态）：
##   本函数**只做一次赋值** `= tick + eta + N`，**从不做 `+= N` / `max(旧值, …)`**
##   ⇒ 宽限**自锚定在当前时刻**（`≤ 现在 + 最长路程 + N`），**不可能无限延长**。
##   谁都不能"每 tick 刷新它" —— 会每 tick 重发同一个 `move_to` 的**只有日程**
##   （`LocalRules._decide_scheduled_move()`），而日程正是被本函数**排除**的那一类。
##
## ⚠️ 与「跨天清零」的关系（如实登记）：`GameState._rollover_day()` 会把全员的
##   `busy_until_tick` 置 0 ⇒ 宽限**不跨游戏日**。当前 N=120（2 游戏小时）且实测往返
##   都发生在 06:00–08:41（`W-C62` §3.5）⇒ 午夜清零点够远，不影响本条判据。
func _grant_busy_grace(state: Dictionary, payload: Dictionary, dest: Dictionary,
		tick: int, tick_granularity_sec: int) -> void:
	# ① 未配置 / 无有效 tick 粒度 ⇒ **一个字段都不碰**（= 退回旧行为）。
	if busy_grace_game_min <= 0.0 or tick_granularity_sec <= 0:
		return
	# ② 来源 = 日程 ⇒ 不设（日程自己就是"该去哪儿"，无需宽限）。
	if str(payload.get("thought", "")).begins_with(SCHEDULE_THOUGHT_PREFIX):
		return
	# ③ 没真正开始移动（blocked / 同目标幂等重发）⇒ 不设。
	if not (bool(dest.get("started", false)) or bool(dest.get("arrived", false))):
		return
	# ④ N（游戏分钟）⇒ tick。**不写死 1:1**（见 `busy_grace_game_min` 注释）。
	var grace_ticks := int(round(busy_grace_game_min * 60.0 / float(tick_granularity_sec)))
	if grace_ticks <= 0:
		return
	var eta := 0
	var pts: Array = dest.get("points", [])
	for i in range(1, pts.size()):
		eta += _eta_ticks((pts[i - 1] as Vector2i).distance_to(pts[i]), tick_granularity_sec)
	state["busy_until_tick"] = tick + eta + grace_ticks


## 🔴 W-C98d：把「1 游戏小时」（`EAT_RETRY_GAME_SEC`）换算成 tick 数。
## 粒度缺失 / 非法（≤ 0）⇒ 返回 0 ⇒ 调用方**不写冷却字段**（不猜值）。
## ⚠️ 与 `_grant_busy_grace()` 同一个坑：**不写死 1:1** —— 粒度改了这里自动跟着变。
func _eat_retry_ticks(tick_granularity_sec: int) -> int:
	if tick_granularity_sec <= 0:
		return 0
	return maxi(int(round(float(EAT_RETRY_GAME_SEC) / float(tick_granularity_sec))), 1)


## 走完 `cells` 格需要几个 tick = `ceil(cells ÷ 每 tick 格数)`。
## 🔴 每 tick 格数**与 `advance_movement()` 逐字同式**（速度 × 粒度/60）—— 两处若漂，
##    "预计到达"就不再是预计（宽限会系统性偏短或偏长）。改这里必须同步改那里。
func _eta_ticks(cells: float, tick_granularity_sec: int) -> int:
	var per_tick: float = walk_speed_cells_per_game_min * (float(tick_granularity_sec) / 60.0)
	if per_tick <= 0.0:
		return 0
	return int(ceil(cells / per_tick))


## 每 tick 推进所有"正在移动"的居民。由 `GameState._on_world_tick()` 调用。
## 返回本次**到达**的 agent_id 数组（调用方可拿去记日志；当前无消费方）。
##
## 🔴 单位口径（派单 §2.2）：速度是**格 / 游戏分钟**（游戏时间口径）⇒
##      本 tick 该走的格数 = walk_speed_cells_per_game_min × (tick_granularity_sec / 60)
##    用**现实秒**算会让加速档失效：倍速 N ⇒ 游戏时间 ×N ⇒ 每 tick 现实时长 ÷N，
##    所以"按游戏分钟"算出来的"每 tick 格数"在倍速下**仍然正确**（人一 tick 走 N 倍）。
func advance_movement(residents: Dictionary, tick_granularity_sec: int,
		player_pos_cells: Array = [], tick: int = -1) -> Array:
	var arrived: Array = []
	var per_tick: float = walk_speed_cells_per_game_min * (float(tick_granularity_sec) / 60.0)
	if per_tick <= 0.0:
		# 🔴 **响亮地**失败，而不是静默退回"传送"：速度非正 ⇒ 谁也走不动。
		#    （`GameState` 在装配时对"config 缺该字段"另有一条 push_error。）
		# 🔴 早退路径也要清停请求，否则它会**跨 tick 残留**（下一条路径就"白停一次"）。
		_stop_requests.clear()
		return arrived

	for agent_id in residents.keys():
		var aid := str(agent_id)
		var res: Dictionary = residents[agent_id]
		if not (res is Dictionary):
			continue

		# 🔴 `W-C53` 玩家请求停 ⇒ **整段跳过**：不推进、不改任何字段。
		#    关键在"不改"：`moving_to` 留着 ⇒ 数据结构 §2 的例外
		#    （`moving_to != ""` ⇒ `position` 可在路径上）继续覆盖「停在半路」，
		#    所以这里**不需要**再放宽任何约束。
		if _stop_requests.has(aid):
			continue

		var state: Dictionary = res.get("state", {})
		var moving_to := str(state.get("moving_to", ""))

		# ---- 自愈：`moving_to` 非空、但**没有进度记录** ----
		# 来源：**读档**（进度是实现细节、不入存档 ⇒ 恢复后 `moving_to` 还在、路径没了）。
		# 不处理的话那个人会**永久卡在"移动中"**（`moving_to` 永不生效、也永不清空）。
		# 处置 = 就地重算一次（从当前位置到 `moving_to`）⇒ 等价于"接着走"。
		if moving_to != "" and not _moves.has(aid):
			var healed := false
			if graph.has_place(moving_to):
				var hpath := graph.find_path(str(state.get("location", "")), moving_to)
				if not hpath.is_empty():
					var hpts := _build_points(hpath, moving_to, aid, state,
							_positions_of(residents, aid))
					if not hpts.is_empty():
						healed = true
						var htotal := _polyline_length(hpts)
						if htotal <= 0.0:
							_arrive(state, moving_to, hpts)
							arrived.append(aid)
							continue
						_moves[aid] = {
							"dest": moving_to, "points": hpts,
							"total": htotal, "travelled": 0.0,
						}
			if not healed:
				# 目标没了 / 不通 ⇒ 只能视为"没在移动"（否则就是永久卡死）。
				state["moving_to"] = ""
				continue

		# ---- 🔴🔴 W-C77f（L2-b 第二段）：**贴身跟随步进** —— 「跟着人物行走」----
		# 条件：跟随意图（follow+player）+ **不在路径行走**（moving_to == ""，跨地点的长腿仍走路网）
		#   + 玩家像素已知 + 不在忙（睡觉/进食的 busy 窗口内不跟）。
		# 行为：向玩家像素**沿单轴**走 per_tick 格；距离 ≤ 2.0 格就停在身边。
		# 🔴 location：贴身跟随只在同地点内启用，候选仍须落在玩家所在地点；
		#    跨矩形/跨地点的长腿交给 path move_to 的路网步进。
		# 🔴 停/歇/睡由上层管：紧急需求先于跟随（M3），busy 窗口在此拦截 ⇒ 身体≠意愿（Q3）。
		if moving_to == "" and not _moves.has(aid) 				and player_pos_cells.size() == 2 and tick >= 0:
			var itn: Dictionary = state.get("intention", {})
			if str(itn.get("kind", "")) == ContractTypes.FOLLOW_KIND 					and str(itn.get("target", "")) == ContractTypes.PLAYER_ID:
				var busy_u := int(state.get("busy_until_tick", 0))
				# 🔴 W-C77f②（用户 10-21 实测「轨迹奇怪」）：**只在本地点内贴身单轴步进**；
				#    跨地点的长腿交给 LocalRules 的 path move_to（走路网）——
				#    两种模式混跑会锯齿（直线跨界 ⇒ path 介入 ⇒ 到达 ⇒ 又直线 ⇒ 循环）。
				var p_plc := graph.get_place_at(Vector2i(int(player_pos_cells[0]), int(player_pos_cells[1])))
				var same_place := p_plc != "" and p_plc == str(state.get("location", ""))
				if same_place and busy_u <= tick:
					_follow_nearby(state, aid, residents,
							Vector2(float(player_pos_cells[0]), float(player_pos_cells[1])), p_plc, per_tick)
		if not _moves.has(aid):
			continue
		var mv: Dictionary = _moves[aid]
		var points: Array = mv.get("points", [])
		if points.size() < 2:
			_moves.erase(aid)
			state["moving_to"] = ""
			continue
		var i := clampi(int(mv.get("next", 1)), 1, points.size() - 1)
		var a := Vector2(points[i - 1])
		var b := Vector2(points[i])
		var along := float(mv.get("along", 0.0))
		var others := _positions_of(residents, aid)
		if player_pos_cells.size() == 2:
			others.append(Vector2(float(player_pos_cells[0]), float(player_pos_cells[1])))

		# 路径起点用四舍五入格；若居民从小数跟随位启动，先单轴补足这个偏移，
		# 不把 x/y 两轴一次性瞬吸到整格。已在折线中段（along>0）时不回拉。
		var pos_now: Array = state.get("position", [])
		if pos_now.size() == 2 and along <= 0.000001:
			var cur_v := Vector2(float(pos_now[0]), float(pos_now[1]))
			if cur_v.distance_to(a) > 0.001:
				var axis := 0 if absf(a.x - cur_v.x) >= absf(a.y - cur_v.y) else 1
				var step_v := cur_v
				var axis_delta: float = a[axis] - cur_v[axis]
				if not is_zero_approx(axis_delta):
					step_v[axis] += signf(axis_delta) * minf(absf(axis_delta), per_tick)
					if _cell_free(step_v, others) \
							and not WorldObstacles.segment_hits_any(cur_v, step_v, _ensure_solids(), 1.1):
						state["position"] = [step_v.x, step_v.y]
				continue

		var length := a.distance_to(b)
		var end := minf(length, along + per_tick)
		var candidate := a.move_toward(b, end).round()
		if not _cell_free(candidate, others, a if i == 1 else null):
			_detour(mv, state, aid, others, candidate)
			continue
		state["position"] = [int(candidate.x), int(candidate.y)]
		mv["travelled"] = float(mv["travelled"]) + (end - along)
		if end < length:
			mv["along"] = end
		elif i + 1 < points.size():
			mv["next"] = i + 1
			mv["along"] = 0.0
		else:
			_moves.erase(aid)
			_arrive(state, str(mv["dest"]), points)
			arrived.append(aid)
	# 🔴 `W-C53`：停请求**只存活一个 tick** —— 本 pass 跑完即清。
	#    想让他继续停，下一个 tick 再请求一次（M4 每帧调；见 `_stop_requests` 的取舍论证）。
	_stop_requests.clear()
	return arrived


## 同地点贴身跟随：主轴优先、每 tick 只走一个轴；按另一轴投影算出
## 不越过 2 格停距的本轴余量。整数端点用整格步速，非整数端点允许小数步。
func _follow_nearby(state: Dictionary, aid: String, residents: Dictionary,
		target: Vector2, place: String, per_tick: float) -> void:
	var pos: Array = state.get("position", [])
	if pos.size() != 2:
		return
	var cur := Vector2(float(pos[0]), float(pos[1]))
	var gap := target - cur
	const KEEP := 2.0
	if gap.length() <= KEEP:
		return
	var primary := 0 if absf(gap.x) >= absf(gap.y) else 1
	var others := _positions_of(residents, aid)
	others.append(target)
	for axis in [primary, 1 - primary]:
		# 另一轴保持不动，算出本轴离两格停距还有多少，避免越过或只剩碎步。
		var cross: float = gap[1 - axis]
		var room := absf(gap[axis]) - sqrt(maxf(0.0, KEEP * KEEP - cross * cross))
		var step := minf(room, per_tick)
		if per_tick >= 1.0 and gap == gap.round():
			step = minf(floorf(room), roundf(per_tick))
		if step <= 0.0001:
			continue
		var fc := cur
		fc[axis] += signf(gap[axis]) * step
		if _cell_free(fc, others) and graph.get_place_at(Vector2i(fc)) == place \
				and not WorldObstacles.segment_hits_any(cur, fc, _ensure_solids(), 1.1):
			state["position"] = [fc.x, fc.y]
			return


## 丢弃全部移动进度（**读档 / 复位**时用）。
## 🔴 为什么读档必须调它：进度是**实现细节、不入存档** ⇒ 不清的话会拿"存盘前的路径"
##    去推**读回来的**位置 = 位置跳变。（读档后靠 `advance_movement()` 的自愈分支接着走。）
func clear_moves() -> void:
	_moves.clear()


## 玩家点某居民 ⇒ 请求他**停下**（契约 `W-C53`）。
##
## 🔴 **这不是 Intent** —— Intent 是 M3 的推理产物；本方法承载的是**玩家输入**，
##    不经 M3 推理（与 `set_player_position` 同族：玩家直接作用世界）。
##
## 🔴 **不清 `moving_to`**：那正是"停在半路"合法性的来源 —— 数据结构 §2 的例外
##    （`moving_to != ""` ⇒ `position` 可在 `location → moving_to` 的路径上）。
##    清掉它 ⇒ 停在半路就**违反 position 约束**，等于逼契约再放宽一次（M0 明确否决了那条路）。
##
## ⚠️ **语义：只对"下一个 tick"有效**（`advance_movement()` 跑完即清）⇒
##    **调用方必须每 tick / 每帧调**（见 `_stop_requests` 的取舍论证）。
##
## 幂等：重复调用只是把同一个 key 再置一次（Dictionary ⇒ 天然幂等）。
## 未知 id / 空串：照存不误 —— 推进时按 `residents` 的 key 匹配 ⇒ **天然不命中**，
##    不崩、也不误伤任何真实居民（契约要求"静默返回"）。
func request_resident_stop(agent_id: String) -> void:
	_stop_requests[agent_id] = true


## 🔴 W-C97c：**取消某人的移动进度**（受伤倒下时用）。
##   只清内部 `_moves`（折线/进度是**实现细节**，不进契约视图）+ 顶掉这一 tick 的停请求；
##   **不碰 `state`** —— `moving_to` / `location` / `position` 的一致性由 **GameState** 负责
##   （调用方 `_maybe_watch_accident()` 会同步把 `moving_to` 置空、位置留在原地）。
##   幂等；未知 id 也安全（两个 Dictionary 都只是 erase）。
func cancel_movement(agent_id: String) -> void:
	_moves.erase(agent_id)
	_stop_requests.erase(agent_id)


## 折线顶点（格）= [**他当前位置**] + [途经地点的干净锚点] + [目的地内的落点]，
## 且**每一段都经 `WorldObstacles.route_around_obstacles` 展开** ——
## ⇒ 折线上的任何线段都不穿建筑墙脚（🔴 W-C108 硬要求）。
## 🔴 起点用"实际位置"而不是出发地中心：打断/重算时才能保证位置连续。
func _build_points(path: PackedStringArray, dest: String, agent_id: String,
		state: Dictionary, occupied: Array = []) -> Array:
	var solids := _ensure_solids()
	# ---- 起点（格，float 域）= 他现在站的地方 ----
	var start_v := Vector2.ZERO
	var has_start := false
	var pos: Variant = state.get("position", [])
	if pos is Array and (pos as Array).size() == 2:
		start_v = Vector2(float((pos as Array)[0]), float((pos as Array)[1]))
		has_start = true
	elif path.size() > 0:
		var c0 := graph.center_of(str(path[0]))
		start_v = Vector2(float(c0.x), float(c0.y))
		has_start = true
	var landing := _position_in(dest, agent_id, occupied)
	var landing_v := Vector2(float(landing[0]), float(landing[1]))

	# ---- 🔴 W-C113：沿街行走 —— 出前院上最近街道 → 沿中心线/hubs 走 →
	#      下街进目的地前院，不再草地斜穿。只在「开关开 + 跨地点」时启用；
	#      入口/出口连接段任一不可得 ⇒ 本次判为不通；街段本身不可得才退回途经点算法。
	if street_routing and str(state.get("location", "")) != dest and has_start:
		var mask := _ensure_street_mask()
		if not mask.is_empty():
			var entry := TownRoads.nearest_mask_cell(
					mask, street_grid_size.x, street_grid_size.y, start_v)
			var exit_m := TownRoads.nearest_mask_cell(
					mask, street_grid_size.x, street_grid_size.y, landing_v)
			if entry.x >= 0 and exit_m.x >= 0:
				var street := TownRoads.route(
						mask, street_grid_size.x, street_grid_size.y, entry, exit_m)
				if not street.is_empty():
					var join := [Vector2(entry), Vector2(exit_m)]
					var entry_seg := WorldObstacles.route_around_obstacles(
							start_v, join[0], solids, 1.4)
					var exit_seg := WorldObstacles.route_around_obstacles(
							join[1], landing_v, solids, 1.4)
					if entry_seg.is_empty() or exit_seg.is_empty():
						return []
					var pts: Array = []
					for c in entry_seg:
						var vi := Vector2i(c)
						if pts.is_empty() or pts[pts.size() - 1] != vi:
							pts.append(vi)
					for c in street:
						if pts.is_empty() or pts[pts.size() - 1] != c:
							pts.append(c)
					for c in exit_seg:
						var vi := Vector2i(c)
						if pts.is_empty() or pts[pts.size() - 1] != vi:
							pts.append(vi)
					if pts.size() >= 2:
						return pts

	# ---- 原始途经点（格，float 域）----
	var raw: Array[Vector2] = []
	if has_start:
		raw.append(start_v)
	# 途经的中间地点：走它的「可站锚点」（避开墙脚的确定性落点）
	for i in range(1, path.size() - 1):
		raw.append(_anchor_cell_v(str(path[i])))
	raw.append(landing_v)
	# ---- 逐段绕障展开 ----
	var pts2: Array = []
	for i in range(raw.size() - 1):
		var seg := WorldObstacles.route_around_obstacles(raw[i], raw[i + 1], solids, 1.4)
		if seg.is_empty():
			return []
		for c in seg:
			var vi := Vector2i(c)
			if pts2.is_empty() or pts2[pts2.size() - 1] != vi:
				pts2.append(vi)
	if pts2.is_empty() and not raw.is_empty():
		pts2.append(Vector2i(int(round(raw[0].x)), int(round(raw[0].y))))
	return pts2


## 折线总长（格）。
func _polyline_length(pts: Array) -> float:
	var l := 0.0
	for i in range(pts.size() - 1):
		l += (pts[i] as Vector2i).distance_to(pts[i + 1] as Vector2i)
	return l


## 被角色挡住时做局部绕行的重排：沿原折线找第一个可站回接点，保留其后路线；
## 只绕开角色临时占位，不传送、不换目的地。无路则原地等待下一 tick。
func _detour(mv: Dictionary, state: Dictionary, aid: String, others: Array, blocked_cell: Vector2) -> void:
	var points: Array = mv["points"]
	var i := int(mv.get("next", 1))
	var goal := blocked_cell
	# 在原折线上逐格找回接点。哪怕被挡的是拐角，也不跳去下一条街的远端。
	while not _cell_free(goal, others):
		if goal == Vector2(points[i]):
			i += 1
			if i == points.size():
				var alt := _position_in(str(mv["dest"]), aid, others)
				goal = Vector2(float(alt[0]), float(alt[1]))
				if not _cell_free(goal, others):
					return
				break
		goal = goal.move_toward(Vector2(points[i]), 1.0)
	if i < points.size() and goal == Vector2(points[i]):
		i += 1
	var cur: Array = state["position"]
	var blocked := _ensure_solids().duplicate()
	var radius := Vector2.ONE * (WorldObstacles.CHAR_MIN_SEP_CELLS - 1.1)
	for other in others:
		blocked.append(Rect2(other - radius, radius * 2.0))
	var route := WorldObstacles.route_around_obstacles(
			Vector2(float(cur[0]), float(cur[1])), goal, blocked, 1.1)
	if route.is_empty():
		return
	for j in range(i, points.size()):
		route.append(points[j])
	if route.size() == 1:
		route.append(route[0])
	mv["points"] = route
	mv["next"] = 1
	mv["along"] = 0.0
	mv["total"] = float(mv["travelled"]) + _polyline_length(route)


## 到达：**这一刻才改 `location`**（契约 §2），并清空 `moving_to`。
func _arrive(state: Dictionary, dest: String, pts: Array) -> void:
	state["location"] = dest
	state["moving_to"] = ""
	if not pts.is_empty():
		state["position"] = _last_point(pts)


func _last_point(pts: Array) -> Array:
	if pts.is_empty():
		return [0, 0]
	var last: Vector2i = pts[pts.size() - 1]
	return [last.x, last.y]


## 地点内一个确定的位置（同一居民每次都一样），并把居民错开，别全叠在同一个点。
## 保证落在 location 的 rect 内 —— 契约 §2 的字段约束。
## 🔴 W-C108：哈希槽**偏向下半区**（有楼 ⇒ 门廊/前院一侧），且必须
##    ① 严格在 rect 内 ② 不碰任何实体墙脚（margin 1.1 格）
##    ③ 与 `occupied` 里每个位置中心距 ≥ `CHAR_MIN_SEP_CELLS`（1.6 格）。
##    撞了就在 rect 内按步长 2 格确定性扫描；实在找不到 ⇒ 退回哈希槽（不越界优先）。
func _position_in(place_id: String, agent_id: String, occupied: Array = []) -> Array:
	var r := graph.rect_of(place_id)
	if r.size() != 4:
		return [0, 0]
	var x := int(r[0])
	var y := int(r[1])
	var w := int(r[2])
	var h := int(r[3])
	var solids := _ensure_solids()
	var occ := _occupied_vecs(occupied)
	var has_bld: bool = WorldObstacles.BUILDING_PLACE_MAP.has(place_id)
	var hsh: int = abs(str(agent_id).hash())
	var base_x := x + w / 2
	var base_y := y + h / 2 + (h / 4 if has_bld else 0)
	var cands: Array[Vector2i] = []
	# 首选：哈希槽（下半区偏置）
	cands.append(Vector2i(
		clampi(base_x + (hsh % 7) - 3, x, x + maxi(w - 1, 0)),
		clampi(base_y + ((hsh / 7) % 5) - 2, y, y + maxi(h - 1, 0))))
	# 确定性扫描：以 base 为圆心逐圈外扩（步长 2 格）；有楼的地点先只扫下半区
	var lim := maxi(w, h)
	for pass_i in (2 if has_bld else 1):
		for step in range(2, lim + 2, 2):
			for dy in range(-step, step + 1, 2):
				for dx in range(-step, step + 1, 2):
					if maxi(absi(dx), absi(dy)) != step:
						continue
					var cx := base_x + dx
					var cy := base_y + dy
					if cx < x or cx >= x + w or cy < y or cy >= y + h:
						continue
					if has_bld and pass_i == 0 and cy < y + h / 2:
						continue   # 有楼 ⇒ 第一轮只扫门廊侧（下半区）
					cands.append(Vector2i(cx, cy))
	for c in cands:
		var pt := Vector2(float(c.x), float(c.y))
		if WorldObstacles.point_hits_any(pt, solids, 1.1):
			continue
		var ok := true
		for ov in occ:
			if pt.distance_to(ov) < WorldObstacles.CHAR_MIN_SEP_CELLS:
				ok = false
				break
		if ok:
			return [c.x, c.y]
	# 兜底：返回首选哈希槽（保证在 rect 内；已尽力避让）
	return [int(cands[0].x), int(cands[0].y)]


## ============================================================
## 🔴 W-C108：绕障 / 防叠所需的私有助手
## ============================================================

## 实体墙脚矩形（格坐标）—— 惰性缓存：graph 或地点数变了才重建。
func _ensure_solids() -> Array:
	if _solids_graph_ref != graph or _solids_place_count != graph.place_count():
		_solids_graph_ref = graph
		_solids_place_count = graph.place_count()
		_solids_cells = WorldObstacles.all_solid_rects_cells(
				graph.all_places_minimal(), 16.0)
	return _solids_cells


## 🔴 W-C113：街道可走掩码（格坐标）—— 与 `_ensure_solids` 同口径惰性重建
##    （graph 引用或地点数变了才重算）。hubs = town_roads.json 声明的露天接驳地点
##    （plaza / dock），取 graph 里真实存在的 rect。
func _ensure_street_mask() -> PackedByteArray:
	if _street_graph_ref != graph or _street_place_count != graph.place_count() \
			or _street_mask.is_empty():
		_street_graph_ref = graph
		_street_place_count = graph.place_count()
		var hubs: Array = []
		for hid in TownRoads.hub_ids():
			if graph.has_place(str(hid)):
				var rc: Array = graph.rect_of(str(hid))
				if rc.size() == 4:
					hubs.append(rc)
		_street_mask = TownRoads.street_mask(
				street_grid_size.x, street_grid_size.y, hubs,
				_ensure_solids(), STREET_CLEARANCE_CELLS)
	return _street_mask


## 其他居民的当前位置（格，Vector2 序列）。self_id 除外；无 position 的跳过。
func _positions_of(residents: Dictionary, self_id: String) -> Array:
	var out: Array = []
	for k in residents.keys():
		var aid := str(k)
		if aid == self_id:
			continue
		var st: Variant = (residents[k] as Dictionary).get("state", {})
		if not (st is Dictionary):
			continue
		var p: Variant = (st as Dictionary).get("position", [])
		if p is Array and (p as Array).size() == 2:
			out.append(Vector2(float((p as Array)[0]), float((p as Array)[1])))
	return out


## occupied 入参归一化：接受 Vector2 / [x,y] 数组混合。
func _occupied_vecs(occupied: Array) -> Array:
	var out: Array = []
	for o in occupied:
		if o is Vector2:
			out.append(o)
		elif o is Array and (o as Array).size() == 2:
			out.append(Vector2(float((o as Array)[0]), float((o as Array)[1])))
	return out


## 格点是否"干净"：不卡实体墙脚（margin 1.1）且离所有 occupied ≥ CHAR_MIN_SEP_CELLS。
func _cell_free(pt: Vector2, others: Array, escape_from: Variant = null) -> bool:
	if WorldObstacles.point_hits_any(pt, _ensure_solids(), 1.1):
		if not (escape_from is Vector2):
			return false
		# 首段可从已陷入的墙脚向外走，仍不能走进别的实体或穿过其他人。
		var start: Vector2 = escape_from
		var axis := 0 if pt.x != start.x else 1
		for solid in _solids_cells:
			var wall := (solid as Rect2).grow(1.1)
			if wall.has_point(pt):
				var escape_ok := pt == start or WorldObstacles.moving_toward_exit(start, pt, wall, axis)
				if not wall.has_point(start) or not escape_ok:
					return false
	var occ := _occupied_vecs(others)
	for ov in occ:
		if pt.distance_to(ov) < WorldObstacles.CHAR_MIN_SEP_CELLS:
			return false
	return true


## 地点内的可站锚点（Vector2，格坐标）—— 中间途经点用。
func _anchor_cell_v(place_id: String) -> Vector2:
	var rc: Array = graph.rect_of(place_id)
	if rc.size() != 4:
		return Vector2.ZERO
	var cell := WorldObstacles.walkable_anchor_cell(place_id, rc, _ensure_solids(), 16.0)
	return Vector2(float(cell.x), float(cell.y))


func _touch_relation(resident: Dictionary, target_id: String, ev: Dictionary) -> void:
	var relations: Dictionary = resident.get("relations", {})
	if not relations.has(target_id):
		relations[target_id] = {
			"affinity": 0,
			"familiarity": 0,
			"label": "",
			"last_interaction_tick": 0,
			"last_interaction_event": "",
		}
	var rel: Dictionary = relations[target_id]
	rel["last_interaction_tick"] = WorldConfigLoader.as_int(ev.get("tick", 0), 0)
	rel["last_interaction_event"] = ""     # 事件 id 由 GameState 落成后回填


func _name_of(residents: Dictionary, agent_id: String) -> String:
	if residents.has(agent_id):
		return str(residents[agent_id].get("name", agent_id))
	# 🔴🔴 **W-C77c（2026-10-13 真机抓到）**：玩家**不在** `residents` 表里（这是结构事实，
	#    见 `_check_target_semantics` 里"`residents` 就是**真实居民**的定义"那段注释）
	#    ⇒ 旧实现在这里**回落成原始 id** ⇒ 事件内容被写成
	#      「小林 有意避开了**player**」—— **原始 id 泄进了玩家可见/可聚合的文案**。
	#    ⚠️ **它没在屏幕上暴露**（M4 把 `action` 换成了旁白注解），**但事件流里存的就是 `player`**
	#      ⇒ 污染 `simulation.jsonl` 与 20 日「小镇故事」聚合（长跑统计里会多出一堆 `player`）。
	#    ⇒ 用契约的**显示名**常量（与 prompt 给模型的称谓**同源**，不新增第二份定义）。
	if agent_id == ContractTypes.PLAYER_ID:
		return ContractTypes.PLAYER_DISPLAY_NAME
	return agent_id


# ============================================================
# 小工具
# ============================================================

func _ok_content(text: String) -> Dictionary:
	return {"ok": true, "content": text}


func _reject(msg: String) -> Dictionary:
	return {"ok": false, "error": msg, "event": {}}


func _err(msg: String) -> Dictionary:
	return {"ok": false, "error": msg}
