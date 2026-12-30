## M2 · 戏剧性种子系统
##
## 🔴 归属模块：M2（世界状态层）
##
## 数据来源：config/seed_events.json（归属 M5，M2 只读）
## 契约 数据结构.md §12：SeedEvent = {id, category, desc, weight}
##
## 🔴 红线（架构说明 §3.3）：种子只提供"情境"，不规定居民的反应。
##    M2 只负责"今天发生了什么"，"怎么办"是 M3 的事。
##
## 抽签是**确定性**的：同一天重跑必得同一个种子。
## 好处是验收可复现 —— 否则"今天抽到暴雨"这种事每次跑都不一样，
## 出了问题根本没法复现。（不用 randi()，用按天派生的随机数种子。）
class_name SeedSystem
extends RefCounted


var base_seed: int = 20261001            # 抽签基址，来自 world_config.seed_draw_base

var _seeds: Array = []                   # 规范化后的 SeedEvent 数组
var _by_id: Dictionary = {}


## 从 seed_events.json 的内容装载。返回告警条数。
func load_from(data: Dictionary) -> int:
	_seeds = []
	_by_id = {}
	var warnings := 0
	for raw in WorldConfigLoader.as_array(data.get("seeds", [])):
		if not (raw is Dictionary):
			warnings += 1
			continue
		var s: Dictionary = raw
		var sid := WorldConfigLoader.as_string(s.get("id", ""), "")
		if sid == "":
			warnings += 1
			continue
		var category := WorldConfigLoader.as_string(s.get("category", ""), "")
		if not ContractTypes.SEED_CATEGORIES.has(category):
			push_warning("SeedSystem: 种子 %s 的 category 非法：%s" % [sid, category])
			warnings += 1
			continue
		var desc := WorldConfigLoader.as_string(s.get("desc", ""), "")
		if desc == "":
			warnings += 1
			continue
		var weight := WorldConfigLoader.as_float(s.get("weight", 1.0), 1.0)
		if weight <= 0.0:
			weight = 1.0
		var item: Dictionary = {
			"id": sid,
			"category": category,
			"desc": desc,
			"weight": weight,
		}
		if _by_id.has(sid):
			warnings += 1
			continue
		_seeds.append(item)
		_by_id[sid] = item
	return warnings


func count() -> int:
	return _seeds.size()


func has_seed(seed_id: String) -> bool:
	return _by_id.has(seed_id)


## 按 weight 抽一个种子。返回 {id, category, desc}（契约 §2.2 的 get_daily_seed 口径）。
##
## exclude_id：把上一天的种子排掉。**连着两天同一个变数会让"每日变数"这个设计失效**
## （居民连续两天遇到同一件事，等于没有变数），所以重抽，最多重试 8 次；
## 8 次都撞上（池子太小）就接受重复，不无限重试。
func draw_for_day(day: int, exclude_id: String = "") -> Dictionary:
	if _seeds.is_empty():
		return {}
	var picked := _pick(day)
	if exclude_id == "" or str(picked.get("id", "")) != exclude_id:
		return _to_daily(picked)
	var candidates: Array = []
	for s in _seeds:
		if str(s["id"]) != exclude_id:
			candidates.append(s)
	if candidates.is_empty():
		return _to_daily(picked)
	# 用当天的随机流接着抽，逐个排除
	var rng := _rng_for_day(day)
	rng.randf()                                   # 用掉第一次，与 _pick 对齐
	var total := 0.0
	for s in candidates:
		total += float(s["weight"])
	var roll := rng.randf() * total
	var acc := 0.0
	for s in candidates:
		acc += float(s["weight"])
		if roll <= acc:
			return _to_daily(s)
	return _to_daily(candidates[candidates.size() - 1])


## 全部种子 id（验收用：确认抽出来的种子确实来自池子）
func all_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for s in _seeds:
		out.append(str(s["id"]))
	return out


# ============================================================
# 内部
# ============================================================

func _rng_for_day(day: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	# 同一天 → 同一个随机流 → 同一个结果。改 base_seed 可以整体换一套抽签序列。
	rng.seed = int(base_seed) + int(day) * 7919
	return rng


func _pick(day: int) -> Dictionary:
	var rng := _rng_for_day(day)
	var total := 0.0
	for s in _seeds:
		total += float(s["weight"])
	if total <= 0.0:
		return _seeds[0]
	var roll := rng.randf() * total
	var acc := 0.0
	for s in _seeds:
		acc += float(s["weight"])
		if roll <= acc:
			return s
	return _seeds[_seeds.size() - 1]


## 内部结构（含 weight）收敛成契约口径 {id, category, desc}
func _to_daily(s: Dictionary) -> Dictionary:
	return {
		"id": str(s.get("id", "")),
		"category": str(s.get("category", "")),
		"desc": str(s.get("desc", "")),
	}
