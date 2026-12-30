extends RefCounted

const Style = preload("res://src/presentation/MenuStyle.gd")
const DEEP := Color("0b282b")
const DARK := Color("113739")
const GREEN := Color("225453")
const PALE := Color("e7ecdc")
const GOLD := Color("efc786")
const IVORY := Color("fff2cf")
const MUTE := Color("acc7b9")
const PAPER := Color("f0dfbc")
const TEA := Color("69563e")
const RED := Color("983e2e")
const EDGE := Color("648779")
const PREFS := "user://ferry_preferences.cfg"

static func clear(host: Node) -> void:
	for child in host.get_children():
		host.remove_child(child)
		child.queue_free()

static func place(host: Node, child: Control, r: Rect2) -> void:
	host.add_child(child)
	child.position = r.position
	child.size = r.size
	child.mouse_filter = Control.MOUSE_FILTER_IGNORE

static func layer(host: Node, id: String, r := Rect2(0,0,1280,720)) -> Control:
	var c := Control.new()
	c.name = id
	place(host, c, r)
	return c

static func slab(host: Node, r: Rect2, fill: Color, edge := Color.TRANSPARENT, width := 1) -> Panel:
	var p := Panel.new()
	place(host,p,r)
	p.add_theme_stylebox_override("panel",Style.box(fill,edge,width))
	return p

static func line(host: Node, x: float, y: float, w: float, color: Color, h := 1.0) -> void:
	var rule := ColorRect.new()
	rule.color = color
	place(host,rule,Rect2(x,y,w,h))

static func text(host: Node, s: String, r: Rect2, px := 20, color := PALE, centered := false, serif := false) -> Label:
	var l := Style.label(host,s,r,px,color)
	if not centered: l.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
	if serif:
		var font := SystemFont.new()
		font.font_names = PackedStringArray(["KaiTi","STKaiti","FangSong","SimSun","Noto Serif CJK SC"])
		l.add_theme_font_override("font",font)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_constant_override("line_spacing",5)
	l.size = r.size
	return l

static func art(host: Node, file: String, r: Rect2, cover := false) -> TextureRect:
	var pic := TextureRect.new()
	pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	pic.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED if cover else TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	pic.texture = load("res://assets/" + file + ".png")
	place(host,pic,r)
	return pic

static func button(host: Node, id: String, caption: String, r: Rect2, fn: Callable, primary := false, px := 18) -> Button:
	var b := Style.button(host,id,caption,r,primary)
	b.focus_mode = Control.FOCUS_ALL
	b.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	b.add_theme_font_size_override("font_size",px)
	b.add_theme_stylebox_override("normal",Style.box(GOLD if primary else DARK,IVORY if primary else EDGE,1))
	b.add_theme_stylebox_override("hover",Style.box(IVORY if primary else GREEN,GOLD,1))
	b.pressed.connect(fn)
	return b

static func width_root(root: Control) -> void:
	var s := root.get_viewport_rect().size
	var k := minf(s.x / 1280.0,s.y / 720.0)
	root.size = Vector2(1280,720)
	root.scale = Vector2(k,k)
	root.position = (s - root.size*k)*0.5

static func sound(host: Node,cue: String,note := "") -> void:
	var mix=host.get_node_or_null("FerryAudio")
	if mix!=null: mix.cue(cue,note)

static func slot_text(data: Dictionary) -> String:
	if data.is_empty(): return "空白案卷"
	var place := "面馆" if data.scene == "noodle" else ("西岸" if data.x > 4300 else ("老街" if data.x < 2400 else "镇中"))
	if data.scene == "archive": place = "小学"
	var part := 1
	for k in ["D1","D2","D3"]:
		if k in data.marks: part += 1
	var status := "第%d幕 · %d件" % [part,data.proof.size()]
	if data.get("ending","")!="": status = "已结案"
	var extras: int=data.get("life",{}).get("items",[]).size()
	if extras>0: status+=" · 旁证%d" % extras
	return "%s · %s · %s" % [data.name,place,status]
