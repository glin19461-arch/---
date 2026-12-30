## M4 · 居民图层（快照 diff → 增删 ResidentView）
##
## 🔴 归属模块：M4（表现层）
##
## 这是**唯一**把「快照」翻译成「画面上的居民节点」的地方。
## 三条不可越界的纪律：
##   1. **只信快照** —— 不做本地状态机。快照里有谁就有谁，没有就删。
##   2. **不重建节点** —— 同一 id 的 ResidentView 复用，只改目标点。
##      每帧 new() 会节点泄漏（验收 6c 专门抓这个）。
##   3. **不管插值** —— 插值是 ResidentView 自己的事（它每帧 tick_interpolate）。
##
## 降级行为（验收 7）：
##   · 快照为空 {} / residents 缺失 / 不是 Array → 清空全部居民，**不崩**
##   · 单个居民缺 position → 那个人跳过位置更新，其余照常（**部分降级，不是全体失败**）
extends Node2D


signal speech_started(agent_id: String)


## agent_id -> ResidentView
var _views: Dictionary = {}
## 🔴 W-C105：对话双方**双向**映射（apply_snapshot 每 tick 重建）—— A↔B 互相记，
##    `sync_dialogue_facing` 据此让双方互瞰。
var _dialogue_pairs: Dictionary = {}
## 🔴 W-C105：气泡说话者 → {target, until_ms, seen_bubble}（record_speech_target 记录；
##    sync_dialogue_facing 保鲜：气泡播过且已收起 / 超时 ⇒ 作废）。
var _bubble_targets: Dictionary = {}

## 本节点新增/删除的累计计数（验收用：证明 diff 真的在增删，而不是恒等）
var _total_added: int = 0
var _total_removed: int = 0

## 最近一次快照的居民数（供验收比对）
var _last_snapshot_count: int = 0


func apply_snapshot(snapshot: Dictionary) -> void:
	var residents_raw: Variant = snapshot.get("residents", null)
	if not (residents_raw is Array):
		# 降级：快照结构不对 → 全部清掉，不崩
		_clear_all()
		_last_snapshot_count = 0
		return

	var residents: Array = residents_raw
	_last_snapshot_count = residents.size()

	# 对话态映射：{发起者id: 对象id}（契约 §6）
	var dialogue_active: Dictionary = {}
	var da_raw: Variant = snapshot.get("dialogue_active", null)
	if da_raw is Dictionary:
		dialogue_active = da_raw
	# 🔴 W-C105：双向化 —— 快照只记「发起者→对象」单向，这里补成 A↔B 互瞰
	_dialogue_pairs.clear()
	for k in dialogue_active.keys():
		var a := str(k)
		var b := str(dialogue_active[k])
		if a != "" and b != "":
			_dialogue_pairs[a] = b
			_dialogue_pairs[b] = a

	var seen: Dictionary = {}

	for r in residents:
		if not (r is Dictionary):
			continue
		var rd: Dictionary = r
		var id: String = str(rd.get("id", ""))
		if id == "":
			continue
		seen[id] = true

		var view: Node2D = _views.get(id, null)
		if view == null:
			view = _make_view(id, rd)
			_views[id] = view
			add_child(view)
			_total_added += 1

		# 位置：从快照读**格坐标**，由 ResidentView 自己决定怎么插值/渲染
		# （🔴 只有 ResidentView 内部才做「格 → 像素」；本层不碰像素）
		var pos_cells: Vector2 = PresentationConfig.cells_array_to_vec(rd.get("position", null))
		view.set_target_cells(pos_cells)

		# 展示属性：颜色优先读快照，读不到走 ResidentColors 兜底表
		var snap_color: Variant = rd.get("color", null)
		var col: Color = ResidentColors.color_of(id, rd)
		# 若快照里本来有合法 color，color_of 已经用了；这里只处理「快照没有」的情况，
		# 传给 apply_display 的 p_color 用最终值，保证与 ResidentView 内部状态一致
		if snap_color == null:
			col = ResidentColors.color_of(id, {})
		var in_dialogue: bool = dialogue_active.has(id) or dialogue_active.values().has(id)
		view.apply_display(str(rd.get("name", id)), col, in_dialogue)

	# 移除快照里已经没有的居民
	for id in _views.keys():
		if not seen.has(id):
			var dead: Node = _views[id]
			_views.erase(id)
			_total_removed += 1
			dead.queue_free()


## 每帧调用：让所有居民插值。**只在 _process 里做视觉平滑，不做逻辑。**
## 🔴 参数 `r` = 本 tick 已过的现实时间比例 ∈ [0,1]（由 TownView 从 WorldClock 取后传下来），
##    不是 frame delta —— 「时间从哪来」这件事只在 TownView 一处决定。
func tick_interpolate(r: float) -> void:
	for id in _views.keys():
		var v: Node2D = _views[id]
		if is_instance_valid(v):
			v.tick_interpolate(r)


## 每帧调用：推进气泡（打字机 + 生命周期）与「思考中」计时。
## 🔴 与 tick_interpolate 分开命名 —— 一个是「位置平滑」，一个是「UI 时间驱动」，
##    分开便于断言各自独立（也便于将来只跑其中一个）。
func tick_ui(delta: float) -> void:
	_apply_talk(_scheduler().tick(delta))
	for id in _views.keys():
		var v: Node2D = _views[id]
		if is_instance_valid(v) and v.has_method("tick_ui"):
			v.tick_ui(delta)


# ============================================================
# 对话 UI 转发（第 2 步之二）
# ============================================================

## 在指定居民头顶弹气泡。event 与 EventRecord 同构（气泡只取 content）。
## 🔴 未知 id / 坏结构 → 静默忽略，**不崩、不画空气泡**（降级路径）。
func show_bubble(agent_id: String, event: Dictionary) -> bool:
	var v: Node2D = _views.get(agent_id, null)
	if v == null or not is_instance_valid(v):
		return false
	# 🔴 W-C105：记下「这句是谁对谁说的」⇒ sync_dialogue_facing 让说话者面向对象
	#    （必须在未知 id 检查之后 —— 之前放最前面会把幽灵 id 写进 _bubble_targets）
	if event.has("target"):
		var tgt := str(event.get("target", ""))
		if tgt != "":
			record_speech_target(agent_id, tgt)
	if not v.has_method("show_bubble"):
		return false
	# 🔴 W-C90：**不再直通** —— 交给节流器排队（同人排队、高优先级插队、闲聊可丢）。
	#    `tick(0.0)` 紧跟一次：**空闲时立刻播**，保持既有"emit 完就能读到"的语义。
	if v.has_method("bubble"):
		var bub: Variant = v.call("bubble")
		if bub != null and not bool(bub.call("is_active")):
			_scheduler().release(agent_id)   # 🔴 W-C90：气泡已被收起 ⇒ 视为这句说完
	var accepted := _scheduler().submit(agent_id, event)
	_apply_talk(_scheduler().tick(0.0))
	return accepted


## 🔴 W-C105：主动记一条「说话者 → 对象」的朝向记忆（3 秒保鲜窗）。
##    `agent_spoke` 事件本身**不带 target**（ResidentAgent 只发 content）——
##    真正的 target 来自 `event_committed` 的 EventRecord（actor/target 都在），
##    由 `TownView._on_event_committed` 转调到这里；`show_bubble` 里 event 带
##    target 时也走这条路。双向各调一次 ⇒ 双方都面向对方。
func record_speech_target(speaker_id: String, target_id: String) -> void:
	if speaker_id == "" or target_id == "" or speaker_id == target_id or not _views.has(speaker_id):
		return
	_bubble_targets[speaker_id] = {
		"target": target_id,
		"until_ms": Time.get_ticks_msec() + 3000,
		"seen_bubble": false,
	}


## 设置「思考中」状态。未知 id → 静默忽略（不崩）。
func set_thinking(agent_id: String, thinking: bool) -> bool:
	var v: Node2D = _views.get(agent_id, null)
	if v == null or not is_instance_valid(v):
		return false
	if not v.has_method("set_thinking"):
		return false
	v.set_thinking(agent_id, thinking)
	return true


## 设置「被玩家选中」状态。**同一时刻只允许一位**（传 "" 清空）。
func set_selected(agent_id: String) -> void:
	for id in _views.keys():
		var v: Node2D = _views[id]
		if not is_instance_valid(v):
			continue
		if v.has_method("set_selected"):
			v.set_selected(str(id) == agent_id)


func selected_id() -> String:
	for id in _views.keys():
		var v: Node2D = _views[id]
		if is_instance_valid(v) and v.has_method("is_selected") and v.is_selected():
			return str(id)
	return ""


## 点击命中：世界像素坐标 → 居民 id（"" = 没点中）。
##
## 🔴 **纯函数**（只读 _views，不改任何状态）—— 抽出来是为了 headless 可测：
##    输入法（_unhandled_input）只做「屏幕→世界」坐标转换，判定逻辑全在这里。
## 多个命中时取**中心最近**的那个（重叠时贴脸点谁就是谁）。
func pick_resident_at(world_pos: Vector2) -> String:
	var best_id: String = ""
	var best_d: float = -1.0
	for id in _views.keys():
		var v: Node2D = _views[id]
		if v == null or not is_instance_valid(v):
			continue
		if not v.has_method("block_rect"):
			continue
		var r: Rect2 = v.block_rect()
		if not r.has_point(world_pos):
			continue
		var d: float = world_pos.distance_to(v.position)
		if best_id == "" or d < best_d:
			best_id = str(id)
			best_d = d
	return best_id


## 某居民的气泡节点（验收用；不存在时返回 null）
func bubble_of(agent_id: String) -> SpeechBubble:
	var v: Node2D = _views.get(agent_id, null)
	if v == null or not is_instance_valid(v) or not v.has_method("bubble"):
		return null
	return v.bubble()


## 某居民的「思考中」状态对象（验收用；不存在时返回 null）
func badge_of(agent_id: String) -> ThinkingBadge:
	var v: Node2D = _views.get(agent_id, null)
	if v == null or not is_instance_valid(v) or not v.has_method("badge_of"):
		return null
	return v.badge_of()


func resident_count() -> int:
	return _views.size()


func last_snapshot_count() -> int:
	return _last_snapshot_count


func total_added() -> int:
	return _total_added


func total_removed() -> int:
	return _total_removed


func view_of(agent_id: String) -> Node2D:
	return _views.get(agent_id, null)


## 🔴 W-C105：每帧（由 `TownView._process` 驱动）把「该看谁」同步给所有居民视图 ——
##    优先级：① 被选中者看玩家 → ② 对话双方互瞰 → ③ 气泡说话者看对象；都不是 ⇒ 回正面 idle。
##    `player_pos` 只在玩家位置就绪时是 Vector2（否则对玩家方向的分支整体跳过）。
func sync_dialogue_facing(selected_id: String, player_pos: Variant) -> void:
	for id in _views.keys():
		var v: Node2D = _views[id]
		if not is_instance_valid(v) or not v.has_method("set_facing_target"):
			continue
		# 气泡目标保鲜：气泡播过且已收起 / 超时未见 ⇒ 这条记忆作废
		#    （防"说完话还盯着人看"；seen_bubble 记的是「气泡确实在画面上出现过」）
		if _bubble_targets.has(id):
			var entry: Dictionary = _bubble_targets[id]
			var bub_active := false
			if v.has_method("bubble"):
				var bub: Variant = v.call("bubble")
				bub_active = bub != null and bool(bub.call("is_active"))
			if bub_active:
				entry["seen_bubble"] = true
			elif bool(entry.get("seen_bubble", false)) or Time.get_ticks_msec() >= int(entry.get("until_ms", 0)):
				_bubble_targets.erase(id)
		var tgt_pos: Variant = null
		if id == selected_id and player_pos is Vector2:
			tgt_pos = player_pos
		elif _dialogue_pairs.has(id):
			var pid := str(_dialogue_pairs[id])
			if pid == ContractTypes.PLAYER_ID and player_pos is Vector2:
				tgt_pos = player_pos
			elif _views.has(pid):
				var pv: Node2D = _views[pid]
				if is_instance_valid(pv):
					tgt_pos = pv.position
		elif _bubble_targets.has(id):
			var bpid := str((_bubble_targets[id] as Dictionary).get("target", ""))
			if bpid == ContractTypes.PLAYER_ID and player_pos is Vector2:
				tgt_pos = player_pos
			elif _views.has(bpid):
				var bv: Node2D = _views[bpid]
				if is_instance_valid(bv):
					tgt_pos = bv.position
		v.call("set_facing_target", tgt_pos)


func all_ids() -> Array:
	return _views.keys()


func _make_view(id: String, rd: Dictionary) -> Node2D:
	var script: GDScript = load("res://src/presentation/ResidentView.gd")
	var v: Node2D = Node2D.new()
	v.set_script(script)
	v.name = "Resident_" + id
	var col: Color = ResidentColors.color_of(id, rd)
	var start_cells: Vector2 = PresentationConfig.cells_array_to_vec(rd.get("position", null))
	v.setup(id, str(rd.get("name", id)), col, start_cells)
	return v


func _clear_all() -> void:
	for id in _views.keys():
		var v: Node = _views[id]
		if is_instance_valid(v):
			v.queue_free()
		_total_removed += 1
	_views.clear()


# ============================================================
# 🔴 W-C90：对话节流
# ============================================================

var _talk: TalkScheduler = null


func _scheduler() -> TalkScheduler:
	if _talk == null:
		_talk = TalkScheduler.new()
	return _talk


## 验收入口：直接拿调度器看计数/队列。
func talk_scheduler() -> TalkScheduler:
	return _scheduler()


## 执行调度器本帧给出的动作（只有 `show`）。
func _apply_talk(cmds: Array) -> void:
	for c in cmds:
		var cmd: Dictionary = c
		if str(cmd.get("cmd", "")) != TalkScheduler.CMD_SHOW:
			continue
		var v: Node2D = _views.get(str(cmd.get("agent_id", "")), null)
		if v == null or not is_instance_valid(v) or not v.has_method("show_bubble"):
			continue
		v.show_bubble(cmd.get("event", {}))
		if v.is_speaking():
			speech_started.emit(str(cmd.get("agent_id", "")))
