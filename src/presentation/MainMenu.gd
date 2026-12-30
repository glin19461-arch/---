extends Control

const MenuSkin = preload("res://src/presentation/MenuStyle.gd")
const TOWN = preload("res://scenes/TownView.tscn")

var _choice := "player_m"
var _leaving := false
var _previous_pause := false
var _choices: Dictionary = {}

func _enter_tree() -> void:
	_previous_pause = get_tree().paused
	get_tree().paused = true


func _exit_tree() -> void:
	get_tree().paused = _previous_pause


func _ready() -> void:
	var background := TextureRect.new()
	background.name = "Landscape"
	background.texture = preload("res://assets/ui/qingyun_dusk.png")
	background.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	background.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	background.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(background)
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)

	var menu := Control.new()
	menu.name = "Menu"
	add_child(menu)
	menu.set_anchors_preset(Control.PRESET_CENTER_LEFT)
	menu.anchor_left = 0.08
	menu.anchor_right = 0.08
	menu.offset_left = 0
	menu.offset_right = 360
	menu.offset_top = -266
	menu.offset_bottom = 266

	var title := MenuSkin.label(menu, "青云镇", Rect2(2, 0, 310, 124), 96)
	var script_font := SystemFont.new()
	script_font.font_names = PackedStringArray(["KaiTi", "STKaiti", "FangSong", "SimSun", "Noto Serif CJK SC"])
	title.add_theme_font_override("font", script_font)
	title.add_theme_color_override("font_shadow_color", MenuSkin.INK)
	title.add_theme_constant_override("shadow_offset_x", 3)
	title.add_theme_constant_override("shadow_offset_y", 5)

	var seal := Panel.new()
	menu.add_child(seal)
	seal.position = Vector2(318, 40)
	seal.size = Vector2(34, 62)
	seal.add_theme_stylebox_override("panel", MenuSkin.box(Color("b94230"), Color("fc9863")))
	MenuSkin.label(seal, "归\n乡", Rect2(0, 0, 34, 62), 18)

	var heading := MenuSkin.label(menu, "选择角色", Rect2(0, 152, 360, 34), 20, MenuSkin.CREAM)
	heading.add_theme_color_override("font_shadow_color", MenuSkin.INK)
	heading.add_theme_constant_override("shadow_offset_y", 2)
	for x in [0.0, 248.0]:
		var rule := ColorRect.new()
		rule.color = MenuSkin.GOLD
		rule.mouse_filter = Control.MOUSE_FILTER_IGNORE
		menu.add_child(rule)
		rule.position = Vector2(x, 169)
		rule.size = Vector2(112, 1)

	_add_choice(menu, "player_m", "男主角", 0.0)
	_add_choice(menu, "player_f", "女主角", 190.0)
	_select(_choice)

	var start := MenuSkin.button(menu, "Start", "进入小镇", Rect2(0, 388, 360, 62), true)
	start.pressed.connect(_start_game)
	var leave := MenuSkin.button(menu, "Quit", "退出游戏", Rect2(0, 474, 360, 50))
	leave.pressed.connect(get_tree().quit)

	var hint := MenuSkin.label(menu, "← → 选择角色　 Enter 进入", Rect2(0, 546, 360, 24), 15, Color("fff0c6b3"))
	hint.name = "KeyboardHint"


func _add_choice(menu: Control, id: String, caption: String, x: float) -> void:
	var b := MenuSkin.button(menu, id, "", Rect2(x, 204, 170, 156))
	b.toggle_mode = true
	b.pressed.connect(_select.bind(id))
	_choices[id] = b
	var portrait := TextureRect.new()
	portrait.name = "Portrait"
	portrait.texture = load("res://assets/characters/%s_idle.png" % id)
	portrait.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	portrait.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(portrait)
	portrait.position = Vector2(37, 12)
	portrait.size = Vector2(96, 96)
	MenuSkin.label(b, caption, Rect2(0, 110, 170, 36), 19)
	var mark := MenuSkin.label(b, "◆", Rect2(134, 7, 26, 26), 16, MenuSkin.GOLD)
	mark.name = "Selected"


func _select(id: String) -> void:
	_choice = id
	for key in _choices:
		var b: Button = _choices[key]
		b.set_pressed_no_signal(key == id)
		b.get_node("Selected").visible = key == id


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_LEFT, KEY_RIGHT:
				_select("player_m" if event.keycode == KEY_LEFT else "player_f")
				get_viewport().gui_release_focus()
				get_viewport().set_input_as_handled()
			KEY_ENTER, KEY_KP_ENTER:
				if get_viewport().gui_get_focus_owner() != get_node("Menu/Quit"):
					get_viewport().set_input_as_handled()
					_start_game()


func _start_game() -> void:
	if _leaving:
		return
	_leaving = true
	var town := TOWN.instantiate()
	town.set("player_character_id", _choice)
	var error := get_tree().change_scene_to_node(town)
	if error != OK:
		town.free()
		_leaving = false
		push_error("无法进入青云镇：%s" % error_string(error))
