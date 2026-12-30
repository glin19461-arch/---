extends RefCounted

const CREAM := Color("fff0c6")
const GOLD := Color("f7c16d")
const INK := Color("102e36")

static func box(fill: Color, edge: Color, border: int = 2) -> StyleBoxFlat:
	var b := StyleBoxFlat.new()
	b.bg_color = fill
	b.border_color = edge
	b.set_border_width_all(border)
	b.set_corner_radius_all(4)
	b.anti_aliasing = false
	return b

static func label(parent: Control, text: String, rect: Rect2, px: int, color: Color = CREAM) -> Label:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.add_theme_font_size_override("font_size", px)
	l.add_theme_color_override("font_color", color)
	parent.add_child(l)
	l.position = rect.position
	l.size = rect.size
	return l

static func button(parent: Control, node_name: String, text: String, rect: Rect2, primary: bool = false) -> Button:
	var b := Button.new()
	b.name = node_name
	b.text = text
	b.add_theme_font_size_override("font_size", 23 if primary else 19)
	for state in ["normal", "hover", "pressed", "hover_pressed", "focus"]:
		var key: String = "font_color" if state == "normal" else "font_%s_color" % state
		b.add_theme_color_override(key, INK if primary else CREAM)
	b.add_theme_stylebox_override("normal", box(GOLD if primary else Color("102e36cd"), CREAM if primary else Color("719893")))
	b.add_theme_stylebox_override("hover", box(Color("ffda88") if primary else Color("24535b"), CREAM))
	var active := box(Color("dc9549") if primary else Color("255358"), GOLD, 3)
	b.add_theme_stylebox_override("pressed", active)
	b.add_theme_stylebox_override("hover_pressed", active)
	var focus := box(Color.TRANSPARENT, CREAM)
	focus.expand_margin_left = 4
	focus.expand_margin_right = 4
	focus.expand_margin_top = 4
	focus.expand_margin_bottom = 4
	b.add_theme_stylebox_override("focus", focus)
	parent.add_child(b)
	b.position = rect.position
	b.size = rect.size
	return b
