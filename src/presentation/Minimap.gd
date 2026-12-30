## M4 表现层 —— 小地图（**W-C76 · 2026-10-12 用户裁定**）
##
## 🔴 归属模块：M4（表现层）
##
## 职责：把**快照**里的地点（矩形）与居民（点）画成一张缩略图，外加**玩家点**。
##
## 🔴 为什么必须有它（不是"顺手加的装饰"）：
##    同批改动**删掉了 `WHOLE_TOWN`（全镇俯瞰）视角** ⇒ 玩家再没有"看全局"的手段。
##    小地图与"删掉不跟随视角"是**配套的一对**：把"看全局"从**相机**搬到**固定 HUD 角落**。
##
## 三条设计约束：
##   ① **只读**：数据入口是 `apply_model()`（快照解析结果）+ `set_player_position()`
##      （由 `TownView` 每帧灌入 —— 玩家**不在**快照 `residents` 里）。不反向写任何东西。
##   ② **用 `_draw()` 画**（与 `MapRenderer` 同款理由）：17 个地点 + 10 位居民 = 27 个图元，
##      用节点画就是 27 个 `Control`；`_draw` 只有**一个节点**、一次绘制指令。
##   ③ **几何只在 `_draw()` 里算**：模型层只存"世界像素"，映射到画布尺寸是绘制期的事
##      （`Control.size` 要等布局才定，模型层不该依赖它）。
##
## ⚠️ 本控件**不知道** `ZOOM_LEVELS` / 档位下标 —— 缩放按钮由 `Hud` 发信号、`TownView` 决定档位。
##    小地图只管"把世界画小"。
extends Control


## 地点：`[{rect: Rect2(世界像素), color: Color}]`
var _places: Array = []

## 居民点（世界像素）
var _resident_points: Array = []

## 玩家点（世界像素）+ 是否已就绪
var _player: Vector2 = Vector2.ZERO
var _has_player: bool = false

## 世界范围（像素）—— 映射的基准。来自快照 places 的包围盒 ∪ 主地图尺寸。
var _world: Rect2 = Rect2()

## 最近一次模型是否为空（降级标记，供验收断言）
var _degraded: bool = true


## 🔴 W-C80（用户：「地图能够点击然后展开」）：点小地图 ⇒ 请求展开大地图。
signal map_clicked


func _ready() -> void:
	custom_minimum_size = Vector2(PresentationConfig.MINIMAP_WIDTH,
			PresentationConfig.MINIMAP_HEIGHT)
	# 🔴 W-C80：小地图**可点击**（点它展开大地图）⇒ 必须是 STOP。
	#    ⚠️ 这会让它吃掉自身矩形内的点击（居民点选）—— 是有意的交互取舍。
	mouse_filter = Control.MOUSE_FILTER_STOP
	queue_redraw()


# ============================================================
# 数据入口（唯一）
# ============================================================

## 应用一帧的模型。**只读** —— 不碰世界、不写文件。
##
## `places_raw` = 快照 `places[]`（每项含 `rect` 格坐标 + `tags`）；
## `residents_raw` = 快照 `residents[]`（每项含 `position` 像素）；
## `world_px` = 主地图尺寸（`MapRenderer.world_size_px()`），用于定映射基准。
func apply_model(places_raw: Variant, residents_raw: Variant, world_px: Vector2) -> void:
	_places.clear()
	if places_raw is Array:
		for p_v in (places_raw as Array):
			if not (p_v is Dictionary):
				continue
			var pd: Dictionary = p_v
			var rect: Rect2 = PresentationConfig.grid_rect_to_px(pd.get("rect", []))
			if rect.size == Vector2.ZERO:
				# 无 rect 的地点跳过绘制（降级：不崩，只是不画）
				continue
			_places.append({
				"rect": rect,
				"color": PresentationConfig.place_color(pd.get("tags", [])),
				# 🔴 W-C80：名字带上（大地图的标签用；小地图自己不画字）
				"name": str(pd.get("name", "")),
			})

	_resident_points.clear()
	if residents_raw is Array:
		for r_v in (residents_raw as Array):
			if not (r_v is Dictionary):
				continue
			var pos: Variant = (r_v as Dictionary).get("position", null)
			if pos is Array and (pos as Array).size() == 2:
				# 🔴🔴 W-C80c（2026-10-27 用户「小地图/大地图 NPC 位置都是错的」）：
				#    快照里 `position` 是**格**（`state.position` 口径），小地图画布是**像素**。
				#    旧实现直接当像素用 ⇒ NPC 点全部挤在左上角（差 16 倍）。
				#    ⇒ **格→像素在这里做一次**（与 `grid_rect_to_px` 同源）。
				_resident_points.append(PresentationConfig.grid_to_px(
						float(pos[0]), float(pos[1])))

	_world = _compute_world_rect(world_px)
	_degraded = _places.is_empty() and _resident_points.is_empty()
	queue_redraw()


## 玩家点（世界像素）。由 `TownView._refresh()` 每帧灌入。
func set_player_position(pos: Vector2) -> void:
	_player = pos
	_has_player = true
	queue_redraw()


## 映射基准 = **主地图尺寸**（若给了）∪ 地点包围盒，取并集 ⇒ 任何一边更大都不会画到框外。
## 🔴 不写死 400×300：那是 `world_config` 的默认值，改地图就会漂（`MapRenderer` 同款处理）。
func _compute_world_rect(world_px: Vector2) -> Rect2:
	var out := Rect2(Vector2.ZERO, world_px)
	if world_px == Vector2.ZERO:
		out = Rect2()
		var first := true
		for p in _places:
			var r: Rect2 = p["rect"]
			if first:
				out = r
				first = false
			else:
				out = out.merge(r)
	for p in _places:
		var r: Rect2 = p["rect"]
		var end: Vector2 = r.position + r.size
		var out_end: Vector2 = out.position + out.size
		out.position = Vector2(minf(out.position.x, r.position.x), minf(out.position.y, r.position.y))
		out.size = Vector2(maxf(out_end.x, end.x), maxf(out_end.y, end.y)) - out.position
	if out.size.x <= 0.0 or out.size.y <= 0.0:
		# 兜底：与 world_config 默认一致（400×300 格）
		var t: float = float(PresentationConfig.px_per_cell())
		out = Rect2(Vector2.ZERO, Vector2(400.0 * t, 300.0 * t))
	return out


# ============================================================
# 绘制
# ============================================================

func _draw() -> void:
	var canvas: Vector2 = size
	if canvas.x <= 0.0 or canvas.y <= 0.0:
		canvas = custom_minimum_size

	# 底 + 边框
	draw_rect(Rect2(Vector2.ZERO, canvas), PresentationConfig.MINIMAP_BG_COLOR, true)
	draw_rect(Rect2(Vector2.ZERO, canvas), PresentationConfig.MINIMAP_BORDER_COLOR, false,
			PresentationConfig.MINIMAP_BORDER_WIDTH)

	if _world.size.x <= 0.0 or _world.size.y <= 0.0:
		return
	var s: float = minf(canvas.x / _world.size.x, canvas.y / _world.size.y)
	var off: Vector2 = (canvas - _world.size * s) * 0.5

	# 🔴 W-C109：东侧青溪大河整条水域带（x ≥ 5376px），画在地点之下
	var river_x: float = float(WorldObstacles.RIVER_WEST_CELL_X) * float(PresentationConfig.px_per_cell())
	if river_x < _world.end.x:
		var river_wr := Rect2(river_x, _world.position.y,
				_world.end.x - river_x, _world.size.y)
		var river_mapped := Rect2(off + (river_wr.position - _world.position) * s, river_wr.size * s)
		draw_rect(river_mapped, Color(0.24, 0.54, 0.72, 0.72), true)

	# 地点
	for p in _places:
		var r: Rect2 = p["rect"]
		var col: Color = p["color"]
		col.a = PresentationConfig.MINIMAP_PLACE_ALPHA
		var mapped := Rect2(off + (r.position - _world.position) * s, r.size * s)
		# 至少 1 px，避免小地点缩成 0 宽高后完全看不见
		if mapped.size.x < 1.0:
			mapped.size.x = 1.0
		if mapped.size.y < 1.0:
			mapped.size.y = 1.0
		draw_rect(mapped, col, true)

	# 居民点
	for pt_v in _resident_points:
		var pt: Vector2 = pt_v
		draw_circle(off + (pt - _world.position) * s,
				PresentationConfig.MINIMAP_RESIDENT_DOT_RADIUS,
				PresentationConfig.MINIMAP_RESIDENT_DOT_COLOR)

	# 玩家点（画在最后 ⇒ 压在最上层）
	if _has_player:
		draw_circle(off + (_player - _world.position) * s,
				PresentationConfig.MINIMAP_PLAYER_DOT_RADIUS,
				PresentationConfig.MINIMAP_PLAYER_DOT_COLOR)


# ============================================================
# 验收接口（🔴 只读；headless 下 `_draw()` 不一定跑，故断言读**模型**而非像素）
# ============================================================

func place_count() -> int:
	return _places.size()


func resident_count() -> int:
	return _resident_points.size()


func resident_points() -> Array:
	return _resident_points.duplicate()


func has_player() -> bool:
	return _has_player


func player_point() -> Vector2:
	return _player


func world_rect() -> Rect2:
	return _world


func is_degraded() -> bool:
	return _degraded


## 🔴 W-C80：点击小地图 ⇒ 发 `map_clicked`（左键按下即触发）。
func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			map_clicked.emit()
			accept_event()


## 🔴 W-C80：给大地图转交用的只读模型（含 name）。
func places_model() -> Array:
	return _places.duplicate(true)

