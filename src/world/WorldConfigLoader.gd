## M2 · 配置文件读取
##
## 🔴 归属模块：M2（世界状态层）
##
## 职责：把 config/*.json 读成 Dictionary，并做三件必须做的事：
##   1. **剥掉 `_` 前缀键** —— 本项目用 `_doc` / `_note` 之类的键当注释，
##      不过滤掉就会把注释当成数据（契约 数据结构.md §15.1 的通用约定）。
##   2. **数值强转** —— Godot 的 JSON.parse_string() 把**所有数字解析成 float**，
##      即使原文写的是 `6`。所以取 int 的地方一律走 as_int()，不能直接强转。
##   3. **类型兜底** —— 字段缺失时给默认值，别把 null 顺着传下去。
##
## 🔴 为什么不直接用 LLMGateway.read_config()：
##    LLMGateway 是 L1。M2 在 L3，依赖只能单向向下 —— L3 去调 L1 是反向依赖。
##    而且 M2 的硬约束是"不知道 LLM 存在"，代码里连 LLMGateway 这个名字都不该出现。
##    所以这里自带一份读取逻辑（M6 的 EventLogReader 也是同样理由自带了一份）。
##
## 不持有状态，全部 static。
class_name WorldConfigLoader
extends RefCounted


const WORLD_CONFIG_PATH := "res://config/world_config.json"
const PLACES_CONFIG_PATH := "res://config/places.json"
const AGENTS_CONFIG_PATH := "res://config/agents_config.json"
const SEEDS_CONFIG_PATH := "res://config/seed_events.json"


# ============================================================
# 读文件
# ============================================================

## 读 + 剥 `_` 键。文件不存在或解析失败时返回 {} 并打 warning（不崩）。
static func load_config(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_warning("WorldConfigLoader: 打不开配置 %s（错误码 %d）" % [path, FileAccess.get_open_error()])
		return {}
	var text := f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(text)
	if parsed == null:
		push_warning("WorldConfigLoader: 配置 %s 不是合法 JSON" % path)
		return {}
	if not (parsed is Dictionary):
		push_warning("WorldConfigLoader: 配置 %s 顶层不是对象" % path)
		return {}
	var stripped: Variant = strip_underscore_keys(parsed)
	if not (stripped is Dictionary):
		return {}
	return stripped


## 递归剥掉所有以 `_` 开头的键。这是本项目全部 config/*.json 的通用约定。
static func strip_underscore_keys(v: Variant) -> Variant:
	if v is Dictionary:
		var src: Dictionary = v
		var out: Dictionary = {}
		for k in src.keys():
			if str(k).begins_with("_"):
				continue
			out[str(k)] = strip_underscore_keys(src[k])
		return out
	if v is Array:
		var src_arr: Array = v
		var out_arr: Array = []
		for item in src_arr:
			out_arr.append(strip_underscore_keys(item))
		return out_arr
	return v


static func load_world_config() -> Dictionary:
	return load_config(WORLD_CONFIG_PATH)


static func load_places() -> Dictionary:
	return load_config(PLACES_CONFIG_PATH)


static func load_agents() -> Dictionary:
	return load_config(AGENTS_CONFIG_PATH)


static func load_seeds() -> Dictionary:
	return load_config(SEEDS_CONFIG_PATH)


# ============================================================
# 类型强转（JSON 数字全是 float，别直接强转）
# ============================================================

static func as_int(v: Variant, default_value: int) -> int:
	if v is int:
		return int(v)
	if v is float:
		return int(round(float(v)))
	if v is String:
		var s: String = str(v)
		if s.is_valid_int():
			return int(s)
		if s.is_valid_float():
			return int(round(float(s)))
	return default_value


static func as_float(v: Variant, default_value: float) -> float:
	if v is float:
		return float(v)
	if v is int:
		return float(int(v))
	if v is String:
		var s: String = str(v)
		if s.is_valid_float():
			return float(s)
	return default_value


static func as_string(v: Variant, default_value: String) -> String:
	if v is String:
		return str(v)
	if v == null:
		return default_value
	if v is Array or v is Dictionary:
		return default_value
	return str(v)


static func as_array(v: Variant) -> Array:
	if v is Array:
		return v
	return []


static func as_dict(v: Variant) -> Dictionary:
	if v is Dictionary:
		return v
	return {}


## 把 [x, y] / [x, y, w, h] 之类的 JSON 数组转成 int 数组。
## 不做长度校验 —— 调用方自己判断长度够不够。
static func as_int_array(v: Variant) -> Array:
	var out: Array = []
	for item in as_array(v):
		out.append(as_int(item, 0))
	return out


static func clamp_int(v: int, lo: int, hi: int) -> int:
	return clampi(v, lo, hi)
