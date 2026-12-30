## 第二至四幕。运行方式见 README.md。
## 通过公开案卷动作布置场景，写坏存档和第一幕冻结样本只在本次 user:// 子目录中进行。
extends SceneTree

const Ferry = preload("res://src/world/FerryCase.gd")
const Inquiry = preload("res://src/world/FerryInquiry.gd")
const EXPECTED := 40
# 据设计稿 §8 独立列出先后关系，不从待测实现的答案表读取。
const ORDERS := {
	"D2": ["east", "empty", "rescue"],
	"D3": ["lin", "post", "chuan"],
	"D4": ["total", "removed", "unsigned"]
}
const NEEDS := {
	"D2": ["D1", "E04", "E06", "E07"],
	"D3": ["D2", "E08", "E09", "E10", "E11"],
	"D4": ["D3", "E12"]
}
var _root_dir := ""
var _dir := ""
var _sequence := 0
var _passed := 0
var _failed := 0


func _initialize() -> void:
	var live := root.get_node_or_null("GameState")
	if live != null:
		live.set("event_log_enabled", false)
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _check(id: String, ok: bool, message: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
	print(("PASS " if ok else "FAIL ") + id + " " + message)


func _run() -> void:
	_root_dir = "user://verify_inquiry_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	if DirAccess.dir_exists_absolute(_root_dir) or DirAccess.make_dir_absolute(_root_dir) != OK:
		printerr("不能创建独立验收目录")
		quit(1)
		return
	_stages()
	for code in ORDERS:
		_puzzle(code)
	_permission()
	_endings()
	_forged()
	var clean := _cleanup()
	var complete := _passed + _failed == EXPECTED
	if not clean or not complete:
		printerr("验收未完整结束，目录清理=%s，预期判据数=%s" % [clean, EXPECTED])
	print("第二至四幕：通过 %d / 失败 %d" % [_passed, _failed])
	quit(0 if _failed == 0 and complete and clean else 1)


func _cleanup() -> bool:
	for i in range(1, _sequence + 1):
		var path := _root_dir.path_join(str(i))
		if not DirAccess.dir_exists_absolute(path):
			continue
		var dir := DirAccess.open(path)
		if dir == null:
			return false
		for filename in dir.get_files():
			if dir.remove(filename) != OK:
				return false
		if DirAccess.remove_absolute(path) != OK:
			return false
	return DirAccess.remove_absolute(_root_dir) == OK


func _new() -> Ferry:
	_sequence += 1
	_dir = _root_dir.path_join(str(_sequence))
	var b := Ferry.new(_dir)
	b.begin("player_f", "知秋")
	b.act("open")
	b.act("read")
	return b


func _fixture(data: Dictionary) -> bool:
	if DirAccess.make_dir_recursive_absolute(_dir) != OK:
		return false
	var file := FileAccess.open(_dir.path_join("three.json"), FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(JSON.stringify(data))
	file.close()
	return true


func _take(b: Ferry, spot: String, act: String) -> bool:
	b.move_to(b.where(spot))
	return b.act(act)


func _first(b: Ferry) -> void:
	_take(b, "notice", "public_rules")
	_take(b, "box", "sample")
	b.act("turn")
	b.act("compare")
	b.act("dispatch")


func _solve(b: Ferry, code: String) -> bool:
	for token in ORDERS[code]:
		if not b.reconstruct(code, token):
			return false
	return b.has(code) and b.snapshot().layout[code] == ORDERS[code]


func _second(b: Ferry, skip: String = "") -> void:
	_take(b, "school", "archive")
	if skip != "E04":
		_take(b, "files", "receipt")
	b.act("exit")
	_take(b, "box", "seal")
	b.act("advance")
	b.act("advance")
	_take(b, "watch", "watch")


func _patient(b: Ferry) -> void:
	_solve(b, "D2")
	b.act("advance")
	_take(b, "clinic", "aid")
	_take(b, "plaza", "directory")


func _third(b: Ferry, skip: String = "") -> void:
	if skip != "E10" and not b.has("E10"):
		_take(b, "workshop", "post")
	_take(b, "lan", "witnessed")


func _fourth(b: Ferry, skip: String = "") -> void:
	_solve(b, "D3")
	if b.phase() == 3:
		b.act("advance")
	_take(b, "school", "archive")
	if skip != "E12":
		_take(b, "teacher", "original")
	b.act("exit")


func _ready_row(code: String, skip: String = "") -> Ferry:
	var b := _new()
	_first(b)
	_second(b, skip)
	if code != "D2":
		_patient(b)
		b.act("private")
		_third(b, skip)
	if code == "D4":
		_fourth(b, skip)
	return b


func _final() -> Ferry:
	var b := _ready_row("D4")
	_solve(b, "D4")
	b.act("advance")
	b.move_to(b.where("notice"))
	return b


func _stages() -> void:
	var b := _new()
	# 第一幕发布时的真实字段形状，旧版本没有 phase/layout/ending。
	var legacy := {"version":1, "avatar":"player_m", "name":"旧友", "scene":"town",
			"x":1168, "y":2250, "proof":["E01","E03","E02"],
			"marks":["opened","read","turned","paired","D1"], "log":[],
			"visited":["dock","box"], "track":"school", "seconds":71.5, "hint":0}
	var written := _fixture(legacy)
	_check("Q01", written and b.restore("three") and b.has("D1") and b.phase() == 0
			and b.snapshot().layout == {"D2":[], "D3":[], "D4":[]} and b.snapshot().ending == ""
			and b.snapshot().name == "旧友" and b.snapshot().seconds == 71.5 and b.act("advance")
			and FileAccess.get_file_as_string(_dir.path_join("three.json")) == JSON.stringify(legacy),
			"旧档在内存补齐时段与推断，不改写旧文件，D1 可继续")
	b = _new()
	var archived := _take(b, "notice", "public_rules") and _take(b, "school", "archive")
	_check("Q02", archived and b.in_archive() and _take(b, "files", "receipt") and not b.act("ask")
			and b.snapshot().proof == ["E01","E03","E04"] and b.save("one") and b.restore("one")
			and b.in_archive() and b.near("files") and b.act("exit") and b.near("school"),
			"档案线在 D1 前可拿回执，存读不串面馆，离开回校门")
	b = _new()
	var stopped := not b.act("advance") and b.phase() == 0
	_first(b)
	var night := b.act("advance") and b.phase() == 1 and b.act("advance") and b.phase() == 2
	var locked := not b.act("advance") and _take(b, "watch", "watch") and b.act("advance")
	_check("Q03", stopped and night and locked and b.phase() == 3 and not b.act("advance"),
			"D1 前不跳时段，夜访须有 E06，次晨没有 D2 不能进午后")
	b = _new()
	_first(b)
	b.act("advance")
	b.act("advance")
	b.move_to(b.where("plaza"))
	var before := b.snapshot()
	_check("Q04", b.phase() == 2 and not b.act("archive") and not b.act("receipt")
			and not b.act("seal") and not b.act("post") and not b.act("watch") and b.snapshot() == before,
			"在广场不能隔空取学校、票箱、木工坊和茶馆的证据")
	b = _new()
	_first(b)
	var early := not _take(b, "watch", "watch")
	_second(b)
	_check("Q05", early and _solve(b, "D2") and b.phase() == 2 and not _take(b, "clinic", "aid")
			and not _take(b, "lan", "witnessed") and b.act("advance") and _take(b, "clinic", "aid"),
			"白天拿不到夜巡簿，D2 也不能提前取得第二日的救护页和复述")
	b = _new()
	var wood := _take(b, "workshop", "post") and b.has("E10") and not b.has("D1")
	_first(b)
	_second(b)
	_patient(b)
	b.act("private")
	_check("Q06", wood and _take(b, "lan", "witnessed") and b.snapshot().proof.count("E10") == 1
			and _solve(b, "D3"), "提前检查乙三余桩，后续直接关联目击证词，不重取 E10")
	b = _ready_row("D2")
	_patient(b)
	b.act("private")
	_take(b, "workshop", "post")
	_check("Q07", _take(b, "notice", "playback") and b.has("playback") and not b.has("witnessed")
			and b.has("E11") and _solve(b, "D3"), "渡口补听授权口述与当面复述均能证实 E11")


func _puzzle(code: String) -> void:
	var order: Array = ORDERS[code]
	var missing: String = {"D2":"E04", "D3":"E10", "D4":"E12"}[code]
	var b := _ready_row(code, missing)
	# 先走生产路径，逐一核对完整的必要证据表，避免早期门槛遮住后续门槛。
	var denied: bool = not b.has(missing) and not b.reconstruct(code, order[0]) and b.snapshot().layout[code].is_empty()
	b = _ready_row(code)
	var all_needed := Inquiry.ready(b.snapshot(), code)
	for key in NEEDS[code]:
		var partial := b.snapshot()
		partial.proof.erase(key)
		partial.marks.erase(key)
		if Inquiry.ready(partial, code):
			all_needed = false
	_check(code + "-1", denied and all_needed, "缺证时不可开排，逐项移除必要条件均上锁")
	var frozen := b.snapshot()
	_check(code + "-2", not b.reconstruct(code, order[1]) and b.snapshot() == frozen
			and b.reconstruct(code, order[0]) and not b.reconstruct(code, order[2])
			and b.snapshot().layout[code] == [order[0]], "乱序不写入，错放保留正确前缀")
	b = _ready_row(code)
	_check(code + "-3", not b.reconstruct(code, "undo") and b.reconstruct(code, order[0])
			and b.reconstruct(code, order[1]) and b.reconstruct(code, "undo")
			and b.snapshot().layout[code] == [order[0]] and not b.has(code), "撤销只拿回最后一张")
	b = _ready_row(code)
	var resumed := Ferry.new(_dir)
	_check(code + "-4", b.reconstruct(code, order[0]) and b.reconstruct(code, order[1])
			and not b.has(code) and b.save("one") and resumed.restore("one")
			and resumed.snapshot().layout[code] == order.slice(0, 2) and not resumed.has(code)
			and resumed.reconstruct(code, order[2]) and resumed.has(code), "半途读档后续排最后一张")
	b = _ready_row(code)
	_check(code + "-5", _solve(b, code) and not b.reconstruct(code, "undo")
			and not b.reconstruct(code, order[0]) and b.snapshot().marks.count(code) == 1,
			"按真实顺序完成，不能重复提交或拆掉已锁定结论")


func _public(late: bool) -> Ferry:
	var b := _ready_row("D2")
	_patient(b)
	if late:
		b.act("advance")
	b.act("public")
	return b


func _permission() -> void:
	var b := _public(false)
	_check("P01", b.has("public") and not b.has("E09") and not b.act("private") and not b.act("letter")
			and not b.act("amends") and b.save("two") and b.restore("two")
			and b.act("advance") and b.phase() == 4 and b.act("letter") and b.has("E09"),
			"公开质疑不能切回私谈，次晨不能立取，读档等到午后收到信")
	b = _public(true)
	_check("P02", b.phase() == 4 and b.has("public") and b.act("letter") and b.has("E09")
			and not b.has("consent"), "午后才质疑可立即补领自述，收到信不等于授权")
	b = _public(false)
	b.act("advance")
	b.act("letter")
	_third(b)
	_fourth(b)
	_solve(b, "D4")
	b.move_to(b.where("plaza"))
	_check("P03", b.has("D4") and not b.act("draft") and b.act("amends")
			and b.act("draft") and b.act("consent") and b.has("consent"), "公开指责后须先澄清才能再征得署名许可")
	b = _final()
	_check("P04", b.has("private") and b.has("E09") and not b.act("consent") and not b.publish("voice")
			and b.phase() == 5 and b.peek("before").is_empty(), "私下确认身份不能署名，不应产生无效揭幕档")
	b = _final()
	var refused := _take(b, "plaza", "draft") and b.act("declined") and not b.act("consent")
	b.move_to(b.where("notice"))
	_check("P05", refused and not b.has("consent") and not b.publish("voice")
			and b.phase() == 5, "拒绝后不能反复询问或署名")


func _endings() -> void:
	for mode in ["lamp", "voice", "hold"]:
		var story := _final()
		if mode == "voice":
			_take(story, "plaza", "draft")
			story.act("consent")
			story.move_to(story.where("notice"))
		var loaded := Ferry.new(_dir)
		_check("R-" + mode, story.publish(mode) and loaded.restore("auto")
				and loaded.phase() == 6 and loaded.snapshot().ending == mode and loaded.has("D4")
				and not loaded.publish(mode) and not loaded.act("advance"), "发布后自动档进入次晨，不能重复揭幕")
	var b := _final()
	b.move_to(b.where("plaza"))
	var remote := not b.publish("hold") and b.peek("before").is_empty()
	b.move_to(b.where("notice"))
	_check("R04", remote and b.has("D4") and b.phase() == 5 and not b.publish("unknown")
			and not b.act("credits") and not b.act("revisited"), "不可远程发布、伪造结局或提前回访")
	b = _final()
	var replay := Ferry.new(_dir)
	_check("R05", b.publish("lamp") and not b.save("before") and b.save("one")
			and replay.restore("before") and replay.phase() == 5 and replay.has("D4")
			and replay.snapshot().ending == "" and replay.publish("hold")
			and replay.peek("one").get("ending") == "lamp", "揭幕前档独立保留，可重选且不覆盖手动结局档")
	b = _final()
	_check("R06", b.publish("lamp") and not b.act("revisited") and _take(b, "noodle", "enter")
			and b.act("revisited") and b.act("credits") and b.save("two") and b.restore("two")
			and b.has("revisited") and b.has("credits") and b.snapshot().ending == "lamp",
			"回访只在次晨面馆触发，读档保留明信片与制作名单")


func _reject(id: String, forged: Dictionary, message: String) -> void:
	var b := _new()
	var prior := b.snapshot()
	_check(id, _fixture(forged) and not b.restore("three") and b.snapshot() == prior
			and not b.error.is_empty(), message)


func _forged() -> void:
	var b := _final()
	var bad := b.snapshot()
	bad.layout.D2 = ["rescue","east","empty"]
	_reject("Z01", bad, "拒绝乱排而声称完成的航次")
	bad = b.snapshot()
	bad.proof.erase("E10")
	_reject("Z02", bad, "拒绝缺少残桩却保有 D3 的存档")
	bad = b.snapshot()
	bad.layout.D4.pop_back()
	_reject("Z03", bad, "拒绝纪要未排完就自称完成 D4")
	bad = b.snapshot()
	bad.phase = 6
	bad.ending = "voice"
	_reject("Z04", bad, "拒绝无授权的署名结局")
	bad = b.snapshot()
	bad.marks.append_array(["draft","consent","declined"])
	_reject("Z05", bad, "拒绝既同意又拒绝署名")
	bad = b.snapshot()
	bad.marks.append("public")
	bad.posted_at = 3
	_reject("Z06", bad, "拒绝互斥的公开质疑和私下自述同时成立")
	bad = b.snapshot()
	bad.phase = 4.5
	_reject("Z07", bad, "拒绝不存在的半个时段")
