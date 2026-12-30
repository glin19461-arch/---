## 离线案卷不经过模拟世界的随机日程，同一个实例只属于一个 IWorld。
## 原件、已核实的事实、谈话与承诺共用一份版本化快照。
extends RefCounted

const VERSION := 1
const Inquiry = preload("res://src/world/FerryInquiry.gd")
const Life = preload("res://src/world/FerryLife.gd")
const SLOTS := ["auto", "previous", "earlier", "one", "two", "three"]
const PROOF := ["E01", "E02", "E03", "E05"]
const MARKS := ["opened", "read", "invite", "together", "later", "soup", "asked", "turned", "paired", "D1"]
const START := Vector2(5060, 2416)
const ROOM_START := Vector2(640, 565)
const ROOM_EXIT := Vector2(3008, 1940)
const SPOTS := {
	"notice": Vector2(5182, 2358), "lan": Vector2(5236, 2464),
	"man": Vector2(4980, 2396), "noodle": Vector2(3008, 1900),
	"box": Vector2(1168, 2250), "register": Vector2(814, 303),
	"table": Vector2(500, 356), "leave": Vector2(640, 643)
}
const ROUTES := Inquiry.ORDER
const AVATARS := ["player_m", "player_f"]
var _data: Dictionary = {}
var _directory: String
var error := ""

func _init(directory: String = "user://ferry/v1") -> void:
	_directory = directory

func begin(avatar: String, player_name: String = "") -> void:
	_data = {"version": VERSION, "avatar": avatar if avatar in AVATARS else AVATARS[0],
		"name": player_name.strip_edges().left(8) if not player_name.strip_edges().is_empty() else "归人",
		"scene": "town", "x": START.x, "y": START.y, "proof": [], "marks": [],
		"log": [], "visited": ["dock"], "track": "dock", "seconds": 0.0, "hint": 0,
		"phase":0,"layout":{"D2":[],"D3":[],"D4":[]},"ending":"","life":Life.fresh()}
	error = ""

func snapshot() -> Dictionary:
	return _data.duplicate(true)

func has(id: String) -> bool:
	return id in _data.proof or id in _data.marks or id in _data.life.items

func local(verb: String, key: String, value: String = "") -> bool:
	return Life.apply(_data,verb,key,value)

func person(id: String) -> Vector2:
	return Life.spot(_data,id)

func nearby(id: String) -> bool:
	return Life.present(_data,id)

func showed(id: String,item: String) -> bool:
	return item in _data.life.shown.get(id,[])

func record(id: String, line: String, mine := false, scope := "当面") -> void:
	if id not in Life.PEOPLE or line.strip_edges().is_empty(): return
	var entry := {"id":id, "who":"我" if mine else Life.PEOPLE[id], "text":line,
		"seconds":int(_data.seconds),"phase":phase(),"scope":scope}
	if not _data.log.is_empty():
		var last: Dictionary = _data.log.back()
		if last.get("id")==id and last.text==line and last.who==entry.who and last.get("phase")==phase() and last.get("scope")==scope: return
	_data.log.append(entry)

func _mark(id: String) -> void:
	if not has(id):
		_data["proof" if id in PROOF or id in Inquiry.PROOF else "marks"].append(id)

func remember(speaker: String, line: String) -> void:
	for id in Life.PEOPLE:
		if speaker.begins_with(Life.PEOPLE[id]):
			record(id,line,false,"私信" if "私信" in speaker else "当面")
			return
	for entry in _data.log:
		if entry.who == speaker and entry.text == line:
			return
	_data.log.append({"who": speaker, "text": line, "seconds": int(_data.seconds)})

func position() -> Vector2:
	return Vector2(_data.x, _data.y)

func inside() -> bool:
	return _data.scene != "town"

func in_archive() -> bool:
	return _data.scene == "archive"

func phase() -> int:
	return int(_data.phase)

func where(id: String) -> Vector2:
	if id=="dock": return SPOTS.notice
	return SPOTS.get(id,Inquiry.SITE.get(id,Inquiry.INSIDE.get(id,Vector2.ZERO)))

func move_to(p: Vector2, elapsed: float = 0.0) -> void:
	if not p.is_finite():
		return
	_data.x = p.x
	_data.y = p.y
	_data.seconds += maxf(0, elapsed)
	if not inside():
		for id in ROUTES:
			if p.distance_to(where(id)) < 148 and id not in _data.visited:
				_data.visited.append(id)

func near(id: String) -> bool:
	if inside():
		if id != "leave" and not (id in Inquiry.INSIDE if in_archive() else id in ["register","table"]): return false
	elif id not in Inquiry.SITE and (id not in SPOTS or id in ["register","table","leave"]): return false
	return position().distance_to(where(id)) <= (172 if inside() else 145)

func track(id: String) -> void:
	if id in ROUTES:
		_data.track = id

func hint() -> int:
	_data.hint = mini(3, int(_data.hint) + 1)
	return _data.hint

func next_step() -> String:
	if has("D1"):
		return Inquiry.step(_data)
	if not has("read"):
		return "读展牌校样，圈出存疑的说法"
	if not has("E02"):
		return "去老街杂货铺，查看门前的旧票箱"
	if not has("paired"):
		return "打开手账，把旧票与样卡的缺口对齐"
	if not has("E03"):
		return "带着两张票去渡口，向阿岚出示缺口"
	return "打开手账，判定十三号票的用途"

## 返回 false 表示证据或站位不足；拒绝动作不能解锁后续。
func act(id: String) -> bool:
	match id:
		"open":
			_mark("opened")
			_mark("E01")
		"read":
			if not has("opened"): return false
			_mark("read")
			track("box")
		"invite", "follow", "later":
			if not near("man") or not has("opened"): return false
			_mark("invite")
			if id == "later":
				_mark("later")
			if id == "follow":
				_mark("together")
				track("noodle")
		"enter":
			if not near("noodle"): return false
			_data.scene = "noodle"
			move_to(ROOM_START)
			if "noodle" not in _data.visited: _data.visited.append("noodle")
		"exit":
			if not inside(): return false
			var school := in_archive()
			_data.scene = "town"
			if school: move_to(Inquiry.EXIT)
			else: move_to(ROOM_EXIT)
		"soup":
			if not near("table"): return false
			_mark("soup")
		"ask":
			if _data.scene != "noodle" or not has("E01"): return false
			_mark("asked")
		"ledger":
			if not near("register") or not has("asked"): return false
			_mark("E05")
			if not has("E02"): track("box")
		"sample":
			if not near("box") or not has("E01"): return false
			_mark("E02")
		"turn":
			if not has("E02") or has("paired"): return false
			if has("turned"): _data.marks.erase("turned")
			else: _mark("turned")
		"compare":
			if not (has("E01") and has("E02") and has("turned")): return false
			_mark("paired")
			track("dock")
		"rules":
			if not near("lan") or not has("paired"): return false
			_mark("E03")
		"public_rules":
			if not near("notice") or not has("E01"): return false
			_mark("E03")
		"dispatch":
			if not (has("read") and has("paired") and has("E01") and has("E02") and has("E03")): return false
			_mark("D1")
			track("school")
		"archive":
			if not near("school") or not has("opened"): return false
			_data.scene = "archive"
			move_to(Inquiry.ARCHIVE)
		"advance":
			return Inquiry.advance(_data)
		"receipt":
			if not near("files"): return false
			_mark("E04")
		"watch":
			if not near("watch") or phase() < 2: return false
			_mark("E06")
		"seal":
			if not near("box") or not has("paired"): return false
			_mark("E07")
		"aid":
			if not near("clinic") or phase() < 3 or not has("D2") or not has("E07"): return false
			_mark("E08")
		"directory":
			if not near("plaza") or not has("E08"): return false
			_mark("directory")
		"private","public":
			if not near("plaza") or not has("directory") or has("E09") or has("public"): return false
			_mark(id)
			if id == "private": _mark("E09")
			else: _data.posted_at = phase()
		"letter":
			if not near("plaza") or not has("public"): return false
			if phase()<4 and phase()<=int(_data.posted_at): return false
			_mark("letter")
			_mark("E09")
		"amends":
			if not near("plaza") or not has("letter") or phase()==6: return false
			_mark("amends")
		"post":
			if not near("workshop") or not has("opened"): return false
			_mark("E10")
		"witnessed","playback":
			if not (near("lan") or near("notice")) or phase() < 3 or not has("D2"): return false
			_mark(id)
			_mark("E11")
		"original":
			if not near("teacher") or not has("D3") or phase()<4: return false
			_mark("E12")
		"draft":
			if not near("plaza") or not has("D4") or phase()==6: return false
			if has("public") and not has("amends"): return false
			_mark("draft")
		"consent","declined":
			if not near("plaza") or not has("draft") or has("declined") or has("consent") or phase()==6: return false
			_mark(id)
		"revisited":
			if phase()!=6 or _data.scene!="noodle": return false
			_mark("revisited")
		"credits":
			if phase()!=6: return false
			_mark("credits")
		_:
			return false
	_data.hint = 0
	return true

func reconstruct(code: String, token: String) -> bool:
	return Inquiry.place(_data,code,token)

func publish(mode: String) -> bool:
	if phase()!=5 or not has("D4") or not near("notice") or mode not in Inquiry.FINALS: return false
	if mode=="voice" and not has("consent"): return false
	if not _write("before",_data):
		error = "揭幕前的存档未写入，未发布。"
		return false
	var original := snapshot()
	_data.phase = 6
	_data.ending = mode
	if not save():
		_data = original
		return false
	return true

func _valid(v: Variant) -> bool:
	if not v is Dictionary or v.get("version", -1) != VERSION: return false
	if v.get("avatar") not in AVATARS or v.get("track") not in ROUTES: return false
	if v.get("scene") not in Inquiry.ROOMS or not v.get("name") is String: return false
	for k in ["x", "y", "seconds", "hint"]:
		if typeof(v.get(k)) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(v[k])): return false
	var p := Vector2(v.x, v.y)
	if v.scene != "town":
		if not Rect2(250, 240, 800, 465).has_point(p): return false
	elif not Rect2(0, 0, 5376, 4800).has_point(p): return false
	for k in ["proof", "marks", "log", "visited"]:
		if not v.get(k) is Array: return false
	for entry in v.log:
		if not entry is Dictionary or not entry.get("who") is String or not entry.get("text") is String: return false
		if typeof(entry.get("seconds")) not in [TYPE_INT, TYPE_FLOAT]: return false
		if entry.has("id"):
			if entry.id not in Life.PEOPLE or not entry.get("scope") is String: return false
			if typeof(entry.get("phase")) not in [TYPE_INT, TYPE_FLOAT] or entry.phase!=int(entry.phase) or entry.phase<0 or entry.phase>6: return false
	for k in v.proof:
		if k not in PROOF and k not in Inquiry.PROOF: return false
	for k in v.marks:
		if k not in MARKS and k not in Inquiry.MARKS: return false
	if not ("opened" in v.marks and "E01" in v.proof): return false
	if "paired" in v.marks and ("turned" not in v.marks or "E02" not in v.proof): return false
	if "dock" not in v.visited: return false
	for id in v.visited:
		if id not in ROUTES: return false
	if "turned" in v.marks and "E02" not in v.proof: return false
	if "E05" in v.proof and "asked" not in v.marks: return false
	if "together" in v.marks and "invite" not in v.marks: return false
	if "later" in v.marks and "invite" not in v.marks: return false
	if "D1" in v.marks and ("paired" not in v.marks or "read" not in v.marks or "E03" not in v.proof): return false
	return Inquiry.validate(v) and Life.valid(v)

func _path(slot: String) -> String:
	return _directory.path_join(slot + ".json")

func _read(path: String) -> Dictionary:
	if not FileAccess.file_exists(path): return {}
	var parser := JSON.new()
	if parser.parse(FileAccess.get_file_as_string(path)) != OK: return {}
	var raw = parser.data
	if not raw is Dictionary: return {}
	# 第一幕发布的旧档没有以下三项。只在内存补齐，成功保存前不改原档。
	if not raw.has("phase") and not raw.has("layout") and not raw.has("ending"):
		raw.merge({"phase":0,"layout":{"D2":[],"D3":[],"D4":[]},"ending":""})
	if not raw.has_all(["phase","layout","ending"]): return {}
	if not raw.has("life"): raw.life=Life.fresh()
	return raw if _valid(raw) else {}

func peek(slot: String) -> Dictionary:
	if slot not in SLOTS and slot != "before": return {}
	var result := _read(_path(slot))
	if result.is_empty(): result = _read(_path(slot) + ".bak")
	return result

func restore(slot: String) -> bool:
	var restored := peek(slot)
	if restored.is_empty():
		error = "未找到完整案卷，请选择其他存档。"
		return false
	_data = restored
	error = ""
	return true

func _write(slot: String, data: Dictionary) -> bool:
	if DirAccess.make_dir_recursive_absolute(_directory) != OK: return false
	var target := _path(slot)
	var temporary := target + ".new"
	var f := FileAccess.open(temporary, FileAccess.WRITE)
	if f == null: return false
	f.store_string(JSON.stringify(data, "", false, true))
	f.close()
	if _read(temporary).is_empty(): return false
	var dir := DirAccess.open(_directory)
	if not _read(target).is_empty() and dir.rename(target, target + ".bak") != OK: return false
	if dir.rename(temporary, target) != OK: return false
	return true

func save(slot: String = "auto") -> bool:
	error = "写入失败，上一份案卷仍可读取。"
	if slot not in SLOTS or not _valid(_data): return false
	if DirAccess.make_dir_recursive_absolute(_directory) != OK: return false
	if slot == "auto":
		var last := peek("auto")
		if not last.is_empty() and last == JSON.parse_string(JSON.stringify(_data, "", false, true)):
			error = ""
			return true
		if not last.is_empty():
			var older := peek("previous")
			if not older.is_empty() and not _write("earlier", older): return false
			if not _write("previous", last): return false
	if not _write(slot, _data): return false
	error = ""
	return true
