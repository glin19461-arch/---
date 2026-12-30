## 契约 · I-Agent 接口（M3 Agent 认知层提供）
##
## 契约版本：v1.0（冻结于 2026-10-01）
##
## 🔴 除主对话外，任何对话不得修改本文件。
## 完整说明见 docs/契约/接口定义.md §3，数据结构见 docs/契约/数据结构.md §9。
##
## 提供方：M3 Agent 认知层（ResidentAgent，每个居民一个实例）
## 消费方：M4 表现层
##
## 设计约束（三条硬性）：
##   1. 🔴 本层不接触 Godot 节点（不碰 Node / Scene）
##   2. 🔴 本层不直接发 HTTP —— 一律经 ILlm
##   3. 🔴 本层不直接改世界状态 —— 一律经 IWorld.submit_intent
##
## 继承说明：本类继承 RefCounted（不是 Node）。
## 居民"大脑"应当是纯数据对象，不挂在场景树上 —— 这是上面第 1 条约束的落地形式。
class_name IAgent
extends RefCounted


# ============================================================
# 生命周期
# ============================================================

## 初始化。
## config：该居民的人设与初始状态，结构见 docs/契约/数据结构.md §8
## world：IWorld 的实现实例（本层只通过它读写世界）
func setup(config: Dictionary, world: IWorld) -> void:
	push_error("IAgent.setup() 未实现")


## 每 tick 调用。内部流程：
##   判断是否该行动 → 产出 Intent → 经 IWorld.submit_intent 提交
##
## 🔴 此方法必须**立即返回**，不得阻塞等待 LLM。
##    发起 LLM 请求后立即返回，结果通过 ILlm.request_completed 回调处理。
func on_tick(tick: int) -> void:
	push_error("IAgent.on_tick() 未实现")


## 🔴 W-C83（2026-10-27）：**跨天钩子** —— 由 `AgentManager` 检测到 `day` 变化时调一次。
##
## 默认空实现（不是每个 agent 都需要按天做事）；`ResidentAgent` 用它做：
##   ① 记忆巩固（衰减/遗忘/削顶）② 灵魂状态向基线回归。
##
## 🔴 为什么放在这里而不是 M2 的 `_rollover_day`：这两件事都是**认知层内部**的，
##    世界层不该知道"记忆怎么衰减"（与「M2 不知道 LLM」同一条边界）。
func on_new_day(_day: int) -> void:
	pass


# ============================================================
# 外部输入
# ============================================================

## 收到其他居民的对话。对应触发规则 **T8_addressed**（2026-10-03 M0 新增）。
##
## 🔴 调用时机以 `src/contract/IWorld.gd` 为准：M2 落成对话后**只广播事件**
##    （`event_committed`，`event_type == "dialogue"`，`actor` = 说话者、`target` = 听众、
##     `content` = 说的话）—— **M2 不直接调用本方法**。
##    **谁订阅、路由到哪个 agent，是 M3 自己的职责**（与 T1 同一订阅模型）。
##
## ⚠️ **实现路径的裁决（2026-10-03 M0，见 接口定义.md §8.4）**：M3 **不直接调本方法**，
##    而是把 dialogue 事件 `push_event()` 喂进**听众**的感知流，由 `TriggerJudge.judge_t8`
##    在下一 tick 命中 ⇒ `context.event_id` 带出说话者那条事件的 id ⇒ 复用 T1 那条已验证的
##    `caused_by` 管道。**本方法因此仍是空实现**（契约先定形，若未来改走直接调用则按此签名）。
##
## `source_event_id` —— 说话者那条对话在 M2 落成的 `EventRecord.event_id`。
##    用途：居民**因听到它而生的回应**，其 `caused_by` 必须指向它
##    （`docs/契约/日志schema.md` §3.1 第 2 行）。
##    默认 `""`（= 上游没给 ⇒ 按链根处理，行为与从前一致）。
func receive_dialogue(from_agent_id: String, text: String, source_event_id: String = "") -> void:
	push_error("IAgent.receive_dialogue() 未实现")


## 收到玩家的对话。对应触发规则 T1。
##
## 🔴 调用时机以 `src/contract/IWorld.gd` 为准：M4 → `M2.submit_player_input()` → M2 广播
##    `player_input_received` → **M3 订阅后自行调用本方法**（M2 不直接调用）。
##    订阅环节目前**尚未接线**（`EventBus.player_input_received` 零订阅方）——见 M3 第 5 步。
##
## 🔴 内部必走 LLM，不得查表返回固定回应。
##    居民的回应必须基于其自身人设（含底线条款）自由生成 —— 这是"完全自由"的落地。
##
## `source_event_id` —— 🔴 2026-10-03（M0）：玩家那条对话在 M2 落成的 `EventRecord.event_id`。
##    用途：居民**因听到玩家的话而生的回应**，其 `caused_by` 必须指向它
##    （`docs/契约/日志schema.md` §3.1 第 2 行：「居民 A 说话，居民 B 因为听到而回应 ⇒ A 那次对话的 event_id」）。
##    ⚠️ **注意区分**：**玩家那条事件本身**是链根（`caused_by == ""`，§4.1），
##    而**居民这条回应**不是 —— 它因感知而生。
##    默认 `""`（老调用方可只传 1 参，行为与从前一致）。
func receive_player_dialogue(player_text: String, source_event_id: String = "") -> void:
	push_error("IAgent.receive_player_dialogue() 未实现")


# ============================================================
# 状态查询
# ============================================================

## M4 展示用。结构见 docs/契约/数据结构.md §9
func get_ui_state() -> Dictionary:
	push_error("IAgent.get_ui_state() 未实现")
	return {}


func get_agent_id() -> String:
	push_error("IAgent.get_agent_id() 未实现")
	return ""


func get_name() -> String:
	push_error("IAgent.get_name() 未实现")
	return ""


# ============================================================
# 信号
# ============================================================

## LLM 请求发出时 thinking = true；收到结果（成功或失败）时 thinking = false。
## M4 据此显示 / 隐藏"思考中…"占位。
## 延迟超过 3 秒时这个占位是必需的 —— 否则玩家会以为游戏卡死了。
signal agent_thinking(agent_id: String, thinking: bool)

## 居民说话时广播。
## event 与 IWorld.event_committed 携带的 EventRecord 一致，便于 M4 直接渲染气泡。
signal agent_spoke(agent_id: String, event: Dictionary)
