extends "res://src/presentation/ferry/ChroniclePages.gd"
const L = preload("res://src/world/FerryLife.gd")
const N = preload("res://src/agents/FerryNeighbours.gd")
const Keepsake = preload("res://src/presentation/ferry/Keepsake.gd")
const EXTRA := {
	"S01":["烤盘单","面包店 · 李婶","汛夜，末炉。\n上盘七个，下盘六个。\n\n旁边一行铅笔字：\n装篮十二，另包一个。"],
	"S02":["留餐签","青溪渡口 · 值房","末班留餐　壹份\n\n船工许川，收船后自取。\n纸角向内折了两次，上头留着一点烤焦的面屑。"],
	"S03":["旧钳拓样","杂货铺 · 票箱内盖","汛年五月，验钳。\n\n拓样上牙留有三角小豁。\n同页另批：六月大水后，钳送赵记。"],
	"S04":["修钳收条","赵记铁铺 · 工钱簿","汛年七月初二。\n\n旧钳上牙缺角，换新一对。\n旧件封存。款清，交渡务。"],
	"S05":["六年灯册","土地庙 · 孙婆婆","每年六月，乙三位，一盏。\n连续写了六行。\n\n送灯人那栏，空白。\n末行贴着一小块咖啡色的纸。"],
	"S06":["预约纸条","咖啡馆 · 阿May","我愿意去庙里，跟她说声对不起。\n只请她一个人来。\n\n若有人打听，我就不去了。\n请别把这张纸贴出去。"]
}
const STORY := {
	"bread":["出炉十三，送走十二。","我把账数过四回，还是多出一只面包。你去渡口看看，有没有人留下取餐的纸签？","留给谁了？","还多送了一位乘客","另包给收船的船工","留餐签上写了领取人的差事。烤盘里数的是什么？","小满跑来借了一双筷子。李婶说，揭幕那天，她想给那张一直空着的椅子摆一副碗筷。"],
	"tool":["一副新牙，一张旧票。","有人说旧票的钳印对不上，怪我后来替人打过孔。帮我找找旧柜上的拓样，把修钳的日子理清楚。","什么时候换的钳口？","六月大水之后","五月验钳之前","看清验钳、涨水和付工钱的月份。收条上换掉的是哪副牙？","赵铁匠把收条的边角抚平了。旧钳有豁，新钳没有。他答应公开解释这件事，还要给展板打两枚铜扣。"],
	"lamp":["有盏灯，六年没写名字。","灯册里夹了一张字条。到咖啡馆去，阿May 替人留了口信。回来时记得，一个人来。","你打算怎么捎这句话？","收起字条，只约当事人","在庙门口打听是谁送的灯","","我在庙外停了脚。隔着门，先有人说了句“对不起”，过了很久，另一个人说：“进来吧，外头风大。”"]
}
const ORDER := ["bread","tool","lamp"]
const STATE := {"":"尚未答应","yes":"已答应","later":"改天再约","no":"谢绝过","reserve":"已留餐","after":"已澄清","quiet":"已赴约","crowd":"失约","waiting":"约好私谈"}
var read_job := ""

func _life() -> Dictionary:
	return book.snapshot().life

func _status(key: String) -> String:
	return _life().jobs.get(key,"")

func _done(key: String) -> bool:
	return _status(key) in L.FINISH[key]

func _caption(key: String) -> String:
	if book.phase()==6 and not _done(key): return "已错过"
	return STATE[_status(key)]

func _save_life() -> void:
	stage.sync_people()
	stage.checkpoint()

func destination_label(id: String) -> String:
	var place: String = L.PLACE[id]
	if id=="res_05" and book.has("public") and not book.has("letter"): place="青云广场"
	if id in L.PEOPLE and book.person(id).x>4700: place="渡口"
	return place+"　"+str(L.PEOPLE.get(id,EXTRA.S02[0] if id=="meal" else EXTRA.S03[0]))

func _job_for(item: String) -> String:
	for key in ORDER:
		if item in L.PAIRS[key]: return key
	return ""

func _hint_job(key: String) -> String:
	var status := _status(key)
	if _done(key): return "重读结局" if book.phase()<6 else "查看后日谈"
	if book.phase()==6: return "回访"+str(L.PEOPLE[L.HOSTS[key]])
	if status=="waiting":
		if not book.has("E09"): return "先核实伤者的自述"
		if book.phase()<_life().lamp_date: return "下一时段在庙里见"
		return "去庙门外守约"
	if status!="yes": return "找"+str(L.PEOPLE[L.HOSTS[key]])+("重新约定" if status!="" else "聊聊")
	for item in L.PAIRS[key]:
		if not book.has(item): return L.PLACE[L.SOURCES[item]]+" · 取"+EXTRA[item][0]
	return "回去核对两件旁证"

func locals() -> void:
	read_job=""
	show_page("locals")
	frame("街坊与约定","%s　 /　 旁证 %d / 6" % [Q.PERIODS[book.phase()],_life().items.size()])
	for i in 3:
		var key: String = ORDER[i]
		var x := 150+i*332
		I.slab(self,Rect2(x,183,315,189),I.PAPER)
		Keepsake.sketch(self,key,Vector2(x+61,238))
		I.text(self,L.TITLES[key],Rect2(x+116,199,188,44),22,I.DEEP,false,true)
		I.text(self,_caption(key),Rect2(x+117,242,172,33),16,I.RED)
		I.text(self,STORY[key][0],Rect2(x+17,276,290,34),17,I.TEA)
		btn(key,_hint_job(key),x+13,314,289,story.bind(key),_status(key) in ["yes","waiting"],43,16)
	I.text(self,"走访街坊　　/　　点名字前往，已见过的人可直接回访",Rect2(152,380,910,45),18,I.IVORY)
	var i := 0
	for id in L.PEOPLE:
		var x := 150+(i%5)*200
		var y := 434+(i/5)*74
		var available: bool = book.person(id)!=Vector2.ZERO
		var b := btn(id,"　　　 "+str(L.PEOPLE[id]),x,y,185,stage.visit.bind(id),false,64,18)
		if not available:
			b.text="　　 小林暂离"
			b.disabled=true
		I.art(self,"characters/"+id+"_idle",Rect2(x+8,y+4,59,55))
		i+=1
	btn("Pins","对照原话",151,595,212,quotes.bind("",0,true),false,43)
	btn("All","按人查谈话",378,595,221,roster,false,43)
	I.text(self,"三段故事都可跳过，揭幕后回访街坊。",Rect2(618,592,500,46),16,I.MUTE,true)

func arrival(id: String) -> void:
	if not book.nearby(id):
		stage.message("离得还有些远，请靠近"+L.PLACE[id]+"。")
		return
	if id in L.PEOPLE:
		if read_job!="" and L.HOSTS.get(read_job)==id:
			var key := read_job
			read_job=""
			_host(key)
		else: call("social",id)
		return
	_collect("S02" if id=="meal" else "S03")

func story(key: String) -> void:
	read_job=""
	show_page("side")
	frame("街坊手记　·　"+L.TITLES[key],"旁证独立存放　/　"+_caption(key))
	var host: String = L.HOSTS[key]
	I.art(self,"characters/"+host+"_idle",Rect2(150,187,119,129))
	var line: String = STORY[key][1]
	if _done(key): line=_result(key) if book.phase()<6 else N.afterword(book.snapshot(),host)
	elif book.phase()==6: line="展览的事已定。这回没能把两件东西放在一起。去听听他们现在怎么说吧。"
	elif _status(key)=="waiting": line="阿May 收起预约条。孙婆婆说，核实本人口述之后，等约好的时辰到了再来。说话时，我们都在门外。"
	if book.phase()==6 and _status(key)=="waiting": line="约见的时辰过了。小庙门外的灯还亮着，孙婆婆替你收好了那张纸条。"
	I.text(self,line,Rect2(289,187,806,126),21,I.IVORY)
	for i in 2:
		var item: String = L.PAIRS[key][i]
		var x := 158+i*484
		I.slab(self,Rect2(x,333,458,134),I.PAPER)
		I.text(self,item+"   "+EXTRA[item][0],Rect2(x+20,342,425,53),23,I.DEEP,false,true)
		I.text(self,EXTRA[item][1],Rect2(x+21,387,422,37),17,I.TEA)
		I.text(self,"已收录" if book.has(item) else "待查",Rect2(x+333,423,105,35),16,I.RED,true)
	var action: String = "前往"+L.PLACE[host]+"　·　"+_hint_job(key)
	if _done(key) or book.phase()==6: action="回访"+L.PEOPLE[host]
	elif _status(key) in ["yes","waiting"]: action=_hint_job(key)
	btn("Next",action,158,489,616,_track_job.bind(key),true)
	btn("Back","其他街坊",790,489,310,locals)
	for i in 2:
		var item: String = L.PAIRS[key][i]
		var label := ("读原件　" if book.has(item) else "去找　")+str(EXTRA[item][0])
		if book.phase()==6 and not book.has(item): label="未收录　"+str(EXTRA[item][0])
		var b := btn(item,label,158+i*484,557,458,_find.bind(item))
		if not book.has(item) and book.phase()==6: b.disabled=true

func _track_job(key: String) -> void:
	if book.phase()==6:
		read_job=""
		stage.visit(L.HOSTS[key])
		return
	var state := _status(key)
	if state=="yes":
		for item in L.PAIRS[key]:
			if not book.has(item):
				_find(item)
				return
	if state=="waiting":
		if not book.has("E09"):
			lead()
			return
		if book.phase()<_life().lamp_date:
			if book.has(Q.NEXT_PHASE[book.phase()]): period_prompt()
			else: lead()
			return
	if not _done(key) and book.phase()<6: read_job=key
	stage.visit(L.HOSTS[key])

func _find(item: String) -> void:
	if book.has(item):
		_paper(item)
		return
	if item=="S06" and book.has("public") and not book.has("letter"):
		show_page("cafe_note")
		frame("咖啡馆　·　门口的便签","阿May 留字")
		I.text(self,"预约条在店里收着。我先去广场递一封回信，送完就回来。",Rect2(198,252,860,149),22,I.IVORY,true)
		btn("Plaza","去广场看看",171,490,430,stage.go.bind("plaza"),true)
		btn("Later","待会儿来",644,490,430,close)
		return
	if item=="S06" and not book.has("S05"):
		stage.message("请先取土地庙的六年灯册。")
		_find("S05")
		return
	var id: String = L.SOURCES[item]
	if book.nearby(id): _collect(item)
	else:
		read_job=""
		stage.visit(id)

func _collect(item: String) -> void:
	if not book.has(item):
		if not book.local("take",item): return
		I.sound(stage,"paper")
		_save_life()
	_paper(item)

func _paper(item: String) -> void:
	if not book.has(item): return
	var key := _job_for(item)
	show_page("side_item")
	frame("旁证　·　"+EXTRA[item][0],item+"　 /　 "+EXTRA[item][1])
	I.slab(self,Rect2(165,196,941,321),I.PAPER)
	I.line(self,461,223,1,Color("b49c75"),264)
	Keepsake.sketch(self,key,Vector2(314,329),2.0)
	I.text(self,item+"　·　原件",Rect2(176,416,270,45),17,I.RED,true)
	I.text(self,EXTRA[item][2],Rect2(510,222,542,263),22,I.DEEP)
	btn("Return","回到故事",167,559,335,story.bind(key))
	if not _done(key) and book.phase()<6: btn("Next",_hint_job(key),519,559,584,_track_job.bind(key),true)

func _host(key: String) -> void:
	var id: String = L.HOSTS[key]
	if not book.local("meet",id): return
	var state := _status(key)
	if state=="yes":
		for item in L.PAIRS[key]:
			if not book.has(item):
				_find(item)
				return
		_puzzle(key)
	elif state=="waiting":
		if book.local("keep",key):
			book.record(id,_result(key),false,"私约")
			_save_life()
			_scene_end(key)
			return
		story(key)
	else:
		var prefix := "上回你说不方便，我没再打扰。今天有空了？\n" if state=="no" else ("我还给你留着呢。\n" if state=="later" else "")
		talk(id,L.PEOPLE[id],prefix+STORY[key][1],[
			["我来查一查",_promise.bind(key,"yes")],["先留着，晚点来",_promise.bind(key,"later")],
			["这件事我不接",_promise.bind(key,"no")],["先看看手记",story.bind(key)]])

func _promise(key: String,answer: String) -> void:
	var id: String = L.HOSTS[key]
	if _status(key)!=answer and not book.local("promise",key,answer): return
	var reply := "成。我等你带着两样东西回来。"
	if answer=="no": reply="好，我另想办法。哪天想再看看，东西还在。"
	if answer=="later": reply="那就说好，等你腾出空来。手记里记着路。"
	talk(id,L.PEOPLE[id],reply,[["翻看约定",story.bind(key)],["先告辞",close]])

func _puzzle(key: String,note := "") -> void:
	show_page("side_puzzle")
	frame(L.TITLES[key],"两份材料　/　"+L.PEOPLE[L.HOSTS[key]])
	for i in 2:
		var item: String=L.PAIRS[key][i]
		var x := 155+i*486
		I.slab(self,Rect2(x,186,462,244),I.PAPER)
		I.text(self,EXTRA[item][0],Rect2(x+23,193,411,47),21,I.RED,false,true)
		I.text(self,EXTRA[item][2],Rect2(x+24,241,415,180),17,I.DEEP)
	I.text(self,note if note!="" else STORY[key][2],Rect2(157,434,948,69),20,I.GOLD,true)
	btn("ChoiceA",STORY[key][3],157,511,460,_decide.bind(key,0))
	btn("ChoiceB",STORY[key][4],642,511,460,_decide.bind(key,1))
	btn("Return","先收起来",158,578,235,story.bind(key))
	if key=="lamp": I.text(self,"这句话会传出去。选择后无法改口。",Rect2(500,577,588,45),16,I.MUTE,true)

func _decide(key: String,index: int) -> void:
	var id: String=L.HOSTS[key]
	var choice: String={"bread":["extra","reserve"],"tool":["after","before"],"lamp":["quiet","crowd"]}[key][index]
	if not book.local("resolve",key,choice):
		_puzzle(key,STORY[key][5])
		return
	book.record(id,STORY[key][index+3],true,"公开" if choice=="crowd" else "当面")
	book.record(id,_result(key))
	_save_life()
	if _done(key): _scene_end(key)
	else: story(key)

func _scene_end(key: String) -> void:
	var status := _status(key)
	var scenes := {
		"reserve":["ferry_noodle","小满面馆　 /　 李婶","还缺一双筷子","李婶把篮子放在凳子上，撕下那张留餐签。\n\n“我还以为是谁落下的。原来那天，他连收工都没赶上。”","她指指窗边的位置，请小满把那张凳子留下。"],
		"after":["ferry_pier","青溪渡口　 /　 赵铁匠","两颗铜扣","老赵把两副钳口在手里颠了颠。\n\n“七月才换的牙，怎么改得了六月的票？这两张单子，借我挂一会儿。”","他捡起松动的木框，往板角比了比铜扣的宽窄。"],
		"quiet":["ferry_lamps","土地庙外　 /　 一场私约","退到门外","我把纸条折好，放回口袋。阿岚进去了。我和孙婆婆一道，往石阶下走了几步。\n\n隔着门，有人说了声“对不起”。","隔了好一阵，才听见阿岚说：“进来吧，外头风大。”"],
		"crowd":["ferry_lamps","土地庙外　 /　 失约","空着的椅子","有人顺着我的问话找到了庙门口，又有人去咖啡馆问送灯人的名字。\n\n阿May 赶来时，手里多了两份托她带来的口信。","“都说不来了。”孙婆婆没问缘由，替他们把灯点上。"]
	}
	var scene: Array=scenes[status]
	show_page("side_end",false)
	_view_background(scene[0],scene[1],scene[2])
	I.text(self,scene[3],Rect2(111,262,562,160),21,I.IVORY)
	I.text(self,scene[4],Rect2(111,426,562,91),20,I.GOLD,false,true)
	_story_buttons("翻开街坊手记",story.bind(key),"回到街上",close)

func _result(key: String) -> String:
	if _status(key)=="waiting": return "我只把约见的时辰告诉了两个人。等核实伤者口述后，到土地庙外守约。"
	if _status(key)=="crowd": return "消息传到了咖啡馆。阿May 捎话说两人都不来了。庙里那盏灯照样亮着。"
	return STORY[key][6]

func roster() -> void:
	show_page("roster")
	frame("按人查谈话","最近一句在前　 /　 钉住两段话可并排核对")
	var i := 0
	for id in L.PEOPLE:
		btn(id,L.PEOPLE[id]+"　·　"+N.LINES[id][0],156+(i%2)*487,193+(i/2)*67,456,quotes.bind(id))
		i+=1
	btn("Back","回到街坊",159,567,315,locals)
	btn("Pinned","对照原话",494,567,304,quotes.bind("",0,true),true)
	btn("All","全部记录",818,567,278,history)

func quotes(id: String,offset := 0,pins := false) -> void:
	show_page("quotes")
	var d: Dictionary = book.snapshot()
	frame("对照原话" if pins else L.PEOPLE[id]+"　·　谈话","按时间倒序　/　点击纸签可以置顶或取下")
	var matched := []
	for i in range(d.log.size()-1,-1,-1):
		var row: Dictionary=d.log[i]
		if (str(i) in d.life.pins) if pins else (row.get("id")==id or row.who==L.PEOPLE[id]):
			matched.append(i)
	if offset>=matched.size(): offset=0
	if matched.is_empty(): I.text(self,"暂无钉住的原话。请从「按人查谈话」中选取。" if pins else "还没有谈过。去找本人聊聊吧。",Rect2(178,270,926,129),23,I.PALE,true)
	for i in mini(2,matched.size()-offset):
		var ix: int=matched[offset+i]
		var row: Dictionary=d.log[ix]
		var x := 155+486*i
		I.slab(self,Rect2(x,193,461,328),I.PAPER)
		var when: String=Q.PERIODS[int(row.phase)] if row.has("phase") else "旧记"
		I.text(self,row.who+"　/　"+when+"　"+row.get("scope",""),Rect2(x+20,200,423,52),16,I.RED)
		I.text(self,row.text,Rect2(x+21,258,414,182),18,I.DEEP)
		btn("Pin"+str(ix),"取下纸签" if str(ix) in d.life.pins else "钉上这句",x+21,457,419,_pin.bind(str(ix),id,offset,pins),false,43)
	btn("Back","按人查谈话",156,565,215,roster)
	if not pins: btn("Visit","去找本人",389,565,204,stage.visit.bind(id))
	if offset>0: btn("Recent","较新",705,565,183,quotes.bind(id,offset-1,pins))
	if offset+2<matched.size(): btn("Older","更早",907,565,195,quotes.bind(id,offset+1,pins))

func _pin(index: String,id: String,offset: int,pins: bool) -> void:
	if book.local("pin",index):
		stage.checkpoint()
		quotes(id,offset,pins)
