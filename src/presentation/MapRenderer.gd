## M4 · 地图渲染器（W-C106：地皮瓦片 + 道路 + 建筑 + 名牌）
##
## 🔴 归属模块：M4（表现层）
##
## 职责：把快照 `places` 画成「草地底 + 道路 + 场地地皮 + 建筑 + 名牌」的完整小镇俯视图。
##
## 设计约束：
##   · **只从 snapshot 读** —— 不缓存地点数据，每次 `apply_snapshot()` 就整份替换；
##     这样 M2/M5 一改地图，画面下一帧自动跟上。
##   · **不画居民** —— 居民是 `ResidentLayer` 的事。
##   · 用 `_draw()` 画，不用子节点 —— 节点数恒为 1（验收 6a 节点上界）。
##   · 🔴 W-C106：`places.json` 的 `edges` 只在 `yield_ready()` 读**一次** ——
##     **绝不在 `apply_snapshot()` 里读盘**（保住 `MAX_FRAME_WORK_USEC`）。
##   · 素材缺失 ⇒ `_tile_tex == null` ⇒ `_draw()` 走「网格 + 色块」老路（降级安全）。
extends Node2D


# ============================================================
# 🔴 W-C106：地点 → 建筑贴图名（28 个有建筑的地点；
#    plaza / farm_plot / forest_path 三处露天地故意不映射 —— 画地皮+景物，不画房子）
# ============================================================
## 🔴 W-C108：28 个有建筑地点 → 建筑贴图名 —— **唯一事实源已移到
##    `WorldObstacles.BUILDING_PLACE_MAP`**（M2 寻路与 M4 绘制共用同一份），
##    本常量只是别名，禁止再改表内容（改 `WorldObstacles.gd`）。
const PLACE_BUILDING_MAP := WorldObstacles.BUILDING_PLACE_MAP


# ============================================================
# 🔴 W-C106：地点 → 地皮瓦片键（31 个地点全覆盖；表外 id 走 tag 兜底）
# ============================================================
const PLACE_GROUND_MAP := {
	"plaza": "plaza", "market": "plaza", "night_stall": "plaza", "town_gate": "plaza",
	"cafe": "stone", "bakery": "stone", "tea_house": "stone", "shop": "stone",
	"noodle_shop": "stone", "barber": "stone", "school": "stone", "clinic": "stone",
	"temple": "stone", "warehouse": "stone", "blacksmith": "stone", "workshop": "stone",
	"home_01": "path", "home_02": "path", "home_03": "path", "home_04": "path",
	"home_05": "path", "home_06": "path", "home_07": "path", "home_08": "path",
	"home_09": "path", "home_10": "path",
	"forest_path": "path", "orchard": "path",
	"river_bank": "water", "dock": "water",
	"farm_plot": "farm",
}


## 20 栋建筑贴图名（res://assets/buildings/<name>.png，各 96×96）
const BUILDING_TEX_NAMES := [
	"bldg_bakery", "bldg_barber", "bldg_blacksmith", "bldg_cafe", "bldg_clinic",
	"bldg_gate", "bldg_home_a", "bldg_home_b", "bldg_home_c", "bldg_market_stall",
	"bldg_noodle", "bldg_school", "bldg_shop", "bldg_tea_house", "bldg_temple",
	"bldg_warehouse", "bldg_workshop", "nat_bridge", "nat_dock", "nat_orchard_tree",
]


## 地面瓦片键（res://assets/tiles/<key>.png，各 32×32）
const GROUND_TILE_KEYS := ["grass", "plaza", "stone", "path", "water", "farm"]


## 🔴 W-C110（#7）：郊区高草丛补丁（格坐标 [x, y, w, h]）—— 全部严格位于东大河
##    西岸（x+w ≤ WorldObstacles.RIVER_WEST_CELL_X），不压广场中心/㉙㉝测试区、
##    不压任何建筑（与 places.json 实测零重叠；林道两侧草带贴 forest_path 走廊两翼）。
const TALL_GRASS_PATCHES_CELLS := [
	# 🔴 W-C112 布局 v2 重排：7 补丁全在东大河西岸、不压任何地点/道路/广场
	[100, 62, 70, 30],    # 镇北路南坡长草带
	[244, 160, 44, 22],   # 渡口街南侧荒草坡
	[256, 196, 34, 30],   # 河岸路西坡草丛
	[24, 116, 30, 10],    # 山道西麓窄草带
	[112, 244, 90, 30],   # 南巷以南草甸（西）
	[220, 244, 70, 30],   # 南巷以南草甸（东）
	[20, 200, 80, 26],    # 中巷北坡草坡
]


## 最近一次快照里的地点数组（只保留绘制必需的字段）
var _places: Array = []

## 地图像素尺寸（来自快照 places 的包围盒 ∪ world_config 的 map，取较大者）
var _world_size_px: Vector2 = Vector2(1600, 1200)

## 上一帧快照是否为空（降级态标记，供验收断言）
var _degraded: bool = false

## 🔴 P9-S3（W-C101）：瓦片底图。`grass.png`（32×32 = 2×2 格）平铺整张地图；
##    加载失败 ⇒ `_tile_tex == null` ⇒ `_draw()` 走色块老路（网格+矩形），**降级安全**。
##    🔴 W-C106：`has_tiles()` / `W101-6` 的 `set("_tile_tex", null)` 契约**不变**。
var _tile_tex: Texture2D = null

## 瓦片素材就位标记（yield_ready 时探测一次；accept 前不重复读盘）
var _tiles_tried: bool = false

## 🔴 W-C106：静态配置就位标记（edges + declared 尺寸只读一次）
var _config_tried: bool = false

## 地面地皮瓦片："grass"/"plaza"/"stone"/"path"/"water"/"farm" -> Texture2D
var _ground_tiles: Dictionary = {}

## 露天景物贴图（plaza 石井/木椅、forest_path/orchard 树木 —— 从整图裁区域画）
var _bench: AtlasTexture
var _well: AtlasTexture
var _tree_sprites: Array[AtlasTexture] = []   # 三棵树、双石、单石

## 建筑贴图：建筑名 -> Texture2D（20 张 96×96）
var _buildings: Dictionary = {}

## 🔴 W-C112：道路几何改由 `TownRoads`（config/town_roads.json 12 条街道中心线）
##    提供 —— edges/地点连线不再驱动任何道路绘制（边表只剩世界拓扑语义）。
## 🔴 W-C111：统一 16px 格路网（apply_snapshot 按布局签名预算一次，签名不变 ⇒ 0 开销）：
##    栅格 0=空/1=泥土/2=石板 → 1~2 格被困草缝形态学闭合 → 最大化不相交矩形合并
##    （`_road_dirt_segs`/`_road_stone_segs`，`_draw_roads` 与 `is_in_tall_grass` 共用）
##    + 路外缘草影带 `_road_outer_edges` 与 石↔泥路缘 `_road_curb_edges`。
var _road_grid: PackedByteArray = PackedByteArray()
var _road_grid_w: int = 0
var _road_grid_h: int = 0
var _road_cache_sig: String = ""
var _road_dirt_segs: Array[Rect2] = []
var _road_stone_segs: Array[Rect2] = []
var _road_outer_edges: Array[Rect2] = []
var _road_curb_edges: Array[Rect2] = []

## world_config.map 声明的地图像素尺寸（yield_ready 缓存一次；_recompute 不再读盘）
var _declared_world_size: Vector2 = Vector2.ZERO

## 🔴 W-C108：屋顶分层开关 —— `TownView` 挂上 `BuildingRoofLayer` 后置 true；
##    false 时照旧画整楼/整树（独立使用的 MapRenderer 仍完整好看）。
var split_roof_enabled: bool = false
## 快照到达时预算好的碰撞实体矩形（px）与本帧屋顶绘制项 —— 零逐帧分配。
var _solids_px: Array[Rect2] = []
var _roof_items_baked: Array = []
var _roof_items: Array = []

## 🔴 W-C110：高草丛瓦片（32×32 RGBA 透明底）与补丁矩形（px，yield_ready 换算一次）。
var _tall_grass_tex: Texture2D = null
var _tall_grass_rects_px: Array[Rect2] = []
## 高草踩踏晃动/飞叶动画表：[{cell_pos: Vector2, age: float, duration: float}]
var _grass_rustles: Array = []


func _ready() -> void:
	# 🔴 W-C106：瓦片平铺 + 像素画风（draw_texture_rect(tile=true) 依赖 repeat enabled）
	texture_repeat = CanvasItem.TEXTURE_REPEAT_ENABLED
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	yield_ready()


## 由 TownView 在装配阶段调用一次（幂等：_tiles_tried / _config_tried 双守卫）
func yield_ready() -> void:
	# 🔴 P9-S3（W-C101）：探测瓦片素材（探测失败 = 素材缺失 ⇒ 老渲染路径，不崩）
	if not _tiles_tried:
		_tiles_tried = true
		var p := "res://assets/tiles/grass.png"
		if ResourceLoader.exists(p):
			_tile_tex = load(p)
		# 🔴 W-C106：地面地皮 / 道具 / 建筑素材 —— 各自独立守卫，缺谁降级谁
		for k in GROUND_TILE_KEYS:
			var gp := "res://assets/tiles/%s.png" % k
			if ResourceLoader.exists(gp):
				_ground_tiles[k] = load(gp)
		var props_p := "res://assets/tiles/props.png"
		if ResourceLoader.exists(props_p):
			var props: Texture2D = load(props_p)
			if props != null:
				_bench = _scenery_sprite(props, Rect2(8, 40, 38, 28), Rect2(13, 42, 28, 19))
				_well = _scenery_sprite(props, Rect2(48, 40, 48, 56), Rect2(53, 40, 29, 43))
		var trees_p := "res://assets/tiles/trees.png"
		if ResourceLoader.exists(trees_p):
			var trees: Texture2D = load(trees_p)
			if trees != null:
				_tree_sprites = [
					_scenery_sprite(trees, Rect2(6, 4, 38, 44), Rect2(11, 7, 27, 39)),
					_scenery_sprite(trees, Rect2(50, 8, 42, 40), Rect2(54, 11, 28, 35)),
					_scenery_sprite(trees, Rect2(50, 48, 44, 46), Rect2(53, 48, 31, 38)),
					_scenery_sprite(trees, Rect2(14, 46, 28, 16), Rect2(17, 49, 23, 10)),
					_scenery_sprite(trees, Rect2(36, 35, 16, 14), Rect2(38, 37, 13, 11)),
				]
		# 🔴 W-C110：高草丛瓦片 —— 独立守卫，缺它只关高草机制、不影响其它瓦片
		var tg_p := "res://assets/tiles/tall_grass.png"
		if ResourceLoader.exists(tg_p):
			_tall_grass_tex = load(tg_p)
		for bname in BUILDING_TEX_NAMES:
			var bp := "res://assets/buildings/%s.png" % bname
			if ResourceLoader.exists(bp):
				_buildings[bname] = load(bp)
	# 🔴 W-C106：places.json edges + world_config.map 声明尺寸 —— 只读一次，之后纯内存
	if not _config_tried:
		_config_tried = true
		_load_static_map_config()
	# 🔴 W-C110：高草补丁矩形换算（纯内存；_tiles_tried/_config_tried 之外独立跑，幂等）
	if _tall_grass_rects_px.is_empty():
		_build_tall_grass_rects()
	# 背景铺满一块（比地图大，防止相机移动时露底）
	queue_redraw()


## 读一次静态配置：world_config.map 声明尺寸 + places.json 的 edges。
## 🔴 与 `_recompute_world_size()` 分开 —— 那是**每 tick** 跑的，读盘会爆 MAX_FRAME_WORK。
func _load_static_map_config() -> void:
	var t: float = float(PresentationConfig.px_per_cell())
	_declared_world_size = Vector2(400.0 * t, 300.0 * t)   # 兜底：与 world_config 默认一致
	var loader_script: GDScript = load("res://src/world/WorldConfigLoader.gd")
	if loader_script == null:
		return
	var wcfg: Dictionary = loader_script.load_world_config()
	var map_cfg: Variant = wcfg.get("map", {})
	if map_cfg is Dictionary:
		var mc: Dictionary = map_cfg
		var w: Variant = mc.get("width", null)
		var h: Variant = mc.get("height", null)
		var ts: Variant = mc.get("tile_size", null)
		if (w is float or w is int) and (h is float or h is int):
			var tile: float = float(ts) if (ts is float or ts is int) else t
			_declared_world_size = Vector2(float(w) * tile, float(h) * tile)
	# 🔴 W-C112：道路不再从 places.json edges 推导 —— `TownRoads.roads()` 自带
	#    静态缓存（这里不强读，让 `_rebuild_road_network` 首用惰性加载）。


## 🔴 W-C110：高草补丁格→像素矩形（px_per_cell 已缓存 ⇒ 纯内存换算，只跑一次）。
func _build_tall_grass_rects() -> void:
	_tall_grass_rects_px.clear()
	for rc in TALL_GRASS_PATCHES_CELLS:
		_tall_grass_rects_px.append(PresentationConfig.grid_rect_to_px(rc))


## 瓦片是否就位（验收用）。
func has_tiles() -> bool:
	return _tile_tex != null


## 🔴 W-C106 验收探针：地面地皮瓦片数（应 = 6）
func ground_tile_count() -> int:
	return _ground_tiles.size()


## 🔴 W-C106 验收探针：建筑贴图数（应 = 20）
func building_texture_count() -> int:
	return _buildings.size()


## 🔴 W-C106：地点 id → 建筑贴图（无映射/贴图缺失 ⇒ null）
func building_for_place(place_id: String) -> Texture2D:
	var bname: String = str(PLACE_BUILDING_MAP.get(place_id, ""))
	if bname == "":
		return null
	var t: Variant = _buildings.get(bname, null)
	return t as Texture2D


## 🔴 W-C106：地点 id → 地皮瓦片键（显式表优先；表外按 tags 兜底）
func ground_key_for_place(place_id: String, tags: Array = []) -> String:
	if PLACE_GROUND_MAP.has(place_id):
		return str(PLACE_GROUND_MAP[place_id])
	var tset := {}
	for t in tags:
		tset[str(t)] = true
	if tset.has("food") or tset.has("social") or tset.has("work"):
		return "stone"
	if tset.has("private"):
		return "path"
	return "plaza"


## 🔴 W-C112 验收探针：街道数（== config/town_roads.json 的 roads 条数）
func road_count() -> int:
	return TownRoads.road_count()


## 🔴 W-C106 验收探针：_places 里有建筑贴图的地点数
func mapped_building_place_count() -> int:
	var n := 0
	for p in _places:
		if building_for_place(str(p.get("id", ""))) != null:
			n += 1
	return n


## ============================================================
## 🔴 W-C108：碰撞 / 遮挡接口（TownView 玩家碰撞、BuildingRoofLayer、验收共用）
## ============================================================

## 全部建筑墙脚 + 广场基座的实体矩形（px）—— 与 M2 `WorldObstacles` 同一份几何。
func solid_rects_px() -> Array[Rect2]:
	return _solids_px


## 本帧屋顶/树冠绘制项 [{tex, dst, src}] —— 由 `BuildingRoofLayer` 读取。
func roof_draw_items() -> Array:
	return _roof_items


## 建筑正门前的落点矩形（px；无建筑 ⇒ 空 Rect2）。未来 #4 内景用。
func door_rect_px(place_id: String) -> Rect2:
	for p in _places:
		if str(p.get("id", "")) == place_id:
			return WorldObstacles.door_rect_px(place_id, p["rect"])
	return Rect2()


## ============================================================
## 🔴 W-C110（#7）：高草丛 —— 补丁几何 / 归属判定 / 踩踏动画 API
## ============================================================

## 高草补丁矩形（px）—— 验收与调试用。
func tall_grass_rects_px() -> Array[Rect2]:
	return _tall_grass_rects_px


## 高草丛瓦片（验收用；素材缺失 ⇒ null）。
func tall_grass_texture() -> Texture2D:
	return _tall_grass_tex


## 🔴 W-C111：自留地地皮矩形（px）—— 与 `GameState` 可耕区逐像素一致（验收锁定用）。
func farm_pad_rect_px() -> Rect2:
	for p in _places:
		if str(p.get("id", "")) == "farm_plot":
			return _place_pad_for(p)
	return Rect2()


## 🔴 W-C110：世界像素点是否"在高草丛里" —— 富瓦片模式 + 素材就位 +
##    落在任一补丁内 + **不在任何实体矩形内**（建筑墙脚/广场基座/东大河同源
##    `_solids_px`，站不上去的地方不算草）。
func is_in_tall_grass(world_pos_px: Vector2) -> bool:
	if _tile_tex == null or _tall_grass_tex == null:
		return false
	var inside := false
	for gr in _tall_grass_rects_px:
		if gr.has_point(world_pos_px):
			inside = true
			break
	if not inside:
		return false
	for s in _solids_px:
		if s.has_point(world_pos_px):
			return false
	# 🔴 W-C110 修订→W-C111 格网：穿草道路不算草 —— O(1) 格查（与 `_draw_roads`
	#    同源 `_road_grid`），路面保持 1.0× 速度、不画没草遮挡
	var gcx := int(floor(world_pos_px.x / 16.0))
	var gcy := int(floor(world_pos_px.y / 16.0))
	if gcx >= 0 and gcy >= 0 and gcx < _road_grid_w and gcy < _road_grid_h \
			and _road_grid[gcy * _road_grid_w + gcx] != 0:
		return false
	return true


## 🔴 W-C110：触发一格 32×32 高草的踩踏晃动。`world_pos_px` 先吸附到所在
##    32px 草格左上角；同格重复触发只刷新 age（不堆条目）；上限 32 条保险。
func trigger_grass_rustle(world_pos_px: Vector2) -> void:
	var cs := 32.0
	var cell := Vector2(floor(world_pos_px.x / cs) * cs,
			floor(world_pos_px.y / cs) * cs)
	for r in _grass_rustles:
		if r["cell_pos"] == cell:
			r["age"] = 0.0
			return
	if _grass_rustles.size() >= 32:
		_grass_rustles.remove_at(0)
	_grass_rustles.append({"cell_pos": cell, "age": 0.0,
			"duration": float(PresentationConfig.TALL_GRASS_RUSTLE_SEC)})
	queue_redraw()


## 推进高草动画（`TownView._process` 每帧调）。无动画 ⇒ 直接返回零开销；
## 有动画 ⇒ 逐条 age+=delta、剪掉过期的，并 queue_redraw。
func tick_grass_fx(delta: float) -> void:
	if _grass_rustles.is_empty():
		return
	for i in range(_grass_rustles.size() - 1, -1, -1):
		var r: Dictionary = _grass_rustles[i]
		r["age"] = float(r["age"]) + delta
		if float(r["age"]) >= float(r["duration"]):
			_grass_rustles.remove_at(i)
	queue_redraw()


## 当前进行中的高草动画条数（验收用）。
func active_rustle_count() -> int:
	return _grass_rustles.size()


## 快照时预算好的建筑屋顶绘制项（不含树冠 —— 树冠随 `_draw` 逐帧补）。
func _build_roof_items() -> Array:
	var out: Array = []
	if not split_roof_enabled:
		return out
	for p in _places:
		var pid := str(p.get("id", ""))
		var btex := building_for_place(pid)
		if btex == null:
			continue
		for vr in WorldObstacles.building_visual_rects_px(pid, p["rect"]):
			out.append({
				"tex": btex,
				"dst": Rect2(vr.position.x, vr.position.y,
						vr.size.x, vr.size.y * WorldObstacles.ROOF_SPLIT_RATIO),
				"src": Rect2(0.0, 0.0, 96.0, 54.0),
			})
	return out


## 应用快照。这是**唯一**的数据入口。
func apply_snapshot(snapshot: Dictionary) -> void:
	var places_raw: Variant = snapshot.get("places", null)
	_places = []

	if places_raw is Array:
		for p in (places_raw as Array):
			if not (p is Dictionary):
				continue
			var pd: Dictionary = p
			var rect: Rect2 = PresentationConfig.grid_rect_to_px(pd.get("rect", []))
			if rect.size == Vector2.ZERO:
				# 无 rect 的地点跳过绘制（降级：不崩，只是不画）
				continue
			var pid := str(pd.get("id", ""))
			var tags_v: Variant = pd.get("tags", [])
			_places.append({
				"id": pid,
				"name": str(pd.get("name", "")),
				"rect": rect,
				"color": PresentationConfig.place_color(tags_v),
				"tags": tags_v if tags_v is Array else [],
			})
	_degraded = _places.is_empty()
	_recompute_world_size()
	# 🔴 W-C111：统一路网预算（栅格化→闭合→矩形合并→路缘）——签名缓存，
	#    地点布局不变 ⇒ 0 开销（6b 快照中位数不吃这笔账）。
	_rebuild_road_network()
	# 🔴 W-C108：实体碰撞矩形 + 建筑屋顶项随快照重算（`_places` 的 rect 已是像素
	#    Rect2，`all_solid_rects_px` 原样支持）；树冠项在 `_draw()` 里逐帧补。
	_solids_px = WorldObstacles.all_solid_rects_px(_places)
	_roof_items_baked = _build_roof_items()
	_roof_items = _roof_items_baked
	queue_redraw()


## 地图尺寸 = max(地点包围盒, world_config 的 map 声明尺寸 —— yield_ready 已缓存，不读盘)
func _recompute_world_size() -> void:
	var declared: Vector2 = _declared_world_size
	if declared.x <= 0.0 or declared.y <= 0.0:
		var t: float = float(PresentationConfig.px_per_cell())
		declared = Vector2(400.0 * t, 300.0 * t)   # yield_ready 未跑时的兜底（与旧口径一致）

	var bounds: Rect2 = Rect2()
	var first: bool = true
	for p in _places:
		var r: Rect2 = p["rect"]
		if first:
			bounds = r
			first = false
		else:
			bounds = bounds.merge(r)

	if first:
		_world_size_px = declared
	else:
		_world_size_px = Vector2(
			maxf(declared.x, bounds.position.x + bounds.size.x),
			maxf(declared.y, bounds.position.y + bounds.size.y)
		)


## 地图像素尺寸（相机用它做边界夹取）
func world_size_px() -> Vector2:
	return _world_size_px


## 当前是否处于降级态（快照里一个地点都没有）
func is_degraded() -> bool:
	return _degraded


func place_count() -> int:
	return _places.size()


## ============================================================
## 🔴 W-C111：统一路网预算 —— 16px 格栅格化 + 草缝闭合 + 矩形合并 + 路缘
## ============================================================

## 🔴 W-C112：布局签名 = 世界尺寸 + 街道数。道路静态（town_roads.json 编译期定死）
##    ⇒ 同一世界里整个路网预算只跑一次；快照逐 tick 重喂 ⇒ 签名稳定 ⇒ 0 开销。
func _road_layout_sig() -> String:
	return "%dx%d#%d" % [int(_world_size_px.x), int(_world_size_px.y),
			TownRoads.road_count()]


## farm_plot 的格子矩形（闭合时跳过——可耕地里不铺"补缝路"）；无该地点 ⇒ 空矩形。
func _farm_cells_rect() -> Rect2i:
	for p in _places:
		if str(p.get("id", "")) == "farm_plot":
			var r: Rect2 = p["rect"]
			var x0 := int(floor(r.position.x / 16.0))
			var y0 := int(floor(r.position.y / 16.0))
			return Rect2i(x0, y0,
					int(ceil(r.end.x / 16.0)) - x0, int(ceil(r.end.y / 16.0)) - y0)
	return Rect2i(-9999, -9999, 0, 0)


## 🔴 W-C111：路网重建（只在布局签名变化时跑）：
##   ① 栅格化：`TownRoads.cell_grid`（town_roads.json 街道中心线，石板 3 格/泥土 2 格，石>泥）
##   ② 闭合：1~2 格被困草缝填成次优级路面（平行路间不再夹剃刀草缝）
##   ③ 行扫描矩形合并：`_road_*_segs` 100% 互不相交
##   ④ 路缘：草侧 2px 外缘带（不叠路面）+ 石↔泥 2px 路缘（石缘内侧）
func _rebuild_road_network() -> void:
	var sig := _road_layout_sig()
	if sig == _road_cache_sig and _road_grid_w > 0:
		return
	_road_cache_sig = sig

	const CELL := 16.0
	var river_x: int = int(WorldObstacles.RIVER_WEST_CELL_X)
	var gw: int = maxi(1, int(ceil(_world_size_px.x / CELL)))
	var gh: int = maxi(1, int(ceil(_world_size_px.y / CELL)))
	_road_grid_w = gw
	_road_grid_h = gh
	# 🔴 W-C112 ① 栅格化：直接取 `TownRoads.cell_grid`（town_roads.json 12 条
	#    街道中心线，石 3 格/泥 2 格、石压泥、x 钳东大河以西）。
	#    `.duplicate()` —— 闭合会原地改格，不能污染 TownRoads 的静态缓存。
	_road_grid = TownRoads.cell_grid(gw, gh).duplicate()
	_road_dirt_segs.clear()
	_road_stone_segs.clear()
	_road_outer_edges.clear()
	_road_curb_edges.clear()

	var xmax: int = mini(gw - 1, river_x - 1)
	var bx0 := gw; var by0 := gh; var bx1 := -1; var by1 := -1
	for cy in range(gh):
		for cx in range(xmax + 1):
			if _road_grid[cy * gw + cx] != 0:
				bx0 = mini(bx0, cx); bx1 = maxi(bx1, cx)
				by0 = mini(by0, cy); by1 = maxi(by1, cy)
	if bx1 < 0:
		return   # 一条路都没有 ⇒ 空路网
	# 闭合扫描域 = 道路包围盒 ±2（补缝只在既有路 2 格邻域内发生）
	var scan := Rect2i(maxi(0, bx0 - 2), maxi(0, by0 - 2),
			mini(xmax, bx1 + 2) - maxi(0, bx0 - 2) + 1,
			mini(gh - 1, by1 + 2) - maxi(0, by0 - 2) + 1)
	var farm := _farm_cells_rect()
	# ② 横/纵交替闭合到不动点（纵填可能反向生出横缝），上限 3 轮保险
	for _round in 3:
		var ch1 := _close_slivers(true, farm, scan)
		var ch2 := _close_slivers(false, farm, scan)
		if not (ch1 or ch2):
			break
	# ③ 行扫描合并为最大化不相交矩形
	for v in [1, 2]:
		var dst: Array[Rect2] = _road_dirt_segs if v == 1 else _road_stone_segs
		var active := {}
		for cy in range(gh):
			var seen := {}
			var cx := 0
			while cx <= xmax:
				if _road_grid[cy * gw + cx] == v:
					var x_end := cx
					while x_end + 1 <= xmax and _road_grid[cy * gw + x_end + 1] == v:
						x_end += 1
					var key := "%d,%d" % [cx, x_end]
					if active.has(key):
						var rr: Rect2 = active[key]
						rr.size.y += CELL
						active[key] = rr
					else:
						active[key] = Rect2(cx * CELL, cy * CELL, (x_end - cx + 1) * CELL, CELL)
					seen[key] = true
					cx = x_end + 1
				else:
					cx += 1
			for k in active.keys():
				if not seen.has(k):
					dst.append(active[k])
					active.erase(k)
		for k in active.keys():
			dst.append(active[k])
	# ④ 路缘收集（同向连续格 → 合并长条）
	var ov := {}   # 竖向草影：x_px → Array[y_px]
	var oh := {}   # 横向草影：y_px → Array[x_px]
	var cv := {}   # 竖向路缘：x_px → Array[y_px]
	var ch := {}   # 横向路缘：y_px → Array[x_px]
	for cy in range(gh):
		for cx in range(xmax + 1):
			var v: int = _road_grid[cy * gw + cx]
			if v == 0:
				continue
			if cx - 1 < 0 or _road_grid[cy * gw + cx - 1] == 0:
				_edge_cell(ov, cx * CELL - 2.0, cy * CELL)
			elif v == 2 and _road_grid[cy * gw + cx - 1] == 1:
				_edge_cell(cv, cx * CELL, cy * CELL)
			if cx + 1 >= river_x or cx + 1 >= gw or _road_grid[cy * gw + cx + 1] == 0:
				_edge_cell(ov, (cx + 1) * CELL, cy * CELL)
			elif v == 2 and _road_grid[cy * gw + cx + 1] == 1:
				_edge_cell(cv, (cx + 1) * CELL - 2.0, cy * CELL)
			if cy - 1 < 0 or _road_grid[(cy - 1) * gw + cx] == 0:
				_edge_cell(oh, cy * CELL - 2.0, cx * CELL)
			elif v == 2 and _road_grid[(cy - 1) * gw + cx] == 1:
				_edge_cell(ch, cy * CELL, cx * CELL)
			if cy + 1 >= gh or _road_grid[(cy + 1) * gw + cx] == 0:
				_edge_cell(oh, (cy + 1) * CELL, cx * CELL)
			elif v == 2 and _road_grid[(cy + 1) * gw + cx] == 1:
				_edge_cell(ch, (cy + 1) * CELL - 2.0, cx * CELL)
	_merge_edge_runs(ov, true, _road_outer_edges)
	_merge_edge_runs(oh, false, _road_outer_edges)
	_merge_edge_runs(cv, true, _road_curb_edges)
	_merge_edge_runs(ch, false, _road_curb_edges)


## 1~2 格被困草缝闭合（横向或纵向单趟；读快照写活格，防级联超 2 格）。
##    空格两侧 1..2 格内都有路 ⇒ 填 mini(左,右)（一泥一石⇒泥、双石⇒石）。返回是否改动。
func _close_slivers(horizontal: bool, farm: Rect2i, scan: Rect2i) -> bool:
	var snap := _road_grid.duplicate()
	var gw := _road_grid_w
	var gh := _road_grid_h
	var changed := false
	for cy in range(scan.position.y, scan.end.y):
		for cx in range(scan.position.x, scan.end.x):
			var i := cy * gw + cx
			if snap[i] != 0:
				continue
			if farm.has_point(Vector2i(cx, cy)):
				continue
			var a := -1; var b := -1
			for d in [1, 2]:
				if horizontal:
					if a < 0 and cx - d >= 0 and snap[i - d] != 0:
						a = snap[i - d]
					if b < 0 and cx + d < gw and snap[i + d] != 0:
						b = snap[i + d]
				else:
					if a < 0 and cy - d >= 0 and snap[i - d * gw] != 0:
						a = snap[i - d * gw]
					if b < 0 and cy + d < gh and snap[i + d * gw] != 0:
						b = snap[i + d * gw]
			if a > 0 and b > 0:
				_road_grid[i] = mini(a, b)
				changed = true
	return changed


## 往 {axis_px → Array[cross_px]} 表登记一条 2px 路缘元胞。
func _edge_cell(m: Dictionary, axis_px: float, cross_px: float) -> void:
	if not m.has(axis_px):
		m[axis_px] = []
	(m[axis_px] as Array).append(cross_px)


## 把同一条轴线上的连续 2px 元胞合并成长条矩形（vertical=true ⇒ 条是竖的）。
func _merge_edge_runs(m: Dictionary, vertical: bool, out: Array[Rect2]) -> void:
	for ak in m.keys():
		var xs: Array = m[ak]
		xs.sort()
		var a0: float = xs[0]
		var a1: float = xs[0] + 16.0
		for i in range(1, xs.size()):
			var v: float = xs[i]
			if v <= a1 + 0.5:
				a1 = v + 16.0
			else:
				out.append(Rect2(ak, a0, 2.0, a1 - a0) if vertical
						else Rect2(a0, ak, a1 - a0, 2.0))
				a0 = v; a1 = v + 16.0
		out.append(Rect2(ak, a0, 2.0, a1 - a0) if vertical
				else Rect2(a0, ak, a1 - a0, 2.0))


## 🔴 W-C112 门前小院：场地铺装范围。
##   · farm_plot 精确整块 r（== GameState 可耕区，W-C111）
##   · plaza/market/river_bank/dock 整区铺地皮（缘留 24px 草皮）
##   · forest_path 只铺中央一片泥土 clearing，外圈留茂密青草地
##   · 其余**有建筑**地点：地皮只画「门前小院」—— 楼底 10px 起、宽为楼视宽 80%、
##     底边 == r.end.y（贴着街/广场/渡口/支线，出院即上路）；建筑两侧与屋后留草。
##   · 无建筑的其余地点：整块 r。
func _place_pad_for(p: Dictionary) -> Rect2:
	var r: Rect2 = p["rect"]
	var pid := str(p.get("id", ""))
	if pid == "farm_plot":
		# 🔴 W-C111：自留地地皮 = `GameState._in_farm_plot` 可耕区 **1:1** —
		#        不再内缩（旧 grow(-24) 会留一圈"画得不是田、其实能耕"的错位带）。
		return r
	if ["plaza", "market", "river_bank", "dock"].has(pid):
		if r.size.x > 160.0 and r.size.y > 160.0:
			return r.grow(-24.0)
		return r
	if pid == "forest_path":
		if r.size.x > 200.0:
			var cw: float = r.size.x * 0.42
			var ch: float = r.size.y * 0.36
			var cc: Vector2 = r.get_center()
			return Rect2(cc.x - cw * 0.5, cc.y - ch * 0.5, cw, ch)
		return r
	if pid == "orchard":
		# 果园是露天地带 —— 「建筑」只是一棵 nat_orchard_tree，没有门脸，
		#        门前小院口径不适用（与 forest_path 同类处理）。
		return r
	if building_for_place(pid) != null:
		var vrs: Array[Rect2] = WorldObstacles.building_visual_rects_px(pid, r)
		if not vrs.is_empty():
			var vr: Rect2 = vrs[0]
			# 门前小院：从楼底-10px 起到场地底边（底边贴街，门朝街）
			return Rect2(vr.get_center().x - vr.size.x * 0.40,
					vr.end.y - 10.0, vr.size.x * 0.80,
					r.end.y - (vr.end.y - 10.0))
	return r


## 建筑摆放信息（供绘制层使用；返回 {tex, bx, by, bw, bh, bottom, cx}）。
func _building_draw_info(p: Dictionary) -> Dictionary:
	var pid := str(p.get("id", ""))
	var btex: Texture2D = building_for_place(pid)
	if btex == null:
		return {}
	var r: Rect2 = p["rect"]
	var bw: float
	var bh: float
	if r.size.x >= 260.0 and r.size.y >= 260.0:
		bw = 192.0    # 2.0×（96×96 → 192×192）
		bh = 192.0
	else:
		bw = minf(r.size.x, r.size.y) * 0.72   # 小地块：收进场内 72%
		bh = bw
	var cx: float = r.get_center().x
	var cy: float = r.get_center().y
	# 楼底对齐「场地中心略上」（-20：门廊在楼前，角色站楼前不压墙脚），
	# 与 `WorldObstacles.building_visual_rects_px` 同式 —— 两边几何必须一致。
	var bottom: float = clampf(cy - 20.0, r.position.y + bh + 8.0, r.end.y - 48.0)
	return {
		"tex": btex,
		"bx": cx - bw * 0.5,
		"by": bottom - bh,
		"bw": bw,
		"bh": bh,
		"bottom": bottom,
		"cx": cx,
	}


## 🔴 W-C111：世界 UV 对齐平铺 —— `texture_repeat = TEXTURE_REPEAT_ENABLED`（_ready 已开）
##    ⇒ `src_rect` 允许越出贴图边界并按 repeat 回绕；直接取 `src_rect = r`（世界像素）
##    使采样相位 == 世界坐标 mod 32 —— 路/地皮/水面/高草全部贴到**同一张**全局
##    32×32 网格上，T 字口 / 转角 / 相邻矩形之间再不错位。
func _draw_tiled_world(tex: Texture2D, r: Rect2) -> void:
	if tex == null or r.size.x <= 0.0 or r.size.y <= 0.0:
		return
	draw_texture_rect_region(tex, r, r)


func _draw() -> void:
	# 背景（比地图大，防相机露底）
	draw_rect(Rect2(Vector2(-4000, -4000), Vector2(20000, 20000)), PresentationConfig.BACKGROUND_COLOR, true)

	# 🔴 降级态（素材缺失）：网格 + 色块 + 老版白字 —— 与 W-C101 之前逐像素一致
	if _tile_tex == null:
		_draw_grid()
		var font: Font = ThemeDB.fallback_font
		for p in _places:
			var r: Rect2 = p["rect"]
			var c: Color = p["color"]
			draw_rect(r, c, true)
			draw_rect(r, PresentationConfig.PLACE_BORDER_COLOR, false, PresentationConfig.PLACE_BORDER_WIDTH)
			var label: String = str(p["name"])
			if label != "":
				var lsize: Vector2 = font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, PresentationConfig.PLACE_LABEL_FONT_SIZE)
				var pos: Vector2 = r.position + Vector2((r.size.x - lsize.x) * 0.5, r.size.y * 0.5)
				draw_string(font, pos, label, HORIZONTAL_ALIGNMENT_LEFT, -1,
					PresentationConfig.PLACE_LABEL_FONT_SIZE, Color(1, 1, 1, 0.72))
		return

	# ==================== 富瓦片模式（W-C106 六层） ====================
	# Layer 1 · 草地底：一次 draw_texture_rect 平铺整张图（repeat enabled ⇒ GPU 自己重复，
	#    不再像旧版 while 循环刷 3 万次 draw_texture）
	draw_texture_rect(_tile_tex, Rect2(Vector2.ZERO, _world_size_px), true)

	# 🔴 W-C109 Layer 1.5 · 东侧青溪大河：x ≥ 336 格（5376px）整条水域 + 西岸堤岸
	_draw_east_river()

	# 🔴 W-C110 Layer 1.7 · 郊区高草丛：草地之上、道路之下 —— 村道从草丛里干净穿过
	_draw_tall_grass()

	# Layer 2 · 道路（places.json edges ⇒ 中心点 L 形路；石板 48px / 泥土 32px）
	_draw_roads()

	# Layer 3 · 场地地皮（每个地点一块专属地皮 + 草皮缘 + 淡边）
	_draw_place_pads()

	# Layer 4 · 露天景物（plaza 石井木椅 / forest_path 树 / orchard 果树）
	# 🔴 W-C108：每帧以"快照预算的建筑屋顶"为底重建屋顶项，树冠在景物层追加
	_roof_items = _roof_items_baked.duplicate()
	_draw_scenery()

	# Layer 5 · 建筑（28 个有图地点；market 宽场画双摊）
	_draw_buildings()
	# 🔴 W-C107：世界空间名牌已移除 —— 地名只在大地图(MapOverlay)/HUD 上显示，
	#    主地图不再叠字（降级分支的老白字保留，那是唯一还能读地点名的兜底画面）


## 🔴 W-C109 Layer 1.5：东侧青溪大河 —— `x ≥ RIVER_WEST_CELL_X`（5376px）整条水域，
##    西岸一条 20px 石砌堤岸 + 3px 深色岸缘 + 泡沫线。画在草地之上、道路/地皮之下，
##    ⇒ 路与场地皮永远不会压到水面（碰撞同源：`WorldObstacles.all_solid_rects_*`）。
func _draw_east_river() -> void:
	var rx: float = float(WorldObstacles.RIVER_WEST_CELL_X) * float(PresentationConfig.px_per_cell())
	var h_ext: float = _world_size_px.y + 400.0
	var water_tex: Texture2D = _ground_tiles.get("water")
	var river := Rect2(rx, -200.0, maxf(0.0, _world_size_px.x - rx) + 400.0, h_ext)
	if water_tex != null:
		_draw_tiled_world(water_tex, river)
	else:
		draw_rect(river, Color(0.24, 0.54, 0.72, 0.72), true)
	# 西岸堤岸带（石板铺面；缺素材时退暖土色）
	var bank := Rect2(rx - 20.0, -200.0, 20.0, h_ext)
	var stone_tex: Texture2D = _ground_tiles.get("stone")
	if stone_tex != null:
		_draw_tiled_world(stone_tex, bank)
	else:
		draw_rect(bank, Color(0.56, 0.50, 0.40, 0.85), true)
	# 岸缘深色线（x = rx 水线）+ 水面泡沫细线（x = rx + 5）
	draw_rect(Rect2(rx, -200.0, 3.0, h_ext), Color(0.20, 0.18, 0.14, 0.55), true)
	draw_rect(Rect2(rx + 5.0, -200.0, 2.0, h_ext), Color(0.84, 0.94, 0.98, 0.45), true)


## 🔴 W-C110 Layer 1.7：郊区高草丛 —— 每块补丁先铺一层深绿地晕，再平铺
##    32×32 `tall_grass.png`（透明底 ⇒ 草甸从簇间缝里透出来），外圈一圈淡绿
##    叶缘勾边；活跃的踩踏动画（草浪亮脉冲 + 摇摆草茎 + 4 片像素飞叶）同层
##    画在草丛上、道路下。素材缺失 ⇒ 整段跳过（降级路本就不进这里）。
func _draw_tall_grass() -> void:
	if _tall_grass_tex == null:
		return
	for gr in _tall_grass_rects_px:
		draw_rect(gr, Color(0.14, 0.36, 0.14, 0.22), true)
		_draw_tiled_world(_tall_grass_tex, gr)
		draw_rect(gr, Color(0.20, 0.46, 0.20, 0.35), false, 2.0)
	# 踩踏晃动：t = age/duration ∈ [0,1]
	for r in _grass_rustles:
		var cp: Vector2 = r["cell_pos"]
		var t: float = clampf(float(r["age"]) / maxf(float(r["duration"]), 0.001), 0.0, 1.0)
		# ① 草浪：整格柔光脉冲（半透明亮绿，sin 起落一次）
		var pulse: float = 0.20 * sin(PI * t)
		if pulse > 0.02:
			draw_rect(Rect2(cp, Vector2(32.0, 32.0)).grow(-2.0),
					Color(0.50, 0.90, 0.45, pulse), true)
		# ② 5 根受惊草茎左右摇摆（相位错开，随 t 衰减）
		for i in 5:
			var sway: float = sin(t * TAU + float(i) * 1.31) * 2.0
			var bx: float = cp.x + 4.0 + float(i) * 5.5 + sway
			draw_rect(Rect2(bx, cp.y + 13.0, 2.0, 11.0),
					Color(0.60, 0.92, 0.52, 0.55 * (1.0 - t)), true)
		# ③ 4 片像素飞叶：草丛中下部抛起 → 前半程上扬 → 后半程飘落，x 正弦 flutter
		for i in 4:
			var fi: float = float(i)
			var fx: float = cp.x + 6.0 + fi * 6.5 + sin(t * 9.0 + fi * 1.7) * 3.0
			var fy: float = cp.y + 26.0 - sin(PI * t) * (10.0 + fi * 2.0) + t * t * 6.0
			draw_rect(Rect2(fx, fy, 2.5, 1.8),
					Color(0.55, 0.85, 0.40, 0.85 * (1.0 - t * 0.7)), true)


## Layer 2：道路 —— 🔴 W-C111 统一路网：
##    ① 路外缘 2px 草影带（只在草侧画一次 ⇒ 转角/交叉口零叠影、零横穿暗条）
##    ② 互不相交的泥/石矩形世界 UV 平铺（32px 砂浆线全场一张网，T 口不断线）
##    ③ 石↔泥交界 2px 路缘压线（石板缘内侧，平滑过渡）
func _draw_roads() -> void:
	var dirt_tex: Texture2D = _ground_tiles.get("path")
	var stone_tex: Texture2D = _ground_tiles.get("stone")
	for e in _road_outer_edges:
		draw_rect(e, Color(0.18, 0.26, 0.14, 0.42), true)
	if dirt_tex != null:
		for seg in _road_dirt_segs:
			_draw_tiled_world(dirt_tex, seg)
	else:
		for seg in _road_dirt_segs:
			draw_rect(seg, Color(0.45, 0.36, 0.25, 0.9), true)
	if stone_tex != null:
		for seg in _road_stone_segs:
			_draw_tiled_world(stone_tex, seg)
	else:
		for seg in _road_stone_segs:
			draw_rect(seg, Color(0.52, 0.53, 0.58, 0.9), true)
	for e in _road_curb_edges:
		draw_rect(e, Color(0.32, 0.34, 0.38, 0.55), true)


## Layer 3：场地地皮。普通地点整块铺专属地皮；river_bank / dock 是水陆复合地皮。
func _draw_place_pads() -> void:
	var border := Color(0.20, 0.18, 0.14, 0.35)
	for p in _places:
		var pid := str(p.get("id", ""))
		var r: Rect2 = p["rect"]
		var pad := _place_pad_for(p)
		if pid == "farm_plot":
			# 🔴 W-C111：农田 = 精确整块 r（== GameState 可耕区），世界 UV 平铺 +
			#    外侧 3px 田埂围栏 + 内缘 1px 细线 ⇒ 像素级可耕边界，道路永不压田。
			var farm_tex: Texture2D = _ground_tiles.get("farm")
			if farm_tex != null:
				_draw_tiled_world(farm_tex, r)
			draw_rect(r.grow(2.0), Color(0.36, 0.24, 0.14, 0.85), false, 3.0)
			draw_rect(r, Color(0.22, 0.15, 0.09, 0.45), false, 1.0)
			continue
		if pid == "river_bank":
			# 🔴 W-C109：真·青溪大河就在东缘外（x≥5376）⇒ 整块河西岸步道铺满至堤岸，
			#    不再画"半块假水面"；东缘一条石岸压顶与 `_draw_east_river` 堤岸呼应。
			var path_tex: Texture2D = _ground_tiles.get("path")
			if path_tex != null:
				_draw_tiled_world(path_tex, r)
			draw_rect(Rect2(r.end.x - 10.0, r.position.y, 10.0, r.size.y),
					Color(0.56, 0.50, 0.40, 0.55), true)
			draw_rect(r, border, false, 2.0)
			continue
		if pid == "dock":
			# 🔴 W-C109：整块石板码头铺到 x=336 岸线 + 木栈桥向东伸进大河 112px
			#    （栈桥在 Layer 3 ⇒ 画在水面之上，正好"架"进河里）。
			var stone_tex: Texture2D = _ground_tiles.get("stone")
			if stone_tex != null:
				_draw_tiled_world(stone_tex, r)
			draw_rect(r, border, false, 2.0)
			var rx_d: float = float(WorldObstacles.RIVER_WEST_CELL_X) * float(PresentationConfig.px_per_cell())
			var dcy: float = r.get_center().y
			var pier := Rect2(rx_d - 4.0, dcy - 36.0, 116.0, 72.0)
			draw_rect(pier, Color(0.55, 0.37, 0.22, 0.95), true)
			for i in range(1, 6):
				var ly: float = pier.position.y + pier.size.y * float(i) / 6.0
				draw_line(Vector2(pier.position.x + 2.0, ly), Vector2(pier.end.x - 2.0, ly),
						Color(0.30, 0.20, 0.12, 0.55), 2.0)
			for ey in [pier.position.y + 8.0, pier.end.y - 8.0]:
				draw_rect(Rect2(pier.end.x - 12.0, ey - 4.0, 9.0, 8.0),
						Color(0.35, 0.24, 0.14, 0.9), true)
			continue
		var gkey := ground_key_for_place(pid, p.get("tags", []))
		var gtex: Texture2D = _ground_tiles.get(gkey)
		if gtex != null:
			_draw_tiled_world(gtex, pad)
			draw_rect(pad, border, false, 2.0)


## 图集不是规则网格。只采样主体，用透明边距补回原摆位框，避免拉伸或移动树冠切线。
static func _scenery_sprite(sheet: Texture2D, frame: Rect2, region: Rect2) -> AtlasTexture:
	var sprite := AtlasTexture.new()
	sprite.atlas = sheet
	sprite.region = region
	sprite.margin = Rect2(region.position - frame.position, frame.size - region.size)
	sprite.filter_clip = true
	return sprite


## 树冠遮挡按含留白的原框分层；石头始终留在地面。
func _draw_tree_at(pos: Vector2, index: int) -> void:
	var sprite := _tree_sprites[index]
	var size := sprite.get_size()
	if not split_roof_enabled or index >= 3:
		draw_texture_rect(sprite, Rect2(pos, size * 2.0), false)
		return
	var cut := size.y * 0.68
	var trunk := Rect2(0.0, cut, size.x, size.y - cut)
	draw_texture_rect_region(sprite, Rect2(pos + trunk.position * 2.0, trunk.size * 2.0), trunk)
	var canopy := Rect2(0.0, 0.0, size.x, cut)
	_roof_items.append({
		"tex": sprite,
		"dst": Rect2(pos, canopy.size * 2.0),
		"src": canopy,
	})


## Layer 4：露天景物 —— plaza 石井木椅+四角树；forest_path 林间空地环树；
## orchard 庭院两翼果树。位置全部确定性（同快照同画面）。
func _draw_scenery() -> void:
	for p in _places:
		var pid := str(p.get("id", ""))
		var r: Rect2 = p["rect"]
		var pad := _place_pad_for(p)
		var cx: float = pad.get_center().x
		var cy: float = pad.get_center().y
		if _tree_sprites.is_empty() and pid != "plaza":
			continue
		if pid == "plaza":
			# 🔴 W-C108：石井/木椅整体上移到 `cy + PLAZA_WELL_OFFSET_Y`（≈场地中心北 310px）
			#    —— 广场中心留出 >250px 开阔空地给人群与移动测试；碰撞基座同源（WorldObstacles）。
			var wcy: float = cy + WorldObstacles.PLAZA_WELL_OFFSET_Y
			if _well != null:
				draw_texture_rect(_well, Rect2(cx - 48.0, wcy - 110.0, 96.0, 112.0), false)
			if _bench != null:
				draw_texture_rect(_bench, Rect2(cx - 140.0, wcy - 96.0, 76.0, 56.0), false)
				draw_texture_rect(_bench, Rect2(cx + 64.0, wcy - 96.0, 76.0, 56.0), false)
			if _tree_sprites.is_empty():
				continue
			# 四角各一棵树（内缩 ~60px），把大广场框得有生气
			var anchors := [
				pad.position + Vector2(60, 60),
				Vector2(pad.end.x - 60, pad.position.y + 60),
				Vector2(pad.position.x + 60, pad.end.y - 60),
				Vector2(pad.end.x - 60, pad.end.y - 60),
			]
			for i in 4:
				var index := i % 3
				var dp := _tree_sprites[index].get_size() * 2.0
				var pos: Vector2 = anchors[i]
				if pos.x > cx:
					pos.x -= dp.x
				if pos.y > cy:
					pos.y -= dp.y
				_draw_tree_at(pos, index)
		elif pid == "forest_path":
			# 外圈青草地环绕中央泥土 clearing：10 树 + 2 石，全部确定性落点，
			# 约束在 r.grow(-24) 内且不压 clearing
			var meadow := r.grow(-24.0)
			var fracs := [
				[0.06, 0.05, 0], [0.30, 0.04, 1], [0.55, 0.06, 2], [0.82, 0.05, 0],
				[0.10, 0.90, 1], [0.38, 0.92, 2], [0.63, 0.90, 0], [0.88, 0.91, 1],
				[0.04, 0.38, 2], [0.94, 0.55, 0],
				[0.18, 0.15, 3], [0.74, 0.82, 4],   # 两块小石
			]
			for f in fracs:
				var index := int(f[2])
				var dp := _tree_sprites[index].get_size() * 2.0
				var pos := r.position + Vector2(float(f[0]) * r.size.x, float(f[1]) * r.size.y)
				pos = pos.clamp(meadow.position + Vector2(30, 30), meadow.end - Vector2(110, 100))
				if pad.intersects(Rect2(pos, dp)):
					continue   # 不压中央 clearing
				_draw_tree_at(pos, index)
		elif pid == "orchard":
			# 6 棵果树分立 fitted courtyard 两翼的青草地上
			var meadow := r.grow(-24.0)
			var spots := [
				[pad.position.x - 64, pad.position.y + 16, 0],
				[pad.position.x - 58, pad.get_center().y - 30, 1],
				[pad.position.x - 96, pad.end.y - 104, 2],
				[pad.end.x + 14, pad.position.y + 26, 1],
				[pad.end.x + 22, pad.get_center().y - 20, 0],
				[pad.end.x + 2, pad.end.y - 114, 2],
			]
			for s in spots:
				var index := int(s[2])
				var dp := _tree_sprites[index].get_size() * 2.0
				var pos := Vector2(float(s[0]), float(s[1])).clamp(
					meadow.position + Vector2(24, 24), meadow.end - dp - Vector2(24, 24))
				_draw_tree_at(pos, index)


## Layer 5：建筑 —— 楼底对场地中心略下；market 宽场画双摊；底下一圈软影。
func _draw_buildings() -> void:
	for p in _places:
		var info := _building_draw_info(p)
		if info.is_empty():
			continue
		var pid := str(p.get("id", ""))
		var r: Rect2 = p["rect"]
		var bw: float = info["bw"]
		var bh: float = info["bh"]
		var by: float = info["by"]
		var tex: Texture2D = info["tex"]
		var left: float = info["bx"]
		var wide_market: bool = pid == "market" and r.size.x >= 560.0
		# 每栋楼各自一团收进楼底的软影（market 双摊 = 两团，不再一根黑杠桥空档）
		var shadow_col := Color(0.08, 0.08, 0.10, 0.18)
		var xs: Array = [info["cx"] - bw - 24.0, info["cx"] + 24.0] if wide_market else [left]
		for x in xs:
			draw_rect(Rect2(x + bw * 0.10, by + bh * 0.88, bw * 0.80, bh * 0.11),
				shadow_col, true)
			if split_roof_enabled:
				# 🔴 W-C108：只画下半 44% 实体墙脚；上半 56% 挑檐已在 apply_snapshot
				#    预算进 `_roof_items_baked`（BuildingRoofLayer 读取），此处不再重复追加。
				#    src 切在 96×96 贴图的 y=54（≈56%），dst 切在视觉矩形的 0.56 —— 同 `WorldObstacles` 口径。
				draw_texture_rect_region(tex,
					Rect2(x, by + bh * WorldObstacles.ROOF_SPLIT_RATIO,
							bw, bh * (1.0 - WorldObstacles.ROOF_SPLIT_RATIO)),
					Rect2(0.0, 54.0, 96.0, 42.0))
			else:
				draw_texture_rect(tex, Rect2(x, by, bw, bh), false)


func _draw_grid() -> void:
	var step: float = float(PresentationConfig.GRID_STEP_CELLS) * float(PresentationConfig.px_per_cell())
	if step <= 0.0:
		return
	var w: float = _world_size_px.x
	var h: float = _world_size_px.y
	var x: float = 0.0
	while x <= w:
		draw_line(Vector2(x, 0), Vector2(x, h),
			PresentationConfig.GRID_LINE_COLOR, PresentationConfig.GRID_LINE_WIDTH)
		x += step
	var y: float = 0.0
	while y <= h:
		draw_line(Vector2(0, y), Vector2(w, y),
			PresentationConfig.GRID_LINE_COLOR, PresentationConfig.GRID_LINE_WIDTH)
		y += step
