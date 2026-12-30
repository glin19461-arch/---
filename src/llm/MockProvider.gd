## M1 · Mock Provider —— 离线假数据 + 故障注入
##
## 🔴 归属模块：M1（LLM 接口层）
##
## 存在的意义（见 docs/模块划分与并行开发.md 开篇"三条铁律"第 3 条）：
##   Mock 不是"有空再做"的边角料，是并行开发的燃料。
##   M3 要测降级路径、M4 要调界面，都不能等真 API。
##
## 两个用途：
##   1. 零成本跑通链路 —— 不花钱、不怕断网、跑得飞快
##   2. **注入故障** —— 这是关键。正常返回的 Mock 谁都写得出来，
##      真正值钱的是"能稳定复现坏情况"：非法 JSON、schema 不符、超时、500。
##      M3 的兜底逻辑必须靠它才能测。
##
## 🔴 本类不含游戏业务语义 —— 返回值是**从 schema 推出来的**，不是硬编码的。
##    这样换 schema 也不用改 Mock。
class_name MockProvider
extends LLMProvider


const FAULT_NONE := ""
const FAULT_INVALID_JSON := "invalid_json"
const FAULT_SCHEMA_MISMATCH := "schema_mismatch"
const FAULT_HTTP_500 := "http_error"
const FAULT_TIMEOUT := "timeout"

## 当前注入的故障类型。"" 表示正常返回。
var fault_mode: String = FAULT_NONE

## 还要故障几次。<=0 时恢复正常返回。
var fault_remaining: int = 0

## 每次调用是否轮换枚举值。
## false（默认）= 永远返回枚举第一个值，便于写断言。
## true = 每次都换一个，便于 M4 观察不同动作的表现。
var enum_rotation: bool = false

var _call_count: int = 0


func is_offline() -> bool:
	return true


func is_available() -> bool:
	return true


# ============================================================
# 故障注入
# ============================================================

## 注入故障。
##   mode  : FAULT_* 之一
##   times : 故障次数。> 0 → 只故障这么多次；<= 0 → 一直故障（写成 -1 更直观）
func set_fault(mode: String, times: int = 1) -> void:
	fault_mode = mode
	fault_remaining = times if times > 0 else -1


func clear_fault() -> void:
	fault_mode = FAULT_NONE
	fault_remaining = 0


## 取一次故障。返回 "" 表示这次正常。
##
## 🔴 这里曾经写错过：只要 fault_mode != "" 就一直返回故障，
##    不管次数有没有用完。结果"注入 1 次故障"变成了"永远故障"，
##    重试测试全部误判。别再把 fault_remaining 的判断省掉了。
func _take_fault() -> String:
	if fault_mode == FAULT_NONE:
		return ""
	if fault_remaining < 0:
		return fault_mode          # 负数 = 一直故障
	if fault_remaining == 0:
		return ""                  # 次数用完 = 恢复正常
	fault_remaining -= 1
	return fault_mode


# ============================================================
# 离线响应
# ============================================================

## 产生一次"离线调用"的结果。
## 返回 {transport_reason, http_code, body_text}
##   transport_reason != "" 表示根本没走到 HTTP 层（超时 / 连接失败）
func make_offline_call(messages: Array, schema: Dictionary) -> Dictionary:
	_call_count += 1

	var fault := _take_fault()

	if fault == FAULT_TIMEOUT:
		return {
			"transport_reason": "timeout",
			"http_code": 0,
			"body_text": "",
			"note": "mock 注入：超时（按策略不重试）",
		}

	if fault == FAULT_HTTP_500:
		return {
			"transport_reason": "",
			"http_code": 500,
			"body_text": json_error_body(500, "mock 注入：服务端 500"),
			"note": "mock 注入：5xx（按策略会重试）",
		}

	var content := ""
	var note := "mock 正常返回"

	match fault:
		FAULT_INVALID_JSON:
			# 故意不是合法 JSON —— 模型偶尔会输出"抱歉，我不能…"这种废话
			content = "抱歉，我现在没法按这个格式回答你。"
			note = "mock 注入：非法 JSON"
		FAULT_SCHEMA_MISMATCH:
			# 合法 JSON，但字段/枚举全错 —— 比非法 JSON 更难发现的一类问题
			var bad: Dictionary = {
				"thought": "随便想想",
				"action": "fly_to_moon",
				"target": "nowhere",
				"dialogue": "",
				"importance": 99,
			}
			content = JSON.stringify(bad)
			note = "mock 注入：schema 不符（枚举越界 + 字段越界）"
		_:
			content = JSON.stringify(build_payload(schema), "", false)

	var usage_in := 120 + _call_count
	var usage_out := maxi(8, content.length() / 3)

	return {
		"transport_reason": "",
		"http_code": 200,
		"body_text": JSON.stringify({
			"choices": [{"message": {"content": content}}],
			"usage": {"prompt_tokens": usage_in, "completion_tokens": usage_out},
		}, "", false),
		"note": note,
	}


# ============================================================
# 按 schema 造合法数据
# ============================================================

## 从 schema 推一个必然通过校验的对象。
## 优先用 schema.example（那是 M3 提供的完整样例）；没有就按 types/enums/ranges 合成。
func build_payload(schema: Dictionary) -> Dictionary:
	var payload: Dictionary = {}
	if schema.get("example") is Dictionary:
		var ex: Dictionary = schema["example"]
		if not ex.is_empty():
			payload = ex.duplicate(true)

	if payload.is_empty():
		payload = synthesize_from_schema(schema)

	# 开启轮换时，枚举字段按调用次数逐个换值 —— 让 M4 能看到不同动作的表现
	if enum_rotation and schema.get("enums") is Dictionary:
		var enums: Dictionary = schema["enums"]
		for raw_key in enums.keys():
			var key := str(raw_key)
			var allowed: Variant = enums[raw_key]
			if allowed is Array and (allowed as Array).size() > 0:
				var pool: Array = allowed
				payload[key] = pool[_call_count % pool.size()]

	return payload


## 按 schema 的 required / types / enums / ranges 合成对象。
static func synthesize_from_schema(schema: Dictionary) -> Dictionary:
	var required: Array = []
	if schema.get("required") is Array:
		required = schema["required"]

	var types: Dictionary = {}
	if schema.get("types") is Dictionary:
		types = schema["types"]

	var enums: Dictionary = {}
	if schema.get("enums") is Dictionary:
		enums = schema["enums"]

	var ranges: Dictionary = {}
	if schema.get("ranges") is Dictionary:
		ranges = schema["ranges"]

	var out: Dictionary = {}
	for raw_key in required:
		var key := str(raw_key)

		# 枚举字段优先取枚举值 —— 这样必然落在白名单内
		if enums.get(key) is Array and (enums[key] as Array).size() > 0:
			out[key] = (enums[key] as Array)[0]
			continue

		var t := str(types.get(key, "string"))
		match t:
			"int":
				out[key] = _range_lo(ranges.get(key))
			"float":
				out[key] = float(_range_lo(ranges.get(key)))
			"bool":
				out[key] = false
			"array":
				out[key] = []
			"object":
				out[key] = {}
			_:
				out[key] = "mock"
	return out


static func _range_lo(spec: Variant) -> int:
	if spec is Array and (spec as Array).size() >= 1:
		return int((spec as Array)[0])
	return 0


static func json_error_body(code: int, message: String) -> String:
	return JSON.stringify({
		"error": {"code": code, "message": message, "type": "mock_error"},
	}, "", false)
