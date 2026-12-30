extends Node2D
const I = preload("res://src/presentation/ferry/Ink.gd")
const Map = preload("res://src/presentation/MapRenderer.gd")
const Roof = preload("res://src/presentation/BuildingRoofLayer.gd")
const Avatar = preload("res://src/presentation/PlayerAvatar.gd")
const Resident = preload("res://src/presentation/ResidentView.gd")
const Trail = preload("res://src/presentation/ferry/TownTrail.gd")
const Pages = preload("res://src/presentation/ferry/LifePages.gd")
const Inquiry = preload("res://src/world/FerryInquiry.gd")
const O = preload("res://src/presentation/ferry/FerryOptions.gd")
const Route = preload("res://src/presentation/ferry/TrailPlayback.gd")
var options := O.read()
var panel := preload("res://src/presentation/ferry/FerryPanel.gd").new()
var mix := preload("res://src/presentation/ferry/FerryAudio.gd").new()
var total_route := 0.0
var route_left := 0.0
var progress: ColorRect
var controls: Label
var route_title := ""
var stalls := preload("res://src/presentation/ferry/FerryStreet.gd").new()
var solids := []
var sky := ShaderMaterial.new()
const NAMES := {"man":"小满","lan":"阿岚","notice":"展牌","box":"旧票箱","noodle":"小满面馆","register":"送餐簿","table":"小满","leave":"出门",
	"school":"档案室","files":"安置回执","teacher":"老周","watch":"老街茶馆","workshop":"旧桩 · 木工坊","clinic":"救护登记","plaza":"告示栏"}
const ENTRY := {"dock":Vector2(5168,2464),"noodle":Vector2(3008,1940),"box":Vector2(1168,2312),
	"school":Vector2(2920,3608),"watch":Vector2(720,2312),"workshop":Vector2(1536,2904),"clinic":Vector2(3424,3640),"plaza":Vector2(3180,2424)}
const STOPS := {"dock":"青溪渡口","noodle":"小满面馆","box":"老街杂货铺","school":"青云小学","watch":"老街茶馆","clinic":"镇卫生所","workshop":"老王木工坊","plaza":"青云广场"}
const WALK := {KEY_A:Vector2.LEFT,KEY_LEFT:Vector2.LEFT,KEY_D:Vector2.RIGHT,KEY_RIGHT:Vector2.RIGHT,KEY_S:Vector2.DOWN,KEY_DOWN:Vector2.DOWN,KEY_W:Vector2.UP,KEY_UP:Vector2.UP}
var fresh := false
var world: IWorld
var book
var town := Node2D.new()
var inside := Node2D.new()
var room := Sprite2D.new()
var cook := Resident.new()
var teacher := Resident.new()
var ground := Map.new()
var avatar := Avatar.new()
var trail := Trail.new()
var camera := Camera2D.new()
var ui: Control
var hud: Control
var tags: Control
var pages: Control
var loc: Label
var goal: Label
var tip: Label
var prompt: Button
var npcs := {}
var buttons := {}
var held: Array[int] = []
var destination := ""
var nearest := ""
var still := false
var stuck := 0.0
var message_left := 0.0
var _prior_pause := false
var _follow := false
var _crumbs: Array[Vector2] = []

func _enter_tree() -> void:
	_prior_pause = get_tree().paused
	get_tree().paused = true

func _exit_tree() -> void:
	get_tree().paused = _prior_pause

func _ready() -> void:
	world = get_tree().root.get_node("GameState") as IWorld
	book = world.get_investigation()
	if book.snapshot().is_empty():
		book.begin("player_m")
		fresh = true
	still = options.still
	add_child(town)
	town.name = "Town"
	town.add_child(ground)
	var view := world.get_world_snapshot()
	ground.apply_snapshot(view)
	var roof := Roof.new()
	town.add_child(roof)
	roof.bind_map(ground)
	town.add_child(stalls)
	town.add_child(trail)
	solids=ground.solid_rects_px().duplicate()
	solids.append_array(stalls.bases())
	var edges := preload("res://src/presentation/ferry/Wayside.gd").new()
	edges.name="Wayside"
	town.add_child(edges)
	edges.plan(solids,ENTRY.values()+book.Life.SITE.values()+book.SPOTS.values())
	solids.append_array(edges.bases)
	trail.setup(solids,book.SPOTS)
	# 只对调查模式的底图做颜色调整，旧版与角色原色不变。
	var mat := ShaderMaterial.new()
	mat.shader = load("res://src/presentation/ferry/Dawn.gdshader")
	ground.material = mat
	for item in view.residents:
		var actor := Resident.new()
		town.add_child(actor)
		var start := Vector2(item.position[0],item.position[1])*16.0
		if item.id == "res_10": start = book.SPOTS.man
		if item.id == "res_07": start = book.SPOTS.lan
		actor.setup(item.id,"",Color("f5d7a1"),start/16.0)
		actor.scale=Vector2.ONE*1.45
		actor.set_meta("label",item.name)
		npcs[item.id] = actor
	add_child(inside)
	inside.name = "Interior"
	room.texture = preload("res://assets/ui/ferry_noodle.png")
	room.position = Vector2(640,360)
	room.scale = Vector2(1280,720)/room.texture.get_size()
	inside.add_child(room)
	inside.add_child(cook)
	cook.setup("res_10","",I.GOLD,Vector2(465,408)/16.0)
	cook.scale = Vector2.ONE*3.3
	inside.add_child(teacher)
	teacher.setup("res_04","",I.GOLD,Vector2(452,428)/16.0)
	teacher.scale = Vector2.ONE*3.1
	add_child(avatar)
	avatar.name = "PlayerAvatar"
	avatar.set_character_id(book.snapshot().avatar)
	avatar.set_world_ref(world)
	add_child(camera)
	camera.name = "Follow"
	camera.make_current()
	_build_ui()
	panel.setup(ui,options,_apply_options)
	mix.start(self,ui,options)
	_apply_options()
	_resize()
	get_viewport().size_changed.connect(_resize)
	arrive(book.position())
	if fresh:
		book.act("open")
		pages.intro()
	else:
		message("已回到上次调查的位置")
	_update_hud()

func _build_ui() -> void:
	var canvas := CanvasLayer.new()
	add_child(canvas)
	var atmosphere := ColorRect.new()
	atmosphere.mouse_filter=Control.MOUSE_FILTER_IGNORE
	atmosphere.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	sky.shader=preload("res://src/presentation/ferry/FerryLight.gdshader")
	atmosphere.material=sky
	canvas.add_child(atmosphere)
	ui = I.layer(canvas,"Interface")
	hud = I.layer(ui,"Explore")
	tags = I.layer(hud,"Tags")
	for key in NAMES:
		var b := I.button(tags,key,NAMES[key],Rect2(0,0,112,31),interact.bind(key),false,15)
		b.focus_mode = Control.FOCUS_NONE
		buttons[key] = b
	for id in npcs:
		if id in ["res_10","res_07"]: continue
		var other := I.button(tags,id,npcs[id].get_meta("label"),Rect2(0,0,98,30),interact.bind(id),false,15)
		other.focus_mode = Control.FOCUS_NONE
		buttons[id] = other
	I.slab(hud,Rect2(24,20,446,88),Color("0a262af2"),I.EDGE)
	loc = I.text(hud,"",Rect2(44,28,402,28),16,I.GOLD)
	goal = I.text(hud,"",Rect2(44,57,410,42),18,I.IVORY)
	var task := I.button(hud,"Lead","追查  R",Rect2(478,24,118,42),_lead,true,16)
	task.focus_mode = Control.FOCUS_NONE
	var clock := I.button(hud,"Time","时段  T",Rect2(608,24,106,42),_time,false,16)
	clock.focus_mode = Control.FOCUS_NONE
	var locals := I.button(hud,"Locals","街坊  V",Rect2(726,24,151,42),open_locals,false,17)
	locals.focus_mode = Control.FOCUS_NONE
	for i in 3:
		var act: Callable = [open_book,open_map,pause][i]
		var nav := I.button(hud,["Journal","Atlas","Pause"][i],["手账  Tab","地图  M","暂停  Esc"][i],Rect2(892+i*125,24,114,42),act,false,16)
		nav.focus_mode = Control.FOCUS_NONE
	prompt = I.button(hud,"Interact","",Rect2(447,624,386,46),_interact_nearest,true,18)
	prompt.focus_mode = Control.FOCUS_NONE
	I.slab(hud,Rect2(328,677,624,32),Color("082729dd"))
	controls=I.text(hud,"",Rect2(333,677,614,32),15,I.PALE,true)
	progress=ColorRect.new()
	progress.color=I.GOLD
	I.place(hud,progress,Rect2(25,103,0,4))
	tip = I.text(hud,"",Rect2(262,115,756,46),19,I.IVORY,true)
	tip.add_theme_stylebox_override("normal",I.Style.box(Color("0b252af1"),I.EDGE,1))
	pages = Pages.new()
	I.place(ui,pages,Rect2(0,0,1280,720))
	pages.name = "Pages"
	pages.configure(self,book)

func key_name(code: int) -> String:
	return O.label(options,code)

func _apply_options() -> void:
	mix.configure(options)
	still=options.still
	sky.set_shader_parameter("still",still)
	for key in O.KEYS:
		if key==KEY_F: continue
		var id: String={KEY_R:"Lead",KEY_M:"Atlas",KEY_V:"Locals",KEY_T:"Time",KEY_TAB:"Journal"}[key]
		hud.get_node(id).text=O.ACTIONS[key]+"  "+key_name(key)
	controls.text="WASD 移动　 Shift 加速　 "+key_name(KEY_F)+" 互动　 F1 设置　 F2 放大原文　 H 帮助"

func settings() -> void:
	held.clear()
	panel.settings()

func _resize() -> void:
	I.width_root(ui)
	camera.zoom = Vector2.ONE*ui.scale.x*(1.0 if book.inside() else 1.42)

func arrive(point: Vector2) -> void:
	_cancel_path()
	town.visible = not book.inside()
	inside.visible = book.inside()
	if book.inside():
		cook.visible = not book.in_archive()
		teacher.visible = book.in_archive()
		room.texture = preload("res://assets/ui/ferry_archive.png") if book.in_archive() else preload("res://assets/ui/ferry_noodle.png")
		room.scale = Vector2(1280,720)/room.texture.get_size()
	apply_period()
	book.move_to(point)
	world.set_player_position([point.x,point.y])
	avatar.sync_from_world()
	avatar.scale = Vector2.ONE*(3.3 if book.inside() else 1.65)
	_resize()
	camera.position = Vector2(640,360) if book.inside() else point
	camera.force_update_scroll()
	_update_hud()

func apply_period() -> void:
	mix.weather=book.phase()
	mix.indoors=book.inside()
	stalls.phase=book.phase()
	stalls.modulate=Color("d0c4cd") if book.phase()==2 else Color.WHITE
	town.get_node("Wayside").modulate=[Color.WHITE,Color("ffeecb"),Color("7689af"),Color("e3f2fb"),Color("f5cfa6"),Color("c2a6a2"),Color.WHITE][book.phase()]
	stalls.queue_redraw()
	sky.set_shader_parameter("storm",book.phase()==2)
	sky.set_shader_parameter("indoor",book.inside())
	var tint: Color=[Color("6c68563d"),Color("b05b3635"),Color("0316366a"),Color("49799043"),Color("b778383d"),Color("391e3969"),Color("d4ac7042")][book.phase()]
	sky.set_shader_parameter("dusk",tint if not book.inside() else Color("16140f3c"))
	var tones := [Color.WHITE, Color("ffe1b3"), Color("6578ad"), Color("f2fcfa"), Color("f5d4ae"), Color("b6a2ae"), Color("fff1ce")]
	ground.modulate = tones[book.phase()]
	room.modulate = tones[book.phase()].lerp(Color.WHITE,0.53)
	trail.night = book.phase() in [2,5]
	trail.released = book.phase() == 6
	trail.final_jobs = book.snapshot().life.jobs
	trail.ending = book.snapshot().ending
	trail.queue_redraw()
	sync_people()

func sync_people() -> void:
	for id in npcs:
		var pos: Vector2 = book.person(id)
		npcs[id].visible = pos!=Vector2.ZERO
		if pos!=Vector2.ZERO and not (_follow and id=="res_10"):
			npcs[id].set_target_cells(pos/16.0)
			npcs[id].tick_interpolate(1.0)
	buttons.notice.text = "展牌" if book.phase()<6 else "揭幕后"

func _lead() -> void:
	pages.lead()

func _time() -> void:
	var phase: int = book.phase()
	if phase>=5:
		message("揭幕前请到渡口。按追查键定位。" if phase==5 else "案卷已结。可回访渡口或小满面馆。")
	elif not book.has(Inquiry.NEXT_PHASE[phase]):
		message("推进时间前　·　"+book.next_step())
	else: pages.period_prompt()

func message(s: String) -> void:
	message_left = 4
	tip.text = s
	tip.show()

func checkpoint(slot := "auto") -> bool:
	if book.save(slot): return true
	message(book.error)
	push_warning(book.error)
	return false

func _cancel_path() -> void:
	total_route=0
	route_left=0
	route_title=""
	destination = ""
	held.clear()
	trail.reset()
	stuck = 0
	_crumbs.clear()
	if _follow:
		_follow = false
		sync_people()
		if not book.inside() and not book.near("noodle"):
			message("小满：我先回店里给你留座。从地图可以去面馆。")

func open_map() -> void:
	pages.atlas()

func open_locals() -> void:
	_cancel_path()
	pages.locals()

func visit(key: String) -> void:
	pages.close()
	_cancel_path()
	if book.nearby(key):
		pages.arrival(key)
		return
	if book.inside():
		book.act("exit")
		arrive(book.position())
	var point: Vector2 = book.person(key)
	if point==Vector2.ZERO:
		message("他暂时不在这里。问问广场的阿May。")
		return
	destination = "visit:"+key
	trail.navigate(avatar.position,point+Vector2(0,51))
	if key in book.snapshot().life.met and not trail.path.is_empty():
		var landing: Vector2=trail.path[trail.path.size()-1]
		if landing.distance_to(point)<137:
			arrive(landing)
			pages.arrival(key)
			return
	message_left=0

func open_book() -> void:
	pages.journal()

func pause() -> void:
	pages.pause_page()

func go(id: String, with_man := false) -> void:
	pages.close()
	if book.inside():
		if id == "noodle" and not book.in_archive():
			if book.phase()==6: pages.postcard()
			else: pages.talk_man()
			return
		if id == "school" and book.in_archive():
			interact("teacher" if book.has("E04") else "files")
			return
		book.act("exit")
		arrive(book.position())
	if id not in ENTRY: return
	book.track(id)
	var pos: Vector2 = ENTRY[id]
	if id in book.snapshot().visited and not with_man:
		arrive(pos)
		_at_site(id)
	else:
		_cancel_path()
		destination = id
		trail.navigate(avatar.position,pos)
		_follow = with_man
		if _follow:
			var friend = npcs.res_10
			var origin: Vector2 = friend.position
			# 先沿短边并到路上，避免同行第一步直接闪到玩家脚下。
			var join := Vector2(origin.x,avatar.position.y)
			for i in 5: _crumbs.append(origin.lerp(join,i/5.0))
			for i in 11: _crumbs.append(join.lerp(avatar.position,i/11.0))
			npcs.res_10.show()
			message("小满陪你往面馆走。按方向键可停下，稍后在店里见。")
		else: message_left=0
	checkpoint()

func _at_site(id: String) -> void:
	if id=="dock":
		if book.has("D4") or book.phase()==6: interact("notice")
		elif book.has("paired"): interact("lan")
		else: interact("notice")
	else: interact(id)

func _spot(key: String) -> Vector2:
	if key in npcs: return npcs[key].position
	if key == "man": return npcs.res_10.position
	return book.where(key)

func _available(key: String) -> bool:
	if book.inside():
		return key=="leave" or (key in Inquiry.INSIDE if book.in_archive() else key in ["table","register"])
	if key in ["table","register","leave"] or key in Inquiry.INSIDE: return false
	if key in npcs and not npcs[key].visible: return false
	if key == "man" and (not npcs.res_10.visible or _follow): return false
	return true

func _update_hud() -> void:
	if pages.visible: return
	var pos := avatar.position
	var distance := INF
	nearest = ""
	for key in buttons:
		var b: Button = buttons[key]
		if not _available(key):
			b.hide()
			continue
		var point := _spot(key)
		var d := pos.distance_to(point)
		if d>940:
			b.hide()
			continue
		var screen := tags.get_global_transform_with_canvas().affine_inverse()*(get_viewport().get_canvas_transform()*point)
		var offset := Vector2(-b.size.x/2,-85)
		if key == "notice": offset = Vector2(-47,-122)
		elif key in ["box","noodle"] or key in Inquiry.SITE: offset.y = -135
		elif key in ["register","files"]: offset.y = -122
		elif key in ["table","teacher"]: offset = Vector2(-119,-134)
		elif key == "leave": offset = Vector2(162,-50)
		b.position = (screen+offset).round()
		b.visible = b.position.x >= 0 and b.position.x < 1168 and b.position.y > 80 and b.position.y < 620
		var reachable: bool = book.nearby(key) if key in npcs else book.near(key)
		if key=="man": reachable=book.nearby("res_10")
		if d < distance and reachable:
			distance = d
			nearest = key
	var place := "小满面馆" if book.inside() else ("青溪渡口" if pos.x > 4700 else ("老街" if pos.x < 2500 else "青云镇"))
	if book.in_archive(): place = "青云小学 · 档案室"
	elif not book.inside():
		for key in ENTRY:
			if pos.distance_to(ENTRY[key]) < 175: place = STOPS[key]
	loc.text = Inquiry.PERIODS[book.phase()]+"　 /　 "+place
	goal.text = objective()
	prompt.visible = nearest != "" or not trail.path.is_empty()
	progress.visible=not trail.path.is_empty()
	if not trail.path.is_empty():
		progress.size.x=444.0*Route.travel(total_route,route_left)
		prompt.text = key_name(KEY_F)+"  停下脚步　　Shift  加快脚步"
	elif nearest != "":
		prompt.text = key_name(KEY_F)+"　 "+str(buttons[nearest].text)+"　·　"+str({"leave":"回到街上","register":"翻阅","table":"吃面 / 问话","box":"查看","noodle":"进店","notice":"查看"}.get(nearest,"交谈"))

func objective() -> String:
	if route_title!="": return "正在前往　"+route_title
	if destination in STOPS: return "正在前往「"+str(STOPS[destination])+"」"
	if book.phase()==6 and book.has("revisited"): return "案已结　·　"+key_name(KEY_R)+" 制作名单，"+key_name(KEY_TAB)+" 回看推断"
	if book.has("D1"): return book.next_step()
	if book.inside() and not book.in_archive() and not book.has("E05"): return "问小满那半碗面，再查柜台右侧的送餐簿"
	return book.next_step()

func _interact_nearest() -> void:
	if not trail.path.is_empty():
		_cancel_path()
	elif nearest != "": interact(nearest)
	else: open_map()

func interact(key: String) -> void:
	if not _available(key): return
	if key=="man" and not book.near("man") and book.person("res_10")!=book.SPOTS.man:
		visit("res_10")
		return
	var pt := _spot(key)
	if not book.near(key) and not (key in npcs and book.nearby(key)):
		_cancel_path()
		destination = "use:"+key
		if book.inside():
			trail.path = PackedVector2Array([Vector2(pt.x,clampf(pt.y+110,452,614))])
		else:
			trail.navigate(avatar.position,pt+Vector2(0,57))
		return
	_cancel_path()
	match key:
		"man","table": pages.talk_man()
		"notice","lan","box","school","files","teacher","watch","workshop","clinic","plaza":
			pages.site(key)
		"noodle":
			if book.act("enter"):
				arrive(book.position())
				checkpoint()
				if book.phase()==6: pages.postcard()
				else: pages.talk_man()
		"register": pages.ledger()
		"leave":
			book.act("exit")
			arrive(book.position())
			checkpoint()
		_:
			if key=="res_03" and book.has("directory") and book.near("plaza"): pages.site("plaza")
			else: pages.neighbour(key,npcs[key].get_meta("label"))

func _input(e: InputEvent) -> void:
	if not is_instance_valid(pages): return
	if e is InputEventKey:
		var code: int = e.keycode
		if code in WALK and not e.pressed: held.erase(code)
		if panel.visible:
			if e.pressed and (not e.echo or panel.reading): panel.handle(code)
			get_viewport().set_input_as_handled()
			return
		if not e.pressed or e.echo: return
		if code==KEY_F1 and pages.page!="intro":
			settings()
			get_viewport().set_input_as_handled()
			return
		if code==KEY_F2 and pages.visible and pages.page not in ["intro","chat","reply"]:
			panel.read_page(pages)
			get_viewport().set_input_as_handled()
			return
		if pages.page!="chat": code=O.action(options,code)
		if pages.visible:
			var vp := get_viewport()
			if pages.hotkey(code): vp.set_input_as_handled()
			return
		if code in WALK:
			if not trail.path.is_empty(): _cancel_path()
			if code not in held: held.append(code)
		elif code == KEY_TAB: open_book()
		elif code == KEY_M: open_map()
		elif code == KEY_V: open_locals()
		elif code in [KEY_P,KEY_ESCAPE]: pause()
		elif code in [KEY_F,KEY_SPACE,KEY_ENTER]: _interact_nearest()
		elif code == KEY_H: pages.help()
		elif code == KEY_R: _lead()
		elif code == KEY_T: _time()
		else: return
		get_viewport().set_input_as_handled()

func _unhandled_input(e: InputEvent) -> void:
	if panel.visible or pages.visible or not e is InputEventMouseButton or not e.pressed or e.button_index != MOUSE_BUTTON_LEFT: return
	var target := get_global_mouse_position()
	for key in buttons:
		if not _available(key): continue
		var d := _spot(key)-target
		var r := 68.0 if book.inside() else 32.0
		if key in ["noodle","box","register","table","notice","teacher","files"] or key in Inquiry.SITE: r = 108
		if absf(d.x)<r and d.y > -r*0.6 and d.y < r*1.7:
			interact(key)
			return
	_cancel_path()
	if book.inside(): trail.path = PackedVector2Array([target.clamp(Vector2(278,432),Vector2(1000,635))])
	elif target.x < 5376: trail.navigate(avatar.position,target)
	else: message("渡船还没开。去问问阿岚吧。")

func _process(dt: float) -> void:
	if not is_instance_valid(pages): return
	mix.quiet=pages.visible and pages.page not in ["intro","credits","finale","postcard"]
	if message_left > 0: message_left -= dt
	if panel.visible or pages.visible: return
	tip.visible = message_left > 0
	var prev := avatar.position
	if not book.inside() and not still:
		_street_life(dt)
	var automatic := not trail.path.is_empty()
	var step := Vector2.ZERO
	if automatic:
		if total_route==0:
			total_route=Route.distance(trail.path,prev)
			route_left=total_route
			if destination.begins_with("visit:"): route_title=pages.destination_label(destination.trim_prefix("visit:"))
		var speed := (304.0 if book.inside() else 405.0)*O.speed(options,Input.is_key_pressed(KEY_SHIFT))
		step=Route.step(trail.path[0]-prev,dt,speed)
	elif not held.is_empty():
		step = WALK[held.back()]*167*O.speed(options,Input.is_key_pressed(KEY_SHIFT))*minf(dt,0.04)
	if step != Vector2.ZERO:
		var to := prev+step
		if book.inside():
			to = to.clamp(Vector2(278,432),Vector2(1000,635))
		else:
			var centers: Array = []
			if not automatic:
				for actor in npcs.values():
					if actor.visible: centers.append(actor.position)
			to = WorldObstacles.resolve_player_move(prev,step,solids,centers).clamp(Vector2(28,26),Vector2(5355,4772))
		avatar.move_by(to-prev)
		avatar.sync_from_world()
		book.move_to(avatar.position,dt)
		if _follow: _move_friend(prev)
	if automatic:
		route_left=maxf(0,route_left-prev.distance_to(avatar.position))
		if avatar.position.distance_to(trail.path[0])<0.2:
			trail.path.remove_at(0)
			trail.refresh_path()
			stuck = 0
		elif prev.distance_to(avatar.position) < 0.001:
			stuck += dt
			if stuck > 0.4:
				_cancel_path()
				message("前面有障碍，换个方向再走吧。")
		if trail.path.is_empty() and destination != "":
			var dest := destination
			_cancel_path()
			if dest.begins_with("visit:"): pages.arrival(dest.trim_prefix("visit:"))
			elif dest == "eat": pages.eat()
			elif dest == "original": pages.document("original")
			elif dest.begins_with("use:"): interact(dest.trim_prefix("use:"))
			elif dest in ENTRY: _at_site(dest)
			checkpoint()
	if not book.inside():
		camera.position = avatar.position if still else camera.position.lerp(avatar.position,1.0-exp(-11.0*dt))
		avatar.set_in_tall_grass(ground.is_in_tall_grass(avatar.position))
	_update_hud()

var street_clock := 0.0

func _street_life(dt: float) -> void:
	street_clock+=dt
	for id in ["res_01","res_02","res_03","res_05","res_06","res_08","res_09"]:
		var actor: Node2D=npcs[id]
		if not actor.visible: continue
		var center: Vector2=book.person(id)
		var t := fmod(street_clock+float(id.right(2).to_int())*1.9,12.0)
		var offset := 0.0
		if t<2.0: offset=t*26
		elif t<6.0: offset=52
		elif t<8.0: offset=(8-t)*26
		if avatar.position.distance_to(center)<164 or destination=="visit:"+id: offset=0
		var target := center+Vector2(offset,0)
		var step := actor.position.direction_to(target)*minf(65*dt,actor.position.distance_to(target))
		actor.set_target_cells((actor.position+step)/16.0)
		actor.tick_interpolate(1.0)

func _move_friend(prev: Vector2) -> void:
	if _crumbs.is_empty() or prev.distance_to(_crumbs.back())>5:
		_crumbs.append(prev)
	if _crumbs.size()>8:
		var follow_point: Vector2 = _crumbs.pop_front()
		npcs.res_10.set_target_cells(follow_point/16.0)
		npcs.res_10.tick_interpolate(1.0)

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_WINDOW_FOCUS_OUT: held.clear()
	if what == NOTIFICATION_WM_CLOSE_REQUEST and book != null and book.has("opened"):
		book.save()
