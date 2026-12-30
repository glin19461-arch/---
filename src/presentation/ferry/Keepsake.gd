## 小纸签上的木刻图案，也用于次晨的渡口回访。
extends Control
var motif := ""

static func sketch(host: Node,key: String,at: Vector2,k := 1.0) -> void:
	var p = new()
	p.motif=key
	p.position=at
	p.scale=Vector2.ONE*k
	p.mouse_filter=Control.MOUSE_FILTER_IGNORE
	host.add_child(p)

func _draw() -> void:
	var ink := Color("634232")
	var red := Color("a34026")
	var light := Color("ffdf91")
	draw_rect(Rect2(-36,32,72,3),Color("7254344a"))
	match motif:
		"bread":
			for r in [Rect2(-39,-4,78,19),Rect2(-33,-13,66,35),Rect2(-23,-20,46,46)]:
				draw_rect(r,ink)
				draw_rect(r.grow(-3),Color("cf7733"))
			draw_rect(Rect2(-35,-1,70,12),Color("ec9f45"))
			draw_rect(Rect2(-29,-9,58,16),Color("ec9f45"))
			draw_rect(Rect2(-20,-17,40,16),Color("ec9f45"))
			for x in [-18,-2,14]:
				for j in 4: draw_rect(Rect2(x-j*2,-13+j*4,6,4),light)
			draw_rect(Rect2(-23,18,46,5),Color("b75d29"))
		"tool":
			for turn in [-1,1]:
				draw_set_transform(Vector2.ZERO,turn*0.55)
				draw_rect(Rect2(-4,-31,9,64),ink)
				draw_rect(Rect2(-2,-29,4,36),Color("758588"))
				draw_rect(Rect2(-5,14,11,23),red)
				draw_rect(Rect2(-6,-32,12,9),ink)
			draw_set_transform(Vector2.ZERO)
			draw_circle(Vector2.ZERO,10,ink)
			draw_circle(Vector2.ZERO,5,light)
		"lamp":
			draw_line(Vector2(0,-44),Vector2(0,41),ink,3)
			draw_rect(Rect2(-14,-33,28,63),ink)
			draw_rect(Rect2(-22,-24,44,46),red)
			draw_rect(Rect2(-27,-15,54,30),red)
			for x in [-16,-6,4,14]:
				draw_rect(Rect2(x,-21+abs(x)/3,4,40-abs(x)*0.6),Color("e78236"))
			draw_rect(Rect2(-7,-17,14,32),light)
			draw_rect(Rect2(-3,29,6,11),red)
