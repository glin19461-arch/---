## M4 · 全屏地图（🔴 W-C80，2026-10-24 用户：「地图能够点击然后展开到屏幕正中央；图标上要有建筑名和地名」）
##
## 职责：点小地图（或按 M）⇒ 在**屏幕正中央**弹一张大地图，每个地点画矩形 + **名字标签** + 玩家/居民点。
## 数据：由 `Hud` 把同一份 model（`Minimap` 的 places/residents/world）转交进来 —— **单一数据源**，
##   不重复解析配置（否则大小两图会漂）。
## 交互：点面板任意处 / M / ESC ⇒ 关闭。
extends Control

const BG := Color(0.09, 0.10, 0.12, 0.96)
const BORDER := Color(0.55, 0.60, 0.68, 0.9)
const NAME_COLOR := Color(0.93, 0.95, 0.98, 1.0)
const PLAYER_COLOR := Color(0.98, 0.85, 0.25, 1.0)
const RESIDENT_COLOR := Color(0.85, 0.75, 0.95, 0.95)

## 面板尺寸（屏幕正中央；偏小屏也能容纳 —— 400x300 格按比例缩放）。
const PANEL_W := 780.0
const PANEL_H := 585.0

var _places: Array = []
var _residents: Array = []
var _player: Vector2 = Vector2.ZERO
var _has_player: bool = false
var _world: Rect2 = Rect2()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP  # 可见时拦住下面的点击（关闭靠点它）
	visible = false
	size = Vector2(PANEL_W, PANEL_H)
	set_process(false)


## 与 `Minimap.apply_model` **同一份参数**（Hud 转交）。
## 🔴 W-C80b（2026-10-27 真机「打开 1 秒后黑屏」）：**rect 有两种形状** ——
##   · 原始快照：`"rect": [x,y,w,h]`（**格**，`config/places.json` 口径）；
##   · 小地图模型：`"rect": Rect2`（**像素**，已转换）。
##   旧实现只认 Rect2 ⇒ 每 tick 灌原始快照时 `_draw` 在 `var r: Rect2 = Array` 处**报错中断**
##   ⇒ 只画完底色 = 黑屏。**归一化在这里做一次**，别让绘制期崩。
func apply_model(places_raw: Array, residents_raw: Array, world_px: Vector2) -> void:
	_places.clear()
	for p in places_raw:
		if not (p is Dictionary):
			continue
		var pd: Dictionary = p
		var rv: Variant = pd.get("rect", null)
		var r: Rect2
		if rv is Rect2:
			r = rv
		elif rv is Array:
			r = PresentationConfig.grid_rect_to_px(rv)
		else:
			continue  # 无 rect 的地点跳过（降级：不崩、不画）
		if r.size == Vector2.ZERO:
			continue
		_places.append({"rect": r, "color": pd.get("color",
				PresentationConfig.place_color(pd.get("tags", []))), "name": str(pd.get("name", ""))})
	# 🔴 W-C80c：居民点**只收像素**（`Minimap.resident_points()` 的输出）。
	#    不再接受原始 dict —— 那会把"格"混进像素字段（正是 NPC 位置错的根因）。
	_residents.clear()
	for r_v in residents_raw:
		if r_v is Vector2:
			_residents.append(r_v)
		elif r_v is Vector2i:
			_residents.append(Vector2(r_v))
	_world = _compute_world_rect(world_px)
	queue_redraw()


func set_player_position(pos: Vector2, has: bool) -> void:
	_player = pos
	_has_player = has
	queue_redraw()


func _compute_world_rect(world_px: Vector2) -> Rect2:
	if world_px.x <= 0.0 or world_px.y <= 0.0:
		return Rect2()
	# 与小地图一致的兜底：直接以 (0,0) 为原点
	return Rect2(Vector2.ZERO, world_px)


## 打开：居中（屏幕正中央）+ 显示 + 重绘。
func open_at(viewport_size: Vector2) -> void:
	size = Vector2(minf(PANEL_W, viewport_size.x - 40.0), minf(PANEL_H, viewport_size.y - 40.0))
	position = ((viewport_size - size) * 0.5).floor()
	visible = true
	queue_redraw()


func close() -> void:
	visible = false


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			close()
			accept_event()


## 验收读模型（headless 下 `_draw` 不一定跑）。
func place_count() -> int:
	return _places.size()


## 🔴 W-C80b：第 i 个地点的像素矩形（验收用 —— 验"格的数组"确实被换算成像素）。
func place_rect_px(i: int) -> Rect2:
	if i < 0 or i >= _places.size():
		return Rect2()
	return (_places[i] as Dictionary).get("rect", Rect2())


## 🔴 W-C80d：玩家点（像素）与是否已知 —— 验收用。
func has_player() -> bool:
	return _has_player


func player_point() -> Vector2:
	return _player


## 🔴 W-C80c：居民点（像素）—— 验收用。
func resident_points() -> Array:
	return _residents.duplicate()


func label_texts() -> Array:
	var out: Array = []
	for p in _places:
		out.append(str((p as Dictionary).get("name", "")))
	return out


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), BG, true)
	draw_rect(Rect2(Vector2.ZERO, size), BORDER, false, 2.0)

	if _world.size.x <= 0.0 or _world.size.y <= 0.0:
		return
	if _places.is_empty():
		# 🔴 兜底：宁可显式说"没数据"，也不给一块黑屏（真机黑屏就是这么来的）
		draw_string(ThemeDB.fallback_font, Vector2(24, size.y * 0.5), "地图数据未就绪",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 16, NAME_COLOR)
		return
	# 留边（给名字标签腾空间）
	var pad := 26.0
	var canvas: Vector2 = size - Vector2(pad, pad) * 2.0
	var s: float = minf(canvas.x / _world.size.x, canvas.y / _world.size.y)
	var off: Vector2 = Vector2(pad, pad) + (canvas - _world.size * s) * 0.5

	# 🔴 W-C109：东侧青溪大河整条水域带（x ≥ 5376px），画在地点之下
	var river_x: float = float(WorldObstacles.RIVER_WEST_CELL_X) * float(PresentationConfig.px_per_cell())
	if river_x < _world.end.x:
		var river_wr := Rect2(river_x, _world.position.y,
				_world.end.x - river_x, _world.size.y)
		var river_mapped := Rect2(off + (river_wr.position - _world.position) * s, river_wr.size * s)
		draw_rect(river_mapped, Color(0.24, 0.54, 0.72, 0.72), true)

	var font: Font = ThemeDB.fallback_font
	var fsize: int = 13

	# 地点：矩形 + 名字
	for p in _places:
		var pd: Dictionary = p
		var r: Rect2 = pd["rect"]
		var col: Color = pd["color"]
		col.a = 0.55
		var mapped := Rect2(off + (r.position - _world.position) * s, r.size * s)
		mapped.size.x = maxf(mapped.size.x, 2.0)
		mapped.size.y = maxf(mapped.size.y, 2.0)
		draw_rect(mapped, col, true)
		draw_rect(mapped, Color(0, 0, 0, 0.35), false, 1.0)
		var nm := str(pd.get("name", ""))
		if nm == "":
			continue
		# 名字画在矩形中心（矩形太窄就把字往左上挪一点，避免出界）
		var tw: float = font.get_string_size(nm, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize).x
		var tx: float = mapped.position.x + maxf((mapped.size.x - tw) * 0.5, 1.0)
		var ty: float = mapped.position.y + mapped.size.y * 0.5 + fsize * 0.4
		# 描边：深色底 + 浅色字，保证在任意底色上可读
		draw_string_outline(font, Vector2(tx, ty), nm, HORIZONTAL_ALIGNMENT_LEFT, -1,
				fsize, 4, Color(0, 0, 0, 0.85))
		draw_string(font, Vector2(tx, ty), nm, HORIZONTAL_ALIGNMENT_LEFT, -1, fsize, NAME_COLOR)

	# 居民点
	for rp in _residents:
		var wp: Vector2 = rp
		var cp: Vector2 = off + (wp - _world.position) * s
		draw_circle(cp, 3.0, RESIDENT_COLOR)
	# 玩家 —— 🔴 W-C80d（用户：「一打开地图找不到自己」）：**光晕 + 实心点 + 「我」标签**，
	#   并用 `draw_set_transform` 无关的绝对绘制顺序保证它在最上层（本方法是最后一个 draw 段）。
	if _has_player:
		var pp: Vector2 = off + (_player - _world.position) * s
		var glow := Color(PLAYER_COLOR.r, PLAYER_COLOR.g, PLAYER_COLOR.b, 0.22)
		draw_circle(pp, 13.0, glow)                     # 外光晕
		draw_arc(pp, 13.0, 0.0, TAU, 40, PLAYER_COLOR, 2.0, true)  # 亮环
		draw_circle(pp, 6.0, PLAYER_COLOR)              # 实心点
		# 「我」标签：画在点右上；靠右/靠下时内收，避免出面板
		var f: Font = ThemeDB.fallback_font
		var lx: float = clampf(pp.x + 15.0, 6.0, size.x - 34.0)
		var ly: float = clampf(pp.y + 6.0, 20.0, size.y - 10.0)
		draw_string_outline(f, Vector2(lx, ly), "我", HORIZONTAL_ALIGNMENT_LEFT, -1,
				15, 5, Color(0, 0, 0, 0.9))
		draw_string(f, Vector2(lx, ly), "我", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, PLAYER_COLOR)
