extends Control
const I = preload("res://src/presentation/ferry/Ink.gd")
const Ticket = preload("res://src/presentation/ferry/Ticket.gd")
const Q = preload("res://src/world/FerryInquiry.gd")
const FILES := {
	"E01":["潮字十三号票","物证　·　母亲寄来的信","票面写着“夜渡凭票”。右侧缺了一角，背面印着“限乘十二人，船工另计”。","票号能直接当作船上的人数吗？"],
	"E02":["票箱样卡","物证　·　老街杂货铺","旧票箱盖内侧钉着两种样卡。普通收费客票打圆孔。另一种的字被水泡花了。","把普通客票与母亲的旧票叠在一起。"],
	"E03":["青溪旧渡规","档案　·　青溪渡口","客票打圆孔。遇险调船，取下一张连号票，打三角孔，免收票款。封渡后须由两人会签。","票的用途和船的载客人数，是两个问题。"],
	"E04":["安置回执","档案　·　青云小学","东岸高地接收名册。20:10 开出的渡船送达十二名乘客。回执分为两联，票号为 01 至 06、07 至 12。","乘客名单和船工名单分开登记。"],
	"E05":["半碗面","物证　·　送餐簿摘页","二十点三十六分，西岸码头，许川，半碗，葱另放。小满记得他亲手挑了葱。","他已经回到西岸。后来发生了什么？"],
	"E06":["巡更簿","笔录　·　老陈","20:34 空船靠回西岸。20:42 西岸旧泵房响起三声短哨。20:48 渡船再次离岸，向下游去。","老陈没有看清求救者的脸。"],
	"E07":["调船底联","物证　·　杂货铺旧柜","潮字 013，20:46，去旧泵房救援。骑缝章与母亲的票合拢。方棠签了名，第二值守人的位置空白。","登记时间早于第二次离岸。"],
	"E08":["救护摘页","档案　·　镇卫生所","21:06，一名左足受伤者已被抬过西岸乙三位的跳板。随身物品中有一枚“林家货栈”铜牌。","铜牌指向商户，不能据此认定具体的人。"],
	"E09":["获救者自述","私密　·　本人陈述","“是我。那晚我去泵房搬货，水一涨就出不去了。担架放下的时候，许川叔还扶着船头。”　署名：小林。","这份自述只作核查。公开姓名需要单独同意。"],
	"E10":["乙三残桩","物证　·　老王木工坊","检查册在汛前两天已把西岸乙三标为内腐待换。残件上的编号和事故简图中的断桩吻合。","能确认木料状况，不能据此认定有人故意破坏。"],
	"E11":["跳板与船头","口述　·　阿岚","“担架过了跳板。我刚接稳，许川转身收缆。21:08，乙三从根上断开。绳子把他带下水了。”","阿岚能证明先后顺序，却没有经手船票。"],
	"E12":["删节的原页","档案　·　青云小学","原稿有“救援另用一号”。老周为隐去获救者姓名删去整行。摘录只写当夜用票十三，校样却写成十三人同船。","分清总用票数与单次载客数，同时不能漏掉缺签。"]
}
const HINTS := [
	["先看票边的缺口。票号本身说明不了乘客人数。","去老街西头的杂货铺看看门前的旧票箱。","在地图上选老街杂货铺，查箱盖内侧，拿下样卡。"],
	["把两张票的印字摆正，看右侧缺口。","把倒放的样卡旋转半圈，再叠到旧票上。","打开手账的比票页，样卡正向后按叠合。"],
	["需要一份能解释缺口的旧规矩。","回到青溪渡口。阿岚知道两种孔各代表什么。","向阿岚出示两张票，或翻看展牌背面的旧章程。"],
	["旧票的孔形属于哪一种？","回读旧渡规中‘遇险’一行。","选择紧急调船。别把票号当成同一班船上的人数。"]
]
var stage
var book
var page := ""
var actions: Array[Button] = []
var last_key := ""

func configure(parent,casebook) -> void:
	stage = parent
	book = casebook
	close()

func close() -> void:
	I.clear(self)
	page = ""
	actions.clear()
	hide()
	stage.hud.show()
	stage.held.clear()

func show_page(id: String, opaque := true) -> void:
	I.clear(self)
	show()
	page = id
	actions.clear()
	mouse_filter = Control.MOUSE_FILTER_STOP
	stage.held.clear()
	stage.hud.hide()
	if opaque: I.slab(self,Rect2(0,0,1280,720),Color("03191ce0"))

func btn(id: String, caption: String, x: int, y: int, w: int, fn: Callable, primary := false, h := 48, px := 18) -> Button:
	var b := I.button(self,id,caption,Rect2(x,y,w,h),fn,primary,px)
	actions.append(b)
	if actions.size() == 1: b.grab_focus()
	return b

func frame(title: String, subtitle: String) -> void:
	I.slab(self,Rect2(107,54,1066,612),I.DEEP,I.EDGE)
	I.line(self,135,76,1010,I.GOLD)
	I.text(self,title,Rect2(153,93,548,58),35,I.IVORY,false,true)
	I.text(self,subtitle,Rect2(650,106,463,33),16,I.MUTE)
	I.line(self,153,163,966,I.EDGE)
	I.button(self,"Dismiss","×",Rect2(1105,95,42,42),close,false,24)

func hotkey(code: int) -> bool:
	if code == KEY_ESCAPE:
		close()
	elif code == KEY_TAB:
		if page=="journal": close()
		else: journal()
	elif code == KEY_M:
		if page=="atlas": close()
		else: atlas()
	elif code >= KEY_1 and code <= KEY_9 and code-KEY_1 < actions.size():
		var b := actions[code-KEY_1]
		if not b.disabled: b.pressed.emit()
	elif code in [KEY_UP,KEY_DOWN,KEY_LEFT,KEY_RIGHT] and not actions.is_empty():
		var direction := 1 if code in [KEY_DOWN,KEY_RIGHT] else -1
		var current := actions.find(get_viewport().gui_get_focus_owner())
		for i in actions.size():
			current = posmod(current+direction,actions.size())
			if not actions[current].disabled:
				actions[current].grab_focus()
				break
	else: return false
	return true

func journal(id := "", hint_text := "") -> void:
	show_page("journal")
	var d: Dictionary = book.snapshot()
	var chosen: String = id if id in d.proof else str(d.proof.back())
	frame("调查手账","第 %d 幕　/　%s　　　 原件 %d / 12" % [Q.chapter(d),Q.CHAPTERS[Q.chapter(d)-1],d.proof.size()])
	I.text(self,stage.objective() if book.phase()==6 else book.next_step(),Rect2(156,173,685,45),20,I.GOLD)
	btn("Lead","追查下一步　"+stage.key_name(KEY_R),155,584,223,call.bind("lead"),true)
	btn("Notes","谈话记录",391,584,160,call.bind("roster"))
	btn("Letter","信与展牌",564,584,157,call.bind("letter"))
	btn("Locals","街坊　"+stage.key_name(KEY_V),734,584,152,call.bind("locals"))
	btn("Help","要一点提示",900,584,213,_hint.bind(chosen))
	for i in 12:
		var k := "E%02d" % (i+1)
		var x := 152+(i%2)*197
		var y := 228+(i/2)*54
		if book.has(k):
			btn(k,k+"  "+str(FILES[k][0]),x,y,188,journal.bind(k,""),k==chosen,44,16)
		else:
			I.slab(self,Rect2(x,y,188,44),Color("143537"))
			I.text(self,k+"　·　待查",Rect2(x,y,188,44),16,I.MUTE,true)
	I.slab(self,Rect2(560,228,555,314),I.PAPER)
	var item: Array = FILES[chosen]
	I.text(self,item[1],Rect2(584,238,465,31),16,I.RED)
	I.text(self,item[0],Rect2(583,269,428,53),28,I.DEEP,false,true)
	I.line(self,584,325,506,Color("baa881"))
	I.text(self,item[2],Rect2(584,330,498,114),19,I.DEEP)
	var note: String = item[3]
	if book.has("paired") and chosen in ["E01","E02"]: note = "比对完成　·　票号并不等于船上人数。"
	if chosen=="E09" and book.has("consent"): note="本人已看过更正稿，同意署名讲述。"
	I.text(self,hint_text if hint_text!="" else note,Rect2(584,447,502,83),17,I.RED)
	if chosen in ["E01","E02"]: Ticket.show_on(self,Vector2(1001,277),0.38,chosen=="E02")
	if book.has("D1"):
		I.button(self,"Findings","查阅已完成的推断",Rect2(848,173,267,40),call.bind("findings"),false,16)

func _hint(id: String) -> void:
	if book.has("D1"):
		call("later_hint",id)
		return
	var index := 0
	if book.has("E02"): index = 1
	if book.has("paired"): index = 2
	if book.has("E03") and book.has("paired"): index = 3
	var level: int = book.hint()
	journal(id,"提示 %d / 3　" % level + str(HINTS[index][level-1]))

func history(offset := 0) -> void:
	show_page("history")
	frame("沿途谈话","按相遇顺序保存　 /　 最近的记录在前")
	var entries: Array = book.snapshot().log
	var count := entries.size()
	if count == 0: I.text(self,"还没有听到证词。",Rect2(165,210,880,80))
	for i in mini(4,count-offset):
		var row: Dictionary = entries[count-1-offset-i]
		var y := 180+i*98
		I.text(self,row.who,Rect2(158,y,128,86),19,I.GOLD)
		I.text(self,row.text,Rect2(300,y,790,86),18,I.PALE)
		I.line(self,158,y+92,948,Color("315253"))
	btn("Book","返回手账",157,592,235,journal)
	if offset>0: btn("Newer","较新记录",684,592,196,history.bind(offset-4))
	if offset+4<count: btn("Older","更早记录",895,592,217,history.bind(offset+4))

func compare(note := "") -> void:
	show_page("compare")
	frame("两张票，一个疑问","将样卡转到文字正向，再对齐右边的缺口")
	var turned: bool = book.has("turned")
	var paired: bool = book.has("paired")
	I.text(self,"母亲的旧票",Rect2(164,190,442,42),19,I.MUTE,true)
	I.text(self,"票箱样卡",Rect2(665,190,441,42),19,I.MUTE,true)
	Ticket.show_on(self,Vector2(383,352),0.98,false,false,paired)
	var sample := Ticket.show_on(self,Vector2(892,352),0.98,true)
	sample.rotation = 0.0 if turned else PI
	if paired:
		note = "圆孔边缘多出一个尖角。两种票打的孔不同，票号不能直接当人数。"
	I.text(self,note if note!="" else "留意右侧的缺口。哪一处叠不上？",Rect2(168,467,940,80),21,I.GOLD,true)
	if paired:
		if book.has("D1"): btn("Review","回看推断",173,581,278,call.bind("ending"),true)
		elif not book.has("read"): btn("Notice","核对展牌校样",173,581,278,call.bind("notice"),true)
		elif book.has("E03"): btn("Reason","写下推断",173,581,278,deduce.bind(""),true)
		else: btn("AskLan","去渡口问阿岚",173,581,278,stage.go.bind("dock"),true)
	else:
		btn("Turn","旋转样卡  180°",173,581,278,_turn,not turned)
		var overlay := btn("Overlay","叠合两张票",494,581,278,_overlap,turned)
		if turned: overlay.grab_focus()
	btn("Book","回到手账",813,581,278,journal)

func _turn() -> void:
	book.act("turn")
	compare()
	stage.checkpoint()

func _overlap() -> void:
	if not book.has("turned"):
		compare("样卡上的字倒着，先旋转半圈。")
		return
	_examine()
	if not stage.still:
		var ghost := Ticket.show_on(self,Vector2(892,336),1.05,true)
		ghost.modulate.a = 0.68
		var anim := ghost.create_tween()
		anim.tween_property(ghost,"position:x",430.0,0.45).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		anim.tween_property(ghost,"modulate:a",0.0,0.28)

func _examine(reply := "") -> void:
	show_page("inspect")
	frame("叠票观察","先分清票面上的字和检票时留下的痕迹")
	Ticket.show_on(self,Vector2(640,336),1.35,false,false,true)
	I.text(self,"哪一处能判断它有没有按普通客票验过？" if reply=="" else reply,Rect2(169,481,945,62),20,I.GOLD,true)
	btn("Number","印着的 013",168,571,294,_examine.bind("票号是在出票前就印好的。试着找由票钳留下的痕迹。"))
	btn("Stamp","票面的半枚章",487,571,294,_examine.bind("骑缝章用来核对底联。再看看两张票的外沿。"))
	btn("Notch","右边的缺口",806,571,294,_confirm_pair)
	var hit := Button.new()
	I.place(self,hit,Rect2(865,272,117,132))
	hit.name = "InspectNotch"
	hit.flat = true
	hit.focus_mode = Control.FOCUS_NONE
	hit.mouse_filter = Control.MOUSE_FILTER_STOP
	hit.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	hit.pressed.connect(_confirm_pair)

func _confirm_pair() -> void:
	if book.act("compare"):
		I.sound(stage,"punch")
		stage.checkpoint()
		compare()

func deduce(feedback := "") -> void:
	show_page("deduce")
	frame("写下第一条推断","选择有证据支持的一句　 /　 可以反复修正")
	I.text(self,"第十三张票，究竟用来做什么？",Rect2(166,179,945,70),27,I.IVORY,true,true)
	for i in 3:
		var key: String = ["E01","E02","E03"][i]
		var x := 159+i*322
		I.slab(self,Rect2(x,267,306,104),I.PAPER)
		I.text(self,key+"　"+FILES[key][0],Rect2(x+13,276,278,37),18,I.RED,true)
		I.text(self,["右侧是三角形缺口","普通客票打圆孔","遇险调船，连号打三角孔"][i],Rect2(x+8,315,290,40),18,I.DEEP,true)
	I.text(self,feedback if feedback!="" else "从票号到船上人数，中间还缺了什么？",Rect2(169,389,941,64),20,I.GOLD,true)
	btn("Passenger","额外卖出的一张普通客票",165,475,454,deduce.bind("普通客票打圆孔。旧票边缘的尖角从哪里来？"))
	btn("Dispatch","遇险时使用的调船凭证",653,475,450,_solve)
	btn("Fake","后来伪造的假票",165,541,454,deduce.bind("两种孔都符合旧渡规。仅凭孔形不同，还不能说它是假的。"))
	btn("Book","再翻一遍手账",653,541,450,journal)

func _solve() -> void:
	if book.act("dispatch"):
		stage.checkpoint()
		call("ending")
	elif not book.has("read"): call("notice")
	else: journal()

func atlas() -> void:
	show_page("atlas")
	frame("青云镇行路图","已到访可直达　·　"+stage.key_name(KEY_R)+" 追查当前疑点")
	var d: Dictionary = book.snapshot()
	var keys := ["box","noodle","dock","school","watch","workshop","clinic","plaza"]
	var tiles := ["shop","noodle","nat_dock","school","tea_house","workshop","clinic","gate"]
	var centers := [Vector2(459,292),Vector2(688,216),Vector2(1017,357),Vector2(610,501),Vector2(246,292),Vector2(350,479),Vector2(852,493),Vector2(723,357)]
	for edge in [[4,0],[0,7],[7,2],[7,1],[7,3],[3,6],[0,5]]:
		var a: Vector2 = centers[edge[0]]
		var b: Vector2 = centers[edge[1]]
		I.line(self,minf(a.x,b.x),a.y+14,maxf(2,absf(a.x-b.x)),Color("5b8176"),2)
		I.line(self,b.x,minf(a.y,b.y)+14,2,Color("5b8176"),absf(a.y-b.y))
	var target: String = Q.WHERE.get(Q.objective(d),d.track)
	var current := ""
	for k in keys:
		if book.position().distance_to(stage.ENTRY[k])<172: current=k
	if book.inside(): current = "school" if book.in_archive() else "noodle"
	for i in keys.size():
		var id: String = keys[i]
		var p: Vector2 = centers[i]
		var x := int(p.x)-90
		var y := int(p.y)
		var file: String = tiles[i] if id=="dock" else "bldg_"+str(tiles[i])
		if id!="plaza":
			I.art(self,"buildings/"+file,Rect2(x+60,y-51,60,60))
		else:
			I.text(self,"◆",Rect2(x+50,y-35,80,35),23,I.GOLD,true)
		var tag := "  ·  此处" if current==id else ("  ·  直达" if id in d.visited else "")
		var b := btn(id,stage.STOPS[id]+tag,x,y+8,180,stage.go.bind(id),id==target,41,15)
		if id==target: b.grab_focus()
	I.text(self,stage.objective(),Rect2(160,589,700,45),18,I.GOLD)
	btn("Villagers","街坊与约定  "+stage.key_name(KEY_V),887,586,219,call.bind("locals"))

func help() -> void:
	show_page("help")
	frame("调查须知","键鼠操作　 /　 无需输入文字")
	var commands := "移动　　WASD 或方向键，Shift 加速。也可单击地面行走。\n互动　　点物件或按 %s，带路时再按可停下。\n调查　　%s 翻手账，%s 追查当前疑点，%s 查看时段。\n走访　　%s 走访街坊和支线，%s 查看地图。\n阅读　　F2 放大页面原文，方向键翻阅，Esc 返回。\n设置　　F1 设置音量、字幕、步速和键位。Esc 暂停存档。" % [stage.key_name(KEY_F),stage.key_name(KEY_TAB),stage.key_name(KEY_R),stage.key_name(KEY_T),stage.key_name(KEY_V),stage.key_name(KEY_M)]
	I.text(self,commands,Rect2(163,179,930,346),21,I.IVORY)
	btn("Resume","继续调查",165,562,272,close,true)
	btn("Book","翻阅手账",485,562,272,journal)
	btn("Map","查看行路图",805,562,272,atlas)

func pause_page(status := "") -> void:
	show_page("pause")
	frame("暂停调查",Q.CHAPTERS[Q.chapter(book.snapshot())-1]+"　 /　 "+Q.PERIODS[book.phase()])
	I.text(self,status if status!="" else "手动存档　·　自动保留最近三次调查进度",Rect2(164,185,923,48),19,I.GOLD)
	btn("Resume","继续调查",162,258,256,close,true)
	btn("Help","操作说明",162,326,256,help)
	btn("Title","保存并回到首页",162,394,256,_title)
	btn("Quit","保存并退出",162,462,256,_quit)
	for i in 3:
		var slot: String = book.SLOTS[i+3]
		var y := 257+87*i
		I.text(self,"卷 "+str(i+1)+"　"+I.slot_text(book.peek(slot)),Rect2(474,y,460,54),17,I.PALE)
		btn(slot,"写入",979,y,129,_manual.bind(slot,false))
	I.text(self,"在首页选择「继续调查」可读取存档。",Rect2(474,527,604,45),16,I.MUTE)
	btn("Settings","设置与按键　F1",162,530,256,stage.settings)

func _manual(slot: String,confirmed: bool) -> void:
	if not confirmed and not book.peek(slot).is_empty():
		show_page("overwrite")
		frame("覆盖存档？",I.slot_text(book.peek(slot)))
		I.text(self,"此操作将替换你选中的手动档。",Rect2(163,275,890,62),22,I.IVORY,true)
		btn("Back","返回",323,420,280,pause_page,true)
		btn("Overwrite","确认覆盖",664,420,280,_manual.bind(slot,true))
	else:
		pause_page("已保存　·　"+I.slot_text(book.snapshot()) if stage.checkpoint(slot) else book.error)

func _title() -> void:
	if stage.checkpoint(): get_tree().change_scene_to_file("res://scenes/MainMenu.tscn")
	else: pause_page(book.error)

func _quit() -> void:
	if stage.checkpoint(): get_tree().quit()
	else: pause_page(book.error)
