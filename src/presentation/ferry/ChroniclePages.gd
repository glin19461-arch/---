extends "res://src/presentation/ferry/Reconstruction.gd"

func hotkey(code: int) -> bool:
	if page!="intro" and code == KEY_R:
		lead()
		return true
	return super.hotkey(code)

## R 指到尚未调查的地点，不替玩家提交证据。
func lead() -> void:
	var data: Dictionary = book.snapshot()
	var task := Q.objective(data)
	if task == "initial":
		if not book.has("read"): notice()
		elif not book.has("E02"): stage.go("box")
		elif not book.has("paired"): compare()
		elif not book.has("E03"): stage.go("dock")
		else: deduce()
	elif task=="time": period_prompt()
	elif task in Q.NEED: rebuild(task)
	elif task=="E09" and book.has("public") and book.phase()<4: period_prompt()
	elif task=="post":
		if not book.has("revisited"): stage.go("noodle")
		else: credits()
	elif task=="publish": stage.go("dock")
	else: stage.go(Q.WHERE[task])

func site(key: String) -> void:
	match key:
		"school":
			if _act("archive"):
				stage.arrive(book.position())
				_school()
		"files":
			if book.has("E04"): found("E04")
			else: document("receipt")
		"teacher": _school()
		"watch": _tea()
		"workshop":
			if book.has("E10"): found("E10")
			else:
				talk("res_01","王大爷","我说句难听的，面上涂了新漆，里头不一定是好的。看断口那圈黑，汛前我就报了。你拿烙痕对一对。",[
					["把残件放回事故简图",document.bind("post","")],["查别处",close]])
		"box":
			if book.has("paired") and not book.has("E07"): document("seal")
			elif book.has("E07"): found("E07")
			else: box_page()
		"clinic": _clinic()
		"plaza": _square()
		"notice":
			if book.phase()==6: _exhibition()
			elif book.has("D4"): _release_gate()
			elif book.has("D2") and book.phase()>=3: _recall()
			elif book.has("D1"): findings()
			else: notice()
		"lan":
			if book.phase()==6: _exhibition()
			elif book.has("D4"): _release_gate()
			elif book.has("D2") and book.phase()>=3: _recall()
			elif book.has("D1"):
				talk("res_07",LAN,"你问他为什么出船？他不会无缘无故撂下饭碗。夜里去茶馆，老陈知道那一声哨是哪儿吹的。",[
					["查下一条线索",lead],["查看渡规",journal.bind("E03","")],["在渡口走走",close]])
			else: talk_lan()

func _school() -> void:
	if book.has("E12"):
		talk("res_04","老周","当年我以为，删掉一个名字就能少伤一个人。早知道会传成这样，我该把那行字留着，只遮去姓名。",[
			["看三份记录",found.bind("E12")],["再看首航回执",found.bind("E04")],["回到档案室",close]])
	elif book.has("D3") and book.phase()>=4:
		talk("res_04","老周","你找到了获救的人？……当年方棠只求我隐去他的名字。我誊写时，连旁边那几个字也一并划去了。",[
			["去桌边比对三份记录",_approach.bind("teacher","original")],["我想再查查",close]])
	elif not book.has("E04"):
		talk("res_04","老周","那晚东岸安置站的两摞回执都在窗边。要查那一趟坐了几个人，你得把两摞接起来。",[
			["到窗边查回执",_approach.bind("files","receipt")],["我自己找",close]])
	else:
		talk("res_04","老周","接收的姓名和人数，都能在册子上查到。你问的是首航，还是整整一个晚上？",[
			["查看首航回执",found.bind("E04")],["追查下一步",lead],["在屋内走走",close]])

func _approach(key: String,id: String) -> void:
	if book.near(key): document(id)
	else:
		close()
		stage.interact(key)
		if id=="original" and stage.destination=="use:teacher":
			stage.destination = "original"

func _tea() -> void:
	if book.has("E06"):
		found("E06")
		return
	if book.phase()<2:
		if book.has("D1"):
			talk("res_06","老陈","天黑以后你再来。我去取巡更簿。你要查的是哪阵梆声，可得记准。",[
				["确认下个时段",period_prompt],["先去查别处",close]])
		else: neighbour("res_06","老陈")
		return
	show_page("tea",false)
	_view_background("ferry_tea","老街茶馆　 /　 老陈","那天夜里，我听见三种声音。")
	I.text(self,"“我敲梆子接他回来，没多久，下游又有急哨。\n我跑去找人，没赶上第二个签字。\n\n你要问船上的脸，我没看清。要问船回没回来，我手里这本子能作证。”",Rect2(111,257,575,229),20,I.PALE)
	book.remember("老陈","先敲梆子接他回来，接着下游响了急哨。我去找人，没赶上第二个签字。")
	stage.checkpoint()
	_story_buttons("翻开夜巡记录",_watch_open,"暂时离开",close)

func _watch_open() -> void:
	document("watch")
	_beat()

func _clinic() -> void:
	if book.has("E08"):
		found("E08")
	elif not book.has("D2") or book.phase()<3:
		journal("E07","卫生所会在第二天清晨，凭当晚的调船底联调出救护摘页。")
	else:
		show_page("clinic")
		frame("镇卫生所　·　查阅申请","仅核对公开的救护摘页")
		I.text(self,"值班员推过来一张表。",Rect2(165,201,900,62),27,I.IVORY,false,true)
		I.text(self,"伤者姓名不能随便给人看。请出示能核对调船日期、目的地和经手人的原始凭据。",Rect2(165,271,905,101),21,I.PALE)
		btn("Seal","出示十三号调船底联",159,440,459,document.bind("aid",""),true)
		btn("Receipt","出示首航安置回执",643,440,459,journal.bind("E04","回执只列了首航乘客，无法用来核对救援。"))
		btn("Leave","暂时离开",159,535,290,close)

func _square() -> void:
	if book.phase()==6:
		var published: bool = book.snapshot().ending=="voice"
		talk("res_03","小林","我在这儿贴了张征集帖，想把没来得及写进纪要的事，一件一件录下来。" if published else "谢谢你把选择留给我。下次去点灯，我想自己走到渡口去。",[
			["回渡口",stage.go.bind("dock")],["继续散步",close]])
	elif not book.has("E08"):
		show_page("directory_locked")
		frame("青云广场　·　公告栏","一页旧商户名录")
		I.text(self,"这里还留着当年在旧泵房搬运的商户名单。\n先找一件能和名录对照的实物记录。",Rect2(177,246,893,167),23,I.PALE,true)
		btn("Next","追查当前疑点",204,478,415,lead,true)
		btn("Close","离开公告栏",651,478,415,close)
	elif not book.has("directory"):
		document("directory")
	elif not book.has("public") and not book.has("private"):
		var extra := "阿岚托你问，担架放下时，许川的手扶在哪儿。" if book.has("E11") else "小林看见你拿出的铜牌记录，压低了声音。"
		talk("res_03","小林",extra+"\n“我认得这块牌子。可这么多人都听着，你非得在这儿问？”",[
			["走到树下，私下问他",_private],["当众问他是不是害了许川",_public],["先去查别处",close]])
	elif book.has("public") and not book.has("letter"):
		if book.phase()<4:
			talk("res_05","阿May","他先走了。他说午后托我送一封信，就在这个栏杆边上。你不必到处找他。",[
				["等到午后",period_prompt],["先去查别处",close]])
		else:
			talk("res_05","阿May","你们在广场上说的话我听见了。他写了署名的自述，托我交给你一个人看。",[
				["接过封缄的信",_letter_from_lin],["暂时离开",close]])
	elif book.has("public") and not book.has("amends"):
		talk("res_03","小林","当时我怕得连哨子都吹不响。信我写了。可你在大伙面前说的那些话呢？",[
			["向大家澄清，再私下向他道歉",_apologize],["先保留匿名",close]])
	elif book.has("D4"):
		_permission()
	else:
		talk("res_03","小林","我说的这些，可以帮你查清当晚的经过。展牌上准备怎么写？有稿子了，先拿给我看吧。",[
			["回看自述",found.bind("E09")],["继续查下去",lead],["暂时离开",close]])

func _private() -> void:
	if not _act("private"): return
	book.record("res_03","我们去树下说，姓名只用来核查。",true,"私谈")
	book.record("res_03",FILES.E09[2],false,"私谈")
	stage.checkpoint()
	found("E09")

func _public() -> void:
	if not _act("public"): return
	stage.sync_people()
	book.record("res_03","林家的铜牌是你的？当年是你害了许川吗？",true,"广场公开")
	talk("res_03","小林","“我不在这儿说。”\n他把名录放下，转身挤出了围观的人群。阿May 在栏杆旁等你。",[
		["去问阿May",_square],["离开人群",close]])

func _letter_from_lin() -> void:
	if not _act("letter"): return
	stage.sync_people()
	book.remember("小林 · 私信",FILES.E09[2])
	stage.checkpoint()
	found("E09")

func _apologize() -> void:
	if not _act("amends"): return
	book.record("res_03","我当时没有证据就当众指责你，已经向大家澄清。对不起。",true,"澄清")
	talk("res_03","小林","“我不想再被别人替我下结论。把稿子拿来，我自己看一遍。”",[
		["请他核稿" if book.has("D4") else "继续调查",_permission if book.has("D4") else lead],["以后再说",close]])

func _recall() -> void:
	if book.has("E11"):
		found("E11")
		return
	talk("res_07",LAN,"六年了，我还是听不得绳子勒紧的响声。你想站在我当时的位置看看，还是听我那年留下的口述？",[
		["跟她走一遍跳板",document.bind("witnessed","")],["不打扰她，听授权口述",_listen],["我再想想",close]])

func _listen() -> void:
	if not _act("playback"): return
	book.remember("阿岚 · 口述",FILES.E11[2])
	stage.checkpoint()
	found("E11")

func _permission() -> void:
	if book.has("declined") or book.has("consent"):
		talk("res_03","小林","揭幕时我愿意自己讲。" if book.has("consent") else "我们说好了，名字就别放上去了。",[
			["照我们商量的办",lead],["在附近走走",close]])
		return
	if not book.has("draft"):
		talk("res_03","小林","我能先看看你打算挂出的那一段吗？",[
			["给他看未署名的完整更正稿",_show_draft],["先保留匿名",close]])
		return
	_show_draft()

func _show_draft() -> void:
	if not _act("draft"): return
	show_page("permission")
	frame("树下　·　与小林校稿","私人谈话　 /　 看过草稿并不等于授权")
	I.slab(self,Rect2(158,199,960,176),I.PAPER)
	I.text(self,_copy("lamp"),Rect2(189,212,894,141),21,I.DEEP)
	I.text(self,"小林看了很久。“我有点怕。可要是能让我自己来讲……”",Rect2(162,391,936,73),20,I.IVORY)
	btn("Consent","问他是否愿意署名、亲口讲述",160,494,459,_permission_reply.bind(true),true)
	btn("Decline","只请他签名，不安排本人发言",651,494,459,_permission_reply.bind(false))
	btn("Later","先不问",160,559,300,close)

func _permission_reply(allow: bool) -> void:
	if not _act("consent" if allow else "declined"): return
	talk("res_03","小林","我同意在展牌上写我的名字。揭幕时我自己来，告诉他们许川叔救了谁。" if allow else "只留名字，别人又要替我编故事。那就请你别署名了。",[
		["尊重他的决定",lead],["先在附近走走",close]])

func _copy(mode: String) -> String:
	if mode=="hold": return "旧展稿已撤下。原件交当事双方复核，暂不刊出。"
	return "当晚首航送达十二名乘客。第十三号票用于随后的一次救援，调船凭证缺一人会签。"+("小林" if mode=="voice" else "获救者")+"上岸后，西岸乙三桩折断，船工许川落水遇难。谨记他最后一趟船救回的人。"

func _release_gate() -> void:
	if book.phase()<5:
		period_prompt()
		return
	if not book.near("notice"):
		stage.go("dock")
		return
	show_page("release")
	frame("渡口　·　揭幕前","核对事实　 /　 选择对外发布的范围")
	I.text(self,"名字要不要印上去？",Rect2(162,193,932,64),30,I.IVORY,false,true)
	var permission := "尚未获授权。可以去广场，请当事人过目更正稿。"
	if book.has("declined"): permission = "小林拒绝署名。他希望你只公布事实。"
	if book.has("consent"): permission = "小林已同意署名，并愿意亲口讲述。"
	I.text(self,permission,Rect2(163,254,939,65),20,I.GOLD)
	btn("Anonymous","更正展牌 · 不公开获救者姓名",166,341,457,_preview.bind("lamp"))
	var named := btn("Named","共同署名并由本人讲述",652,341,457,_preview.bind("voice"))
	named.disabled = not book.has("consent")
	if named.disabled: named.modulate.a = 0.45
	btn("Hold","撤下校样 · 暂缓揭幕",166,411,457,_preview.bind("hold"))
	btn("Visit","回广场找小林",652,411,457,stage.go.bind("plaza"))
	I.text(self,"选择后仍可预览。确认时会另存一份揭幕前的案卷。",Rect2(164,501,940,67),17,I.MUTE)
	btn("Leave","再查一查",166,576,258,close)

func _preview(mode: String) -> void:
	show_page("preview")
	frame("最后一次校样",Q.FINALS[mode]+"　 /　 尚未发布")
	I.slab(self,Rect2(161,194,944,273),I.PAPER)
	I.text(self,"青溪旧渡记",Rect2(195,217,874,51),29,I.RED,true,true)
	I.line(self,217,280,828,I.TEA)
	I.text(self,_copy(mode),Rect2(213,303,844,123),22,I.DEEP)
	I.text(self,call("last_notice"),Rect2(166,466,946,61),17,I.GOLD,true)
	btn("Back","退回重选",169,538,425,_release_gate)
	btn("Publish","确认封存" if mode=="hold" else "确认发表",654,538,436,_publish.bind(mode),true)

func _publish(mode: String) -> void:
	if not book.publish(mode):
		close()
		stage.message(book.error if book.error!="" else "缺少发布条件，请重新核对。")
		return
	stage.apply_period()
	final_scene()

func final_scene() -> void:
	var mode: String = book.snapshot().ending
	if mode not in D.ENDINGS: return
	var record: Array = D.ENDINGS[mode]
	show_page("finale",false)
	_view_background("ferry_lamps","青溪渡口　 /　 结局",record[0])
	I.text(self,record[1],Rect2(109,267,562,120),21,I.PALE)
	I.text(self,record[2],Rect2(109,392,570,111),23,I.GOLD,false,true)
	I.sound(stage,"bell")
	_story_buttons("次晨 · 回访渡口",_exhibition,"查看制作名单",credits)

func _exhibition() -> void:
	var mode: String = book.snapshot().ending
	show_page("exhibition")
	frame("次晨　·　青溪渡口",D.ENDINGS[mode][0])
	I.slab(self,Rect2(161,192,953,219),I.PAPER)
	I.text(self,"青溪旧渡记" if mode!="hold" else "暂缓展出",Rect2(190,204,894,58),28,I.RED,true,true)
	I.text(self,_copy(mode),Rect2(208,266,842,125),21,I.DEEP)
	I.text(self,D.ENDINGS[mode][3],Rect2(165,433,927,60),20,I.GOLD)
	btn("Noodle","回面馆给母亲写信",165,535,301,stage.go.bind("noodle"),true)
	btn("Town","街坊后日谈",489,535,301,call.bind("afterwords"))
	btn("Credits","制作名单",814,535,301,credits)

func postcard() -> void:
	if not _act("revisited"): return
	book.remember(MAN,"他没来得及吃第一口。让我给他盖着，说回来吃。")
	stage.checkpoint()
	show_page("postcard",false)
	_view_background("ferry_noodle","次晨　 /　 回信","“他没来得及吃第一口。”")
	var preface := "" if book.has("E05") else "小满翻开送餐簿，指了指那行“半碗”。\n"
	I.text(self,preface+"我在明信片上写下“他没吃完”。小满摇摇头，把那行字划掉了。\n\n“他让我给他盖着，说回来吃。”\n\n窗外，渡船的铃铛又响了。",Rect2(112,250,571,254),21,I.PALE)
	_story_buttons("替他把碗盖上",_reply.bind(true),"陪小满吃完这碗面",_reply.bind(false))

func _reply(covered: bool) -> void:
	var words := "娘，碗已经替他盖好了。等你回来，我和你一起去渡口。" if covered else "娘，面还热着。我陪小满吃完了。下回咱们一起吃。"
	book.remember("寄给母亲",words)
	talk("res_10",MAN,words+"\n\n小满把邮票贴得端端正正。",[
		["看制作名单",credits],["在镇上再走一会儿",close]])

func credits() -> void:
	if not _act("credits"): return
	show_page("credits",false)
	_view_background("ferry_window","全 剧 终　 /　 "+Q.FINALS[book.snapshot().ending],"青云镇 · 第十三张船票")
	I.text(self,"原作与世界设定　　青云镇项目组\n故事设计与开发　　项目组与 Codex\n场景插画　　　　　生成式美术与项目原素材\n引擎　　　　　　　Godot 4.7.2\n\n谢谢你，"+str(book.snapshot().name)+"。谢谢你回来听完这个故事。",Rect2(113,266,569,221),19,I.PALE)
	_story_buttons("保存并回到首页",_title,"继续回访",close)
	I.text(self,"首页「继续调查」里的揭幕前存档可以重选。",Rect2(110,488,571,44),16,I.GOLD)
