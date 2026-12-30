## M3 · 关系索引（Relation 的存取与查询）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 契约依据：
##   - docs/契约/数据结构.md §14 Relation（字段表）
##   - docs/契约/数据结构.md §14 末尾红线：
##     「关系的真相在记忆里，数值只是索引。」
##     「affinity 的变化值由 LLM 基于人设判断后给出，**不查表、不预设等级**。」
##
## 🔴 因此本类的边界（写代码前先读这三条）：
##   1. **只做索引的存取/查询/夹取**，不产生任何 affinity 数值。
##      数值来源是 LLM（第 4 步）或初始配置（M2 的 initial_relations）。
##   2. **不查表映射等级**（如"好感>50 就变朋友"那种规则）—— 契约明令禁止。
##   3. **不自己造 relation_delta**。M2 的 EventRecord.relation_delta 恒空
##      （IntentExecutor 注释："契约有字段，但没有数据来源"），本类也不填。
##      要让关系数值变化，必须由上层传入**明确的 delta 值**（来自 LLM 判定）。
##
## 🔴 字段范围（契约 §14，越界夹取不拒绝 —— 与 IntentExecutor 的 importance 同策略）：
##   affinity    ∈ [-100, 100]
##   familiarity ∈ [0, 100]
##
## 不碰 Godot 节点、不直连 HTTP、不直接改世界状态。
class_name RelationshipIndex
extends RefCounted


const AFFINITY_MIN := -100
const AFFINITY_MAX := 100
const FAMILIARITY_MIN := 0
const FAMILIARITY_MAX := 100

## 谁的视角（居民 id）。空表示"无主索引"，仅供测试
var owner_id: String = ""

## target_id -> Relation（契约 §14 结构）
var _relations: Dictionary = {}


func _init(p_owner_id: String = "") -> void:
	owner_id = p_owner_id


# ============================================================
# 装配：从 M2 的 resident.relations 灌入
# ============================================================

## 用 M2 `get_resident(id)["relations"]` 的内容整体替换。
## M2 建的结构与契约 §14 **完全一致**（5 字段），所以这里只做字段规整 + 夹取。
func load_from(raw: Dictionary) -> void:
	_relations.clear()
	for k in raw.keys():
		var r: Variant = raw[k]
		if not (r is Dictionary):
			continue
		_relations[str(k)] = _normalize(r as Dictionary)


## 新增/覆盖一个关系（用于测试与上层显式写入）
func set_relation(target_id: String, relation: Dictionary) -> void:
	if target_id == "":
		return
	_relations[target_id] = _normalize(relation)


# ============================================================
# 读取
# ============================================================

func has(target_id: String) -> bool:
	return _relations.has(target_id)


func size() -> int:
	return _relations.size()


func get_relation(target_id: String) -> Dictionary:
	if not _relations.has(target_id):
		return {}
	return (_relations[target_id] as Dictionary).duplicate(true)


func all() -> Dictionary:
	return _relations.duplicate(true)


## 全部 target_id（稳定排序，保证可复现 —— 关系检索要能复现顺序）
func targets() -> Array:
	var ks: Array = _relations.keys()
	ks.sort()
	return ks


func get_affinity(target_id: String) -> int:
	return int(get_relation(target_id).get("affinity", 0))


func get_familiarity(target_id: String) -> int:
	return int(get_relation(target_id).get("familiarity", 0))


func get_label(target_id: String) -> String:
	return str(get_relation(target_id).get("label", ""))


# ============================================================
# 显式应用 delta（数值由上层给，本类不发明）
# ============================================================

## 应用一次关系变化。**delta 必须由调用方给出**（第 4 步的 LLM 判定 / 初始配置）。
## 本函数只负责：夹取 + 刷新 last_interaction_*。
##
## 返回应用后的关系（深拷贝）。target 不存在时**返回 {}**（不自动新建 ——
## 因为"该不该有关系"是上层判断，索引层不越权）。
func apply_delta(target_id: String, affinity_delta: int, familiarity_delta: int,
		at_tick: int, event_id: String = "") -> Dictionary:
	if not _relations.has(target_id):
		push_warning("RelationshipIndex.apply_delta：无此关系「%s」，不自动新建" % target_id)
		return {}
	var r: Dictionary = _relations[target_id]
	r["affinity"] = clampi(int(r.get("affinity", 0)) + affinity_delta, AFFINITY_MIN, AFFINITY_MAX)
	r["familiarity"] = clampi(int(r.get("familiarity", 0)) + familiarity_delta, FAMILIARITY_MIN, FAMILIARITY_MAX)
	r["last_interaction_tick"] = at_tick
	if event_id != "":
		r["last_interaction_event"] = event_id
	_relations[target_id] = r
	return r.duplicate(true)


## 只刷新"最近互动"时间戳（不改数值）。用于"说了话但好感没变"的场景。
func touch(target_id: String, at_tick: int, event_id: String = "") -> void:
	if not _relations.has(target_id):
		return
	var r: Dictionary = _relations[target_id]
	r["last_interaction_tick"] = at_tick
	if event_id != "":
		r["last_interaction_event"] = event_id
	_relations[target_id] = r


# ============================================================
# 查询：按记忆派生候选（不产生数值，只做筛选/排序）
# ============================================================

## 从记忆流里，把所有"提到过 target_id"的记忆挑出来。
## 契约 §11：MemoryEntry.entities = 涉及的居民 id，用于关系检索。
##
## 返回：`[{target_id, memory_ids:[...], count}]`，按 count 降序、target_id 升序。
## 🔴 可复现：同 count 按 target_id 字典序，不依赖 Dictionary 遍历顺序。
static func entities_from_memories(memories: Array) -> Array:
	var by_target: Dictionary = {}
	for m in memories:
		if not (m is Dictionary):
			continue
		var mid := str((m as Dictionary).get("id", ""))
		for t in (m as Dictionary).get("entities", []):
			var tid := str(t)
			if tid == "":
				continue
			if not by_target.has(tid):
				by_target[tid] = []
			(by_target[tid] as Array).append(mid)

	var out: Array = []
	for tid in by_target.keys():
		out.append({"target_id": str(tid), "memory_ids": by_target[tid], "count": (by_target[tid] as Array).size()})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["count"]) == int(b["count"]):
			return str(a["target_id"]) < str(b["target_id"])
		return int(a["count"]) > int(b["count"]))
	return out


## 找出"最熟"的 N 个（按 familiarity 降序、affinity 降序、id 升序兜底）
## 🔴 tie-breaker 显式给足三层，保证可复现。
func top_by_familiarity(n: int = 5) -> Array:
	var out: Array = []
	for tid in _relations.keys():
		var r: Dictionary = _relations[tid]
		out.append({"target_id": str(tid), "familiarity": int(r.get("familiarity", 0)),
				"affinity": int(r.get("affinity", 0))})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a["familiarity"]) != int(b["familiarity"]):
			return int(a["familiarity"]) > int(b["familiarity"])
		if int(a["affinity"]) != int(b["affinity"]):
			return int(a["affinity"]) > int(b["affinity"])
		return str(a["target_id"]) < str(b["target_id"]))
	if out.size() > n:
		out = out.slice(0, n)
	return out


# ============================================================
# 工具
# ============================================================

## 规整成契约 §14 的 5 字段 + 夹取范围
static func _normalize(r: Dictionary) -> Dictionary:
	return {
		"affinity": clampi(_as_int(r.get("affinity", 0)), AFFINITY_MIN, AFFINITY_MAX),
		"familiarity": clampi(_as_int(r.get("familiarity", 0)), FAMILIARITY_MIN, FAMILIARITY_MAX),
		"label": str(r.get("label", "")),
		"last_interaction_tick": _as_int(r.get("last_interaction_tick", 0)),
		"last_interaction_event": str(r.get("last_interaction_event", "")),
	}


static func _as_int(v: Variant) -> int:
	if v is int:
		return v
	if v is float:
		return int(v)
	return 0
