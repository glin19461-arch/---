## 复原桌。点击、数字键与方向键都通过同一个案卷判定。
extends "res://src/presentation/ferry/CasePages.gd"
const D = preload("res://src/presentation/ferry/CaseDossier.gd")
const Sketch = preload("res://src/presentation/ferry/SceneProof.gd")
const PHASE_NOTES := [
	"小满收了早摊。学校的档案室开着，杂货铺门前也摆出了清理旧柜用的工具。",
	"巷子里亮起灯。雨打在茶馆檐下，老陈把那本受过潮的巡更簿放在桌上。",
	"雨停了。卫生所找到了当晚的一本登记册，允许你凭调船联核对匿名摘页。",
	"老周在小学档案室等你。若有人托阿May 转交回信，现在可以去广场取。",
	"人群向渡口走去。展牌还没有挂上。最后一次核稿前，你仍然可以约见证人。",
	"雾散了。街上第一家开门的，还是小满的面馆。"
]

func _period_name() -> String:
	return Q.PERIODS[book.phase()]

func sketch(code: String,tokens: Array,point: Vector2) -> void:
	var plan := Sketch.new()
	plan.code = code
	plan.tokens = tokens
	I.place(self,plan,Rect2(point,Vector2(956,151)))

func _act(id: String) -> bool:
	if not book.act(id):
		close()
		stage.message("当前位置或证据不足。"+book.next_step())
		return false
	stage.checkpoint()
	return true

func _next() -> void:
	call("lead")

func _view_background(file: String, title: String, subtitle: String) -> void:
	I.art(self,"ui/"+file,Rect2(0,0,1280,720),true)
	I.slab(self,Rect2(0,0,1280,720),Color("021a2144"))
	I.slab(self,Rect2(66,64,672,592),Color("08282af5"),I.EDGE)
	I.text(self,title,Rect2(109,100,578,42),19,I.GOLD)
	I.line(self,109,160,579,I.EDGE)
	I.text(self,subtitle,Rect2(108,176,580,84),34,I.IVORY,false,true)

func _story_buttons(primary: String,fn: Callable,other: String,fn2: Callable) -> void:
	btn("Next",primary,109,555,279,fn,true,52,18)
	btn("Secondary",other,407,555,278,fn2,false,52,18)

func milestone(code: String) -> void:
	show_page("result",code!="D1")
	var item: Array = D.RESULTS[code]
	if code!="D1":
		frame("推断入卷　·　"+code,_period_name())
		sketch(code,book.snapshot().layout[code],Vector2(155,184))
		I.text(self,item[0],Rect2(158,350,964,57),29,I.IVORY,false,true)
		I.text(self,item[1],Rect2(159,409,955,77),20,I.PALE)
		I.text(self,item[2],Rect2(159,489,948,52),18,I.GOLD)
		btn("Next","继续调查　→",159,563,310,_next,true)
		btn("Journal","翻阅手账",485,563,304,journal)
		btn("Leave","留在这里",804,563,305,close)
		I.sound(stage,"bell")
		return
	_view_background("ferry_pier","推 断  "+code+"　 /　 已记入手账",item[0])
	I.text(self,item[1],Rect2(112,273,569,138),22,I.PALE)
	I.text(self,item[2],Rect2(112,423,561,84),19,I.GOLD)
	_story_buttons("继续调查　→",_next,"留在这里",close)
	I.sound(stage,"bell")

func findings() -> void:
	show_page("findings")
	frame("已核实的推断",_period_name()+"　 /　 回看不改变进度")
	var y := 202
	for code in D.RESULTS:
		if book.has(code):
			btn(code,code+"　　 "+D.RESULTS[code][0],161,y,954,milestone.bind(code),false,59)
			y += 76
	btn("Back","回到手账",160,556,296,journal)
	if book.phase()==6: btn("Credits","回看结局",502,556,296,call.bind("final_scene"))
	if book.has("paired"): btn("Tickets","叠票原件",837,556,277,compare.bind(""))

func later_hint(id: String) -> void:
	var code: String = Q.objective(book.snapshot())
	var n: int = book.hint()
	var s: String = book.next_step()
	if n == 1: s = "先看原件右下方的批注。还缺哪一段时间的见证？"
	if n == 3: s = "追查会带你前往当前疑点。推断错了，已放对的部分会保留。"
	journal(id,"提示 %d　%s" % [n,s])

func period_prompt() -> void:
	if book.phase()>=5:
		_next()
		return
	show_page("period",false)
	var phase: int = book.phase()
	var pic: String = ["ferry_window","ferry_tea","ferry_pier","ferry_archive","ferry_lamps"][phase]
	_view_background(pic,_period_name()+"　 /　 确认时间","前往"+Q.PERIODS[phase+1])
	I.text(self,PHASE_NOTES[phase],Rect2(111,255,562,144),22,I.PALE)
	var s := "已查过的材料与约定全部保留。其余地点仍可回访。"
	if phase==1: s = "老陈会在茶馆等你。未查的回执和底联仍可回头取。"
	if phase==3 and book.has("public"): s = "未完成的约定　·　小林托阿May 午后在广场转交密封信。"
	if phase==4: s = "这一步只推进时间。正式发布前还会请你最后确认。"
	I.text(self,s,Rect2(112,394,566,62),17,I.GOLD)
	var pending: String=call("pending_words")
	if pending!="": I.text(self,pending,Rect2(112,458,563,79),16,I.IVORY)
	_story_buttons("确认前往",_advance,"先不去",close)

func _advance() -> void:
	if not _act("advance"): return
	stage.apply_period()
	I.sound(stage,"bell")
	_next()

func document(id: String, reply := "") -> void:
	if id=="seal":
		_seal_desk(0)
		return
	var sheet: Array = D.DOSSIER[id]
	show_page("document",id!="watch")
	if id=="watch":
		I.art(self,"ui/ferry_tea",Rect2(0,0,1280,720),true)
		I.slab(self,Rect2(66,75,1148,565),Color("051f23cd"),I.EDGE)
		I.text(self,sheet[0],Rect2(132,96,832,65),32,I.IVORY,false,true)
	else: frame(sheet[0],sheet[1])
	var left := 142
	I.slab(self,Rect2(left,188,513,393),I.PAPER)
	I.text(self,sheet[1],Rect2(167,203,460,46),18,I.RED)
	I.line(self,167,257,451,I.TEA)
	I.text(self,sheet[2],Rect2(168,267,457,271),20,I.DEEP)
	I.text(self,sheet[3],Rect2(685,191,433,90),21,I.IVORY)
	for i in 3:
		btn("Evidence"+str(i),sheet[4][i],686,307+66*i,427,_check_document.bind(id,i),false,53,17)
	if reply!="": I.text(self,reply,Rect2(683,498,433,94),17,I.GOLD)
	if id=="watch": btn("Replay","再听一次",695,588,192,_beat,false,38,17)
	btn("Leave","合上原件",918,588,194,close,false,38,17)

func _seal_desk(index: int,reply := "") -> void:
	show_page("seal")
	frame("旧渡务柜　·　拼合骑缝章","主票在左　/　选择一张底联，观察合印处")
	I.text(self,"箱底压着三张底联。圆印横跨两张纸，流水号应当相同。",Rect2(156,177,951,49),20,I.IVORY)
	sketch("seal",[index],Vector2(155,237))
	I.text(self,reply if reply!="" else "检查拼缝两侧的红印和票号，确认是不是同一张纸。",Rect2(161,395,942,50),18,I.GOLD,true)
	for i in 3:
		var b := btn("Slip"+str(i),"试拼底联　"+"甲乙丙"[i],155+326*i,463,303,_seal_desk.bind(i,""),i==index,48)
		if i==index: b.grab_focus()
	btn("Verify","确认拼合",156,554,454,_join_seal.bind(index),true)
	btn("Leave","先放回去",658,554,453,close)

func _join_seal(index: int) -> void:
	if index == 0:
		_seal_desk(index,"票号一致，但“溪”字压得太低，两半红印接不上。")
	elif index == 1:
		_seal_desk(index,"红印正好对上。再核对末两位数字，别把 31 当成 13。")
	else:
		_check_document("seal",index)

var playing := 0

func _beat() -> void:
	if page!="document": return
	var replay := get_node_or_null("Replay")
	if replay==null: return
	playing+=1
	var session := playing
	var elapsed := 0.0
	for beat in preload("res://src/presentation/ferry/TrailPlayback.gd").SIGNALS:
		var delay: float=beat[0]-elapsed
		if delay>0: await get_tree().create_timer(delay,true).timeout
		if session!=playing or not is_instance_valid(replay) or not replay.is_inside_tree(): return
		elapsed=beat[0]
		I.sound(stage,beat[1],beat[2])

func _check_document(id: String,index: int) -> void:
	var sheet: Array = D.DOSSIER[id]
	if index != sheet[5]:
		document(id,sheet[6])
		return
	if not _act(id): return
	I.sound(stage,"punch" if id=="seal" else "paper")
	stage.apply_period()
	if id=="directory":
		book.remember("商户名录","林家货栈，小林当年在泵房帮忙。")
		stage.checkpoint()
		call("site","plaza")
		return
	book.remember(sheet[8],FILES[sheet[7]][2])
	stage.checkpoint()
	found(sheet[7])

func found(k: String) -> void:
	var record: Array = FILES[k]
	show_page("found")
	frame("收进手账　·　"+record[0],record[1])
	I.slab(self,Rect2(163,199,950,246),I.PAPER)
	I.text(self,k+"   /   "+record[0],Rect2(203,217,842,45),24,I.RED,false,true)
	I.line(self,203,278,863,I.TEA)
	I.text(self,record[2],Rect2(203,286,850,130),22,I.DEEP)
	I.text(self,book.next_step(),Rect2(167,464,935,64),20,I.GOLD)
	btn("Next","追查下一步",161,558,302,_next,true)
	btn("Proof","打开手账",487,558,302,journal.bind(k,""))
	btn("Walk","在附近走走",813,558,302,close)

func rebuild(code: String, reply := "") -> void:
	var play: Array = D.DECISIONS[code]
	var d: Dictionary = book.snapshot()
	if not Q.ready(d,code):
		journal()
		return
	if book.has(code):
		milestone(code)
		return
	show_page("rebuild")
	frame("复原桌　·　"+str(play[0]),"手账　/　"+code+"　　　选择下一个位置的内容")
	var placed: Array = d.layout[code]
	var rows: Array = play[3]
	var request: Array = {
		"D2":["20:10　·　第一次离岸","20:34　·　回埠记录","20:48　·　再次离岸"],
		"D3":["21:06　·　担架","21:08　·　断裂声","最后一刻　·　缆绳"],
		"D4":["票数指的是什么","为何传成超载","还要说明什么"]
	}[code]
	I.text(self,str(request[placed.size()])+"　　　"+str(play[1]),Rect2(147,165,965,53),21,I.IVORY,true,true)
	sketch(code,placed,Vector2(155,222))
	I.text(self,reply if not reply.is_empty() else play[2],Rect2(155,376,956,67),18,I.GOLD,true)
	var got_focus := false
	for i in rows.size():
		var token: String = rows[i][0]
		var b := btn("Token"+str(i),rows[i][1],153+i*327,454,303,_put.bind(code,token),false,58,17)
		if token in placed:
			b.disabled = true
			b.modulate.a = 0.5
		elif not got_focus:
			b.grab_focus()
			got_focus = true
	btn("Undo","撤回一步",154,566,262,_put.bind(code,"undo")).disabled = placed.is_empty()
	btn("Clues","翻看证据",487,566,267,journal)
	btn("Back","先不推断",818,566,285,close)

func _put(code: String,token: String) -> void:
	if not book.reconstruct(code,token):
		var count: int = book.snapshot().layout[code].size()
		rebuild(code,D.DECISIONS[code][4][count])
		return
	I.sound(stage,"peg")
	stage.checkpoint()
	if book.has(code): milestone(code)
	else: rebuild(code)
