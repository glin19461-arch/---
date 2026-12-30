## M0 · Agent 运行时门面（Autoload 单例名：AgentRuntime）
##
## 🔴 归属模块：M0（装配层）—— 依 `docs/装配缺口-裁决.md` §一。
##    它跨 M1/M2/M3/M4 四个模块，故由装配方（M0）持有。
##
## 职责（**只有三件**）：
##   ① 创建并持有 M3 的 `AgentManager`（内部 `new()` + `build(GameState)`）
##   ② 驱动它（`start()` → 订阅 `GameState.tick_advanced`）
##   ③ 把它**适配给 M4**：暴露 `get_agents() -> Array[IAgent]`（**契约类型**）
##
## 🔴 **四层方向不得违反**：本类只向下依赖 M3（`AgentManager`）、M2（`GameState` 单例）、
##    M1（`LLMGateway` 单例）。**M4 只看见 `IAgent`，永远不该看见 `AgentManager`。**
##
## 🔴 **本文件不得声明 `class_name`** —— 与现有 4 个 autoload 一致
##    （`Autoload 单例名 AgentRuntime` 本身即是全局标识符，再多一个 class_name 会冲突）。
##
## ============================================================
## 🔴 两个刻意的实现选择（改动前先看这里）
## ============================================================
##
## ① **`_ready()` 什么都不做。**
##    autoload 在**所有**模式下都会 `_ready()`（**包括每一个验收脚本**）。
##    若在这里 `build()`+`start()`，则每次跑 M2/M3/M4 验收都会有 agent 在后台 tick，
##    可能经 `GameState.submit_intent` 写 `data/logs/` ⇒ **给别人的断言制造假红**。
##    ⇒ 想跑，**显式调 `start()`**（游戏主场景调；验收脚本按需调）。
##
## ② **默认不接 LLM。**
##    `llm_auto_attach = false`（默认）⇒ `ResidentAgent.llm_enabled` 保持 `false`
##    ⇒ **零调用、零成本**。🔴 为什么不能"有真 provider 就自动接"：
##    `config/llm_config.json` 的 `active_provider` **默认就是 `deepseek`**，
##    而 `attach_llm()` 会**顺带打开 `llm_enabled`** ⇒ 自动接 = **默认烧钱**。
##    ⇒ **花钱必须是显式动作**（`enable_llm()` 或把 `llm_auto_attach` 设 true）。
extends Node


## 🔴 花钱开关。默认 `false` ⇒ `start()` 不接 LLM ⇒ 零 LLM 调用。
var llm_auto_attach: bool = false

var _manager: AgentManager = null


# ============================================================
# 生命周期
# ============================================================

func _ready() -> void:
	# 🔴 刻意留空 —— 见文件头「实现选择 ①」。绝不在此处 build/start。
	pass


## 建 agent（若尚未建）并**开始订阅 tick**。**幂等**，可重复调。
func start() -> void:
	if _manager == null:
		_manager = AgentManager.new()
	if _manager.size() == 0:
		# 把世界（IWorld 的实现者 = GameState 单例）注入。
		# 注意：GameState 是 autoload，晚于本 autoload 也**没关系** —— 这里只是方法体内
		# 的运行时引用（不是编译期 const），且 autoload 全部先于主场景 _ready()。
		_manager.build(GameState)
	_manager.start()
	if llm_auto_attach:
		enable_llm()


## 退订（不销毁 agent）。供暂停 / 验收用。
func stop() -> void:
	if _manager != null:
		_manager.stop()


# ============================================================
# 查询（M4 表现层只该用这里的 `get_agents()`）
# ============================================================

## agent 是否已建好（= `start()` 已至少跑过一次）。
## ⚠️ **未 `start()` 时为 `false`，`get_agents()` 返回 `[]`** —— 这是有意的：
##    没跑就没有"活着的居民"，调用方不应拿到半成品。
func is_ready() -> bool:
	return _manager != null and _manager.size() > 0


## 🔴 **M4 的唯一入口**。返回 `IAgent`（契约类型）数组，**顺序稳定**（同 `get_agent_ids()`）。
## 未 `start()` / 世界无居民时返回 `[]`。
func get_agents() -> Array:
	var out: Array = []
	if _manager == null:
		return out
	for id in _manager.get_agent_ids():
		var a: IAgent = _manager.get_agent(str(id))
		if a != null:
			out.append(a)
	return out


func get_agent_ids() -> Array:
	if _manager == null:
		return []
	return _manager.get_agent_ids()


# ============================================================
# LLM 接线（🔴 花钱，必须显式）
# ============================================================

## 接上 LLM 通道。`llm` 省略时用 `LLMGateway` 单例。
## ⚠️ 这会打开所有 agent 的 `llm_enabled`（M3 侧行为）—— **接上即开始计费**，
##    请确认 `config/llm_config.json` 的 `active_provider` 是你想要的（要离线测链路就设 `mock`）。
func enable_llm(llm: ILlm = null) -> void:
	if _manager == null:
		_manager = AgentManager.new()
	var use: ILlm = llm if llm != null else LLMGateway
	_manager.attach_llm(use)


## 解开 LLM 关联（所有 agent 回到零调用）。
func disable_llm() -> void:
	if _manager != null:
		_manager.attach_llm(null)


# ============================================================
# 观测 / 验收（🔴 M0 用；模块侧请只用 get_agents()）
# ============================================================

## 成本闸门快照（HUD / 验收读它）。未就绪时返回 `{}`。
func cost_snapshot() -> Dictionary:
	if _manager == null:
		return {}
	return _manager.cost_snapshot()


## 🔴 **M0 验收/观测专用** —— 绕开契约拿到 M3 的 `AgentManager` 本体。
##    模块侧（尤其 M4）**不得**调它：那会让 `AgentManager` 概念漏进表现层。
func get_manager() -> AgentManager:
	return _manager
