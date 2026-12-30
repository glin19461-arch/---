## 案件场景沿用 MapRenderer 与墙脚几何，自动步行与手动使用同一组障碍。
extends Node2D
var grid := AStarGrid2D.new()
var path := PackedVector2Array()
var marks := {}
var path_layer := Node2D.new()
var night := false
var released := false
var final_jobs := {}
var ending := ""
const TREES = preload("res://assets/tiles/trees.png")
const PROPS = preload("res://assets/tiles/props.png")
const TREE_PARTS := [Rect2(11,7,27,39),Rect2(54,11,28,35),Rect2(53,48,31,38)]
const CELL := 16.0
const ORIGIN := Vector2(8,8)

func setup(solids: Array, anchors: Dictionary) -> void:
	add_child(path_layer)
	path_layer.draw.connect(_draw_path)
	marks = anchors
	grid.region = Rect2i(0,0,336,300)
	grid.cell_size = Vector2.ONE*CELL
	grid.offset = ORIGIN
	grid.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_NEVER
	grid.default_compute_heuristic = AStarGrid2D.HEURISTIC_MANHATTAN
	grid.default_estimate_heuristic = AStarGrid2D.HEURISTIC_MANHATTAN
	grid.update()
	# 以街道成本 1 为下界，避免启发式高估后直穿草地。
	grid.fill_weight_scale_region(grid.region,7.0)
	grid.fill_weight_scale_region(Rect2i(160,120,80,60),1.12)
	grid.fill_weight_scale_region(Rect2i(296,138,40,24),1.12)
	grid.fill_weight_scale_region(Rect2i(71,139,4,12),1.1)
	grid.fill_weight_scale_region(Rect2i(186,116,4,6),1.1)
	for area in solids:
		var r: Rect2 = area.grow(23.0)
		var from := Vector2i((r.position/CELL).floor())
		var to := Vector2i((r.end/CELL).ceil())
		var cells := Rect2i(from,to-from).intersection(grid.region)
		if cells.has_area(): grid.fill_solid_region(cells)
	var data: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://config/town_roads.json"))
	for road in data.roads:
		var a := Vector2i(road.from[0],road.from[1])
		var b := Vector2i(road.to[0],road.to[1])
		var r := Rect2i(a,b-a).abs().grow(1).intersection(grid.region)
		if r.has_area(): grid.fill_weight_scale_region(r,1.0)

func nearest(p: Vector2) -> Vector2i:
	var base := Vector2i((p/CELL).floor())
	for ring in 16:
		for dy in range(-ring,ring+1):
			for dx in range(-ring,ring+1):
				var cell := base + Vector2i(dx,dy)
				if grid.is_in_boundsv(cell) and not grid.is_point_solid(cell): return cell
	return base

func navigate(a: Vector2, b: Vector2) -> void:
	path = grid.get_point_path(nearest(a),nearest(b))
	refresh_path()

func reset() -> void:
	path.clear()
	refresh_path()

func refresh_path() -> void:
	path_layer.queue_redraw()

func _draw_path() -> void:
	for j in range(0,path.size(),3):
		path_layer.draw_circle(path[j],4.5,Color("133d3ae0"))
		path_layer.draw_circle(path[j],2.9,Color("ffe5a0"))
	if not path.is_empty():
		path_layer.draw_arc(path[path.size()-1],10,0,TAU,16,Color("ffcf76"),2)

func _tree(p: Vector2, variant: int, scale_px: float) -> void:
	var src: Rect2 = TREE_PARTS[variant%3]
	var extent := src.size * scale_px
	draw_set_transform(p,0,Vector2(1.0,0.36))
	draw_circle(Vector2.ZERO,extent.x*0.47,Color("112d2a45"))
	draw_set_transform(Vector2.ZERO)
	draw_texture_rect_region(TREES,Rect2(p-Vector2(extent.x*0.5,extent.y),extent),src)

func _dock() -> void:
	for i in 4:
		var y := 2265+i*98
		for x in [5362,5394]:
			if x==5394 and i in [1,2]: continue
			draw_rect(Rect2(x-7,y,14,28),Color("523728"))
			draw_rect(Rect2(x-7,y+2,14,5),Color("c0915c"))
			draw_rect(Rect2(x-4,y-4,8,5),Color("edbd80"))
	for x in [4860,5150]:
		draw_texture_rect_region(PROPS,Rect2(x,2488,70,47),Rect2(13,42,28,19))
	for i in 5:
		for x in [4750,5108]:
			draw_texture_rect_region(PROPS,Rect2(x+i*40,2560,40,34),Rect2(12,10,31,25))
	# 西岸停泊的小篷船。
	draw_set_transform(Vector2(5478,2318))
	for i in 6:
		draw_rect(Rect2(-82+i*4,30+i*5,160-i*13,3),Color("123e4c51"))
	for i in 8:
		draw_rect(Rect2(-87+i*6,i*4,174-i*12,5),Color("513930") if i%2 else Color("6c4630"))
	draw_rect(Rect2(-84,0,168,4),Color("e1a560"))
	for x in [-51,33]:
		draw_rect(Rect2(x,-35,5,36),Color("563e30"))
	for i in 9:
		var h := roundf(18*sqrt(1-pow((i-4)/4.5,2)))
		draw_rect(Rect2(-62+12*i,-27-h,12,h+18),Color("c19562") if i%2 else Color("ae7645"))
	draw_rect(Rect2(58,-38,4,38),Color("443828"))
	draw_rect(Rect2(51,-30,18,17),Color("c77537"))
	draw_rect(Rect2(54,-27,12,11),Color("ffda7b"))
	for i in 9:
		draw_line(Vector2(-55+i*12,-10),Vector2(-55+i*12,-24-17*sin(PI*(i+0.5)/9.0)),Color("815133"),2)
	for i in 7:
		draw_rect(Rect2(-65+i*6,6+i*3,58-i*4,1),Color("bf8750"))
	draw_rect(Rect2(54,-29,12,15),Color("ffe29a"))
	draw_line(Vector2(-79,4),Vector2(-99,-34),Color("9c7650"),2)
	draw_set_transform(Vector2.ZERO)

func _streets() -> void:
	var rand := RandomNumberGenerator.new()
	rand.seed = 613
	for i in 280:
		var x := rand.randi_range(900,5350)
		var y := rand.randi_range(2440,2650)
		if x<2560 or (x>3840 and x<4715):
			draw_rect(Rect2(x,y,5,3),Color("d1bb64"))
			draw_rect(Rect2(x+3,y-3,2,3),Color("ffe4ae"))
	for i in 28:
		var x := 950+i*152
		if x<2450 or (x>3850 and x<4710):
			_tree(Vector2(x,rand.randi_range(2535,2610)),i,rand.randf_range(1.9,3.1))
	for p in [Vector2(4800,2278),Vector2(4900,2244),Vector2(5280,2280),Vector2(4765,2570),Vector2(5287,2643),Vector2(2816,1908),Vector2(3183,1830),Vector2(989,2286),Vector2(1337,2295)]:
		_tree(p,rand.randi_range(0,2),3.1)
	for i in 3:
		draw_texture_rect_region(PROPS,Rect2(2772+i*55,1929,55,38),Rect2(12,10,31,25))

func _draw() -> void:
	_streets()
	_dock()
	# 木牌、旧票箱与灯火。场景交互范围使用同一组地标。
	if marks.is_empty(): return
	var p: Vector2 = marks.notice
	for dx in [-27,22]:
		draw_rect(Rect2(p+Vector2(dx,-53),Vector2(6,60)),Color("593827"))
	draw_rect(Rect2(p-Vector2(39,60),Vector2(78,55)),Color("543627"))
	draw_rect(Rect2(p-Vector2(32,55),Vector2(64,44)),Color("ecd7aa"))
	for h in (0 if ending=="hold" else (7 if released else 5)):
		draw_rect(Rect2(p+Vector2(-20,-47+h*7),Vector2(40-h*2,2)),Color("805a40"))
	if released and ending!="hold":
		draw_rect(Rect2(p+Vector2(15,-27),Vector2(10,10)),Color("a53f2c"))
	if released and final_jobs.get("tool")=="after":
		for x in [-37,27]:
			draw_rect(Rect2(p+Vector2(x,-18),Vector2(10,10)),Color("b56a2e"))
			draw_rect(Rect2(p+Vector2(x+2,-16),Vector2(4,4)),Color("ffd582"))
	if released and final_jobs.get("bread")=="reserve":
		var tray := Vector2(5060,2336)
		draw_rect(Rect2(tray-Vector2(26,13),Vector2(52,28)),Color("753e28"))
		draw_rect(Rect2(tray-Vector2(24,16),Vector2(48,24)),Color("b57e4e"))
		draw_rect(Rect2(tray-Vector2(12,14),Vector2(17,13)),Color("fff2cf"))
		draw_rect(Rect2(tray-Vector2(10,13),Vector2(13,5)),Color("81593d"))
		for x in [11,15]: draw_rect(Rect2(tray+Vector2(x,-14),Vector2(2,19)),Color("502f26"))
	var board := Vector2(3180,2370)
	draw_rect(Rect2(board-Vector2(46,60),Vector2(92,56)),Color("5a3926"))
	for i in 3:
		draw_rect(Rect2(board-Vector2(39-i*26,52),Vector2(22,39)),Color("eed7a2") if i!=1 else Color("c0d5bf"))
	draw_rect(Rect2(p-Vector2(45,65),Vector2(90,7)),Color("293638"))
	var box: Vector2 = marks.box + Vector2(-62,16)
	draw_rect(Rect2(box-Vector2(21,19),Vector2(42,26)),Color("633c2d"))
	draw_rect(Rect2(box-Vector2(22,21),Vector2(44,11)),Color("bb7944"))
	draw_rect(Rect2(box-Vector2(5,13),Vector2(10,8)),Color("ffdd8f"))
	for x in [4830, 4940, 5250, 5310, 1080, 1250, 2920, 3092,630,810]:
		var y := 2320 if x>4000 else (2240 if x<1800 else 1872)
		if night:
			for r in range(84,12,-6): draw_circle(Vector2(x,y-40),r,Color("ffb4430a"))
		draw_rect(Rect2(x,y-61,4,65),Color("473b31"))
		draw_rect(Rect2(x-8,y-54,20,24),Color("a3492f"))
		draw_rect(Rect2(x-6,y-51,16,18),Color("ffc471"))
		draw_line(Vector2(x-10,y-55),Vector2(x+14,y-55),Color("3b3932"),4)
