## 街角摊棚、铺装、灯笼与投影。摆位避开路口，基座同时用于寻路和手动碰撞。
extends Node2D
const STALLS := [Vector2(2868,2256),Vector2(2980,2225),Vector2(3460,2226),Vector2(3568,2270),Vector2(4860,2232),Vector2(5106,2198),Vector2(2666,1848),Vector2(2008,2210)]
const ROWS := [[2680,2174,3710],[4740,2190,5320],[2070,2210,2510],[2700,1757,3190],[2880,3430,3550],[619,2100,1274],[984,2784,1676],[3880,2236,4310],[3590,782,3872]]
const WOOD := Color("543738")
const FABRIC := [Color("993d2e"),Color("21666a"),Color("bf7941")]
var phase := 0
var pool: GradientTexture2D

func _ready() -> void:
	pool=GradientTexture2D.new()
	pool.width=128
	pool.height=128
	pool.fill=GradientTexture2D.FILL_RADIAL
	pool.fill_from=Vector2(0.5,0.5)
	pool.fill_to=Vector2(0.5,1)
	pool.gradient=Gradient.new()
	pool.gradient.colors=PackedColorArray([Color("fff3aabc"),Color("ffbd6058"),Color("eb923a11"),Color("e58a3800")])
	pool.gradient.offsets=PackedFloat32Array([0,.19,.65,1])

func bases() -> Array:
	var list := []
	for p in STALLS: list.append(Rect2(p-Vector2(41,17),Vector2(82,29)))
	return list

func _stall(p: Vector2,j: int) -> void:
	draw_set_transform(p)
	var color: Color=FABRIC[j%3]
	draw_rect(Rect2(-47,-3,112,21),Color("162d344a"))
	for x in [-41,35]:
		draw_rect(Rect2(x,-83,6,89),WOOD)
		draw_rect(Rect2(x,-82,2,84),Color("b57147"))
	draw_rect(Rect2(-45,-39,91,44),WOOD)
	for i in 5:
		draw_rect(Rect2(-41,-31+i*7,83,5),Color("945333"))
	draw_rect(Rect2(-46,-38,93,6),Color("efbd71"))
	for i in 6:
		draw_rect(Rect2(-39+14*i,-45,11,7),Color("d89444") if i%2 else Color("9aa353"))
		draw_rect(Rect2(-37+14*i,-47,7,3),Color("f7d788"))
	draw_rect(Rect2(-53,-82,106,24),WOOD)
	for i in 9:
		var x := -50+i*11
		var paint := color if i%2==0 else Color("ead3a3")
		draw_rect(Rect2(x,-81,11,24),paint)
		draw_rect(Rect2(x,-62,11,7),paint.darkened(.25))
		draw_rect(Rect2(x+2,-55,7,3),paint.darkened(.35))
	draw_rect(Rect2(-45,-85,90,4),WOOD)
	draw_set_transform(Vector2.ZERO)

func _lantern(p: Vector2,night: bool) -> void:
	if night: draw_texture_rect(pool,Rect2(p-Vector2(112,112),Vector2(224,224)),false)
	draw_set_transform(p)
	draw_rect(Rect2(-1,-19,2,43),WOOD)
	draw_rect(Rect2(-7,-12,14,24),WOOD)
	draw_rect(Rect2(-10,-9,20,18),Color("a23525"))
	draw_rect(Rect2(-7,-8,14,16),Color("f3833c") if night else Color("cf472a"))
	draw_rect(Rect2(-3,-7,6,14),Color("fff4ad") if night else Color("f5af50"))
	draw_rect(Rect2(-2,13,4,8),Color("b94425"))
	draw_set_transform(Vector2.ZERO)

func _draw() -> void:
	var night := phase in [2,5]
	var r := RandomNumberGenerator.new()
	r.seed=712
	# 广场旧石拼花。让公告板和小林的约见点在大片同色地砖中容易辨认。
	var center := Vector2(3180,2420)
	for radius in [126,132,190,194]:
		draw_arc(center,radius,0,TAU,48,Color("4f3c333f") if radius%2==0 and radius!=132 else Color("ffdfa251"),3)
	for i in 24:
		var p := center+Vector2.from_angle(i*PI/12)*161
		draw_set_transform(p,i*PI/12)
		draw_rect(Rect2(-11,-11,22,22),Color("634a3329"))
		draw_rect(Rect2(-6,-6,12,12),Color("fbe3ac47"))
	draw_set_transform(Vector2.ZERO)
	for i in 200:
		var p := center+Vector2(r.randf_range(-520,520),r.randf_range(-307,312))
		draw_rect(Rect2(p,Vector2(5,3)),Color("ba782e72") if i%2 else Color("ede4a187"))
	for i in STALLS.size(): _stall(STALLS[i],i)
	for row in ROWS:
		var width: int=row[2]-row[0]
		var count := maxi(2,int(width/102.0))
		for x in [row[0],row[2]]:
			draw_rect(Rect2(x-3,row[1]-87,7,123),WOOD)
			draw_rect(Rect2(x-3,row[1]-87,2,119),Color("b08555"))
		var last: Vector2
		for i in range(count*4+1):
			var t := float(i)/(count*4)
			var point := Vector2(row[0]+roundf(width*t),row[1]-81+roundf(30*sin(PI*t)))
			if i>0: draw_line(last,point,Color("393534"),2)
			if i%4==0: _lantern(point+Vector2(0,17),night)
			last=point
	if night:
		for p in [Vector2(3180,2370),Vector2(5208,2362),Vector2(3008,1872),Vector2(1158,2240),Vector2(720,2230),Vector2(2920,3530)]:
			draw_texture_rect(pool,Rect2(p-Vector2(144,144),Vector2(288,288)),false,Color(1,1,1,.59))
