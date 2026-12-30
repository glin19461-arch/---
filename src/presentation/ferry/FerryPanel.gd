## 菜单和现场共用的设置与原文阅读层，打开时保留原页面和焦点。
extends Control
const I=preload("res://src/presentation/ferry/Ink.gd")
const O=preload("res://src/presentation/ferry/FerryOptions.gd")
var opts: Dictionary
var changed: Callable
var previous: Control
var choices: Array[Button]=[]
var capture := -1
var reading := false
var scroll: ScrollContainer
var hint: Label

func setup(parent: Control,options: Dictionary,notify: Callable) -> void:
	opts=options
	changed=notify
	I.place(parent,self,Rect2(0,0,1280,720))
	name="Preferences"
	mouse_filter=Control.MOUSE_FILTER_STOP
	z_index=50
	hide()

func _open(title: String,desc: String) -> void:
	if not visible: previous=get_viewport().gui_get_focus_owner()
	show()
	move_to_front()
	I.clear(self)
	choices.clear()
	I.slab(self,Rect2(-1920,-1080,5120,2880),Color("02151ce8"))
	I.slab(self,Rect2(105,42,1070,635),I.DEEP,I.EDGE)
	I.text(self,title,Rect2(147,62,465,68),34,I.IVORY,false,true)
	I.text(self,desc,Rect2(576,72,482,44),16,I.MUTE,true)
	I.button(self,"Close","×",Rect2(1090,71,51,44),dismiss,false,24)
	I.line(self,149,139,983,I.GOLD,2)

func dismiss() -> void:
	hide()
	I.clear(self)
	capture=-1
	reading=false
	if is_instance_valid(previous) and previous.is_inside_tree(): previous.grab_focus()

func _choice(caption: String,x: int,y: int,width: int,action: Callable,primary := false) -> void:
	var b := I.button(self,"Setting"+str(choices.size()),caption,Rect2(x,y,width,49),action,primary,18)
	choices.append(b)

func settings(index := 0) -> void:
	reading=false
	capture=-1
	_open("声音与操作","方向键选择　/　Enter 切换　/　Esc 返回")
	I.text(self,"声场与行走",Rect2(155,151,400,40),19,I.GOLD)
	I.text(self,"调查按键　　　点选后按新键",Rect2(670,151,440,40),19,I.GOLD)
	var rows := ["配乐","环境声","动作音效","声音字幕","减弱动态","沿街步速"]
	var values := [O.LEVELS[opts.music],O.LEVELS[opts.room],O.LEVELS[opts.sound],"开" if opts.captions else "关","开" if opts.still else "关",["舒缓","标准","快行"][opts.speed]]
	for i in 6:
		_choice(rows[i]+"　　　"+values[i],151,198+57*i,466,_cycle.bind(i))
	for i in 6:
		var k: int=O.KEYS[i]
		_choice(O.ACTIONS[k]+"　　　　 "+O.label(opts,k),664,198+57*i,462,_capture.bind(i))
	hint=I.text(self,"Shift 加速　·　F2 放大原文　·　F1 随时打开设置　·　H 查看帮助",Rect2(146,537,997,45),17,I.PALE)
	_choice("恢复默认",151,594,225,_reset)
	_choice("完成",899,594,228,dismiss,true)
	choices[index].grab_focus()

func _save(index: int) -> void:
	var ok := O.write(opts)
	changed.call()
	settings(index)
	if not ok: hint.text="本次设置已生效，无法写入偏好文件。"

func _cycle(i: int) -> void:
	if i<3:
		var key: String=O.AUDIO[i]
		opts[key]=(int(opts[key])+1)%4
	elif i==3: opts.captions=not opts.captions
	elif i==4: opts.still=not opts.still
	else: opts.speed=(int(opts.speed)+1)%O.SPEED.size()
	_save(i)

func _capture(i: int) -> void:
	if capture>=0: choices[6+capture].text=O.ACTIONS[O.KEYS[capture]]+"　　　　 "+O.label(opts,O.KEYS[capture])
	capture=i
	choices[6+i].text="按下新键 …"
	hint.text="可用字母或 Tab。移动、H、P 已保留。重复键自动对调，Esc 取消。"

func _reset() -> void:
	opts.merge(O.defaults(),true)
	_save(12)

func read_page(source: Control) -> void:
	var lines := PackedStringArray()
	for child in source.get_children():
		if not child.visible: continue
		if child is Label and not child.text.strip_edges().is_empty(): lines.append(child.text)
		elif child.has_method("readable"): lines.append(child.readable())
		elif child is Button and child.text!="×" and not child.text.strip_edges().is_empty():
			lines.append(("不可选　" if child.disabled else "◇　")+child.text)
	if lines.is_empty(): return
	_open("放大阅读","滚轮或上下翻阅　 /　 F2 或 Esc 还原")
	reading=true
	scroll=ScrollContainer.new()
	I.place(self,scroll,Rect2(143,162,993,461))
	scroll.mouse_filter=Control.MOUSE_FILTER_STOP
	scroll.horizontal_scroll_mode=ScrollContainer.SCROLL_MODE_DISABLED
	var body := Label.new()
	body.custom_minimum_size.x=933
	body.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	body.add_theme_font_size_override("font_size",27)
	body.add_theme_constant_override("line_spacing",9)
	body.add_theme_color_override("font_color",I.IVORY)
	body.text="\n".join(lines)
	scroll.add_child(body)
	scroll.focus_mode=Control.FOCUS_ALL
	scroll.grab_focus()

func handle(code: int) -> void:
	if reading:
		if code in [KEY_ESCAPE,KEY_F2,KEY_ENTER]: dismiss()
		elif code in [KEY_UP,KEY_DOWN,KEY_PAGEUP,KEY_PAGEDOWN,KEY_SPACE]:
			scroll.scroll_vertical+=(-1 if code in [KEY_UP,KEY_PAGEUP] else 1)*(85 if code in [KEY_UP,KEY_DOWN] else 403)
	elif capture>=0:
		if code==KEY_ESCAPE: settings(6+capture)
		elif O.bind_key(opts,capture,code): _save(6+capture)
		else: hint.text="按键已保留，请换一个字母，或按 Esc 返回。"
	elif code in [KEY_ESCAPE,KEY_F1]: dismiss()
	else:
		var index := choices.find(get_viewport().gui_get_focus_owner())
		if index<0: index=0
		if code in [KEY_UP,KEY_DOWN,KEY_LEFT,KEY_RIGHT,KEY_TAB]:
			var step := -1 if code==KEY_UP else 1
			if code in [KEY_LEFT,KEY_RIGHT]: step=(6 if index<6 else -6) if index<12 else (1 if index==12 else -1)
			choices[posmod(index+step,choices.size())].grab_focus()
		elif code in [KEY_ENTER,KEY_KP_ENTER,KEY_SPACE]: choices[index].pressed.emit()
