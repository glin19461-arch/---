extends "res://src/presentation/ferry/CaseBook.gd"
const Witness = preload("res://src/agents/FerryWitness.gd")
const MAN := "小满"
const LAN := "阿岚"
const INVITE := "你也来问那半碗面？先垫垫肚子吧。跟我去店里，旧账都还在。"
var opening: Tween
var poster: Label
var card: Control

func hotkey(code: int) -> bool:
	if page == "intro":
		if code in [KEY_ENTER,KEY_SPACE,KEY_ESCAPE,KEY_KP_ENTER]: _end_intro()
		return true
	if page == "letter" and code == KEY_ESCAPE and not book.has("read"):
		notice()
		return true
	return super.hotkey(code)

func intro() -> void:
	show_page("intro",false)
	var dark := I.slab(self,Rect2(-1920,-1080,5120,2880),Color("071e21"))
	var back := I.art(self,"ui/ferry_window",Rect2(0,0,1280,720),true)
	var veil := I.slab(self,Rect2(0,0,1280,720),Color("052125b0"))
	card = Ticket.show_on(self,Vector2(642,318),1.35)
	card.rotation = -0.075
	var pier := I.art(self,"ui/ferry_pier",Rect2(0,0,1280,720),true)
	pier.modulate.a = 0
	poster = I.text(self,"青溪渡口\n\n六年前汛夜\n十三人同船\n疑因超载\n船工遇难",Rect2(165,202,102,137),15,I.RED,true,true)
	poster.modulate.a = 0
	I.slab(self,Rect2(0,543,1280,177),Color("051d22ef"))
	var sub := I.text(self,"六年前，青溪渡口的一场汛灾，夺走了船工许川的命。",Rect2(128,556,1024,74),26,I.IVORY,true,true)
	I.button(self,"Skip","跳过序幕　Enter",Rect2(1018,642,213,46),_end_intro)
	I.text(self,"第 一 幕     /     半 碗 面",Rect2(44,651,450,32),17,I.GOLD)
	opening = create_tween().set_pause_mode(Tween.TWEEN_PAUSE_PROCESS)
	I.sound(stage,"punch")
	if not stage.still:
		card.scale = Vector2.ONE*0.68
		opening.tween_property(card,"scale",Vector2.ONE*1.35,1.8).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		opening.tween_interval(1.2)
	else: opening.tween_interval(3.0)
	opening.tween_callback(func():
		I.sound(stage,"wood")
		sub.text = "明晚揭幕的展牌，把传了六年的话印成了铅字。"
	)
	opening.tween_property(pier,"modulate:a",1.0,0.5)
	opening.parallel().tween_property(poster,"modulate:a",1.0,0.7)
	opening.tween_interval(3.0)
	opening.tween_callback(func():
		I.sound(stage,"bell")
		sub.text = "那天卖票的人，是我的母亲。今天，我带着她寄来的旧票回到了青云镇。"
		for node in [dark,back,veil,card]: node.hide()
		if not stage.still: stage.camera.zoom *= 0.67
	)
	opening.tween_interval(2.5)
	opening.tween_property(pier,"modulate:a",0.0,1.1)
	opening.parallel().tween_property(poster,"modulate:a",0.0,0.6)
	opening.parallel().tween_property(stage.camera,"zoom",Vector2.ONE*stage.ui.scale.x*1.42,1.35).set_trans(Tween.TRANS_SINE)
	opening.tween_callback(func(): sub.text = "小满　　“你也来问那半碗面？”")
	opening.tween_interval(1.3)
	opening.tween_callback(_end_intro)

func _end_intro() -> void:
	if page != "intro": return
	if opening and opening.is_valid(): opening.kill()
	stage._resize()
	book.remember(MAN,INVITE)
	stage.checkpoint()
	letter()

func letter(reverse := false) -> void:
	show_page("letter")
	frame("家书与船票","第一日　·　清晨　　　青溪渡口")
	I.slab(self,Rect2(157,193,456,334),I.PAPER)
	I.text(self,"给"+str(book.snapshot().name)+"：",Rect2(187,212,389,53),25,I.DEEP,false,true)
	I.text(self,"镇上要给旧渡口立块牌子了。\n信里夹着那晚最后一张票。\n\n去问问小满。那晚，他那半碗面\n吃完没有？",Rect2(187,268,389,188),21,I.DEEP,false,true)
	I.text(self,"母亲  ·  方棠",Rect2(396,452,202,60),22,I.RED,true,true)
	Ticket.show_on(self,Vector2(875,335),1.06,false,reverse)
	I.text(self,"船工另计，最多十二名乘客。" if reverse else "票边的缺口像是少了一角。",Rect2(652,469,452,48),18,I.MUTE,true)
	btn("Turn","翻到正面" if reverse else "翻看背面",163,574,234,letter.bind(not reverse))
	var b := btn("Notice","查看展牌校样",422,574,310,notice,true)
	btn("Leave","先去走走",756,574,342,close)
	b.grab_focus()

func notice() -> void:
	show_page("notice")
	frame("渡口纪念展　·　校样","明晚揭幕　　/　　选中一句需要核实的话")
	I.slab(self,Rect2(167,197,942,209),I.PAPER)
	I.text(self,"青溪旧渡记",Rect2(190,217,890,48),28,I.RED,true,true)
	I.line(self,262,280,736,Color("ad9065"))
	I.text(self,"六年前汛夜，渡船限乘十二人。\n当晚十三人同船，疑因超载，船工许川遇难。",Rect2(192,295,891,90),25,I.DEEP,true,true)
	I.text(self,"在校样上标出与十三号票有关的疑点。",Rect2(164,423,946,42),18,I.GOLD,true)
	btn("Question","圈出「十三人同船」",164,489,450,_question,true)
	var reply := I.text(self,"",Rect2(174,547,920,42),17,I.GOLD,true)
	btn("Known","圈出「限乘十二人」",656,489,450,func():
		reply.text = "登记的上限可以从票背读到。哪一句声称知道当晚的人数？")
	if book.near("notice"):
		btn("Rules","翻到背面 · 查旧渡规",166,596,440,_public_rules)
	btn("Leave","回到现场",659,596,447,close)
	if book.phase()<6 and not book.has("S02") and book.nearby("meal"):
		btn("Meal","值房 · 留餐签",916,215,165,call.bind("_collect","S02"),false,41,15)

func _question() -> void:
	if not book.has("read"): book.act("read")
	stage.checkpoint()
	if book.near("man") and not book.has("invite") and not book.has("together"):
		talk_man()
	else:
		close()
		stage.message("已记下疑点。"+book.next_step())

func _public_rules() -> void:
	if book.act("public_rules"):
		stage.checkpoint()
		journal("E03")

func talk(face: String, who: String, speech: String, choices: Array) -> void:
	show_page("talk",false)
	I.slab(self,Rect2(0,0,1280,720),Color("0314173a"))
	I.slab(self,Rect2(99,394,1082,290),Color("09282bfa"),I.EDGE)
	I.line(self,117,400,1045,I.GOLD,2)
	I.art(self,"characters/"+face+"_idle",Rect2(120,422,124,124))
	I.text(self,who,Rect2(260,413,811,41),23,I.GOLD,false,true)
	I.text(self,speech,Rect2(261,456,860,90),21,I.IVORY)
	for i in choices.size():
		var option: Array = choices[i]
		btn("Option"+str(i+1),option[0],138+511*(i%2),557+56*(i/2),492,_spoken_choice.bind(face,option),i==0,45,17)
	I.button(self,"Close","×",Rect2(1110,412,43,40),close,false,22)
	if book.nearby(face):
		book.local("meet",face)
		btn("Visit","再聊聊",885,412,207,call.bind("social",face),false,36,16)
	book.remember(who,speech)
	stage.checkpoint()

func _spoken_choice(face: String,option: Array) -> void:
	book.record(face,option[0],true)
	option[1].call()

func talk_man() -> void:
	var indoor: bool = book.inside()
	if not indoor: book.act("invite")
	var phrase := Witness.man(indoor,book.has("soup"),book.has("E05"))
	if indoor:
		talk("res_10",MAN,phrase,[
			["问那半碗面",_ask_man],["吃口面" if not book.has("soup") else "再聊聊那天",eat],
			["翻看送餐簿",ledger],["在店里走走",close]])
	else:
		talk("res_10",MAN,phrase,[
			["现在一起去面馆",_follow],["我想先问问阿岚",_later.bind(true)],
			["先让我看看展牌",notice],["稍后见",_later]])

func _later(ask_lan := false) -> void:
	book.remember("我","我想先问问阿岚。" if ask_lan else "稍后我自己去店里。")
	book.remember(MAN,"那我在面馆等你。广场北边，顺着热气找。")
	book.track("dock" if ask_lan else "noodle")
	book.act("later")
	stage.sync_people()
	stage.checkpoint()
	close()
	if ask_lan: stage.interact("lan")
	else: stage.message("小满在面馆等你。可以先找阿岚，打开地图查看路线。")

func _follow() -> void:
	if not book.act("follow"): return
	book.remember("我","我跟你一起去面馆。")
	book.remember(MAN,"路口等你。要是走散了，就在店里碰头。")
	stage.go("noodle",true)

func _ask_man() -> void:
	book.act("ask")
	book.remember("我","那一晚，你亲眼见过许川？")
	talk("res_10",MAN,"我在西岸码头摆摊。他把葱挑得干干净净，一口面没动。你要问时辰，就翻柜台上那本送餐簿。",[
		["过去查账",_approach_ledger],["坐下吃面" if not book.has("soup") else "听她再讲两句",eat],["回到店里",close],["查看手账",journal]])

func _approach_ledger() -> void:
	close()
	stage.interact("register")

func eat() -> void:
	if not book.near("table") and not book.has("soup"):
		close()
		stage.interact("table")
		stage.destination = "eat"
		return
	var first: bool = not book.has("soup")
	book.act("soup")
	I.sound(stage,"bowl")
	talk("res_10",MAN,"热汤下肚，碗沿还留着几根青葱。小满收起空碗。\n“跟你娘一样，吃得连一滴都不剩。”" if first else "那晚他还专门叮嘱我，面给他盖着，等回来再吃。",[
		["问那半碗面",_ask_man],["去柜台查账",ledger],["回到店里",close]])

func ledger(note := "") -> void:
	if not book.has("asked"):
		_ask_man()
		return
	if not book.near("register"):
		_approach_ledger()
		return
	show_page("ledger")
	frame("小满的送餐簿","汛夜　 /　 核对摊点和姓名")
	I.text(self,"许川点的那半碗面，是哪一笔？",Rect2(165,185,926,60),24,I.IVORY,true,true)
	for i in 3:
		var line: String = ["19:55　　 面馆堂食　　 老陈　　 汤面一碗","20:36　　 西岸码头　　 许川　　 半碗 · 葱另放","20:53　　 西岸码头　　 赵师傅　 清汤一碗"][i]
		btn("Row"+str(i),line,193,263+75*i,890,_choose_entry.bind(i),false,62,19)
	I.text(self,note,Rect2(179,493,900,60),19,I.GOLD,true)
	btn("Back","合上账本",459,583,360,close)

func _choose_entry(i: int) -> void:
	if i!=1:
		ledger("小满记得的是挑葱的人。你选的这条不是许川的名字。")
		return
	if book.act("ledger"):
		I.sound(stage,"paper")
		book.remember(MAN,"二十点三十六，西岸码头。人要没回来，挑葱的是谁？")
		stage.checkpoint()
		journal("E05")

func box_page() -> void:
	show_page("box")
	frame("杂货铺门前　·　旧渡务箱","铜锁已经松开，箱盖内侧有一张泛绿的纸")
	I.slab(self,Rect2(171,194,931,297),Color("553f32"),Color("b68d58"),4)
	for i in 6: I.line(self,179,224+i*47,915,Color("3a3129"),3)
	for x in [225,1024]:
		I.slab(self,Rect2(x,184,35,316),Color("b79452"),Color("59432e"),4)
	Ticket.show_on(self,Vector2(642,343),1.13,true).rotation = -0.055
	I.text(self,"普通收费客票 · 圆孔　　　　　另一种样卡的字被水泡花了。",Rect2(165,506,933,46),18,I.IVORY,true)
	btn("Sample","取下样卡，比对旧票",181,579,428,_sample,true)
	btn("Leave","暂时离开",655,579,428,close)
	if book.phase()<6 and not book.has("S03") and book.nearby("stamp"):
		btn("Rubbing","夹层 · 旧钳拓样",814,268,202,call.bind("_collect","S03"),false,44,16)

func _sample() -> void:
	if book.act("sample"):
		I.sound(stage,"punch")
		stage.checkpoint()
		compare()

func talk_lan() -> void:
	var paired: bool = book.has("paired")
	talk("res_07",LAN,Witness.lan(paired,book.has("E03")),[
		["出示两张票" if paired else "去老街找票箱",_present if paired else stage.go.bind("box")],
		["拿出母亲的信",letter],["问许川的事",_husband],["稍后再谈",close]])

func _husband() -> void:
	talk("res_07",LAN,"那是我丈夫。那天的水涨得太快，镇上人人都在数票，没人来问我，最后那条船到底往哪儿去了。",[
		["继续问票",talk_lan],["我会去查",close]])

func _present() -> void:
	if not book.act("rules"): return
	book.remember("我","这两种孔为什么不同？")
	talk("res_07",LAN,"遇上险情要调船，用的就是下一个号。打三角孔，不收钱。把这份旧规矩收好，别光听我说。",[
		["读旧渡规",journal.bind("E03","")],["写下推断",deduce.bind("") if book.has("read") else notice]])

func neighbour(id: String, who: String) -> void:
	talk(id,who,Witness.BANTER.get(id,"去渡口问问吧。"),[["记下这句话",close],["看看手账",journal]])

func ending() -> void:
	call("milestone","D1")
