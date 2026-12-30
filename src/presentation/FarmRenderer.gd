## M4 · 自留地视觉（🔴 W-C79，2026-10-24 用户：「地块没有视觉」）
##
## 职责：把 **I-World 契约** `get_tiles_snapshot()` 的**稀疏地格表**画出来 —— soil 色块 + 作物按生长阶段的色阶。
## 🔴 第一版是**纯色占位**（P9 换贴图）：先把"看得见反馈"做到，美术后补。
## 数据源只读 `_world.get_tiles_snapshot()`（副本）；不写世界状态（表现层单向读）。
extends Node2D

## 每格像素（与世界层同一口径；`_world.get_tile_px()` 在 `_draw` 时现读，避免早读 0）。
const SOIL_DRY := Color(0.45, 0.32, 0.20)
const SOIL_WET := Color(0.28, 0.19, 0.11)
const DEAD := Color(0.45, 0.40, 0.35)
## 阶段色阶：phase 0（刚种）→ 4（成熟）。成熟用金色，一眼能认出"可以收了"。
const PHASE_COLORS := [
	Color(0.58, 0.78, 0.40),
	Color(0.48, 0.70, 0.32),
	Color(0.38, 0.62, 0.26),
	Color(0.30, 0.54, 0.20),
	Color(0.95, 0.80, 0.25),
]

var _last_day: int = -1
## 🔴 W-C85：**只通过 I-World 契约**读世界（此前直连单例的同名方法）。
##    由 `TownView.assemble()` 注入；未注入时不画（宁可空白，也不偷偷回退到单例）。
var _world: IWorld = null


## 🔴 W-C85：由 M4 宿主注入契约引用。
func bind_world(w: IWorld) -> void:
	_world = w
	sync()


func _ready() -> void:
	z_index = 1  # 压在 MapRenderer 之上、ResidentLayer 之下（居民仍盖在田上）
	if not EventBus.tick_advanced.is_connected(_on_tick_advanced):
		EventBus.tick_advanced.connect(_on_tick_advanced)
	sync()


## 跨天才可能变（生长阶段），所以按 day 变化重绘；同一天不重复重绘。
func _on_tick_advanced(_tick: int, day: int, _game_seconds: int) -> void:
	if day != _last_day:
		_last_day = day
		sync()


## 外部（TownView 在锄/种/浇/收之后）调用 ⇒ 立刻重绘。
func sync() -> void:
	queue_redraw()


func _draw() -> void:
	if _world == null:
		return   # 未注入 ⇒ 不画（见 `_world` 注释：不偷偷回退单例）
	var px: float = float(_world.get_tile_px())
	if px <= 0.0:
		return
	var tiles: Dictionary = _world.get_tiles_snapshot()
	for key in tiles.keys():
		var parts: PackedStringArray = str(key).split(",")
		if parts.size() != 2:
			continue
		var x := int(parts[0])
		var y := int(parts[1])
		var t: Dictionary = tiles[key]
		var cell := Rect2(Vector2(float(x) * px, float(y) * px), Vector2(px, px))
		# 土：湿土深、干土浅
		draw_rect(cell, SOIL_WET if bool(t.get("watered", false)) else SOIL_DRY, true)
		# 作物：按阶段画内嵌方块（枯死 ⇒ 灰）
		if str(t.get("kind", "")) == ContractTypes.TILE_KIND_CROP:
			var col := DEAD
			if not bool(t.get("dead", false)):
				var ph := clampi(int(t.get("phase", 0)), 0, PHASE_COLORS.size() - 1)
				col = PHASE_COLORS[ph]
			var inset: float = px * 0.25
			draw_rect(Rect2(cell.position + Vector2(inset, inset),
					cell.size - Vector2(inset * 2.0, inset * 2.0)), col, true)
