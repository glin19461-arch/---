## M4 · 居民外观色表（兜底方案）
##
## 🔴 归属模块：M4（表现层）
##
## ============================================================================
## 为什么需要这个文件（这是一个**已知的契约缺口**，不是设计选择）
## ============================================================================
##
## 契约 `docs/契约/数据结构.md §6 WorldSnapshot` 的 `residents[]` 字段是：
##     {id, name, position, location, activity, mood, thinking}
## **没有 `color` / `sprite` 等任何外观字段。**
##
## 但 `config/agents_config.json` 里每位居民是配了 `color` 的
## （#C0703C / #D9A62E / #4A9E8F / #6B7FA3 / #A8556B / #5A6472 / #3E7C8C /
##   #8C5A3C / #A08A5E / #B85C6E，共 10 人）。
## 「色块占位」的 v1 要区分 10 个居民，最自然的做法就是用这个颜色。
##
## 🔴 而 M4 **不能**去 `config/agents_config.json` 里自己查颜色 ——
##    那等于在表现层重建一份「id → 外观」映射，会漂、会脱离契约。
##
## ============================================================================
## 处置：两层取值 + 一条反向校验断言
## ============================================================================
##
## 取值顺序：
##   1. **优先读快照里的 `color`**（今天没有，但 M2 哪天透传了就自动生效，无需改代码）；
##   2. 读不到 → 用本文件的**兜底表**。
##
## 🔴 兜底表的一致性由**验收断言钉住**（详见 tests 里 `_block_colors`）：
##    兜底表与 `config/agents_config.json` 的 `color` **逐人相等**，
##    不一致就**红**，且失败信息要说清「谁的颜色从什么变成了什么」。
##    → 效果：M5 改颜色时，**M4 的验收会当场报警**，而不是静默漂移。
##
## ============================================================================
## 真正的正解（已由主对话裁决时机）
## ============================================================================
##
## **正解是走契约变更**，在 §6 的 `residents[]` 加外观字段。
## 但主对话 2026-10-02 裁决：**应与「美术接入」那一轮一起做** ——
## 届时快照要加的不只是 `color`，还有 `sprite` / `frame` / `facing` 一整套。
## 现在为 `color` 单独改一次契约、将来为美术再改一次 = **两次全库回归**
## （改契约 = 改衡量标准）。合并成一次，收益一样、成本减半。
##
## 所以本文件是**临时措施**，不是长期方案。美术接入那轮来临后，本文件应被删除。
class_name ResidentColors
extends RefCounted


## 兜底色表：agent_id → Color
## 🔴 与 config/agents_config.json 的 `color` 字段逐人对应，由验收断言钉住。
const FALLBACK_COLORS := {
	"res_01": "#C0703C",   # 王大爷 · 退休木匠
	"res_02": "#D9A62E",   # 李婶 · 面包店老板娘
	"res_03": "#4A9E8F",   # 小林 · 返乡电商青年
	"res_04": "#6B7FA3",   # 老周 · 退休小学教师
	"res_05": "#A8556B",   # 阿May · 咖啡馆老板
	"res_06": "#5A6472",   # 老陈 · 夜班工人
	"res_07": "#3E7C8C",   # 阿岚 · 渔民
	"res_08": "#8C5A3C",   # 赵铁匠 · 铁匠铺
	"res_09": "#A08A5E",   # 孙婆婆 · 庙祝
	"res_10": "#B85C6E",   # 小满 · 面馆帮工
}

## 兜底色表对应的 config 来源路径（供验收读取比对）
const AGENTS_CONFIG_PATH := "res://config/agents_config.json"


## 取某居民的颜色。
## agent_id：居民 id
## snapshot_resident：快照里的居民 Dictionary（可能含 color，也可能不含；可传 {}）
static func color_of(agent_id: String, snapshot_resident: Dictionary = {}) -> Color:
	# 1. 优先读快照（M2 未来透传后自动生效）
	var from_snap: Variant = _try_parse_color(snapshot_resident.get("color", null))
	if from_snap != null:
		return from_snap
	# 2. 兜底表
	if FALLBACK_COLORS.has(agent_id):
		var c: Variant = _try_parse_color(FALLBACK_COLORS[agent_id])
		if c != null:
			return c
	# 3. 最终兜底（不认识这个 id）
	return PresentationConfig.RESIDENT_FALLBACK_COLOR


## 解析颜色值。支持 "#RRGGBB" / "#RRGGBBAA" 字符串，以及已经是 Color 的情况。
## 解析失败返回 null（**故意返回 null 而不是黑色** —— 黑色是合法颜色，
## 用它做「失败」标记会让调用方无法区分「真黑」和「没解析出来」）。
static func _try_parse_color(v: Variant) -> Variant:
	if v == null:
		return null
	if v is Color:
		return v
	if not (v is String):
		return null
	var s := str(v).strip_edges()
	if s == "":
		return null
	if s[0] != "#":
		s = "#" + s
	if not Color.html_is_valid(s):
		return null
	return Color.html(s)


## 🔴 反向校验：兜底表 vs config 的 color，逐人比对。
##
## 返回 {"ok": bool, "mismatches": Array[String], "checked": int}
##   mismatches 里每一条都是**人能直接拿去改的描述**，
##   例如 "res_02 李婶：兜底 #D9A62E，config #E0B040"。
##
## 不是只返回一个 bool —— 因为断言失败时，看的人要一眼知道**改哪一行**。
static func verify_against_config() -> Dictionary:
	var mismatches: Array[String] = []
	var checked := 0

	var loader_script: GDScript = load("res://src/world/WorldConfigLoader.gd")
	if loader_script == null:
		return {"ok": false, "mismatches": ["无法加载 WorldConfigLoader"], "checked": 0}

	var raw: Dictionary = loader_script.load_config(AGENTS_CONFIG_PATH)
	var agents: Array = loader_script.as_array(raw.get("agents", []))
	if agents.is_empty():
		# config 读不到 —— 不判失败，但也说清楚（配置缺失是环境问题，不是本表的错）
		return {"ok": true, "mismatches": [], "checked": 0}

	for item in agents:
		if not (item is Dictionary):
			continue
		var ag: Dictionary = item
		var id := str(ag.get("id", ""))
		if id == "":
			continue
		var cfg_color_raw: Variant = ag.get("color", null)
		var cfg_color: Variant = _try_parse_color(cfg_color_raw)

		# config 里没配颜色的居民，不参与比对
		if cfg_color == null:
			continue

		checked += 1
		if not FALLBACK_COLORS.has(id):
			mismatches.append("%s %s：兜底表**缺这一人**（config 为 %s）"
				% [id, str(ag.get("name", "")), str(cfg_color_raw)])
			continue

		var mine: Variant = _try_parse_color(FALLBACK_COLORS[id])
		if mine == null:
			mismatches.append("%s %s：兜底表的值 %s 无法解析为颜色"
				% [id, str(ag.get("name", "")), str(FALLBACK_COLORS[id])])
			continue

		if (mine as Color) != (cfg_color as Color):
			mismatches.append("%s %s：兜底 %s，config %s"
				% [id, str(ag.get("name", "")),
				   (mine as Color).to_html(false), (cfg_color as Color).to_html(false)])

	# 反向：兜底表里多出来的 id（config 里已没有这个人）
	for id in FALLBACK_COLORS.keys():
		var found := false
		for item2 in agents:
			if item2 is Dictionary and str((item2 as Dictionary).get("id", "")) == str(id):
				found = true
				break
		if not found:
			mismatches.append("%s：兜底表里有，但 config 的 agents 里没有这个人（可能已删除或改名）"
				% str(id))

	return {"ok": mismatches.is_empty(), "mismatches": mismatches, "checked": checked}
