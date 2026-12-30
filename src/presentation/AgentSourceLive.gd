## M4 · Agent 接线点的**真源适配器**（M3 就位后的实现）
##
## 🔴 归属模块：M4（表现层）
##
## ============================================================================
## 它是什么
## ============================================================================
##
## `AgentSource.gd:17-18` 早就预告了这一步：
##     「v1 用 `MockAgentSource`…… **M3 就位后换成真 `IAgent` 集合的适配器，
##       M4 其余代码一行不改**」
## 本文件就是那个"真 `IAgent` 集合的适配器"。
##
## 它接住一组 `IAgent`（**契约类型**），把它们的两个信号**原样转发**成 `AgentSource` 的信号：
##     IAgent.agent_thinking(agent_id, thinking)  →  AgentSource.agent_thinking(agent_id, thinking)
##     IAgent.agent_spoke(agent_id, event)        →  AgentSource.agent_spoke(agent_id, event)
## 两个信号的**名字与签名完全一致** ⇒ 转发是 1:1 直通，不做任何转换。
##
## ============================================================================
## 🔴 依赖纪律（`docs/装配缺口-裁决.md` §三·问题 2）
## ============================================================================
##
## M4 **只允许看见 `IAgent`**（契约明写"消费方：M4 表现层"）。
##   · 本文件**不得出现 `AgentManager` 字样**；
##   · 不得读 M3 任何私有字段、不得调 `AgentRuntime.get_manager()`。
## 跨模块耦合全部收在 M0 的 `AgentRuntime` 这一个文件里。
## 附带好处：将来 `AgentManager` 换实现（改名 / 换类），**M4 一行不用改**。
##
## ⚠️ 本类继承 `RefCounted`（同 `AgentSource`）—— 它**不是 Node**，不挂场景树。
class_name AgentSourceLive
extends AgentSource


## 已绑定的 agent（元素为 `IAgent`，已过滤非 IAgent 的输入）
var _agents: Array = []

## 已绑定的 id（顺序 = `bind()` 传入顺序，**稳定**）
var _ids: PackedStringArray = PackedStringArray()


# ============================================================
# 绑定 / 解绑
# ============================================================

## 绑定一组 `IAgent`。**幂等**：重复 `bind` 会**先断开上一批**，再连新的。
##
## 🔴 为什么必须先断后连（**真实语义，已由反向验证订正 —— 别信旧注释的因果**）：
##    它的作用是「**换绑时退掉不在新集合里的旧 agent**」（防"幽灵居民" ——
##    一个已下线的 agent 仍在被订阅，它的信号还能弹到画面上）。
##
##    ⚠️ **它 *不是* 用来防"重复订阅"的** —— 挡住重复订阅的是 `_connect_agent()` 里的
##    `is_connected` 守卫。证据（RV-M0-1，2026-10-03）：把 `_unbind_all()` 拆掉后，
##    「重复 bind 同一 agent 仍只回一次」**照样绿**；真正因此变红的是「换绑后旧 agent
##    不再被转发」那一条。⇒ **别把"先断后连"当成防重复订阅的理由。**
##
## 🔴 非 `IAgent` 元素**被过滤掉**（契约类型校验）——
##    防"传错东西静默半成功"：宁可少一个 id，也不要一个不是 agent 的东西进来。
func bind(agents: Array) -> void:
	_unbind_all()
	var kept: Array = []
	var ids := PackedStringArray()
	for a in agents:
		if a is IAgent:
			kept.append(a)
			# 用 call() 而不是直接调 —— 避免"静态类型是 Variant 时的方法解析"意外
			ids.append(str(a.call("get_agent_id")))
	_agents = kept
	_ids = ids
	for a in _agents:
		_connect_agent(a)


## 解绑全部（验收 / 换源用）。`bind([])` 等价。
func unbind() -> void:
	_unbind_all()
	_agents = []
	_ids = PackedStringArray()


# ============================================================
# AgentSource 接口
# ============================================================

func all_ids() -> PackedStringArray:
	return _ids


func is_ready() -> bool:
	# 有 agent 就算就绪（不需要探测 M3 内部状态 —— 拿到实例就说明它已建好）
	return not _agents.is_empty()


# ============================================================
# 内部
# ============================================================

func _unbind_all() -> void:
	for a in _agents:
		if a == null or not is_instance_valid(a):
			continue
		if not (a is IAgent):
			continue
		if a.is_connected("agent_thinking", _on_agent_thinking):
			a.disconnect("agent_thinking", _on_agent_thinking)
		if a.is_connected("agent_spoke", _on_agent_spoke):
			a.disconnect("agent_spoke", _on_agent_spoke)


func _connect_agent(a: Object) -> void:
	if a == null or not is_instance_valid(a):
		return
	if not a.is_connected("agent_thinking", _on_agent_thinking):
		a.connect("agent_thinking", _on_agent_thinking)
	if not a.is_connected("agent_spoke", _on_agent_spoke):
		a.connect("agent_spoke", _on_agent_spoke)


## 转发「思考中」。签名与 `IAgent.agent_thinking` 一致 ⇒ 直通。
func _on_agent_thinking(agent_id: String, thinking: bool) -> void:
	agent_thinking.emit(agent_id, thinking)


## 转发「说话」。event 与 `EventRecord` 同构，**原样透传**
## （不复制、不补字段、不改键 —— 显示层要看到的必须就是 M3 给的那份）。
func _on_agent_spoke(agent_id: String, event: Dictionary) -> void:
	agent_spoke.emit(agent_id, event)
