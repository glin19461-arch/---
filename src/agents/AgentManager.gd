## M3 · Agent 管理器（装配层）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 职责（**只有四件**）：
##   ① 持有 5 个 `ResidentAgent` 实例（每个居民一个）
##   ② 订阅 `IWorld.tick_advanced` → 逐个 `on_tick()`（调度的**唯一入口**）
##   ③ 订阅 `IWorld.player_input_received` → 路由到目标居民（第 5 步，T1）
##   ④ 注入依赖：`ILlm`（可空）+ 共享 `DecisionCostGuard`
##
## 🔴 **本类不注册 autoload、不改 `project.godot`**（M0 §5-3 裁决：批准方案 B，
##    装配归 M0）。所以它是**普通类**，由上层（场景 / 验收脚本 / 未来 M0 的组装）
##    自己 `new()` + `build(world, cfg)` + `start()`。
##
## 🔴 **extends RefCounted，不是 Node** —— M3 的硬约束是"不碰 Godot 节点"。
##    但 `IWorld` 是 `Node`，要 `connect` 它的信号……见 `start()` 的注释：
##    **`connect` 是 `Object.connect`，不是节点树操作**，与 `ILlm` 同理（ILlm 也是 Node）。
##
## 🔴 **依赖方向**：本类 → ResidentAgent / ILlm / IWorld。**不得**被这三个反向依赖。
class_name AgentManager
extends RefCounted


## 等待 tick 时的兜底：`IWorld` 若没接上，`on_tick` 里要能早退（不空转）
const DEFAULT_RULES_PATH := "res://config/decision_rules.json"

var _agents: Dictionary = {}        # agent_id -> ResidentAgent
var _order: Array = []              # 稳定顺序（`Dictionary` 迭代序不保证，验收要可复现）
var _world: IWorld = null
var _llm: ILlm = null
var _guard: DecisionCostGuard = null
var _rules: Dictionary = {}
var _started: bool = false

## 🔴 观测：`tick_advanced` 收到的次数（验收用；不影响行为）
var ticks_seen: int = 0
## 🔴 W-C83：上一次见到的 `day`（-1 = 还没见过）。跨天分发 `on_new_day()` 用。
var _last_day: int = -1

## 🔴 2026-10-03（第 6 步 · 居民对居民）：per-pair 冷却表。
##    键 = "actor>target"（**以"对"为粒度**，这是 T5 的 per-agent cooldown **挡不住**的维度）。
##    值 = 上次喂事件时的**累计游戏秒**。
##    ⚠️ 为什么必须要这一层：T5 的 cooldown 存在各自 `prev_state.last_trigger_abs` 里，
##       **不区分对象** ⇒ A→B 触发一次、B→A 触发一次，各自都没超冷却 ⇒ **无限来回**。
##    四层轮次上限见 `docs/契约/接口定义.md §8.4`（本层是**唯一新增**的一层）。
const PAIR_COOLDOWN_GAME_SEC := 1800        # 30 游戏分钟
var _pair_last_feed: Dictionary = {}

## 🔴 `W-C17`：第 20 日到达 ⇒ 聚合一次「小镇故事」并提交（**本进程只发一次**）。
const STORY_DAY := 20
## 🔴 **等反思到齐的宽限**（tick）。T6 的请求是异步的，10 人返回有先后（实测 8 人同 tick、
##    2 人顺延 6/18 tick）⇒ 需给窗口。取 60 tick（= 1 游戏小时 @粒度60），足够覆盖
##    正常异步延迟；超时则用现有内容发（避免"有人永远产不出 ⇒ 永久卡住"）。
const STORY_GRACE_TICKS := 60
var _story_emitted: bool = false
var _story_anchor_tick: int = -1

## 🔴 **旁听（T9）专用的 per-pair 冷却表**（2026-10-04 · L2 跨第三方）。
##
## 🔴 **键必须与 T8 的分开**（键形 `"speaker>listener@overhear"`）：
##    若共用 `_pair_last_feed` 的 `"A>B"`，那么 A 对 B 说过一次话之后，
##    **同一对 (A,B) 的旁听路径会在 1800 游戏秒内被 T8 挤掉** ⇒ T9 几乎永不触发
##    而**所有断言照样绿**（T8 自己工作正常）—— 典型的"静默失效"。
var _overhear_last_feed: Dictionary = {}

## 🔴 `W-C94`（P8-S3b）：新人模板（M5 的内容）。**本类只读它，不改它**。
const NEWCOMER_TEMPLATE_PATH := "res://src/llm/prompts/newcomer.tmpl"

## 🔴 `W-C94`：新人生成请求的 meta.agent_id —— **没有对应居民**（人还没搬来）。
##    契约 `ILlm.request()` 要求 agent_id 必填（配额记账），用 `"system"` 表示"这是镇子的事"。
const NEWCOMER_AGENT_ID := "system"

## 🔴 `W-C94`：新人请求是否在飞（闸门之一，防每 tick 重复发 = 白烧 token）。
var _arrive_pending: bool = false

## 🔴 `W-C94`：新人请求的 request_id（`ILlm` 的信号是**全局广播**的，必须靠它认领自己那条）。
##    `-1` = 当前没有在飞的请求。
var _arrive_req_id: int = -1

## 🔴 `W-C94`：上一次见到的 `day`（-1 = 还没见过）。**只在换日时**判断要不要来人 ——
##    放在每 tick 判会让"没在飞"的窗口反复开闸（虽然闸门仍拦得住，但读起来是错的）。
var _last_seen_day: int = -1


# ============================================================
# 装配
# ============================================================

## 建 5 个 agent 并 setup（**不订阅世界** —— 想跑再调 `start()`）。
##
## config 期望（可选）：
##   { "rules": Dictionary }?   # 默认从 `config/decision_rules.json` 读
##   { "agent_ids": Array }?    # 只建指定居民（默认 world 里全部）
func build(world: IWorld, cfg: Dictionary = {}) -> void:
	_world = world
	_rules = cfg.get("rules", {}) if (cfg.get("rules") is Dictionary) else {}
	if _rules.is_empty():
		_rules = WorldConfigLoader.load_config(DEFAULT_RULES_PATH)

	_agents.clear()
	_order.clear()
	if _world == null:
		return

	var ids: Array = []
	var want: Variant = cfg.get("agent_ids", null)
	if want is Array:
		ids = (want as Array).duplicate()
	else:
		for id in _world.get_all_resident_ids():
			ids.append(str(id))

	for id_v in ids:
		var id := str(id_v)
		var r := _world.get_resident(id)
		if r.is_empty():
			push_warning("AgentManager.build(): 世界没有居民「%s」，跳过" % id)
			continue
		var a := ResidentAgent.new()
		a.setup({
			"agent_id": id,
			"name": str(r.get("name", "")),
			"rules": _rules,
		}, _world)
		# 🔴 成本闸门是**全局共享**的（跨居民累计，口径见方案 §3.1-E）
		a.attach_cost_guard(_guard_ref())
		_agents[id] = a
		_order.append(id)
	# 🔴 W-C91（P8-S1）：把**真实人数**告诉成本护栏 —— 否则护栏按 config 里的人数算上限，
	#    人口动态（到来/离开/死亡）后必然算错（加人超支 / 减人静默降级）。
	#    将来 S3/S4 每次人口变动都要再调一次。
	DecisionCostGuard.set_live_agent_count(_agents.size())


## 🔴 W-C93（P8-S3）：**增量**加一位居民（不动已有 agent，记忆/状态都留着）。
## 与 `build()` 的区别：`build()` 是整批重建（会丢掉已有 agent 的内部状态）。
func add_one(id: String) -> bool:
	if _agents.has(id):
		return false
	var r := _world.get_resident(id)
	if r.is_empty():
		push_warning("AgentManager.add_one: 世界没有居民「%s」" % id)
		return false
	var a := ResidentAgent.new()
	a.setup({"agent_id": id, "name": str(r.get("name", "")), "rules": _rules}, _world)
	a.attach_cost_guard(_guard_ref())
	_agents[id] = a
	_order.append(id)
	DecisionCostGuard.set_live_agent_count(_agents.size())
	return true


## 🔴 W-C93：**名册对齐** —— 世界那边可能已经加了人（`GameState.add_resident`），
## 本类不知道 ⇒ 每 tick 对一次表。比"跨模块互相回调"稳（少一条隐式耦合）。
##
## 🔴 W-C95（P8-S4）：**双向**对表 —— 世界那边**少了**的人（离开/死亡，`alive=false`）
## 必须把 agent 摘掉。原来只加不减的后果：走了的人还会被 `on_tick` 拉着想事、
## 还占着成本护栏的名额（`set_live_agent_count`），等于给空气花钱。
## ⚠️ 只断 LLM、**不清记忆** —— 他曾经做过的事该留在历史里。
func _sync_roster() -> void:
	var world_ids := _world.get_all_resident_ids()
	for id_v in world_ids:
		var id := str(id_v)
		if not _agents.has(id):
			add_one(id)
	# ---- 世界不再包含 ⇒ 摘掉 ----
	# 先收集再删（边遍历 `_order` 边 erase 会跳元素）
	var alive: Dictionary = {}
	for id_v in world_ids:
		alive[str(id_v)] = true
	var gone: Array = []
	for id_v in _order:
		var id := str(id_v)
		if not alive.has(id):
			gone.append(id)
	for id_v in gone:
		var gid := str(id_v)
		var a: ResidentAgent = _agents.get(gid)
		if a != null:
			a.detach_llm()
		_agents.erase(gid)
		_order.erase(gid)
	if not gone.is_empty():
		DecisionCostGuard.set_live_agent_count(_agents.size())


## 订阅世界信号（`tick_advanced` + `player_input_received`）。**幂等**（重复调不会重复连接）。
##
## 🔴 **`connect` 是 `Object.connect`，不是节点树操作** ——
##    所以 `RefCounted` 也能连 `Node`（`IWorld` / `ILlm` 都是 `Node`）上面的信号。
##    这也是本类能"不碰 Godot 节点"却仍能收 tick 的原因。
##
## 🔴 两个订阅**必须成对**（`start()` 订、`stop()` 退）：
##    少退订不会让任何断言变红，但会在"重复 start/stop"的验收里留下**幽灵订阅**（回调翻倍 ⇒ 静默双花）。
func start() -> void:
	if _world == null:
		push_warning("AgentManager.start(): world 未注入，不订阅")
		return
	if _started:
		return
	if not _world.tick_advanced.is_connected(_on_tick_advanced):
		_world.tick_advanced.connect(_on_tick_advanced)
	# 🔴 第 5 步：玩家输入（T1 链根）。与上一行同对象、同风格，便于审阅者一眼看全 M3 的世界订阅。
	if not _world.player_input_received.is_connected(_on_player_input_received):
		_world.player_input_received.connect(_on_player_input_received)
	# 🔴 第 6 步：居民对居民（T8 链）—— 事件落成后喂给听众，走"喂事件"路线（契约 §8.4）。
	if not _world.event_committed.is_connected(_on_event_committed):
		_world.event_committed.connect(_on_event_committed)
	# 🔴 W-C94（P8-S3b）：新人请求的回包（`attach_llm()` 可能早于 `start()` 调，两处都要接）
	_connect_arrival_signals()
	_started = true


## 退订（验收 / 调试用）。🔴 与 `start()` **逐条对称** —— 漏一条 = 幽灵订阅。
func stop() -> void:
	if _world != null and _world.tick_advanced.is_connected(_on_tick_advanced):
		_world.tick_advanced.disconnect(_on_tick_advanced)
	if _world != null and _world.player_input_received.is_connected(_on_player_input_received):
		_world.player_input_received.disconnect(_on_player_input_received)
	if _world != null and _world.event_committed.is_connected(_on_event_committed):
		_world.event_committed.disconnect(_on_event_committed)
	if _llm != null:
		if _llm.request_completed.is_connected(_on_arrive_llm_completed):
			_llm.request_completed.disconnect(_on_arrive_llm_completed)
		if _llm.request_failed.is_connected(_on_arrive_llm_failed):
			_llm.request_failed.disconnect(_on_arrive_llm_failed)
	_started = false


# ============================================================
# 依赖注入
# ============================================================

## 🔴 注入 LLM 通道（第 4 步）。
## 传 null = 解开关联（所有 agent 回到零调用）。**不静默** —— 打 INFO 便于确认。
func attach_llm(llm: ILlm) -> void:
	_llm = llm
	for id in _order:
		var a: ResidentAgent = _agents.get(id)
		if a == null:
			continue
		if llm == null:
			a.detach_llm()
		else:
			a.attach_llm(llm)
	# 🔴 W-C94：新人请求的回包也要认领（见 `_on_arrive_llm_completed`）。
	_connect_arrival_signals()


## 🔴 W-C94：把「新人请求」的两条回包接到本类上。**幂等**（重复调不会重复连接）。
##
## ⚠️ 与 `ResidentAgent` 各自接各自的信号 —— `ILlm` 是**全局广播**，
##    两边都按 `request_id` 认领，互不干扰（居民侧只认自己 `_pending` 里的 id）。
func _connect_arrival_signals() -> void:
	if _llm == null:
		return
	if not _llm.request_completed.is_connected(_on_arrive_llm_completed):
		_llm.request_completed.connect(_on_arrive_llm_completed)
	if not _llm.request_failed.is_connected(_on_arrive_llm_failed):
		_llm.request_failed.connect(_on_arrive_llm_failed)


## 注入共享成本闸门。**必须在 `build()` 之前调**才生效；
## 之后调也支持（会补挂到已建的 agent 上）。
func attach_cost_guard(guard: DecisionCostGuard) -> void:
	_guard = guard
	for id in _order:
		var a: ResidentAgent = _agents.get(id)
		if a != null:
			a.attach_cost_guard(guard)


# ============================================================
# tick 调度
# ============================================================

## 🔴 `IWorld.tick_advanced(tick, day, game_seconds)` 的槽。
##
## **必须立即返回** —— 逐个调 `on_tick`，它们都是非阻塞的（LLM 走异步）。
## 顺序按 `_order`（稳定），便于复现。
func _on_tick_advanced(tick: int, day: int, game_seconds: int) -> void:
	_sync_roster()   # 🔴 W-C93：有人搬来（GameState 已加）⇒ 本类补 agent
	ticks_seen += 1
	# 🔴 W-C83：跨天分发（每个新的一天只调一次 on_new_day）。
	#    ⚠️ 首次见到 day 只登记、不触发 —— 否则开局那次"跨天"会让全体居民的
	#       灵魂状态白漂一次、记忆白老一天（假信号）。
	if _last_day < 0:
		_last_day = day
	elif day != _last_day:
		_last_day = day
		for id_d in _order:
			var a_d: ResidentAgent = _agents.get(id_d)
			if a_d != null:
				a_d.on_new_day(day)
	for id in _order:
		var a: ResidentAgent = _agents.get(id)
		if a != null:
			a.on_tick(tick)
	# 🔴 W-C94（P8-S3b）：**只在换日时**判断要不要来人（每 tick 判会让"没在飞"的窗口反复开闸）。
	#    ⚠️ 首次见到 day 也判一次 —— 存档读档可能落在第 5 天，那时同样该有人来；
	#       闸门（人口史 / 在飞 / population_auto）在 `_maybe_request_arrival()` 里。
	if _last_seen_day != day:
		_last_seen_day = day
		_maybe_request_arrival(day)
	# 🔴 W-C17：第 20 日到达 ⇒ 聚合「小镇故事」并提交（本进程一次；见 `_maybe_emit_story`）。
	_maybe_emit_story(tick, day, game_seconds)


# ============================================================
# W-C94（P8-S3b）· 新人：LLM 生成一次 → 缓存复用
# ============================================================
#
# 架构红线（这是本段存在的理由）：
#   **M2（GameState）不许知道 LLM** ⇒ "造人"必须在 M3。
#   顺序（每一步都可能失败，失败就往下一步降）：
#     ① 已有人搬来（人口史里有 arrive）或在飞 ⇒ 什么都不做
#     ② 缓存里有合格的人 ⇒ **直接** `add_resident`（零 token）
#     ③ 没有 ⇒ 发一次 `call_type="newcomer"` 请求
#     ④ 回包失败 / 不合法 ⇒ 降级回 `config/newcomer_pool.json`（保证"总会有人来"）
#
# 🔴 为什么 `_llm == null` 时**直接返回**（不发请求也不降级）：
#    没有认知层就没有"生成"，此时加人等于让 M3 凭空造人；
#    且绝大多数离线验收（不接 LLM）会跨天 tick —— 若那时也降级加人，
#    会凭空改变这些用例的居民数（= 旧判据莫名变红）。


## 换日时的到来闸门。见上方分段注释的 ①~④。
func _maybe_request_arrival(day: int) -> void:
	if _world == null:
		return
	# 🔴 闸门：人口自动开关（读 config，**不写死 true**）
	var cfg := WorldConfigLoader.load_world_config()
	if not bool(cfg.get("population_auto", true)):
		return
	# 🔴 闸门：第几位天才开始有人来 —— **用 M2 的常量**，不在这里手抄一个 3
	if day < GameState.POPULATION_FIRST_ARRIVAL_DAY:
		return
	# 🔴 闸门：本局已经有人来过（每局最多 1 位；S3 的保守口径，S4 再谈节奏）
	if _has_arrival_recorded():
		return
	# 🔴 闸门：有请求在飞 ⇒ 不重复发（否则每换一天烧一次 token）
	if _arrive_pending:
		return

	# ② 缓存优先：生成过就直接复用（**这才是"只生成一次"的落点**）
	for cached in NewcomerFactory.load_cache():
		if not (cached is Dictionary):
			continue
		var raw_c: Dictionary = cached
		if NewcomerFactory.valid(raw_c):
			_arrive_with(NewcomerFactory.from_llm_raw(raw_c), "复用缓存")
			return

	# ③ 没缓存才发请求。没有 LLM 就到此为止（见上方说明）
	if _llm == null:
		return
	var pack := _build_newcomer_pack()
	var rid := _llm.request(pack, DecisionSchema.newcomer(), {
		"agent_id": NEWCOMER_AGENT_ID,
		"call_type": "newcomer",
		"tick": _world.get_tick(),
		"day": day,
	})
	# 🔴 rid <= 0 = 拒发（provider 未就绪 / quota / budget），**不会有 request_failed 回调**
	#    ⇒ 必须就地降级，不能等回调（与 `ResidentAgent` 同口径）
	if rid <= 0:
		push_warning("AgentManager: 新人请求被拒发（rid=0）⇒ 降级到候选池")
		_arrive_from_pool()
		return
	_arrive_pending = true
	_arrive_req_id = rid


## 人口史里有没有"到来"记录（本局是否已经加过人）。
func _has_arrival_recorded() -> bool:
	for rec in _world.get_population_log():
		if str((rec as Dictionary).get("kind", "")) == "arrive":
			return true
	return false


## 组装 `newcomer.tmpl` 的 PromptPack（变量只有 `resident_list` 一个）。
func _build_newcomer_pack() -> Dictionary:
	var resident_list := ""
	for id_v in _world.get_all_resident_ids():
		var rid := str(id_v)
		var r := _world.get_resident(rid)
		if resident_list != "":
			resident_list += "、"
		resident_list += "%s(%s)" % [rid, str(r.get("name", ""))]
	var vars := {"resident_list": resident_list}
	var blocks: Array = []
	for b in PromptBuilder.load_blocks(NEWCOMER_TEMPLATE_PATH):
		var bd: Dictionary = b
		blocks.append({
			"label": str(bd["label"]),
			"text": PromptBuilder.fill(str(bd["text"]), vars),
			"trim_priority": int(bd["trim_priority"]),
		})
	return {
		"agent_id": NEWCOMER_AGENT_ID,
		"call_type": "newcomer",
		"blocks": blocks,
		# 🔴 契约 §4.2：history 最后一条必须 role="user"
		"history": [{"role": "user", "content": "请造一个即将搬进青云镇的人。只输出 JSON。"}],
		"temperature": 0.9,
		"max_output_tokens": 400,
		"schema_name": "agent_newcomer",
	}


## 真正把人加进世界（唯一落点）。`source` 只用于告警措辞（区分 缓存 / LLM / 降级）。
func _arrive_with(def: Dictionary, source: String) -> String:
	var persona := WorldConfigLoader.as_dict(def.get("personality", {}))
	if not NewcomerFactory.valid({
			"name": str(def.get("name", "")),
			"traits": persona.get("traits", []),
			"lines": str(persona.get("lines", "")),
	}):
		push_warning("AgentManager._arrive_with: def 不合法（来源=%s），跳过" % source)
		return ""
	var nid := _world.add_resident(def)
	if nid.is_empty():
		push_warning("AgentManager._arrive_with: 世界拒绝加人（来源=%s）" % source)
	else:
		push_warning("AgentManager: 新居民「%s」已搬来（id=%s，来源=%s）"
				% [str(def.get("name", "")), nid, source])
	return nid


## 降级路径：从 `config/newcomer_pool.json` 取**第一位**候选（保证"总会有人来"）。
func _arrive_from_pool() -> void:
	var pool := WorldConfigLoader.load_config(NewcomerFactory.POOL_PATH)
	var cands := WorldConfigLoader.as_array(pool.get("candidates", []))
	if cands.is_empty():
		push_warning("AgentManager: 候选池为空，本次没人搬来（LLM 与池子都不可用）")
		return
	var pick: Dictionary = WorldConfigLoader.as_dict(cands[0])
	if pick.is_empty():
		return
	_arrive_with(pick.duplicate(true), "降级池子")


## 🔴 新人请求成功回调（`ILlm.request_completed` 是**全局广播**，靠 request_id 认领）。
func _on_arrive_llm_completed(request_id: int, result: Dictionary) -> void:
	if _arrive_req_id < 0 or request_id != _arrive_req_id:
		return
	_arrive_req_id = -1
	_arrive_pending = false
	var data: Variant = result.get("data", {})
	var raw: Dictionary = {}
	if data is Dictionary:
		raw = data
	if bool(result.get("ok", false)) and NewcomerFactory.valid(raw):
		NewcomerFactory.append_cache(raw)   # 生成一次 ⇒ 入池复用
		if _arrive_with(NewcomerFactory.from_llm_raw(raw), "LLM") != "":
			return
		push_warning("AgentManager: LLM 生成的人加不进世界 ⇒ 降级到候选池")
		_arrive_from_pool()
		return
	push_warning("AgentManager: 新人回包不可用（ok=%s / 不合法）⇒ 降级到候选池"
			% str(result.get("ok", false)))
	_arrive_from_pool()


## 🔴 新人请求失败回调（含 quota / provider_unavailable 等"压根没发出去"的情形）。
func _on_arrive_llm_failed(request_id: int, reason: String, _attempts: int) -> void:
	if _arrive_req_id < 0 or request_id != _arrive_req_id:
		return
	_arrive_req_id = -1
	_arrive_pending = false
	push_warning("AgentManager: 新人请求失败（reason=%s）⇒ 降级到候选池" % reason)
	_arrive_from_pool()


# ============================================================
# W-C17 · 第 20 日「小镇故事」
# ============================================================

## 到第 20 日就聚合一次「小镇故事」，作为 `event_type="story"` 的事件提交。
##
## 🔴 **本进程只发一次**（`_story_emitted` 哨兵）—— 否则本槽**每 tick** 都会重发，
##    日志被 story 刷爆、M4 面板每 tick 弹一次。
## 🔴 提交走 `IWorld.commit_event()`（`W-C17` 新增）⇒ M2 落成 → `EventBus.event_committed` → M4 面板。
## 🔴 **零 LLM**：V1 用**本地拼接**（各居民的 `reflection` 记忆按天串起来），不额外调模型。
##
## 🔴🔴 2026-10-09（W-C67 第二部分）：**判据从「有反思」改成「反思到齐」**。
##    真机实测抓到的 bug：T6 的 10 个请求都在 tick 960（22:00）发出，但**异步返回有先后**
##    （`_pending` 占用会顺延，实测 8 人 960、2 人 966/978）⇒ 原判据「第一条反思回来就发」
##    会在 tick 966 就把故事发掉 ⇒ **故事只含 1 个人**（真实跑出 93 字 vs 应该 ~1000 字）。
##    ⇒ 现判据：**`_order` 里每个居民都有「当日」反思** 才发。
##    ⚠️ **兜底**：若到第 `STORY_DAY + 1` 日（或超 `STORY_GRACE_TICKS`）仍未到齐
##    （有居民永远产不出，如一直撞成本闸门）⇒ **用现有内容发**，不永久卡住。
##    🔴 **兜底窗口的起算点 = 「当日 T6 到点那一刻」**（`at_game_seconds`，从 config 读），
##    **不是**「进入 STORY_DAY 的第一 tick」—— 真机实测踩过后者：`STORY_DAY=1` 时
##    tick 1 就锚定 ⇒ 到 22:00（tick 960）时早已"超时 959 tick" ⇒ 反思一条没回来就发了。
func _maybe_emit_story(tick: int, day: int, game_seconds: int) -> void:
	if _story_emitted or day < STORY_DAY or _world == null:
		return
	# 🔴 锚点 = **当日过了 T6 到点时刻**（`at_game_seconds`）的第一个 tick。
	#    （`day` 只保证"到了 STORY_DAY 这天"，反思要等当天 22:00 的 T6 才产生。）
	var due_sec := int(TriggerJudge._rule_cfg(_rules, "T6_daily_summary").get("at_game_seconds", 79200))
	if game_seconds < due_sec:
		return
	if _story_anchor_tick < 0:
		_story_anchor_tick = tick
	var ready := _reflection_count_for_day(STORY_DAY)
	var total := _order.size()
	# 🔴 到齐 或 已过兜底期限 ⇒ 发；否则等下个 tick（反思还在路上）
	var overdue := day > STORY_DAY or (tick - _story_anchor_tick) > STORY_GRACE_TICKS
	if ready < total and not overdue:
		return
	var text := build_story_text()
	if text.is_empty():
		push_warning("AgentManager: 第 %d 日故事为空（无 reflection 记忆），本次不提交（下个 tick 可再试）" % day)
		return
	if ready < total:
		push_warning("AgentManager: 第 %d 日故事在反思到齐前超时发出（%d/%d 人已产出）"
			% [day, ready, total])
	# 🔴 哨兵**只能在"确定要发"之后**才置位 —— 否则"第 20 日故事为空"那一次会把哨兵吃掉，
	#    之后即使居民产出了 reflection 也**永远发不出去**。
	#    （`㉞c` → `㉞g` 这个断言序列实测抓到过这个 bug，别再把顺序调回去。）
	_story_emitted = true
	var ev := ContractTypes.empty_event_record()   # 🔴 无参数
	ev["tick"] = tick
	ev["day"] = day
	ev["game_seconds"] = game_seconds
	ev["game_time"] = ContractTypes.game_seconds_to_time_string(game_seconds)
	ev["event_type"] = "story"
	ev["actor"] = "system"
	ev["actor_name"] = "system"
	ev["trigger"] = ""       # A1 定：§2.3 trigger 表未列 story 专用值 ⇒ "" 落 ROOT_SYSTEM
	ev["caused_by"] = ""
	ev["content"] = text
	ev["extra"] = {"importance": 10}
	var eid := _world.commit_event(ev)
	if eid.is_empty():
		push_warning("AgentManager: 故事事件被 M2 拒绝（未过 validate_event_record）")
	else:
		push_warning("AgentManager: 第 %d 日「小镇故事」已提交（event_id=%s，%d 字）"
			% [day, eid, text.length()])


## 🔴 `W-C17` **判据辅助**：统计「已有第 `target_day` 天反思」的居民数。
## 用途 = `_maybe_emit_story` 的"到齐"判据（**不是** `build_story_text().is_empty()`——
## 那个只看"有没有"，抓不到"只回来一个人"）。
func _reflection_count_for_day(target_day: int) -> int:
	var n := 0
	for id in _order:
		var a: ResidentAgent = _agents.get(id)
		if a == null:
			continue
		for e in a.get_reflections():
			if int((e as Dictionary).get("day", 0)) == target_day:
				n += 1
				break
	return n


## 🔴 `W-C17`：把全部居民的 `reflection` 记忆按天拼成一篇《小镇故事》（**纯本地，不调 LLM**）。
## 结构：标题 + 逐天（第 1 天 / 第 2 天 …），每天列各人那条 reflection 的 content。
## 返回空串 = 一条 reflection 都没有（此时**不该**提交事件）。
func build_story_text() -> String:
	var by_day: Dictionary = {}      # day:int -> Array[String]
	for id in _order:
		var a: ResidentAgent = _agents.get(id)
		if a == null:
			continue
		for e in a.get_reflections():
			var d := int((e as Dictionary).get("day", 0))
			if not by_day.has(d):
				by_day[d] = []
			(by_day[d] as Array).append(str((e as Dictionary).get("content", "")))
	if by_day.is_empty():
		return ""
	var days: Array = by_day.keys()
	days.sort()
	var lines: Array = ["第 %d 天，青云镇的故事：" % STORY_DAY]
	for d in days:
		lines.append("")
		lines.append("· 第 %d 天" % int(d))
		for c in (by_day[d] as Array):
			lines.append("  " + str(c))
	return "\n".join(lines)


## 🔴 `IWorld.player_input_received(payload)` 的槽（第 5 步 · T1 链根）。
##
## **必须立即返回** —— 只做路由与转发；真正的 LLM 请求由 agent 异步发起（不阻塞）。
##
## 🔴 为什么走**显式调用**而不靠 `TriggerJudge.judge_t1` 命中：
##    ① `on_tick` 末尾会清空 `_events_this_tick`，而玩家输入是**异步**的、tick 是**同步**的
##       ⇒ 靠事件喂入必然"等 1~N 个 tick"，世界速度 0 时**永不回应**；
##    ② 契约（`IWorld.gd:198-199` / `IAgent.gd:64`）写的就是「**M3 订阅后自行调用**」。
##    ⚠️ 后果：生产路径 `judge_t1` **永不命中**，这是**有意为之**（详见 `push_event()` 的标注）。
##
## 🔴 判据：**只有"路由失败"才告警；"LLM 决定不回应"绝不告警** ——
##    玩家可能被无视（敷衍 / 装没听见 / 走开）是**玩法**（`MANUAL.md 1.2`），不是故障。
func _on_player_input_received(payload: Dictionary) -> void:
	var p: Dictionary = payload if payload is Dictionary else {}
	var kind := str(p.get("type", ""))
	if kind != "dialogue":
		# 契约 v1 只有 "dialogue"（接口定义 §6.1）—— 别静默，未来加类型时这里会提示
		push_warning("AgentManager: 未知的 player_input type「%s」，已忽略" % kind)
		return
	var target := str(p.get("target_agent_id", ""))
	var text := str(p.get("text", ""))
	# 🔴 2026-10-03（M0 · caused_by 生产路径）：把玩家事件的 id 转交下去。
	#    居民"因听到玩家的话"而生的回应，`caused_by` 要指向它（日志schema §3.1）。
	#    缺省 ""：兼容"payload 里没有该字段"的旧调用方（行为与从前一致）。
	var source_event_id := str(p.get("event_id", ""))
	if target == "" or text == "":
		push_warning("AgentManager: player_input 缺 target_agent_id/text，已忽略")
		return
	var a: ResidentAgent = _agents.get(target)
	if a == null:
		# 🔴 不崩、不静默：M2 已挡一次（GameState.gd:636），这里是**防御性二次校验**。
		#    注意 `_agents.get()` 可能返回 null —— 先判空再调，否则对 null 调方法会崩。
		push_warning("AgentManager: player_input 指向未知居民「%s」，已忽略" % target)
		return
	a.receive_player_dialogue(text, source_event_id)


## 🔴 `IWorld.event_committed(event)` 的槽（第 6 步 · 居民对居民）。
##
## 职责：把「A 对 B 说的话」转成「B 感知到一条 dialogue 事件」⇒ 下一 tick `judge_t8` 命中。
##
## 🔴 **不直接调 `receive_dialogue()`**（契约 §8.4 的裁决）——
##    走"喂事件"路线，`caused_by` 的来源就是**唯一的** `judge_t8().context.event_id`，
##    不需要在 M3 里再造第二处"把 id 传下去"的逻辑（**第二处传递 = 第二个会漂移的点**）。
##
## **必须立即返回**（非阻塞；真正的 LLM 请求由 agent 在下一 tick 异步发起）。
## 🔴 W-C82：送礼事件 ⇒ **只喂收礼人**。他记住了"这个人送过我东西"，
##   之后对话里 LLM 自己决定要不要因此更客气（亲密度数值不由系统发明）。
func _feed_gift_target(ev: Dictionary) -> void:
	var target := str(ev.get("target", ""))
	if target == "":
		return
	var listener: ResidentAgent = _agents.get(target)
	if listener != null:
		listener.push_event(ev.duplicate(true))


## 🔴 W-C81（P7 切片①）：农事目击者 = **目标地点（自留地）同地点** 或 **其邻接地点**的居民。
##    · "邻接" 用 `IWorld.find_path()` 判定（路径长度 == 2 ⇒ 直连）—— 不猜坐标、不加硬编码白名单；
##    · 为什么含邻接：自留地是**死角**，Nobody 常驻；它的邻接是**卫生所/广场**，
##      广场是全镇社交枢纽 ⇒ 收获消息能被人带出去（P7 的"可玩差异"就靠这个）。
##    · 只喂事件、不动关系：关系演化留给"馈赠/帮忙"切片（切小口，便于归因）。
## 🔴 W-C92（P8-S2）：人口变动 ⇒ **全镇广播**。
##
## 与 farm（同地点 ∪ 邻接）不同：谁搬来、谁走了是**公认事实**，不该只看邻居。
## 离开/死亡的那位**不收自己这条**（否则"我走了"会写进他自己的记忆，读档后成了幽灵）。
func _feed_population_witnesses(ev: Dictionary) -> void:
	var gone := str(ev.get("target", ""))
	for id_v in _agents.keys():
		var id := str(id_v)
		if id == gone:
			continue
		var a: ResidentAgent = _agents[id]
		if a != null:
			a.push_event(ev)


func _feed_farm_witnesses(ev: Dictionary) -> void:
	if _world == null:
		return
	var place := str(ev.get("target", ""))
	if place == "":
		return
	for oid_v in _world.get_all_resident_ids():
		var oid := str(oid_v)
		var listener: ResidentAgent = _agents.get(oid)
		if listener == null:
			continue
		var r := _world.get_resident(oid)
		var loc := str((r.get("state", {}) as Dictionary).get("location", ""))
		if loc == "":
			continue
		var near := loc == place
		if not near:
			var path := _world.find_path(loc, place)
			near = path.size() == 2  # [loc, place] ⇒ 直连
		if near:
			listener.push_event(ev.duplicate(true))


func _on_event_committed(event: Dictionary) -> void:
	var ev: Dictionary = event if event is Dictionary else {}

	# ============================================================
	# 🔴 W-C13（2026-10-05）：**冲突事件必须先分派** —— 它原本被守卫 ① 直接丢弃
	# ============================================================
	# 病因（实读 + 全库 grep 实证）：本函数原守卫是「**只处理对话**」：
	#     if str(ev.get("event_type","")) != "dialogue": return
	# 而 `_events_this_tick` 的**唯一**填充入口是 `push_event()`，其调用方全库只有两处
	# （:256 本函数的对话路、:305 `_feed_overhearers`）⇒ **conflict 事件永远进不了感知流**
	# ⇒ `judge_t3` 的 `events` 里**从来没有 conflict** ⇒ **T3 结构性不可触发**。
	# 🔴 注意这不是"阈值卡太紧"——把 `min_importance` 降到 0 也不会触发（上游为空）。
	# 契约依据：`docs/契约/日志schema.md:151` 的 T3 行 = 「社交冲突信号触发」；
	#          `event_type == "conflict"` ⟺ `action ∈ CONFLICT_ACTIONS`（`IntentExecutor._derive_event_type`）。
	var et := str(ev.get("event_type", ""))
	if et == "conflict":
		_feed_conflict_witnesses(ev)
		return
	# 🔴 W-C81（P7 切片①）：**农事事件**同样要先分派 —— 它和 conflict 一样不是对话，
	#    落进下面的「只处理对话」守卫就会被**静默丢弃**（W-C13 同族第 4 次）。
	if et == "farm":
		_feed_farm_witnesses(ev)
		return
	# 🔴 W-C92（P8-S2）：人口变动 —— **全镇广播**（谁走谁来看得见，不是私事）。
	if et == "population":
		_feed_population_witnesses(ev)
		return

	# 🔴 W-C82（P7 切片②）：送礼 —— **只喂收礼人**（私下的事，旁观者不该知道）。
	if et == "gift":
		_feed_gift_target(ev)
		return

	# 守卫 ①：其余只处理对话
	if et != "dialogue":
		return
	var actor := str(ev.get("actor", ""))
	var target := str(ev.get("target", ""))
	# 守卫 ②：说话者/听众都必须有，且不能自己对自己说
	# 🔴 actor == "player" 走 T1 链（`_on_player_input_received` 显式路由），**不走本路径**
	#    （否则玩家的话会被同时喂进感知流 ⇒ 两个来源）。
	if actor == "" or target == "" or actor == target:
		return
	if actor == ContractTypes.PLAYER_ID:
		return
	# 守卫 ③：target 必须是我们管的居民
	var listener: ResidentAgent = _agents.get(target)
	if listener == null:
		return

	# per-pair 冷却（第 1 层防自激 —— 键是"对"，不是"人"）
	var now_abs := _cur_abs_of_world()
	var key := "%s>%s" % [actor, target]
	var last := int(_pair_last_feed.get(key, -1))
	if last >= 0 and (now_abs - last) < PAIR_COOLDOWN_GAME_SEC:
		return
	_pair_last_feed[key] = now_abs

	# 喂给听众的感知流 ⇒ 下一 tick judge_t8 命中 ⇒ context.event_id 带出 caused_by
	listener.push_event(ev)

	# 🔴 2026-10-04（T9 · L2 跨第三方）：**再把同一条 ev 喂给在场的第三人**。
	#    ⇒ 下一 tick `judge_t9` 命中 ⇒ C 的反应 `caused_by` = **这条 dialogue 的 id**
	#    ⇒ 因果链从「A↔B 两人来回」跨到第三人（契约 `日志schema.md §3.1` 的 T9 行）。
	#    🔴 顺序无所谓（两条路互不影响），但**必须在 T8 的冷却判定之后** ——
	#       否则旁听被 T8 的冷却拦住（两者键不同，这里只是为了可读性把主路径放前面）。
	_feed_overhearers(ev, actor, target, now_abs)


## 把 `ev` 再喂给「与说话者同在场的**其他人**」⇒ 下一 tick `judge_t9` 命中（旁听反应）。
##
## 🔴 **在场口径 = `IWorld.get_nearby_agents(actor, R)`**（按 `position` 欧氏距离），
##    `R` 取 config 的 `overhear_radius_tiles`（**必须与 T5 的 `max_distance_tiles` 同值**，
##    否则出现两套"在场"定义）。
##    ⚠️ **不许用 `get_agent_view()`** —— 它无条件返回**全体居民**且**不含位置**（M2 会诊指出，已实读确认）。
##
## 🔴 **独立冷却键**（含 `@overhear`）：不许与 T8 的 `"A>B"` 共用，理由见 `_overhear_last_feed` 的注释。
##
## 🔴 概率从 config 的 `overhear_probability` 读（**不在代码里写死**）。
##    ⚠️ 该项目前为 **1.0** ⇒ `randf()` 分支**永不执行** ⇒ 行为**完全确定**、可复现。
##       将来若调低，需要给 `AgentManager` 接一个可播种的 RNG（本步不做，写在这里备忘）。
func _feed_overhearers(ev: Dictionary, actor: String, target: String, now_abs: int) -> void:
	if _world == null:
		return
	var cfg := TriggerJudge._rule_cfg(_rules, "T9_overheard")
	if not TriggerJudge._enabled(cfg, _rules, "T9_overheard"):
		return
	var prob := float(cfg.get("overhear_probability", 1.0))
	if prob <= 0.0:
		return
	var radius := int(cfg.get("overhear_radius_tiles", 2))
	for other in _world.get_nearby_agents(actor, radius):
		var oid := str(other)
		# 说话者本人不在 `get_nearby_agents` 的返回里；`target` 已经由主路径喂过 ⇒ 都不重复喂
		if oid == actor or oid == target:
			continue
		var listener: ResidentAgent = _agents.get(oid)
		if listener == null:
			continue
		if prob < 1.0 and randf() > prob:
			continue
		var key := "%s>%s@overhear" % [actor, oid]
		var last := int(_overhear_last_feed.get(key, -1))
		if last >= 0 and (now_abs - last) < PAIR_COOLDOWN_GAME_SEC:
			continue
		_overhear_last_feed[key] = now_abs
		var heard: Dictionary = ev.duplicate(true)
		heard[TriggerJudge.OVERHEARD_MARKER] = true
		listener.push_event(heard)


## 🔴 W-C13：把**冲突事件**喂给「与冲突方**同地点**」的其他人 ⇒ 下一 tick `judge_t3` 命中。
##
## 为什么需要它：`_events_this_tick` 的**唯一**填充入口是 `push_event()`，而它的调用方
## 全库只有两处（皆由 **dialogue** 事件驱动）⇒ 不加本函数则 `conflict` 事件**永不成流**，
## `judge_t3` 结构性不可触发（与阈值无关）。
##
## 🔴 **在场口径 = 同地点**（`state.location` 逐字相等），**不是** `get_nearby_agents` 的欧氏距离。
##    理由：`judge_t3` 的判据就是 `actor_locations[actor] == my_location`（同地点）。
##    若照 `_feed_overhearers` 那样用半径筛，会喂给"距离近但**不同地点**"的人 ——
##    他们拿到事件后仍会被 `judge_t3` 的地点判据拒掉 ⇒ **白喂**。
##    ⇒ **分发口径必须与判据口径一致**（这是本函数与 `_feed_overhearers` 的关键差别）。
##
## 🔴 `IWorld` **没有**"按地点查人"的 API（实读 `src/contract/IWorld.gd`：只有走欧氏距离的
##    `get_nearby_agents(agent_id, radius)`）⇒ 用 `get_all_resident_ids()` + `state.location` 自筛。
##
## 不加冷却：冲突事件本身稀疏（20 日实测 **11 条**），且 T3 侧有 `max_trigger_per_day` 配额收口。
func _feed_conflict_witnesses(ev: Dictionary) -> void:
	if _world == null:
		return
	var actor := str(ev.get("actor", ""))
	if actor == "":
		return
	# 冲突方所在地点 —— 读世界状态现取，**不从事件里猜**（EventRecord 不记 location）
	var a_loc := str((_world.get_resident(actor).get("state", {}) as Dictionary).get("location", ""))
	if a_loc == "":
		return
	for oid_v in _world.get_all_resident_ids():
		var oid := str(oid_v)
		# 冲突方本人不喂：`judge_t3` 要求 `actor != my_id`，喂了也必被拒。
		# ⚠️ `target`（被冲突指向的人）**照喂** —— 它正是最直接的目击者
		#    （与 dialogue 路把 target 当"收话人"、`_feed_overhearers` 把 target 排除的取舍不同）。
		if oid == actor:
			continue
		var listener: ResidentAgent = _agents.get(oid)
		if listener == null:
			continue
		var r := _world.get_resident(oid)
		if str((r.get("state", {}) as Dictionary).get("location", "")) != a_loc:
			continue
		listener.push_event(ev.duplicate(true))


## 🔴 累计游戏秒（跨日安全）。**API 已核实**（2026-10-03 M0 实读 `src/contract/IWorld.gd`）：
##    `IWorld` **没有** `get_time()` —— 时间是**两个独立方法** `get_day()`(`:32`) /
##    `get_game_seconds()`(`:39`)。
##    ⚠️ 反面教材：曾写成 `_world.get_time() if _world.has_method("get_time") else {}`
##       ⇒ `has_method` 兜底让它永不崩，但**永远返回 0** ⇒ 冷却恒生效 ⇒ T8 一次不触发，
##       **而所有断言不会红**（假绿温床）。⇒ 不用 `has_method` 掩盖不确定性。
func _cur_abs_of_world() -> int:
	if _world == null:
		return 0
	return TriggerJudge.abs_seconds(_world.get_day(), _world.get_game_seconds())


# ============================================================
# 查询（验收 / 观测 / 上层 HUD）
# ============================================================

func get_agent(agent_id: String) -> ResidentAgent:
	return _agents.get(agent_id)


func get_agent_ids() -> Array:
	return _order.duplicate()


func size() -> int:
	return _agents.size()


func get_all_ui_states() -> Array:
	var out: Array = []
	for id in _order:
		var a: ResidentAgent = _agents.get(id)
		if a != null:
			out.append(a.get_ui_state())
	return out


func is_started() -> bool:
	return _started


## 🔴 2026-10-03（第 6 步）：per-pair 冷却表的**只读快照**（深拷贝）。
## 用途：B-7 系列端到端断言验"冷却键有没有被登记 / 值对不对"。
## 📌 定位：验收 / 调试只读入口，**不参与生产逻辑**。
func pair_last_feed_for_test() -> Dictionary:
	return _pair_last_feed.duplicate(true)


## 🔴 2026-10-04（T9）：**旁听** per-pair 冷却表的只读快照（深拷贝）。
## 用途：断 E-10「T8 与 T9 的冷却互不挤占」（两张表必须各记各的键）。
## 📌 定位：验收 / 调试只读入口，**不参与生产逻辑**。
func overhear_last_feed_for_test() -> Dictionary:
	return _overhear_last_feed.duplicate(true)


## 🔴 2026-10-09（`W-C17` 阶段 3）：内部 `agent_id -> ResidentAgent` 的**只读入口**。
## 用途：验收要往 agent 的记忆流里**注入 reflection** —— 否则 `build_story_text()` 恒空，
##       「第 20 日恰发一次 story」这条判据**无法成立**（链从头就是空的）。
## 📌 定位：验收 / 调试只读入口，**不参与生产逻辑**（先例：`ResidentAgent.get_memory_for_test()`）。
func get_agents_for_test() -> Dictionary:
	return _agents


## 成本闸门快照（HUD / 验收读它）
func cost_snapshot() -> Dictionary:
	return _guard_ref().snapshot()


func _guard_ref() -> DecisionCostGuard:
	if _guard == null:
		_guard = DecisionCostGuard.new()
	return _guard
