## M4 表现层 —— 对话节流调度器（🔴 W-C90）
##
## 归属：M4。**纯逻辑，不依赖世界/LLM/节点**，时间由 `tick(delta)` 喂 ⇒ 可 headless 精确验。
##
## 为什么存在（2026-10-29 用户实测：上一句还没输出完就冒下一句）：
##   `SpeechBubble.show_text()` 会**整段重置**（`_visible_chars = 0; _age = 0`），
##   而 `ResidentLayer.show_bubble` 是**零节流直通** ⇒ 任何人任何时候来一句都把上一句掐掉。
##   实测：711 条对话里，**191 次**同一人同 tick 连发、**224 次**相邻间隔 < 2 游戏秒。
##
## 做法：
##   ① 同一人**排队**（不是全播）：每句活到"打完 + 可读"再轮到下一句；
##   ② 高优先级（玩家相关）**打得快一点就切**，不掐断；闲聊排队超时**直接丢**；
##   ③ 同 tick 同一人的多条**合并**（一次决策只该说一句）。
##
## 🔴 计时基准 = **真实时间**（`delta` 累加），**不是 `game_seconds`** ——
##    否则 ×16 倍速下所有间隔会缩成 1/16，等于没加。
class_name TalkScheduler
extends RefCounted


const PRIO_LOW := 1      ## 居民之间（T5/T8/T9…）：可丢
const PRIO_HIGH := 2     ## 玩家相关（T1 回复 / T10 搭话）：必播

const CMD_SHOW := "show"

## 统计（验收直接读；也可落 trace）
var _counters: Dictionary = {
	"submitted": 0, "shown": 0, "merged_same_tick": 0,
	"dropped_chatty": 0, "dropped_overflow": 0,
}

var _now: float = 0.0
## agent_id -> {"queue": Array, "ready_at": float, "current": Dictionary, "type_end": float}
var _state: Dictionary = {}


# ============================================================
# 公共 API
# ============================================================

## 提交一句话。返回：是否收下（收下 ≠ 立刻播；播不播由 `tick()` 决定）。
func submit(agent_id: String, event: Dictionary) -> bool:
	var text := str(event.get("content", ""))
	if text == "":
		return false
	var st := _state_for(agent_id)
	var item := {
		"text": text,
		"event": event.duplicate(true),
		"prio": priority_of(event),
		"tick": int(event.get("tick", 0)),
		"submitted_at": _now,
		"type_time": type_time(text),
		"read_time": read_time(text),
	}
	_counters["submitted"] = int(_counters["submitted"]) + 1

	# ① 同 tick 同一人的多条 ⇒ 合并（留最新）。一次决策正常只该出一句。
	var q: Array = st["queue"]
	if not q.is_empty():
		var last: Dictionary = q[q.size() - 1]
		if int(last["tick"]) == int(item["tick"]) and int(last["prio"]) == int(item["prio"]):
			q[q.size() - 1] = item
			_counters["merged_same_tick"] = int(_counters["merged_same_tick"]) + 1
			return true

	# ② 高优先级到达：正在打的闲聊**让它打完就走**（`type_end + grace`），不掐断。
	#    掐断 = 玩家眼看字消失，比慢一点更难受。
	if int(item["prio"]) == PRIO_HIGH:
		var cur: Dictionary = st["current"]
		if not cur.is_empty() and int(cur["prio"]) < PRIO_HIGH:
			var cut := float(st["type_end"]) + PresentationConfig.TALK_PREEMPT_GRACE_SEC
			st["ready_at"] = minf(float(st["ready_at"]), cut)
			_drop_queued_low(st)   # 准备说的闲聊没必要了

	# ③ 队列上限：满了先丢最旧的闲聊；全是高优先级才丢最旧（记 overflow）
	while q.size() >= PresentationConfig.TALK_QUEUE_MAX:
		if not _drop_queued_low(st):
			q.pop_front()
			_counters["dropped_overflow"] = int(_counters["dropped_overflow"]) + 1

	q.append(item)
	return true


## 推进 `delta` 秒，返回本帧要执行的动作：
## `{"cmd": "show", "agent_id": String, "event": Dictionary, "text": String}`
func tick(delta: float) -> Array:
	_now += maxf(delta, 0.0)
	var cmds: Array = []
	for id in _state.keys():
		var st: Dictionary = _state[id]
		_purge_stale_chatty(st)
		var q: Array = st["queue"]
		if q.is_empty():
			continue
		if _now < float(st["ready_at"]):
			continue
		var item: Dictionary = q.pop_front()
		st["current"] = item
		var type_end := _now + float(item["type_time"])
		st["type_end"] = type_end
		# 下一句最早什么时候能开口 = 这句打完 + 可读 + 空档
		st["ready_at"] = type_end + float(item["read_time"]) + PresentationConfig.TALK_COOLDOWN_SEC
		cmds.append({"cmd": CMD_SHOW, "agent_id": id, "event": item["event"], "text": item["text"]})
		_counters["shown"] = int(_counters["shown"]) + 1
	return cmds


## 打断：清掉该人还没开口的句子（**不动**正在播的那句）。
func clear_queue(agent_id: String) -> void:
	if not _state.has(agent_id):
		return
	(_state[agent_id] as Dictionary)["queue"] = []


## 🔴 W-C90：外部把气泡收起了（ESC / 换选中 / 测试里 `hide_now()`）⇒ 该人**当前这句视为结束**，
##    立刻可以接下一句。不加这个，手动收气泡后调度器还以为在说话，下一句会被卡住。
func release(agent_id: String) -> void:
	if not _state.has(agent_id):
		return
	var st: Dictionary = _state[agent_id]
	st["current"] = {}
	st["type_end"] = 0.0
	st["ready_at"] = 0.0


func now() -> float:
	return _now


func counter(key: String) -> int:
	return int(_counters.get(key, 0))


func counters() -> Dictionary:
	return _counters.duplicate(true)


func pending_count(agent_id: String) -> int:
	if not _state.has(agent_id):
		return 0
	return ((_state[agent_id] as Dictionary)["queue"] as Array).size()


func is_speaking(agent_id: String) -> bool:
	if not _state.has(agent_id):
		return false
	var st: Dictionary = _state[agent_id]
	return not (st["current"] as Dictionary).is_empty() and _now < float(st["ready_at"])


# ============================================================
# 纯函数（与气泡共用同一套数字 —— 验收也用它算期望值）
# ============================================================

## 配音时长：按 30 字/秒。
static func type_time(text: String) -> float:
	return float(text.length()) / PresentationConfig.TYPEWRITER_CHARS_PER_SEC


## 可读时长：短句 1.2s 起，长句封顶 4.0s。
## 0.9 + n/14 的由来：18 字 ⇒ 2.2s（够读一遍），106 字 ⇒ 4.0s（封顶）。
static func read_time(text: String) -> float:
	return clampf(PresentationConfig.TALK_READ_BASE
			+ float(text.length()) * PresentationConfig.TALK_READ_PER_CHAR,
			PresentationConfig.TALK_READ_MIN, PresentationConfig.TALK_READ_MAX)


## 优先级：玩家相关（T1 回复 / T10 主动搭话）为高。
static func priority_of(event: Dictionary) -> int:
	var tr := str(event.get("trigger", ""))
	if tr.begins_with("T1_") or tr.begins_with("T10_"):
		return PRIO_HIGH
	return PRIO_LOW


# ============================================================
# 内部
# ============================================================

func _state_for(agent_id: String) -> Dictionary:
	if not _state.has(agent_id):
		_state[agent_id] = {"queue": [], "ready_at": 0.0, "current": {}, "type_end": 0.0}
	return _state[agent_id]


## 丢掉队列里**最旧的闲聊**；返回是否丢掉了（全是高优先级 ⇒ false）。
func _drop_queued_low(st: Dictionary) -> bool:
	var q: Array = st["queue"]
	for i in q.size():
		if int((q[i] as Dictionary)["prio"]) < PRIO_HIGH:
			q.remove_at(i)
			_counters["dropped_chatty"] = int(_counters["dropped_chatty"]) + 1
			return true
	return false


## 排队太久还没轮到的闲聊 ⇒ 直接丢（宁缺不堵：玩家不该等闲聊）。
##
## 🔴 只在**队列里还有高优先级（玩家相关）在等**时才丢。
##    否则会误伤"同一个人自己的下一句" —— p90 长句本身就要 3.9s，
##    无条件丢等于 NPC 说两句永远只播得出一句（验收 ㉞4 就是这么红的）。
func _purge_stale_chatty(st: Dictionary) -> void:
	var q: Array = st["queue"]
	var has_high := false
	for it in q:
		if int((it as Dictionary)["prio"]) >= PRIO_HIGH:
			has_high = true
			break
	if not has_high:
		return
	var i := 0
	while i < q.size():
		var it: Dictionary = q[i]
		var stale := _now - float(it["submitted_at"]) > PresentationConfig.TALK_CHATTY_STALE_SEC
		if int(it["prio"]) < PRIO_HIGH and stale:
			q.remove_at(i)
			_counters["dropped_chatty"] = int(_counters["dropped_chatty"]) + 1
			continue
		i += 1
