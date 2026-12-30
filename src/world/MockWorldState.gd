## M2 · MockWorldState —— 世界状态层的 Mock
##
## 🔴 归属模块：M2（世界状态层）
## 🔴 这是**硬性交付物**，不是"有空再做"（docs/模块划分与并行开发.md 三条铁律之三）。
##    M4 表现层等着用它开工 —— 没有它，M4 只能干等 M2/M3 写完。
##
## 用途：给 M4 一个**能直接渲染的静态世界**，外加一点点会动的居民，
##       让画面层可以完全独立地开发、调试、验收，不依赖真实世界逻辑。
##
## 实现方式：extends IWorld，与真实世界**同一套接口**
##   → M4 对着 IWorld 写代码，把 GameState 换成 MockWorldState 就能跑，一行不用改。
##
## 与真实世界的区别（写在明处，别让人误以为这就是游戏逻辑）：
##   · 居民按固定路线来回走动，不做任何决策
##   · submit_intent 不校验、不改真实状态，只造一条事件并把信号发出去
##     （这样 M4 才能测试"居民说话 → 气泡弹出"这条链路）
##   · 数据优先读 config/，读不到就用内置的兜底快照 —— 保证零依赖可跑
##
## 用法（M4 侧）：
##     var mock := MockWorldState.new()
##     add_child(mock)                  # 或手动 mock.setup_from_config()
##     var snap: Dictionary = mock.get_world_snapshot()
##     mock.advance(10)                 # 推进 10 tick，居民会动
class_name MockWorldState
extends IWorld

var _investigation: RefCounted

func get_investigation() -> RefCounted:
	if _investigation == null:
		_investigation = preload("res://src/world/FerryCase.gd").new()
	return _investigation


const DEFAULT_GRANULARITY := 60
const DEFAULT_START_SEC := 21600
const DEFAULT_REALITY_SEC_PER_DAY := 300.0
const WALK_SPEED_CELLS_PER_TICK := 2          # 纯演示用，不是真实移动模型


# ---- 内置兜底数据（config 读不到时用，保证零依赖可跑）----
const FALLBACK_PLACES := [
	{"id": "plaza", "name": "青云广场", "rect": [160, 120, 80, 60], "tags": ["public", "social"]},
	{"id": "cafe", "name": "阿May咖啡馆", "rect": [280, 110, 40, 40], "tags": ["food", "social"]},
	{"id": "home_01", "name": "王大爷家", "rect": [60, 250, 30, 30], "tags": ["private"]},
]
const FALLBACK_EDGES := [
	{"from": "home_01", "to": "plaza", "weight": 1},
	{"from": "plaza", "to": "cafe", "weight": 1},
]
const FALLBACK_RESIDENTS := [
	{"id": "res_01", "name": "王大爷", "place": "plaza", "activity": "下棋", "mood": "平静"},
	{"id": "res_02", "name": "李婶", "place": "cafe", "activity": "看店", "mood": "精神"},
]

var demo_motion: bool = true                  # 关掉后 advance() 只推进时间，居民不动

var _graph: PlaceGraph = null
var _places: Array = []                        # Place（规范化的最小结构）
var _residents: Array = []                     # 演示用居民数组
var _dialogue_active: Dictionary = {}

var _tick: int = 0
var _speed: int = 1
var _offline: bool = false
var _granularity: int = DEFAULT_GRANULARITY
var _start_sec: int = DEFAULT_START_SEC
var _reality_sec_per_day: float = DEFAULT_REALITY_SEC_PER_DAY
var _daily_seed: Dictionary = {"id": "seed_rain", "category": "weather", "desc": "今天下了一整天暴雨，路面全是积水。"}

var _event_seq: int = 0

## P1「乙」玩家位置（世界像素）。🔴 M0 补（契约 `IWorld.get/set_player_position` 的实现方对齐）——
##   见 `docs/流程/裁决/M0-裁决-P1第1步.md`：契约给了"温和默认"（`return []`）⇒ 实现方**不覆盖也编译通过**
##   ⇒ 会**静默降级**（玩家在 mock 环境永远画不出来，而 M4 的整套验收跑在 mock 上）。
var _player_position: Array = []
## 🔴 W-C29：一格多少像素（`config/world_config.json` 的 `map.tile_size`）。
##    🔴 **与 `GameState._tile_px` 同源**（都从 config 读）—— 玩家位置是**像素**、
##    居民 `state.position` 是**格** ⇒ 算 `distance_tiles` 前必须用它换算，否则 mock 与真机距离会漂。
##    ⚠️ **不许写死 16**（本类的**唯一读取点 = `setup_from_config()`**，别在别处再读一次）。
var _tile_px: int = 16
var _built: bool = false


func _ready() -> void:
	if not _built:
		setup_from_config()


# ============================================================
# 装载
# ============================================================

## 优先读真实配置；任何一步失败就退回内置兜底快照。
## 返回 true 表示用的是真实配置。
func setup_from_config() -> bool:
	var used_config := true

	var wcfg := WorldConfigLoader.load_config(WorldConfigLoader.WORLD_CONFIG_PATH)
	if wcfg.is_empty():
		used_config = false
	_granularity = WorldConfigLoader.as_int(wcfg.get("tick_granularity_sec", DEFAULT_GRANULARITY), DEFAULT_GRANULARITY)
	_granularity = ContractTypes.clamp_tick_granularity(_granularity)
	_start_sec = WorldConfigLoader.as_int(wcfg.get("start_game_seconds", DEFAULT_START_SEC), DEFAULT_START_SEC)
	_reality_sec_per_day = WorldConfigLoader.as_float(
		wcfg.get("reality_seconds_per_game_day", DEFAULT_REALITY_SEC_PER_DAY), DEFAULT_REALITY_SEC_PER_DAY)
	_speed = WorldConfigLoader.as_int(wcfg.get("default_speed", 1), 1)
	# 🔴 W-C29：一格多少像素（玩家像素→格换算用）。与 `GameState.build_world()` **同源**：
	#    同一份 `world_config.json` 的 `map.tile_size`。
	_tile_px = WorldConfigLoader.as_int(
		WorldConfigLoader.as_dict(wcfg.get("map", {})).get("tile_size", 16), 16)

	var pcfg := WorldConfigLoader.load_config(WorldConfigLoader.PLACES_CONFIG_PATH)
	_graph = PlaceGraph.new()
	if pcfg.is_empty():
		used_config = false
		pcfg = {"places": FALLBACK_PLACES, "edges": FALLBACK_EDGES}
	_graph.load_from(pcfg)

	_places = []
	for pid in _graph.all_place_ids():
		_places.append(_graph.get_place(str(pid)))

	var acfg := WorldConfigLoader.load_config(WorldConfigLoader.AGENTS_CONFIG_PATH)
	_residents = []
	if acfg.is_empty():
		used_config = false
		for r in FALLBACK_RESIDENTS:
			_residents.append(_make_resident(str(r["id"]), str(r["name"]), str(r["place"]), str(r["activity"]), str(r["mood"])))
	else:
		for raw in WorldConfigLoader.as_array(acfg.get("agents", [])):
			if not (raw is Dictionary):
				continue
			var a: Dictionary = raw
			var id := WorldConfigLoader.as_string(a.get("id", ""), "")
			if id == "":
				continue
			var st := WorldConfigLoader.as_dict(a.get("initial_state", {}))
			var loc := WorldConfigLoader.as_string(st.get("location", ""), "")
			if not _graph.has_place(loc):
				loc = str(_graph.all_place_ids()[0]) if _graph.place_count() > 0 else ""
			_residents.append(_make_resident(
				id,
				WorldConfigLoader.as_string(a.get("name", id), id),
				loc,
				WorldConfigLoader.as_string(st.get("current_activity", ""), ""),
				WorldConfigLoader.as_string(st.get("mood", "平静"), "平静")))

	_built = true
	return used_config


func _make_resident(id: String, name: String, place: String, activity: String, mood: String) -> Dictionary:
	var pos := _graph.center_of(place) if _graph.has_place(place) else Vector2i.ZERO
	return {
		"id": id,
		"name": name,
		"state": {
			"hunger": 40,
			"energy": 70,
			"mood": mood,
			"location": place,
			# 🔴 W-C48① 加进契约 `数据结构.md §2` 的字段：`""` = 不在移动中。
			#    mock 的居民**恒静止**（它的"走动"走 `_demo_step()`，与真机的
			#    `IntentExecutor` 是两套东西）⇒ 这里恒 `""`，只为**形状对齐**契约。
			"moving_to": "",
			"position": [pos.x, pos.y],
			"current_activity": activity,
			"busy_until_tick": 0,
		},
		"runtime": {"conversation_partner": "", "last_intent": ""},
		"demo_route_index": 0,
		"demo_target": "",
	}


func _ensure_ready() -> void:
	if not _built:
		setup_from_config()


# ============================================================
# 推进（Mock 专用，不在 IWorld 契约里）
# ============================================================

## 推进 n 个 tick，并按需让演示居民走两步。每个 tick 都会发 tick_advanced。
func advance(n: int) -> void:
	_ensure_ready()
	var steps := maxi(n, 0)
	for _i in range(steps):
		_tick += 1
		if demo_motion:
			for r in _residents:
				_demo_step(r)
		tick_advanced.emit(_tick, get_day(), get_game_seconds())


func _demo_step(r: Dictionary) -> void:
	var route: PackedStringArray = _graph.all_place_ids()
	if route.size() == 0:
		return
	var cur_place := str(r["state"]["location"])
	if str(r["demo_target"]) == "" or str(r["demo_target"]) == cur_place:
		var idx: int = (int(r["demo_route_index"]) + 1) % route.size()
		r["demo_route_index"] = idx
		r["demo_target"] = str(route[idx])
	var target_place := str(r["demo_target"])
	var goal := _graph.center_of(target_place)
	var pos: Array = r["state"]["position"]
	var px := int(pos[0])
	var py := int(pos[1])
	var dx := goal.x - px
	var dy := goal.y - py
	if absi(dx) <= WALK_SPEED_CELLS_PER_TICK and absi(dy) <= WALK_SPEED_CELLS_PER_TICK:
		r["state"]["location"] = target_place
		r["state"]["position"] = [goal.x, goal.y]
		return
	if absi(dx) >= absi(dy):
		px += (1 if dx > 0 else -1) * WALK_SPEED_CELLS_PER_TICK
	else:
		py += (1 if dy > 0 else -1) * WALK_SPEED_CELLS_PER_TICK
	r["state"]["position"] = [px, py]
	# 走到别的地点范围内就更新 location（跟真实世界的"落在 rect 内"约束保持一致）
	var here := _graph.get_place_at(Vector2i(px, py))
	if here != "":
		r["state"]["location"] = here


# ============================================================
# I-World · 时间读取
# ============================================================

func get_tick() -> int:
	return _tick


func get_day() -> int:
	return 1 + int((float(_start_sec) + float(_tick) * float(_granularity)) / float(ContractTypes.SECONDS_PER_GAME_DAY))


func get_game_seconds() -> int:
	var abs_sec := _start_sec + _tick * _granularity
	return abs_sec % ContractTypes.SECONDS_PER_GAME_DAY


func get_game_time_string() -> String:
	return ContractTypes.game_seconds_to_time_string(get_game_seconds())


func get_tick_granularity_sec() -> int:
	return _granularity


# ============================================================
# I-World · 世界读取
# ============================================================

func get_world_snapshot() -> Dictionary:
	_ensure_ready()
	var out_residents: Array = []
	for r in _residents:
		var st: Dictionary = r["state"]
		out_residents.append({
			"id": str(r["id"]),
			"name": str(r["name"]),
			"position": (st["position"] as Array).duplicate(),
			"location": str(st["location"]),
			"activity": str(st["current_activity"]),
			"mood": str(st["mood"]),
			"thinking": false,
		})
	return {
		"tick": _tick,
		"day": get_day(),
		"game_seconds": get_game_seconds(),
		"game_time": get_game_time_string(),
		"speed": _speed,
		"offline_mode": _offline,
		"tick_granularity_sec": _granularity,
		"daily_seed": _daily_seed.duplicate(true),
		"places": _places.duplicate(true),
		"residents": out_residents,
		"dialogue_active": _dialogue_active.duplicate(true),
	}


func get_daily_seed() -> Dictionary:
	return _daily_seed.duplicate(true)


## 🔴 `W-C94`（P8-S3b）：契约新增的人口史只读入口。
##
## 🔴 **必须自己写**（不靠 IWorld 的默认实现）—— 契约 `get_population_log()` 在基类里
##    只有 `push_error + return []`，不覆盖照样 `has_method() == true`（`W-C85` 血案）。
## Mock 世界没有人**口变动**（它一次装配好居民就不动）⇒ 恒空数组，如实反映。
func get_population_log() -> Array:
	return []


## 🔴 `W-C94`（P8-S3b）：契约新增的"运行期加人"。
##
## 🔴 **必须自己写**（不靠 IWorld 的默认实现，理由同上）。
## Mock 的居民表是**装配期固定**的（M4 的表现层断言依赖"人数确定"）⇒ 这里**如实拒绝**：
## `push_warning + ""`，而不是静默造一个人把下游断言搞乱。
func add_resident(_def: Dictionary, _reason: String = "投亲") -> String:
	push_warning("MockWorldState.add_resident: Mock 世界不支持运行期加人，已忽略")
	return ""


func get_speed() -> int:
	return _speed


func is_offline_mode() -> bool:
	return _offline


# ============================================================
# I-World · 居民与地点读取
# ============================================================

func get_resident(agent_id: String) -> Dictionary:
	_ensure_ready()
	for r in _residents:
		if str(r["id"]) == agent_id:
			return {
				"id": str(r["id"]),
				"name": str(r["name"]),
				"state": (r["state"] as Dictionary).duplicate(true),
				"runtime": (r["runtime"] as Dictionary).duplicate(true),
			}
	return {}


func get_all_resident_ids() -> PackedStringArray:
	_ensure_ready()
	var out := PackedStringArray()
	for r in _residents:
		out.append(str(r["id"]))
	return out


func get_agent_view(agent_id: String) -> Dictionary:
	_ensure_ready()
	for r in _residents:
		if str(r["id"]) == agent_id:
			var st: Dictionary = r["state"]
			var loc := str(st["location"])
			var my_pos: Array = st["position"]
			var others: Array = []
			for o in _residents:
				if str(o["id"]) != agent_id:
					# 🔴 W-C29：与 `GameState.get_agent_view()` **同形状** ——
					#    居民条目带 `distance_tiles`（居民位置与我的一样是**格**，直接算）。
					others.append({
						"id": str(o["id"]),
						"name": str(o["name"]),
						"distance_tiles": _tile_distance(my_pos, o["state"]["position"]),
					})
			# 🔴 W-C29：**补玩家条目** —— 契约 `接口定义.md §2.9` 明写「`others` **含**玩家、
			#    带 `is_player: true`」，而 mock 原先**从不追加玩家** ⇒ **违反契约**
			#    （`GameState` 一直有）。派单 §3.1 把它列为"本单一并修"的既有缺口。
			#    🔴 用**契约常量**，**不许**写 `"player"` / `"新来的邻居"` 字面量。
			#    `distance_tiles`：mock 的玩家位置未就绪（`_player_position` 为空）⇒ **键不出现**
			#    （= 未知，正是契约硬约束②的合法样本）；就绪 ⇒ 先 ÷ `_tile_px` 换格再算
			#    （由 `_player_tile_pos()` 封装，**别自己再换一次**）。
			var p_entry: Dictionary = {
				"id": ContractTypes.PLAYER_ID,
				"name": ContractTypes.PLAYER_DISPLAY_NAME,
				"is_player": true,
			}
			var pt := _player_tile_pos()
			if pt.size() == 2:
				p_entry["distance_tiles"] = _tile_distance(my_pos, pt)
			others.append(p_entry)
			return {
				"agent_id": agent_id,
				"name": str(r["name"]),
				"persona_lines": "（Mock 居民，无人设）",
				"self_state": {
					"location": loc,
					"location_name": _graph.place_name(loc),
					"position": (st["position"] as Array).duplicate(),
					"hunger": WorldConfigLoader.as_int(st["hunger"], 0),
					"energy": WorldConfigLoader.as_int(st["energy"], 0),
					"mood": str(st["mood"]),
					"current_activity": str(st["current_activity"]),
				},
				"time": {
					"tick": _tick, "day": get_day(),
					"game_seconds": get_game_seconds(), "game_time": get_game_time_string(),
				},
				"daily_seed": _daily_seed.duplicate(true),
				"schedule": {"current_block": {}, "next_block": {}},
				"places_index": _places_index(),
				"residents_index": others,
			}
	return {}


func _places_index() -> Array:
	var out: Array = []
	for pid in _graph.all_place_ids():
		out.append({"id": str(pid), "name": _graph.place_name(str(pid))})
	return out


func get_nearby_agents(agent_id: String, radius: int) -> Array:
	_ensure_ready()
	var me := _find(agent_id)
	if me.is_empty():
		return []
	var out: Array = []
	var my_pos: Array = me["state"]["position"]
	for r in _residents:
		if str(r["id"]) == agent_id:
			continue
		var pos: Array = r["state"]["position"]
		var dx := int(pos[0]) - int(my_pos[0])
		var dy := int(pos[1]) - int(my_pos[1])
		if sqrt(float(dx * dx + dy * dy)) <= float(radius):
			out.append(str(r["id"]))
	return out


func get_place(place_id: String) -> Dictionary:
	_ensure_ready()
	return _graph.get_place(place_id)


func get_place_at(position: Vector2i) -> String:
	_ensure_ready()
	return _graph.get_place_at(position)


func find_path(from_place: String, to_place: String) -> PackedStringArray:
	_ensure_ready()
	return _graph.find_path(from_place, to_place)


# ============================================================
# I-World · 写入（Mock 语义：只发信号，不校验、不改真实状态）
# ============================================================

## 🔴 Mock 的行为与真实实现**不同**：这里不做校验（校验是真实世界的职责）。
##    目的是让 M4 能测到"事件来了 → 画面/气泡响应"这条链路。
func submit_intent(intent: Dictionary) -> String:
	_ensure_ready()
	var action := str(intent.get("type", ""))
	var agent_id := str(intent.get("agent_id", ""))
	var target := str(intent.get("target", ""))
	var payload: Dictionary = intent.get("payload", {})
	var me := _find(agent_id)
	if not me.is_empty():
		if action == "talk_to" or action == "argue_with" or action == "comfort":
			me["runtime"]["conversation_partner"] = target
			_dialogue_active[agent_id] = target
		else:
			me["runtime"]["conversation_partner"] = ""
			if _dialogue_active.has(agent_id):
				_dialogue_active.erase(agent_id)

	_event_seq += 1
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["event_id"] = ContractTypes.make_event_id(_event_seq)
	ev["tick"] = _tick
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = agent_id
	ev["actor_name"] = str(me.get("name", agent_id)) if not me.is_empty() else agent_id
	ev["event_type"] = "dialogue" if action == "talk_to" else ("conflict" if ContractTypes.CONFLICT_ACTIONS.has(action) else "action")
	ev["trigger"] = ""
	ev["caused_by"] = str(intent.get("caused_by", ""))
	# 🔴 2026-10-09（W-C40 / W-C41）：与 `IntentExecutor` **同口径**（技能 §12.9：
	#    两份实现"照搬逻辑"还不够，**输入数据的形状也必须一致**，否则 mock 测的不是真机行为）。
	#    `action` = 本次动作名；`actor_location` = actor 在**事件发生那一刻**的地点。
	#    ⚠️ Mock 不覆盖的话会**静默留空串**（骨架给的默认）⇒ 用 Mock 跑绿的验收
	#    在真机上会拿到不同的值 ⇒ 假绿（形态⑤）。
	ev["action"] = action
	ev["actor_location"] = str((me.get("state", {}) as Dictionary).get("location", ""))
	ev["target"] = target
	ev["target_name"] = str(_find(target).get("name", target)) if not _find(target).is_empty() else _graph.place_name(target)
	ev["content"] = str(payload.get("dialogue", ""))
	# relation_delta（🔴 2026-10-03 E1）：与 `IntentExecutor` **同口径**。
	#
	# 🔴 为什么 Mock 也必须改（不是"可选的整洁"）：Mock 与真实现口径不一致 ⇒
	#    **用 Mock 跑绿、真机是另一回事** = 假绿（形态⑤：会失败但验错了东西）。
	#    契约 `数据结构.md §5.1.4` 是**唯一口径**，两个写入点都得遵守。
	#
	# 🔴 判"真实居民"用 `_residents`（不是 `_find` 之外的什么东西）——
	#    `_find(target)` 对未知 id 返回 `{}` ⇒ 空字典即"不是居民"，
	#    天然把地点 id / `player` / 空串都排除掉（与真实现 `residents.has()` 同效）。
	var rd: Dictionary = {}
	if not _find(target).is_empty():
		var aff := ContractTypes.clamp_affinity_delta(
			WorldConfigLoader.as_int(payload.get("affinity_delta", 0), 0))
		var fam := ContractTypes.clamp_familiarity_delta(
			WorldConfigLoader.as_int(payload.get("familiarity_delta", 0), 0))
		if aff != 0 or fam != 0:
			rd[target] = {"affinity": aff, "familiarity": fam}
	ev["relation_delta"] = rd
	ev["llm_tokens"] = {"in": 0, "out": 0}
	ev["latency_ms"] = 0
	ev["extra"] = {"mock": true, "thought": str(payload.get("thought", ""))}
	event_committed.emit(ev)
	return str(ev["event_id"])


func submit_intents(intents: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for it in intents:
		if it is Dictionary:
			out.append(submit_intent(it))
		else:
			out.append("")
	return out


## 🔴 `W-C17`：镜像 `GameState.commit_event()` —— M3 提交**自身产出事件**（如 `story`）。
##    🔴 **两实现必须同形状**（SOP 血案：Mock 不覆盖也编译过 ⇒ 静默降级）。
##    用途限定见契约 `src/contract/IWorld.gd`：只承载「M3 的产出」，不得改世界状态。
##    ⚠️ Mock 无 `EventLog`（不落盘）⇒ 只做校验 + 广播，对外行为与 `GameState` 一致。
func commit_event(ev: Dictionary) -> String:
	# 🔴 与 `submit_intent` 同口径：**先分配 `event_id`**（见 `:437-439`）——
	#    否则 `str(ev.get("event_id",""))` 返空，调用方误判成"被拒绝"。
	if str(ev.get("event_id", "")).is_empty():
		_event_seq += 1
		ev["event_id"] = ContractTypes.make_event_id(_event_seq)
	var v: Dictionary = ContractTypes.validate_event_record(ev)
	if not bool(v.get("ok", false)):
		push_warning("MockWorldState: 拒绝落成非法 EventRecord —— %s" % str(v.get("error", "")))
		return ""
	event_committed.emit(ev.duplicate(true))
	return str(ev.get("event_id", ""))


## Mock 里这个方法是"真的会发信号"的 —— M4 可以直接用它驱动对话 UI 联调。
func submit_player_input(payload: Dictionary) -> void:
	_ensure_ready()
	var p: Dictionary = {
		"type": str(payload.get("type", "dialogue")),
		"target_agent_id": str(payload.get("target_agent_id", "")),
		"text": str(payload.get("text", "")),
	}
	if not get_all_resident_ids().has(p["target_agent_id"]):
		push_warning("MockWorldState.submit_player_input: 未知居民 %s，已忽略" % p["target_agent_id"])
		return
	player_input_received.emit(p)


# ============================================================
# I-World · 控制
# ============================================================

func set_speed(speed: int) -> void:
	if not [0, 1, 4, 16].has(speed):
		push_warning("MockWorldState.set_speed: 非法倍速 %d，已忽略" % speed)
		return
	if _speed == speed:
		return
	_speed = speed
	speed_changed.emit(_speed)


func set_offline_mode(offline: bool) -> void:
	if _offline == offline:
		return
	_offline = offline
	offline_mode_changed.emit(_offline)


func _find(agent_id: String) -> Dictionary:
	_ensure_ready()
	for r in _residents:
		if str(r["id"]) == agent_id:
			return r
	return {}


# ============================================================
# P1「乙」· 玩家位置（镜像 `GameState`，🔴 M0 补 —— 见文件头 `_player_position` 的说明）
# ============================================================

## 玩家位置 `[x, y]`（**浮点**世界像素，`W-C66`）；未就绪返回 `[]`（**不许返回 `[0,0]`**）。
func get_player_position() -> Array:
	_ensure_ready()
	# 深拷贝：外部改返回值不许影响内部状态（与 `GameState` 同口径）
	return _player_position.duplicate()


## 写入玩家位置。🔴 **边界夹取在这里做**（契约明写"实现方负责"）——
##   **不许表现层再夹一次**（两处夹取 = 两套口径）。
##   口径与 `GameState` 完全一致：像素 0-based ⇒ 合法范围 `[0, W*T - 1]`，**上界 -1**。
##   🔴 `W-C66`：**浮点**像素、`clampf`（**与 `GameState` 同形状** —— SOP 血案：mock 不覆盖也编译过）。
##   非法输入（不是 2 个元素）**忽略并告警、不改状态**。
func set_player_position(pos: Array) -> void:
	_ensure_ready()
	if pos.size() != 2:
		push_warning("MockWorldState.set_player_position: 期望 [x, y]（世界像素），收到 %s，已忽略" % str(pos))
		return
	# 🔴 W-C29：`tile_size` 改用 `_tile_px`（**唯一读取点 = `setup_from_config()`**）——
	#    免得同一个值在 mock 里有第二处读取，与 `GameState` 漂开。
	var map := WorldConfigLoader.as_dict(WorldConfigLoader.load_config(
			WorldConfigLoader.WORLD_CONFIG_PATH).get("map", {}))
	var mx := WorldConfigLoader.as_int(map.get("width", 400), 400) * _tile_px
	var my := WorldConfigLoader.as_int(map.get("height", 300), 300) * _tile_px
	# 🔴 `W-C66`：浮点像素，读写**不取整**（与 `GameState` 同形状）。
	_player_position = [
		clampf(float(pos[0]), 0.0, float(mx - 1)),
		clampf(float(pos[1]), 0.0, float(my - 1)),
	]


## 🔴 W-C29：玩家位置（**浮点**像素）→ 格。与 `GameState._player_tile_pos()` **同口径**。
##    🔴 `W-C66`：**取整只在这里**（浮点口径不改格换算）。
##    未就绪（`_player_position` 为空）返 `[]` ⇒ 调用方据此跳过（"未知"）。
func _player_tile_pos() -> Array:
	if _player_position.size() != 2:
		return []
	return [
		int(_player_position[0]) / _tile_px,
		int(_player_position[1]) / _tile_px,
	]


## 🔴 W-C29：两个**格**坐标之间的直线距离（`distance_tiles` 唯一口径，`round` 取整）。
##    与 `GameState._tile_distance()` **同口径**。入参必须都是格（换算只在 `_player_tile_pos()`）。
func _tile_distance(a: Array, b: Array) -> int:
	var dx := int(a[0]) - int(b[0])
	var dy := int(a[1]) - int(b[1])
	return int(round(sqrt(float(dx * dx + dy * dy))))

## 🔴 `W-C53` 契约：玩家点居民 ⇒ 他停下。
##
## ⚠️ **Mock 有意保持空实现（如实登记，不是漏做）** —— 原因是**结构性**的：
##    mock 的推进是**批量**的 `advance(n)`（一个循环里跑完 n 个 tick），
##    M4 **没法在 tick 之间插一次"再请求"** ⇒ mock 表达不了真机那个
##    「标记只存活一 tick、每帧重设」的语义。
##    硬塞一个"停一次 `advance()` 调用"的版本，会与真机**行为分叉** ——
##    那正是本项目反复吃亏的「mock 与真机差异」坑：**它比"未实现"更危险，
##    因为它会给出"我验过了"的假信心**（先例：`DecisionSchema` 从发不出去、
##    mock 看得到新字段而真机看不到）。
##    ⇒ M4 在 mock 路径只能验「**有没有调** world 的这个方法」（spy）；
##      「停了没 / 会不会恢复」的权威判定**只在真机**。
func request_resident_stop(_agent_id: String) -> void:
	pass


# ============================================================
# 🔴 W-C78（P5）：地格 / 经济 —— **与 GameState 同形状**（契约 `数据结构.md §3.5`）
#   🔴 mock 不模拟农耕语义（M2 的测试用 GameState）；这里只保证接口在、形状对，
#      免得"换世界实现就编译不过"。全部返回"未就绪/无地格"的温和默认。
# ============================================================

var _mock_money: int = 500
var _mock_inventory: Dictionary = {}


func get_tile(_x: int, _y: int) -> Dictionary:
	return {}


func till_tile(_x: int, _y: int) -> Dictionary:
	return {"ok": false, "error": "mock_no_farming"}


func water_tile(_x: int, _y: int) -> Dictionary:
	return {"ok": false, "error": "mock_no_farming"}


func plant_tile(_x: int, _y: int, _seed_item: String) -> Dictionary:
	return {"ok": false, "error": "mock_no_farming"}


func harvest_tile(_x: int, _y: int) -> Dictionary:
	return {"ok": false, "error": "mock_no_farming"}


func get_player_money() -> int:
	return _mock_money


func get_player_inventory() -> Dictionary:
	return _mock_inventory.duplicate(true)


func get_item_def(_item_id: String) -> Dictionary:
	return {}


func get_crop_def(_crop_id: String) -> Dictionary:
	return {}


func sell_all_crops() -> Dictionary:
	return {"ok": false, "count": 0, "money": 0}


## 🔴 W-C85：契约补齐后 mock 也必须真实现（此前这几个是死桩/缺失）。
func get_player_tile_pos() -> Array:
	return []


func get_tiles_snapshot() -> Dictionary:
	return {}


func get_tile_px() -> int:
	return 16


func first_crop_item() -> String:
	return ""


func gift_item(_agent_id: String, _item_id: String) -> Dictionary:
	return {"ok": false, "error": "mock_no_economy"}


func buy_item(_item_id: String, _count: int) -> Dictionary:
	return {"ok": false, "error": "mock_no_economy"}

