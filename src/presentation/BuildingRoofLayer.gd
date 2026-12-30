## M4 · 屋顶/树冠遮挡层（🔴 W-C108）
##
## 职责：把 `MapRenderer` 里"建筑上半 56% 挑檐 + 树冠上半 68%"的像素
##      统一画在 **z_index = 2500** —— 严格高于一切角色（[10..2410]）、
##      低于 SpeechBubble（3000）与 HUD（CanvasLayer）。
##      ⇒ 角色从建筑**背后**（北侧）走过时被屋顶正确遮挡；
##        从**正面**走过时角色 z 仍 < 2500 但地理上不与屋顶像素重叠 ⇒ 不误遮。
##
## 🔴 纯 `_draw()`、**零子节点**（与 MapRenderer 同一条纪律：不为每个物件建节点）。
##    绘制项由 `MapRenderer.roof_draw_items()` 在每次快照/重绘时预算好，
##    本层只负责"在正确的层级把它画出来"。
extends Node2D


## 严格高于全部角色（PlayerAvatar/ResidentView 的 z = 10 + y*0.5 ∈ [10, 2410]），
## 低于 SpeechBubble（3000）。改这个数必须同步看那两处。
const ROOF_Z := 2500

## 持有 MapRenderer 的弱引用（Node，不加引用计数负担 —— 同树内生命周期一致）。
var _map: Node = null


func _ready() -> void:
	z_index = ROOF_Z
	# 与 MapRenderer 一致：像素风禁用平滑
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST


## 由 TownView 在装配时注入地图节点；注入后立即重绘一次。
func bind_map(m: Node) -> void:
	_map = m
	queue_redraw()


func _draw() -> void:
	if _map == null or not is_instance_valid(_map):
		return
	if not _map.has_tiles():
		return
	var items: Variant = _map.call("roof_draw_items")
	if not (items is Array):
		return
	for it in items:
		var tex: Texture2D = it.get("tex")
		var dst: Rect2 = it.get("dst", Rect2())
		var src: Rect2 = it.get("src", Rect2())
		if tex == null or dst.size == Vector2.ZERO:
			continue
		draw_texture_rect_region(tex, dst, src)
