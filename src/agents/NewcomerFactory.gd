## M3 · 新居民工厂（`W-C94` / P8-S3b）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）—— **纯逻辑**，不碰节点 / 不发 HTTP / 不读世界状态。
##
## 职责：把「LLM 生成的新人」与「预置候选池」统一成 `GameState.add_resident()` 要的 `def`，
##      并负责**生成一次、之后复用**的缓存读写。
##
## 🔴 为什么缓存写在 `user://` 而**不是** `config/`：
##    `config/` 是**只读配置**（随仓库走、会被 git 记录）。运行期往里写 = 污染工作树
##    （每次跑一次游戏就多出未提交改动）⇒ 缓存必须落在用户目录。
##
## 🔴 为什么本类不 new agent、不调用世界：
##    它只做**数据形状转换 + 本地文件**。加人仍由 `AgentManager` 调 `_world.add_resident()`
##    （M2 唯一入口）—— 这样"M2 不知道 LLM"这条红线不受影响。
class_name NewcomerFactory
extends RefCounted


## 生成的缓存文件（**用户目录**，不进仓库）。
const CACHE_PATH := "user://newcomer_cache.json"

## 缓存最多保留多少条 —— 防无界增长（每次生成约 200 字，20 条 ≈ 4KB，够用）。
const CACHE_MAX_ENTRIES := 20

## 降级候选池（`S3b` 之后退居二线：LLM 失败 / 无缓存时才从这里取）。
const POOL_PATH := "res://config/newcomer_pool.json"

## `lines` 的最低字数。
##
## 🔴 为什么是 40（而 schema 说 120~260）：
##    这里是**防脏数据的下限**，不是"写得好不好"的标准。模型偶尔写短一句就整条丢掉，
##    代价远大于容忍 —— 40 字仍能撑住一个人设的骨架（"从哪来 + 做什么 + 脾气"）。
##    上限不设：长了只是 prompt 变长，不影响正确性（成本由 M1 的预算裁剪管）。
const LINES_MIN_CHARS := 40


# ============================================================
# 缓存
# ============================================================

## 缓存文件路径（验收 / 排查用；**不要**在别处手写这个字符串）。
static func cache_path() -> String:
	return CACHE_PATH


## 读缓存。文件不存在 / 坏 JSON / 结构不对 ⇒ 一律返回 `[]`（**绝不崩**）。
##
## 返回：`[{name, traits, lines, mood?}, ...]`（即 **LLM 原始输出形状**，不是 `def`）
static func load_cache() -> Array:
	if not FileAccess.file_exists(CACHE_PATH):
		return []
	var f := FileAccess.open(CACHE_PATH, FileAccess.READ)
	if f == null:
		push_warning("NewcomerFactory: 打不开缓存 %s（错误码 %d）"
				% [CACHE_PATH, FileAccess.get_open_error()])
		return []
	var text := f.get_as_text()
	f.close()
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_warning("NewcomerFactory: 缓存不是合法 JSON 对象，当作空缓存")
		return []
	var arr := WorldConfigLoader.as_array((parsed as Dictionary).get("newcomers", []))
	var out: Array = []
	for item in arr:
		if item is Dictionary:
			out.append((item as Dictionary).duplicate(true))
	return out


## 追加一条**原始 LLM 输出**到缓存（最多保留 `CACHE_MAX_ENTRIES` 条，超出丢最老的）。
##
## 🔴 只收 `valid()` 的条目：缓存是"以后要复用的"，把脏数据写进去等于把坑埋到下一次开局。
static func append_cache(def: Dictionary) -> void:
	if not valid(def):
		push_warning("NewcomerFactory.append_cache: 条目不合法，不写入缓存")
		return
	var arr := load_cache()
	arr.append(def.duplicate(true))
	while arr.size() > CACHE_MAX_ENTRIES:
		arr.pop_front()
	var f := FileAccess.open(CACHE_PATH, FileAccess.WRITE)
	if f == null:
		push_warning("NewcomerFactory: 写不了缓存 %s（错误码 %d）"
				% [CACHE_PATH, FileAccess.get_open_error()])
		return
	f.store_string(JSON.stringify({"newcomers": arr}, "\t"))
	f.close()


# ============================================================
# 校验与转换
# ============================================================

## 一条 LLM 输出（或缓存条目）是否**够撑起一个居民**。
##
## 判据（三条都必要）：
##   ① `name` 非空（`GameState.add_resident()` 缺 name 会直接拒）
##   ② `traits` 是**非空数组**（空数组 = 没性格，prompt 里那行会变成空的）
##   ③ `lines` ≥ `LINES_MIN_CHARS` 字（太短的人设撑不住后续所有对话）
static func valid(def: Dictionary) -> bool:
	if def.is_empty():
		return false
	if str(def.get("name", "")).strip_edges() == "":
		return false
	var traits = def.get("traits", null)
	if not (traits is Array) or (traits as Array).is_empty():
		return false
	if str(def.get("lines", "")).strip_edges().length() < LINES_MIN_CHARS:
		return false
	return true


## 把 LLM 原始输出转成 `GameState.add_resident()` 要的 `def` 形状。
##
## 输出形状（与 `config/agents_config.json` 的一条同形）：
##   { name, personality:{traits, lines}, initial_state:{mood, location:<池子模板的落地点>}, initial_relations:{} }
##
## 🔴 `schedule_template` **复用它处现成的时刻表**（`config/newcomer_pool.json` 第一条候选），
##    不让模型编：模型不知道镇上有哪些 place id / 时刻怎么排，编出来的表会被 M2 静默兜底到 plaza，
##    ⇒ 新人整天在广场发呆（"来了跟没来一样"）。
## 🔴 W-C94b：新人落脚点 = **池子模板里的真实地点**（不在代码里写死，避免指向不存在的地方）。
static func _template_location() -> String:
	var pool := WorldConfigLoader.load_config("res://config/newcomer_pool.json")
	var cands := WorldConfigLoader.as_array(pool.get("candidates", []))
	if cands.is_empty():
		return "plaza"
	var st := WorldConfigLoader.as_dict((cands[0] as Dictionary).get("initial_state", {}))
	var loc := str((st as Dictionary).get("location", "plaza"))
	return loc if loc != "" else "plaza"


static func from_llm_raw(raw: Dictionary) -> Dictionary:
	var traits: Array = []
	for t in WorldConfigLoader.as_array(raw.get("traits", [])):
		var s := str(t).strip_edges()
		if s != "":
			traits.append(s)
	var mood := str(raw.get("mood", "")).strip_edges()
	if mood == "":
		mood = "拘谨"
	return {
		"name": str(raw.get("name", "")).strip_edges(),
		"personality": {
			"traits": traits,
			"lines": str(raw.get("lines", "")),
		},
		"initial_state": {
			"mood": mood,
			# 🔴 W-C94b：地点**从池子模板取**，不许写死 —— 曾经写死 `inn`，而本镇没有这个地方，
			#    结果新人一律被 M2 兜底到 plaza（"落在广场"，既没落脚感，又把真问题藏起来）。
			"location": _template_location(),
		},
		"initial_relations": {},
		"schedule_template": default_schedule_template(),
	}


## 取 `config/newcomer_pool.json` **第一条候选**的 `schedule_template`（深拷贝）。
## 池子读不到 / 为空 ⇒ 返回 `[]`（`GameState._build_schedule()` 会给空骨架，不崩）。
static func default_schedule_template() -> Array:
	var pool := WorldConfigLoader.load_config(POOL_PATH)
	var cands := WorldConfigLoader.as_array(pool.get("candidates", []))
	if cands.is_empty():
		push_warning("NewcomerFactory: %s 没有候选，新人将没有日程表" % POOL_PATH)
		return []
	var first := WorldConfigLoader.as_dict(cands[0])
	return WorldConfigLoader.as_array(first.get("schedule_template", [])).duplicate(true)
