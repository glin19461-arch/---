## 契约 · I-LLM 接口（M1 LLM 接入层提供）
##
## 契约版本：v1.0（冻结于 2026-10-01）
##
## 🔴 除主对话外，任何对话不得修改本文件。
## 完整说明见 docs/契约/接口定义.md §4，数据结构见 docs/契约/数据结构.md §4 §5。
##
## 提供方：M1 LLM 接入层（LLMGateway，建议注册为 autoload）
## 消费方：M3 Agent 认知层
##
## 设计约束（两条硬性）：
##   1. 🔴 本层不含任何游戏业务语义 —— 不认识"居民""日程""好感度"
##      它只看到一个有序的文本块数组 + 一个 JSON schema
##   2. 🔴 不决定何时调用（触发判断属 M3），不组装 prompt（属 M3），不写记忆（属 M3）
##
## M1 唯一需要"理解"的规则：trim_priority 语义
##   0 = 永不截断
##   数字越大越先被裁
##
## 继承说明：本类继承 Node，以便 M1 的实现可作为 Godot autoload 注册。
class_name ILlm
extends Node


# ============================================================
# 核心请求
# ============================================================

## 发起异步请求，**立即返回** request_id（> 0）。
## 返回 0 表示被拒（配额耗尽 / 预算超限），此时会同步发出相应信号。
##
## prompt_pack：M3 组装好的 prompt，结构见 docs/契约/数据结构.md §4
## schema：期望的输出 JSON schema，结构见 docs/契约/数据结构.md §5.1
## meta：{
##     "agent_id":  String,   # 必填。配额记账 + 日志分类
##     "call_type": String,   # 必填。日志分类。M1 **不解释**它的业务含义
##     "tick":      int,      # 可选。调用发生时的世界 tick，写进调用日志供审计
##     "day":       int,      # 可选。调用发生的游戏日，写进调用日志供审计
## }
##   🔴 M1 把 tick / day **原样透传**到 data/logs/llm_calls.jsonl，不做换算、不做解释。
##      缺省（没给）时日志里写 -1。
##   🔴 M1 **不得自己去取** tick / day —— 本层是 L1（最底层），
##      按四层架构规则无权反向访问 L3 世界状态。这两个值只能由调用方（M3）给出。
##      为什么日志里需要它们：成本审计与涌现验收是按**游戏日**统计的（见 MANUAL 附录 C.1），
##      只有现实时间戳（ts / unix）对不上账。
##
## 🔴 本方法必须立即返回，不得阻塞等待 HTTP。
func request(prompt_pack: Dictionary, schema: Dictionary, meta: Dictionary) -> int:
	push_error("ILlm.request() 未实现")
	return 0


## 估算 prompt_pack 的输入 token 数。
## 🔴 M3 必须在 request() 之前调用并据此裁剪 —— 不要等超限再处理，那时钱已经花了。
func estimate_tokens(prompt_pack: Dictionary) -> int:
	push_error("ILlm.estimate_tokens() 未实现")
	return 0


## 校验原始输出文本，返回 {"ok": bool, "data": Dictionary, "error": String}
## 正常流程由 M1 内部调用；本方法公开是供 M3 在调试时单独验证。
func validate_output(raw_text: String, schema: Dictionary) -> Dictionary:
	push_error("ILlm.validate_output() 未实现")
	return {"ok": false, "data": {}, "error": "未实现"}


# ============================================================
# 配置与配额
# ============================================================

## 切换模型服务商："deepseek" | "doubao" | "qwen" | "mock"
## 名字不存在时忽略并打 WARNING。
func set_provider(provider_name: String) -> void:
	push_error("ILlm.set_provider() 未实现")


## 当前服务商名
func get_active_provider() -> String:
	push_error("ILlm.get_active_provider() 未实现")
	return ""


## {"remaining": int, "window_reset_in_sec": int, "max_per_hour": int}
func get_quota_state(agent_id: String) -> Dictionary:
	push_error("ILlm.get_quota_state() 未实现")
	return {}


## 重置全部居民的令牌桶（仅调试用）
func reset_all_quota() -> void:
	push_error("ILlm.reset_all_quota() 未实现")


## 当日累计成本（元）
func get_daily_cost() -> float:
	push_error("ILlm.get_daily_cost() 未实现")
	return 0.0


## {"calls": int, "tokens_in": int, "tokens_out": int, "cost": float, "errors": int}
func get_daily_stats() -> Dictionary:
	push_error("ILlm.get_daily_stats() 未实现")
	return {}


# ============================================================
# 回调信号
# ============================================================

## 请求成功（含重试后成功）时发出。
## result 结构见 docs/契约/数据结构.md §5.3
signal request_completed(request_id: int, result: Dictionary)

## 全部重试失败后发出。**也包括"压根没发出去就被拒"的情况。**
## reason 取值同 ContractTypes.FAIL_REASONS，分两组：
##   已发出（模型/网络层）："timeout" | "http_error" | "invalid_json" | "schema_mismatch"
##   未发出（本地门禁层）："quota" | "budget" | "provider_unavailable" | "invalid_prompt"
##
## 🔴 这两组的区别很重要：前一组说明供应商那侧有问题，后一组说明我们自己的配置/配额有问题。
## 🔴 M3 收到后必须走本地兜底动作，不得让玩家看到报错。
signal request_failed(request_id: int, reason: String, attempts: int)

## 某居民令牌桶耗尽时发出。M3 应降级走本地规则。
signal quota_exceeded(agent_id: String)

## 当日成本超阈值时发出。M2 收到后切离线模式。
signal cost_threshold_reached(daily_cost: float)
