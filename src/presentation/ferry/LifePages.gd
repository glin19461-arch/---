extends "res://src/presentation/ferry/SidePages.gd"
const Chat = preload("res://src/agents/FerryChat.gd")
const GOODS := {"res_02":"S01","res_08":"S04","res_09":"S05","res_05":"S06"}
var chat := Chat.new()
var speaking := ""
var editor: LineEdit

func show_page(id: String,opaque := true) -> void:
	chat.cancel()
	super.show_page(id,opaque)

func close() -> void:
	chat.cancel()
	super.close()

func hotkey(code: int) -> bool:
	if page=="chat":
		if code==KEY_ESCAPE:
			social(speaking)
			return true
		return false
	if code==KEY_V and page!="intro":
		if page=="locals": close()
		else: locals()
		return true
	return super.hotkey(code)

func neighbour(id: String,_who: String) -> void:
	social(id)

func social(id: String,line := "",scope := "当面") -> void:
	if not book.nearby(id):
		stage.visit(id)
		return
	var d: Dictionary=book.snapshot()
	if not book.local("meet",id): return
	speaking=id
	var text := line
	if text=="":
		text=N.greeting(d,id)
		var news := L.heard(d,id)
		if news!="" and book.phase()<6: scope="广场亲闻" if news=="heard" else ("澄清" if news=="cleared" else "转述 · 阿May")
		elif book.phase()==6: scope="次晨回访"
	book.record(id,text,false,scope)
	stage.checkpoint()
	show_page("social",false)
	I.slab(self,Rect2(0,0,1280,720),Color("071d2345"))
	I.slab(self,Rect2(87,285,1106,398),I.DEEP,I.EDGE)
	I.line(self,110,293,1064,I.GOLD,2)
	I.art(self,"characters/"+id+"_idle",Rect2(117,322,163,159))
	I.text(self,L.PEOPLE[id]+"　·　"+N.LINES[id][0],Rect2(303,313,510,44),24,I.GOLD,false,true)
	I.text(self,_period_name() if scope=="次晨回访" else scope+"　/　"+_period_name(),Rect2(716,314,371,37),16,I.MUTE,true)
	I.text(self,text,Rect2(302,366,814,119),21,I.IVORY)
	I.button(self,"Exit","×",Rect2(1124,308,44,43),close,false,21)
	btn("Question",N.followup(d,id)[0],121,488,441,_ask.bind(id),true,47,17)
	btn("Present","递出物件",577,488,226,_show_list.bind(id))
	btn("Talk","自由闲聊",819,488,335,_chat_page.bind(id))
	btn("Records","查看原话",121,546,220,quotes.bind(id))
	btn("Walk","街坊与约定",355,546,207,locals)
	var job: String=L.HOSTS.find_key(id) if id in L.HOSTS.values() else ""
	if job!="" and not _done(job) and book.phase()<6:
		var label: String=L.TITLES[job]+"　·　"+STATE[_status(job)]
		btn("Story",label,577,546,577,_track_job.bind(job),true)
	elif id=="res_05" and book.has("public") and not book.has("letter"):
		btn("Letter","到广场取小林的回信",577,546,577,stage.go.bind("plaza"),true)
	else:
		var leads := {"res_01":"workshop","res_10":"noodle","res_03":"plaza","res_04":"school","res_07":"dock","res_06":"watch"}
		if id in leads:
			btn("Site","去"+stage.STOPS[leads[id]]+"调查",577,546,577,stage.go.bind(leads[id]))
		else: btn("Return","重读街坊手记",577,546,577,story.bind(job if job!="" else "lamp"))
	if id in GOODS and book.phase()<6 and not (id=="res_05" and book.has("public") and not book.has("letter")):
		var item: String=GOODS[id]
		if item=="S06" and not book.has("S05"):
			btn("Offer","去查六年灯册",121,605,322,_find.bind("S05"))
		else:
			btn("Offer",("重读" if book.has(item) else "取出")+str(EXTRA[item][0]),121,605,322,_collect.bind(item))
	elif id=="res_07" and book.phase()<6:
		btn("Meal","查值房的留餐签",121,605,322,_find.bind("S02"))
	if id in ["res_01","res_02","res_05","res_08","res_09"] and book.phase()<5 and id not in d.life.invited:
		btn("Invite","邀到渡口见面",459,605,344,_invite.bind(id))
	btn("Leave","先走了",819,605,335,close)

func _ask(id: String) -> void:
	var pair := N.followup(book.snapshot(),id)
	book.record(id,pair[0],true,"追问")
	social(id,pair[1],"追问")

func _invite(id: String) -> void:
	if not book.local("invite",id): return
	book.record(id,"揭幕前，到渡口来见一面吧。",true)
	var extra := "揭幕前我在渡口等你。"
	if not L.can_attend(book.snapshot(),id): extra="要是这里的事办完了，我就去渡口。没办完，来老地方找我就行。"
	social(id,extra,"约定")

func _show_list(id: String,offset := 0) -> void:
	show_page("offer")
	frame("给"+L.PEOPLE[id]+"看什么？","只列出手中可给本人看的材料")
	var d: Dictionary=book.snapshot()
	var choices := []
	for item in d.proof+d.life.items:
		if L.visible_item(d,id,item): choices.append(item)
	if choices.is_empty(): I.text(self,"没有适合出示的原件。私信与伤者资料不能随意转交。",Rect2(190,282,896,85),21,I.IVORY,true)
	for i in mini(6,choices.size()-offset):
		var item: String=choices[i+offset]
		var label: String=FILES[item][0] if item in FILES else EXTRA[item][0]
		if book.showed(id,item): label+="　·　已看过"
		btn(item,item+"　"+label,161+(i%2)*489,214+(i/2)*96,451,_offer.bind(id,item),false,72)
	btn("Back","回到谈话",161,561,281,social.bind(id))
	if offset>0: btn("Prev","上一页",682,561,192,_show_list.bind(id,offset-6))
	if offset+6<choices.size(): btn("Next","下一页",898,561,192,_show_list.bind(id,offset+6))

func _offer(id: String,item: String) -> void:
	var again: bool=book.showed(id,item)
	if not book.local("show",id,item): return
	var title: String=FILES[item][0] if item in FILES else EXTRA[item][0]
	book.record(id,"递过去 · "+title,true,"出示")
	social(id,N.reaction(id,item,again),"私下核实" if item in ["E08","E09","S05","S06"] else "出示")

func _chat_page(id: String,prefill := "") -> void:
	speaking=id
	show_page("chat")
	frame("和"+L.PEOPLE[id]+"闲聊","按 Enter 发送　/　Esc 返回")
	I.art(self,"characters/"+id+"_idle",Rect2(160,196,111,123))
	I.text(self,"想聊点什么？案情请用追问或出示原件核实。",Rect2(304,198,772,70),22,I.IVORY)
	I.text(self,"闲聊不会增加证词、解锁线索或改变授权。",Rect2(305,271,782,44),17,I.MUTE)
	editor=LineEdit.new()
	editor.max_length=80
	editor.placeholder_text="比如，雨停了没？"
	editor.text=prefill
	editor.add_theme_font_size_override("font_size",21)
	I.place(self,editor,Rect2(166,342,734,62))
	editor.mouse_filter=Control.MOUSE_FILTER_STOP
	editor.text_submitted.connect(_send.bind(id))
	I.button(self,"Send","发送",Rect2(919,342,183,62),_send_field.bind(id),true,20)
	var active := "联机已开" if chat.enabled else "仅本地"
	var gate = get_node_or_null("/root/LLMGateway")
	var service := "离线"
	if gate!=null and gate.get_provider_object()!=null and gate.get_provider_object().is_available():
		service=gate.get_active_provider()
	I.text(self,"本次调查已发送 %d / %d 次　·　%s　·　%s" % [chat.used,chat.limit,active,service],Rect2(167,416,932,48),18,I.GOLD)
	I.text(self,"开启后，普通闲聊会把本次输入、人物设定和时段发给已配置的服务商，可能计费。\n无密钥、超时或达到上限时使用本地回答。请勿输入个人信息。",Rect2(167,466,938,79),16,I.PALE)
	I.button(self,"Toggle","关闭联机" if chat.enabled else "开启联机闲聊",Rect2(166,561,292,52),_network.bind(id))
	I.button(self,"Cap","次数上限　"+str(chat.limit),Rect2(478,561,283,52),_cycle.bind(id))
	I.button(self,"Back","返回谈话",Rect2(781,561,321,52),social.bind(id))
	editor.grab_focus()
	editor.caret_column=editor.text.length()

func _network(id: String) -> void:
	chat.enabled=not chat.enabled
	_chat_page(id,editor.text)

func _cycle(id: String) -> void:
	chat.limit={1:3,3:5,5:10,10:1}[chat.limit]
	_chat_page(id,editor.text)

func _send_field(id: String) -> void:
	_send(editor.text,id)

func _send(text: String,id: String) -> void:
	text=text.strip_edges()
	if page!="chat" or text=="" or not book.nearby(id): return
	show_page("reply")
	var reply := Chat.local_reply(id,text)
	var pair := N.followup(book.snapshot(),id)
	if text.trim_suffix("？").trim_suffix("?")==str(pair[0]).trim_suffix("？"):
		book.record(id,pair[0],true,"追问")
		social(id,pair[1],"追问")
		return
	book.record(id,text,true,"闲聊")
	var gateway=get_node_or_null("/root/LLMGateway")
	var turn := chat.start(gateway,id,text,_period_name())
	var origin := "本地闲聊"
	if turn>0:
		frame("等"+L.PEOPLE[id]+"回话","本次调查已发出 %d 次" % chat.used)
		I.text(self,"你可以随时离开。迟到的回话不会打断下一段交谈。",Rect2(195,272,881,120),21,I.IVORY,true)
		btn("Leave","离开",229,493,388,close)
		btn("Disable","关闭联机并返回",649,493,388,_stop_network.bind(id))
		var until := Time.get_ticks_msec()+6500
		while Time.get_ticks_msec()<until:
			await get_tree().process_frame
			if not is_inside_tree() or not chat.active(id,turn): return
			var result: Dictionary=gateway.get_last_result(chat.pending)
			if result.is_empty(): continue
			var line := chat.finish(id,turn,result)
			if line!="":
				reply=line
				origin="联机闲聊"
			break
	social(id,reply,origin)

func _stop_network(id: String) -> void:
	chat.enabled=false
	social(id)

func pending_words() -> String:
	var reminders := PackedStringArray()
	for key in ORDER:
		if _status(key) in ["yes","waiting","later"]: reminders.append(L.TITLES[key])
	if (book.has("later") or book.has("together")) and not book.has("soup") and not book.has("E05"): reminders.append("小满留的面")
	if reminders.is_empty(): return ""
	return "还惦记着　·　"+"、".join(reminders)+"。打开街坊页查看约定。"

func last_notice() -> String:
	var pending := pending_words()
	if pending!="": return "确认后未办完的街坊故事将结束。"+pending
	return "确认后进入次晨。揭幕前的进度会单独保留。"

func afterwords() -> void:
	if book.phase()!=6: return
	show_page("afterwords")
	frame("河雾散后","次晨　 /　 点名字回访本人")
	var hosts := ["res_02","res_08","res_09"]
	if _status("lamp")=="quiet": hosts[2]="res_07"
	for i in 3:
		var key: String=ORDER[i]
		var id: String=hosts[i]
		var y := 192+i*116
		I.slab(self,Rect2(153,y,959,104),I.PAPER)
		Keepsake.sketch(self,key,Vector2(211,y+51),0.9)
		I.text(self,N.afterword(book.snapshot(),id),Rect2(272,y+6,613,91),18,I.DEEP)
		btn(id,L.PEOPLE[id],911,y+27,179,stage.visit.bind(id))
	btn("All","回访其余街坊",154,563,304,locals,true)
	btn("Town","在镇上走走",479,563,303,close)
	btn("Credits","制作名单",803,563,305,credits)

func _advance() -> void:
	if not _act("advance"): return
	stage.apply_period()
	I.sound(stage,"bell")
	var text := ""
	if book.phase()==4 and book.has("public") and not book.has("amends"):
		text="阿May 把广场上的争执告诉了李婶。她只听见你的指责，没听见小林承认。回信在广场等你。"
	elif _status("lamp")=="waiting" and book.phase()==_life().lamp_date:
		text="咖啡馆门前的帘子拉上了。核实伤者自述后，去土地庙外赴约。"
	elif book.phase()==5:
		var at_pier := PackedStringArray()
		for id in _life().invited:
			if book.person(id).x>4700: at_pier.append(L.PEOPLE[id])
		if not at_pier.is_empty(): text="、".join(at_pier)+"已经应约到了渡口。"
	if text.is_empty():
		lead()
		return
	show_page("village_note")
	frame("镇上传来的话",_period_name())
	I.text(self,text,Rect2(184,236,881,182),25,I.IVORY,true,true)
	btn("Next","继续调查",188,496,429,lead,true)
	btn("Local","查街坊与约定",653,496,429,locals)
