## 第一幕案卷验收。脚本入口 --headless --script res://tests/verify_ferry.gd
## 隔离工程和反向验证见 tools/verify_ferry_rv.py。只在测试专属目录写档。
extends SceneTree

const Ferry = preload("res://src/world/FerryCase.gd")
const EXPECTED := 22
var _passed := 0
var _failed := 0
var _folder := ""


func _initialize() -> void:
	# 在 autoload 的 _ready 之前禁用默认事件日志，避免注入新局种子。
	var live := root.get_node_or_null("GameState")
	if live != null:
		live.set("event_log_enabled", false)
	process_frame.connect(_run, CONNECT_ONE_SHOT)


func _check(id: String, ok: bool, detail: String) -> void:
	if ok:
		_passed += 1
	else:
		_failed += 1
	print(("PASS " if ok else "FAIL ") + id + " " + detail)


func _run() -> void:
	_folder = "user://verify_ferry_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	if DirAccess.dir_exists_absolute(_folder) or DirAccess.make_dir_absolute(_folder) != OK:
		printerr("无法创建独立案卷目录，已取消验收")
		quit(1)
		return
	_worlds()
	_breakfast()
	_archive()
	_recovery()
	var clean := _cleanup()
	var complete := _passed + _failed == EXPECTED
	if not clean or not complete:
		printerr("案卷验收未完整结束，清理目录=%s，预期判据数=%d" % [clean, EXPECTED])
	print("第一幕案卷：通过 %d / 失败 %d" % [_passed, _failed])
	quit(0 if _failed == 0 and complete and clean else 1)


func _cleanup() -> bool:
	# 这个目录必须由本进程成功创建。不递归，绝不遍历玩家的正式存档目录。
	var dir := DirAccess.open(_folder)
	if dir == null:
		return false
	for filename in dir.get_files():
		if dir.remove(filename) != OK:
			return false
	return DirAccess.remove_absolute(_folder) == OK


func _worlds() -> void:
	var live := root.get_node_or_null("GameState")
	var mock_script: GDScript = load("res://src/world/MockWorldState.gd")
	var mock: Node = mock_script.new() if mock_script != null else null
	var ok := live != null and mock != null
	if ok:
		var a: RefCounted = live.call("get_investigation")
		var b: RefCounted = mock.call("get_investigation")
		ok = a is Ferry and b is Ferry and a != b
		if ok:
			a.call("begin", "player_m")
			b.call("begin", "player_f")
			a.call("act", "open")
			ok = a == live.call("get_investigation") and b == mock.call("get_investigation") \
					and bool(a.call("has", "E01")) and not bool(b.call("has", "E01"))
	if mock != null:
		mock.free()
	_check("F01", ok, "真实与模拟世界都能保留同一案卷，彼此没有串档")


func _breakfast() -> void:
	var book := Ferry.new(_folder)
	book.begin("player_f", "  知秋  ")
	var locked := not book.act("read") and not book.act("invite")
	_check("F02", locked and book.act("open") and book.act("open") and book.act("read")
			and book.snapshot().proof == ["E01"] and book.snapshot().name == "知秋",
			"拆信前不派发任务，重复拆信只得到一张票")
	book.move_to(Vector2(3200, 2400))
	var empty := book.snapshot()
	var distant := true
	for action in ["sample", "enter", "soup", "ask", "follow", "public_rules", "dispatch"]:
		if book.act(action):
			distant = false
	_check("F03", distant and book.snapshot() == empty, "广场不能隔空进店、问证、调票或破案")
	book.move_to(Ferry.SPOTS.man)
	_check("F04", book.act("invite") and not book.has("together") and book.act("follow")
			and book.has("together") and book.has("invite") and book.snapshot().track == "noodle",
			"听见邀约与接受带路是两件事，同行后指向面馆")
	book.move_to(Ferry.SPOTS.noodle)
	var entered: bool = book.act("enter") and book.inside() and "noodle" in book.snapshot().visited
	book.move_to(Ferry.SPOTS.register)
	var blocked := not book.act("ledger") and not book.has("E05")
	book.move_to(Ferry.SPOTS.table, 5.0)
	var ate := book.act("soup") and book.has("soup") and book.act("ask")
	book.move_to(Ferry.SPOTS.register, 1.5)
	_check("F05", entered and blocked and ate and book.act("ledger") and book.has("E05"),
			"面馆先问后查，吃到面并查到送餐簿")
	book.remember("小满", "头一碗我请。")
	book.remember("小满", "头一碗我请。")
	book.remember("知秋", "那晚你见到许川了吗？")
	var copy := book.snapshot()
	if not copy.log.is_empty():
		copy.log[0].text = "误写"
	var history: Array = book.snapshot().log
	_check("F06", history.size() == 2 and history[0].who == "小满" and history[0].text == "头一碗我请。"
			and history[1].who == "知秋" and history[1].seconds == 6,
			"主动招呼只记一次，原话、角色、顺序和时间可回看，快照不改原件")
	var resumed := Ferry.new(_folder)
	_check("F07", book.save("one") and resumed.restore("one") and resumed.inside()
			and resumed.position().is_equal_approx(Ferry.SPOTS.register)
			and resumed.has("E05") and resumed.has("together") and resumed.has("soup")
			and resumed.snapshot().log.size() == 2 and resumed.snapshot().log[0].text == "头一碗我请。",
			"室内存档在新实例恢复现场、邀约、用餐和原话")
	book.move_to(Ferry.SPOTS.leave)
	_check("F08", book.act("exit") and not book.inside() and book.near("noodle")
			and not book.act("exit") and not book.act("ledger"), "出门回面馆门口，不能在街上翻账")
	book.move_to(Ferry.SPOTS.box)
	var sample := book.act("sample") and book.has("E02")
	var reversed := not book.act("compare") and not book.has("paired")
	_check("F09", sample and reversed and book.act("turn") and book.act("turn")
			and not book.act("compare") and book.act("turn") and book.has("turned"),
			"票样反向不通过，翻两次仍反向，再翻一次才对齐")
	var puzzle := Ferry.new(_folder)
	_check("F10", book.save("two") and puzzle.restore("two") and puzzle.has("turned")
			and not puzzle.has("paired") and puzzle.act("compare") and puzzle.has("paired")
			and not puzzle.act("turn"), "中途读档保留朝向，比孔成功后不能把样卡翻回")
	book.act("compare")
	_check("F11", book.has("paired") and not book.act("rules") and not book.act("dispatch")
			and not book.has("E03") and not book.has("D1"), "叠票成功仍不能远程问阿岚或缺少渡规就提交")
	book.move_to(Ferry.SPOTS.lan)
	_check("F12", book.act("rules") and book.has("E03") and book.act("dispatch")
			and book.has("D1") and book.snapshot().track == "school" and not book.act("passenger"),
			"面馆线取得 E03，正确判定调船，后续目标指向查证航次")
	var final_book := Ferry.new(_folder)
	_check("F13", book.save("three") and final_book.restore("three") and final_book.has("D1")
			and final_book.snapshot().proof == ["E01", "E05", "E02", "E03"]
			and final_book.snapshot().avatar == "player_f" and final_book.snapshot().name == "知秋"
			and "首航" in final_book.next_step(), "D1 完成档保留四证、外观、姓名和下一步")


func _archive() -> void:
	var book := Ferry.new(_folder)
	book.begin("player_m")
	book.move_to(Ferry.SPOTS.notice)
	var early := not book.act("public_rules") and book.act("open") and book.act("read")
	_check("F14", early and book.act("public_rules") and book.snapshot().proof == ["E01", "E03"]
			and book.save() and book.restore("auto"), "公示板可先查渡规，早取 E03 的档案能读回")
	book.move_to(Ferry.SPOTS.box)
	_check("F15", book.act("sample") and book.has("E03") and not book.act("dispatch")
			and not book.has("D1"), "三份必要证物齐全，尚未叠孔时仍不能提交")
	_check("F16", book.act("turn") and book.act("compare") and book.act("dispatch")
			and book.has("D1") and not book.has("E05") and not book.has("invite")
			and book.snapshot().proof == ["E01", "E03", "E02"], "档案线不需要吃面、邀约或送餐簿")
	book.begin("player_m")
	_check("F17", book.snapshot().proof.is_empty() and book.snapshot().marks.is_empty()
			and book.snapshot().log.is_empty() and book.snapshot().avatar == "player_m"
			and book.peek("one").get("avatar") == "player_f" and book.peek("two").get("track") == "box"
			and "D1" in book.peek("three").get("marks", []), "新案重置进度，三个手动档独立保留")


func _recovery() -> void:
	var book := Ferry.new(_folder)
	book.begin("player_f", "一")
	book.act("open")
	var first := book.save()
	book.begin("player_m", "二")
	book.act("open")
	var second := book.save()
	book.begin("player_f", "三")
	book.act("open")
	_check("F18", first and second and book.save() and book.save()
			and book.peek("auto").get("name") == "三" and book.peek("previous").get("name") == "二"
			and book.peek("earlier").get("name") == "一", "自动档滚动三份，未变快照不挤掉历史")
	var truncated := _overwrite("auto", "{")
	_check("F19", truncated and book.restore("auto") and book.snapshot().name == "二",
			"截断最新自动档后读回上一份完整备份")
	var before := book.snapshot()
	var bad := book.peek("one")
	bad["version"] = -1
	_check("F20", _overwrite("one", JSON.stringify(bad)) and not book.restore("one")
			and book.snapshot() == before and not book.error.is_empty(), "不接收错误版本，当前进度保持不变")
	var invented := book.snapshot()
	invented.marks.append("D1")
	_check("F21", _overwrite("two", JSON.stringify(invented)) and not book.restore("two")
			and book.snapshot() == before, "缺少必要证物的伪完成档不能恢复")
	_check("F22", not book.save("unknown") and not book.restore("unknown")
			and not FileAccess.file_exists(_folder.path_join("unknown.json")), "拒绝未登记的槽位")


func _overwrite(slot: String, content: String) -> bool:
	var f := FileAccess.open(_folder.path_join(slot + ".json"), FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(content)
	f.close()
	return true
