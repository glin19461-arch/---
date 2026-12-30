## M3 · PromptPack 组装器（生产版）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 职责：把 M2 的世界快照 + M3 的记忆/关系 + M5 的模板，组装成
##       `ILlm.request(pack, schema, meta)` 要的 PromptPack。
##
## 契约依据：
##   - `docs/契约/数据结构.md §4` PromptPack（blocks / history / temperature / max_output_tokens）
##   - `docs/契约/数据结构.md §4.1` trim_priority（0 = 永不截断）
##   - `docs/契约/数据结构.md §4.2` messages 组装（**history 最后一条必须 role="user"**）
##   - `src/llm/prompts/decision.tmpl` —— M5 的模板（**14 个变量**，模板头注释自证；
##     W-C72 起 +`player_history`）
##
## 🔴 为什么独立实现、不复用 `tests/PromptFixture.gd`：
##    那是**测试夹具**，其文件头明说「这不是产品代码。PromptPack 的正式组装归 M3」。
##    写两份必然漂 —— 但"漂"在这里是可接受的：夹具的作用是给 M1/M6 的测试提供稳定输入，
##    产品代码的作用是正确组装。验收用 L9「逐块同构」把两者钉在一起（漂了会报红）。
##
## 🔴 三个硬约束（来自 decision.tmpl 文件头 + verify_content.gd 自动检查）：
##    ① 全文必须出现 "json" 字样（DeepSeek response_format=json_object 要求）
##       —— 模板里本来就有，M3 只负责**不破坏**它（本类不裁块、不改文本）
##    ② 必须显式列出可用地点 ID 与居民 ID（不给清单时 target 语义合理率只有 22%）
##    ③ 输出要求块 trim_priority=0（永不截断）
##       —— 前两条是 M5 模板的责任，第三条是 M5 模板声明的；M3 负责**原样保留 trim_priority**
##
## 🔴 不碰 Godot 节点、不直连 HTTP、不直接改世界状态。
class_name PromptBuilder
extends RefCounted


const TEMPLATE_PATH := "res://src/llm/prompts/decision.tmpl"

## 🔴 第 5 步：对话模板（M5 于 2026-10-01 备好，v1）。
##
## 与 `decision.tmpl` 的关系（模板头 `:17-24` 自述）：
##   · decision = 「我现在该做什么」（从十个动作里挑一个，可能不是说话）
##   · dialogue = 「他刚跟我说了话，我怎么接」（重点是把话说出来）
##   · 🔴 **两者输出的 JSON 结构完全一样**（都用 `agent_decision` schema）——
##     居民被搭话时也可能不回答（沉默/走开/顶回去），靠 `action` 字段表达。
##   · 比 decision **多 1 个 `partner` 块** + 2 个变量（见下）
const DIALOGUE_TEMPLATE_PATH := "res://src/llm/prompts/dialogue.tmpl"

## 🔴 W-C17（2026-10-09）：每日总结模板（M5 早已备好 v1，契约 REQ-027 已批准）。
##
## 与 decision / dialogue 的关系：它**不是**"挑动作"也不是"接话"，而是
## **睡前自省** —— 产出一条 `reflection` 记忆（契约 `数据结构.md §5.1.1`）。
## 变量比 decision.tmpl 少（复用 persona_lines/day/today_seed/status 4 个）
## 且**多一个专属变量** `today_events`（由 `build_today_events()` 拼）。
const DAILY_SUMMARY_TEMPLATE_PATH := "res://src/llm/prompts/daily_summary.tmpl"

## 🔴 玩家的**显示名**（只用于 prompt 里的称谓，不参与任何判定）。
##
## 🔴 W-C29（2026-10-04）更正：本段原写「玩家**不在** `residents_index` 里」——
##    **已被 P1 推翻**：M2 现在把玩家**无条件**追加进 `others` / `residents_index`
##    （带 `is_player: true`；`distance_tiles` 视玩家位置是否就绪而定，**缺席 = 未知**）。
##    所以"从视图查不到玩家"**不再是理由** ⇒ 显示名改由**契约常量单点定义**（理由见下）。
##   契约（`数据结构.md §3.1.2`，M0 2026-10-03 新增）已定义了玩家的 **id**：
##   `ContractTypes.PLAYER_ID == "player"`；本常量是它的**显示名**对应物。
##
## 🔴 **2026-10-04：本文件那份定义已删除，改为引用契约** ——
##    原注释写「别处不许再写第二个"玩家"字面量」，但 `ContractTypes` 里也有一个
##    ⇒ **两条路 = 漂移源**（`Types.gd:93` 早登记过「值相同纯属巧合」）。
##    ⇒ 现在**唯一来源 = `ContractTypes.PLAYER_DISPLAY_NAME`**。

## 自然语言化阈值（分级值契约未定义，M3 初版自定 + M0 已批准追认）
## 🔴 属表述层措辞，不是规则发明 —— 阈值本身不参与任何判定。
## 🔴🔴 W-C98（2026-11-03）：**方向以契约为准** —— `数据结构.md §2` 定死
##    `"hunger": 0..100，越高越饿` ⇒ hunger 分支必须用 `>=`（高 = 饿），
##    与 `energy`（越高越精神 ⇒ `<=`）**方向相反**。原注释写「越高越饱」是错的，
##    已把 hunger 三档整体翻面（80 饿得慌 / 55 有点饿 / 30 不饿也不饱）。
const HUNGER_VERY_HUNGRY := 80
const HUNGER_HUNGRY := 55
const HUNGER_SLIGHTLY := 30
const ENERGY_EXHAUSTED := 20
const ENERGY_TIRED := 45
const ENERGY_SLIGHTLY := 70

## 🔴 today_seed 按 category 分派的"感知口径"前缀。
##
## 为什么这么设计（而不是改写 desc）：
##   M5 的红线（`config/seed_events.json:_red_line`）明令
##   「desc 只提供『发生了什么』，绝不写居民该怎么反应」——
##   所以 M3 **不得改写 desc 内容**（那是代居民做决定）。
##   M3 能做的是给居民一个「这是哪一类事」的感知标签。
##
## 🔴 为什么必须分派（M0 审批 §1.2-④ 的硬要求）：
##   M4 曾把 `daily_seed` 当"天气"显示（假绿形态⑤语义假绿）——
##   3/4 的日子会显示成"天气：有人在镇上丢了一个钱包"。
##   若 M3 只按 weather 一种口径渲染，会犯**同一个错**。
##   ⇒ 验收 L9b 断言「4 类各渲染一次、措辞互不相同」。
const SEED_CATEGORY_PREFIX := {
	"weather": "【天气】",
	"object": "【镇上的物件】",
	"person": "【来的人】",
	"event": "【镇上的事】",
	# P2-A：第 5 类「人际冲突/积怨」。措辞刻意与 `event` 的【镇上的事】区分 ——
	# 合并措辞 = 白加类别（LLM 读不出"这是摩擦"）。
	# 🔴 键集必须与 `ContractTypes.SEED_CATEGORIES` **恰好相等**（有断言锁死）。
	"conflict": "【镇上的摩擦】",
}

## category 缺省/非法时的兜底前缀（不猜、不丢，标为"今天的事"）
const SEED_PREFIX_FALLBACK := "【今天的事】"


# ============================================================
# 模板解析
# ============================================================

## 解析 `=== block: <label> | trim_priority=<n> === ... === end ===`
## 返回 `[{label, text, trim_priority}, ...]`；段外的行（文件头注释）一律丢弃。
##
## 🔴 段外注释不花钱（解析器丢弃），所以模板头可以写多少注释。
static func load_blocks(template_path: String = TEMPLATE_PATH) -> Array:
	var f := FileAccess.open(template_path, FileAccess.READ)
	if f == null:
		push_error("PromptBuilder: 打不开模板 %s" % template_path)
		return []
	var text := f.get_as_text()
	f.close()

	var blocks: Array = []
	var label := ""
	var prio := 0
	var buf := PackedStringArray()

	for raw in text.split("\n"):
		var line := str(raw)
		var t := line.strip_edges()

		if t.begins_with("=== block:"):
			var inner := t.substr("=== block:".length()).replace("===", "").strip_edges()
			var segs := inner.split("|")
			label = str(segs[0]).strip_edges()
			prio = 0
			if segs.size() > 1:
				var pseg := str(segs[1]).strip_edges()
				if pseg.contains("="):
					prio = int(str(pseg.split("=")[1]).strip_edges())
			buf = PackedStringArray()
			continue

		if t == "=== end ===":
			blocks.append({
				"label": label,
				"text": "\n".join(buf).strip_edges(),
				"trim_priority": prio,
			})
			label = ""
			continue

		if label != "":
			buf.append(line)

	return blocks


## `{{key}}` 替换。返回替换后的文本；未匹配的占位符**原样留下**
## （好让调用方/验收能检出残留，而不是静默变空）。
static func fill(text: String, vars: Dictionary) -> String:
	var out := text
	for k in vars.keys():
		out = out.replace("{{" + str(k) + "}}", str(vars[k]))
	return out


## 找出文本里残留的 `{{xxx}}` 占位符（返回去重后的名字数组）。
## 用途：验收 L8「零残留」。
static func find_placeholders(text: String) -> Array:
	var out: Array = []
	var re := RegEx.new()
	re.compile("\\{\\{([a-z_]+)\\}\\}")
	for m in re.search_all(text):
		var name := m.get_string(1)
		if not out.has(name):
			out.append(name)
	return out


# ============================================================
# 变量构造（12 个 + 可选 extra）
# ============================================================

## 由世界快照 + M3 认知状态构造模板变量。
##
## 入参：
##   view        —— `IWorld.get_agent_view()` 的返回（M2）
##   resident    —— `IWorld.get_resident()` 的返回（M2，读 relations）
##   memories    —— `MemoryStream.retrieve(...)` 的返回（**注意是带 score 的包装数组**）
##   goal        —— 当前日程块的目标（M3 从 view.schedule 拼）
##   extra       —— 可选，**追加**到结果里的额外变量（第 5 步：dialogue 用，
##                  传 `{"partner_name": ..., "partner_line": ...}`）。
##                  📌 这里原先留着一行 `rules_hint` 的"扩展位"注释（从未进签名）——
##                     现在扩展位真的用上了，由 `extra` 取代。
##
## 返回：12 键的 vars 字典（键名与 decision.tmpl 一一对应）；`extra` 非空时再多几键。
static func build_vars(view: Dictionary, resident: Dictionary, memories: Array,
		goal: String, extra: Dictionary = {}) -> Dictionary:
	var ss: Dictionary = view.get("self_state", {})
	var tm: Dictionary = view.get("time", {})

	var out: Dictionary = {
		# 1. persona —— 🔴 trim_priority=0，永不截断（M3 原样透传）
		"persona_lines": str(view.get("persona_lines", "")),
		# 2. 位置名（M2 给的是 id → 名字已在 location_name）
		"place": str(ss.get("location_name", ss.get("location", ""))),
		# 3~4. 时间
		"day": int(tm.get("day", 1)),
		"time": str(tm.get("game_time", "")),
		# 5. 当日种子 —— 🔴 按 category 分派措辞（见 SEED_CATEGORY_PREFIX）
		"today_seed": render_today_seed(view.get("daily_seed", {})),
		# 6. 生理/心情 —— 自然语言化（M3 职责，见 GameState.get_agent_view 注释）
		"status": render_status(ss),
		# 7. 关系（M3 拼多行）
		"relations": render_relations(resident.get("relations", {}), view),
		# 8. 当前目标（M3 拼）
		"goal": goal,
		# 9. 记忆（M3 拼多行）
		"memories": render_memories(memories),
		# 10. 动作白名单
		"action_list": " / ".join(PackedStringArray(ContractTypes.ACTION_WHITELIST)),
		# 11~12. 地点 / 居民清单
		"place_list": render_place_list(view.get("places_index", [])),
		"resident_list": render_resident_list(view.get("residents_index", [])),
	}

	# 🔴 第 5 步：`dialogue.tmpl` 比 `decision.tmpl` **多 2 个变量**
	#    （`partner_name` / `partner_line`，模板头 `:49-51` 明写"必须通知 M3"）。
	#    用 `extra` **追加**，不动上面那 12 个键 ⇒ 既有 `build_pack` 的调用处零改动。
	for k in extra.keys():
		out[str(k)] = extra[k]
	return out


## 🔴 当日种子的自然语言化 —— **按 category 分派前缀**。
##
## 契约 §12：`daily_seed = {id, category, desc, weight}`，category ∈ SEED_CATEGORIES。
## 措辞**不改 desc 正文**（M5 红线：desc 不写居民反应）。
static func render_today_seed(seed: Dictionary) -> String:
	if seed.is_empty():
		return "（今天和往常一样，没什么特别的）"
	var desc := str(seed.get("desc", "")).strip_edges()
	if desc == "":
		return "（今天和往常一样，没什么特别的）"
	var cat := str(seed.get("category", ""))
	var prefix: String = SEED_CATEGORY_PREFIX.get(cat, SEED_PREFIX_FALLBACK)
	return "%s%s" % [prefix, desc]


## 生理状态 + 心情 → 一句话（如「有点饿（饿度 62），精神头还行，心情平静」）。
##
## 🔴 阈值口径：分级值契约未定义 → M3 初版自定，M0 已批准追认（表述层措辞）。
##    🔴🔴 W-C98（2026-11-03）：`hunger` 的**方向由契约 §2 定死** ——
##       `hunger` **越高越饿**（M2 `_apply_needs` 每小时 +3、`eat` −35）；
##       `energy` **越高越精神**。两者方向**相反**，下面两个函数用相反的比较。
static func render_status(ss: Dictionary) -> String:
	# 🔴 W-C98b（P2-1）：hunger 高=饿 ⇒ 缺字段取"好"端 0（饱），与 energy 默认 100 对称并与 LocalRules 统一。
	var hunger := int(ss.get("hunger", 0))
	var energy := int(ss.get("energy", 100))
	var mood := str(ss.get("mood", ""))

	return "%s，%s，心情%s" % [_hunger_text(hunger), _energy_text(energy),
			mood if mood != "" else "平静"]


static func _hunger_text(hunger: int) -> String:
	# 🔴 W-C98：hunger **越高越饿**（契约 §2）⇒ 从高到低判，用 `>=`。
	if hunger >= HUNGER_VERY_HUNGRY:
		return "饿得慌（饿度 %d）" % hunger
	if hunger >= HUNGER_HUNGRY:
		return "有点饿（饿度 %d）" % hunger
	if hunger >= HUNGER_SLIGHTLY:
		return "不饿也不饱（饿度 %d）" % hunger
	return "刚吃饱（饿度 %d）" % hunger


static func _energy_text(energy: int) -> String:
	if energy <= ENERGY_EXHAUSTED:
		return "累得快撑不住（精力 %d）" % energy
	if energy <= ENERGY_TIRED:
		return "有点乏（精力 %d）" % energy
	if energy <= ENERGY_SLIGHTLY:
		return "精神头还行（精力 %d）" % energy
	return "精神头很足（精力 %d）" % energy


## 关系 → 多行文本。形如：
##   `老周：好感+15，熟识度40（老棋友）`
## 🔴 关系数值**只读不造**：delta 属 LLM 判定（`RelationshipIndex` 明确不自己造）。
static func render_relations(relations: Variant, view: Dictionary) -> String:
	if not (relations is Dictionary) or (relations as Dictionary).is_empty():
		return "（你和其他人还没有什么交情）"
	var names := _name_map(view.get("residents_index", []))
	# 🔴 第 5 步：玩家**不在** `residents_index` 里（那是"其他居民"表），单独补一条映射。
	#    🔴 W-C29（2026-10-04）更正：**后半句已被 P1 推翻** —— 玩家现在**在** `residents_index`
	#      里（见 `render_resident_list` 的函数头）。⇒ **下面这行已是冗余**
	#      （`_name_map()` 会带上玩家条目的 `name`）。
	#      🔴 **但保留它**：`render_relations()` 是**纯函数**，可能收到**不含玩家**的 view
	#      （测试里手搭的 view）⇒ 留着是**防御**，不是死代码。
	#      ⚠️ 删它之前先确认**所有调用方**的 view 都含玩家条目。
	#    否则玩家搭话后 `relations["player"]` 会渲染成 `player：好感+0，熟识度0` ——
	#    ⚠️ **不崩**（`:249` 的回退是 id 本身），但 prompt 里出现生 id 不体面，
	#    且会让模型误以为有个叫 "player" 的居民。
	names[ContractTypes.PLAYER_ID] = ContractTypes.PLAYER_DISPLAY_NAME
	var rows := PackedStringArray()
	# 🔴 稳定顺序：按 target_id 字典序（保证可复现，不依赖 Dictionary 遍历顺序）
	var keys: Array = (relations as Dictionary).keys()
	keys.sort()
	for tid in keys:
		var r: Variant = (relations as Dictionary)[tid]
		if not (r is Dictionary):
			continue
		var d: Dictionary = r
		var who := str(names.get(str(tid), str(tid)))
		var aff := int(d.get("affinity", 0))
		var fam := int(d.get("familiarity", 0))
		var label := str(d.get("label", ""))
		var tail := ("（%s）" % label) if label != "" else ""
		rows.append("%s：好感%s%d，熟识度%d%s" % [who, "+" if aff >= 0 else "", aff, fam, tail])
	return "\n".join(rows)


## 🔴 W-C72：把「跟玩家之前说过的话」铺成多行文本（供 `decision.tmpl` 的 `{{player_history}}`）。
##
## 入参是 `ResidentAgent._player_dialogue`（内存缓冲），形如：
##   `[{role:"user", content:"你好", at_abs:108600}, ...]`
##
## 输出形如（**玩家说的话带「玩家」前缀，居民自己回的缩进一级**）：
##   （最后一句在 24 分钟前，同一天）
##   [15:10] 玩家：你好
##   [15:11]   你：你谁啊？
##
## 🔴🔴 W-C75 步骤②（2026-10-11 · **用户给的判据**）：
##   用户原话：「**我们早上说话，下午遇见，提及上午的事会说"今早你~~"，而不是"上次你~~"；
##   第二天提及前一天的事我们才会说"昨天你~"或者"上次你~"**」
##   ⇒ 判据 = **时间距离**，不是会话边界。而此前历史条目**只有 role+content、没有时间**
##     ⇒ LLM 不知道那话是 1 分钟前还是 1 天前 ⇒ 只能瞎猜措辞 ⇒ 出戏（实测老周说
##     「**刚才没问完**」而实际只隔 2 分钟、又说「你**上回**说学习」）。
##   ⇒ 本函数现在做两件事：① 每行带 `[时:分]` 游戏时刻；② **首行给一句距离提示**
##     （"同一天 / 跨天" + 分钟数）—— 光给时刻 LLM 未必会算差，得把结论也写出来。
##
## 🔴 三条设计约束：
##   ① **标注 speaker**，不能只铺裸文本 —— 走本模板的 `T5`/`T3`/`T4` 的**对面可能是居民**
##      （不是玩家）⇒ 必须让模型一眼看出"这是**跟玩家**说的话"，不是"跟眼前这人说的"。
##   ② **滤脏**（与 `build_dialogue_pack` 的 history 同口径）：非法 role / 空 content 一律丢。
##   ③ 返回**空串**表示"从没跟玩家说过话" ⇒ 调用方据此**整块不发**（见 `build_pack`）。
##   ⚠️ **向后兼容**：条目没有 `at_abs`（老数据 / 单测手工构造）⇒ **不加时刻、不加距离提示**，
##      输出与 `W-C72` 时**逐字相同**（既有断言不受影响）。
static func render_player_history(prior_history: Array, now_abs: int = -1) -> String:
	var rows := PackedStringArray()
	# ① 距离提示（只在不空时加）—— 放在最前面，LLM 先看到"过了多久"再读内容
	var hint := _history_span_hint(prior_history, now_abs)
	if hint != "":
		rows.append(hint)
	for h in prior_history:
		if not (h is Dictionary):
			continue
		var role := str((h as Dictionary).get("role", ""))
		if role != "user" and role != "assistant":
			continue
		var content := str((h as Dictionary).get("content", "")).strip_edges()
		if content == "":
			continue
		var stamp := _history_clock_stamp(int((h as Dictionary).get("at_abs", -1)))
		if role == "user":
			rows.append("%s玩家：%s" % [stamp, content])
		else:
			rows.append("%s  你：%s" % [stamp, content])
	return "\n".join(rows)


## 🔴 W-C75 步骤②：历史的**时刻前缀**（`[15:10] `）。`at_abs < 0` ⇒ **空串**（不写时刻）。
##
## `at_abs` = **游戏累计秒**（`TriggerJudge.abs_seconds(day, gsec)` 同口径）；
##   只有当日时刻有意义 ⇒ 取模到一天之内。
static func _history_clock_stamp(at_abs: int) -> String:
	if at_abs < 0:
		return ""
	var gsec := at_abs % ContractTypes.SECONDS_PER_GAME_DAY
	return "[%02d:%02d] " % [int(gsec / 3600) % 24, int(gsec / 60) % 60]


## 🔴 W-C75 步骤②：**距离提示**（"最后一句在 N 分钟前，同一天" / "N 天前"）。
##
## 为什么要有这一行：光给每行时刻，LLM **未必会算差**（它可能只看到一串时刻）。
##   ⇒ 直接把结论写给它是**必要**的（用户给的判据就是"时间距离决定措辞"）。
## 返回 `""`：`now_abs < 0` / 历史里没有带时刻的条目 / 时刻晚于现在（异常）⇒ 不加这行。
static func _history_span_hint(prior_history: Array, now_abs: int) -> String:
	if now_abs < 0:
		return ""
	# 取**最后一条**带时刻的条目（那就是"上次说话"）
	var last_at := -1
	for h in prior_history:
		if not (h is Dictionary):
			continue
		var at := int((h as Dictionary).get("at_abs", -1))
		if at >= 0:
			last_at = at
	if last_at < 0 or now_abs < last_at:
		return ""
	var delta := now_abs - last_at
	var day_sec := int(ContractTypes.SECONDS_PER_GAME_DAY)
	if delta < 60 and int(now_abs / day_sec) == int(last_at / day_sec):
		return "（上一句就在刚刚，同一天）"
	if int(now_abs / day_sec) != int(last_at / day_sec):
		var days := int(now_abs / day_sec) - int(last_at / day_sec)
		if days == 1:
			return "（上一句是**昨天**说的）"
		return "（上一句是 **%d 天前**说的）" % days
	if delta < 3600:
		return "（上一句在 **%d 分钟前**，同一天）" % int(delta / 60)
	return "（上一句在 **%d 小时前**，同一天）" % int(delta / 3600)


## 记忆 → 多行文本。形如：
##   `[Day3 14:20] 老周今天脸色发白`
## 🔴 入参是 `MemoryStream.retrieve()` 的返回：`[{entry, score, ...}, ...]`。
##    本函数**兼容**两种形态（包装数组 / 裸 entry 数组），免得调用方拼错导致静默空。
## 🔴 时间前缀：契约 §5.1.3 要求「必须带 `[DayD HH:MM]`」（M5 规范 §3.1）。
static func render_memories(memories: Array) -> String:
	if memories.is_empty():
		return "（你最近没经历什么特别的事）"
	var rows := PackedStringArray()
	for item in memories:
		var e := _unwrap_entry(item)
		if e.is_empty():
			continue
		var content := str(e.get("content", "")).strip_edges()
		if content == "":
			continue
		rows.append("%s %s" % [_mem_prefix(e), content])
	if rows.is_empty():
		return "（你最近没经历什么特别的事）"
	return "\n".join(rows)


## 从 retrieve() 的包装项里取 entry；若已是裸 entry 则原样返回。
static func _unwrap_entry(item: Variant) -> Dictionary:
	if not (item is Dictionary):
		return {}
	var d: Dictionary = item
	if d.has("entry") and d["entry"] is Dictionary:
		return d["entry"]
	# 裸 entry（要求至少有 content 字段，否则视为无效）
	if d.has("content"):
		return d
	return {}


## `[DayD HH:MM]` 前缀。由记忆自带的 day / game_seconds 算 HH:MM。
static func _mem_prefix(e: Dictionary) -> String:
	var day := int(e.get("day", 1))
	var gsec := int(e.get("game_seconds", 0))
	var hh := int(gsec / 3600) % 24
	var mm := int(gsec / 60) % 60
	return "[Day%d %02d:%02d]" % [day, hh, mm]


## `game_seconds` → `HH:MM`（24 小时制，只取时分）。
static func _hhmm(sec: int) -> String:
	return "%02d:%02d" % [int(sec / 3600) % 24, int(sec / 60) % 60]


## W-C17：把「今天经历过的事」拼成多行自然语言（供 `daily_summary.tmpl` 的 `{{today_events}}`）。
##
## 🔴 入参是 `MemoryStream.retrieve()` 的返回（`[{entry, idx→已删, score, ...}]`，见 `:131`）——
##    取 `entry` 而非外层（用 `_unwrap_entry()` 兼容裸 entry 数组）。
##    条目字段见 `MemoryStream.REQUIRED_FIELDS`（`MemoryStream.gd:32`）。
##
## 口径：只取 `entry.day == today`，按 `importance` 降序取前 `limit` 条，带 `[DayD HH:MM]` 前缀。
##    ⚠️ `importance` 相同时的顺序**不保证稳定**（GDScript sort_custom 非稳定）——
##       本函数只用于"喂给 LLM 的多行文本"，不参与判定，故不引入 tie-breaker。
static func build_today_events(memories: Array, today: int, limit: int = 8) -> String:
	var picked: Array = []
	for m in memories:
		var e := _unwrap_entry(m)
		if e.is_empty():
			continue
		if int(e.get("day", -1)) != today:
			continue
		picked.append(e)
	picked.sort_custom(func(a, b): return int(a.get("importance", 0)) > int(b.get("importance", 0)))
	var lines: Array = []
	for i in range(mini(limit, picked.size())):
		var e: Dictionary = picked[i]
		lines.append("[Day%d %s] %s" % [int(e.get("day", 0)),
				_hhmm(int(e.get("game_seconds", 0))), str(e.get("content", ""))])
	return "\n".join(lines)


## 地点清单 → `id(名字)、id(名字)`
static func render_place_list(places: Array) -> String:
	var parts := PackedStringArray()
	for p in places:
		if p is Dictionary:
			parts.append("%s(%s)" % [str((p as Dictionary).get("id", "")),
					str((p as Dictionary).get("name", ""))])
	return "、".join(parts)


## 居民 / 玩家清单 → `id(名字，距 N 格)`；🔴 距离**未知**（键缺席）⇒ `id(名字，不知在何处)`。
##
## 🔴 W-C29（2026-10-04）：本函数**渲染距离**。为什么必须做 ——
##    真机实测：一位居民**在自己铺子里**（离玩家 ≈2900 px）却写下「**门口站个生面孔**」
##    并对着玩家说话。根因不是"位置放错了"，是这份清单**只有 `id(name)`、没有距离**，
##    而 `others` **无条件含玩家** ⇒ LLM 只能照着"名单里有这个人"编出一句话。
##
## 🔴 契约硬约束（`接口定义.md §2.9`，M2 2026-10-04 落地）：
##   ① 单位 = **格**（与 `get_nearby_agents(id, radius)` 的 radius 同口径）；
##   ② 🔴 **字段缺席 = 距离未知** —— 判据**唯一**是 `.has("distance_tiles")`。
##      **禁止** `.get("distance_tiles", 0)`（那会把"不知道他在哪"变成"就贴着我"，
##      正是本单要修的那个病）⇒ 本函数用**显式分支**，两条路渲染成**不同文本**；
##   ③ 玩家条目**不得渲染成"玩家"**（用户裁定：居民世界里他是一个人，不是"游戏玩家"）
##      ⇒ 只用 `name`（= `ContractTypes.PLAYER_DISPLAY_NAME`），**不读 `is_player`**。
##
## ⚠️ 本函数的输出**同时进两个模板**（`decision.tmpl` / `dialogue.tmpl` 的 `{{resident_list}}`）
##    ⇒ 改一处、两个都变（**不是 bug**；验收对两条路径各覆盖一条）。
static func render_resident_list(residents: Array) -> String:
	var parts := PackedStringArray()
	for a in residents:
		if a is Dictionary:
			parts.append(render_resident_entry(a))
	return "、".join(parts)


## 单条「居民 / 玩家」的渲染 —— 🔴 **距离判据的唯一落点**（正反验证都走它）。
##
##   有距离 ⇒ `res_02(李婶，距 3 格)`
##   缺席   ⇒ `player(新来的邻居，不知在何处)`
##
## 🔴 「不知在何处」是**显式分支**，**不是**"距离为 0 的兜底" —— 两者在真机里**语义相反**：
##    0 格 = "他真的就站在我旁边"；缺席 = "我压根不知道他在哪"。
##    ⚠️ 判据是 `.has()` 而非 `.get(..., 0)`，见 `render_resident_list` 的函数头 ②。
static func render_resident_entry(entry: Dictionary) -> String:
	var id := str(entry.get("id", ""))
	var nm := str(entry.get("name", ""))
	if entry.has("distance_tiles"):
		return "%s(%s，距 %d 格)" % [id, nm, int(entry["distance_tiles"])]
	return "%s(%s，不知在何处)" % [id, nm]


## 当前日程块目标 → `activity（去 place 名）` 或 `activity`
static func render_goal(view: Dictionary) -> String:
	var sched: Dictionary = view.get("schedule", {})
	var cur: Dictionary = sched.get("current_block", {})
	if cur.is_empty():
		return "（没有特别的打算，随便走走）"
	var act := str(cur.get("activity", "")).strip_edges()
	var pid := str(cur.get("place", "")).strip_edges()
	if pid == "" or pid == str((view.get("self_state", {}) as Dictionary).get("location", "")):
		return act if act != "" else "（随便走走）"
	var nm := str(_name_map(view.get("places_index", [])).get(pid, pid))
	return "%s（去%s）" % [act, nm] if act != "" else "去%s" % nm


# ============================================================
# 组装 PromptPack
# ============================================================

## 组装完整 PromptPack（契约 §4）。
##
## 入参：
##   view / resident / memories  —— 见 build_vars()
##   temperature                 —— 可选覆盖（T3 冲突类建议 0.8，见 llm_config）
##   trigger_reason              —— 🆕 **触发本次决策的起因**（一句话，来自 TriggerJudge
##                                  经 `DecisionRouter` 的原样透传）。**默认 "" ⇒ 既有调用零改动**。
##   prior_history               —— 🆕 **W-C72**：跟玩家之前聊过的话（`ResidentAgent._player_dialogue`）。
##                                  **默认 `[]` ⇒ 既有调用零改动**。渲染见 `render_player_history()`；
##                                  空 ⇒ `player_history` 块**整块不发**（同 `trigger_reason`）。
##
## 🔴🔴 `trigger_reason` 的三条约定（2026-10-04 · `W-C30` 甲-A，M0 批）：
##   ① **空值不发块** —— `trigger_reason` 为空时，`trigger_reason` 块**整块不发出**。
##      为什么必须这样：模板（M5 的 `decision.tmpl`）里那个块是**常驻**的，
##      但"起因"这种东西**只有语义靠它承载的触发器才有**（如 T10「玩家就在附近」）。
##      若空值也发 ⇒ 模型看到「你此刻被叫住的原因：（空）」⇒ 比不发更糟（凭空多一句废话）。
##   ② **闸门在调用方**（`ResidentAgent`），不在本函数 —— 本函数只做"空值不发"这一条，
##      **不判断 trigger**（"哪个触发器该带起因"是语义判断，归 `ResidentAgent` 的 `if`）。
##      ⚠️ 这条分工是**故意的**：将来「甲-B」放开到全部 trigger 时，只需删 `ResidentAgent`
##      那一行的 `if`，**本函数一行都不用动**（结构上天然支持逐步放开）。
##   ③ **不复用 T9 的 `partner`/`partner_overheard` 那套** —— 那套是"两块互斥、必选其一"，
##      本块是"有值才发"，**语义不同，不要合写**（合写会让将来的读者以为存在一个
##      "必须发出去的起因块"）。
##
## 返回：
##   {
##     "agent_id": String,
##     "call_type": "decision",
##     "blocks": [{label, text, trim_priority}, ...],
##     "history": [{role:"user", content:...}],   # 🔴 末条必须 role="user"
##     "temperature": float,
##     "max_output_tokens": int,
##     "schema_name": "agent_decision",
##   }
static func build_pack(view: Dictionary, resident: Dictionary, memories: Array,
		temperature: float = 0.4, max_output_tokens: int = 400,
		trigger_reason: String = "", prior_history: Array = [],
		now_abs: int = -1, soul_note: String = "") -> Dictionary:
	var agent_id := str(view.get("agent_id", ""))
	var goal := render_goal(view)
	# 🔴 W-C77f③：跟随意图行 —— 模型必须知道自己在跟谁、跟了多久，才可能"自己决定回去"。
	goal = _append_follow_note(goal, view, resident)
	# 🔴 W-C83：灵魂状态行 —— 让模型看到"此刻的他"，不是静态人设。
	goal = _append_soul_note(goal, soul_note)
	# 🔴 W-C72：把「跟玩家聊过的话」铺成多行文本（变量 `player_history`）。
	#    走 `build_vars` 的 `extra` 机制（与 `dialogue.tmpl` 的 partner 变量同一路数）。
	var player_history := render_player_history(prior_history, now_abs)
	# 🔴 复用 `build_vars` 的 `extra` 机制（与 `dialogue.tmpl` 那 2 个变量同一路数）——
	#    不动上面那 12 个键 ⇒ 既有调用处零改动。
	var vars := build_vars(view, resident, memories, goal,
			{"trigger_reason": trigger_reason, "player_history": player_history})

	var blocks: Array = []
	for b in load_blocks():
		var lbl := str((b as Dictionary)["label"])
		# 🔴 甲-A 的闸门之一（见函数头 ①）：起因为空 ⇒ 整块不发。
		#    ⚠️ 判据是**标签相等**，不是"文本为空" —— `fill()` 会把 `{{trigger_reason}}`
		#    替换成空串，但块头那行「【你此刻被叫住的原因】」还在 ⇒ 只查文本会漏。
		if lbl == "trigger_reason" and trigger_reason.is_empty():
			continue
		# 🔴 W-C72：同理 —— 没跟玩家说过话（`_player_dialogue` 为空）⇒ 整块不发。
		#    否则模型会看到「你跟这位玩家之前聊过的话：（空）」= 凭空多一句废话，
		#    且会诱导模型"没话找话"（正是本单要治的"又问新来的吧"）。
		#    ⚠️ 判据用渲染后的 `player_history`（与块头「（离现在近的排在后面）」同源），
		#    不是 `prior_history.size()` —— 后者含被滤掉的脏项（空 content / 非法 role）。
		if lbl == "player_history" and player_history.is_empty():
			continue
		blocks.append({
			"label": lbl,
			"text": fill(str((b as Dictionary)["text"]), vars),
			"trim_priority": int((b as Dictionary)["trim_priority"]),
		})

	return {
		"agent_id": agent_id,
		"call_type": "decision",
		"blocks": blocks,
		# 🔴 契约 §4.2：history 最后一条必须是 role="user"
		"history": [{"role": "user", "content": _closing_question(view)}],
		"temperature": temperature,
		"max_output_tokens": max_output_tokens,
		"schema_name": "agent_decision",
	}


## 组装「回一句话」的 PromptPack（第 5 步 · `call_type = "dialogue"`）。
##
## 入参：
##   view / resident / memories  —— 同 build_pack
##   partner_name                —— 正在跟你说话的那个人的**显示名**（玩家 → PLAYER_DISPLAY_NAME）
##   partner_line                —— 他刚说的那句话**原文**（必须与 history 末条一致）
##   temperature / max_output_tokens —— 同 build_pack
##
## 🔴 三个契约硬要求（都来自 `dialogue.tmpl` 文件头，不是我定的）：
##   ① 模板 = `dialogue.tmpl`（`:17-24` 说清了与 decision 的区别）
##   ② schema **复用** `agent_decision`（`:21`「两者输出的 JSON 结构完全一样」）——
##      不新增 schema：那要动 M1 的注册表与 JSONValidator，属越界。
##   ③ `history` 末条必须 `role="user"` 且内容是**对方刚说的那句话**（`:53-56`）。
##
## ⚠️ `target` 不在这里填 —— dialogue 路径上 target 由 `ResidentAgent` 强制覆盖成
##    `ContractTypes.PLAYER_ID`（路由决定，不由 LLM 产出；依据同 `trigger`，见 `数据结构.md §3.0.1`）。
static func build_dialogue_pack(view: Dictionary, resident: Dictionary, memories: Array,
		partner_name: String, partner_line: String,
		temperature: float = ContractTypes.TEMPERATURE_NORMAL,
		is_overheard: bool = false,
		overheard_target_name: String = "",
		max_output_tokens: int = 400,
		prior_history: Array = [], soul_note: String = "") -> Dictionary:
	var agent_id := str(view.get("agent_id", ""))
	var goal := render_goal(view)
	# 🔴 W-C77f③：跟随意图行（对话路径同款）
	goal = _append_follow_note(goal, view, resident)
	# 🔴 W-C83：灵魂状态行 —— 让模型看到"此刻的他"，不是静态人设。
	goal = _append_soul_note(goal, soul_note)
	var vars := build_vars(view, resident, memories, goal, {
		"partner_name": partner_name,
		"partner_line": partner_line,
		# 🔴 2026-10-04（T9 旁听 · L2 跨第三方）：模板 v2 起有**两个互斥的 partner 块**
		#    （`partner` / `partner_overheard`，M5 改的措辞）⇒ 由**本函数**按
		#    `is_overheard` 只发一块（见下方过滤），本变量只供 `partner_overheard` 块渲染。
		#    🔴 变量名 `partner_overheard_target` 是**与 M5 的约定**（模板文件头已列明）。
		"partner_overheard_target": overheard_target_name,
	})

	var blocks: Array = []
	for b in load_blocks(DIALOGUE_TEMPLATE_PATH):
		var lbl := str((b as Dictionary)["label"])
		# 🔴🔴 2026-10-04（T9 旁听 · M5 的模板 v2）：`partner` 与 `partner_overheard`
		#    是**互斥的两个块** —— 同一时刻**只能发出去一块**。
		#    ⇒ 由本函数按 `is_overheard` 过滤（模板是纯文本，它自己没法"二选一"）。
		#    ⚠️ 漏了这一步的后果：两块**同时**进 prompt ⇒ 模型同时看到
		#       「有人跟你说话」和「你旁听到 A 对 B 说」⇒ 语义自相矛盾，
		#       且中文正文凭空多 ~60 字（长度告警/成本都跟着错）。
		if lbl == "partner" and is_overheard:
			continue
		if lbl == "partner_overheard" and not is_overheard:
			continue
		blocks.append({
			"label": lbl,
			"text": fill(str((b as Dictionary)["text"]), vars),
			"trim_priority": int((b as Dictionary)["trim_priority"]),
		})

	# ---- 🔴 W-C69：把「之前几轮」拼进 history（甲方案 = M3 内存缓冲）----
	#
	# 起因（用户 2026-10-09 试玩，**第二次**报同一问题）：居民**反复念人设首句**。
	#   实测：玩家换 5 种说法（`我想找你聊天`/`你好,聊天`/`你好`/`找你`×2）⇒ 王大爷
	#   **6 次回复里 5 次逐字相同**「你哪来的？找谁？」= 其 `personality.lines` 原句。
	# 根因：本函数此前把 `history` **写死成 1 条 `user`**（旧代码见 git 历史），
	#   `assistant` 侧**恒空** ⇒ 居民看不到自己刚回过什么 ⇒ 每次都像第一次见面。
	# 契约依据（**不用改契约**）：`数据结构.md:415-418` 的权威示例**本就是两条往返**
	#   （`user` + `assistant`）、`:435` 明写 `role` ∈ {user, assistant}、
	#   `:480` 只约束「**末条**必须 `user`」（下限，不是"只能一条"）。
	#   且 `validate_prompt_pack()` **不校验 history**（只管 blocks）⇒ 本改动零契约风险。
	var hist: Array = []
	for h in prior_history:
		if not (h is Dictionary):
			continue
		var role := str((h as Dictionary).get("role", ""))
		# 与 `PromptAssembler` 的 role 白名单**同口径**（它会对非法 role push_warning 并跳过）
		# ⇒ 这里先滤掉，脏数据不进 pack（也就不会在真机上刷警告）。
		if role != "user" and role != "assistant":
			continue
		var content := str((h as Dictionary).get("content", ""))
		if content == "":
			continue
		hist.append({"role": role, "content": content})
	# 🔴 末条**恒为** `user`（契约 §4.2 + `dialogue.tmpl:53-56`）：对方刚说的那句话。
	hist.append({"role": "user", "content": partner_line})

	return {
		"agent_id": agent_id,
		"call_type": "dialogue",
		"blocks": blocks,
		"history": hist,
		"temperature": temperature,
		"max_output_tokens": max_output_tokens,
		"schema_name": "agent_decision",
	}


## 组装「每日总结」的 PromptPack（`call_type = "daily_summary"`，W-C17）。
##
## 🔴 与 `build_dialogue_pack` 同构：显式传模板路径 + 指定 call_type / schema_name。
##    **不复用** `build_pack` 的那套（decision 模板 + agent_decision schema）——
##    每日总结没有"动作"可做，硬套会让 M6 的 action 统计被脏字段污染
##    （理由见 `daily_summary.tmpl:35-38` 与契约 `数据结构.md §5.1.1`）。
##
## 入参：
##   view / resident / memories —— 同 build_vars（memories 是 `retrieve()` 的带 score 包装）
##   today_events               —— 今天经历的事（由 `build_today_events()` 拼好的多行文本）
##   temperature / max_output_tokens —— 同其它 pack
##
## 🔴 契约 §4.2：`history` 末条必须 role="user" —— 由 `_daily_summary_closing()` 提供。
static func build_daily_summary_pack(view: Dictionary, resident: Dictionary, memories: Array,
		today_events: String,
		temperature: float = ContractTypes.TEMPERATURE_NORMAL,
		max_output_tokens: int = 300, soul_note: String = "") -> Dictionary:
	var agent_id := str(view.get("agent_id", ""))
	var goal := render_goal(view)
	# 🔴 W-C77f③：跟随意图行（日结路径同款）
	goal = _append_follow_note(goal, view, resident)
	# 🔴 W-C83：灵魂状态行 —— 让模型看到"此刻的他"，不是静态人设。
	goal = _append_soul_note(goal, soul_note)
	var vars := build_vars(view, resident, memories, goal, {
		"today_events": today_events,
	})
	var blocks: Array = []
	for b in load_blocks(DAILY_SUMMARY_TEMPLATE_PATH):
		blocks.append({
			"label": str((b as Dictionary)["label"]),
			"text": fill(str((b as Dictionary)["text"]), vars),
			"trim_priority": int((b as Dictionary)["trim_priority"]),
		})
	return {
		"agent_id": agent_id,
		"call_type": "daily_summary",
		"blocks": blocks,
		# 🔴 契约 §4.2：history 末条必须 role="user"
		"history": [{"role": "user", "content": _daily_summary_closing(view)}],
		"temperature": temperature,
		"max_output_tokens": max_output_tokens,
		"schema_name": "agent_daily_summary",
	}


## 每日总结的收尾提问（history 的 user 项）。
## 🔴 契约 §4.2：history 末条必须 role="user" —— 不能省。
static func _daily_summary_closing(view: Dictionary) -> String:
	var tm: Dictionary = view.get("time", {})
	return "第%d天快过完了。回想一下今天，写下你自己的总结。" % int(tm.get("day", 1))


## 收尾提问（history 的 user 项）。
## 🔴 必须自包含：它紧跟所有 blocks 之后，是模型看到的最后一句。
static func _closing_question(view: Dictionary) -> String:
	var ss: Dictionary = view.get("self_state", {})
	var tm: Dictionary = view.get("time", {})
	var day := int(tm.get("day", 1))
	var t := str(tm.get("game_time", ""))
	var place := str(ss.get("location_name", ss.get("location", "")))
	return "现在是第%d天%s，你在%s。请做出你此刻的决定。" % [day, t, place]


# ============================================================
# 工具
# ============================================================

## `[{id, name}]` → `{id: name}`
static func _name_map(items: Variant) -> Dictionary:
	var out: Dictionary = {}
	if not (items is Array):
		return out
	for it in (items as Array):
		if it is Dictionary:
			out[str((it as Dictionary).get("id", ""))] = str((it as Dictionary).get("name", ""))
	return out

## 🔴 W-C77f③：跟随意图行 —— 跟随中的居民，pack 里必须出现「你正在跟着X（已跟N游戏分钟）」。
## 没有这行 ⇒ 模型根本不知道自己在跟人 ⇒ 永远无法"自己决定回去"（小满案 2026-10-21）。
## 时长来自 `state.intention.started_game_sec`（M2 follow 落库）与 view 的 game_seconds。
## 🔴 W-C83：灵魂状态行（`SoulState.describe()` 的输出，由 agent 传入）。
## 空串 ⇒ 不加任何东西（**默认零成本**：没算过灵魂的调用方行为完全不变）。
static func _append_soul_note(goal: String, soul_note: String) -> String:
	if soul_note == "":
		return goal
	if goal == "":
		return soul_note
	return goal + "\n" + soul_note


static func _append_follow_note(goal: String, view: Dictionary, resident: Dictionary) -> String:
	var itn: Dictionary = (resident.get("state", {}) as Dictionary).get("intention", {})
	if str(itn.get("kind", "")) != ContractTypes.FOLLOW_KIND:
		return goal
	if str(itn.get("target", "")) != ContractTypes.PLAYER_ID:
		return goal
	var t: Dictionary = view.get("time", {})
	var now_gs: int = WorldConfigLoader.as_int(t.get("game_seconds", 0), 0)
	var started: int = int(itn.get("started_game_sec", now_gs))
	var mins: int = maxi(int(float(now_gs - started) / 60.0), 0)
	var note := "你正在跟着%s（已跟约 %d 游戏分钟）。要不要继续跟由你决定；不跟了就 move_to 去你要去的地方。" % [
		ContractTypes.PLAYER_DISPLAY_NAME, mins]
	if goal == "":
		return note
	return goal + "\n" + note

