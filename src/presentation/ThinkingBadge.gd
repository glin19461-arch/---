## M4 表现层 —— 「思考中…」占位
##
## 🔴 归属模块：M4（表现层）
##
## 职责：一个**可复用的状态量**（不是节点）—— 被 `ResidentView` 持有，
##       决定「该不该在头顶画一行『思考中…』」以及**兜底超时计时**。
##
## ============================================================================
## 为什么不是节点（方案 §4.3：画在 ResidentView 上）
## ============================================================================
##
## 占位必须跟着居民走。做成独立节点就要"每帧同步位置"，多一条会漂的耦合；
## 直接让 `ResidentView._draw()` 画一行字，位置天然正确（同一个 transform）。
## 但计时状态不能塞进 `ResidentView`（它已经有插值/颜色/朝向三件事），
## 所以抽成这个**纯状态类**：持有 thinking 标志 + 已累计秒数 + 是否已报警。
##
## ============================================================================
## 🔴 兜底 + 报警（主对话第 2 步之二审批 §4.2：必须"留痕"）
## ============================================================================
##
## 契约 §3.2 要求 M3 在**成功或失败**时都 emit `agent_thinking(id, false)`。
## 万一 M3 漏发，「思考中…」会永久残留 —— 玩家以为游戏卡死。
## 故本类带一个超时兜底：`true` 持续超过 `THINKING_TIMEOUT_SEC` 即自行复位。
##
## 🔴 **复位时必须 `push_warning`（带 agent_id 与累计秒）** ——
##    否则兜底会把「M3 漏发 false」这个**真 bug 藏起来**，比 UI 卡死更糟。
##    语义是「兜底 + 报警」，不是「假装没事」。
##
## 🔴 本类**不订任何信号、不读世界** —— 调用方（TownView 收到 agent_thinking）
##    决定何时 set。它是被动状态，不是主动监听者。
class_name ThinkingBadge
extends RefCounted


## 当前是否处于「思考中」（要显示占位）
var _thinking: bool = false

## 已累计的思考秒数（仅在 _thinking == true 时增长）
var _elapsed: float = 0.0

## 是否已经为**当前这一轮**思考打过超时 warning。
## 🔴 防重复刷屏：一轮 thinker 只报一次；复位后重新 set(true) 会重置它。
var _warned: bool = false

## 超时兜底触发次数（累计，验收用）
var _timeout_count: int = 0

## 累计收到的 warning 次数（等于 _timeout_count，保留两个名字是为了断言读起来更直白）
var _warn_count: int = 0

## 最近一次 warning 的完整文本（验收用：断言它含 agent_id 与秒数）
var _last_warning: String = ""


# ============================================================
# 状态写入
# ============================================================

## 设置思考状态。`true` 开始计时，`false` 立即复位（计时与报警标记一起清）。
## 🔴 契约的正常路径就是靠 `false` 复位 —— 超时兜底是**异常路径**，不是主路径。
func set_thinking(agent_id: String, thinking: bool) -> void:
	if thinking:
		if not _thinking:
			# 新的一轮：重置计时（不重置累计超时次数 —— 那是历史事实）
			_elapsed = 0.0
			_warned = false
		_thinking = true
	else:
		_thinking = false
		_elapsed = 0.0
		_warned = false


## 每帧推进（按 delta 累加，**帧率无关**，不起 Timer）。
##
## 返回 true 表示**本次调用触发了超时兜底**（验收据此数触发次数）。
func tick(agent_id: String, delta: float) -> bool:
	if not _thinking:
		return false
	if delta > 0.0:
		_elapsed += delta
	if _elapsed >= PresentationConfig.THINKING_TIMEOUT_SEC:
		if not _warned:
			_warned = true
			_timeout_count += 1
			# 🔴 留痕：**报警与记录在同一处** —— 见 _report() 头注释为什么合并。
			_report(agent_id)
		# 复位（无论本轮是否已报过 —— 报了也要复位，否则 UI 永久残留）
		_thinking = false
		_elapsed = 0.0
		return true
	return false


## 发出超时报警并记录。
##
## 🔴 **为什么把 `push_warning` 与 `_warn_count`/`_last_warning` 写在一个方法里**
##    （2026-10-02 反向验证 B 暴露的问题）：
##    初版把 `_warn_count += 1` 与 `push_warning(...)` 分成两条独立语句，
##    结果**把 `push_warning` 删掉后断言照样全绿** —— 因为断言读的是我们自己的
##    计数器，与"warning 到底发没发"无关 = **用计数器替代了事实**（假绿形态⑤）。
##    现在两者在同一处紧邻；另有源码级正证断言把 `push_warning(` 的存在钉死
##    （`verify_presentation_checks.gd` 的 ⑫）。
func _report(agent_id: String) -> void:
	var msg: String = ("ThinkingBadge：agent %s 的「思考中」已持续 %.1f 秒未收到 "
		+ "agent_thinking(false)（阈值 %.1f 秒）—— 已自行复位。"
		+ "这通常意味着 M3 漏发了失败回调，请排查。") % [
			agent_id, _elapsed, PresentationConfig.THINKING_TIMEOUT_SEC]
	push_warning(msg)
	_last_warning = msg
	_warn_count += 1


## 强制复位（不报警、不计超时）。用于「居民从快照里消失」等场景。
func clear() -> void:
	_thinking = false
	_elapsed = 0.0
	_warned = false


# ============================================================
# 查询
# ============================================================

func is_thinking() -> bool:
	return _thinking


func elapsed() -> float:
	return _elapsed


func timeout_count() -> int:
	return _timeout_count


func warn_count() -> int:
	return _warn_count


func last_warning() -> String:
	return _last_warning
