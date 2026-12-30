extends Control

const I = preload("res://src/presentation/ferry/Ink.gd")
var sample := false
var back := false
var paired := false

func readable() -> String:
	if back: return "乘船须知　限乘十二人，船工另计。"
	if paired: return "两票叠合　右侧圆弧外还露出一个尖角。"
	if sample: return "普通客票　票箱样卡　右侧圆孔"+("　字样倒置" if absf(rotation)>2 else "")
	return "青溪渡口　夜渡凭票　潮字 013　汛期专用　右侧缺角"

static func show_on(host: Control, center: Vector2, factor: float, ordinary := false, reverse := false, overlay := false) -> Control:
	var card = load("res://src/presentation/ferry/Ticket.gd").new()
	card.sample = ordinary
	card.back = reverse
	card.paired = overlay
	I.place(host,card,Rect2(center-Vector2(210,100),Vector2(420,200)))
	card.pivot_offset = Vector2(210,100)
	card.scale = Vector2.ONE*factor
	return card

func _draw() -> void:
	var pts := PackedVector2Array([Vector2(0,0),Vector2(420,0)])
	if sample:
		for i in 21:
			var a := PI*i/20.0
			pts.append(Vector2(420-23*sin(a),100-23*cos(a)))
	else:
		pts.append_array(PackedVector2Array([Vector2(420,77),Vector2(389,100),Vector2(420,123)]))
	pts.append_array(PackedVector2Array([Vector2(420,200),Vector2(0,200)]))
	draw_colored_polygon(pts,Color("c2d9c5") if sample else I.PAPER)
	draw_rect(Rect2(10,10,370,180),I.TEA,false,2)
	for i in range(4,200,10):
		draw_line(Vector2(307,i),Vector2(307,i+4),I.TEA,1.5)
	var f := ThemeDB.fallback_font
	if back:
		draw_string(f,Vector2(28,50),"青溪渡务所    /    乘船须知",0,331,20,I.TEA)
		draw_string(f,Vector2(30,98),"限  乘  十  二  人",0,340,28,I.RED)
		draw_string(f,Vector2(30,157),"船工另计    ·    妥善保管",0,340,18,I.TEA)
	else:
		draw_string(f,Vector2(44,48),"青 溪 渡 口",1,224,23,I.GREEN)
		draw_line(Vector2(38,64),Vector2(276,64),I.GREEN,1.5)
		draw_string(f,Vector2(25,117),"普通客票" if sample else "夜渡凭票",1,260,40,I.DEEP)
		draw_string(f,Vector2(30,164),"票 箱  样 卡" if sample else "汛 期 专 用",1,245,19,I.TEA)
		draw_string(f,Vector2(310,66),"票样" if sample else "潮字",1,68,17,I.RED)
		draw_string(f,Vector2(310,126),"圆" if sample else "013",1,68,26,I.RED)
		draw_arc(Vector2(279,143),34,0.85,5.3,48,Color("a43f30c9"),3)
		draw_string(f,Vector2(248,151),"青溪",1,60,19,I.RED)
	if paired:
		draw_arc(Vector2(420,100),23,PI/2,PI*1.5,32,Color("3d9c9e"),3)
		draw_arc(Vector2(402,100),43,0,TAU,48,I.RED,3)
