## M2 · 事件日志（写入方）
##
## 🔴 归属模块：M2（世界状态层）
##
## 落盘到 data/logs/simulation.jsonl —— 一行一条 JSON（JSON Lines）。
##
## 🔴 契约 日志schema.md §1 规定：simulation.jsonl 的**写入方是 M2**（事件落成时）。
##    M6 是消费方（只读分析，纯旁路，不回调任何模块）。
##    所以这里必须有，不能指望 M6 来写 —— 那会让 M6 从"观测方"变成"运行方"。
##
## 🔴 字段与取值以 docs/契约/日志schema.md §2 为准，本文件不自行发明字段。
##
## 结构上刻意与 M1 的 CallLog 保持一致（追加写、失败不影响主流程、只警告一次）：
## 两边做的是同一件事（JSONL 追加），行为不一致会让人踩坑。
class_name EventLog
extends RefCounted


const DEFAULT_PATH := "res://data/logs/simulation.jsonl"

var enabled: bool = true

var _path: String = DEFAULT_PATH
var _abs_path: String = ""
var _broken: bool = false


func _init(path: String = DEFAULT_PATH) -> void:
	_path = path


func set_path(path: String) -> void:
	_path = path
	_abs_path = ""
	_broken = false


func get_path() -> String:
	return _path


func abs_path() -> String:
	if _abs_path == "":
		_abs_path = ProjectSettings.globalize_path(_path)
	return _abs_path


## 追加一条事件记录。返回 true 表示写成功。
##
## 🔴 写日志失败**绝不能**影响世界推进 —— 所以这里吞掉所有错误，
##    只打一次 warning（避免每个事件都刷屏），之后静默跳过。
func append(event: Dictionary) -> bool:
	if not enabled:
		return false
	if _broken:
		return false

	var target := abs_path()
	var target_dir := target.get_base_dir()
	if not DirAccess.dir_exists_absolute(target_dir):
		var err := DirAccess.make_dir_recursive_absolute(target_dir)
		if err != OK:
			_warn_once("建目录失败 %s（错误码 %d）" % [target_dir, err])
			return false

	var f := FileAccess.open(target, FileAccess.READ_WRITE)
	if f == null:
		f = FileAccess.open(target, FileAccess.WRITE)
	if f == null:
		_warn_once("打开日志文件失败 %s（错误码 %d）" % [target, FileAccess.get_open_error()])
		return false

	f.seek_end()
	f.store_string(JSON.stringify(event, "", false) + "\n")
	f.close()
	return true


## 已有多少行（验收与调试用）
func line_count() -> int:
	if not FileAccess.file_exists(abs_path()):
		return 0
	var f := FileAccess.open(abs_path(), FileAccess.READ)
	if f == null:
		return 0
	var n := 0
	while not f.eof_reached():
		var line := f.get_line()
		if line.strip_edges() != "":
			n += 1
	f.close()
	return n


## 逐行读回成 Dictionary 数组（验收用；损坏行会被跳过）
func read_all() -> Array:
	var out: Array = []
	if not FileAccess.file_exists(abs_path()):
		return out
	var f := FileAccess.open(abs_path(), FileAccess.READ)
	if f == null:
		return out
	while not f.eof_reached():
		var line := f.get_line()
		if line.strip_edges() == "":
			continue
		var parsed: Variant = JSON.parse_string(line)
		if parsed is Dictionary:
			out.append(parsed)
	f.close()
	return out


## 清空（验收前重置用；会删掉文件）
func clear() -> bool:
	if not FileAccess.file_exists(abs_path()):
		return true
	return DirAccess.remove_absolute(abs_path()) == OK


func _warn_once(msg: String) -> void:
	if _broken:
		return
	_broken = true
	push_warning("EventLog: %s（本次会话后续事件日志将不再写入）" % msg)
