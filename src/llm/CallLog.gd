## M1 · 调用日志
##
## 🔴 归属模块：M1（LLM 接口层）
##
## 落盘到 data/logs/llm_calls.jsonl —— 一行一条 JSON（JSON Lines）。
## 选 JSONL 而不是 JSON 数组：追加写不用重写整个文件，也不怕中途崩了把文件写坏。
##
## 与 M6 的分工：
##   本文件记录 **LLM 调用的技术指标**（token、延迟、失败原因、重试次数）。
##   事件流（"谁在哪干了什么"）由 M2 通过 I-Log 交给 M6 —— 那是另一回事。
##
## 🔴 log_prompt_body 默认关闭。打开后每条记录会带上完整 prompt 正文，
##    体积会涨几十倍，只在排查问题时临时开。
##
## 🔴 字段名与含义以 docs/契约/日志schema.md §5 为准，本文件不得自行发明字段。
##
## ⚠️ 格式分界线：2026-10-01 之前产出的日志是**旧键名**，之后是新键名（对齐契约）。
##    旧：attempts / cost_cny / trimmed / prompt_tokens_est / prompt_body，且无 tick / day
##    新：attempt  / cost_yuan / blocks_trimmed / estimated_tokens_in / request_body，且有 tick / day
##    M6 做成本审计时两种都要兼容（按 `unix` 或 `ts` 过滤即可，这两组键名没变）。
class_name CallLog
extends RefCounted


var enabled: bool = true
var dir: String = "res://data/logs"
var file_name: String = "llm_calls.jsonl"
var log_prompt_body: bool = false

var _abs_path: String = ""
var _broken: bool = false


func configure(cfg: Dictionary) -> void:
	enabled = bool(cfg.get("log_llm_calls", true))
	dir = str(cfg.get("dir", dir))
	log_prompt_body = bool(cfg.get("log_prompt_body", false))
	_abs_path = ""
	_broken = false


func path() -> String:
	if _abs_path == "":
		_abs_path = ProjectSettings.globalize_path(dir).path_join(file_name)
	return _abs_path


## 追加一条记录。返回 true 表示写成功。
##
## 🔴 写日志失败**绝不能**影响游戏主流程 —— 所以这里吞掉所有错误，
##    只打一次 warning（避免每次调用都刷屏），然后后续静默跳过。
func append(record: Dictionary) -> bool:
	if not enabled:
		return false
	if _broken:
		return false

	var target := path()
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
	f.store_string(JSON.stringify(record, "", false) + "\n")
	f.close()
	return true


## 组装一条标准记录。
## 参数多但不做默认值魔法 —— 每个字段都该由调用方明确给出，
## 免得以后加了字段忘了填，日志里出现一堆 null 还查不出原因。
##
## 🔴 字段名与顺序以 docs/契约/日志schema.md §5 为准。
##    2026-10-01 修正过一次：此前实现里的 attempts / cost_cny / trimmed /
##    prompt_tokens_est / prompt_body 与契约不一致，且漏了 tick / day。
##
## tick / day：调用发生时的世界时间，由调用方（M3）通过 meta 传入。
##   M1 只透传不解释（本层是 L1，无权访问 L3 世界状态）。
##   调用方没给时传 -1 —— 用负数而不是 0，因为 0 是合法取值（第 0 天 / 第 0 tick）。
func make_record(
	request_id: int,
	tick: int,
	day: int,
	agent_id: String,
	call_type: String,
	provider: String,
	model: String,
	schema_name: String,
	ok: bool,
	reason: String,
	error: String,
	attempt: int,
	max_attempts: int,
	tokens: Dictionary,
	latency_ms: int,
	cost_yuan: float,
	blocks_trimmed: PackedStringArray,
	estimated_tokens_in: int,
	request_body: String,
	trigger: String = "",
	action: String = ""
) -> Dictionary:
	var rec: Dictionary = {
		"ts": Time.get_datetime_string_from_system(true, true),
		"unix": int(Time.get_unix_time_from_system()),
		"request_id": request_id,
		"tick": tick,
		"day": day,
		"agent_id": agent_id,
		"call_type": call_type,
		"provider": provider,
		"model": model,
		"schema_name": schema_name,
		"ok": ok,
		"reason": reason,
		"error": error,
		"attempt": attempt,
		"max_attempts": max_attempts,
		"tokens": {"in": int(tokens.get("in", 0)), "out": int(tokens.get("out", 0))},
		"latency_ms": latency_ms,
		"cost_yuan": cost_yuan,
		"blocks_trimmed": Array(blocks_trimmed),
		"estimated_tokens_in": estimated_tokens_in,
		# 🔴 2026-10-09（W-C40）：**为什么调**（命中的规则 id）＋ **产出什么动作**。
		#    为什么加：此前查"某个动作发生了多少次"要绕一大圈 —— `llm_calls.jsonl`
		#    不记 `action`/`trigger`，只能靠 `data/logs/simulation.jsonl` 的事件流反查，
		#    而事件流又不含 `action`（同一坑的另一半，由 `EventRecord.action` 补上）。
		#    ⚠️ M1 **只透传不解释**（本层是 L1，无权访问 L2 的规则/动作语义）：
		#    值由调用方（M3）通过 `meta` 传入，缺失就是 `""`。
		#    `trigger` = 命中的规则 id（如 `T5_valuable_encounter`）；
		#    `action`  = LLM 产出的动作名（须成功解析出 `data.action` 才有，失败为 `""`）。
		#    ⚠️ **与契约的分工**：`EventRecord.action`（M2 落库、事件流）＝"世界记下了什么动作"；
		#    本字段＝"这次 LLM 调用意图产出什么动作"。二者可能不同（调用失败 ⇒ 事件没落成）。
		"trigger": trigger,
		"action": action,
	}
	if log_prompt_body:
		rec["request_body"] = request_body
	return rec


func _warn_once(msg: String) -> void:
	if _broken:
		return
	_broken = true
	push_warning("CallLog: %s（本次会话后续调用日志将不再写入）" % msg)
