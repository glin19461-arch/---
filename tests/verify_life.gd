## 主案以外的调查。复用第二阶段的开局、推进、原档夹具和专属目录清理。
## 正常路线只走公开动作。反向验证见 tools/verify_life_rv.py。
extends "res://tests/verify_inquiry.gd"

const Life = preload("res://src/world/FerryLife.gd")
const COUNT := 37
const PEOPLE := ["res_01","res_02","res_03","res_04","res_05","res_06","res_07","res_08","res_09","res_10"]
const HOST := {"bread":"res_02", "tool":"res_08", "lamp":"res_09"}
const EVIDENCE := {"bread":["S02","S01"], "tool":["S04","S03"], "lamp":["S05","S06"]}
const SOURCE := {"S01":"res_02","S02":"meal","S03":"stamp","S04":"res_08","S05":"res_09","S06":"res_05"}


func _run() -> void:
	_root_dir = "user://verify_life_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	if DirAccess.dir_exists_absolute(_root_dir) or DirAccess.make_dir_absolute(_root_dir) != OK:
		printerr("无法建立独立生活线测试目录")
		quit(1)
		return
	_stories()
	_lamp()
	_neighbors()
	_sharing()
	_records()
	_bad_saves()
	var clean := _cleanup()
	var complete := _passed + _failed == COUNT
	if not clean or not complete:
		printerr("清理目录=%s，预期判据数=%d" % [clean, COUNT])
	print("居民与旁证：通过 %d / 失败 %d" % [_passed, _failed])
	quit(0 if _failed == 0 and clean and complete else 1)


func _collect(b: Ferry, item: String) -> bool:
	b.move_to(b.person(SOURCE[item]))
	return b.local("take", item)


func _arrange(b: Ferry, job: String) -> bool:
	for item in EVIDENCE[job]:
		if not _collect(b, item):
			return false
	b.move_to(b.person(HOST[job]))
	return b.local("promise", job, "yes")


func _stories() -> void:
	var b := _new()
	var expected := ["S04","S02","S05","S01","S03","S06"]
	var gathered := true
	for item in expected:
		if not _collect(b, item) or not b.has(item):
			gathered = false
	_check("L01", gathered and b.snapshot().life.items == expected and b.snapshot().proof == ["E01"]
			and b.snapshot().life.jobs.is_empty() and not b.has("D1"),
			"六份旁证可交叉先取，不冒充主证、不替玩家接事")
	b = _new()
	b.move_to(b.person("res_02"))
	_check("L02", not b.local("take", "S03") and b.local("take", "S01")
			and not b.local("take", "S01") and b.snapshot().life.items == ["S01"],
			"不隔空取件，烤盘单只收一份")
	b = _new()
	_check("L03", not _collect(b, "S06") and _collect(b, "S05") and _collect(b, "S06"),
			"匿名预约只在见到灯册后交付")
	b = _new()
	b.move_to(b.person("res_02"))
	_check("L04", b.local("promise", "bread", "no") and not b.local("promise", "bread", "no")
			and b.local("promise", "bread", "later") and b.local("promise", "bread", "yes")
			and b.snapshot().life.jobs == {"bread":"yes"}, "可拒绝、稍后重约、再应承，重复选择无副作用")
	var wrong := true
	for job in HOST:
		b = _new()
		var accepted := _arrange(b, job)
		var prior := b.snapshot()
		if not accepted or b.local("resolve", job, "unknown") or b.snapshot() != prior:
			wrong = false
	_check("L05", wrong, "三条旁证齐全时答错仍不推进")
	b = _new()
	_collect(b, "S04")
	_collect(b, "S01")
	_check("L06", b.local("promise", "bread", "yes") and not b.local("resolve", "bread", "reserve")
			and b.snapshot().life.jobs.bread == "yes", "不能拿修钳收条代替留餐签")
	b = _new()
	_check("L07", _arrange(b, "bread") and b.local("resolve", "bread", "reserve")
			and not b.local("promise", "bread", "no") and b.snapshot().life.jobs == {"bread":"reserve"},
			"留餐签先于烤盘单亦可结案，之后不能反悔")
	b = _new()
	var other := Ferry.new(_dir)
	_check("L08", _arrange(b, "tool") and b.local("resolve", "tool", "after") and b.save("one")
			and other.restore("one") and other.snapshot().life.jobs == {"tool":"after"}
			and other.snapshot().life.items == ["S04","S03"], "修单先于拓样，核实事后换钳并读回结果")


func _lamp() -> void:
	var b := _new()
	var pending := _arrange(b, "lamp") and b.local("resolve", "lamp", "quiet")
	_first(b)
	b.act("advance")
	b.move_to(b.person("res_09"))
	_check("L09", pending and b.phase() == 1 and not b.has("E09") and not b.local("keep", "lamp")
			and b.snapshot().life.jobs.lamp == "waiting", "已到约定时段，缺 E09 不能替当事人见面")
	b = _ready_row("D3")
	var promise := _arrange(b, "lamp") and b.local("resolve", "lamp", "quiet")
	_check("L10", promise and b.has("E09") and b.snapshot().life.lamp_date == 4
			and not b.local("keep", "lamp") and not b.local("promise", "lamp", "no")
			and b.save("one") and b.restore("one") and b.act("advance") and b.local("keep", "lamp")
			and b.snapshot().life.jobs.lamp == "quiet" and not b.local("keep", "lamp"),
			"私约留档，未到时间不可见面，午后履约一次")
	b = _ready_row("D3")
	_check("L11", _arrange(b, "lamp") and b.local("resolve", "lamp", "crowd")
			and b.snapshot().life.jobs.lamp == "crowd" and not b.local("resolve", "lamp", "quiet")
			and b.act("advance") and not b.local("keep", "lamp") and not b.has("public"),
			"当众打听没有私约，不等于主案公开指责")
	b = _final()
	var met := _arrange(b, "lamp") and b.local("resolve", "lamp", "quiet") and b.local("keep", "lamp")
	b.move_to(b.where("notice"))
	_check("L12", met and b.snapshot().life.lamp_date == 5 and not b.has("consent")
			and not b.publish("voice") and b.peek("before").is_empty() and b.publish("lamp"),
			"揭幕前可立即补约，见面不授予署名权，匿名结案可达")
	b = _final()
	var crowd := _arrange(b, "lamp") and b.local("resolve", "lamp", "crowd")
	var consent := _take(b, "plaza", "draft") and b.act("consent")
	b.move_to(b.where("notice"))
	_check("L13", crowd and consent and b.publish("voice") and b.snapshot().ending == "voice",
			"灯册支线公开打听仍可单独取得主案署名许可")


func _neighbors() -> void:
	var b := _new()
	b.move_to(b.person("res_02"))
	var local_only := not b.local("meet", "res_08")
	for id in PEOPLE:
		b.move_to(b.person(id))
		if not b.nearby(id) or not b.local("meet", id):
			local_only = false
	_check("M01", local_only and b.snapshot().life.met == PEOPLE and Life.PEOPLE.size() == 10,
			"十人可当面拜访，远处不能隔空见面")
	b = _new()
	_check("M02", _take(b, "noodle", "enter") and b.nearby("res_10") and not b.nearby("res_04")
			and b.act("exit") and _take(b, "school", "archive")
			and b.nearby("res_04") and not b.nearby("res_10"), "室内只遇到对应住户")
	b = _public(false)
	var direct := b.person("res_03") == Vector2.ZERO and not b.nearby("res_03")
	for id in PEOPLE:
		if Life.heard(b.snapshot(), id) != ("heard" if id == "res_05" else ""):
			direct = false
	_check("M03", direct, "当众追问后小林离开，同一时段仅阿May亲耳听见")
	var retold := b.act("advance") and b.act("letter") and b.person("res_03") != Vector2.ZERO
	var listeners := ["res_05","res_02","res_10"]
	for id in PEOPLE:
		var expected := "heard" if id == "res_05" else ("retold" if id in listeners else "")
		if Life.heard(b.snapshot(), id) != expected:
			retold = false
	var cleared := b.act("amends")
	for id in PEOPLE:
		if Life.heard(b.snapshot(), id) != ("cleared" if id in listeners else ""):
			cleared = false
	_check("M04", retold and cleared, "跨时段仅李婶和小满听转述，澄清沿原传播范围送达")
	b = _ready_row("D3")
	var private_only := b.has("private") and b.act("advance")
	for id in PEOPLE:
		if Life.heard(b.snapshot(), id) != "":
			private_only = false
	_check("M05", private_only, "私谈跨时段仍不流入街谈")
	b = _public(false)
	var square := b.nearby("res_05") and b.local("meet","res_05")
	var shrine := _collect(b,"S05")
	b.move_to(b.where("plaza"))
	var returned := not b.local("take","S06") and b.act("advance") and b.act("letter") and not b.nearby("res_05")
	_check("M12",square and shrine and returned and _collect(b,"S06"),"阿May在广场递信，不能隔空拿店内的预约条，送完信后回店")


func _sharing() -> void:
	var b := _new()
	b.move_to(b.person("res_02"))
	_check("M06", not b.local("show", "res_02", "E02") and not b.local("show", "res_02", "S01")
			and b.snapshot().life.shown.is_empty() and b.snapshot().life.met.is_empty(),
			"未取得的公开物证不能出示，不留下接触记录")
	b = _new()
	_collect(b, "S01")
	b.move_to(b.person("res_08"))
	_check("M07", b.local("show", "res_08", "S01") and b.local("show", "res_08", "S01")
			and b.showed("res_08", "S01") and not b.showed("res_02", "S01")
			and b.snapshot().life.shown == {"res_08":["S01"]} and b.snapshot().life.met == ["res_08"],
			"重复给同一人看材料，可回看、不重复记入或转给旁人")
	b = _ready_row("D4")
	_collect(b, "S05")
	_collect(b, "S06")
	var limited := true
	var allowed := {"E01":["res_07","res_06","res_04"], "E07":["res_07","res_06","res_04"],
			"E11":["res_07","res_06","res_04"], "E08":["res_03"], "E09":["res_03"],
			"E12":["res_04"], "S05":["res_05","res_09"], "S06":["res_05","res_09"]}
	for id in PEOPLE:
		b.move_to(b.person(id))
		for item in allowed:
			var can: bool = id in allowed[item]
			if b.local("show", id, item) != can or b.showed(id, item) != can:
				limited = false
	_check("M08", limited and not b.has("consent"), "逐人查验八份私证的可见范围，出示不代替授权")
	b = _ready_row("D4")
	var home := b.person("res_01")
	b.move_to(home)
	var invite := b.local("invite", "res_01") and not b.local("invite", "res_01")
	b.move_to(b.person("res_07"))
	var arrived := not b.local("invite", "res_07") and _solve(b, "D4") and b.act("advance")
	b.move_to(b.person("res_02"))
	_check("M09", invite and arrived and b.person("res_01") != home and not b.local("invite", "res_02")
			and b.snapshot().life.invited == ["res_01"], "揭幕前应邀者到场，关键证人不挪位，名单不重复")
	b = _final()
	var ended := b.publish("hold")
	b.move_to(b.person("res_02"))
	_check("M10", ended and b.local("meet", "res_02") and not b.local("take", "S01")
			and not b.local("promise", "bread", "yes"), "次晨仍可面谈，已经结束的支线不重开")
	b = _ready_row("D4")
	home = b.person("res_08")
	b.move_to(home)
	_check("M11", b.local("invite", "res_08") and _solve(b, "D4") and b.act("advance")
			and b.person("res_08") == home and _arrange(b, "tool") and b.local("resolve", "tool", "after")
			and b.person("res_08") != home, "未结案的赵铁匠留在铺里，完成任务后才赴会")


func _records() -> void:
	var b := _new()
	b.record("res_10", "先吃面。")
	b.record("res_10", "先吃面。")
	b.record("res_10", "先吃面。", true)
	b.record("res_10", "先吃面。", true, "私信")
	var rows: Array = b.snapshot().log
	_check("R01", rows.size() == 3 and rows[0].who == "小满" and rows[1].who == "我"
			and rows[1].scope == "当面" and rows[2].scope == "私信", "相邻复读去重，但区分说话人和场合")
	b = _ready_row("D3")
	var legacy := b.snapshot()
	legacy.erase("life")
	legacy.log = [{"who":"小林", "text":"我记得那块跳板。", "seconds":31}]
	_check("R02", _fixture(legacy) and b.restore("three") and b.has("E09") and b.phase() == 3
			and b.snapshot().life == Life.fresh() and b.snapshot().log.size() == 1
			and b.snapshot().log[0].text == "我记得那块跳板。" and b.snapshot().log[0].seconds == 31
			and b.local("pin", "0"), "阶段 B 旧档保留主证、时段和旧原话，新增生活记录为空")
	b = _new()
	b.remember("阿May", "那张预约条还在。")
	b.remember("小林·私信", "我会赴约。")
	var resumed := Ferry.new(_dir)
	_check("R03", not b.local("pin", "-1") and not b.local("pin", "2") and not b.local("pin", "01")
			and b.local("pin", "1")
			and b.save("one") and resumed.restore("one") and resumed.snapshot().life.pins == ["1"]
			and resumed.snapshot().log[1].id == "res_03" and resumed.snapshot().log[1].scope == "私信"
			and resumed.local("pin", "1") and resumed.snapshot().life.pins.is_empty(),
			"拒绝越界置顶，读档保留置顶、原话归属和私信标识，再按可取消")


func _bad_saves() -> void:
	var b := _new()
	var data := b.snapshot()
	data.life.items = ["S01","S01"]
	_reject("Z01", data, "拒绝重复旁证")
	data = b.snapshot()
	data.life.items = ["S06"]
	_reject("Z02", data, "拒绝无灯册却有预约条的存档")
	data = b.snapshot()
	data.life.jobs = {"bread":"reserve"}
	data.life.items = ["S01"]
	_reject("Z03", data, "拒绝未找到留餐签就结案")
	data = b.snapshot()
	data.life.items = ["S05","S06"]
	data.life.jobs = {"lamp":"quiet"}
	data.life.lamp_date = 1
	_reject("Z04", data, "拒绝未到约定日期且缺自述的伪会面")
	data = b.snapshot()
	data.life.met = ["res_02"]
	data.life.shown = {"res_02":["E01"]}
	_reject("Z05", data, "拒绝伪造给李婶看母亲私信的记录")
	data = b.snapshot()
	data.life.pins = ["0"]
	_reject("Z06", data, "拒绝置顶不存在的原话")
	data = b.snapshot()
	data.life.invited = ["res_08"]
	_reject("Z07", data, "拒绝无面谈的邀请名单")
	b.record("res_09", "我来守灯。")
	data = b.snapshot()
	data.log[0].phase = 7
	_reject("Z08", data, "拒绝不存在的对话时段")
	data = b.snapshot()
	data.life.met = ["res_07"]
	data.life.shown = {"res_07":["E01","E01"]}
	_reject("Z09", data, "同一人同一证物只保留一条出示记录")
