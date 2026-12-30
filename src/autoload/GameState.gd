## 全局状态入口（Autoload 单例名：GameState）
##
## 🔴 归属模块：M2（世界状态层）—— 本文件就是 I-World 契约的实现者
##
## 职责：
##   · 持有全部居民状态（权威数据源）、地点图、当日种子
##   · 接管 Intent：校验 → 落成事件 → 更新状态 → 广播 event_committed
##   · 写 data/logs/simulation.jsonl（契约 日志schema.md §1 规定 M2 是写入方）
##   · 对外暴露 I-World 全部读取接口（M3 组装 prompt、M4 渲染）
##
## 🔴 三条硬约束：
##   1. **不知道 LLM 存在** —— 本文件与 src/world/** 不得出现 LLM 相关概念。
##      唯一例外是 is_offline_mode() 那个布尔开关（它只是"不调 LLM"的标志，
##      不需要知道 LLM 是什么）。
##   2. **M3 不能直接改状态** —— 一切改变只能经 submit_intent 走校验。
##      这保证「LLM 无权改世界」是架构上做不到，而不是靠自觉。
##   3. **不做决策** —— 只执行 Intent，不判断该不该做。
##
## 装配说明（为什么是"GameState 自己就是世界"）：
##   project.godot 是 M0 独占的只读文件，src/world/ 里的类注册不了 autoload。
##   而本文件已经是 autoload，直接 `extends IWorld` 就是 I-World 的实现者 ——
##   少一层转发、少一个必须装对的初始化点、状态只有一份。
##   M3 / M4 直接用 `GameState` 这个全局单例即可，不用再取什么 world 引用。
##
## 契约参考：
##   docs/契约/接口定义.md   §2 I-World
##   docs/契约/数据结构.md   §2 ResidentState / §6 WorldSnapshot / §7 AgentView
extends IWorld

var _investigation: RefCounted

func get_investigation() -> RefCounted:
	if _investigation == null:
		_investigation = preload("res://src/world/FerryCase.gd").new()
	return _investigation


const WORLD_CONFIG_PATH := "res://config/world_config.json"
const PLACES_CONFIG_PATH := "res://config/places.json"
const AGENTS_CONFIG_PATH := "res://config/agents_config.json"
const SEEDS_CONFIG_PATH := "res://config/seed_events.json"

## 生理衰减的兜底值（真实值来自 config/world_config.json 的 needs 段）
const FALLBACK_NEEDS := {
	"hunger_per_game_hour": 3.0,
	"hunger_per_game_hour_sleep": 1.0,
	"energy_decay_per_game_hour": 4.0,
	"energy_recover_per_game_hour_sleep": 10.0,
	"eat_hunger_reduction": 35.0,
}


# ============================================================
# 内部权威状态（外部只能经契约接口读，拿到的都是深拷贝）
# ============================================================

var _residents: Dictionary = {}                      # agent_id -> ResidentState
var _order: PackedStringArray = PackedStringArray()  # 稳定顺序（UI 列表用）
var _hunger: Dictionary = {}                         # agent_id -> float（内部精度）
var _energy: Dictionary = {}

var _graph: PlaceGraph = null
var _seeds: SeedSystem = null
var _executor: IntentExecutor = null
var _log: EventLog = null

var _event_seq: int = 0
var _offline: bool = false
var _daily_seed: Dictionary = {}
var _current_day: int = 1
var _needs_cfg: Dictionary = {}
var _built: bool = false

## 🔴 P1（2026-10-04）：玩家在世界里的位置 `[x, y]`（**世界像素**）。
##    未就绪时**必须是 `[]`** —— 不许是 `[0,0]`，否则表现层会把"没准备好"
##    当成"玩家站在地图左上角"（派单 E-6 专守这条）。
##    🔴 玩家是「独立实体」：**不进** `_residents` / `_order`，
##    `get_all_resident_ids()` 里**不许**有他。（见派单 §2 硬约束 ①/②）
var _player_position: Array = []

## 地图尺寸（像素），`build_world()` 时从 `world_config.json` 的 `map` 段算出。
##    只作 `set_player_position()` 的夹取上界，**不给表现层用**（避免两处夹取两套口径）。
var _map_px: Vector2i = Vector2i(6400, 4800)

## 一格多少像素（`world_config.json` 的 `map.tile_size`）。
##    🔴 **为什么 M2 要它**：玩家位置是**像素**，而 `get_nearby_agents(radius)`
##    的 `radius` 与居民 `state.position` 都是**格**（`places.json._coord_note`：
##    "rect 单位是格，不是像素"）⇒ 比距离前必须把玩家像素 ÷ 本值换成格，
##    否则 player 永远"离谁都超过 2 格"。
var _tile_px: int = 16

## 验证/调试开关。事件日志默认写 data/logs/simulation.jsonl（契约规定的位置）。
var event_log_enabled: bool = true
var event_log_path: String = EventLog.DEFAULT_PATH


func _ready() -> void:
	build_world()
	_wire_signals()


# ============================================================
# 装配
# ============================================================

## 装载全部配置与居民。可重复调用（验收时用来把世界复位）。
func build_world() -> void:
	var wcfg := WorldConfigLoader.load_config(WORLD_CONFIG_PATH)
	var pcfg := WorldConfigLoader.load_config(PLACES_CONFIG_PATH)
	var acfg := WorldConfigLoader.load_config(AGENTS_CONFIG_PATH)
	var scfg := WorldConfigLoader.load_config(SEEDS_CONFIG_PATH)

	_needs_cfg = WorldConfigLoader.as_dict(wcfg.get("needs", {}))
	for k in FALLBACK_NEEDS.keys():
		if not _needs_cfg.has(k):
			_needs_cfg[k] = FALLBACK_NEEDS[k]

	_graph = PlaceGraph.new()
	var gw := _graph.load_from(pcfg)
	if gw > 0:
		push_warning("GameState: places.json 装载出现 %d 条告警" % gw)

	_seeds = SeedSystem.new()
	if wcfg.has("seed_draw_base"):
		_seeds.base_seed = WorldConfigLoader.as_int(wcfg.get("seed_draw_base", 20261001), 20261001)
	var sw := _seeds.load_from(scfg)
	if sw > 0:
		push_warning("GameState: seed_events.json 装载出现 %d 条告警" % sw)

	_executor = IntentExecutor.new()
	_executor.graph = _graph
	_executor.needs_cfg = _needs_cfg
	# 🔴 W-C48③：走路速度**必须从 config 读**。
	#    派单 §3 明写：「若开工时 config 里还没有这个字段 ⇒ 停下来报 M0，**不要自造默认值**」
	#    （自造 = 代码里一个值、config 里另一个值 = 项目那条「镜像常量必然漂」的坑）。
	#    这里**不设兜底值**：读到 0/缺失 ⇒ 由 `IntentExecutor` 保持 0.0 ⇒ 谁也走不动
	#    （**响亮**的失败），同时打一条 error 说清该让谁补 config。
	var walk_speed := WorldConfigLoader.as_float(
		wcfg.get("walk_speed_cells_per_game_min", 0.0), 0.0)
	if walk_speed <= 0.0:
		push_error("GameState: world_config.json 缺 `walk_speed_cells_per_game_min`（或值 ≤ 0）"
			+ " ⇒ 居民**无法行走**（会停在原地不动）。请让 M5 补上该字段 —— "
			+ "**不要在代码里补默认值**（那会造成「代码一个值、config 一个值」）。")
	_executor.walk_speed_cells_per_game_min = walk_speed

	# 🔴 W-C63：**停留宽限 N**（单位 = 游戏分钟）也必须从 config 读（同 walk_speed 的先例）。
	#    语义见 `IntentExecutor.busy_grace_game_min`。⚠️ 缺字段/≤0 ⇒ **只 warn**（不 err）：
	#    与速度不同，"没宽限"只是**没修好**（往返频率不降），不是"世界跑不起来"。
	var grace_min := WorldConfigLoader.as_float(
		wcfg.get("busy_grace_game_minutes", 0.0), 0.0)
	if grace_min <= 0.0:
		# 🔴 措辞注意：本文件在 `verify_world_checks.gd` 的**架构自检**里被逐行扫「禁词」
		#    （`FORBIDDEN_TOKENS`：llm / prompt / token / 模型 …），且该自检**不剥字符串**
		#    ⇒ 这里只能描述**世界层能看到的东西**（"非日程来源的移动"），不许提上层用什么产生它。
		push_warning("GameState: world_config.json 缺 `busy_grace_game_minutes`（或值 ≤ 0）"
			+ " ⇒ 『停留宽限』(W-C63) 不生效：非日程来源的移动不会获得宽限，"
			+ "他一到站仍会被日程零停顿叫回（往返频率不会下降）。请让 M5 补上该字段。")
	_executor.busy_grace_game_min = grace_min

	if _log == null:
		_log = EventLog.new(event_log_path)

	# 地图尺寸（像素）—— `set_player_position()` 的夹取上界。
	# 🔴 口径：像素坐标是 0-based ⇒ 合法范围 [0, W*T - 1]，所以上界要 **-1**。
	var map := WorldConfigLoader.as_dict(wcfg.get("map", {}))
	var tile := WorldConfigLoader.as_int(map.get("tile_size", 16), 16)
	_tile_px = tile
	var map_w := WorldConfigLoader.as_int(map.get("width", 400), 400)
	var map_h := WorldConfigLoader.as_int(map.get("height", 300), 300)
	_map_px = Vector2i(map_w * tile, map_h * tile)
	# 🔴 W-C113：town_roads.json 有街道 ⇒ 居民沿街行走（前院→最近街道→目的地前院），
	#    不再草地斜穿。无街道文件 ⇒ 保持旧的途经锚点折线。
	if TownRoads.road_count() > 0:
		_executor.enable_street_routing(Vector2i(map_w, map_h))

	_event_seq = 0
	_offline = false
	_current_day = 1
	_daily_seed = {}
	# 🔴 复位玩家位置到"未就绪"。`reset_world()` 走的就是本函数 ⇒
	#    验收里每次复位后玩家都会重新回到 `[]`（这正是 E-6 要的初始态）。
	_player_position = []
	# 🔴 W-C78（P5）：经济状态一并复位（验收要干净的初始态）
	_tiles.clear()
	_player_inventory.clear()
	_player_money = 500
	_steal_last_day = -100
	# 🔴 W-C97：受伤待死的观察记录也要复位（否则 `reset_world()` 后仍会"继承"上一局的伤）
	_accident_watch = {}
	# 🔴 W-C97c：开关缓存也随本局复位（`build_world` 之后开关可能已改）
	_accident_auto_memo = -1
	_load_residents(acfg)
	_inject_seed(1)
	_built = true


## 把世界复位到开局状态（验收用；不清事件日志，需要的话自己 EventLog.clear()）
func reset_world() -> void:
	build_world()


func _wire_signals() -> void:
	if WorldClock != null:
		if not WorldClock.tick_advanced.is_connected(_on_world_tick):
			WorldClock.tick_advanced.connect(_on_world_tick)
		if not WorldClock.speed_changed.is_connected(_on_speed_changed):
			WorldClock.speed_changed.connect(_on_speed_changed)
	if EventBus != null:
		if not tick_advanced.is_connected(EventBus.relay_tick_advanced):
			tick_advanced.connect(EventBus.relay_tick_advanced)
		if not event_committed.is_connected(EventBus.relay_event_committed):
			event_committed.connect(EventBus.relay_event_committed)
		if not seed_injected.is_connected(EventBus.relay_seed_injected):
			seed_injected.connect(EventBus.relay_seed_injected)
		if not player_input_received.is_connected(EventBus.relay_player_input_received):
			player_input_received.connect(EventBus.relay_player_input_received)
		if not offline_mode_changed.is_connected(EventBus.relay_offline_mode_changed):
			offline_mode_changed.connect(EventBus.relay_offline_mode_changed)
		if not speed_changed.is_connected(EventBus.relay_speed_changed):
			speed_changed.connect(EventBus.relay_speed_changed)


func _ensure_ready() -> void:
	if not _built:
		build_world()


# ============================================================
# 居民装载
# ============================================================

func _load_residents(acfg: Dictionary) -> void:
	_residents = {}
	_order = PackedStringArray()
	_hunger = {}
	_energy = {}

	for raw in WorldConfigLoader.as_array(acfg.get("agents", [])):
		if not (raw is Dictionary):
			continue
		var a: Dictionary = raw
		var id := WorldConfigLoader.as_string(a.get("id", ""), "")
		if id == "":
			continue
		if _residents.has(id):
			push_warning("GameState: 居民 id 重复：%s（后者忽略）" % id)
			continue

		var st := WorldConfigLoader.as_dict(a.get("initial_state", {}))
		var loc := WorldConfigLoader.as_string(st.get("location", ""), "")
		if not _graph.has_place(loc):
			push_warning("GameState: 居民 %s 的初始地点「%s」不存在，改用第一个地点" % [id, loc])
			var ids := _graph.all_place_ids()
			loc = str(ids[0]) if ids.size() > 0 else ""

		# 契约 §2 字段约束：position 必须落在 location 的 rect 内。不满足就吸附到中心。
		var pos_arr := WorldConfigLoader.as_int_array(st.get("position", []))
		var pos := Vector2i(0, 0)
		if pos_arr.size() == 2:
			pos = Vector2i(int(pos_arr[0]), int(pos_arr[1]))
		if pos_arr.size() != 2 or _graph.get_place_at(pos) != loc:
			if pos_arr.size() == 2:
				push_warning("GameState: 居民 %s 的初始坐标 [%d,%d] 不在「%s」的范围内，已吸附到地点中心"
					% [id, pos.x, pos.y, loc])
			pos = _graph.center_of(loc)

		var personality := WorldConfigLoader.as_dict(a.get("personality", {}))
		var traits: Array = []
		for t in WorldConfigLoader.as_array(personality.get("traits", [])):
			traits.append(str(t))

		var resident: Dictionary = {
			"id": id,
			"name": WorldConfigLoader.as_string(a.get("name", id), id),
			"sprite": WorldConfigLoader.as_string(a.get("sprite", ""), ""),
			"personality": {
				"traits": traits,
				"lines": WorldConfigLoader.as_string(personality.get("lines", ""), ""),
			},
			"state": {
				"hunger": WorldConfigLoader.clamp_int(WorldConfigLoader.as_int(st.get("hunger", 40), 40), 0, 100),
				"energy": WorldConfigLoader.clamp_int(WorldConfigLoader.as_int(st.get("energy", 70), 70), 0, 100),
				"mood": WorldConfigLoader.as_string(st.get("mood", "平静"), "平静"),
				# 🔴 W-C92（P8-S2）：**是否还在镇上**。离开/死亡后为 false（S4 才真正翻它）。
				#    缺省 true —— 老存档没有这个字段也必须能读。
				"alive": bool(st.get("alive", true)),
				"location": loc,
				# 🔴 W-C48①/③：契约 `数据结构.md §2` 的 `moving_to`（`""` = 不在移动中）。
				#    开局所有人都是静止的 ⇒ 恒 `""`；移动由 `IntentExecutor.advance_movement()` 推进。
				"moving_to": "",
				"position": [pos.x, pos.y],
				"current_activity": WorldConfigLoader.as_string(st.get("current_activity", ""), ""),
				"busy_until_tick": 0,
			},
			"schedule": _build_schedule(a.get("schedule_template", [])),
			"relations": _build_relations(a.get("initial_relations", {})),
			"memory_stream_id": "mem_" + id,
			# 🔴 runtime 里**故意没有** waiting_llm / fail_streak / low_power_today：
			#    它们是 LLM 语义，M2 不知道 LLM 存在，写了也没有写入路径。
			#    已按流程提「申请契约变更」要求从契约 §2 删除（见 docs/开发日志.md）。
			"runtime": {
				"conversation_partner": "",
				"last_intent": "",
			},
		}

		_residents[id] = resident
		_order.append(id)
		_hunger[id] = float(resident["state"]["hunger"])
		_energy[id] = float(resident["state"]["energy"])


func _build_schedule(template: Variant) -> Dictionary:
	var blocks: Array = []
	for raw in WorldConfigLoader.as_array(template):
		if not (raw is Dictionary):
			continue
		var b: Dictionary = raw
		var start := WorldConfigLoader.as_int(b.get("start_sec", 0), 0)
		var end := WorldConfigLoader.as_int(b.get("end_sec", 0), 0)
		if end < start:
			end = start
		blocks.append({
			"start_sec": start,
			"end_sec": end,
			"activity": WorldConfigLoader.as_string(b.get("activity", ""), ""),
			"place": WorldConfigLoader.as_string(b.get("place", ""), ""),
			"done": false,
		})
	blocks.sort_custom(func(x, y): return int(x["start_sec"]) < int(y["start_sec"]))
	return {
		"day": 1,
		"blocks": blocks,
		"current_index": -1,
		"interrupted": false,
		"interrupted_by": "",
	}


func _build_relations(raw: Variant) -> Dictionary:
	var out: Dictionary = {}
	for k in WorldConfigLoader.as_dict(raw).keys():
		var r := WorldConfigLoader.as_dict(WorldConfigLoader.as_dict(raw)[k])
		out[str(k)] = {
			"affinity": clampi(WorldConfigLoader.as_int(r.get("affinity", 0), 0), -100, 100),
			"familiarity": clampi(WorldConfigLoader.as_int(r.get("familiarity", 0), 0), 0, 100),
			"label": WorldConfigLoader.as_string(r.get("label", ""), ""),
			"last_interaction_tick": WorldConfigLoader.as_int(r.get("last_interaction_tick", 0), 0),
			"last_interaction_event": WorldConfigLoader.as_string(r.get("last_interaction_event", ""), ""),
		}
	return out


# ============================================================
# 每 tick 推进
# ============================================================

func _on_world_tick(tick: int, day: int, game_seconds: int) -> void:
	# 🔴 W-C48③：先推进"在路上的人"。到达的**那一刻**才改 `location`（契约 `数据结构.md §2`）
	#    ⇒ 本函数必须在 `_sync_schedules` **之前**跑，这样"本 tick 的 `location` 已经落地"
	#    再被日程索引读到（同 tick 内不留半新半旧的口径）。
	if _executor != null:
		# 🔴 W-C77f：把玩家格坐标与当前 tick 传给行进系统 —— 贴身跟随步进的输入。
		var arrived: Array = _executor.advance_movement(
				_residents, get_tick_granularity_sec(), _player_tile_pos(), get_tick())
		# 🔴 W-C82（P7 切片③）：**到达自留地** = 干活落地 —— 帮忙浇水在这里发生。
		#    为什么不塞进 `IntentExecutor._arrive`：那里没有地块数据（M2 的 `_tiles` 在本类），
		#    而且"到达之后发生什么"属于**世界规则**，放世界层更顺。
		for aid_v in arrived:
			_on_resident_arrived(str(aid_v))
	_apply_needs()
	# 🔴 W-C97b（B1 P0）：**每 tick** 抽检受伤（体力是在**停留期间**衰减的 ——
	#    只在"到达那一刻"采样，真机 13500 tick 内一次都不会触发）。
	#    必须在 `_apply_needs()` **之后**：这样看到的才是这一 tick 的真实体力。
	_maybe_watch_accidents_all()
	_sync_schedules(day, game_seconds)
	if day != _current_day:
		_current_day = day
		_rollover_day(day)
	tick_advanced.emit(tick, day, game_seconds)


## 生理衰减。速率全部来自 config，本函数里不出现魔数。
## 🔴 W-C97c（B1/B3）：**跳过 `alive=false` 的人** —— 尸体不该还在掉 energy/hunger
##   （会让快照/日志出现"死人越睡越累"的脏数据，也让死亡时的状态不可复现）。
func _apply_needs() -> void:
	var dh := float(get_tick_granularity_sec()) / 3600.0
	for id in _order:
		if not _is_alive(str(id)):
			continue
		var sleeping: bool = str(_residents[id]["state"]["current_activity"]) == "睡觉"
		var h_key := "hunger_per_game_hour"
		var e_key := "energy_decay_per_game_hour"
		var e_sign := -1.0
		if sleeping:
			h_key = "hunger_per_game_hour_sleep"
			e_key = "energy_recover_per_game_hour_sleep"
			e_sign = 1.0
		var h_rate := WorldConfigLoader.as_float(_needs_cfg.get(h_key, 3.0), 3.0)
		var e_rate := WorldConfigLoader.as_float(_needs_cfg.get(e_key, 4.0), 4.0)
		_hunger[id] = clampf(float(_hunger[id]) + h_rate * dh, 0.0, 100.0)
		_energy[id] = clampf(float(_energy[id]) + e_sign * e_rate * dh, 0.0, 100.0)
		_residents[id]["state"]["hunger"] = int(round(float(_hunger[id])))
		_residents[id]["state"]["energy"] = int(round(float(_energy[id])))


## 日程索引。**只按时间算"现在该是第几块"，不做任何执行** ——
## 日程的执行与重规划是 M3 的职责，M2 只负责把这份数据摆给 AgentView 用。
func _sync_schedules(day: int, game_seconds: int) -> void:
	for id in _order:
		var sched: Dictionary = _residents[id]["schedule"]
		sched["day"] = day
		var blocks: Array = sched.get("blocks", [])
		var idx := -1
		for i in range(blocks.size()):
			var b: Dictionary = blocks[i]
			var start := WorldConfigLoader.as_int(b.get("start_sec", 0), 0)
			var end := WorldConfigLoader.as_int(b.get("end_sec", 0), 0)
			b["done"] = game_seconds >= end
			if game_seconds >= start:
				idx = i
			else:
				break
		sched["current_index"] = idx


## 🔴 W-C93（P8-S3）：**运行期加一位居民**（有人搬来）。
##
## `def` 与 `config/agents_config.json` 的一条同形（`name/personality/initial_state/schedule_template`）。
## 返回新 id；失败返回 `""`。
## 🔴 三件必做：① 与现有居民**双向**建关系（只建单向 ⇒ 别人看他像陌生人、他看别人也像陌生人）
##              ② 发 `population` 事件（走公开 `commit_event`，带 id）③ 写人口史。
func add_resident(def: Dictionary, reason: String = "投亲") -> String:
	var nm := str(def.get("name", "")).strip_edges()
	if nm == "":
		push_warning("GameState.add_resident: 缺 name，拒绝")
		return ""
	# 分配 id（跳过已占用的）
	var id := ""
	var n := _order.size() + 1
	while true:
		id = "res_%02d" % n
		if not _residents.has(id):
			break
		n += 1
	var st_in := WorldConfigLoader.as_dict(def.get("initial_state", {}))
	var loc := str(st_in.get("location", "plaza"))
	if not _graph.has_place(loc):
		loc = "plaza"
	var pos: Vector2i = _graph.center_of(loc)
	var schedule := _build_schedule(def.get("schedule_template", []))
	# 🔴 W-C96（2026-11-01 真机）：新人也要**有地方睡**。预置池和 LLM 两条路径都经过这里，
	#    统一登记住宿；否则 M3 找不到 home、M2 每 tick 都产出「想睡觉，但没地方睡」。
	schedule["home_place"] = NEWCOMER_LODGING_PLACE
	var personality := WorldConfigLoader.as_dict(def.get("personality", {}))
	var traits: Array = []
	for t in WorldConfigLoader.as_array(personality.get("traits", [])):
		traits.append(str(t))
	var resident: Dictionary = {
		"id": id,
		"name": nm,
		"sprite": WorldConfigLoader.as_string(def.get("sprite", ""), ""),
		"personality": {
			"traits": traits,
			"lines": WorldConfigLoader.as_string(personality.get("lines", ""), ""),
		},
		"state": {
			"hunger": WorldConfigLoader.clamp_int(WorldConfigLoader.as_int(st_in.get("hunger", 40), 40), 0, 100),
			"energy": WorldConfigLoader.clamp_int(WorldConfigLoader.as_int(st_in.get("energy", 70), 70), 0, 100),
			"mood": WorldConfigLoader.as_string(st_in.get("mood", "平静"), "平静"),
			"alive": true,
			"location": loc,
			"moving_to": "",
			"position": [pos.x, pos.y],
			"current_activity": "刚搬来",
			"busy_until_tick": 0,
		},
		"schedule": schedule,
		"relations": _build_relations(def.get("initial_relations", {})),
		"memory_stream_id": "mem_" + id,
		"runtime": {"conversation_partner": "", "last_intent": ""},
	}
	_residents[id] = resident
	_order.append(id)
	_hunger[id] = float(resident["state"]["hunger"])
	_energy[id] = float(resident["state"]["energy"])
	# 🔴 双向关系：老居民也要认识他，否则"看他是陌生人"
	var blank := {"affinity": 0, "familiarity": 0, "label": "",
			"last_interaction_tick": 0, "last_interaction_event": ""}
	for other_v in _order:
		var other := str(other_v)
		if other == id:
			continue
		(_residents[other]["relations"] as Dictionary)[id] = blank.duplicate(true)
		if not (resident["relations"] as Dictionary).has(other):
			(resident["relations"] as Dictionary)[other] = blank.duplicate(true)
	emit_population_event("arrive", id, nm, reason)
	return id


## 🔴 W-C93（P8-S3）：日切时判断"要不要有人搬来"。
##
## 🔴 `W-C94`（P8-S3b）起：**`_rollover_day()` 不再调本函数** —— 到来改由 M3 驱动
##    （LLM 生成一次 → 缓存复用 → 失败才降级到这里代表的"池子路径"）。
##    本函数**保留**：① `W93-1~4` 的验收仍直接调它（锁住池子路径本身）；
##    ② 它是"降级实现"的规格说明（候选池、每局 1 位、确定性取法）。
##
## 条件（都走 config，不写死）：`world_config.population_auto`（默认 true）+ 第 3 天起 + **本局还没有人来过**。
## 池子：`config/newcomer_pool.json`，按 `(day - 首日) % 池大小` 取 —— **确定性**（同一日程得到同一个人，便于复现）。
func _maybe_arrive(day: int) -> void:
	var cfg := WorldConfigLoader.load_world_config()
	if not bool(cfg.get("population_auto", true)):
		return
	if day < POPULATION_FIRST_ARRIVAL_DAY:
		return
	for rec_v in _population_log:
		if str((rec_v as Dictionary).get("kind", "")) == "arrive":
			return   # 每局最多 1 位（S3 保守；S4 再谈节奏）
	var pool := WorldConfigLoader.load_config("res://config/newcomer_pool.json")
	var cands := WorldConfigLoader.as_array(pool.get("candidates", []))
	if cands.is_empty():
		return
	var pick: Dictionary = cands[(day - POPULATION_FIRST_ARRIVAL_DAY) % cands.size()]
	add_resident(pick)


## 🔴 W-C95（P8-S4）：**一位居民离开**（活着的人走了，不是死）。
##
## 四件事，缺一条就会留下脏状态：
##   ① `state.alive = false` —— **不从 `_residents` 删除**：读档、事件回看、"他曾是谁"
##      都还要查得到（删了就成了"这个人从未存在过"）。
##   ② **从别人的 relations 里删掉他** —— 否则别人还惦记一个已经不在的人（"幽灵关系"），
##      会一路漏进 M3 的 prompt（"去跟 res_03 说话"，而 res_03 已经不在了）。
##      🔴 **他自己的 relations 保留** —— 那是他的档案，不是别人的记忆。
##   ③ 发 `population=leave`（走公开 `emit_population_event` ⇒ 有 event_id + 进人口史）。
##   ④ 告别表现（零 token）：离开当天把他摆到**镇口**、写"收拾行李" —— 玩家得**看得见**。
##
## 返回：成功 true；id 不存在 / 已经 `alive=false` ⇒ false（幂等，不重复发事件）。
func remove_resident(id: String, reason: String = "") -> bool:
	return _retire_resident(id, "leave", "town_gate", "收拾行李", reason, true)


## 🔴 W-C97（P8-S5）：**一位居民意外死了**（不是离开 —— 人还在镇上，只是不在了）。
##
## 与 `remove_resident` 共用 `_retire_resident()`（同一套"减员"步骤，只差表现口径）：
##   · `alive=false`、`moving_to=""`、`current_activity="没能撑住"`；
##   · 🔴 **保留当前位置**（不摆镇口 —— 他是倒在河边/木工坊的，不是自己走的）；
##   · 从别人的 relations 摘掉他，他自己的 relations 留档；发 `population=die`。
##
## 返回：成功 true；id 不存在 / 已 `alive=false` / 玩家 ⇒ false（幂等）。
func kill_resident(id: String, reason: String = "") -> bool:
	if id == "" or not _residents.has(id) or id == ContractTypes.PLAYER_ID:
		return false
	if not _is_alive(id):
		return false
	var loc := str(((_residents[id] as Dictionary).get("state", {}) as Dictionary).get("location", ""))
	return _retire_resident(id, "die", loc, "没能撑住", reason, false)


## 减员的**唯一实现**（`leave` 与 `die` 共用）。
##
## 四件事（缺一条就留下脏状态）：① `alive=false`，**不从 `_residents`/`_order` 删除**；
## ② 从**别人**的 relations 摘掉他（他自己的留档）；③ 发 `population` 事件（走公开入口拿 id）；
## ④ 表现口径由调用方给（离开 = 镇口 + 收拾行李；死亡 = 原地 + 没能撑住）。
##
## 🔴 `take_position` = 是否把他摆到 `location` 的中心（离开要走到镇口；死亡**不挪动**）。
func _retire_resident(id: String, kind: String, location: String, activity: String,
		reason: String, take_position: bool) -> bool:
	if id == "" or not _residents.has(id):
		return false
	var r: Dictionary = _residents[id]
	var st: Dictionary = (r.get("state", {}) as Dictionary)
	if not bool(st.get("alive", true)):
		return false
	st["alive"] = false
	st["location"] = location
	st["moving_to"] = ""
	st["current_activity"] = activity
	if take_position and _graph.has_place(location):
		var gate: Vector2i = _graph.center_of(location)
		st["position"] = [gate.x, gate.y]
	# ② 幽灵关系防护：别人认识他的那条要摘掉（他自己那条留着当档案）
	for other_v in _order:
		var other := str(other_v)
		if other == id:
			continue
		var rels: Dictionary = ((_residents[other] as Dictionary).get("relations", {}) as Dictionary)
		rels.erase(id)
	emit_population_event(kind, id, str(r.get("name", id)), reason)
	return true


## 🔴 W-C97：配置开关（`world_config.population_accident_auto`，默认 true）。
##   `cfg` 可显式传入 —— 验收要能验"关掉之后真的不触发"而**不改仓库里的 config 文件**。
## 🔴 W-C97c（B2 P2）：**读文件结果要缓存**。原来每次抽检都可能 load 8KB + JSON parse；
##   开关关掉 + 有人虚弱地站在河边 ⇒ 每 tick 读一次文件。现在首次读后记在 `_accident_auto_memo`
##   （-1 = 未读；0 = 关；1 = 开），`build_world()` 复位。显式 `cfg` 永远优先且**不写缓存**
##   （验收用假 cfg 不能污染本局真实开关）。
func _accident_auto_enabled(cfg: Dictionary = {}) -> bool:
	if not cfg.is_empty():
		return bool(cfg.get("population_accident_auto", true))
	if _accident_auto_memo < 0:
		_accident_auto_memo = 1 if bool(
				WorldConfigLoader.load_world_config().get("population_accident_auto", true)) else 0
	return _accident_auto_memo == 1


## 🔴 W-C97c（B2 P2）：6 游戏小时换算成 tick（`ceil(21600 / granularity)`）。
##   默认 60s/tick ⇒ 360；改粒度时窗口长度不变。
func _accident_hold_ticks() -> int:
	var gran := maxi(get_tick_granularity_sec(), 1)
	return int(ceil(float(ACCIDENT_MIN_HOLD_GAME_SECONDS) / float(gran)))


## 🔴 W-C97b：**每 tick 抽检**（B1 P0：只在"到达瞬间"采样 ⇒ 真机永不触发）。
##   体力是在**停留期间**衰减的：到达那一刻 energy 最低 33，待久了才掉到 1。
##   ⇒ 每个 tick 在 `_apply_needs()` 之后过一遍名册，只看**高风险地点**的在世居民。
##
## 成本：① 第 8 天前整段不扫（B2 P2）；② watch 已挂 ⇒ 一次 `is_empty` 就返回。
##   「本局已有 die」不在这里判 —— 它在 `_maybe_watch_accident()` 的候选闸门里
##   （每局最多 1 人由那里保证，这里不复制条件）。
## 🔴 闸门与幂等**全部**在 `_maybe_watch_accident()` 里，本函数不复制任何条件。
func _maybe_watch_accidents_all() -> void:
	if not _accident_watch.is_empty():
		return
	if get_day() < ACCIDENT_MIN_DAY:
		return
	for id_v in _order:
		var id := str(id_v)
		if not _is_alive(id):
			continue
		var st: Dictionary = ((_residents[id] as Dictionary).get("state", {}) as Dictionary)
		if not ACCIDENT_RISK_PLACES.has(str(st.get("location", ""))):
			continue
		if _maybe_watch_accident(id):
			return   # 一局最多 1 位（且 watch 非空后本函数本来就会早退）


## 🔴 W-C97（P8-S5）：**受伤前兆**（两段式的第一段）。
##
## 条件（全部成立才受伤，都不用随机数）：
##   ① 当前没有别的 watch；② `day >= ACCIDENT_MIN_DAY`（8）；③ 他存在、`alive`、是 `res_*`；
##   ④ 他**正在**高风险地点（`ACCIDENT_RISK_PLACES`）；
##   ⑤ 身体虚弱：`energy <= ACCIDENT_ENERGY_MAX`（**只看体力**：饿是另一个系统，S5 不混用）；
##   ⑥ 本局 `population_log` 里**还没有** `die`（每局最多 1 人）；⑦ 开关为 true。
##
## 🔴 顺序即性能：①~⑥ 都是内存判断，**开关读文件排在最后**（B2 P1：热路径别读 8KB config）。
##
## 受伤时：写 watch + `current_activity = "受了伤，起不来"` + 发一条 `system` 警告事件
## （`extra.kind = "accident_warning"`，走公开 `commit_event()` 拿 `event_id`）。
## 🔴 B3 P1-1：**警告事件没落成 ⇒ 什么都不算发生**（不写 activity、不挂 watch）——
##    「玩家没看见前兆却第二天照死」正是 MANUAL Q16 禁止的"无故暴毙"。
##    ⇒ 实现上 `current_activity` 的赋值排在 `commit_event()` **之后**（失败即无副作用）。
## 返回：真的受伤 true；否则 false（无副作用）。
func _maybe_watch_accident(agent_id: String, day: int = -1, cfg: Dictionary = {}) -> bool:
	if not _accident_watch.is_empty():
		return false
	var d: int = day if day >= 0 else get_day()
	if d < ACCIDENT_MIN_DAY:
		return false
	if agent_id == "" or not agent_id.begins_with("res_"):
		return false
	if not _residents.has(agent_id) or not _is_alive(agent_id):
		return false
	var st: Dictionary = ((_residents[agent_id] as Dictionary).get("state", {}) as Dictionary)
	var place := str(st.get("location", ""))
	if not ACCIDENT_RISK_PLACES.has(place):
		return false
	if WorldConfigLoader.as_int(st.get("energy", 100), 100) > ACCIDENT_ENERGY_MAX:
		return false
	for rec_v in _population_log:
		if str((rec_v as Dictionary).get("kind", "")) == "die":
			return false   # 一局最多 1 位（S5 保守）
	if not _accident_auto_enabled(cfg):
		return false
	var nm := str((_residents[agent_id] as Dictionary).get("name", agent_id))
	var reason := ""
	var content := ""
	match place:
		"river_bank":
			reason = "在河边滑了一跤"
			content = "%s 在河边脚下一滑，被人扶了回去，伤得不轻" % nm
		"workshop":
			reason = "在木工坊被倒下的木料压伤了"
			content = "%s 在木工坊被倒下的木料砸中，被抬了回去，伤得不轻" % nm
		_:
			reason = "在%s出了意外" % _place_name_safe(place)
			content = "%s 在%s出了意外，被人扶了回去，伤得不轻" % [nm, _place_name_safe(place)]

	# 🔴 警告事件走**公开** `commit_event()`（它补 event_id；`_commit_event()` 按设计不生成 id）
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["tick"] = get_tick()
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = "system"
	ev["actor_name"] = "系统"
	ev["actor_location"] = place
	ev["target"] = agent_id
	ev["target_name"] = nm
	ev["event_type"] = "system"
	ev["trigger"] = ""
	ev["action"] = ""
	ev["content"] = content
	ev["extra"] = {"kind": "accident_warning", "agent_id": agent_id, "place": place}
	var eid := commit_event(ev)
	if eid == "":
		# B3 P1-1：前兆没落成 ⇒ 什么都不算发生（activity 都不改）
		push_warning("GameState: 受伤警告事件提交失败（%s @ %s）⇒ 取消本次受伤，不挂 watch" % [agent_id, place])
		return false
	# 🔴 W-C97c（B1/B3 P1）：**真冻结** —— 受伤的人不能一边"起不来"一边走回家。
	#   ① 清掉移动目标与旧意图（否则下一 tick 执行器/日程又把他送走）；
	#   ② 世界侧硬闸门 `runtime.incapacitated`（`submit_intent` 直接拒、M3 不再为他花 token）；
	#   ③ 丢掉执行器里已算好的折线（只清实现细节，不改 state —— 位置就停在原地）。
	st["moving_to"] = ""
	st.erase("intention")
	st["current_activity"] = "受了伤，起不来"
	(_residents[agent_id]["runtime"] as Dictionary)["incapacitated"] = true
	if _executor != null:
		_executor.cancel_movement(agent_id)
	_accident_watch = {
		"agent_id": agent_id, "name": nm, "reason": reason,
		"place": place, "watch_day": d, "watch_tick": get_tick(), "event_id": eid,
	}
	return true


## 🔴 W-C97（P8-S5）：**第二天**（两段式的第二段）。有 watch 就让他咽气。
##
## 两道时间闸门（B3 P1-3：没有窗口下限时，23:50 受伤 ⇒ 7 现实秒后就死，"两段式"退化成暴毙）：
##   · `day > watch_day` —— 同一天不死；
##   · `get_tick() - watch_tick >= _accident_hold_ticks()`（**6 游戏小时**，按粒度换算）—— 至少撑过一夜。
## 🔴 闸门没过**不清 watch**（只是"今天还不死"），下次日切再判。
##
## 🔴 W-C97c：开关关掉 ⇒ **解除伤情**（清 watch、`incapacitated=false`、活动="歇过来了"），
##   不是"保留 watch 永远躺着"——否则会在「关了还死」和「永远起不来」之间留一个坑。
##
## 返回：真的死了 true；否则 false。
## 🔴 目标若已被外部移除 / 已不 alive ⇒ 只清 watch，**不补发死亡事件**（人已经"不在"了）。
func _maybe_accident(day: int, cfg: Dictionary = {}) -> bool:
	if _accident_watch.is_empty():
		return false
	if not _accident_auto_enabled(cfg):
		_release_watch("歇过来了")   # 关掉 = 伤好了（不留永久冻结）
		return false
	var wid := str(_accident_watch.get("agent_id", ""))
	if wid == "" or not _residents.has(wid) or not _is_alive(wid):
		_accident_watch = {}
		return false
	for rec_v in _population_log:
		if str((rec_v as Dictionary).get("kind", "")) == "die":
			_accident_watch = {}
			return false   # 一局最多 1 位（幂等：不二次发 die）
	if day <= int(_accident_watch.get("watch_day", -1)):
		return false
	if get_tick() - int(_accident_watch.get("watch_tick", 0)) < _accident_hold_ticks():
		return false
	var reason := str(_accident_watch.get("reason", ""))
	_accident_watch = {}
	return kill_resident(wid, reason)


## 解除伤情：清 watch + 恢复行动（`runtime.incapacitated=false`）+ 写一句可读的活动。
## 只在「开关关掉」时用（死亡路径不走这里 —— 死人不该"恢复行动"）。
func _release_watch(activity: String) -> void:
	var wid := str(_accident_watch.get("agent_id", ""))
	_accident_watch = {}
	if wid == "" or not _residents.has(wid) or not _is_alive(wid):
		return
	var st: Dictionary = ((_residents[wid] as Dictionary).get("state", {}) as Dictionary)
	st["current_activity"] = activity
	((_residents[wid] as Dictionary).get("runtime", {}) as Dictionary)["incapacitated"] = false


## 🔴 W-C95（P8-S4）：日切时判断"要不要有人走"（**确定性**，不许用随机数）。
##
## 四条规则（派单 §1）：
##   ① `day >= LEAVE_MIN_DAY`（5）且**本局还没有过** `leave`（每局最多 1 位）
##   ② 候选人 = 所有 `alive` 的 `res_*`，取**与玩家 familiarity 最低**的那位
##   ③ 该值 **≤ LEAVE_FAMILIARITY_MAX（10）** 才走；> 10 ⇒ 有人惦记，不走
##   ④ **不能和 `arrive` 同一天**（`day > 最近一次 arrive 的 day`）—— 刚来就走，玩家会懵
##
## 🔴 并列时取 `_order` 靠前者 ⇒ 同一日程必得同一结果（可复现）。
func _maybe_leave(day: int) -> void:
	if day < LEAVE_MIN_DAY:
		return
	# ① 每局最多 1 位；④ 记最近一次到来是哪天
	var last_arrive_day := -1
	for rec_v in _population_log:
		var rec: Dictionary = rec_v
		var kind := str(rec.get("kind", ""))
		if kind == "leave":
			return
		if kind == "arrive":
			last_arrive_day = maxi(last_arrive_day, WorldConfigLoader.as_int(rec.get("day", 0), 0))
	if day <= last_arrive_day:
		return
	# ② 🔴 W-C95b：**玩家还没跟任何人说过话 ⇒ 谁都不走**。
	#    病因（S4 交付后自查发现）：默认存档里 10 位居民的 relations **都没有 `player`** ⇒
	#    familiarity 全 0 ⇒ "familiarity ≤ 10" 从第 5 天起**恒真** ⇒ 开局必走一位。
	#    那读起来不是"有人被冷落"，是"陌生人来了又走"，没有人味，而且玩家根本还没开始社交。
	#    语义：**"被冷落"只有在"玩家已经在跟人来往"时才有意义** ⇒ 至少有一位 familiarity > 0。
	var anyone_known := false
	for id_v in _order:
		var id := str(id_v)
		if not _is_alive(id):
			continue
		var rels0: Dictionary = ((_residents[id] as Dictionary).get("relations", {}) as Dictionary)
		if rels0.has(ContractTypes.PLAYER_ID):
			var rel0: Dictionary = rels0[ContractTypes.PLAYER_ID]
			var fam0 := WorldConfigLoader.as_int(rel0.get("familiarity", 0), 0)
			var interacted := WorldConfigLoader.as_int(rel0.get("last_interaction_tick", 0), 0) > 0 \
					or str(rel0.get("last_interaction_event", "")) != ""
			# 🔴 W-C96（2026-11-01 真机抓到）：正常对话对玩家只写互动证据；
			#    契约明确不给 player 写 relation_delta ⇒ familiarity 永远为 0。
			#    因此「已认识」必须承认互动时间戳**或事件 id**（开局 tick=0 的对话也算）。
			if fam0 > 0 or interacted:
				anyone_known = true
				break
	if not anyone_known:
		return
	# ③ 挑"最没人惦记"的那位（`relations` 里没有玩家 = 从不认识 = familiarity 0）
	var pick_id := ""
	var pick_fam := 1 << 20
	for id_v in _order:
		var id := str(id_v)
		if not id.begins_with("res_"):
			continue   # 玩家不许走（他本来也不在 `_order` 里，双保险）
		if not _is_alive(id):
			continue
		# 🔴 W-C97：**受伤待死的人不许"离开"** —— 否则同一件事有两种消失方式，玩家会看到他
		#    在镇口收拾行李、第二天却说他死在河边（自相矛盾）。
		if id == str(_accident_watch.get("agent_id", "")):
			continue
		var rels: Dictionary = ((_residents[id] as Dictionary).get("relations", {}) as Dictionary)
		var fam := 0
		if rels.has(ContractTypes.PLAYER_ID):
			fam = WorldConfigLoader.as_int(
					((rels[ContractTypes.PLAYER_ID] as Dictionary).get("familiarity", 0)), 0)
		if fam < pick_fam:
			pick_fam = fam
			pick_id = id
	if pick_id == "":
		return
	# ③ 门槛：> 10 ⇒ 有人惦记
	if pick_fam > LEAVE_FAMILIARITY_MAX:
		return
	remove_resident(pick_id, "在镇上待不下去")


func _rollover_day(day: int) -> void:
	# 跨天：清掉"正在跟谁说话"和忙时标记（对话不会跨天）
	for id in _order:
		_residents[id]["runtime"]["conversation_partner"] = ""
		_residents[id]["state"]["busy_until_tick"] = 0
	_settle_crops_on_new_day()
	# W-C82（P7 切片④）：夜里的偷菜 —— 跨天结算（"第二天你才发现"）
	_steal_on_new_day()
	# 🔴 `W-C94`（P8-S3b）：**这里不再调 `_maybe_arrive(day)`**。
	#    理由 = 架构红线：「新居民由 LLM 生成」属**认知层**的事，M2 不许知道 LLM。
	#    ⇒ 到来改由 **M3 驱动**（`AgentManager._maybe_request_arrival()`）：
	#       先看 `user://newcomer_cache.json`（生成过就直接复用），没有才发一次 LLM 请求，
	#       失败才降级回 `config/newcomer_pool.json`。
	#    ⚠️ `_maybe_arrive()` **函数保留**：`W93-1~4` 仍在直接调它（那是"池子路径"的单元判据），
	#       而且它是 LLM 失败时的**降级实现参考**。
	# 🔴 W-C95（P8-S4）：**走了的人先算（在注入种子之前）** —— 顺序有语义：
	#    "今天谁不在镇上"必须先于"今天发生了什么"确定，否则种子可能点到一个已经要走的人。
	# 🔴 W-C97（P8-S5）：**昨天受了伤的人，今天先算生死** —— 顺序有语义：
	#    ① 死亡必须先于离开判定：死了的人不能再以"离开"的方式消失（同一天不该走两位）；
	#    ② 也只有"没有死亡"时，才轮到 `_maybe_leave()` 挑人。
	var died := _maybe_accident(day)
	if not died:
		_maybe_leave(day)
	_inject_seed(day)


func _inject_seed(day: int) -> void:
	if _seeds == null or _seeds.count() == 0:
		push_warning("GameState: 种子池为空（seed_events.json 读不到？），跳过当日种子注入")
		return
	var prev := str(_daily_seed.get("id", ""))
	var picked: Dictionary = _seeds.draw_for_day(day, prev)
	if picked.is_empty():
		return
	_daily_seed = picked

	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["event_id"] = _next_event_id()
	ev["tick"] = get_tick()
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = "system"
	ev["actor_name"] = "系统"
	ev["event_type"] = "seed"
	ev["trigger"] = ""
	ev["caused_by"] = ""
	ev["target"] = ""
	ev["target_name"] = ""
	ev["content"] = str(picked.get("desc", ""))
	ev["extra"] = {
		"seed_id": str(picked.get("id", "")),
		"seed_category": str(picked.get("category", "")),
	}
	_commit_event(ev)

	seed_injected.emit(_daily_seed.duplicate(true))


# ============================================================
# I-World · 时间读取（委托给 WorldClock —— 换算只在那一个文件里）
# ============================================================

func get_tick() -> int:
	if WorldClock == null:
		return 0
	return WorldClock.get_tick()


func get_day() -> int:
	if WorldClock == null:
		return 1
	return WorldClock.get_day()


func get_game_seconds() -> int:
	if WorldClock == null:
		return 0
	return WorldClock.get_game_seconds()


func get_game_time_string() -> String:
	if WorldClock == null:
		return ContractTypes.game_seconds_to_time_string(0)
	return WorldClock.get_game_time_string()


func get_tick_granularity_sec() -> int:
	if WorldClock == null:
		return ContractTypes.TICK_GRANULARITY_DEFAULT
	return WorldClock.get_tick_granularity_sec()


# ============================================================
# I-World · 世界读取
# ============================================================

func get_world_snapshot() -> Dictionary:
	_ensure_ready()
	var out_residents: Array = []
	for id in _order:
		# 🔴 W-C95：离开/死亡的人**不进快照**（表现层照着快照画 ⇒ 否则画出一个幽灵）
		if not _is_alive(str(id)):
			continue
		var r: Dictionary = _residents[id]
		var st: Dictionary = r["state"]
		# 🔴 W-C97b（B3 P1-2）：**受伤状态以 watch 为唯一真相**。
		#    `current_activity` 下一次落意图（`IntentExecutor` 写"赶路/干活"）就被覆盖，
		#    玩家会看到"受了伤，起不来"的人在走路。快照这一层强制输出，读档后也自动恢复可见。
		var act := str(st["current_activity"])
		if str(id) == str(_accident_watch.get("agent_id", "")):
			act = "受了伤，起不来"
		out_residents.append({
			"id": str(r["id"]),
			"name": str(r["name"]),
			"position": (st["position"] as Array).duplicate(),
			"location": str(st["location"]),
			"activity": act,
			"mood": str(st["mood"]),
			# 🔴 thinking 恒 false：它的唯一数据来源是 runtime.waiting_llm，
			#    而那个字段在四层架构下没有写入路径（M2 不知道 LLM，M3 不能直接改状态）。
			#    已申请从契约 §6 删除；在契约改掉之前先保留这个键，免得 M4 读到空值崩掉。
			#    M4 画"思考中…"请改用 I-Agent.agent_thinking 信号（契约 §5 本来就这么写）。
			"thinking": false,
		})

	var dialogue_active: Dictionary = {}
	for id in _order:
		var partner := str(_residents[id]["runtime"].get("conversation_partner", ""))
		if partner != "":
			dialogue_active[id] = partner

	return {
		"tick": get_tick(),
		"day": get_day(),
		"game_seconds": get_game_seconds(),
		"game_time": get_game_time_string(),
		"speed": get_speed(),
		"offline_mode": _offline,
		"tick_granularity_sec": get_tick_granularity_sec(),
		"daily_seed": _daily_seed.duplicate(true),
		"places": _graph.all_places_minimal(),
		"residents": out_residents,
		"dialogue_active": dialogue_active,
	}


func get_daily_seed() -> Dictionary:
	return _daily_seed.duplicate(true)


func get_speed() -> int:
	if WorldClock == null:
		return 1
	return WorldClock.get_speed()


func is_offline_mode() -> bool:
	return _offline


# ============================================================
# I-World · 居民与地点读取（全部返回深拷贝）
# ============================================================

func get_resident(agent_id: String) -> Dictionary:
	_ensure_ready()
	if not _residents.has(agent_id):
		return {}
	return (_residents[agent_id] as Dictionary).duplicate(true)


## 🔴 退出原因诊断（2026-10-24，用户报"游戏突然关了"）：窗口关闭走这里（**正常退出路径**）；
##    若日志里**没有**这一行而进程没了 ⇒ 崩溃/被杀（另查）。
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		print("[exit] 收到窗口关闭请求（WM_CLOSE）tick=%d —— 正常退出路径" % get_tick())


## 🔴 W-C95（P8-S4）：某位居民**还在不在镇上**（老档没有 `alive` 键 ⇒ 视为 true）。
##    离开/死亡后 `_residents` 里**仍有他**（档案），只是 `alive=false` ⇒ 读视图一律按这个筛。
func _is_alive(id: String) -> bool:
	if not _residents.has(id):
		return false
	var st: Dictionary = ((_residents[id] as Dictionary).get("state", {}) as Dictionary)
	return bool(st.get("alive", true))


## 🔴 W-C95：**只返回还在镇上的人**（离开/死亡的不在里面）。
##    理由：① M3 的 `_sync_roster()` 用它决定"要不要建 agent" —— 走了的人不该再被建；
##         ② 快照 / 邻近 / prompt 视图都从名册出发 ⇒ 一处筛掉，处处不再出幽灵。
##    ⚠️ 想让"他曾是谁"还能查到 ⇒ 走 `get_resident(id)`（**不筛 alive**）。
func get_all_resident_ids() -> PackedStringArray:
	_ensure_ready()
	var out := PackedStringArray()
	for id in _order:
		if _is_alive(str(id)):
			out.append(str(id))
	return out


## 🔴 M3 组装 prompt 专用视图。**不含 runtime 子树**（契约 §2 硬规定）。
## 自然语言化（"有点饿，心情平静"）是 M3 的职责，M2 只给原始状态。
func get_agent_view(agent_id: String) -> Dictionary:
	_ensure_ready()
	if not _residents.has(agent_id):
		return {}
	var r: Dictionary = _residents[agent_id]
	var st: Dictionary = r["state"]
	var loc := str(st["location"])

	# 🔴 W-C29（2026-10-04）：每个条目另带 `distance_tiles`（int，**格**，`round` 取整），
	#    语义 = 该条目到 **me** 的直线距离。契约 `接口定义.md §2.9` 三条硬约束：
	#      ① 单位 = **格**（与 `get_nearby_agents(id, radius)` 的 radius 同口径）；
	#      ② 🔴 **字段缺席 = 距离未知** —— 消费方唯一判据是 `.has("distance_tiles")`，
	#         **禁止** `.get("distance_tiles", 0)`（那会把"不知道他在哪"变成"就贴着我"）；
	#      ③ 两个实现**同形状**（`GameState` **与** `MockWorldState`）。
	#    ⚠️ `my_pos` 与对方居民位置**都是格** ⇒ 直接相减，**不换算**。
	var my_pos: Array = st["position"]
	var others: Array = []
	for id in _order:
		if id == agent_id:
			continue
		# 🔴 W-C95：离开/死亡的人**不出现在别人的视野/prompt 里**
		if not _is_alive(str(id)):
			continue
		# 🔴 P1：**居民条目形状不动**（仍是 `{id, name}`）—— 契约 2026-10-04 更正版
		#    明写「`get_agent_view(me).others` 元素是字典 `{id, name}`，**玩家**才加 `is_player`」。
		#    别顺手给居民也补一个 `is_player: false`：那会改动既有形状，且 `has("is_player")`
		#    这种写法会把居民误判成玩家。
		#    🔴 W-C29：另加 `distance_tiles`（居民位置与我的一样是**格** ⇒ 直接算，见上）。
		others.append({
			"id": id,
			"name": str(_residents[id]["name"]),
			"distance_tiles": _tile_distance(my_pos, _residents[id]["state"]["position"]),
		})
	# 🔴 P1：玩家**不是**居民 ⇒ 不在 `_order` 里，所以这一行是**唯一**让他进
	#    `others` 的地方（派单 §2-②：「others 含玩家，但遍历全部居民的地方不许含」）。
	#    形状照契约 IWorld.gd（2026-10-04 更正版）：玩家条目**必须带** `is_player`。
	#    ⚠️ **无条件追加**：契约没写"位置未就绪就不出现"。位置未就绪由
	#    `get_player_position()` 返 `[]` 表达，消费方据此判断"看不见玩家"。
	#    🔴 W-C29：`distance_tiles` **按位置是否就绪决定加不加** ——
	#       玩家位置未就绪（`_player_tile_pos()` 返 `[]`）⇒ **键不出现**（= 未知，
	#       正是契约硬约束②；**不是** `0`/`-1`/`null`）；
	#       就绪 ⇒ 加上。`_player_tile_pos()` 已封装"像素 ÷ `_tile_px`"
	#       （契约硬约束①：**消费方不许自己再换一次**）。
	var p_entry: Dictionary = {
		"id": ContractTypes.PLAYER_ID,
		"name": ContractTypes.PLAYER_DISPLAY_NAME,
		"is_player": true,
	}
	var my_tile_player := _player_tile_pos()
	if my_tile_player.size() == 2:
		p_entry["distance_tiles"] = _tile_distance(my_pos, my_tile_player)
		# 🔴 W-C77e（L2-b）：玩家**所在地点** —— M3 层次1 的 follow_player 规则据此维持跟随。
		#    未就绪 / 坐标落在任何地点之外 ⇒ 键不出现（与 distance_tiles 同一约定：未知 = 键不存在）。
		var p_loc := _player_place()
		if p_loc != "":
			p_entry["location"] = p_loc
	others.append(p_entry)

	var sched: Dictionary = r.get("schedule", {})
	var blocks: Array = sched.get("blocks", [])
	var idx := WorldConfigLoader.as_int(sched.get("current_index", -1), -1)
	var cur_block: Dictionary = {}
	var next_block: Dictionary = {}
	if idx >= 0 and idx < blocks.size():
		var b: Dictionary = blocks[idx]
		cur_block = {"activity": str(b["activity"]), "place": str(b["place"])}
	if idx + 1 >= 0 and idx + 1 < blocks.size():
		var nb: Dictionary = blocks[idx + 1]
		next_block = {"activity": str(nb["activity"]), "place": str(nb["place"])}

	return {
		"agent_id": agent_id,
		"name": str(r["name"]),
		"persona_lines": str((r["personality"] as Dictionary).get("lines", "")),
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
			"tick": get_tick(),
			"day": get_day(),
			"game_seconds": get_game_seconds(),
			"game_time": get_game_time_string(),
		},
		"daily_seed": _daily_seed.duplicate(true),
		"schedule": {"current_block": cur_block, "next_block": next_block},
		"places_index": _places_index(),
		"residents_index": others,
	}


func _places_index() -> Array:
	var out: Array = []
	for pid in _graph.all_place_ids():
		out.append({"id": str(pid), "name": _graph.place_name(str(pid))})
	return out


## 两个**格**坐标之间的直线距离（`distance_tiles` 的**唯一**计算口径）。
## 🔴 W-C29：入参**必须都是格** —— 居民 `state.position` 本就是格；
##    玩家位置是**像素**，必须先经 `_player_tile_pos()` 换算成格再传进来
##    （本函数**不做**像素→格的换算，换算只有 `_player_tile_pos()` 一处）。
##    `round` 取整（契约：`round(sqrt(dx*dx + dy*dy))`，单位格）。
func _tile_distance(a: Array, b: Array) -> int:
	var dx := int(a[0]) - int(b[0])
	var dy := int(a[1]) - int(b[1])
	return int(round(sqrt(float(dx * dx + dy * dy))))


## 半径 radius（**格**）内的其他居民 id，不含自己。
##
## 🔴 P1（2026-10-04）：**返回元素仍是 String**（玩家 = `ContractTypes.PLAYER_ID`）。
##    契约 2026-10-04 更正版明写本方法「元素是 **id 字符串**，**不许**改成字典」。
##    为什么这条不能动：两个现有消费方按字符串用（`TriggerJudge.judge_t5` 的
##    `str(oid)`、`AgentManager` 的 `ids.append(str(id))`）⇒ 改成字典会被 `str()`
##    转成**垃圾串**，**不报编译错**，而是让 **T5 永不触发 / 旁听全部被跳过** = 静默假绿。
##    ⇒ 消费方想认出玩家 = 比 `ContractTypes.PLAYER_ID`（**唯一来源，不是魔串**）。
##    ⇒ 验收 **E-7** 就守这条形状不变（改成字典必须报红）。
##    ⚠️ 玩家位置是**像素**，而本方法的 `radius` 与居民 `state.position` 是**格**
##       （`places.json._coord_note`：rect 单位是格）⇒ 比距离前先把玩家像素 ÷ `_tile_px`。
func get_nearby_agents(agent_id: String, radius: int) -> Array:
	_ensure_ready()
	if not _residents.has(agent_id):
		return []
	var my_pos: Array = _residents[agent_id]["state"]["position"]
	var out: Array = []
	for id in _order:
		if id == agent_id:
			continue
		# 🔴 W-C95：离开/死亡的人不算"附近的人"（否则 T5/T3 会对着空位触发）
		if not _is_alive(str(id)):
			continue
		var pos: Array = _residents[id]["state"]["position"]
		var dx := int(pos[0]) - int(my_pos[0])
		var dy := int(pos[1]) - int(my_pos[1])
		if sqrt(float(dx * dx + dy * dy)) <= float(radius):
			out.append(id)
	# 🔴 P1：玩家也在候选里（派单 §1「`get_nearby_agents(id, R)` 的候选里追加玩家
	#    （若在半径内）」）。⚠️ 与 `others` 的"无条件"不同：**这里必须要位置** ——
	#    半径判据依赖坐标，位置未就绪（`[]`）就没有"在不在半径内"可言 ⇒ 不追加。
	var pt := _player_tile_pos()
	if pt.size() == 2:
		var pdx := int(pt[0]) - int(my_pos[0])
		var pdy := int(pt[1]) - int(my_pos[1])
		if sqrt(float(pdx * pdx + pdy * pdy)) <= float(radius):
			out.append(ContractTypes.PLAYER_ID)
	return out


func get_place(place_id: String) -> Dictionary:
	_ensure_ready()
	return _graph.get_place(place_id)


## 🔴 W-C85：玩家格坐标的公开入口（M4 此前调私有 `_player_tile_pos()`）。
func get_player_tile_pos() -> Array:
	_ensure_ready()
	return _player_tile_pos()


## 🔴 W-C92（P8-S2）：发一条**人口事件**（到来 / 离开 / 死亡）并记入人口史。
##
## kind ∈ `arrive` / `leave` / `die`；reason 是给玩家看的短因（"投亲"/"待不下去"/"意外"）。
## 🔴 **必须走公开 `commit_event()`** —— 它补 `event_id`，否则去重与日志都空转（W-C89 同族坑）。
func emit_population_event(kind: String, agent_id: String, display_name: String, reason: String) -> String:
	if not ["arrive", "leave", "die"].has(kind):
		push_warning("GameState: 未知 population kind「%s」" % kind)
		return ""
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["tick"] = get_tick()
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = agent_id
	ev["actor_name"] = display_name
	var st: Dictionary = (_residents.get(agent_id, {}) as Dictionary).get("state", {})
	ev["actor_location"] = str((st as Dictionary).get("location", "")) if st is Dictionary else ""
	ev["target"] = agent_id
	ev["target_name"] = display_name
	ev["event_type"] = "population"
	ev["trigger"] = ""
	ev["action"] = ""
	ev["content"] = _population_text(kind, display_name, reason)
	ev["extra"] = {"kind": kind, "reason": reason}
	var eid := commit_event(ev)
	if eid != "":
		_population_log.append({"day": get_day(), "tick": get_tick(), "kind": kind,
				"agent_id": agent_id, "name": display_name, "reason": reason,
				"event_id": eid})
	return eid


func _population_text(kind: String, name: String, reason: String) -> String:
	var why := ("（%s）" % reason) if reason != "" else ""
	match kind:
		"arrive":
			return "%s 搬来了青云镇%s" % [name, why]
		"leave":
			return "%s 在镇口站了半天，没人来送，收拾东西走了%s" % [name, why]
		"die":
			# 🔴 W-C97：死亡必须是**意外**（落水/坍塌/伤病），不许写成"自己走了"
			return ("%s %s，没能撑到天亮" % [name, reason]) if reason != "" \
					else "%s 出了意外，没能撑到天亮" % name
	return "%s 的去向变了%s" % [name, why]


## 人口变动史（**只读副本**；验收与 UI 用）。
func get_population_log() -> Array:
	return _population_log.duplicate(true)


## 🔴 W-C85：地格表的**只读快照**（表现层画地格用；拿副本，防它改世界）。
func get_tiles_snapshot() -> Dictionary:
	_ensure_ready()
	return _tiles.duplicate(true)


## 🔴 W-C85：`_tile_px` 的公开只读入口（M4 此前直接读私有字段，违反契约边界）。
func get_tile_px() -> int:
	_ensure_ready()
	return _tile_px


func get_place_at(position: Vector2i) -> String:
	_ensure_ready()
	return _graph.get_place_at(position)


func find_path(from_place: String, to_place: String) -> PackedStringArray:
	_ensure_ready()
	return _graph.find_path(from_place, to_place)


# ============================================================
# I-World · 写入（唯一入口）
# ============================================================

## 提交单个 Intent。校验通过 → 落成事件并返回 event_id；失败 → 返回 "" 并打 WARNING。
## 🔴 不抛异常、不崩溃（契约 §2.4）。
func submit_intent(intent: Dictionary) -> String:
	_ensure_ready()
	if intent.is_empty():
		push_warning("GameState.submit_intent: 收到空 Intent，已拒绝")
		return ""
	# 🔴 W-C97c：**受伤倒下 = 身体起不来** —— 世界侧硬闸门。
	#    不落事件、不改状态；M3 侧另有"不跑决策"的省钱闸门（`ResidentAgent.on_tick`）。
	var who := str(intent.get("agent_id", ""))
	if _residents.has(who) \
			and bool(((_residents[who] as Dictionary).get("runtime", {}) as Dictionary)
					.get("incapacitated", false)):
		push_warning("GameState.submit_intent: %s 受了伤起不来，Intent 被拒（type=%s）"
			% [who, str(intent.get("type", ""))])
		return ""

	var result: Dictionary = _executor.execute(intent, _residents, _make_ctx())
	if not bool(result.get("ok", false)):
		push_warning("GameState.submit_intent 拒绝：%s（intent_id=%s, type=%s, actor=%s）" % [
			str(result.get("error", "")),
			str(intent.get("intent_id", "")),
			str(intent.get("type", "")),
			str(intent.get("agent_id", "")),
		])
		return ""

	var ev: Dictionary = result["event"]
	ev["event_id"] = _next_event_id()
	var event_id := _commit_event(ev)
	if event_id == "":
		return ""

	var agent_id := str(intent.get("agent_id", ""))
	if _residents.has(agent_id):
		_residents[agent_id]["runtime"]["last_intent"] = str(intent.get("intent_id", ""))
		# 🔴 W-C98 同源修（2026-11-03，M2）：**`eat` 的减饥饿必须写回内部精度 `_hunger`**。
		#    `IntentExecutor` 只改 `state["hunger"]`（int），而 `_apply_needs()` 每 tick
		#    用 `_hunger`（float，唯一权威）回写 `state["hunger"]` ⇒ 不写回就等于
		#    **吃了不饱**：修好 W-C98 的阈值后，真机表现为「每 tick 吃一口、饿度恒 100」
		#    （13500 tick 内 136925 条 eat 事件）。
		#    ⚠️ 只同步 `eat` 这一种动作（全库唯一写生理字段的 Intent 分支，见 grep 结果）。
		if str(intent.get("type", "")) == "eat" and _hunger.has(agent_id):
			_hunger[agent_id] = float(WorldConfigLoader.clamp_int(
					WorldConfigLoader.as_int((_residents[agent_id]["state"] as Dictionary)
							.get("hunger", 0), 0), 0, 100))
		# 回填关系索引里的 last_interaction_event（契约 §14 有这两个字段）
		var target := str(intent.get("target", ""))
		var rels: Dictionary = _residents[agent_id].get("relations", {})
		if target != "" and rels.has(target):
			(rels[target] as Dictionary)["last_interaction_event"] = event_id

	return event_id


## 批量提交。返回数组顺序与输入一一对应，失败的为 ""。
func submit_intents(intents: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for it in intents:
		if it is Dictionary:
			out.append(submit_intent(it))
		else:
			out.append("")
	return out


# ============================================================
# I-World · 玩家输入落点
# ============================================================

## payload = {"type": "dialogue", "target_agent_id": String, "text": String}
## 🔴 text 不做任何预设范围限制（用户已确认"干预完全自由"）。
func submit_player_input(payload: Dictionary) -> void:
	_ensure_ready()
	var ptype := WorldConfigLoader.as_string(payload.get("type", ""), "")
	var target := WorldConfigLoader.as_string(payload.get("target_agent_id", ""), "")
	var text := str(payload.get("text", ""))

	if ptype != "dialogue":
		push_warning("GameState.submit_player_input: 暂不支持的输入类型「%s」，已忽略" % ptype)
		return
	if not _residents.has(target):
		# 契约 §6.1：target_agent_id 不存在则忽略
		push_warning("GameState.submit_player_input: 未知居民「%s」，已忽略" % target)
		return
	if text.strip_edges() == "":
		push_warning("GameState.submit_player_input: 文本为空，已忽略")
		return

	# 记一条事件：玩家输入是 T1 的链根（日志schema §2.3：T1_player 是链根）。
	# 用 actor=PLAYER_ID 而不是 "system" —— 它不是系统事件，是玩家行为，
	# 标成 system 会让"这次对话是谁挑起的"查不出来。
	# 🔴 用常量不写字面量：`ContractTypes.PLAYER_ID` 是「玩家 id」的唯一来源，
	#    同一个概念两份写法 = 新漂移源。
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["event_id"] = _next_event_id()
	ev["tick"] = get_tick()
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = ContractTypes.PLAYER_ID
	# 🔴 显示名同样用常量不写字面量：`ContractTypes.PLAYER_DISPLAY_NAME` 是「玩家显示名」的唯一来源
	#    （M2/M3 都要用它 —— 所以它住在**契约层**，不是某个模块里）。两份写法 = 新漂移源。
	ev["actor_name"] = ContractTypes.PLAYER_DISPLAY_NAME
	ev["event_type"] = "dialogue"
	ev["trigger"] = "T1_player"
	ev["caused_by"] = ""
	ev["target"] = target
	ev["target_name"] = str(_residents[target]["name"])
	ev["content"] = text
	ev["extra"] = {"player_input": true}
	_commit_event(ev)

	player_input_received.emit({
		"type": "dialogue",
		"target_agent_id": target,
		"text": text,
		# 🔴 2026-10-03（M0 · caused_by 生产路径）：把**本玩家事件的 event_id** 一并广播。
		#    用途：M3 收到的居民**回应**要填 `caused_by = 本 id`（日志schema §3.1 第 2 行）。
		#    ⚠️ 本事件（T1_player）自己是链根（`caused_by == ""`，§4.1）—— 别混淆两者。
		#    契约同步：`docs/契约/接口定义.md` §6.1 payload 表 + `IAgent.receive_player_dialogue()` 第 2 参。
		"event_id": str(ev["event_id"]),
	})


# ============================================================
# I-World · 玩家位置（P1「乙」第 1 步 · 2026-10-04）
# ============================================================
# 🔴 玩家是**独立实体**，不是第 11 个居民 —— 它的状态**不进** `_residents` / `_order`。
#    理由（派单 §2-①）：一进 `_residents`，所有"遍历全部居民"的循环（护栏 `居民数`、
#    `agent_count` 断言、L2 的 `min_actors`、存档）就**自动**把它算进去 ⇒ 全是副作用。

## 玩家在世界里的位置 `[x, y]`（**浮点**世界像素；契约 `IWorld.gd:131`）。
##
## 🔴 `W-C66`：口径 = **浮点像素** —— **存储/读写都不取整**（丢小数会让玩家斜向慢
##    15%、且随帧率变化），取整**只**发生在"格换算/比对"（见 `_player_tile_pos()` 的显式 `int()`）。
##
## 🔴 **未就绪时必须返回 `[]`，不许返回 `[0,0]`** —— `[0,0]` 会被消费方当成
##    "玩家站在地图左上角"（派单 E-6 专守这条）。
##    未就绪 = `build_world()` 之后还没人调过 `set_player_position()`（M4 尚未启动）。
func get_player_position() -> Array:
	_ensure_ready()
	# 深拷贝：外部改返回值不许影响内部状态（与本类其它读取接口同口径）
	return _player_position.duplicate()


## 由 **M4 表现层**写入玩家位置（方向合法：L4 表现 → L3 世界）。
##
## 🔴 **边界夹取在这里做**（契约 `IWorld.gd:141-142` 明写"实现方负责"）——
##    **不许表现层再夹一次**（两处夹取 = 两套口径）。
##    口径：像素是 0-based ⇒ 合法范围 `[0, W*T - 1]`，**上界要 -1**（`.x` 本身已是 `W*T`）。
##    🔴 `W-C66`：夹取用 `clampf`（**浮点**），**不 `int()` 截断**（截断 = 每帧丢小数）。
##
## 非法输入（不是 2 个元素）**忽略并告警、不改状态** —— 与本类其它写入口同风格。
func set_player_position(pos: Array) -> void:
	_ensure_ready()
	if pos.size() != 2:
		push_warning("GameState.set_player_position: 期望 [x, y]（世界像素），收到 %s，已忽略" % str(pos))
		return
	# 🔴 `W-C66`：浮点像素，读写**不取整**。
	_player_position = [
		clampf(float(pos[0]), 0.0, float(_map_px.x - 1)),
		clampf(float(pos[1]), 0.0, float(_map_px.y - 1)),
	]


## 🔴 玩家位置（**浮点**像素）→ 格。供 `get_nearby_agents` 与玩家比距离用。
##    🔴 `W-C66`：**取整只在这里**（`int()` 属"格换算"口径，不是存储口径）——
##    故 `distance_tiles` / T5 / T10 判据**不受浮点口径影响**（换算口径一字未改）。
##    玩家位置未就绪（`[]`）时返回 `[]` —— 调用方据此跳过玩家。
func _player_tile_pos() -> Array:
	if _player_position.size() != 2:
		return []
	return [
		int(_player_position[0]) / _tile_px,
		int(_player_position[1]) / _tile_px,
	]


# ============================================================
# I-World · 控制
# ============================================================

func set_speed(speed: int) -> void:
	if WorldClock == null:
		return
	WorldClock.set_speed(speed)


func set_offline_mode(offline: bool) -> void:
	if _offline == offline:
		return
	_offline = offline
	offline_mode_changed.emit(_offline)


# ============================================================
# 非契约辅助（给 M3/M4 与验收用，不在 I-World 契约里）
# ============================================================

## 拿 I-World 实现。M3 的 setup(config, world) 可以直接传返回值。
func get_world() -> IWorld:
	return self


## 事件日志开关/路径。验收时把它指到别处，免得把真实日志刷脏。
func set_event_log_path(path: String) -> void:
	event_log_path = path
	if _log != null:
		_log.set_path(path)


func event_log() -> EventLog:
	return _log


func place_graph() -> PlaceGraph:
	return _graph


## 当前是否已装配完毕
func is_built() -> bool:
	return _built


# ============================================================
# 存档（REQ-030「最简存档 · 单档位」）—— 非契约辅助
# ============================================================
# 🔴 为什么在 GameState 而不是别处：`REQ-030` 要存的就是 `GameState` 的状态。
#    ⚠️ **契约 `IWorld` 里没有存档接口** ⇒ 这几个方法是**非契约辅助**（同
#    `get_world()` / `set_event_log_path()`）。若 M0 后来要立契约，序列化逻辑可直接复用。
#
# 🔴 范围（`W-C16`）：居民状态 / 关系 / 日程进度 / 时钟 + **玩家位置（P1）**。
#    🔴 **不含事件日志** —— 那是纯开发用且 append-only（W-C16 明文）。
#    ⚠️ **记忆不在 M2 手里**（M3 的 MemoryStore）⇒ 这里只**留 `memory` 空键**，
#       由编排层（M4 / 将来的存档管理器）落盘前填。M2 既读不到也不许碰它。
#
# 🔴 为什么要和 P1 一起做（派单 §2-③）：玩家位置是 `GameState` 的一部分 ⇒
#    存档**必须含它**；两件事动的是**同一处序列化** ⇒ 分开做 = 两次契约变更窗口。

const SAVE_PATH_DEFAULT := "user://saves/slot1.json"
const SAVE_FORMAT := "qingyun_town_save"
const SAVE_VERSION := 1


## 导出可 JSON 序列化的世界状态。**玩家位置在这里进来**（P1）。
func export_state() -> Dictionary:
	_ensure_ready()
	var residents_out: Dictionary = {}
	for id in _order:
		residents_out[id] = (_residents[id] as Dictionary).duplicate(true)
	return {
		"format": SAVE_FORMAT,
		"version": SAVE_VERSION,
		# tick 是**唯一**的时间状态（`WorldClock.get_day()` / `get_game_seconds()`
		# 全由它派生）⇒ 存一个 int 就能完整还原时间线。
		"tick": get_tick(),
		"world": {
			"event_seq": _event_seq,
			"offline": _offline,
			"current_day": _current_day,
			"daily_seed": _daily_seed.duplicate(true),
			"order": Array(_order),
			# 居民整份存（含 relations / schedule / runtime）——
			# 契约 §2 的 ResidentState 就是 GameState 的权威状态。
			"residents": residents_out,
			# 内部 float 精度（`state.hunger/energy` 是 int，这两位才是真精度）
			"hunger": _hunger.duplicate(),
			"energy": _energy.duplicate(),
			# 🔴 P1：玩家位置（像素）。空数组 = 未就绪，照原样存。
			"player_position": _player_position.duplicate(),
			# 🔴 W-C78（P5）：地格对象表 / 钱 / 背包（老档无此三键 ⇒ import 走缺省）
			"tiles": _tiles.duplicate(true),
			"player_money": _player_money,
			"player_inventory": _player_inventory.duplicate(true),
			# 🔴 W-C92：人口变动史（读档后仍能追溯）
			"population_log": _population_log.duplicate(true),
			# 🔴 W-C97：受伤待死的观察记录（老档缺此键 ⇒ `{}`，不影响读档）
			"accident_watch": _accident_watch.duplicate(true),
		},
		# 🔴 留位给 M3 的记忆（M2 不填，见本段头注释）
		"memory": {},
	}


## 从 `export_state()` 的结构恢复。成功 true；格式/版本不对 → false（**不改状态**）。
func import_state(data: Dictionary) -> bool:
	_ensure_ready()
	var fmt := WorldConfigLoader.as_string(data.get("format", ""), "")
	if fmt != SAVE_FORMAT:
		push_warning("GameState.import_state: 不是本作的存档（format=「%s」），已拒绝" % fmt)
		return false
	var ver := WorldConfigLoader.as_int(data.get("version", 0), 0)
	if ver < 1 or ver > SAVE_VERSION:
		push_warning("GameState.import_state: 存档版本 %d 不受支持（本版支持 1..%d），已拒绝"
			% [ver, SAVE_VERSION])
		return false

	var w := WorldConfigLoader.as_dict(data.get("world", {}))

	# 🔴 W-C78（P5）：地格表 / 钱 / 背包 —— **老档缺键 = 缺省**（tiles 空 / money 500 / inventory 空）。
	_tiles.clear()
	var tiles_raw := WorldConfigLoader.as_dict(w.get("tiles", {}))
	for tk in tiles_raw.keys():
		var tv: Variant = tiles_raw[tk]
		if tv is Dictionary and str((tv as Dictionary).get("kind", "")) != "":
			_tiles[str(tk)] = (tv as Dictionary).duplicate(true)
	_player_money = WorldConfigLoader.as_int(w.get("player_money", 500), 500)
	_player_inventory = WorldConfigLoader.as_dict(w.get("player_inventory", {})).duplicate(true)
	# 🔴 W-C92：老档缺此键 ⇒ 空史（不影响读档）
	_population_log = (w.get("population_log", []) as Array).duplicate(true)
	# 🔴 W-C97：受伤待死的观察记录（老档缺此键 ⇒ 空 = 没人受伤；深拷贝防外部改到内部）
	_accident_watch = WorldConfigLoader.as_dict(w.get("accident_watch", {})).duplicate(true)

	# ---- 居民：以**存档为准**整份替换（顺序也照存档）----
	var residents_raw := WorldConfigLoader.as_dict(w.get("residents", {}))
	var new_residents: Dictionary = {}
	var new_order := PackedStringArray()
	var skipped := 0
	for raw_id in WorldConfigLoader.as_array(w.get("order", [])):
		var id := str(raw_id)
		if not residents_raw.has(id) or not (residents_raw[id] is Dictionary):
			skipped += 1
			continue
		var r: Dictionary = residents_raw[id]
		if not r.has("state") or not (r["state"] is Dictionary):
			skipped += 1
			continue
		_normalize_resident(r)
		new_residents[id] = r
		new_order.append(id)
	if skipped > 0:
		push_warning("GameState.import_state: 存档里有 %d 位居民记录缺失/不完整，已跳过" % skipped)
	if new_order.size() == 0:
		push_warning("GameState.import_state: 存档里一个可用居民都没有，已拒绝")
		return false
	_residents = new_residents
	_order = new_order
	# 🔴 W-C48③：**移动进度不入存档**（它是实现细节，契约只认 `moving_to`）⇒
	#    读档时必须丢弃旧进度。不清的话会拿"存盘前的路径"去推"读回来的位置" = 位置跳变。
	#    读档后 `moving_to` 若仍非空，由 `advance_movement()` 的**自愈分支**
	#    就地重算一次路径接着走 —— 所以"往返无损"（`moving_to` 原样恢复）与
	#    "不会永久卡在移动中"两件事同时满足。
	if _executor != null:
		_executor.clear_moves()

	# ---- 居民内部精度（缺了就退回 state 的 int 值）----
	var hunger_raw := WorldConfigLoader.as_dict(w.get("hunger", {}))
	var energy_raw := WorldConfigLoader.as_dict(w.get("energy", {}))
	_hunger = {}
	_energy = {}
	for id in _order:
		var st: Dictionary = _residents[id]["state"]
		_hunger[id] = WorldConfigLoader.as_float(
			hunger_raw.get(id, st.get("hunger", 40)), float(WorldConfigLoader.as_int(st.get("hunger", 40), 40)))
		_energy[id] = WorldConfigLoader.as_float(
			energy_raw.get(id, st.get("energy", 70)), float(WorldConfigLoader.as_int(st.get("energy", 70), 70)))

	# ---- 其余世界状态 ----
	_event_seq = WorldConfigLoader.as_int(w.get("event_seq", 0), 0)
	_offline = bool(w.get("offline", false))
	_current_day = WorldConfigLoader.as_int(w.get("current_day", 1), 1)
	_daily_seed = WorldConfigLoader.as_dict(w.get("daily_seed", {}))

	# 🔴 P1：玩家位置。先复位成"未就绪"，再用**同一个** `set_player_position()`
	#    夹一遍（不另写夹取 —— 两处夹 = 两套口径）。
	# 🔴 `W-C66`：位置是**浮点**像素 ⇒ 读档**不许取整**。原写法
	#    `as_int_array` + `int()` 会 round ⇒ `[100.5, 200.25]` 读回 `[101, 200]`，
	#    = 读档后玩家位置跳变（与"存储/读写不取整"口径直接冲突）。
	_player_position = []
	var pp_raw := WorldConfigLoader.as_array(w.get("player_position", []))
	if pp_raw.size() == 2:
		set_player_position([
			WorldConfigLoader.as_float(pp_raw[0], 0.0),
			WorldConfigLoader.as_float(pp_raw[1], 0.0),
		])

	# ---- 时钟：tick 是唯一时间状态 ----
	if WorldClock != null:
		WorldClock.set_tick(WorldConfigLoader.as_int(data.get("tick", 0), 0))

	# 🔴 W-C97c（B2 P2）：**老档 watch 迁移**。W-C97 初版的 watch 没有 `watch_tick`；
	#    直接读会让 `get_tick() - 0` 巨大 ⇒ 下一次日切立刻死（读档即暴毙）。
	#    ⇒ 缺字段就用**当前时间**补齐（给他完整的前兆窗口）。
	#    顺带把 `incapacitated` 与 watch 对齐：老档里的人可能没有这个 runtime 键。
	if not _accident_watch.is_empty():
		if not _accident_watch.has("watch_tick"):
			_accident_watch["watch_tick"] = get_tick()
		if not _accident_watch.has("watch_day"):
			_accident_watch["watch_day"] = get_day()
		var wid0 := str(_accident_watch.get("agent_id", ""))
		if _residents.has(wid0) and _is_alive(wid0):
			((_residents[wid0] as Dictionary).get("runtime", {}) as Dictionary)["incapacitated"] = true

	return true


## JSON 存读会把**所有数字变成 float**（`JSON.parse_string()` 的行为）。
## 🔴 不归一化的后果是**静默的**：int 字段变 float 后，「拿它当下标」的地方
##    （`blocks[idx]`）才炸，而 `==` 比较根本看不出来（GDScript 里 `1 == 1.0` 为真）
##    ⇒ 所以恢复时把**已知的 int 字段**逐个数回来，不指望下游自己 `int()`。
func _normalize_resident(r: Dictionary) -> void:
	var st := WorldConfigLoader.as_dict(r.get("state", {}))
	st["hunger"] = WorldConfigLoader.as_int(st.get("hunger", 40), 40)
	st["energy"] = WorldConfigLoader.as_int(st.get("energy", 70), 70)
	st["busy_until_tick"] = WorldConfigLoader.as_int(st.get("busy_until_tick", 0), 0)
	# 🔴 W-C98d：进食冷却截止 tick —— **老档缺键 ⇒ 不补**（缺键与 0 同义 = 无冷却）。
	#    在场时必须数回来：JSON 往返后它是 float，M3 要拿它和 `view.time.tick` 比。
	if st.has("eat_retry_after_tick"):
		st["eat_retry_after_tick"] = WorldConfigLoader.as_int(st.get("eat_retry_after_tick", 0), 0)
	# 🔴 W-C48③：`moving_to` 是契约字段（字符串）。老存档没有它 ⇒ 补 `""`，
	#    不许让它"缺字段"漂到消费方（`get_resident()` 的读者会直接下标取值）。
	st["moving_to"] = WorldConfigLoader.as_string(st.get("moving_to", ""), "")
	var pos := WorldConfigLoader.as_int_array(st.get("position", []))
	if pos.size() == 2:
		st["position"] = [int(pos[0]), int(pos[1])]
	r["state"] = st

	var sched := WorldConfigLoader.as_dict(r.get("schedule", {}))
	sched["day"] = WorldConfigLoader.as_int(sched.get("day", 1), 1)
	sched["current_index"] = WorldConfigLoader.as_int(sched.get("current_index", -1), -1)
	var blocks := WorldConfigLoader.as_array(sched.get("blocks", []))
	for i in blocks.size():
		if not (blocks[i] is Dictionary):
			continue
		var b: Dictionary = blocks[i]
		b["start_sec"] = WorldConfigLoader.as_int(b.get("start_sec", 0), 0)
		b["end_sec"] = WorldConfigLoader.as_int(b.get("end_sec", 0), 0)
		b["done"] = bool(b.get("done", false))
		blocks[i] = b
	sched["blocks"] = blocks
	r["schedule"] = sched

	var rels := WorldConfigLoader.as_dict(r.get("relations", {}))
	for k in rels.keys():
		var rel := WorldConfigLoader.as_dict(rels[k])
		rel["affinity"] = WorldConfigLoader.as_int(rel.get("affinity", 0), 0)
		rel["familiarity"] = WorldConfigLoader.as_int(rel.get("familiarity", 0), 0)
		rel["last_interaction_tick"] = WorldConfigLoader.as_int(rel.get("last_interaction_tick", 0), 0)
		rels[k] = rel
	r["relations"] = rels


## 落盘（单档位）。返回是否成功。
func save_game(path: String = SAVE_PATH_DEFAULT) -> bool:
	var dir := path.get_base_dir()
	if dir != "":
		var mk := DirAccess.make_dir_recursive_absolute(dir)
		if mk != OK and mk != ERR_ALREADY_EXISTS:
			push_warning("GameState.save_game: 建目录失败 %s（err=%d）" % [dir, mk])
			return false
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_warning("GameState.save_game: 打不开 %s（%s）" % [path, error_string(FileAccess.get_open_error())])
		return false
	f.store_string(JSON.stringify(export_state(), "  "))
	f.close()
	return true


## 读盘并恢复。文件不存在 / 非法 JSON / 格式不符 → false（**不改状态**）。
func load_game(path: String = SAVE_PATH_DEFAULT) -> bool:
	if not FileAccess.file_exists(path):
		push_warning("GameState.load_game: 存档不存在：%s" % path)
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("GameState.load_game: 打不开 %s（%s）" % [path, error_string(FileAccess.get_open_error())])
		return false
	var text := f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_warning("GameState.load_game: 存档不是合法 JSON 对象：%s" % path)
		return false
	return import_state(parsed)


# ============================================================
# 内部
# ============================================================

## 🔴 **W-C77d（L2-a）**：玩家**所在地点 id** —— 供执行器算「避开玩家 / 走向玩家」的落点。
##
## 为什么需要它：玩家**不在 `residents` 表里**（结构事实），于是 `IntentExecutor` 里所有
## "查目标所在地点"的分支对 `player` **全部落空** ⇒ 「避开玩家」只出文案、**不移动**（真机实证）。
## ⇒ 把"玩家在哪"作为**世界的信息**传给执行器（经 `ctx["player_location"]`，`ctx` 是内部参数、不属契约）。
##
## ⚠️ 玩家位置**未就绪**（`_player_position == []`，即 M4 还没调过 `set_player_position`）⇒ 返回 `""`
##   ⇒ 执行器**不移动**（与旧行为一致）。**不要**在这里瞎猜一个默认地点。
func _player_place() -> String:
	var t := _player_tile_pos()
	if t.size() != 2:
		return ""
	return str(_graph.get_place_at(Vector2i(int(t[0]), int(t[1]))))


func _make_ctx() -> Dictionary:
	return {
		"tick": get_tick(),
		"day": get_day(),
		"game_seconds": get_game_seconds(),
		"game_time": get_game_time_string(),
		"tick_granularity_sec": get_tick_granularity_sec(),
		# 🔴 W-C77d（L2-a）
		"player_location": _player_place(),
	}


func _next_event_id() -> String:
	_event_seq += 1
	return ContractTypes.make_event_id(_event_seq)


## 落成事件：先过契约校验，再写日志、再广播。
## 🔴 校验不过就**不写不广播** —— 宁可当场地报错，也不要脏数据静默进日志
##    （契约 日志schema.md §2.4 的刻意设计：M6 的分析脚本会假设字段都在）。
## 🔴 `W-C17`：`IWorld.commit_event()` 的实现 —— M3 提交**自身产出事件**的公开入口
##    （当前唯一用途 = `event_type="story"` 的 20 日「小镇故事」）。
##    🔴 用途限定见契约 `src/contract/IWorld.gd`：**只承载"M3 的产出"，不得改世界状态**。
func commit_event(ev: Dictionary) -> String:
	# 🔴 与三个内部提交点**同口径**：**先分配 `event_id` 再落成**
	#    （`_commit_event` 自己**不生成** id —— 见 `:408`/`:722`/`:779` 三处的写法）。
	#    漏了这一步 ⇒ `_commit_event` 返回 `""`，调用方会误判成"被拒绝"。
	if str(ev.get("event_id", "")).is_empty():
		ev["event_id"] = _next_event_id()
	return _commit_event(ev)


func _commit_event(ev: Dictionary) -> String:
	var v: Dictionary = ContractTypes.validate_event_record(ev)
	if not bool(v.get("ok", false)):
		push_warning("GameState: 拒绝落成非法 EventRecord —— %s" % str(v.get("error", "")))
		return ""
	if _log != null:
		_log.enabled = event_log_enabled
		_log.append(ev)
	event_committed.emit(ev.duplicate(true))
	return str(ev.get("event_id", ""))


func _on_speed_changed(speed: int) -> void:
	speed_changed.emit(speed)

## 🔴 `W-C53` 契约：玩家点居民 ⇒ 他停下（**不是 Intent**，是玩家输入；与 `set_player_position` 同族）。
##
## ⚠️ **只对「下一个 tick」有效** ⇒ **调用方（M4）必须在选中期间每帧调**
##    （`select_resident()` 里调一次只停 1 个游戏 tick）。取舍与理由见
##    `IntentExecutor._stop_requests` 的注释；派单 `…W-C53点居民停下.md` §1.2。
##
## 未知 id / 空串 / 玩家 id ⇒ **静默返回**（契约要求"不崩"）：这里用 `_residents.has()`
## 挡一道，顺带把**玩家**挡在外面（契约 `数据结构 §2` 明写玩家**不进** `_residents`
## ⇒ "点到玩家"不会误伤任何居民）。
func request_resident_stop(agent_id: String) -> void:
	if _executor == null:
		return
	if not _residents.has(agent_id):
		return
	_executor.request_resident_stop(agent_id)


# ============================================================
# 🔴 W-C78（P5）：物品与经济底座（地格对象 / 背包 / 钱 / 买卖 / 日切结算）
# ============================================================

## 玩家钱（起始 500，星露谷同款）。
var _player_money: int = 500
## 玩家背包：`{item_id: count}`。第一版只存计数（不做完整背包 UI）。
var _player_inventory: Dictionary = {}

## 🔴 W-C92（P8-S2）：人口变动史（**存档可追溯**）。
##    每条：`{day, tick, kind: arrive|leave|die, agent_id, name, reason, event_id}`。
##    🔴 为什么要存：读档后要能回答"镇上原本有谁、谁什么时候走的"，
##       否则人口变动只剩日志里的字符串，游戏内无法追溯。
var _population_log: Array = []
## 🔴 W-C97（P8-S5）：**受伤待死**的观察记录（空 = 没有人受伤）。
##    形如 `{agent_id, name, reason, place, watch_day, watch_tick, event_id}`。
##    非空 ⇒ 满足「次日 + 至少 6 游戏小时」后在日切时咽气；一局最多一条。
var _accident_watch: Dictionary = {}
## 🔴 W-C97c：`population_accident_auto` 的**读文件缓存**（-1 未读 / 0 关 / 1 开）。
##   显式 `cfg` 参数不写这里（验收用假配置不污染本局）。
var _accident_auto_memo: int = -1
## 🔴 地格对象表（**稀疏**）：`"x,y"`（全局格坐标）→ 见 `数据结构.md §3.5`
var _tiles: Dictionary = {}
## 内容表缓存（items/crops 只读一次）
var _items: Dictionary = {}
var _crops: Dictionary = {}


func _load_content_tables() -> void:
	if _items.is_empty():
		_items = WorldConfigLoader.as_dict(WorldConfigLoader.load_config("res://config/items.json"))
	if _crops.is_empty():
		_crops = WorldConfigLoader.as_dict(WorldConfigLoader.load_config("res://config/crops.json"))


func get_item_def(item_id: String) -> Dictionary:
	_load_content_tables()
	return WorldConfigLoader.as_dict(WorldConfigLoader.as_dict(_items.get("items", {})).get(item_id, {}))


func get_crop_def(crop_id: String) -> Dictionary:
	_load_content_tables()
	return WorldConfigLoader.as_dict(WorldConfigLoader.as_dict(_crops.get("crops", {})).get(crop_id, {}))


func get_player_money() -> int:
	return _player_money


func get_player_inventory() -> Dictionary:
	return _player_inventory.duplicate(true)


func get_tile(x: int, y: int) -> Dictionary:
	return WorldConfigLoader.as_dict(_tiles.get(ContractTypes.tile_key(x, y), {}))


## 是否在自留地内（第一版：只有 farm_plot 可以锄）。
func _in_farm_plot(x: int, y: int) -> bool:
	return get_place_at(Vector2i(x, y)) == "farm_plot"


## 锄地：farm_plot 内、未锄过 ⇒ 变 soil。
func till_tile(x: int, y: int) -> Dictionary:
	if not _in_farm_plot(x, y):
		return {"ok": false, "error": "not_in_farm_plot"}
	var k := ContractTypes.tile_key(x, y)
	if _tiles.has(k):
		return {"ok": false, "error": "already_tilled"}
	_tiles[k] = {"kind": ContractTypes.TILE_KIND_SOIL, "crop": "", "phase": 0,
		"day_in_phase": 0, "watered": false, "dead": false, "regrow_left": 0}
	return {"ok": true, "error": ""}


## 浇水：已有地块（soil/crop）且未枯死 ⇒ watered=true。
func water_tile(x: int, y: int) -> Dictionary:
	var k := ContractTypes.tile_key(x, y)
	if not _tiles.has(k):
		return {"ok": false, "error": "no_tile"}
	if bool((_tiles[k] as Dictionary).get("dead", false)):
		return {"ok": false, "error": "dead"}
	(_tiles[k] as Dictionary)["watered"] = true
	return {"ok": true, "error": ""}


## 播种：soil + 库存有种子 + 当季 ⇒ 变 crop，扣 1 个种子。
func plant_tile(x: int, y: int, seed_item: String) -> Dictionary:
	var k := ContractTypes.tile_key(x, y)
	if not _tiles.has(k):
		return {"ok": false, "error": "no_tile"}
	var t: Dictionary = _tiles[k]
	if str(t.get("kind", "")) != ContractTypes.TILE_KIND_SOIL:
		return {"ok": false, "error": "not_soil"}
	if int(_player_inventory.get(seed_item, 0)) <= 0:
		return {"ok": false, "error": "no_seed"}
	var item := get_item_def(seed_item)
	var crop_id := str(item.get("crop", ""))
	var crop := get_crop_def(crop_id)
	if crop.is_empty():
		return {"ok": false, "error": "unknown_crop"}
	if not (crop.get("seasons", []) as Array).has(ContractTypes.season_of_day(get_day())):
		return {"ok": false, "error": "wrong_season"}
	t["kind"] = ContractTypes.TILE_KIND_CROP
	t["crop"] = crop_id
	t["phase"] = 0
	t["day_in_phase"] = 0
	t["dead"] = false
	t["regrow_left"] = 0
	_player_inventory[seed_item] = int(_player_inventory[seed_item]) - 1
	if int(_player_inventory[seed_item]) <= 0:
		_player_inventory.erase(seed_item)
	return {"ok": true, "error": "", "crop": crop_id}


## 收获：满阶段（`phase_days[phase] == 99999`）才可收；产出入背包。
## 再生作物 ⇒ 回退到哨兵前一阶段 + `regrow_left` 倒计时；否则格回 soil。
func harvest_tile(x: int, y: int) -> Dictionary:
	var k := ContractTypes.tile_key(x, y)
	if not _tiles.has(k):
		return {"ok": false, "error": "no_tile"}
	var t: Dictionary = _tiles[k]
	if str(t.get("kind", "")) != ContractTypes.TILE_KIND_CROP:
		return {"ok": false, "error": "not_crop"}
	if bool(t.get("dead", false)):
		return {"ok": false, "error": "dead"}
	var crop := get_crop_def(str(t.get("crop", "")))
	if crop.is_empty():
		return {"ok": false, "error": "unknown_crop"}
	var phase := int(t.get("phase", 0))
	var days: Array = crop.get("phase_days", [])
	if phase >= days.size() or int(days[phase]) != 99999:
		return {"ok": false, "error": "not_ready"}
	var yld: Array = crop.get("yield", [1, 1])
	var lo: int = maxi(int(yld[0]) if yld.size() > 0 else 1, 1)
	var hi: int = maxi(int(yld[1]) if yld.size() > 1 else lo, lo)
	var n: int = randi_range(lo, hi)
	var item_id := str(crop.get("harvest_item", ""))
	_player_inventory[item_id] = int(_player_inventory.get(item_id, 0)) + n
	# 🔴 P7 切片①（W-C81）：收获 = **公共事件**（居民能感知、能记住、以后会提起来）。
	#    只发收获、不发播种（播种太频繁，会刷屏事件流且信息量低）。
	_emit_farm_event("%s 在%s收了 %d 个%s" % [
		ContractTypes.PLAYER_DISPLAY_NAME, _place_name_safe(_farm_place_id()),
		n, str(crop.get("name", item_id))])
	var regrow := int(crop.get("regrow_after", 0))
	if regrow > 0:
		t["regrow_left"] = regrow
		t["phase"] = maxi(phase - 1, 0)
		t["day_in_phase"] = 0
	else:
		t["kind"] = ContractTypes.TILE_KIND_SOIL
		t["crop"] = ""
		t["phase"] = 0
		t["day_in_phase"] = 0
	return {"ok": true, "error": "", "item": item_id, "count": n}


## 卖：背包里所有 `kind == "crop"` 的物品按 `sell` 价全卖。
func sell_all_crops() -> Dictionary:
	_load_content_tables()
	var total := 0
	var sold := 0
	for item_id in _player_inventory.keys().duplicate():
		var d := get_item_def(str(item_id))
		if str(d.get("kind", "")) != "crop":
			continue
		var n := int(_player_inventory[item_id])
		total += int(d.get("sell", 0)) * n
		sold += n
		_player_inventory.erase(item_id)
	_player_money += total
	return {"ok": sold > 0, "count": sold, "money": total}


## 买：扣钱加背包（钱不够 ⇒ 拒）。
func buy_item(item_id: String, count: int) -> Dictionary:
	var d := get_item_def(item_id)
	if d.is_empty():
		return {"ok": false, "error": "unknown_item"}
	var n: int = maxi(count, 1)
	var price := int(d.get("price", 0)) * n
	if price > _player_money:
		return {"ok": false, "error": "no_money", "price": price}
	_player_money -= price
	_player_inventory[item_id] = int(_player_inventory.get(item_id, 0)) + n
	return {"ok": true, "error": "", "price": price}


## 🔴 日切结算（**唯一**推进作物的地方）：只扫 `_tiles`（O 已种植格）。
func _settle_crops_on_new_day() -> void:
	_load_content_tables()
	var season := ContractTypes.season_of_day(get_day())
	for k in _tiles.keys():
		var t: Dictionary = _tiles[k]
		if str(t.get("kind", "")) != ContractTypes.TILE_KIND_CROP:
			t["watered"] = false
			continue
		var crop := get_crop_def(str(t.get("crop", "")))
		if crop.is_empty():
			t["dead"] = true
			t["watered"] = false
			continue
		# 再生作物：只走倒计时；倒计时归零 ⇒ 回到哨兵阶段（可再收）
		if int(t.get("regrow_left", 0)) > 0:
			t["regrow_left"] = int(t["regrow_left"]) - 1
			if int(t["regrow_left"]) <= 0:
				t["phase"] = int(t.get("phase", 0)) + 1
			t["watered"] = false
			continue
		# 过季 ⇒ 枯死
		if not (crop.get("seasons", []) as Array).has(season):
			t["dead"] = true
			t["watered"] = false
			continue
		# 浇水才长
		if bool(t.get("watered", false)) and not bool(t.get("dead", false)):
			var days: Array = crop.get("phase_days", [])
			var phase := int(t.get("phase", 0))
			t["day_in_phase"] = int(t.get("day_in_phase", 0)) + 1
			if phase < days.size() and int(t["day_in_phase"]) >= int(days[phase]):
				t["phase"] = phase + 1
				t["day_in_phase"] = 0
		t["watered"] = false


# ============================================================
# 🔴 W-C81（P7 切片①）：农事事件 —— 玩家的收获进事件流，居民可感知
# ============================================================

## 自留地地点 id（唯一来源；将来多块田再改成参数）。
## 🔴 W-C93（P8-S3）：第一位新居民最早第几天搬来（`_maybe_arrive` 用）。
const POPULATION_FIRST_ARRIVAL_DAY := 3
## 🔴 W-C96：新人统一的临时住宿（真机证明：没有住所会每 tick 重试睡觉）。
const NEWCOMER_LODGING_PLACE := "tea_house"

## 🔴 W-C95（P8-S4）：居民**离开**的两道门槛（都写死在这里，不给随机留口子）。
##   ① 最早第 5 天才会有人走（前几天先让玩家认人）；
##   ② 与玩家的 `familiarity` ≤ 10 才走 —— 高于它 = 有人惦记，不走。
const LEAVE_MIN_DAY := 5
const LEAVE_FAMILIARITY_MAX := 10

## 🔴 W-C97（P8-S5）：**意外死亡**（两段式：受伤前兆 → 次日死亡）。
##   硬要求（MANUAL Q16）：低概率、有前兆、世界内可解释，**不许无故暴毙**。
##   ⇒ 每个 tick 抽检「高风险地点 + 体力虚弱」，当天只受伤（前兆），**次日**才咽气；
##     一局最多 1 人；不用随机数（条件确定，同一日程必得同一结果）。
##   ⚠️ S5 **只看 energy**：`hunger` 是"越高越饿"（契约 §2），拿它判"虚弱"会反极性（B3 P0）。
const ACCIDENT_MIN_DAY := 8
const ACCIDENT_ENERGY_MAX := 10
## 🔴 W-C97c（B2/B3）：受伤到咽气之间**至少 6 游戏小时**（不是写死 tick）——
##   按 `tick_granularity_sec` 换算（默认 60s/tick ⇒ 360 tick）。改粒度不会让窗口变长/变短。
const ACCIDENT_MIN_HOLD_GAME_SECONDS := 21600
const ACCIDENT_RISK_PLACES := ["river_bank", "workshop"]

const FARM_PLACE_ID := "farm_plot"


func _farm_place_id() -> String:
	return FARM_PLACE_ID


func _place_name_safe(place_id: String) -> String:
	_ensure_ready()
	var n := ""
	if _graph != null and _graph.has_method("place_name"):
		n = str(_graph.place_name(place_id))
	return n if n != "" else place_id


## 发一条 `farm` 事件（actor=玩家、target=自留地）。走 `_commit_event` ⇒ 过白名单校验 + 进日志 + 广播。
func _emit_farm_event(content: String) -> void:
	if content == "":
		return
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["tick"] = get_tick()
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = ContractTypes.PLAYER_ID
	ev["actor_name"] = ContractTypes.PLAYER_DISPLAY_NAME
	ev["actor_location"] = _farm_place_id()
	ev["target"] = _farm_place_id()
	ev["target_name"] = _place_name_safe(_farm_place_id())
	ev["event_type"] = "farm"
	ev["trigger"] = ""
	ev["action"] = ""
	ev["content"] = content
	# 🔴 W-C89（B3 验收发现）：必须走**公开** `commit_event()` —— 它会补 `event_id`，
	#    而 `_commit_event()` **按设计不生成 id**。走错入口 ⇒ 这类事件 id 恒空 ⇒
	#    ① `ResidentAgent._remember_event` 的"按 event_id 去重"恒空转 ② 日志里 id 字段一直是空。
	commit_event(ev)


# ============================================================
# 🔴 W-C82（P7 切片②③④）：送礼 / 帮忙浇水 / 夜里偷菜
# ============================================================
## 🔴 说明：三件事都**不改 affinity 数值**（契约：亲密度由 LLM 按人设判断）。
##   它们只落"事实"——事件与记忆，让 LLM 在下次决策里有料可用。
##   例外：偷菜会**真的少一格作物**（世界事实，不是数值）。

## 某居民是否具备某特质（读 `resident.personality.traits`；配置缺失 ⇒ 无特质）。
func resident_has_trait(agent_id: String, trait_name: String) -> bool:
	if not _residents.has(agent_id):
		return false
	var p: Dictionary = WorldConfigLoader.as_dict((_residents[agent_id] as Dictionary).get("personality", {}))
	for t in WorldConfigLoader.as_array(p.get("traits", [])):
		if str(t) == trait_name:
			return true
	return false


## 背包里第一个作物（`kind == "crop"`）的 id（没有 ⇒ ""）。
func first_crop_item() -> String:
	_load_content_tables()
	for item_id in _player_inventory.keys():
		if str(get_item_def(str(item_id)).get("kind", "")) == "crop":
			return str(item_id)
	return ""


## 🔴 切片②：**送礼**。扣 1 个作物 + 落 `gift` 事件（目标居民会记住它）。
##   `affinity` 由 LLM 在后续对话里自己判断 —— 本方法**不写**关系数值。
func gift_item(agent_id: String, item_id: String) -> Dictionary:
	if not _residents.has(agent_id):
		return {"ok": false, "error": "unknown_resident"}
	if int(_player_inventory.get(item_id, 0)) <= 0:
		return {"ok": false, "error": "no_item"}
	var d := get_item_def(item_id)
	if str(d.get("kind", "")) != "crop":
		return {"ok": false, "error": "not_a_crop"}
	_player_inventory[item_id] = int(_player_inventory[item_id]) - 1
	if int(_player_inventory[item_id]) <= 0:
		_player_inventory.erase(item_id)
	var rname := str((_residents[agent_id] as Dictionary).get("name", agent_id))
	_emit_gift_event(agent_id, rname, str(d.get("name", item_id)))
	return {"ok": true, "error": ""}


func _emit_gift_event(agent_id: String, agent_name: String, item_name: String) -> void:
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["tick"] = get_tick()
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = ContractTypes.PLAYER_ID
	ev["actor_name"] = ContractTypes.PLAYER_DISPLAY_NAME
	ev["actor_location"] = str((_residents[agent_id]["state"] as Dictionary).get("location", ""))
	ev["target"] = agent_id
	ev["target_name"] = agent_name
	ev["event_type"] = "gift"
	ev["trigger"] = ""
	ev["action"] = ""
	ev["content"] = "%s 送了 1 个%s给%s" % [
		ContractTypes.PLAYER_DISPLAY_NAME, item_name, agent_name]
	commit_event(ev)   # 🔴 W-C89：同上，走公开入口补 id


## 🔴 切片③：居民**到达自留地** ⇒ 若他热心且今天没帮过，就顺手浇最多 3 格。
##   由 `_on_world_tick` 之后的 `arrived` 列表驱动（IntentExecutor 不碰地块数据）。
func _on_resident_arrived(agent_id: String) -> void:
	# 🔴 W-C97b：受伤抽检**不在这里** —— 已改到 `_on_world_tick()` 的**每 tick** 抽检
	#    （B1 P0：只看到达那一刻 ⇒ 真机 13500 tick 一次都不触发；体力是停留期间掉的）。
	if not _residents.has(agent_id):
		return
	var st: Dictionary = _residents[agent_id]["state"]
	if str(st.get("location", "")) != FARM_PLACE_ID:
		return
	if int(st.get("last_help_day", 0)) == get_day():
		return
	if not resident_has_trait(agent_id, "热心") and not resident_has_trait(agent_id, "嘴软心热"):
		return
	var n := _water_some(3)
	if n <= 0:
		return
	st["last_help_day"] = get_day()
	_emit_help_event(str((_residents[agent_id] as Dictionary).get("name", agent_id)), n)


## 给最多 `max_n` 个**未浇水**的作物格浇水，返回实际浇了几格。
func _water_some(max_n: int) -> int:
	var done := 0
	for k in _tiles.keys():
		if done >= max_n:
			break
		var t: Dictionary = _tiles[k]
		if str(t.get("kind", "")) != ContractTypes.TILE_KIND_CROP:
			continue
		if bool(t.get("dead", false)) or bool(t.get("watered", false)):
			continue
		t["watered"] = true
		done += 1
	return done


func _emit_help_event(agent_name: String, n: int) -> void:
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["tick"] = get_tick()
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = ""
	ev["actor_name"] = agent_name
	ev["actor_location"] = FARM_PLACE_ID
	ev["target"] = FARM_PLACE_ID
	ev["target_name"] = _place_name_safe(FARM_PLACE_ID)
	ev["event_type"] = "farm"
	ev["trigger"] = ""
	ev["action"] = ""
	ev["content"] = "%s 顺手给新来的浇了 %d 块地" % [agent_name, n]
	_commit_event(ev)


## 🔴 切片④：**夜里偷菜**。跨天时触发（模拟"夜里发生、第二天你才发现"）：
##   有成熟作物的格、且镇上存在「缺钱」特质的人 ⇒ 他顺走 1 格（真的少一格）。
##   ⚠️ 不演移动（夜里没人看见 —— 这正好是"第二天才知道"的叙事）；事件会进故事面板。
## 🔴 频率闸：**至少隔 3 天**才可能再被偷（不设概率、保留确定性；防"睡觉就少一格"的挫败）。
var _steal_last_day: int = -100


func _steal_on_new_day() -> void:
	if get_day() - _steal_last_day < 3:
		return
	var ready_key := ""
	for k in _tiles.keys():
		var t: Dictionary = _tiles[k]
		if str(t.get("kind", "")) != ContractTypes.TILE_KIND_CROP:
			continue
		if bool(t.get("dead", false)):
			continue
		var crop := get_crop_def(str(t.get("crop", "")))
		var phase := int(t.get("phase", 0))
		var days: Array = crop.get("phase_days", [])
		if phase < days.size() and int(days[phase]) == 99999:
			ready_key = str(k)
			break
	if ready_key == "":
		return
	var thief := ""
	for id in _order:
		if resident_has_trait(str(id), "缺钱"):
			thief = str(id)
			break
	if thief == "":
		return
	var tt: Dictionary = _tiles[ready_key]
	var crop2 := get_crop_def(str(tt.get("crop", "")))
	var cname := str(crop2.get("name", "作物"))
	_tiles.erase(ready_key)  # 整格被顺走（连根拔起，不是"收走作物留土"）
	_steal_last_day = get_day()
	var tname := str((_residents[thief] as Dictionary).get("name", thief))
	_emit_steal_event(tname, cname)


func _emit_steal_event(agent_name: String, crop_name: String) -> void:
	var ev: Dictionary = ContractTypes.empty_event_record()
	ev["tick"] = get_tick()
	ev["day"] = get_day()
	ev["game_seconds"] = get_game_seconds()
	ev["game_time"] = get_game_time_string()
	ev["actor"] = ""
	ev["actor_name"] = agent_name
	ev["actor_location"] = FARM_PLACE_ID
	ev["target"] = FARM_PLACE_ID
	ev["target_name"] = _place_name_safe(FARM_PLACE_ID)
	ev["event_type"] = "farm"
	ev["trigger"] = ""
	ev["action"] = ""
	ev["content"] = "%s 夜里在%s顺走了 1 个%s" % [
		agent_name, _place_name_safe(FARM_PLACE_ID), crop_name]
	_commit_event(ev)
