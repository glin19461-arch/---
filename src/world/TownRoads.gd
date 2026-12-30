## M2 · 全镇街道几何（W-C112 布局 v2 的单一事实源）
##
## 🔴 归属模块：M2（世界状态层），纯静态、零状态读取。
##
## 职责：把 `config/town_roads.json` 的 12 条轴对齐街道中心线读成统一几何，
##      供两侧共用：
##        - M4 `MapRenderer._rebuild_road_network()` 栅格化铺砖（本 handoff）
##        - W-C113 M2 街道寻路（NPC 沿路网走，下一 handoff）
##
## 数据口径（与 config/town_roads.json `_doc` 一致）：
##   - 单位 = 格（1 格 = `PresentationConfig.px_per_cell()` px，现 16）
##   - `from → to` 轴对齐中心线，两端含在内
##   - `kind = stone` ⇒ 3 格宽（中心列 c-1..c+1）；`dirt` ⇒ 2 格宽（c-1..c）
##   - 任何道路格不得越过 `x >= WorldObstacles.RIVER_WEST_CELL_X`（东大河）
##
## 🔴 不持有状态，全部 static；网格结果按 (gw, gh) 缓存，重复调用 0 开销。
class_name TownRoads
extends RefCounted


const TOWN_ROADS_PATH := "res://config/town_roads.json"

static var _roads_cache: Array = []
static var _roads_loaded: bool = false
static var _grid_cache: PackedByteArray = PackedByteArray()
static var _grid_cache_w: int = 0
static var _grid_cache_h: int = 0


## 全部街道条目：[{id, name, kind, from: Vector2i, to: Vector2i}]
##    文件缺失/解析失败 ⇒ []（不崩，降级由调用方决定）。
static func roads() -> Array:
	if _roads_loaded:
		return _roads_cache
	_roads_loaded = true
	var cfg: Dictionary = WorldConfigLoader.load_config(TOWN_ROADS_PATH)
	var out: Array = []
	for r in (cfg.get("roads", []) as Array):
		if not (r is Dictionary):
			continue
		var rd: Dictionary = r
		var fv: Variant = rd.get("from", [])
		var tv: Variant = rd.get("to", [])
		if not (fv is Array and tv is Array and fv.size() >= 2 and tv.size() >= 2):
			continue
		var kind := str(rd.get("kind", "dirt"))
		if not ["stone", "dirt"].has(kind):
			continue
		out.append({
			"id": str(rd.get("id", "")),
			"name": str(rd.get("name", "")),
			"kind": kind,
			"from": Vector2i(int(fv[0]), int(fv[1])),
			"to": Vector2i(int(tv[0]), int(tv[1])),
		})
	_roads_cache = out
	return _roads_cache


static func road_count() -> int:
	return roads().size()


## 栅格化为 gw×gh 字节格：0 = 无路 / 1 = 泥土 / 2 = 石板（石压泥）。
##    x 钳到 `WorldObstacles.RIVER_WEST_CELL_X` 以西；结果按 (gw, gh) 缓存。
static func cell_grid(gw: int = 400, gh: int = 300) -> PackedByteArray:
	if _grid_cache_w == gw and _grid_cache_h == gh and _grid_cache.size() == gw * gh:
		return _grid_cache
	var grid := PackedByteArray()
	grid.resize(gw * gh)
	var xmax: int = mini(gw - 1, int(WorldObstacles.RIVER_WEST_CELL_X) - 1)
	for road in roads():
		var p0: Vector2i = road["from"]
		var p1: Vector2i = road["to"]
		var stone: bool = str(road["kind"]) == "stone"
		var lo := 1
		var hi := 1 if stone else 0
		var val := 2 if stone else 1
		if p0.y == p1.y:
			# 横向街：行 = 中心行 ± 宽，列 = min..max（端点不再外扩 ——
			#    外扩会把路面画进端点旁的地点矩形，如 bei_jie 顶格压 town_gate）
			var cy := p0.y
			for ry in range(maxi(0, cy - lo), mini(gh - 1, cy + hi) + 1):
				for rx in range(maxi(0, mini(p0.x, p1.x)), mini(xmax, maxi(p0.x, p1.x)) + 1):
					if grid[ry * gw + rx] < val:
						grid[ry * gw + rx] = val
		elif p0.x == p1.x:
			# 竖向街：列 = 中心列 ± 宽，行 = min..max（同上不外扩）
			var cx := p0.x
			for rx in range(maxi(0, cx - lo), mini(xmax, cx + hi) + 1):
				for ry in range(maxi(0, mini(p0.y, p1.y)), mini(gh - 1, maxi(p0.y, p1.y)) + 1):
					if grid[ry * gw + rx] < val:
						grid[ry * gw + rx] = val
		else:
			push_warning("TownRoads: 街道 %s 非轴对齐 from=%s to=%s（跳过）" % [road["id"], p0, p1])
	_grid_cache = grid
	_grid_cache_w = gw
	_grid_cache_h = gh
	return _grid_cache


## 🔴 W-C113（居民沿街行走）—— 以下为 M2 街道寻路用的纯静态几何函数。
##    掩码语义：1 = 可走（街道中心线 ∪ hubs 露天地点全体格），0 = 不可走；
##    实体格按 `clearance` 余量扣除，x ≥ 东大河西岸恒 0。

static var _hubs_cache: Array = []
static var _hubs_loaded: bool = false


## hubs 地点 id 表（露天可通行、把街道接起来的地点，如 plaza / dock）；默认 []。
static func hub_ids() -> Array:
	if _hubs_loaded:
		return _hubs_cache
	_hubs_loaded = true
	var cfg: Dictionary = WorldConfigLoader.load_config(TOWN_ROADS_PATH)
	var out: Array = []
	for h in (cfg.get("hubs", []) as Array):
		out.append(str(h))
	_hubs_cache = out
	return _hubs_cache


## 12 条街道的**中心线**格（石/泥都用中心线 c，from..to 含端点）——
##    行走只压中心线这一列/行，不铺整宽；x 钳东大河西岸。
static func centerline_cells() -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var xmax: int = int(WorldObstacles.RIVER_WEST_CELL_X) - 1
	for road in roads():
		var p0: Vector2i = road["from"]
		var p1: Vector2i = road["to"]
		if p0.y == p1.y:
			for x in range(maxi(0, mini(p0.x, p1.x)), mini(xmax, maxi(p0.x, p1.x)) + 1):
				out.append(Vector2i(x, p0.y))
		elif p0.x == p1.x:
			for y in range(maxi(0, mini(p0.y, p1.y)), maxi(p0.y, p1.y) + 1):
				out.append(Vector2i(p0.x, y))
	return out


## gw×gh 可走掩码：中心线 ∪ hubs 全体格 − 实体（clearance 余量）− x ≥ 西岸。
##    `hub_rects_cells` 元素 = `[x, y, w, h]` 格坐标矩形（PlaceGraph.rect_of 口径）。
static func street_mask(gw: int, gh: int, hub_rects_cells: Array,
		solids_cells: Array, clearance: float) -> PackedByteArray:
	var mask := PackedByteArray()
	mask.resize(gw * gh)
	var xmax: int = mini(gw - 1, int(WorldObstacles.RIVER_WEST_CELL_X) - 1)
	for c in centerline_cells():
		if c.x < 0 or c.y < 0 or c.x > xmax or c.y >= gh:
			continue
		mask[c.y * gw + c.x] = 1
	for r in hub_rects_cells:
		if not (r is Array) or (r as Array).size() != 4:
			continue
		var ra: Array = r
		for y in range(int(ra[1]), int(ra[1]) + int(ra[3])):
			if y < 0 or y >= gh:
				continue
			for x in range(int(ra[0]), int(ra[0]) + int(ra[2])):
				if x < 0 or x > xmax:
					continue
				mask[y * gw + x] = 1
	for y in range(gh):
		for x in range(xmax + 1):
			if mask[y * gw + x] == 0:
				continue
			if WorldObstacles.point_hits_any(
					Vector2(float(x), float(y)), solids_cells, clearance):
				mask[y * gw + x] = 0
	return mask


## 距 `p` 最近的掩码格（欧氏距离）。环形扫描 r = 0..max_r，
##    一旦环半径 > 已找到的最佳距离即停；同距取固定扫描序先见者。无 ⇒ (-1,-1)。
static func nearest_mask_cell(mask: PackedByteArray, gw: int, gh: int,
		p: Vector2, max_r: int = 64) -> Vector2i:
	var best := Vector2i(-1, -1)
	var best_d := INF
	var cx := int(round(p.x))
	var cy := int(round(p.y))
	for r in range(0, max_r + 1):
		if float(r) > best_d:
			break
		for dy in range(-r, r + 1):
			for dx in range(-r, r + 1):
				if maxi(absi(dx), absi(dy)) != r:
					continue
				var x := cx + dx
				var y := cy + dy
				if x < 0 or y < 0 or x >= gw or y >= gh:
					continue
				if mask[y * gw + x] == 0:
					continue
				var d: float = Vector2(float(x), float(y)).distance_to(p)
				if d < best_d:
					best_d = d
					best = Vector2i(x, y)
	return best


## 掩码上的 4 连通最短路（BFS，邻居固定序 +x,−x,+y,−y）：
##    只压缩共线长段为拐点，不做视线斜切 —— 居民移动逐段横平竖直。不可达 ⇒ []。
static func route(mask: PackedByteArray, gw: int, gh: int,
		a: Vector2i, b: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if a.x < 0 or a.y < 0 or a.x >= gw or a.y >= gh \
			or b.x < 0 or b.y < 0 or b.x >= gw or b.y >= gh:
		return out
	var ai := a.y * gw + a.x
	var bi := b.y * gw + b.x
	if mask[ai] == 0 or mask[bi] == 0:
		return out
	var prev := PackedInt32Array()
	prev.resize(gw * gh)
	prev.fill(-1)
	prev[ai] = ai
	var q: Array[int] = [ai]
	var head := 0
	var dirs := [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]
	while head < q.size():
		var cur: int = q[head]
		head += 1
		if cur == bi:
			break
		var c := Vector2i(cur % gw, cur / gw)
		for d in dirs:
			var n: Vector2i = c + d
			if n.x < 0 or n.y < 0 or n.x >= gw or n.y >= gh:
				continue
			var ni := n.y * gw + n.x
			if mask[ni] == 0 or prev[ni] != -1:
				continue
			prev[ni] = cur
			q.append(ni)
	if prev[bi] == -1:
		return out
	var cells: Array[Vector2i] = []
	var cur2 := bi
	while true:
		cells.push_front(Vector2i(cur2 % gw, cur2 / gw))
		if cur2 == ai:
			break
		cur2 = prev[cur2]
	return WorldObstacles.axis_corners(cells)
