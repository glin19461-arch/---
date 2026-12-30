## M4 · Agent 接线点的 Mock 实现（M3 未开工时的燃料）
##
## 🔴 归属模块：M4（表现层）
##
## 用途：让 M4 能在 M3 未就位时就把「思考中…」与「对话气泡」两条 UI 通路打通，
##       并让**验收脚本能主动造信号**（不然验收 5 无从下手 —— 没有真 agent 可发信号）。
##
## 🔴 它**不产生任何回应内容** —— 那是 M3 的事。
##    它只是「把信号发出来」的开关，供 UI 联调与验收使用。
##
## 用法：
##     var src := AgentSourceMock.new()
##     src.bind_ids(["res_01", ...])
##     src.emit_thinking("res_01", true)
##     src.emit_spoke("res_01", {"actor_name": "王大爷", "content": "……"})
extends AgentSource


var _ids: PackedStringArray = PackedStringArray()


func bind_ids(ids: Array) -> void:
	var out := PackedStringArray()
	for i in ids:
		out.append(str(i))
	_ids = out


func all_ids() -> PackedStringArray:
	return _ids


func is_ready() -> bool:
	# Mock 只要有 id 列表就算「就绪」—— 它不需要 M3
	return not _ids.is_empty()


# ============================================================
# 验收 / 联调用的触发入口
# ============================================================

## 触发「思考中」状态。thinking=true 显示占位，false 隐藏。
func emit_thinking(agent_id: String, thinking: bool) -> void:
	agent_thinking.emit(agent_id, thinking)


## 触发「居民说话」。
## event 与 EventRecord 同构；至少要含 actor / actor_name / content。
func emit_spoke(agent_id: String, event: Dictionary) -> void:
	var ev: Dictionary = event.duplicate(true)
	if not ev.has("actor"):
		ev["actor"] = agent_id
	agent_spoke.emit(agent_id, ev)


## 便利方法：直接给一句台词（自动拼一个最小合法 event）
func speak_line(agent_id: String, speaker_name: String, text: String) -> void:
	emit_spoke(agent_id, {
		"event_id": "",
		"actor": agent_id,
		"actor_name": speaker_name,
		"content": text,
		"event_type": "dialogue",
		"game_time": "",
	})
