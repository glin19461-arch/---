## M4 · 单个居民的表现体（色块 + 名字 + 插值移动）
##
## 🔴 归属模块：M4（表现层）
##
## 关键设计：
##
## **插值 = 按 tick 时长线性插值，状态放「格坐标」（W-C44）。**
##   记两个点 `_prev_cells`（上一 tick）/ `_cur_cells`（本 tick），
##   渲染位置按 `r` 沿单轴/直角折线推进，`r` = **本 tick 已过的现实时间比例 ∈ [0,1]**。
##
## 为什么不再是「指数趋近」（旧实现，W-C44 删除）：
##   · 指数趋近是**位移越大追得越快** ⇒ 一次 tick 跳很远时"嗖"地过去 = 用户报的**瞬移感**；
##     按轴分段插值是**匀速**的（等 r 增量 ⇒ 等位移，且不斜切）。
##   · 旧实现要靠 `SNAP_EPSILON_PX`（吸附阈值）才收得住尾 ⇒ 多一个参数、多一处漂移；
##     线性插值 `r == 1` 时**精确**落在 `_cur_cells`，不需要阈值。
##
## 「中途换目标」怎么办（旧实现说指数趋近"天然转向"，线性不行）：
##   新目标到达时把 `_prev_cells = _cur_cells`（旧目标）、`_cur_cells = 新目标` ⇒
##   插值从「旧目标 → 新目标」重新开始，**不回弹、不穿帮**。
##   ⚠️ 前提是目标在 **tick 边界**到达（本项目快照就是逐 tick 的）⇒ 那一刻 `r` 刚归零。
##
## **状态划分（重要，防止「本地状态机」）**：
##   · 权威数据（id / name / location / activity / mood）→ 每次快照覆盖，**不缓存业务量**
##   · 表现瞬时量（`_prev_cells` / `_cur_cells` / 当前 `position`）→ 只在本节点里，
##     **绝不反推世界状态**
extends Node2D


var agent_id: String = ""
var display_name: String = ""

## 插值**起点**：上一 tick 的格坐标。新目标到达时从 `_cur_cells` 挪过来。
var _prev_cells: Vector2 = Vector2.ZERO

## 插值**终点**（= 权威目标）：本 tick 的格坐标。来自快照，由 ResidentLayer 设置。
## 🔴 不再存 `_target_px` —— 像素是**派生**的（`grid_to_px`），不是状态（W-C44 口径）。
var _cur_cells: Vector2 = Vector2.ZERO

## 是否已经收到过第一个目标（没收到前不做插值，避免从 (0,0) 飞过去）
var _has_target: bool = false

## 颜色（来自 ResidentColors.color_of）
var _color: Color = PresentationConfig.RESIDENT_FALLBACK_COLOR

## 是否处于「对话态」（快照 dialogue_active 里提到它）
var _in_dialogue: bool = false

## 朝向：1 = 右，-1 = 左（由水平位移符号决定，v1 色块只做镜像）
var _facing: int = 1

## 本帧的位置变化量（验收用：相邻两帧位置差不得超上界）
var _last_frame_delta_px: float = 0.0

## 已到位标记（连续若干帧无位移）
var _settled: bool = false

## 🔴 `W-C64`：本 tick 是否已收到过目标（见 `set_target_cells()` 的"两个值没变"）。
##
## 由 `tick_interpolate()` 每次调用时**清 false** —— 它表示"上一帧已消费完、可以接受
## 新 tick 的目标了"。⇒ 若同一个目标值在**跨越一次 `tick_interpolate` 之后**再次到来，
## 那就是**跨 tick**（不是同 tick 重复）⇒ 必须把 `_prev_cells` 推成 `_cur_cells`。
var _tick_seen_target: bool = false

## 是否被玩家选中（「我选中了谁」—— 与「对话态」是两件事，故两个描边色）
var _selected: bool = false

## 🔴 P9-S2（W-C100）：像素贴图（Sprite2D 子节点）。贴上后色块降级为**贴图缺失时的兜底**。
var _sprite: Sprite2D = null

## 走路帧表（walk.png 的 8 帧 32×32）与动画指针
var _idle_tex: Texture2D = null
var _walk_frames: Array = []          # Array[Texture2D] —— front 段（正面/背面，上下移动用）
## 🔴 W-C103：侧面段（`*_walk_side.png`，素材统一**朝右**）—— 水平移动专用。
##    素材缺失 ⇒ 空数组 ⇒ 水平移动退回 front 段（旧行为，不崩）。
var _walk_side_frames: Array = []     # Array[Texture2D]
## 🔴 W-C104：back 段（`*_walk_back.png`）—— 垂直向上移动专用；缺失 ⇒ 退回 front 段。
var _walk_back_frames: Array = []     # Array[Texture2D]
## 🔴 W-C104 升级：left 段（`*_walk_left.png`，4dir 纸原生朝左）—— 水平向左移动专用；
##    缺失 ⇒ 向左退回 side 段 + flip_h 镜像（旧行为）。
var _walk_left_frames: Array = []     # Array[Texture2D]
## 🔴 W-C104：当前帧段（idle/side/left/back/front）—— 换段即重置帧序，不等 120ms。
var _active_seg: String = ""
var _frame_last_ms: int = 0
var _frame_idx: int = 0
## 🔴 W-C105：待机朝向目标（世界像素方向向量；ZERO = 无目标 ⇒ 正面 idle）。
var _look_dir: Vector2 = Vector2.ZERO
## 🔴 W-C105：上一帧是否在移动（`set_facing_target` 据此决定要不要立刻换待机贴图）。
var _is_moving: bool = false
## 🔴 W-C107：最后一次真实移动方向 —— 停步/松键后待机仍朝该方向站。
var _last_move_dir: Vector2 = Vector2.ZERO

## 🔴 W-C110（#7）：高草丛半身遮挡 —— 同 `PlayerAvatar` 口径：进入高草懒建
##    `TallGrassCover`（tall_grass.png 下半 16px 草叶罩下半身，z_index=1 相对
##    ⇒ 只压自己、不盖南侧角色）；不在草里时零节点零开销。
var _in_tall_grass: bool = false
var _grass_cover: Sprite2D = null

## 对话气泡（作为子节点挂载 → 位置自动跟随，无需每帧同步）
var _bubble: SpeechBubble = null

## 当前气泡是不是真台词（动作旁白/排队未播不算说话）。
var _spoken_line := false
## 真台词上屏期间冻结插值；收起后等第一份新快照从原像素补走。
var _hold_for_speech := false
## 直角插值在同一 r 已补过拐角的标记（防暂停时钟下暗中漂移）。
var _corner_r := -1.0

## 「思考中…」状态（🔴 纯状态量，不是节点 —— 见 ThinkingBadge 头注释）
var _thinking: ThinkingBadge = null


func _ready() -> void:
	_ensure_bubble()
	_ensure_sprite()


## 🔴 P9-S2（W-C100）：惰性建 Sprite2D 子节点，按 `agent_id` 加载 `assets/characters/`。
##    加载失败（素材缺）⇒ `_sprite.texture` 为空 ⇒ `_draw()` 继续画色块 —— **色块是兜底，不是废代码**。
func _ensure_sprite() -> void:
	if _sprite != null and is_instance_valid(_sprite):
		return
	_idle_tex = _load_char_tex("%s_idle.png" % agent_id)
	var walk_tex := _load_char_tex("%s_walk.png" % agent_id)
	_walk_frames.clear()
	if walk_tex != null:
		for i in range(8):
			var at := AtlasTexture.new()
			at.atlas = walk_tex
			at.region = Rect2(i * 32, 0, 32, 32)
			_walk_frames.append(at)
	# 🔴 W-C103：侧面段（可选）—— 存在才加载，缺失保持空数组
	var side_tex := _load_char_tex("%s_walk_side.png" % agent_id)
	_walk_side_frames.clear()
	if side_tex != null:
		for i in range(8):
			var at2 := AtlasTexture.new()
			at2.atlas = side_tex
			at2.region = Rect2(i * 32, 0, 32, 32)
			_walk_side_frames.append(at2)
	# 🔴 W-C104：back 段（可选）—— 存在才加载，缺失保持空数组
	var back_tex := _load_char_tex("%s_walk_back.png" % agent_id)
	_walk_back_frames.clear()
	if back_tex != null:
		for i in range(8):
			var at3 := AtlasTexture.new()
			at3.atlas = back_tex
			at3.region = Rect2(i * 32, 0, 32, 32)
			_walk_back_frames.append(at3)
	# 🔴 W-C104 升级：left 段（可选，4dir 纸原生朝左）—— 存在才加载
	var left_tex := _load_char_tex("%s_walk_left.png" % agent_id)
	_walk_left_frames.clear()
	if left_tex != null:
		for i in range(8):
			var at4 := AtlasTexture.new()
			at4.atlas = left_tex
			at4.region = Rect2(i * 32, 0, 32, 32)
			_walk_left_frames.append(at4)
	if _idle_tex == null and _walk_frames.is_empty():
		return                      # 素材没就位 ⇒ 保持色块兜底
	_sprite = Sprite2D.new()
	_sprite.name = "PixelBody"
	if _idle_tex != null:
		_sprite.texture = _idle_tex
	elif not _walk_frames.is_empty():
		_sprite.texture = _walk_frames[0]
	# 32×32 贴图锚点：脚下对齐节点原点（色块原点也是格中心，视觉一致偏上即可）
	_sprite.offset = Vector2(0, -10)
	add_child(_sprite)
	# 🔴 W-C104：贴图就位 ⇒ 立刻重绘清掉兜底色块（_sprite 建好前 _draw 画过色块）
	queue_redraw()


func _load_char_tex(file: String) -> Texture2D:
	var p := "res://assets/characters/%s" % file
	if not ResourceLoader.exists(p):
		return null
	var tex: Texture2D = load(p)
	return tex


## 惰性创建气泡子节点。幂等。
## 为什么惰性：`setup()` 可能在 `add_child` 之前被调用（ResidentLayer 的用法），
## 那时 `add_child` 会因父节点未入树而失败 —— 让 _ready 兜底更稳。
func _ensure_bubble() -> SpeechBubble:
	if _bubble != null and is_instance_valid(_bubble):
		return _bubble
	if _thinking == null:
		_thinking = ThinkingBadge.new()
	var bs: GDScript = load("res://src/presentation/SpeechBubble.gd")
	if bs == null:
		return null
	var b: SpeechBubble = bs.new()
	b.name = "SpeechBubble"
	add_child(b)
	_bubble = b
	return _bubble


## 🔴 起始位置收的是**格坐标**（不是像素）—— W-C44 起本节点内部一切"位置状态"都以格为准，
##    像素只在渲染那一步由 `grid_to_px()` 派生。
func setup(p_agent_id: String, p_display_name: String, p_color: Color, start_cells: Vector2) -> void:
	agent_id = p_agent_id
	display_name = p_display_name
	_color = p_color
	_prev_cells = start_cells
	_cur_cells = start_cells
	position = PresentationConfig.grid_to_px(start_cells.x, start_cells.y)
	_update_depth_z()   # 🔴 W-C108：Y-Sort —— 与 PlayerAvatar 同公式
	_has_target = true
	_settled = true
	_ensure_sprite()      # 🔴 W-C100：agent_id 就绪后立刻试贴图（_ready 时 id 还没来）
	queue_redraw()


## 🔴 W-C108 Y-Sort：z_index = 10 + clampi(y*0.5, 0, 2400) —— 与 PlayerAvatar 同公式。
##    全图 y∈[0,4800] ⇒ z∈[10,2410]；低于 BuildingRoofLayer(2500)、高于地图(0)。
func _update_depth_z() -> void:
	z_index = 10 + clampi(int(position.y * 0.5), 0, 2400)


## 设置新目标（**格坐标**，快照驱动）。**同帧调用多次只保留最后一次** —— 权威就是最新的那一份。
##
## 🔴 只有「值真的变了」才把 `_prev_cells` 挪过来 —— 否则同一 tick 内重复 apply_snapshot 会把
##    起点也吃成新值 ⇒ 插值区间塌成一点 ⇒ **又变瞬移**（最容易漏的一个坑，断言 D 盯着它）。
##
## 🔴🔴 **两个"值没变"必须分开对待**（2026-10-07 修 `W-C64`，真机 trace 抓到）：
##   · **同一 tick 内**重复调（`apply_snapshot` 一 tick 可能刷多次）⇒ **必须原样返回**，
##     否则 `_prev_cells` 被吃成 `_cur_cells` ⇒ 区间塌成一点 ⇒ 瞬移。
##   · **跨 tick**、但世界层**没动**（位置与上一 tick 相同）⇒ 🔴 **必须把 `_prev_cells`
##     推成 `_cur_cells`**（即：新区间退化成 `[cur, cur]`），否则——
##     每 tick 的 `r` 都会从 0 涨到 1，而 `_prev_cells` 永远停在"上一格" ⇒
##     **同一段 ≤1 格的插值被每个 tick 重播一遍** ⇒ 屏幕上"走到底 → 弹回起点 → 再走"
##     ⇒ **看起来就是原地 ±1 格来回抖**（用户报的现象；旧实现只判"值变没变"⇒ 踩的就是这个）。
##
## 🎯 怎么区分两者：`_tick_seen_target` 记「**本 tick** 是否已收到过目标」。
##   `set_target_cells` 由 `ResidentLayer.apply_snapshot()` **每 tick** 驱动；而**新 tick 的
##   第一个动作是 `tick_interpolate(小 r)`**（`TownView._process` 每帧调它）。
##   ⇒ 用**调用序**判定：`tick_interpolate` 每次被调都清 `_tick_seen_target`
##     （表示"上一帧的消费已完成、可以接受新 tick 的目标了"）。
func set_target_cells(cells: Vector2) -> void:
	if not _has_target:
		# 第一次收到目标：直接就位，不要从原点飞过去
		_prev_cells = cells
		_cur_cells = cells
		position = PresentationConfig.grid_to_px(cells.x, cells.y)
		_has_target = true
		_settled = true
		_tick_seen_target = true
		_corner_r = -1.0
		return
	if _hold_for_speech:
		# 台词可能从半步开始。收起后用第一个新 tick 从停下的像素补走，不能跳到旧终点。
		_prev_cells = position / float(PresentationConfig.px_per_cell())
		_cur_cells = cells
		_hold_for_speech = is_speaking()
		_tick_seen_target = true
		_settled = _prev_cells.is_equal_approx(cells)
		_corner_r = -1.0
		return
	if cells.is_equal_approx(_cur_cells):
		# 🔴 值没变：**同一 tick 内**重复 ⇒ 原样返回（不许吃起点）；
		#    **跨 tick** ⇒ 新区间退化成 [cur, cur]（不许重播上一段）。
		if not _tick_seen_target:
			_prev_cells = _cur_cells
			_tick_seen_target = true
			_corner_r = -1.0
		_settled = true
		return
	_prev_cells = _cur_cells
	_cur_cells = cells
	_settled = false
	_tick_seen_target = true
	_corner_r = -1.0


## 更新展示用属性（名字 / 对话态）。颜色只有快照带了才更新。
func apply_display(p_display_name: String, p_color: Variant, p_in_dialogue: bool) -> void:
	var changed: bool = false
	if display_name != p_display_name:
		display_name = p_display_name
		changed = true
	if p_color != null and (p_color as Color) != _color:
		_color = p_color as Color
		changed = true
	if _in_dialogue != p_in_dialogue:
		_in_dialogue = p_in_dialogue
		changed = true
	if changed:
		queue_redraw()


## 合并快照出现双轴位移时按先横后竖的直角走；若采样跳过拐角，
## 先补到拐角，下一帧再进竖直段。同一 r 重复调用不得暗中推进。
func _axis_position(r: float, from_cells: Vector2) -> Vector2:
	var d := _cur_cells - _prev_cells
	var target := _prev_cells.lerp(_cur_cells, r)
	if d.x != 0.0 and d.y != 0.0:
		var distance := (absf(d.x) + absf(d.y)) * r
		target = _prev_cells + Vector2(signf(d.x) * minf(distance, absf(d.x)),
				signf(d.y) * maxf(0.0, distance - absf(d.x)))
	# 前一段最后不足一帧的位移先走完；钟停在同一 r 不能暗中再走一步。
	if r > 0.0 and r < 1.0:
		if r == _corner_r:
			return from_cells
		if not is_equal_approx(target.x, from_cells.x) and not is_equal_approx(target.y, from_cells.y):
			_corner_r = r
			if d.y == 0.0:
				return Vector2(from_cells.x, target.y)
			return Vector2(target.x, from_cells.y)
	return target


## 每帧插值。**只做「视觉平滑」，不做任何逻辑决策。**
## 🔴 参数是 `r` = **本 tick 已过的现实时间比例 ∈ [0,1]**（由 TownView 从 WorldClock 取后传进来），
##    **不是** frame delta —— 本函数不再自己算时间，保证「按 tick 时长匀速」且与帧率无关。
## 单轴位置 = `grid_to_px(lerp(_prev_cells, _cur_cells, r))`；合并双轴快照走直角：
##   `r == 0` ⇒ 上一 tick 位置；`r == 1` ⇒ 本 tick 位置（精确，无需吸附阈值）。
func tick_interpolate(r: float) -> void:
	if not _has_target:
		_last_frame_delta_px = 0.0
		_settled = true
		return
	if _hold_for_speech:
		return

	var before: Vector2 = position
	var rr: float = clampf(r, 0.0, 1.0)
	var interp_cells: Vector2 = _axis_position(rr, before / float(PresentationConfig.px_per_cell()))
	position = PresentationConfig.grid_to_px(interp_cells.x, interp_cells.y)
	_update_depth_z()   # 🔴 W-C108：插值每帧都可能挪位置 ⇒ 深度随行重算
	_settled = rr >= 1.0
	# 🔴 `W-C64`：本帧消费已发生 ⇒ 放开"同 tick"判据（下一次 `set_target_cells` 若是同值，
	#    就属于**跨 tick** ⇒ 必须退化区间，不许重播上一段）。详见 `set_target_cells()`。
	_tick_seen_target = false

	var frame_delta: Vector2 = position - before
	var moved: float = frame_delta.length()
	_last_frame_delta_px = moved

	# 朝向：以「本帧实际水平位移符号」为准（无水平位移不改朝向）。
	var dx_cells: float = frame_delta.x / float(PresentationConfig.px_per_cell())
	if absf(dx_cells) > 0.001:
		var new_facing: int = 1 if dx_cells > 0.0 else -1
		if new_facing != _facing:
			_facing = new_facing
			queue_redraw()

	# 🔴 P9-S2（W-C100）+ W-C103：走路帧动画 —— 位移中按**本帧实际移动方向**选帧段：
	#    水平为主 ⇒ side 段（素材朝右，dir.x<0 时 flip_h）；垂直为主 ⇒ front/back 段；
	#    静止 ⇒ idle。side 缺失 ⇒ 全方向退回 front 段（旧行为）。
	#    ⚠️ 本函数没有 delta 入参（r 驱动），帧推进用真实时钟差。
	_animate_sprite(moved > 0.01, frame_delta)

	# 🔴 M0 · 一次性排查钩子（`QYZ_TRACE_RENDER=1` 时启用）：把**渲染层**这一帧的
	#    插值状态原样落盘 —— 用于判定「原地抖动」到底是"世界层位置在跳"还是
	#    "渲染层在把两格之间来回插值"。默认关闭 ⇒ 零开销、行为一字不变。
	#    ⚠️ 只读，不改任何状态。见 `src/presentation/RaceTrace.gd`。
	var rt: GDScript = _race()
	if rt != null and rt.enabled:
		rt.render(agent_id, _prev_cells, _cur_cells, rr, interp_cells, position, moved)


## 排查钩子脚本（静态：只懒加载一次，全实例共享）。
static var _race_script: GDScript = null
static var _race_tried: bool = false


## 🔴 P9-S2（W-C100）+ W-C103/W-C104：贴图动画推进。
##    moving ⇒ 按 `dir` 选段（🔴 W-C104 升级：四方向原生段优先，缺段才镜像/退回）：
##      · 水平向右 ⇒ side 段（素材朝右，`flip_h = false`；缺 ⇒ front）
##      · 水平向左 ⇒ left 段原生朝左（`flip_h = false`）；缺 ⇒ side 段 `flip_h = true` 镜像；再缺 ⇒ front
##      · 垂直向上 ⇒ back 段（缺 ⇒ front）；垂直向下/斜向 ⇒ front 段
##    帧间隔用真实时钟（Time.get_ticks_msec）；静止 ⇒ `_idle_tex`（无独立 idle 就停第 1 帧）。
##    🔴 换段即重置帧序（`_active_seg` 变化 ⇒ 立即切 `frames[0]`，不等 120ms）。
func _animate_sprite(moving: bool, dir: Vector2 = Vector2.ZERO) -> void:
	if _sprite == null or not is_instance_valid(_sprite):
		return
	_is_moving = moving
	if moving and dir.length() > 0.001:
		_last_move_dir = dir   # 🔴 W-C107：记住最后移动方向
	var now_ms: int = Time.get_ticks_msec()
	if not moving:
		_active_seg = "idle"
		_frame_idx = 0
		_frame_last_ms = now_ms
		_apply_idle_texture()
		return
	var horizontal := absf(dir.x) > absf(dir.y)
	var seg: String = ""
	var frames: Array = []
	if horizontal:
		if dir.x < 0.0:
			# 🔴 向左：left 原生段优先（flip_h=false）；缺 ⇒ side 镜像；再缺 ⇒ front
			if not _walk_left_frames.is_empty():
				seg = "left"
				frames = _walk_left_frames
				_sprite.flip_h = false
			elif not _walk_side_frames.is_empty():
				seg = "side"
				frames = _walk_side_frames
				_sprite.flip_h = true
			else:
				seg = "front"
				frames = _walk_frames
				_sprite.flip_h = false
		else:
			# 向右：side 段（素材朝右）；缺 ⇒ front
			if not _walk_side_frames.is_empty():
				seg = "side"
				frames = _walk_side_frames
				_sprite.flip_h = false
			else:
				seg = "front"
				frames = _walk_frames
				_sprite.flip_h = false
	else:
		# 垂直：向上且有 back 段 ⇒ back；其余（向下/斜向/缺 back）⇒ front
		if dir.y < 0.0 and not _walk_back_frames.is_empty():
			seg = "back"
			frames = _walk_back_frames
			_sprite.flip_h = false
		else:
			seg = "front"
			frames = _walk_frames
			_sprite.flip_h = false
	if frames.is_empty():
		return
	if seg != _active_seg:
		_active_seg = seg
		_frame_idx = 0
		_frame_last_ms = now_ms
		_sprite.texture = frames[0]
	elif now_ms - _frame_last_ms >= 120:
		_frame_last_ms = now_ms
		_frame_idx = (_frame_idx + 1) % frames.size()
		_sprite.texture = frames[_frame_idx]


## 🔴 W-C105：待机朝向目标（世界像素坐标；null/非 Vector2 ⇒ 无目标 ⇒ 正面 idle）。
##    静止时立刻换成对应方向的"站立帧"（对话互瞰 / 被选中看玩家 / 说话面向对象）。
func set_facing_target(target_world_pos: Variant) -> void:
	if target_world_pos is Vector2:
		var d: Vector2 = (target_world_pos as Vector2) - position
		_look_dir = d if d.length() > 0.01 else Vector2.ZERO
	else:
		_look_dir = Vector2.ZERO
	if not _is_moving:
		_apply_idle_texture()


## 🔴 W-C105：待机贴图 —— 有朝向目标 ⇒ 用对应方向 walk 段**第 2 帧**（`[1]`，中性站姿）
##    当"站立朝向"；缺段 ⇒ 退回下一优先级；无目标 ⇒ `_idle_tex`（无 idle 退 walk 第 1 帧）。
##    与 `PlayerAvatar._apply_idle_texture` 同口径。
func _apply_idle_texture() -> void:
	if _sprite == null or not is_instance_valid(_sprite):
		return
	# 🔴 W-C107：优先级 = 显式朝向目标(_look_dir) > 最后移动方向(_last_move_dir) > 正面 idle
	var eff_dir: Vector2 = _look_dir if _look_dir != Vector2.ZERO else _last_move_dir
	if eff_dir != Vector2.ZERO:
		if absf(eff_dir.x) > absf(eff_dir.y):
			if eff_dir.x < 0.0:
				# 看左：left 原生段优先；缺 ⇒ side 镜像
				if _walk_left_frames.size() > 1:
					_sprite.texture = _walk_left_frames[1]
					_sprite.flip_h = false
					return
				elif _walk_side_frames.size() > 1:
					_sprite.texture = _walk_side_frames[1]
					_sprite.flip_h = true
					return
			else:
				# 看右：side 段
				if _walk_side_frames.size() > 1:
					_sprite.texture = _walk_side_frames[1]
					_sprite.flip_h = false
					return
		else:
			if eff_dir.y < 0.0:
				# 看上：back 段
				if _walk_back_frames.size() > 1:
					_sprite.texture = _walk_back_frames[1]
					_sprite.flip_h = false
					return
			else:
				# 看下：front 段
				if _walk_frames.size() > 1:
					_sprite.texture = _walk_frames[1]
					_sprite.flip_h = false
					return
	_sprite.flip_h = false
	if _idle_tex != null:
		_sprite.texture = _idle_tex
	elif not _walk_frames.is_empty():
		_sprite.texture = _walk_frames[0]


## 贴图就位判据（🔴 W-C104）：`_draw()` 与 `_animate_sprite()` 共用同一份口径。
func _has_sprite() -> bool:
	return _sprite != null and is_instance_valid(_sprite) and _sprite.texture != null


## 取 trace 脚本。未启用（文件不存在 / 首次加载失败）⇒ 返回 null，调用方零开销。
static func _race() -> GDScript:
	if not _race_tried:
		_race_tried = true
		_race_script = load("res://src/presentation/RaceTrace.gd")
	return _race_script


# ============================================================
# 气泡 / 思考中 / 选中（第 2 步之二）
# ============================================================

## 显示一句台词气泡。由 ResidentLayer.show_bubble() 转发。
func show_bubble(event: Dictionary) -> void:
	var b: SpeechBubble = _ensure_bubble()
	if b == null:
		return
	# 🔴 content 缺失 → 不画空气泡（降级：什么都不做，不崩）
	var text: String = str(event.get("content", ""))
	if text == "":
		return
	b.show_text(text)
	_spoken_line = not bool(event.get("action_note", false))
	if _spoken_line:
		_hold_for_speech = true
		_last_frame_delta_px = 0.0
		_animate_sprite(false)


func is_speaking() -> bool:
	return _spoken_line and is_instance_valid(_bubble) and _bubble.is_active()


## 立即收起气泡
func hide_bubble() -> void:
	if _bubble != null and is_instance_valid(_bubble):
		_bubble.hide_now()


## 推进气泡与思考中计时（由 ResidentLayer 链式调用，逐帧）
func tick_ui(delta: float) -> void:
	if _bubble != null and is_instance_valid(_bubble):
		_bubble.tick(delta)
	if _thinking != null:
		var was: bool = _thinking.is_thinking()
		_thinking.tick(agent_id, delta)
		# 🔴 超时兜底复位 → 必须重绘，否则「思考中…」会留在屏幕上
		#    （warning 已由 ThinkingBadge 内部 push_warning 发出）
		if was and not _thinking.is_thinking():
			queue_redraw()


## 设置「思考中」状态（由 TownView 收到 agent_thinking 时调用）
func set_thinking(agent_id_in: String, thinking: bool) -> void:
	if _thinking == null:
		_thinking = ThinkingBadge.new()
	var was: bool = _thinking.is_thinking()
	_thinking.set_thinking(agent_id_in, thinking)
	if was != _thinking.is_thinking():
		queue_redraw()


## 设置「被玩家选中」状态（描边色不同 —— 区别于「对话态」）
func set_selected(v: bool) -> void:
	if _selected != v:
		_selected = v
		queue_redraw()


func is_selected() -> bool:
	return _selected


## 方块命中判定用的矩形（世界像素，已把 RESIDENT_PICK_PADDING 算进去）
func block_rect() -> Rect2:
	var s: float = PresentationConfig.RESIDENT_BLOCK_SIZE
	var pad: float = PresentationConfig.RESIDENT_PICK_PADDING
	var half: float = s * 0.5 + pad
	return Rect2(position - Vector2(half, half), Vector2(half * 2.0, half * 2.0))


func bubble() -> SpeechBubble:
	if _bubble == null or not is_instance_valid(_bubble):
		return _ensure_bubble()
	return _bubble


func badge_of() -> ThinkingBadge:
	if _thinking == null:
		_thinking = ThinkingBadge.new()
	return _thinking


func is_thinking() -> bool:
	return _thinking != null and _thinking.is_thinking()


## 本帧位移量（像素）。验收 2 用它断言「无瞬移」。
func last_frame_delta_px() -> float:
	return _last_frame_delta_px


## 距目标的距离（像素）。**派生量**：`position` 与派生出的目标像素之间的距离。
## 🔴 不必再存 `_target_px` —— 目标像素 = `grid_to_px(_cur_cells)`。
func distance_to_target_px() -> float:
	return position.distance_to(PresentationConfig.grid_to_px(_cur_cells.x, _cur_cells.y))


func is_settled() -> bool:
	return _settled


## 本 tick 的权威目标（格坐标）。
func target_cells() -> Vector2:
	return _cur_cells


## 上一 tick 的起点（格坐标）。插值区间的下端点。
func prev_cells() -> Vector2:
	return _prev_cells


## 目标位置（像素）。**派生量** = `grid_to_px(_cur_cells)`（W-C44 起不再缓存像素）。
func target_px() -> Vector2:
	return PresentationConfig.grid_to_px(_cur_cells.x, _cur_cells.y)


func color() -> Color:
	return _color


func is_in_dialogue() -> bool:
	return _in_dialogue


## 🔴 W-C110：进入/离开高草丛（`TownView._sync_tall_grass` 每帧驱动，幂等）。
##    与 `PlayerAvatar.set_in_tall_grass` 同口径 —— 进草懒建遮挡层，出草隐藏。
func set_in_tall_grass(flag: bool) -> void:
	if _in_tall_grass == flag:
		return
	_in_tall_grass = flag
	if flag:
		_ensure_grass_cover()
	elif _grass_cover != null and is_instance_valid(_grass_cover):
		_grass_cover.visible = false


func is_in_tall_grass() -> bool:
	return _in_tall_grass


## 懒建高草遮挡层：tall_grass.png 下半 16px 草叶盖角色贴图下半身
## （角色贴图 offset 0,-10 ⇒ 占 y∈[-26,6]；遮挡层 offset 0,-2 ⇒ 占 y∈[-10,6]，底边对齐）。
func _ensure_grass_cover() -> void:
	if _grass_cover != null and is_instance_valid(_grass_cover):
		_grass_cover.visible = true
		return
	var p := "res://assets/tiles/tall_grass.png"
	if not ResourceLoader.exists(p):
		return                      # 素材缺 ⇒ 只记状态不画遮挡（降级安全）
	var tex: Texture2D = load(p)
	if tex == null:
		return
	_grass_cover = Sprite2D.new()
	_grass_cover.name = "TallGrassCover"
	_grass_cover.texture = tex
	_grass_cover.region_enabled = true
	_grass_cover.region_rect = Rect2(0.0, 16.0, 32.0, 16.0)
	_grass_cover.offset = Vector2(0.0, -2.0)
	_grass_cover.z_index = 1
	_grass_cover.visible = true
	add_child(_grass_cover)


func facing() -> int:
	return _facing


## 脚底椭圆描边（🔴 W-C104：贴图模式下替代方块描边）—— 24 段封闭折线。
func _draw_foot_ring(center: Vector2, rx: float, ry: float, col: Color, width: float) -> void:
	var pts := PackedVector2Array()
	for i in range(25):
		var a: float = TAU * float(i) / 24.0
		pts.append(center + Vector2(cos(a) * rx, sin(a) * ry))
	draw_polyline(pts, col, width, true)


func _draw() -> void:
	var s: float = PresentationConfig.RESIDENT_BLOCK_SIZE
	var half: float = s * 0.5

	if _has_sprite():
		# 🔴 W-C104：贴图就位 ⇒ 色块与黑边**都不画**；对话态/选中态改画脚底椭圆环
		if _in_dialogue:
			_draw_foot_ring(Vector2(0, 5.0), 10.5, 4.0,
				PresentationConfig.DIALOGUE_HIGHLIGHT_COLOR, 1.8)
		if _selected:
			_draw_foot_ring(Vector2(0, 5.0), 13.0, 5.2,
				PresentationConfig.RESIDENT_SELECTED_COLOR, 2.0)
	else:
		# 对话态：先描一圈高亮（画在色块外层）—— 素材缺失的兜底分支
		if _in_dialogue:
			var hw: float = PresentationConfig.DIALOGUE_HIGHLIGHT_WIDTH
			draw_rect(Rect2(-half - hw, -half - hw, s + hw * 2.0, s + hw * 2.0),
				PresentationConfig.DIALOGUE_HIGHLIGHT_COLOR, false, hw)

		# 选中态：再描一圈（比对话态更靠外，两级描边可同时存在）
		if _selected:
			var sw: float = PresentationConfig.RESIDENT_SELECTED_WIDTH
			var off: float = PresentationConfig.DIALOGUE_HIGHLIGHT_WIDTH + sw
			draw_rect(Rect2(-half - off, -half - off, s + off * 2.0, s + off * 2.0),
				PresentationConfig.RESIDENT_SELECTED_COLOR, false, sw)

		# 色块本体 + 黑边（素材缺失兜底）
		draw_rect(Rect2(-half, -half, s, s), _color, true)
		draw_rect(Rect2(-half, -half, s, s), Color(0, 0, 0, 0.55), false, 1.5)

	# 「思考中…」（🔴 不基于快照的 thinking 字段，走 agent_thinking 信号）
	if _thinking != null and _thinking.is_thinking():
		_draw_thinking()

	# 名字
	if display_name != "" and _should_show_label():
		var font: Font = ThemeDB.fallback_font
		var fsize: int = PresentationConfig.PLACE_LABEL_FONT_SIZE
		var lsize: Vector2 = font.get_string_size(display_name, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize)
		var lpos: Vector2 = Vector2(-lsize.x * 0.5, half + PresentationConfig.RESIDENT_LABEL_OFFSET_Y * 0.6)
		# 阴影 + 正字，保证在任何底色上都读得清
		draw_string(font, lpos + Vector2(1, 1), display_name, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, Color(0, 0, 0, 0.8))
		draw_string(font, lpos, display_name, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, Color(1, 1, 1, 0.92))


## 在头顶画「思考中…」（带脉动透明度 —— 让玩家知道「它在等，不是卡死」）
func _draw_thinking() -> void:
	var font: Font = ThemeDB.fallback_font
	if font == null:
		return
	var fsize: int = PresentationConfig.THINKING_FONT_SIZE
	var txt: String = PresentationConfig.THINKING_TEXT
	var size: Vector2 = font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize)
	var p: Vector2 = Vector2(-size.x * 0.5, PresentationConfig.THINKING_OFFSET_Y)
	draw_string(font, p + Vector2(1, 1), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize,
		Color(0, 0, 0, 0.8))
	draw_string(font, p, txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize,
		PresentationConfig.THINKING_TEXT_COLOR)


## 缩小到一定程度就不画名字（否则名字糊成一团反而更糟）
func _should_show_label() -> bool:
	var cam: Camera2D = get_viewport().get_camera_2d() if is_inside_tree() else null
	if cam == null:
		return true
	return cam.zoom.x >= PresentationConfig.LABEL_HIDE_BELOW_ZOOM
