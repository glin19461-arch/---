## M4 · Agent 接线点（M3 未开工时的占位抽象）
##
## 🔴 归属模块：M4（表现层）
##
## ============================================================================
## 为什么需要它
## ============================================================================
##
## M4 要订阅两个「在 IAgent 实例上」的信号（契约 §5.1）：
##     IAgent.agent_thinking(agent_id, thinking)   → 显示/隐藏「思考中…」
##     IAgent.agent_spoke(agent_id, event)         → 渲染对话气泡
##
## 但这两个信号**不在 EventBus 上** —— EventBus 只有 M2 的 6 个世界信号。
## 而 M3 未开工 → 当前没有任何 `IAgent` 实例可订。
##
## 所以需要一个**接线点**：M4 只依赖下面这个最小抽象，
##   · v1 用 `MockAgentSource`（本文件内）—— 可脚本化触发信号，供验收与联调；
##   · M3 就位后换成真 `IAgent` 集合的适配器，**M4 其余代码一行不改**。
##
## 🔴 这**不是**跨模块字段/接口变更 —— 它是 M4 内部的解耦措施，不新增任何契约。
class_name AgentSource
extends RefCounted


## 居民「开始/结束思考」。
## 🔴 这个占位是**必需的** —— LLM 延迟可能超过 3 秒，没有它玩家会以为游戏卡死。
signal agent_thinking(agent_id: String, thinking: bool)

## 居民说话。event 与 IWorld.event_committed 的 EventRecord 同构。
signal agent_spoke(agent_id: String, event: Dictionary)


## 已知的全部居民 id（顺序稳定）。可能为空（M3 未就位且未注入 Mock 时）。
func all_ids() -> PackedStringArray:
	return PackedStringArray()


## 是否已就绪（M3 已接入，或 Mock 已注入）。
func is_ready() -> bool:
	return false
