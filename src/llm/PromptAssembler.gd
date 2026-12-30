## M1 · Prompt 组装器
##
## 🔴 归属模块：M1（LLM 接口层）
##
## 本类只干两件事：
##   ① 把 PromptPack 的 blocks 按数组顺序拼成 system 正文，history 变成 chat 轮次
##   ② **超预算时按 trim_priority 裁块**
##
## 🔴 M1 唯一需要"理解"的规则就是 trim_priority（契约 §4.1）：
##     0 = 永不截断（人设锚定）
##     数字越大越先被裁
##   裁剪方式：整块砍掉，块内文本不做部分截断。
##   裁完 priority>0 的块仍超预算 → 拒绝请求（由调用方返回 0 并发 quota_exceeded）。
##
## 拼装顺序 = blocks 数组顺序，不做任何重排 —— 顺序是 M3 决定的。
##
## ⚠️ messages 组装约定（契约补充说明，见 docs/契约/数据结构.md §4.2）：
##   system  = 全部保留块的 text，块间空行分隔
##   history = 原样转成 {role, content} 轮次
##   M1 **不追加任何文本**。"现在轮到你"这类句子由 M3 放进 history 最后一条
##   （role="user"）或放进某个 block —— M1 不懂该怎么跟居民说话。
class_name PromptAssembler
extends RefCounted


## token 估算参数。
##
## 🔴 CJK 系数取 1.35 而不是理论上的 1.5 —— 2026-10-01 真机实测：
##    估算 729 token，DeepSeek 实际报 818 token（低估 11%）。
##    根因是标点、换行、JSON 片段的分词密度比纯汉字更高。
##    估偏大的方向是安全的（宁可早一点裁，也别真超限被告警），所以往 1.35 收。
##
## 这只是估算，用于裁剪决策与预算预警；真实用量以 API 返回的 usage 为准。
const CJK_CHARS_PER_TOKEN := 1.35
const ASCII_CHARS_PER_TOKEN := 4.0

## 每条消息的固定开销（角色标记、分隔符），粗略值
const PER_MESSAGE_OVERHEAD := 4


# ============================================================
# 组装
# ============================================================

## 组装 prompt。
##   budget_tokens : 输入 token 上限。<=0 表示不裁剪。
##
## 返回 {ok, messages, error, trimmed, tokens_est, over_budget_after_trim}
static func assemble(pack: Dictionary, budget_tokens: int = 0) -> Dictionary:
	var out: Dictionary = {
		"ok": false,
		"messages": [],
		"error": "",
		"trimmed": PackedStringArray(),
		"tokens_est": 0,
		"over_budget_after_trim": false,
	}

	var check := ContractTypes.validate_prompt_pack(pack)
	if not check["ok"]:
		out["error"] = "PromptPack 不合法：%s" % str(check["error"])
		return out

	var blocks: Array = pack["blocks"]

	# active[i] = 第 i 块是否保留
	var active: Array = []
	for _i in blocks.size():
		active.append(true)

	var trimmed := PackedStringArray()

	# ---- 裁剪：从 trim_priority 最大的开始砍 ----
	if budget_tokens > 0:
		# 估算一次就够，循环里复用 —— 逐字符估算不便宜，别在循环条件里反复算
		var cur := estimate_active(blocks, active, pack)

		while cur > budget_tokens:
			var victim := _pick_victim(blocks, active)
			if victim < 0:
				break
			active[victim] = false
			trimmed.append(str((blocks[victim] as Dictionary).get("label", "?")))
			cur = estimate_active(blocks, active, pack)

		if cur > budget_tokens:
			# 契约 §4.1：裁完 priority>0 仍超预算 → 拒绝
			out["error"] = "prompt 超预算且无法再裁：仅剩的 trim_priority=0 块不可截断（预算 %d token）" % budget_tokens
			out["trimmed"] = trimmed
			out["tokens_est"] = cur
			out["over_budget_after_trim"] = true
			return out

	# ---- 拼 system 正文 ----
	var parts := PackedStringArray()
	for i in blocks.size():
		if bool(active[i]):
			parts.append(str((blocks[i] as Dictionary).get("text", "")))

	var messages: Array = [{"role": "system", "content": "\n\n".join(parts)}]

	# ---- history → chat 轮次 ----
	var history := _as_array(pack.get("history"))
	for h in history:
		if not (h is Dictionary):
			continue
		var role := str((h as Dictionary).get("role", ""))
		if role != "user" and role != "assistant":
			push_warning("PromptAssembler: history 里出现非法 role='%s'，已跳过" % role)
			continue
		messages.append({
			"role": role,
			"content": str((h as Dictionary).get("content", "")),
		})

	out["ok"] = true
	out["messages"] = messages
	out["trimmed"] = trimmed
	out["tokens_est"] = estimate_messages(messages)
	return out


## 只取 system 正文（供测试与调试）
static func system_text_of(pack: Dictionary) -> String:
	if not (pack.get("blocks") is Array):
		return ""
	var parts := PackedStringArray()
	for b in (pack["blocks"] as Array):
		if b is Dictionary:
			parts.append(str((b as Dictionary).get("text", "")))
	return "\n\n".join(parts)


# ============================================================
# token 估算
# ============================================================

## 估算一段文本的 token 数。
## 🔴 中文按字符数算会严重低估 —— 一个汉字通常占 1~1.5 个 token，
##    所以这里分 CJK / 非 CJK 两路计数，比 strlen/4 准得多。
static func estimate_text(text: String) -> int:
	var cjk := 0
	var other := 0
	var n := text.length()
	for i in n:
		if _is_cjk(text.unicode_at(i)):
			cjk += 1
		else:
			other += 1
	return int(ceil(float(cjk) / CJK_CHARS_PER_TOKEN + float(other) / ASCII_CHARS_PER_TOKEN))


static func estimate_messages(messages: Array) -> int:
	var total := 0
	for m in messages:
		if m is Dictionary:
			total += estimate_text(str((m as Dictionary).get("content", ""))) + PER_MESSAGE_OVERHEAD
	return total


## 估算整个 PromptPack 的输入 token（含被裁掉前的全量）
static func estimate_pack(pack: Dictionary) -> int:
	var active: Array = []
	var blocks := _as_array(pack.get("blocks"))
	for _i in blocks.size():
		active.append(true)
	return estimate_active(blocks, active, pack)


## 估算"当前保留块 + history"的总量
static func estimate_active(blocks: Array, active: Array, pack: Dictionary) -> int:
	var total := PER_MESSAGE_OVERHEAD
	for i in blocks.size():
		if i < active.size() and bool(active[i]):
			total += estimate_text(str((blocks[i] as Dictionary).get("text", "")))
	for h in _as_array(pack.get("history")):
		if h is Dictionary:
			total += estimate_text(str((h as Dictionary).get("content", ""))) + PER_MESSAGE_OVERHEAD
	return total


# ============================================================
# 工具
# ============================================================

## 挑一个该被裁的块。
## 规则：trim_priority 最大的先裁；同优先级取**数组中靠后**的
##       （越靠后越像补充信息，越不伤口干）。
##       trim_priority == 0 永不入选。
## 返回下标；-1 表示已无可裁之块。
static func _pick_victim(blocks: Array, active: Array) -> int:
	var best := -1
	var best_p := -1
	for i in blocks.size():
		if i < active.size() and not bool(active[i]):
			continue
		var p := int((blocks[i] as Dictionary).get("trim_priority", 0))
		if p <= ContractTypes.TRIM_NEVER:
			continue
		if p >= best_p:
			best_p = p
			best = i
	return best


## CJK 判定：汉字、扩展汉字、日文假名、全角标点都算"高 token 密度"
static func _is_cjk(c: int) -> bool:
	if c >= 0x4E00 and c <= 0x9FFF:      # 基本汉字
		return true
	if c >= 0x3400 and c <= 0x4DBF:      # 扩展 A
		return true
	if c >= 0x20000 and c <= 0x2FA1F:    # 扩展 B 及以上
		return true
	if c >= 0x3000 and c <= 0x303F:      # CJK 标点
		return true
	if c >= 0xFF00 and c <= 0xFFEF:      # 全角字符
		return true
	if c >= 0x3040 and c <= 0x30FF:      # 假名
		return true
	return false


static func _as_array(v: Variant) -> Array:
	if v is Array:
		return v
	return []
