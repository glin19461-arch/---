extends Control
const I = preload("res://src/presentation/ferry/Ink.gd")
var book
var face := "player_m"
var sheet: Control
var overlay: Control
var page := "title"
var who: LineEdit
var chooser: Array[Button] = []
var was_paused := false
var changing := false
var options := preload("res://src/presentation/ferry/FerryOptions.gd").read()
var mix := preload("res://src/presentation/ferry/FerryAudio.gd").new()
var panel := preload("res://src/presentation/ferry/FerryPanel.gd").new()
var air := ShaderMaterial.new()

func _enter_tree() -> void:
	was_paused = get_tree().paused
	get_tree().paused = true

func _exit_tree() -> void:
	get_tree().paused = was_paused

func _ready() -> void:
	var world := get_tree().root.get_node("GameState") as IWorld
	book = world.get_investigation()
	var bg := I.art(self,"ui/ferry_window",Rect2(0,0,1280,720),true)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var veil := ColorRect.new()
	veil.color = Color("04171c20")
	air.shader=preload("res://src/presentation/ferry/FerryLight.gdshader")
	air.set_shader_parameter("title",true)
	air.set_shader_parameter("still",options.still)
	veil.material=air
	veil.mouse_filter=Control.MOUSE_FILTER_IGNORE
	add_child(veil)
	veil.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	sheet = I.layer(self,"Page")
	# 标题页重建会清理 sheet。两层共用场景自身的尺寸回调，退场一起释放。
	overlay = I.layer(self,"Overlay")
	get_viewport().size_changed.connect(_fit)
	_fit()
	_title()
	panel.setup(overlay,options,_apply_options)
	mix.start(self,overlay,options,true)

func _fit() -> void:
	I.width_root(sheet)
	I.width_root(overlay)

func _screen(id: String) -> void:
	I.clear(sheet)
	page = id
	chooser.clear()

func _title() -> void:
	_screen("title")
	I.text(sheet,"青  云  镇",Rect2(92,103,192,52),32,I.GOLD,false,true)
	I.line(sheet,89,164,358,Color("bea470a0"))
	I.text(sheet,"第十三张船票",Rect2(80,172,485,108),68,I.IVORY,false,true)
	I.text(sheet,"两 日  ·  四 幕     /     青 溪 旧 渡 记",Rect2(94,284,396,30),17,I.GOLD)
	var has_save := false
	for slot in book.SLOTS:
		if not book.peek(slot).is_empty():
			has_save = true
			break
	if not book.peek("before").is_empty(): has_save = true
	var y := 354
	var main: Button
	if has_save:
		main = I.button(sheet,"Continue","继 续 调 查",Rect2(90,y,314,52),_slots,true,21)
		y += 66
	var fresh := I.button(sheet,"New","新 的 调 查",Rect2(90,y,314,52),_register,not has_save,21)
	I.button(sheet,"Settings","设　置",Rect2(90,y+67,150,46),_settings)
	I.button(sheet,"Exit","退　出",Rect2(254,y+67,150,46),get_tree().quit.bind(0))
	I.text(sheet,"↑ ↓  选择     Enter  确认     Esc  返回",Rect2(90,628,400,32),15,I.MUTE)
	if main == null: main = fresh
	main.grab_focus()

func _frame(title: String) -> void:
	I.slab(sheet,Rect2(0,0,1280,720),Color("0315178c"))
	I.slab(sheet,Rect2(318,68,644,584),I.DEEP,I.EDGE)
	I.line(sheet,342,88,596,I.GOLD,2)
	I.text(sheet,title,Rect2(350,102,580,50),33,I.IVORY,true,true)
	I.button(sheet,"Back","返回",Rect2(366,565,140,48),_title)

func _register() -> void:
	_screen("register")
	_frame("归 乡 登 记")
	I.text(sheet,"选择外观",Rect2(366,169,548,32),17,I.MUTE)
	for i in 2:
		var id: String = book.AVATARS[i]
		var b := I.button(sheet,id,"",Rect2(366+i*282,212,266,158),_select.bind(id))
		I.art(b,"characters/"+id+"_idle",Rect2(85,10,96,96))
		I.text(b,["男主角","女主角"][i],Rect2(0,109,266,40),19,I.IVORY,true)
		chooser.append(b)
	_select(face)
	I.text(sheet,"署名　·　可留空",Rect2(366,393,260,32),17,I.MUTE)
	who = LineEdit.new()
	who.max_length = 8
	who.placeholder_text = "归人"
	who.add_theme_font_size_override("font_size",20)
	I.place(sheet,who,Rect2(366,434,548,46))
	who.mouse_filter = MOUSE_FILTER_STOP
	who.text_submitted.connect(func(_s: String): _start())
	I.text(sheet,"新调查使用自动档。原有手动存档将保留。",Rect2(366,488,560,40),16,I.MUTE)
	I.button(sheet,"Start","启 程  →",Rect2(632,565,282,48),_start,true,21)

func _select(id: String) -> void:
	face = id
	for b in chooser:
		var chosen := str(b.name) == id
		b.add_theme_stylebox_override("normal",I.Style.box(I.GREEN if chosen else I.DARK,I.GOLD if chosen else I.EDGE,3 if chosen else 1))
		if chosen: b.grab_focus()

func _settings() -> void:
	panel.settings()

func _apply_options() -> void:
	mix.configure(options)
	air.set_shader_parameter("still",options.still)

func _slots() -> void:
	_screen("slots")
	_frame("继续调查")
	var focus_set := false
	var slots: Array = book.SLOTS.duplicate()
	if not book.peek("before").is_empty(): slots.append("before")
	for i in slots.size():
		var id: String = slots[i]
		var data: Dictionary = book.peek(id)
		var caption := str(["最近","上次","更早","手动一","手动二","手动三","揭幕前"][i])+"　　"+I.slot_text(data)
		var b := I.button(sheet,id,caption,Rect2(366,164+55*i,548,45),_load.bind(id),false,17)
		b.disabled = data.is_empty()
		if b.disabled:
			b.modulate.a = 0.45
			b.focus_mode = Control.FOCUS_NONE
		elif not focus_set:
			b.grab_focus()
			focus_set = true

func _load(slot: String) -> void:
	if book.restore(slot): _enter_game(false)
	else: _title()

func _start() -> void:
	if changing: return
	book.begin(face,who.text)
	_enter_game(true)

func _enter_game(fresh: bool) -> void:
	changing = true
	var scene: Node = load("res://scenes/Investigation.tscn").instantiate()
	scene.set("fresh",fresh)
	if get_tree().change_scene_to_node(scene) != OK:
		scene.free()
		changing = false
		_title()

func _input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo or changing: return
	var key: int = event.keycode
	if panel.visible or key==KEY_F1:
		get_viewport().set_input_as_handled()
		if panel.visible: panel.handle(key)
		else: _settings()
	elif key == KEY_ESCAPE and page != "title":
		get_viewport().set_input_as_handled()
		_title()
	elif page == "register" and not who.has_focus():
		if key in [KEY_LEFT,KEY_RIGHT]:
			get_viewport().set_input_as_handled()
			_select("player_f" if key == KEY_RIGHT else "player_m")
		elif key in [KEY_ENTER,KEY_KP_ENTER] and get_viewport().gui_get_focus_owner() in chooser:
			get_viewport().set_input_as_handled()
			_start()
