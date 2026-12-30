## 沿旧路配置栽植带。只算一次，给岔口、建筑、人物和可交互物留净空。
extends Node2D
const TREES := preload("res://assets/tiles/trees.png")
const PROPS := preload("res://assets/tiles/props.png")
const CROWNS := [Rect2(11,7,27,39),Rect2(54,11,28,35),Rect2(53,48,31,38)]
const PETALS := [Color("f7d680"),Color("f5e7ba"),Color("e98968"),Color("9ca455")]
var plants: Array[Vector2]=[]
var trunks: Array[Vector2]=[]
var bases: Array=[]

func plan(buildings: Array,actors: Array) -> void:
	var reserved := buildings.duplicate()
	var routes: Dictionary=JSON.parse_string(FileAccess.get_file_as_string("res://config/town_roads.json"))
	var roads: Array[Rect2]=[]
	for road in routes.roads:
		var a := Vector2(road.from[0],road.from[1])*16
		var b := Vector2(road.to[0],road.to[1])*16
		roads.append(Rect2(a,b-a).abs())
		reserved.append(roads.back().grow(61))
	for p in actors: reserved.append(Rect2(p-Vector2(95,86),Vector2(190,172)))
	var rng := RandomNumberGenerator.new()
	rng.seed=6882
	for road in roads:
		var dir := road.size.normalized()
		var verge := Vector2(-dir.y,dir.x)
		for side in [-1,1]:
			var along := 65.0
			while along<road.size.length()-46:
				var p: Vector2 = road.position+dir*along+verge*side*rng.randf_range(94,170)
				along+=rng.randf_range(84,174)
				if p.x<245 or p.y<291 or p.x>4680 or p.y>4280: continue
				var box := Rect2(p-Vector2(48,92),Vector2(96,106))
				var clear := true
				for area in reserved:
					if area.intersects(box):
						clear=false
						break
				if not clear: continue
				plants.append(p.round())
				if rng.randf()<0.62:
					trunks.append(p.round())
					reserved.append(box)
					bases.append(Rect2(p-Vector2(12,8),Vector2(24,14)))
	queue_redraw()

func _draw() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed=661
	for p in plants:
		draw_set_transform(p,0,Vector2(1,0.44))
		draw_circle(Vector2.ZERO,64,Color("4b622d37"))
		draw_circle(Vector2(17,4),43,Color("1d41273d"))
		draw_set_transform(Vector2.ZERO)
		for i in 7:
			var q := p+Vector2(rng.randi_range(-54,54),rng.randi_range(-14,23))
			draw_rect(Rect2(q.x,q.y,7,3),Color("32482794"))
			draw_rect(Rect2(q.x+2,q.y-5,3,6),Color("98ad52"))
			draw_rect(Rect2(q.x,q.y-6,5,4),PETALS[rng.randi_range(0,3)])
		if rng.randf()<.19:
			draw_texture_rect_region(PROPS,Rect2(p-Vector2(47,34),Vector2(94,29)),Rect2(12,10,31,10))
	for p in trunks:
		var src: Rect2=CROWNS[rng.randi_range(0,2)]
		var size := (src.size*rng.randf_range(1.95,2.72)).round()
		draw_set_transform(p,0,Vector2(1,.36))
		draw_circle(Vector2(-16,8),size.x*.58,Color("12353850"))
		draw_set_transform(Vector2.ZERO)
		draw_texture_rect_region(TREES,Rect2(p-Vector2(size.x*.5,size.y),size),src)
