## M3 · 记忆流（MemoryEntry 的存取与检索）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 契约依据：
##   - docs/契约/数据结构.md §11 MemoryEntry（字段表）
##   - docs/契约/数据结构.md §11.1 检索算法（v1）
##   - src/contract/Types.gd L131-135（MEMORY_TOP_K / W_RECENCY / W_IMPORTANCE /
##     W_RELEVANCE / MEMORY_DECAY）
##
## 检索公式（契约 §11.1，**逐字实现，不得改动权重或衰减率**）：
##   score = w1 * recency + w2 * importance + w3 * relevance
##   recency    = exp(-0.995 * (当前tick - 记忆tick))
##   importance = importance / 10.0
##   relevance  = 关键词 Jaccard 相似度 = |交集| / |并集|
##   权重：w1 = 1.0, w2 = 1.0, w3 = 0.6；取 top-K，K = 8
##
## 🔴 第 2 步范围：**零 LLM 调用**。本类只做存取与排序，不生成记忆内容
##    （生成是 LLM 的活，第 4 步）。本步的记忆由测试/调用方直接 append。
##
## 🔴 不碰 Godot 节点、不直连 HTTP、不直接改世界状态（只读 tick 用于算 recency，
##    由调用方传进来，本类不持有世界引用）。
class_name MemoryStream
extends RefCounted


## 调用方**必须提供**的字段（契约 §11）—— 用于自检，防止写漏字段。
##
## 🔴 **不含 `id`**：`id` 的生成责任明确在 `append()` 内部（`:63` 无条件覆盖调用方传的值）。
##    本常量的语义是「调用方必填」，把 `id` 放进来 = 要求调用方声明一个**必然被丢弃**的值。
##    ⇒ M0 验收裁决 §四.2 已裁决移除。（此前若含 `id`，会逼每个调用方传 `"id": ""` 占位。）
const REQUIRED_FIELDS := [
	"agent_id", "tick", "game_seconds", "day", "type",
	"content", "importance", "entities", "keywords", "created_at_reality_ts",
]

var _entries: Array[Dictionary] = []
var _seq: int = 0


# ============================================================
# 写入
# ============================================================

## 追加一条记忆。缺字段的条目**会被拒绝**（返回 ""），不静默补默认值
## —— 补默认值会掩盖上游 bug（跟"契约要求字段但没来源"是同一类坑）。
##
## 返回该条记忆的 id（`m_0001` 格式，来自 ContractTypes.make_memory_id）；
## 拒绝时返回 ""。
func append(entry: Dictionary) -> String:
	var missing := _missing_fields(entry)
	if not missing.is_empty():
		push_warning("MemoryStream.append 拒绝：缺少字段 %s" % str(missing))
		return ""
	var t := str(entry.get("type", ""))
	if not ContractTypes.MEMORY_TYPES.has(t):
		push_warning("MemoryStream.append 拒绝：type 非法「%s」" % t)
		return ""

	_seq += 1
	var e := entry.duplicate(true)
	# 🔴 `id` 由本行**无条件生成并覆盖调用方传的任何值** —— 所以它不在 `REQUIRED_FIELDS` 里。
	e["id"] = ContractTypes.make_memory_id(_seq)
	# importance 夹到 0..10（契约 §11：来自 Intent.payload.importance）
	e["importance"] = ContractTypes.clamp_importance(int(e.get("importance", 0)))
	# 🔴🔴 W-C83：**核心标记在写入口一次性打上**（不是每天看当前分数）。
	#    为什么不能用"当前 importance >= 阈值"判断：核心记忆每天 -1，掉到 7 就不再满足阈值
	#    ⇒ 保护失效 ⇒ 一路掉到 0 被忘（`W83-6/7` 实测抓到的漏洞）。
	e["core"] = bool(int(e["importance"]) >= ContractTypes.MEMORY_CONSOLIDATE_PROTECT)
	# entities / keywords 规整成 Array[String]
	e["entities"] = _to_str_array(e.get("entities", []))
	e["keywords"] = _to_str_array(e.get("keywords", []))
	_entries.append(e)
	return str(e["id"])


## 批量写入，返回写入成功的 id 数组（失败的不占位）
func append_many(entries: Array) -> Array:
	var out: Array = []
	for it in entries:
		if it is Dictionary:
			var mid := append(it)
			if mid != "":
				out.append(mid)
	return out


# ============================================================
# 读取
# ============================================================

func size() -> int:
	return _entries.size()


func is_empty() -> bool:
	return _entries.is_empty()


## 全部条目（深拷贝，防调用方改内部状态）
func all() -> Array:
	return _entries.duplicate(true)


## 按 id 取一条（取不到返回 {}）
func get_by_id(memory_id: String) -> Dictionary:
	for e in _entries:
		if str(e.get("id", "")) == memory_id:
			return e.duplicate(true)
	return {}


func clear() -> void:
	_entries.clear()
	_seq = 0


# ============================================================
# 🔴 W-C83：记忆巩固（日切调用，零 LLM 成本）
# ============================================================

## 每日巩固：**衰减 → 遗忘 → 削顶**。返回统计（供验收与日志）。
##
## 规则（照 `天使之魂` 的"睡眠巩固"抄形状）：
##   · 每过一天，`importance` -1（最低 0）；
##   · 核心记忆（≥ `MEMORY_CONSOLIDATE_PROTECT`）只掉到 `PROTECT_FLOOR` 为止 —— **永不忘**；
##   · 重要性归零且已熬过 `MEMORY_FORGET_AFTER_DAYS` 天 ⇒ 真正忘掉（从流里删除）；
##   · 条数超 `MEMORY_MAX_ENTRIES` ⇒ 丢"最不重要 + 最老"的，核心记忆**永不丢**。
##
## 🔴 **检索公式一个字没改**（契约 §11.1 的权重/衰减率照旧）：巩固只改 `importance`
##    这个既有字段的取值，所以 `retrieve()` 的既有断言全部仍然成立。
## 🔴 `now_day` 由调用方给（本类不持有世界引用 —— 与 `retrieve(current_tick)` 同一约定）。
func consolidate(now_day: int) -> Dictionary:
	var kept: Array[Dictionary] = []
	var decayed := 0
	var forgotten_ids: Array = []
	for e in _entries:
		var age := maxi(0, now_day - int(e.get("day", now_day)))
		if age <= 0:
			kept.append(e)
			continue
		var imp := ContractTypes.clamp_importance(int(e.get("importance", 0)))
		var new_imp: int = imp
		if bool(e.get("core", false)):
			new_imp = maxi(imp - ContractTypes.MEMORY_CONSOLIDATE_DECAY_PER_DAY,
					ContractTypes.MEMORY_CONSOLIDATE_PROTECT_FLOOR)
		else:
			new_imp = maxi(imp - ContractTypes.MEMORY_CONSOLIDATE_DECAY_PER_DAY, 0)
		if new_imp != imp:
			e["importance"] = new_imp
			decayed += 1
		if new_imp <= 0 and age >= ContractTypes.MEMORY_FORGET_AFTER_DAYS:
			forgotten_ids.append(str(e.get("id", "")))
			continue
		kept.append(e)
	_entries = kept
	var trimmed := _trim_to_cap()
	return {"decayed": decayed, "forgotten": forgotten_ids.size(),
			"forgotten_ids": forgotten_ids, "trimmed": trimmed, "kept": _entries.size()}


## 削顶：超出硬上限时丢"最不重要 + 最老"的。核心记忆永不丢（宁可暂时超限）。
func _trim_to_cap() -> int:
	var cap := ContractTypes.MEMORY_MAX_ENTRIES
	if _entries.size() <= cap:
		return 0
	var candidates: Array = []
	for i in _entries.size():
		if not bool(_entries[i].get("core", false)):
			candidates.append(i)
	# 重要性升序；同分按 day 升序（更老的先丢）
	candidates.sort_custom(func(a: int, b: int) -> bool:
		var ea: Dictionary = _entries[a]
		var eb: Dictionary = _entries[b]
		var ia := ContractTypes.clamp_importance(int(ea.get("importance", 0)))
		var ib := ContractTypes.clamp_importance(int(eb.get("importance", 0)))
		if ia == ib:
			return int(ea.get("day", 0)) < int(eb.get("day", 0))
		return ia < ib)
	var need := _entries.size() - cap
	var drop: Dictionary = {}
	for idx in candidates:
		if drop.size() >= need:
			break
		drop[int(idx)] = true
	if drop.is_empty():
		return 0
	var kept: Array[Dictionary] = []
	for i in _entries.size():
		if not drop.has(i):
			kept.append(_entries[i])
	var removed := _entries.size() - kept.size()
	_entries = kept
	return removed


# ============================================================
# 检索（契约 §11.1）
# ============================================================

## 按 query_keywords 检索 top-K 记忆，按 score 降序。
##
## 入参：
##   current_tick    —— 当前 tick（用于 recency）
##   query_keywords  —— 查询关键词（relevance 用 Jaccard）；传 [] 则 relevance 恒 0
##   top_k           —— 取前几条（缺省用契约 MEMORY_TOP_K = 8）
##   min_score       —— 低于此分不返回（缺省 -1，即不过滤）
##
## 返回：`[{entry, score, recency, importance_part, relevance}, ...]`，按 score 降序。
##   ⚠️ 返回结构里**同时带分项**，便于验收对公式逐项验算（不只比总分）。
##
## 🔴 排序稳定性：score 相同时按 **id 升序** 兜底，保证**结果可复现**
##    （GDScript 的 sort_custom 不保证稳定，必须显式给 tie-breaker）。
func retrieve(current_tick: int, query_keywords: Array = [], top_k: int = -1, min_score: float = -1.0) -> Array:
	var k := top_k if top_k > 0 else ContractTypes.MEMORY_TOP_K
	var qk := _to_str_array(query_keywords)

	var scored: Array = []
	for idx in _entries.size():
		var e: Dictionary = _entries[idx]
		var s := score_breakdown(e, current_tick, qk)
		var sc := float(s["score"])
		if sc < min_score:
			continue
		# 带上原始下标做 tie-breaker（下标 = 插入顺序，比 id 字符串更稳）
		scored.append({"entry": e.duplicate(true), "idx": idx,
				"score": sc, "recency": float(s["recency"]),
				"importance_part": float(s["importance_part"]),
				"relevance": float(s["relevance"])})

	# 🔴 显式 tie-breaker：分数降序，同分按下标升序 —— 保证可复现
	scored.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if float(a["score"]) == float(b["score"]):
			return int(a["idx"]) < int(b["idx"])
		return float(a["score"]) > float(b["score"]))

	if scored.size() > k:
		scored = scored.slice(0, k)

	# 去掉内部用的 idx（不暴露给调用方）
	var out: Array = []
	for s in scored:
		var item: Dictionary = s
		item.erase("idx")
		out.append(item)
	return out


## 🔴 W-C89（B1 验收发现）：**按相关性优先**检索 —— 给"话题召回"用。
##
## 为什么不能直接用 `retrieve()`：它按 **score 排序后截断**，而 score 里 recency 权重 1.0、
## relevance 只有 0.6 ⇒ 一条**很旧但正中话题**的记忆（recency≈0，总分 ≈0.9）会被一堆
## 「最近但无关」的记忆（总分 ≈1.5）挤出自己的 top-K。W-C84 注释写的"话题命中**必进**"
## 因此在长跑里**不成立**（旧夹具用 `maxi(tick-5000,0)` 把萝卜放回 tick 0 才偶然绿）。
##
## 本函数只收 `relevance > 0` 的条目，按 **relevance 降序**（同分再按 score、再按下标）取前 K。
## 🔴 score 公式**一个字没改**（仍调 `score_breakdown`），只是**换了个排序键**。
func retrieve_by_relevance(current_tick: int, query_keywords: Array, top_k: int = -1) -> Array:
	var k := top_k if top_k > 0 else ContractTypes.MEMORY_TOP_K
	var qk := _to_str_array(query_keywords)
	var scored: Array = []
	for idx in _entries.size():
		var e: Dictionary = _entries[idx]
		var s := score_breakdown(e, current_tick, qk)
		var rel := float(s["relevance"])
		if rel <= 0.0:
			continue
		scored.append({"entry": e.duplicate(true), "idx": idx, "score": float(s["score"]),
				"recency": float(s["recency"]),
				"importance_part": float(s["importance_part"]), "relevance": rel})
	scored.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if float(a["relevance"]) == float(b["relevance"]):
			if float(a["score"]) == float(b["score"]):
				return int(a["idx"]) < int(b["idx"])
			return float(a["score"]) > float(b["score"])
		return float(a["relevance"]) > float(b["relevance"]))
	if scored.size() > k:
		scored = scored.slice(0, k)
	var out: Array = []
	for s in scored:
		var item: Dictionary = s
		item.erase("idx")
		out.append(item)
	return out


## 单条记忆的分数分项（**公开**，供验收逐项验算公式）。
## 契约 §11.1：
##   recency    = exp(-MEMORY_DECAY * (current_tick - tick))
##   importance = importance / 10.0
##   relevance  = |交集| / |并集|
##   score      = W_RECENCY*recency + W_IMPORTANCE*importance + W_RELEVANCE*relevance
static func score_breakdown(entry: Dictionary, current_tick: int, query_keywords: Array) -> Dictionary:
	var mem_tick := int(entry.get("tick", 0))
	var dtick := maxi(0, current_tick - mem_tick)   # 未来记忆不作为负数处理
	var recency := exp(-ContractTypes.MEMORY_DECAY * float(dtick))
	var imp := float(ContractTypes.clamp_importance(int(entry.get("importance", 0)))) / 10.0
	var rel := jaccard(_to_str_array(entry.get("keywords", [])), _to_str_array(query_keywords))
	var sc := ContractTypes.MEMORY_W_RECENCY * recency \
			+ ContractTypes.MEMORY_W_IMPORTANCE * imp \
			+ ContractTypes.MEMORY_W_RELEVANCE * rel
	return {"score": sc, "recency": recency, "importance_part": imp, "relevance": rel}


## 关键词 Jaccard 相似度 = |交集| / |并集|。两边都空时返回 0（不是 1）
## —— 契约写的是"相似度"，全空视为"无信息"，不是"完全相似"。
static func jaccard(a: Array, b: Array) -> float:
	var sa := _to_str_array(a)
	var sb := _to_str_array(b)
	if sa.is_empty() and sb.is_empty():
		return 0.0
	var set_a: Dictionary = {}
	for x in sa:
		set_a[x] = true
	var set_b: Dictionary = {}
	for x in sb:
		set_b[x] = true
	var inter := 0
	for k in set_a.keys():
		if set_b.has(k):
			inter += 1
	var union := set_a.size() + set_b.size() - inter
	if union <= 0:
		return 0.0
	return float(inter) / float(union)


# ============================================================
# 工具
# ============================================================

static func _missing_fields(entry: Dictionary) -> Array:
	var out: Array = []
	for f in REQUIRED_FIELDS:
		if not entry.has(f):
			out.append(f)
	return out


static func _to_str_array(v: Variant) -> Array:
	var out: Array = []
	if v is Array:
		for x in (v as Array):
			out.append(str(x))
	return out
