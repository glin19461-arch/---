## 复原桌上的示意图只描绘已选对的部分。所有坐标相对证据页。
extends Control

const I = preload("res://src/presentation/ferry/Ink.gd")
const RIVER := Color("235760")
const BANK := Color("d7c497")
const SHORE := Color("bda77e")
const WOOD := Color("875238")
const DARK := Color("293d3a")
var code := ""
var tokens: Array = []

func readable() -> String:
	if code=="seal":
		var sel := int(tokens[0])
		return "主票　潮字 013　/　试拼底联%s　潮字 %s\n%s" % [
			"甲乙丙"[sel],"031" if sel==1 else "013",
			"右半枚章的「溪」比「青」低一截。" if sel==0 else "两半红印连成一个圆，青、溪二字齐平。"]
	var titles := {"D2":"西岸渡口　/　东岸安置站　/　下游旧泵房","D3":"西岸石阶　/　跳板　/　乙三桩　/　船头","D4":"纪要摘录　当夜用票十三，船工一人遇难。"}
	var visible_facts := {"east":"20:10 十二人东行","empty":"20:34 空船回埠","rescue":"20:48 出发救援","lin":"小林已上岸","post":"21:08 乙三桩断裂","chuan":"许川落水","total":"十三是当夜用票总数","removed":"首航十二人，另用一号救援","unsigned":"调船凭证缺第二个签名"}
	var lines := PackedStringArray([titles.get(code,"")])
	for part in tokens: lines.append("已放入　"+str(visible_facts.get(part,"")))
	return "\n".join(lines)

func _label(x: int,y: int,w: int,s: String,ink: Color,px := 16) -> void:
	draw_string(ThemeDB.fallback_font,Vector2(x,y),s,HORIZONTAL_ALIGNMENT_CENTER,w,px,ink)

func _block(x: float,y: float,w: float,h: float,c: Color) -> void:
	draw_rect(Rect2(x,y,w,h),c)

func _route(a: Vector2,b: Vector2,c: Color) -> void:
	draw_dashed_line(a,b,c,2.5,7)
	var side := a.direction_to(b)
	var n := side.orthogonal()
	draw_colored_polygon(PackedVector2Array([b,b-side*11+n*6,b-side*11-n*6]),c)

func _boat(x: float,y: float) -> void:
	draw_set_transform(Vector2(x,y))
	draw_colored_polygon(PackedVector2Array([Vector2(-42,0),Vector2(42,0),Vector2(30,11),Vector2(-28,11)]),WOOD)
	_block(-43,-2,87,4,I.GOLD)
	_block(-19,-18,37,15,I.TEA)
	for j in 8:
		_block(-22+j*5,-20-4*sin(j*PI/7.0),6,14,SHORE if j%2 else BANK)
	_block(26,-16,2,15,WOOD)
	_block(23,-18,8,8,I.GOLD)
	draw_set_transform(Vector2.ZERO)

func _draw() -> void:
	_block(0,0,956,151,RIVER if code!="D4" else I.PAPER)
	if code!="D4":
		for j in 90:
			_block((j*93)%933,(j*23)%149,9+j%14,1,Color("b4d5ca28"))
	match code:
		"D2":
			_block(0,0,191,151,BANK)
			_block(191,0,7,151,SHORE)
			_block(763,0,193,151,BANK)
			_block(756,0,7,151,SHORE)
			_block(187,37,49,15,WOOD)
			_block(723,37,49,15,WOOD)
			_label(2,47,182,"西岸 · 渡口",DARK,17)
			_label(771,47,175,"东岸 · 安置站",DARK,17)
			_label(2,130,182,"下游 · 旧泵房",DARK)
			_label(775,125,166,"青 溪",I.TEA)
			if "east" in tokens:
				_route(Vector2(240,35),Vector2(717,35),I.GOLD)
				_label(322,23,326,"20:10　十二人东行",I.IVORY)
			if "empty" in tokens:
				_route(Vector2(718,78),Vector2(240,78),I.PALE)
				_label(322,69,326,"20:34　空船回埠",I.PALE)
			if "rescue" in tokens:
				_route(Vector2(221,58),Vector2(221,128),Color("ffbc8e"))
				_label(325,132,216,"20:48　出发救援",I.GOLD)
			if tokens.is_empty(): _label(280,78,392,"首航的乘客去往哪一岸？",I.IVORY,19)
			_boat([255,693,268,250][tokens.size()],125)
		"seal":
			_seal(int(tokens[0]))
		"D3":
			_block(0,0,425,151,BANK)
			for j in 19: _block(424,8*j,9,7,SHORE)
			_block(351,69,267,23,WOOD)
			for j in 22: _block(356+j*12,70,10,21,SHORE)
			_label(108,47,170,"西岸 · 石阶",DARK,17)
			_label(449,63,117,"跳板",I.PALE)
			_label(708,54,170,"船头",I.IVORY)
			_boat(654,79)
			if not "post" in tokens:
				draw_line(Vector2(612,90),Vector2(401,118),I.GOLD,3)
				_block(377,98,24,42,WOOD)
				_block(375,99,28,6,SHORE)
			else:
				_block(377,128,24,12,WOOD)
				_block(364,104,34,10,WOOD)
				_label(233,127,122,"21:08  断裂",I.RED)
			_label(425,139,100,"乙三桩",I.IVORY)
			if "lin" in tokens:
				_block(87,78,129,36,Color("f9efcf"))
				_label(87,102,129,"小林已上岸",I.RED)
			if not "chuan" in tokens: _label(585,38,142,"许川",I.GOLD)
			else: _label(588,139,251,"许川落水",I.GOLD)
		"D4":
			_label(15,36,132,"纪要摘录",I.RED)
			_label(151,36,751,"当夜用票十三，船工一人遇难。",I.TEA,18)
			_block(31,52,895,1,SHORE)
			_label(15,101,132,"校订稿",I.RED)
			var draft := "等你补回删去的事实"
			if "total" in tokens: draft = "十三是两次出船使用的票号总数。"
			if "removed" in tokens: draft += " 首航十二人，另用一号救援。"
			_label(142,91,779,draft,DARK,18)
			if "unsigned" in tokens: _label(142,125,779,"调船凭证仍缺第二位值守人签名。",I.RED)
	draw_rect(Rect2(0,0,956,151),I.EDGE,false,1.5)

func _seal(selection: int) -> void:
	_block(0,0,956,151,DARK)
	_block(33,12,444,127,I.PAPER)
	_block(479,12,444,127,Color("d7dfbd"))
	for x in [47,499]:
		draw_rect(Rect2(x,23,410,104),SHORE,false,1.5)
	_label(56,57,301,"母亲寄来的主票",I.TEA,18)
	_label(628,57,272,"旧柜底联　"+"甲乙丙"[selection],I.TEA,18)
	_label(56,103,301,"潮 字　0 1 3",DARK,24)
	_label(628,103,272,"潮 字　0 3 1" if selection==1 else "潮 字　0 1 3",DARK,24)
	var y := 94 if selection==0 else 76
	for radius in [38.0,44.0]:
		draw_arc(Vector2(478,76),radius,PI/2,PI*1.5,48,I.RED,2.2,true)
		draw_arc(Vector2(478,y),radius,-PI/2,PI/2,48,I.RED,2.2,true)
	_label(443,85,37,"青",I.RED,23)
	_label(479,y+9,35,"溪",I.RED,23)
	draw_dashed_line(Vector2(478,8),Vector2(478,144),I.TEA,1.5,6)
