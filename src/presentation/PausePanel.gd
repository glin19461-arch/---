extends CanvasLayer

const MenuSkin = preload("res://src/presentation/MenuStyle.gd")

var _title: Label
var _note: Label
var _resume: Button
var _quit: Button
var _confirming := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_WHEN_PAUSED
	layer = 100
	hide()
	var shade := ColorRect.new()
	shade.name = "Shade"
	shade.color = Color("071e29b3")
	shade.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(shade)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel := Panel.new()
	panel.name = "Panel"
	panel.add_theme_stylebox_override("panel", MenuSkin.box(MenuSkin.INK, MenuSkin.GOLD, 3))
	shade.add_child(panel)
	panel.set_anchors_preset(Control.PRESET_CENTER)
	panel.offset_left = -212
	panel.offset_right = 212
	panel.offset_top = -172
	panel.offset_bottom = 172
	_title = MenuSkin.label(panel, "", Rect2(12, 30, 400, 56), 34)
	_note = MenuSkin.label(panel, "", Rect2(12, 88, 400, 32), 17, MenuSkin.GOLD)
	_resume = MenuSkin.button(panel, "Resume", "", Rect2(48, 152, 328, 58), true)
	_quit = MenuSkin.button(panel, "Quit", "", Rect2(48, 234, 328, 54))
	_resume.pressed.connect(_back)
	_quit.pressed.connect(_ask_quit)


func open() -> void:
	if get_tree().paused:
		return
	get_viewport().gui_release_focus()
	get_tree().paused = true
	show()
	_set_confirming(false)


func _set_confirming(value: bool) -> void:
	_confirming = value
	_title.text = "退出游戏？" if value else "游戏暂停"
	_note.text = "本次未保存的进度将丢失" if value else "按 P 或 Esc 继续"
	_resume.text = "返回" if value else "继续游戏"
	_quit.text = "确认退出" if value else "退出游戏"
	_resume.grab_focus()


func _ask_quit() -> void:
	if _confirming:
		get_tree().quit()
	else:
		_set_confirming(true)


func _back() -> void:
	if _confirming:
		_set_confirming(false)
		return
	get_viewport().gui_release_focus()
	hide()
	get_tree().paused = false


func _input(event: InputEvent) -> void:
	if not visible or not (event is InputEventKey) or not event.pressed:
		return
	if event.keycode in [KEY_P, KEY_ESCAPE, KEY_SPACE]:
		get_viewport().set_input_as_handled()
		if not event.echo and event.keycode != KEY_SPACE:
			_back()


func _exit_tree() -> void:
	if visible:
		get_tree().paused = false
