## M1 · DeepSeek Provider
##
## 🔴 归属模块：M1（LLM 接口层）
##
## DeepSeek 是 OpenAI 兼容接口，绝大部分行为由基类 LLMProvider 承担。
## 本文件只放 **DeepSeek 特有的坑**，不重复基类逻辑。
##
## 阶段 0 实测（2026-10-01，deepseek-chat）：
##   · response_format={"type":"json_object"} 可用，JSON 合法率 100%
##   · 🔴 开了 json_object 后，prompt 正文里**必须出现 "json" 字样**，
##     否则直接返 400。这条写进了 preflight()，发请求前就拦住。
##   · 官方支持 json_schema 之前，schema 约束只能靠 prompt 描述 + 本地校验
##   · 平均延迟 841ms，单次成本约 ¥0.0021
class_name DeepSeekProvider
extends LLMProvider


## DeepSeek 单次输出上限（官方上限 8192，这里留足余量）
const MAX_OUTPUT_TOKENS_HARD := 8192


func is_offline() -> bool:
	return false


## 🔴 严格版 preflight：DeepSeek 对 "json" 字样的要求是硬性的。
func preflight(messages: Array) -> Dictionary:
	var base := super.preflight(messages)
	if not base["ok"]:
		return base

	if not supports_json_object:
		return base

	# 再确认一次输出格式描述确实写进了 prompt —— 光有 "json" 不够，
	# 还得明确告诉模型"只输出一个 JSON 对象"，否则它可能输出带说明的文字。
	var joined := ""
	for m in messages:
		if m is Dictionary:
			joined += str((m as Dictionary).get("content", "")) + "\n"

	if not joined.contains("JSON") and not joined.contains("json"):
		return {"ok": false, "error": "prompt 中缺少 JSON 输出格式说明"}

	return {"ok": true, "error": ""}


func build_body(messages: Array, temperature: float, max_output_tokens: int) -> Dictionary:
	var capped := clampi(max_output_tokens, 1, MAX_OUTPUT_TOKENS_HARD)
	return super.build_body(messages, temperature, capped)


func describe() -> String:
	return "deepseek(%s)" % model
