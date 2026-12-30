## M1 · JSON 强校验器
##
## 🔴 归属模块：M1（LLM 接口层）
##
## 五步走（对应 docs/模块划分与并行开发.md M1 核心功能 #3）：
##   ① 剥围栏   模型偶尔会把 JSON 包在 ``` 里
##   ② parse    是否合法 JSON
##   ③ 字段     必填字段是否齐全
##   ④ 类型     字段类型对不对（int/float/string/bool/array/object）
##   ⑤ 白名单   枚举是否越界、数值是否超范围
##
## 🔴 本类**完全由 schema 驱动**，不硬编码任何游戏字段名。
##    唯一一条例外是"talk_to 要有 dialogue"—— 它不是 M1 发明的业务知识，
##    而是契约冻结的派生规则（ContractTypes.ACTIONS_REQUIRING_DIALOGUE）。
##    可以用 opts.enforce_contract_dialogue_rule = false 关掉。
##
## 返回结构（与 docs/契约/接口定义.md §4 的 validate_output 对齐，
## warnings 为增量字段，不影响契约）：
##   { ok: bool, data: Dictionary, error: String, reason: String, warnings: Array }
##   reason 取值来自 ContractTypes.FAIL_REASONS："invalid_json" | "schema_mismatch"
class_name JSONValidator
extends RefCounted


static var _fence_re: RegEx = null


static func _fence() -> RegEx:
	if _fence_re == null:
		# 匹配 ```json ... ``` / ``` ... ```，允许围栏前后有别的字
		_fence_re = RegEx.create_from_string("```[A-Za-z]*\\s*([\\s\\S]*?)```")
	return _fence_re


# ============================================================
# ① 剥围栏
# ============================================================

static func strip_fence(text: String) -> String:
	var t := text.strip_edges()
	var m := _fence().search(t)
	if m != null:
		var inner := m.get_string(1).strip_edges()
		if inner != "":
			return inner
	return t


# ============================================================
# 主校验
# ============================================================

static func validate(raw_text: String, schema: Dictionary, opts: Dictionary = {}) -> Dictionary:
	var out: Dictionary = {
		"ok": false,
		"data": {},
		"error": "",
		"reason": "",
		"warnings": [],
	}

	# ---- ① 剥围栏 ----
	var text := strip_fence(raw_text)
	if text == "":
		out["reason"] = "invalid_json"
		out["error"] = "输出为空"
		return out

	# ---- ② parse ----
	var parser := JSON.new()
	if parser.parse(text) != OK:
		out["reason"] = "invalid_json"
		out["error"] = "JSON 解析失败（第 %d 行）：%s ｜ 原文片段：%s%s" % [
			parser.get_error_line(),
			parser.get_error_message(),
			text.substr(0, 160),
			_fence_hint(text),
		]
		return out

	var parsed: Variant = parser.data
	if not (parsed is Dictionary):
		out["reason"] = "schema_mismatch"
		out["error"] = "顶层不是对象，实际是 %s" % type_string(typeof(parsed))
		return out

	var data: Dictionary = (parsed as Dictionary).duplicate(true)
	var warnings: Array = []

	# ---- ③ 必填字段 ----
	var required := _as_array(schema.get("required"))
	var missing: Array = []
	for raw_key in required:
		var key := str(raw_key)
		if not data.has(key):
			missing.append(key)
	if not missing.is_empty():
		out["reason"] = "schema_mismatch"
		out["error"] = "缺少必填字段: %s" % ", ".join(_to_str_array(missing))
		return out

	# ---- ④ 类型 ----
	var types := _as_dict(schema.get("types"))
	var errors: Array = []
	for raw_key in types.keys():
		var key := str(raw_key)
		if not data.has(key):
			continue
		var want := str(types[raw_key])
		var coerced := _coerce(key, data[key], want)
		if coerced["ok"]:
			data[key] = coerced["value"]
		else:
			errors.append(str(coerced["error"]))

	# ---- ⑤ 枚举 + 范围 ----
	var enums := _as_dict(schema.get("enums"))
	for raw_key in enums.keys():
		var key := str(raw_key)
		if not data.has(key):
			continue
		var allowed := _as_array(enums[raw_key])
		if allowed.is_empty():
			continue
		if not allowed.has(data[key]):
			errors.append("字段 %s 的值 %s 不在白名单 %s 内" % [
				key, JSON.stringify(data[key]), JSON.stringify(allowed)
			])

	var ranges := _as_dict(schema.get("ranges"))
	for raw_key in ranges.keys():
		var key := str(raw_key)
		if not data.has(key):
			continue
		var span := _as_array(ranges[raw_key])
		if span.size() < 2:
			continue
		var v: Variant = data[key]
		if not (v is int or v is float):
			continue
		var lo := float(span[0])
		var hi := float(span[1])
		if float(v) < lo or float(v) > hi:
			errors.append("字段 %s 的值 %s 超出范围 [%s, %s]" % [
				key, str(v), str(lo), str(hi)
			])

	# ---- ⑥ 契约派生规则：talk_to 必须有 dialogue ----
	if bool(opts.get("enforce_contract_dialogue_rule", true)):
		var action := str(data.get("action", ""))
		if ContractTypes.ACTIONS_REQUIRING_DIALOGUE.has(action):
			if str(data.get("dialogue", "")).strip_edges() == "":
				errors.append("action=%s 时 dialogue 不得为空" % action)

	if not errors.is_empty():
		out["reason"] = "schema_mismatch"
		out["error"] = "；".join(_to_str_array(errors))
		return out

	# ---- 额外字段：不判失败，只记 warning ----
	var known: Array = []
	known.append_array(required)
	known.append_array(types.keys())
	known.append_array(enums.keys())
	known.append_array(ranges.keys())
	for raw_key in data.keys():
		if not known.has(raw_key):
			warnings.append("schema 未声明的字段: %s" % str(raw_key))

	out["ok"] = true
	out["data"] = data
	out["warnings"] = warnings
	return out


# ============================================================
# 工具
# ============================================================

## 类型校验 + 能安全转换的顺手转掉。
## 返回 {ok: bool, value: Variant, error: String}
##
## 🔴 关于 float → int：JSON 没有整型概念，模型返回 6 还是 6.0 我们无法控制。
##    只要数值本身是整数就接受 —— 这不是放水，是处理 JSON 的客观限制。
static func _coerce(key: String, value: Variant, want: String) -> Dictionary:
	match want:
		"string":
			if value is String:
				return {"ok": true, "value": value, "error": ""}
		"int":
			if value is int:
				return {"ok": true, "value": value, "error": ""}
			if value is float and is_equal_approx(value, roundf(value)):
				return {"ok": true, "value": int(value), "error": ""}
		"float":
			if value is float:
				return {"ok": true, "value": value, "error": ""}
			if value is int:
				return {"ok": true, "value": float(value), "error": ""}
		"bool":
			if value is bool:
				return {"ok": true, "value": value, "error": ""}
		"array":
			if value is Array:
				return {"ok": true, "value": value, "error": ""}
		"object":
			if value is Dictionary:
				return {"ok": true, "value": value, "error": ""}
		_:
			# 未知类型要求 —— 配置写错了，不是模型的错
			return {
				"ok": false,
				"value": null,
				"error": "schema 声明的类型 '%s' 不受支持（字段 %s）" % [want, key],
			}

	return {
		"ok": false,
		"value": null,
		"error": "字段 %s 类型错误：期望 %s，实际 %s" % [
			key, want, type_string(typeof(value))
		],
	}


## 模型偶尔会把 JSON 的引号写成中文全角引号，导致 parse 失败。
## 这类错误光看报错信息很难反应过来，加一句提示。
static func _fence_hint(text: String) -> String:
	if text.contains("“") or text.contains("”"):
		return "  ｜ 提示：检测到中文全角引号，模型可能把 JSON 的 \" 写成了 “ ”"
	return ""


static func _as_array(v: Variant) -> Array:
	if v is Array:
		return v
	return []


static func _as_dict(v: Variant) -> Dictionary:
	if v is Dictionary:
		return v
	return {}


static func _to_str_array(arr: Array) -> PackedStringArray:
	var out := PackedStringArray()
	for v in arr:
		out.append(str(v))
	return out
