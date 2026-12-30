## M3 · 灵魂状态（Soul State）—— 让同一个人今天和昨天不太一样
##
## 🔴 归属模块：M3（Agent 认知层 · L2）。**纯函数 + 纯数据**，不碰世界、不调 LLM。
##
## 为什么要它（2026-10-27，用户提「插件能不能给 NPC 灵魂」后的落地）：
##   此前人设是**静态**的 —— `personality.traits` 一辈子不变 ⇒ 模型每次都拿到同一张脸，
##   于是 6 次回复里 5 次逐字相同（`W-C69` 的实测）。
##   本模块给每个居民 4 个**缓慢漂移**的状态量，由「发生了什么」微调、每天向基线回归，
##   注入 pack 后模型每次看到的是"此刻的他"，不是一个常量。
##
## 🔴 四条设计红线（照 `天使之魂` 的灵魂系统抄形状，不抄实现）：
##   1. **数值不落世界状态**（不进 `resident.state`）—— 这是认知层内部量，
##      写进去就变成"世界事实"，会诱导 M2 把它当契约字段维护；
##   2. **不改亲密度**（契约：affinity 由 LLM 判）—— 灵魂只影响"怎么说"，不影响"关系多好"；
##   3. **零 LLM 成本** —— 全部本地算术，一天一次 + 每次事件一次；
##   4. **可逆** —— 每天向基线回归，人不会因为一次吵架永远变个人。
##
## 契约参考：`docs/契约/数据结构.md` 附 §W-C83。
class_name SoulState
extends RefCounted


## 四个维度（key 唯一来源；别在别处手拼字符串）。
const KEY_RECALL := "recall_depth"          # 回忆深度：多念旧、多容易被往事牵动
const KEY_IMPRESSION := "impression_depth"  # 记住倾向：好事坏事往心里去多深
const KEY_EXPRESSION := "expression_desire" # 表达欲：话多还是不想说
const KEY_CREATIVITY := "creativity"        # 创造力：按老规矩来还是想新招

const KEYS := [KEY_RECALL, KEY_IMPRESSION, KEY_EXPRESSION, KEY_CREATIVITY]

## 所有维度的取值范围（闭区间）。
const MIN_VALUE := 0.0
const MAX_VALUE := 1.0
const BASE_VALUE := 0.5

## 每天向基线回归的比例（0.15 ⇒ 约 5 天回到基线附近）。
const DRIFT_RATE := 0.15

## 特质 → 四维偏移。**只收有明确语义的特质**；未列出的特质不产生偏移（不猜）。
const TRAIT_BIAS := {
	# ---- 表达欲 ----
	"絮叨": {KEY_EXPRESSION: 0.25, KEY_RECALL: 0.15},
	"嗓门亮": {KEY_EXPRESSION: 0.20},
	"爱打听": {KEY_EXPRESSION: 0.15, KEY_IMPRESSION: 0.05},
	"爱讲道理": {KEY_EXPRESSION: 0.15, KEY_CREATIVITY: 0.05},
	"直爽": {KEY_EXPRESSION: 0.10},
	"话少": {KEY_EXPRESSION: -0.25},
	"寡言": {KEY_EXPRESSION: -0.30},
	"闷": {KEY_EXPRESSION: -0.25},
	"嘴紧": {KEY_EXPRESSION: -0.10},
	"慢性子": {KEY_EXPRESSION: -0.05, KEY_RECALL: 0.15},
	# ---- 记住倾向 ----
	"记性好": {KEY_IMPRESSION: 0.25, KEY_RECALL: 0.10},
	"记性毒": {KEY_IMPRESSION: 0.25},
	"记人情": {KEY_IMPRESSION: 0.20},
	"敏感": {KEY_IMPRESSION: 0.20, KEY_EXPRESSION: -0.05},
	"心里有数": {KEY_IMPRESSION: 0.10},
	"脸皮薄": {KEY_IMPRESSION: 0.10},
	"看人看脸": {KEY_IMPRESSION: 0.05},
	# ---- 回忆深度 ----
	"信老理": {KEY_RECALL: 0.20},
	"爱管闲事": {KEY_RECALL: 0.05, KEY_EXPRESSION: 0.05},
	"干脆": {KEY_RECALL: -0.15},
	"麻利": {KEY_RECALL: -0.10, KEY_CREATIVITY: 0.10},
	"急躁": {KEY_RECALL: -0.15, KEY_CREATIVITY: 0.05},
	# ---- 创造力 ----
	"有想法": {KEY_CREATIVITY: 0.25},
	"手艺人": {KEY_CREATIVITY: 0.15},
	"爱抬杠": {KEY_CREATIVITY: 0.10},
	"认死理": {KEY_CREATIVITY: -0.15},
	"认理不认人": {KEY_CREATIVITY: -0.15},
	"守规矩": {KEY_CREATIVITY: -0.10},
}


## 由人设算**基线**（回到哪儿）。personality 缺失 ⇒ 全部 BASE_VALUE。
static func baseline_for(personality: Dictionary) -> Dictionary:
	var out := {}
	for k in KEYS:
		out[k] = BASE_VALUE
	var traits: Array = personality.get("traits", []) if (personality.get("traits", []) is Array) else []
	for t in traits:
		var bias: Variant = TRAIT_BIAS.get(str(t), null)
		if bias is Dictionary:
			for k2 in (bias as Dictionary).keys():
				out[k2] = float(out.get(k2, BASE_VALUE)) + float(bias[k2])
	return clamp_state(out)


## 初始状态 = 基线（新人刚出场时"就是他平时的样子"）。
static func initial(personality: Dictionary) -> Dictionary:
	return baseline_for(personality)


## 夹到 [MIN, MAX]（保 4 个键齐全）。
static func clamp_state(s: Dictionary) -> Dictionary:
	var out := {}
	for k in KEYS:
		out[k] = clampf(float(s.get(k, BASE_VALUE)), MIN_VALUE, MAX_VALUE)
	return out


## 单个维度微调（delta 可正可负），返回**新字典**（不改入参）。
static func nudge(s: Dictionary, key: String, delta: float) -> Dictionary:
	var out := clamp_state(s)
	if out.has(key):
		out[key] = clampf(float(out[key]) + delta, MIN_VALUE, MAX_VALUE)
	return out


## 每天向基线回归一次，返回新字典。
static func drift(s: Dictionary, baseline: Dictionary) -> Dictionary:
	var out := clamp_state(s)
	var base := clamp_state(baseline)
	for k in KEYS:
		out[k] = float(out[k]) + (float(base[k]) - float(out[k])) * DRIFT_RATE
	return clamp_state(out)


## 给 LLM 看的一句话（**只描述此刻**，不报数字 —— 数字对模型没有意义）。
##
## 设计：逐维度只在「明显偏高/偏低」时才说；四项都平 ⇒ 一句"平平常常"。
## 这样常态下只多一行，情绪起伏时才变长（省 token，也不稀释人设）。
static func describe(s: Dictionary) -> String:
	var st := clamp_state(s)
	var parts: Array = []
	var hi := 0.66
	var lo := 0.34
	if float(st[KEY_EXPRESSION]) >= hi:
		parts.append("话头足，想说点什么")
	elif float(st[KEY_EXPRESSION]) <= lo:
		parts.append("不想多话，能点头就不开口")
	if float(st[KEY_IMPRESSION]) >= hi:
		parts.append("容易往心里去")
	elif float(st[KEY_IMPRESSION]) <= lo:
		parts.append("不太往心里去，听过就过")
	if float(st[KEY_RECALL]) >= hi:
		parts.append("爱翻旧事")
	elif float(st[KEY_RECALL]) <= lo:
		parts.append("顾不上从前，只看眼前")
	if float(st[KEY_CREATIVITY]) >= hi:
		parts.append("心思活泛，想试试新法子")
	elif float(st[KEY_CREATIVITY]) <= lo:
		parts.append("只想照老规矩来")
	if parts.is_empty():
		return "你此刻心里平平静静。"
	return "你此刻的状态：%s。" % "；".join(parts)
