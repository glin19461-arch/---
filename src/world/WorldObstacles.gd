## M2/M4 共用 · 世界障碍物与碰撞几何（🔴 W-C108 单一事实源）
##
## 归属：`src/world/`（M2 领地），但**纯静态几何**，M4 表现层只读不写。
## 职责：
##   · 建筑视觉矩形 / 实体墙脚矩形 / 门口矩形 —— M2 寻路绕障 + M4 遮挡分层 +
##     玩家碰撞**共用同一份几何**（两边各算一遍 = 口径漂移的温床）。
##   · `route_around_obstacles()` —— 横竖折线绕障（双折角快路 + 四邻域 AStar）。
##   · `resolve_player_move()` —— 玩家步进的轴分离滑动碰撞（静态障碍 + NPC 圆）。
##
## 🔴 与 `MapRenderer.PLACE_BUILDING_MAP` 的关系：**这里是唯一事实源**，
##    `MapRenderer.PLACE_BUILDING_MAP` 直接别名本常量（const Dictionary 可共享引用）。
class_name WorldObstacles
extends RefCounted


## ============================================================
## 常量
## ============================================================

## 🔴 28 个有建筑的地点 → 建筑贴图名（3 个露天：plaza / farm_plot / forest_path 不在表内）。
##    与 `MapRenderer` 旧 `PLACE_BUILDING_MAP` 逐键一致 —— 移过来只为「单一事实源」。
const BUILDING_PLACE_MAP := {
	"bakery": "bldg_bakery",
	"barber": "bldg_barber",
	"blacksmith": "bldg_blacksmith",
	"cafe": "bldg_cafe",
	"clinic": "bldg_clinic",
	"town_gate": "bldg_gate",
	"home_01": "bldg_home_a", "home_04": "bldg_home_a",
	"home_07": "bldg_home_a", "home_10": "bldg_home_a",
	"home_02": "bldg_home_b", "home_05": "bldg_home_b", "home_08": "bldg_home_b",
	"home_03": "bldg_home_c", "home_06": "bldg_home_c", "home_09": "bldg_home_c",
	"market": "bldg_market_stall", "night_stall": "bldg_market_stall",
	"noodle_shop": "bldg_noodle",
	"school": "bldg_school",
	"shop": "bldg_shop",
	"tea_house": "bldg_tea_house",
	"temple": "bldg_temple",
	"warehouse": "bldg_warehouse",
	"workshop": "bldg_workshop",
	"river_bank": "nat_bridge",
	"dock": "nat_dock",
	"orchard": "nat_orchard_tree",
}

## 屋顶分界：96×96 建筑贴图上半 56%（y_src 0..54）= 挑檐遮挡带；
## 下半 44%（y_src 54..96）= 实体墙脚（碰撞 + 常驻绘制）。
const ROOF_SPLIT_RATIO := 0.56

## 角色实体足印半宽（px）：24×20 → 半宽 12×10。32px 巷道里两人可并行擦肩而过。
const CHAR_HALF_PX := Vector2(12.0, 10.0)

## M2 格坐标系里两人最小中心距（格）≈ 25.6px —— 防立绘重叠的下限。
const CHAR_MIN_SEP_CELLS := 1.6

## 广场石井/长椅相对场地中心的 Y 偏移（px，负值=偏上）：
## 把井放到 cy-310 ⇒ 广场中心 (3200,2400) 四向 >250px 开阔，㉙/㉝ 移动测试不被井挡。
const PLAZA_WELL_OFFSET_Y := -310.0

## 🔴 W-C109：东侧**青溪大河**西岸的格坐标（cells）。
##    全部 31 个地点严格 `x + w <= 336` ⇒ `x ∈ [336, 400]`（px `5376..6400`）
##    是一整条贯穿全图、不可通行的水域 —— M2 寻路与 M4 玩家移动共用此碰撞。
const RIVER_WEST_CELL_X := 336


## 东侧青溪大河矩形（**格坐标**）：`x ∈ [336, map_w_cells]`、`y ∈ [0, map_h_cells]`。
static func east_river_rect_cells(map_w_cells: float = 400.0, map_h_cells: float = 300.0) -> Rect2:
	return Rect2(float(RIVER_WEST_CELL_X), 0.0,
			maxf(0.0, map_w_cells - float(RIVER_WEST_CELL_X)), map_h_cells)


## 东侧青溪大河矩形（**像素坐标**）：`x ∈ [336*tile_px, world_size_px.x]`。
static func east_river_rect_px(world_size_px: Vector2 = Vector2(6400.0, 4800.0),
		tile_px: float = 16.0) -> Rect2:
	return Rect2(float(RIVER_WEST_CELL_X) * tile_px, 0.0,
			maxf(0.0, world_size_px.x - float(RIVER_WEST_CELL_X) * tile_px), world_size_px.y)


## ============================================================
## 几何 API（像素域）
## ============================================================

## 一处建筑在场地内的**视觉矩形**（px）。market 宽场返回两摊。
## 与 `MapRenderer._building_draw_info` 的摆位公式逐字一致（cy-20 楼底）。
static func building_visual_rects_px(place_id: String, rect_px: Rect2) -> Array[Rect2]:
	var bname: String = str(BUILDING_PLACE_MAP.get(place_id, ""))
	if bname == "":
		return []
	var bw: float
	var bh: float
	if rect_px.size.x >= 260.0 and rect_px.size.y >= 260.0:
		bw = 192.0
		bh = 192.0
	else:
		bw = minf(rect_px.size.x, rect_px.size.y) * 0.72
		bh = bw
	var cx: float = rect_px.get_center().x
	var cy: float = rect_px.get_center().y
	# 楼底对齐「场地中心略上」（-20：门廊在楼前，角色站楼前不压墙脚）
	var bottom: float = clampf(cy - 20.0,
			rect_px.position.y + bh + 8.0, rect_px.end.y - 48.0)
	var by: float = bottom - bh
	var out: Array[Rect2] = []
	if place_id == "market" and rect_px.size.x >= 560.0:
		out.append(Rect2(cx - bw - 24.0, by, bw, bh))
		out.append(Rect2(cx + 24.0, by, bw, bh))
	else:
		out.append(Rect2(cx - bw * 0.5, by, bw, bh))
	return out


## 一处建筑/景物的**实体碰撞矩形**（px）：只含"墙脚 + 大件基座"，
## 挑檐（roof overhang）不挡路 —— 人可以从屋后走过（视觉上被屋顶遮，逻辑上不穿墙）。
static func solid_rects_for_place_px(place_id: String, rect_px: Rect2) -> Array[Rect2]:
	var out: Array[Rect2] = []
	for vr in building_visual_rects_px(place_id, rect_px):
		# 墙脚 = 楼体下半 44%（y 56%..98%），左右各收 15%/30% —— 与贴图墙脚轮廓同口径
		out.append(Rect2(
			vr.position.x + vr.size.x * 0.15,
			vr.position.y + vr.size.y * ROOF_SPLIT_RATIO,
			vr.size.x * 0.70,
			vr.size.y * (0.98 - ROOF_SPLIT_RATIO)))
	if place_id == "plaza" and rect_px.size.x >= 400.0 and rect_px.size.y >= 400.0:
		var cx: float = rect_px.get_center().x
		var cy: float = rect_px.get_center().y
		var wy: float = cy + PLAZA_WELL_OFFSET_Y
		# 石井基座 + 两条长椅基座（与 MapRenderer._draw_scenery 摆位严格对齐：井 wcy-110..wcy+2，椅 wcy-96..wcy-40）
		out.append(Rect2(cx - 38.0, wy - 56.0, 76.0, 54.0))
		out.append(Rect2(cx - 136.0, wy - 80.0, 68.0, 36.0))
		out.append(Rect2(cx + 68.0, wy - 80.0, 68.0, 36.0))
	return out


## 未来 #4 建筑内景用：建筑正门前的落点矩形（楼前台阶）。无建筑 ⇒ 空 Rect2。
static func door_rect_px(place_id: String, rect_px: Rect2) -> Rect2:
	var vrs := building_visual_rects_px(place_id, rect_px)
	if vrs.is_empty():
		return Rect2()
	var vr0: Rect2 = vrs[0]
	return Rect2(vr0.get_center().x - 24.0, vr0.end.y, 48.0, 28.0)


## 全图所有实体矩形（px）。places_raw 元素支持 `rect:[x,y,w,h]`（格）与 `rect:Rect2`（px）。
static func all_solid_rects_px(places_raw: Array, tile_px: float = 16.0) -> Array[Rect2]:
	var out: Array[Rect2] = []
	for p in places_raw:
		if not (p is Dictionary):
			continue
		var pd: Dictionary = p
		var rect_px := _rect_px_of(pd.get("rect", []), tile_px)
		if rect_px.size == Vector2.ZERO:
			continue
		for s in solid_rects_for_place_px(str(pd.get("id", "")), rect_px):
			out.append(s)
	# 🔴 W-C109：东侧青溪大河整条不可通行（默认世界尺寸 400×300 格；
	#    小尺寸合成地图测试里 x=336 远在界外 ⇒ 天然不误伤）
	out.append(east_river_rect_px(Vector2(400.0, 300.0) * tile_px, tile_px))
	return out


## 全图所有实体矩形（格坐标；÷tile_px）。供 M2 寻路/落点判定。
static func all_solid_rects_cells(places_raw: Array, tile_px: float = 16.0) -> Array[Rect2]:
	var out: Array[Rect2] = []
	for p in places_raw:
		if not (p is Dictionary):
			continue
		var pd: Dictionary = p
		var rect_cells := _rect_cells_of(pd.get("rect", []), tile_px)
		if rect_cells.size == Vector2.ZERO:
			continue
		# 🔴 先在格域算建筑视觉矩形（尺寸判定阈值是像素域 ⇒ 先把格矩形×tile 换算）
		var solids_px := solid_rects_for_place_px(
			str(pd.get("id", "")), Rect2(rect_cells.position * tile_px, rect_cells.size * tile_px))
		for s in solids_px:
			out.append(Rect2(s.position / tile_px, s.size / tile_px))
	# 🔴 W-C109：东侧青溪大河整条不可通行（格坐标）
	out.append(east_river_rect_cells(400.0, 300.0))
	return out


## 点是否命中任一矩形（margin>0 时矩形先外扩）。
static func point_hits_any(pt: Vector2, rects: Array, margin: float = 0.0) -> bool:
	for r in rects:
		var rr: Rect2 = r
		if margin != 0.0:
			rr = rr.grow(margin)
		if rr.has_point(pt):
			return true
	return false


## 线段 AB 是否与矩形 R 相交 —— Liang-Barsky 精确裁剪测试（不用"采样点"这种近似）。
static func segment_hits_rect(a: Vector2, b: Vector2, r: Rect2, margin: float = 0.0) -> bool:
	var rr := r.grow(margin) if margin != 0.0 else r
	var d := b - a
	var t0 := 0.0
	var t1 := 1.0
	# x slab
	if absf(d.x) < 0.000001:
		if a.x < rr.position.x or a.x > rr.end.x:
			return false
	else:
		var ta := (rr.position.x - a.x) / d.x
		var tb := (rr.end.x - a.x) / d.x
		var lo := minf(ta, tb)
		var hi := maxf(ta, tb)
		t0 = maxf(t0, lo)
		t1 = minf(t1, hi)
		if t0 > t1:
			return false
	# y slab
	if absf(d.y) < 0.000001:
		if a.y < rr.position.y or a.y > rr.end.y:
			return false
	else:
		var ta := (rr.position.y - a.y) / d.y
		var tb := (rr.end.y - a.y) / d.y
		var lo := minf(ta, tb)
		var hi := maxf(ta, tb)
		t0 = maxf(t0, lo)
		t1 = minf(t1, hi)
		if t0 > t1:
			return false
	return true


## 线段是否命中任一矩形。
static func segment_hits_any(a: Vector2, b: Vector2, rects: Array, margin: float = 0.0) -> bool:
	for r in rects:
		if segment_hits_rect(a, b, r, margin):
			return true
	return false


## ============================================================
## M2 用：格域落点 / 绕障寻路
## ============================================================

## 地点内一个"干净"的落点格：优先场地中心偏前（y >= 中线 ⇒ 门廊侧），
## 撞上实体/被占 ⇒ 在 rect 内确定性螺旋外扩找最近的空格。
## 返回 Vector2i；实在找不到 ⇒ 中心（宁可叠也不越界 —— 契约 position 必须在 rect 内）。
static func walkable_anchor_cell(place_id: String, rect_cells: Array,
		solids_cells: Array, tile_px: float = 16.0) -> Vector2i:
	if rect_cells.size() != 4:
		return Vector2i.ZERO
	var x := int(rect_cells[0])
	var y := int(rect_cells[1])
	var w := int(rect_cells[2])
	var h := int(rect_cells[3])
	var cx := x + w / 2
	var cy := y + h / 2
	# 候选序列：先中心，再 y≥中线的"门廊带"候选，再整 rect 螺旋扫描
	var candidates: Array[Vector2i] = []
	candidates.append(Vector2i(cx, cy))
	candidates.append(Vector2i(cx, mini(y + h - 2, cy + maxi(1, h / 4))))
	for dy in range(0, h, 2):
		for dx in range(0, w, 2):
			var px := x + dx
			var py := y + dy
			# 门廊带优先：y 在下半区的候选先入列
			if py >= cy:
				candidates.append(Vector2i(px, py))
	for dx in range(0, w, 2):
		for dy in range(0, h, 2):
			var px2 := x + dx
			var py2 := y + dy
			if py2 < cy:
				candidates.append(Vector2i(px2, py2))
	for c in candidates:
		if c.x < x or c.x >= x + w or c.y < y or c.y >= y + h:
			continue
		var pt := Vector2(float(c.x), float(c.y))
		if point_hits_any(pt, solids_cells, 1.2):
			continue
		return c
	return Vector2i(cx, cy)


## 四邻域格路径压缩为拐点：只保留方向变化处，永不制造斜段。
static func axis_corners(cells: Array[Vector2i]) -> Array[Vector2i]:
	if cells.size() <= 2:
		return cells
	var out: Array[Vector2i] = [cells[0]]
	for i in range(1, cells.size() - 1):
		if cells[i] - cells[i - 1] != cells[i + 1] - cells[i]:
			out.append(cells[i])
	out.append(cells[cells.size() - 1])
	return out


## 🔴 核心：两点间"绕开全部实体"的**横竖**格点折线。
## 先试两个直接折角；都受阻才建局部四邻域 AStar。端点不瞬移修正 ——
## 合法落点可能特意站在 1.1 格净空带内、却落入寻路用的 1.4 格边距。
static func route_around_obstacles(a: Vector2, b: Vector2, solids_cells: Array,
		margin_cells: float = 1.4) -> Array[Vector2i]:
	var start := Vector2i(a.round())
	var goal := Vector2i(b.round())
	if start == goal:
		return [start]
	for elbow in [Vector2i(goal.x, start.y), Vector2i(start.x, goal.y)]:
		if not segment_hits_any(Vector2(start), Vector2(elbow), solids_cells, margin_cells) \
				and not segment_hits_any(Vector2(elbow), Vector2(goal), solids_cells, margin_cells):
			if elbow == start or elbow == goal:
				return [start, goal]
			return [start, elbow, goal]
	# 双折角均受阻才用原生四邻域寻路；格点占用与 Rect2.has_point 左闭右开一致。
	var grid := AStarGrid2D.new()
	var lo := (start.min(goal) - Vector2i(28, 28)).max(Vector2i.ZERO)
	var hi := start.max(goal) + Vector2i(29, 29)
	grid.region = Rect2i(lo, hi - lo)
	grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	grid.default_compute_heuristic = AStarGrid2D.HEURISTIC_MANHATTAN
	grid.default_estimate_heuristic = AStarGrid2D.HEURISTIC_MANHATTAN
	grid.update()
	for r in solids_cells:
		var grown := (r as Rect2).grow(margin_cells)
		var first := Vector2i(grown.position.ceil())
		var block := Rect2i(first, Vector2i(grown.end.ceil()) - first).intersection(grid.region)
		if block.has_area():
			grid.fill_solid_region(block)
	if not grid.region.has_point(start) or not grid.region.has_point(goal):
		return []
	# 旧档或传送可能从墙脚深处起步。先沿最近的单轴出口走出，不能把整栋楼打开。
	grid.set_point_solid(goal, false)
	var entry := start
	if grid.is_point_solid(start):
		for distance in range(1, maxi(grid.region.size.x, grid.region.size.y)):
			for direction in [Vector2i.DOWN, Vector2i.UP, Vector2i.LEFT, Vector2i.RIGHT]:
				var cell: Vector2i = start + direction * distance
				if grid.region.has_point(cell) and not grid.is_point_solid(cell):
					if distance == 1:
						grid.set_point_solid(start, false)
						return axis_corners(grid.get_id_path(start, goal))
					entry = cell
					break
			if entry != start:
				break
		if entry == start:
			return []
	var route := axis_corners(grid.get_id_path(entry, goal))
	if entry != start and not route.is_empty():
		route.push_front(start)
	return route


## ============================================================
## M4 用：玩家步进碰撞（静态实体 + NPC 足印，轴分离滑动）
## ============================================================

## 玩家从 cur_px 走 step_px，求解后**不重叠**的落点。
##   · 静态实体：矩形先按 char_half 外扩；轴分离（先 X 后 Y），撞了就夹到外缘。
##   · NPC：以 npc 中心为圆心的禁区盒（|dx|<2hx 且 |dy|<2hy 才算"要挤"），
##     但**逃逸规则**：若 cur 已经在重叠区（传送/复位造成），朝远离方向永远放行。
static func resolve_player_move(cur_px: Vector2, step_px: Vector2,
		static_solids_px: Array, npc_centers_px: Array,
		char_half: Vector2 = CHAR_HALF_PX) -> Vector2:
	var pos := cur_px
	# 轴分离：X 先走、Y 后走（墙角滑动手感）
	for axis in [0, 1]:
		var try_pos := pos
		if axis == 0:
			try_pos.x += step_px.x
		else:
			try_pos.y += step_px.y
		if step_px[axis] == 0.0:
			continue
		# ---- 静态实体 ----
		for s in static_solids_px:
			var rr: Rect2 = (s as Rect2).grow_individual(
				char_half.x, char_half.y, char_half.x, char_half.y)
			if not rr.has_point(try_pos):
				continue
			# 已经在里面（传送进来）⇒ 只允许"更靠近出口"的方向，不锁死
			var cur_inside: bool = rr.has_point(pos)
			if cur_inside and moving_toward_exit(pos, try_pos, rr, axis):
				continue
			# 夹到该轴外侧最近的边缘
			if axis == 0:
				try_pos.x = rr.position.x - 0.01 if try_pos.x < rr.get_center().x else rr.end.x + 0.01
			else:
				try_pos.y = rr.position.y - 0.01 if try_pos.y < rr.get_center().y else rr.end.y + 0.01
		# ---- NPC 足印 ----
		for np in npc_centers_px:
			var npc: Vector2 = np
			var nr := Rect2(npc - char_half * 2.0, char_half * 4.0)
			if not nr.has_point(try_pos):
				continue
			# 🔴 逃逸规则（与静态实体同族）：这步**在靠近或原地重叠**（try_d2 ≤ cur_d2）
			#    ⇒ 夹到 nr 外缘；**在远离** ⇒ 放行（传送重叠后能走出来，不软锁）。
			var cur_d2: float = pos.distance_squared_to(npc)
			var try_d2: float = try_pos.distance_squared_to(npc)
			if try_d2 <= cur_d2 + 0.001:
				if axis == 0:
					try_pos.x = nr.position.x - 0.01 if try_pos.x < npc.x else nr.end.x + 0.01
				else:
					try_pos.y = nr.position.y - 0.01 if try_pos.y < npc.y else nr.end.y + 0.01
		pos = try_pos
	return pos


## try_pos 是否比 pos 更接近矩形 rr 在 axis 方向上的出口（逃逸判定用）。
static func moving_toward_exit(pos: Vector2, try_pos: Vector2, rr: Rect2, axis: int) -> bool:
	if axis == 0:
		var exit_x := rr.position.x if pos.x < rr.get_center().x else rr.end.x
		return absf(try_pos.x - exit_x) < absf(pos.x - exit_x)
	var exit_y := rr.position.y if pos.y < rr.get_center().y else rr.end.y
	return absf(try_pos.y - exit_y) < absf(pos.y - exit_y)


## ============================================================
## 内部：rect 归一化（兼容 [x,y,w,h] 数组 / Rect2 / 像素↔格换算）
## ============================================================

## 从 place dict 的 "rect" 字段取像素矩形。支持：
##   · [x,y,w,h]（格）→ ×tile_px
##   · Rect2（已是像素）→ 原样
##   · [x,y,w,h] 但 tile_px<=0 ⇒ 视为已像素
static func _rect_px_of(rect_v: Variant, tile_px: float) -> Rect2:
	if rect_v is Rect2:
		return rect_v
	if rect_v is Array and (rect_v as Array).size() == 4:
		var a: Array = rect_v
		var x := float(a[0])
		var y := float(a[1])
		var w := float(a[2])
		var h := float(a[3])
		if tile_px > 0.0:
			return Rect2(x * tile_px, y * tile_px, w * tile_px, h * tile_px)
		return Rect2(x, y, w, h)
	return Rect2()


static func _rect_cells_of(rect_v: Variant, tile_px: float) -> Rect2:
	if rect_v is Rect2:
		if tile_px <= 0.0:
			return rect_v
		return Rect2(rect_v.position / tile_px, rect_v.size / tile_px)
	if rect_v is Array and (rect_v as Array).size() == 4:
		var a: Array = rect_v
		return Rect2(float(a[0]), float(a[1]), float(a[2]), float(a[3]))
	return Rect2()
