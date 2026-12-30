## M1 · LLM Provider —— 抽象基类（OpenAI 兼容实现）
##
## 🔴 归属模块：M1（LLM 接口层）
##
## 职责：
##   · 把 messages 组装成各家 API 的请求体（本基类实现 OpenAI 兼容格式）
##   · 解析 HTTP 响应，抽出正文与 token 用量，归类失败原因
##   · 判定某次失败是否值得重试
##   · 按 token 折算成本
##
## 🔴 本层不含任何游戏业务语义 —— 不认识"居民""日程""好感度"。
##    它只看到 messages 数组和一个 schema。
##
## 网络请求本身不在这里 —— HTTPRequest 是 Node，由 LLMGateway 持有请求池。
## 本类保持纯数据 + 纯函数，便于在 headless 下单独测试。
##
## 配置来源：config/llm_config.json 的 providers.<name> 段
class_name LLMProvider
extends RefCounted


# ============================================================
# 配置字段（由 setup() 从 config 灌入）
# ============================================================

var provider_name: String = ""
var base_url: String = ""
var chat_path: String = "/chat/completions"
var model: String = ""
var api_key_env: String = ""
var api_key: String = ""
var supports_json_object: bool = false
var supports_json_schema: bool = false

## 计价（元 / 百万 token）。🔴 放 config 不放代码 —— 官网调价时只改 JSON。
var price_in_per_mtok: float = 0.0
var price_out_per_mtok: float = 0.0


## 从 config/llm_config.json 的 providers.<name> 段装载配置。
func setup(p_name: String, cfg: Dictionary) -> void:
	provider_name = p_name
	base_url = str(cfg.get("base_url", "")).rstrip("/")
	chat_path = str(cfg.get("chat_path", "/chat/completions"))
	model = str(cfg.get("model", ""))
	api_key_env = str(cfg.get("api_key_env", ""))
	supports_json_object = bool(cfg.get("supports_json_object", false))
	supports_json_schema = bool(cfg.get("supports_json_schema", false))

	var pricing: Dictionary = {}
	if cfg.get("pricing") is Dictionary:
		pricing = cfg["pricing"]
	price_in_per_mtok = float(pricing.get("input_cny_per_mtok", 0.0))
	price_out_per_mtok = float(pricing.get("output_cny_per_mtok", 0.0))


# ============================================================
# 能力查询
# ============================================================

## true 表示不发网络请求（Mock）。LLMGateway 据此走离线分支。
func is_offline() -> bool:
	return false


## 配置是否足以发起真实请求。缺 Key / 缺 URL 时返回 false。
func is_available() -> bool:
	if is_offline():
		return true
	if base_url == "" or model == "":
		return false
	if api_key == "":
		return false
	return true


func describe() -> String:
	return "%s(%s%s)" % [provider_name, model, " / 离线" if is_offline() else ""]


# ============================================================
# 请求构造
# ============================================================

func build_url() -> String:
	return base_url + chat_path


func build_headers() -> PackedStringArray:
	return PackedStringArray([
		"Content-Type: application/json",
		"Authorization: Bearer " + api_key,
	])


func build_body(messages: Array, temperature: float, max_output_tokens: int) -> Dictionary:
	var body: Dictionary = {
		"model": model,
		"messages": messages,
		"temperature": temperature,
		"max_tokens": max_output_tokens,
		"stream": false,
	}
	if supports_json_object:
		body["response_format"] = {"type": "json_object"}
	return body


## 发出去之前的自检。
##
## 🔴 这里编码了阶段 0 踩到的坑：DeepSeek 开了 response_format=json_object 后，
##    如果 prompt 正文里没出现 "json" 字样，接口会直接返 400。
##    与其等 HTTP 层报错（花钱 + 慢），不如发之前拦住。
func preflight(messages: Array) -> Dictionary:
	if not supports_json_object:
		return {"ok": true, "error": ""}

	var joined := ""
	for m in messages:
		if m is Dictionary:
			joined += str((m as Dictionary).get("content", "")) + "\n"

	if not joined.to_lower().contains("json"):
		return {
			"ok": false,
			"error": "%s 开了 json_object 模式，但 prompt 正文里没有 'json' 字样（实测会返 400）" % provider_name,
		}
	return {"ok": true, "error": ""}


# ============================================================
# 响应解析
# ============================================================

## 解析 HTTP 响应。
## 返回 {ok, content, tokens:{in,out}, error, reason, http_status}
##
## reason 取值来自 ContractTypes.FAIL_REASONS：
##   "http_error"（含外层 JSON 坏掉、响应结构异常）| 其余由调用方补
func parse_http_response(http_code: int, body_text: String) -> Dictionary:
	var out: Dictionary = {
		"ok": false,
		"content": "",
		"tokens": {"in": 0, "out": 0},
		"error": "",
		"reason": "",
		"http_status": http_code,
	}

	if http_code <= 0:
		out["reason"] = "http_error"
		out["error"] = "transport: 没有拿到 HTTP 响应"
		return out

	if http_code >= 400:
		out["reason"] = "http_error"
		out["error"] = "http_error %d: %s" % [http_code, body_text.substr(0, 300)]
		return out

	var parser := JSON.new()
	if parser.parse(body_text) != OK:
		out["reason"] = "http_error"
		out["error"] = "外层响应不是合法 JSON: %s" % parser.get_error_message()
		return out

	var outer: Variant = parser.data
	if not (outer is Dictionary):
		out["reason"] = "http_error"
		out["error"] = "外层响应顶层不是对象"
		return out

	var outer_d: Dictionary = outer

	# token 用量：拿不到就算 0，不当作失败（有些网关不返回 usage）
	var usage: Dictionary = {}
	if outer_d.get("usage") is Dictionary:
		usage = outer_d["usage"]
	out["tokens"] = {
		"in": int(usage.get("prompt_tokens", 0)),
		"out": int(usage.get("completion_tokens", 0)),
	}

	# 正文：choices[0].message.content
	var content := ""
	var choices: Variant = outer_d.get("choices", [])
	if choices is Array and (choices as Array).size() > 0:
		var first: Variant = (choices as Array)[0]
		if first is Dictionary:
			var msg: Variant = (first as Dictionary).get("message", {})
			if msg is Dictionary:
				content = str((msg as Dictionary).get("content", ""))

	if content == "":
		out["reason"] = "http_error"
		out["error"] = "响应结构异常：choices[0].message.content 取不到内容"
		return out

	out["ok"] = true
	out["content"] = content
	return out


# ============================================================
# 重试判定
# ============================================================

## 这次失败值不值得重试。
##
## 策略（与 config/llm_config.json 的 _retry_note 一致）：
##   · 超时        → 不重试。重试等于再花一次配额赌网络，性价比差
##   · 400/401/403 → 不重试。请求本身有问题，重试还是同一个 400
##   · 429 / 5xx   → 重试。服务端限流或抖动，等一下就好了
##   · 连接层故障  → 重试
##   · JSON 不合法 / schema 不符 → 重试（重试时会往 prompt 里加纠正提示）
func is_retryable(reason: String, http_code: int) -> bool:
	match reason:
		"invalid_json", "schema_mismatch":
			return true
		"timeout":
			return false
		"http_error":
			if http_code == 429:
				return true
			if http_code >= 500:
				return true
			if http_code <= 0:
				return true
			return false
		_:
			return false


# ============================================================
# 成本
# ============================================================

func cost_of(tokens: Dictionary) -> float:
	var tin := float(tokens.get("in", 0))
	var tout := float(tokens.get("out", 0))
	return tin / 1000000.0 * price_in_per_mtok \
		+ tout / 1000000.0 * price_out_per_mtok
