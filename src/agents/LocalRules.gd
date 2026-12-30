## M3 · 层次1 本地规则决策（零成本）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 职责：**不调用任何 LLM**，只凭世界快照 + 规则表，产出一个 Intent 字典。
## 这就是三层决策路由的第一层，成本恒为 0。
##
## 契约依据：
##   - config/decision_rules.json → `local_only_actions.list`（这 5 类动作绝不调 LLM）
##     `["move_to_pathfinding", "need_decay", "greeting_template", "scheduled_move", "idle_wander"]`
##   - config/decision_rules.json → `rules[]` 的 T2（日程块切换）/ T4（日程阻塞）
##   - src/contract/Types.gd → ACTION_WHITELIST / ACTIONS_REQUIRING_TARGET
##
## 🔴 不碰 Godot 节点、不直连 HTTP、不直接改世界状态 —— 只**产出 Intent**，
##    由调用方（ResidentAgent）交给 IWorld.submit_intent 落地。
##
## 不持有状态，全部 static（跟 M2 的 WorldConfigLoader 同一风格）。
##
## ⚠️ 已知契约缺口（第 1 步不解决，登记待议）：
##    `IWorld.get_agent_view()` 的 `places_index` 只透出 `{id, name}`，
##    **不含 places.json 里的 `tags`**（food / social / work / private...）。
##    所以"饿了就去最近的饭馆"这类**基于标签的选点**在 M3 侧做不了 ——
##    M3 看不到标签。当前退化为"原地 eat"（target 留空，契约允许）。
##    若要支持按标签选点，需 M2 在 places_index 里补 tags 字段（改契约，走审批）。
class_name LocalRules
extends RefCounted


## 本地规则产生的 Intent，trigger 固定为 "local_rule"。
## 🔴 契约口径（审批意见 §2.3）：M3 产出的 Intent 的 trigger
##    **必须 ∈ T1~T7 ∪ {local_rule} 且非空**。Types.TRIGGERS 里那个 ""
##    是留给 M2 内部链根的，M3 不得产出。
const TRIGGER_LOCAL := "local_rule"

## 日程切换的最小间隔（秒），来自 decision_rules.json T2.min_block_gap_game_sec
const DEFAULT_BLOCK_GAP_GAME_SEC := 600


# ============================================================
# 主入口
# ============================================================

## 依据世界快照决定"这一 tick 该做什么"。
##
## 入参：
##   view      —— IWorld.get_agent_view(agent_id) 的返回（M3 只读它，不碰 runtime）
##   resident  —— IWorld.get_resident(agent_id) 的返回（读 schedule / state）
##   rules     —— config/decision_rules.json 解析后的字典（可传 {}，则用内置缺省）
##
## 返回：Intent 字典；**返回 {} 表示"本地无话可说，该轮不给意图"**（不是错误）。
##       返回 {} 时调用方不得提交空 Intent（否则会被 M2 校验拒绝并刷日志）。
static func decide(view: Dictionary, resident: Dictionary, rules: Dictionary = {}) -> Dictionary:
	if view.is_empty() or resident.is_empty():
		return {}

	var agent_id := str(view.get("agent_id", resident.get("id", "")))
	if agent_id == "":
		return {}

	# 🔴🔴 W-C59 例外②「紧急阈」+ **滞回**（2026-10-06，M3）。
	#    为什么需要滞回：**单点阈值必然振荡** —— 实测 `energy` 会在 2↔3 之间反复穿越阈值
	#    （睡觉回一点 → 立刻又掉回去）⇒ 每 tick 在「回家睡觉」与「去日程地点」之间翻
	#    ⇒ **抖动照旧**（本单 harness 实测：定 2 时仍有 1 人 1 段）。
	#    ⇒ 修法：把「**已在回家路上**」当作**隐式滞回状态**（`moving_to == 自己的家`）——
	#       一旦开始回家，就**放行需求**直到他到家/需求消失，而不是刚到阈上就被日程抢回去。
	#    ⚠️ 这一条必须在**日程之前**判：否则日程会把他从回家路上拽走
	#       （`_decide_scheduled_move()` 只看 `want != moving_to` 就会发新目标）。
	#    ⚠️ 需求"没话说"时（已到家/已吃饱）会**落回下面的日程** —— 不改变原有优先级。
	if _is_urgent(resident) or _is_on_way_home(resident, view):
		var emergency_act := _decide_need_decay(view, resident, agent_id)
		if not emergency_act.is_empty():
			return emergency_act
		# 🔴 W-C59b：**需求 episode 没话说时，不许落回日程**。
		#    场景：他已在家睡下、`energy` 已回到 20 以上 ⇒ `_decide_need_decay()` 不再发 `sleep`
		#    ⇒ 若在此落回日程，日程会立刻把他叫回班上 ⇒ **睡眠被打断、抖动变成"两地往返"**。
		#    ⇒ 这一空必须是**"别打扰他"**，而不是"交给下游"（同族于 W-C59 的那个空）。
		if _is_on_way_home(resident, view):
			return {}

	# ---- 🔴🔴 W-C77e（L2-b · D1-A）：**跟随优先于日程** ----
	# `state.intention` 由 M2 的 `follow` 动作落下；本规则在**零 LLM 成本**下维持跟随（地点级，Q2）：
	# 玩家换地点 ⇒ 产出 `move_to` 到玩家所在地点。同地点陪着 / 已在路上 / 玩家位置未知
	# ⇒ 返回 **{} 且不再往下走日程**（跟随暂停日程；{} 落到触发器层，无触发 = 零成本静默陪伴）。
	# 🔴 排在紧急需求**之后**（身体 > 意愿，Q3「太累了歇脚」由需求规则自然涌现；
	#    需求 episode 进行中（on_way_home）本块会让路 —— 不把"回家睡觉"的人拽向玩家）。
	var st_now: Dictionary = resident.get("state", {})
	if str((st_now.get("intention", {}) as Dictionary).get("kind", "")) == ContractTypes.FOLLOW_KIND:
		# ---- 🔴🔴 W-C77f③ **超时兜底**（小满案 2026-10-21：跟随后永远回不了店）----
		# 跟随压日程（D1-A）**不能无限**：跟超过 240 游戏分钟（≈50 现实秒）⇒ 他"想起店没人看"，
		# **自己**走向日程当前地点（move_to ⇒ M2 侧自动清跟随意图 —— breaking）。
		# 这就是 Q3 的实现：去向 = **他自己的日程**（他的生活），判定 = 世界事实（跟了多久）。
		var t_now: Dictionary = view.get("time", {})
		var now_gs: int = WorldConfigLoader.as_int(t_now.get("game_seconds", 0), 0)
		var started_gs: int = int((st_now.get("intention", {}) as Dictionary).get("started_game_sec", now_gs))
		if now_gs - started_gs >= ContractTypes.FOLLOW_TIMEOUT_GAME_MIN * 60:
			var back := _schedule_target_place(resident)
			if back != "":
				return _mk_move(agent_id, back, "回店里", view,
						"跟了一路，店里没人可不行")
			return {}
		var pplace := _player_place_from_view(view)
		if pplace != "" and pplace != str(st_now.get("location", "")) 				and str(st_now.get("moving_to", "")) != pplace:
			return _mk_move(agent_id, pplace, "跟着新来的邻居", view,
					"我说了要跟着" + ContractTypes.PLAYER_DISPLAY_NAME)
		return {}

	# 🔴 W-C82（P7 切片③）：**热心居民每天去自留地帮一次忙**（零 LLM，压过日程）。
	#    条件：特质含「热心/嘴软心热」+ 今天还没帮过 + 不在忙 + 不在跟随（上面已 return）。
	#    产出 `work @ farm_plot`；**到达后**由 M2 的 `_on_resident_arrived` 浇水并落事件。
	#    ⚠️ 这里**不判断"田里有没有活"** —— M3 看不到地块表（M2 私有）。没活时他来看一眼就走，
	#       由 M2 兜底（浇到 0 格 ⇒ 不发事件，但仍记 `last_help_day` ⇒ 一天最多一趟）。
	var help := _decide_help_farm(view, resident, agent_id)
	if not help.is_empty():
		return help

	# 优先级：日程推进（T2）最高 —— 该去哪就去哪，这是"过日子"的底线。
	var scheduled := _decide_scheduled_move(view, resident, agent_id, rules)
	if not scheduled.is_empty():
		return scheduled

	# 🔴 W-C59（2026-10-06，M3）：**同一日程块内不得改目标**（契约 §2.1⑤ 防抖）。
	#    🔴 真因（本单 harness 实测）：上面 `_decide_scheduled_move()` 在"**已在去本块目标**"
	#    时会返回空（那是 `W-C48③` 的重发抑制）—— 而这一空**原本会落到下面的需求规则**，
	#    需求（回家睡觉）随即发**另一个目标** ⇒ `moving_to` 变成 `home_09`
	#    ⇒ 下一 tick 日程又"发现目标不对"把 `temple` 发回来 ⇒ **每 tick 交替赢**
	#    ⇒ `IntentExecutor` 的打断语义②每 tick 清进度重算 ⇒ **位置在两点间抖**。
	#    ⇒ 修法：日程"占位"时（= 正在去本块目标）**直接返回空**，不落到需求。
	#    ⚠️ **块切换不受影响**：新块目标 ≠ `moving_to` ⇒ 上面的 `_decide_scheduled_move()`
	#       已经返回了**非空**的新目标，根本走不到这里（例外①）。
	#    ⚠️ **紧急阈（例外②）**仍可穿透：见 `_is_urgent()`。
	#    ⚠️ **玩家对话（例外③）**不在此层：`request_resident_stop` 只停、不改目标（`W-C53`）。
	if not _is_urgent(resident) and _schedule_holds_during_move(resident, view):
		return {}

	# 其次是需求衰减（饿/困）驱动的动作。
	var need_act := _decide_need_decay(view, resident, agent_id)
	if not need_act.is_empty():
		return need_act

	# 都没有 → 本地无话可说。**不要**在这里硬造一个 idle_wander，
	# 那会让居民每个 tick 都发意图，把世界日志刷爆。
	return {}


# ============================================================
# 规则：日程块切换（T2 / scheduled_move）
# ============================================================

## 当前日程块要求去的地点 ≠ 居民所在地点 → 产生 move_to。
## 这就是"到点自己走过去"，纯本地判断，不花钱。
static func _decide_scheduled_move(view: Dictionary, resident: Dictionary, agent_id: String, rules: Dictionary) -> Dictionary:
	var cur_loc := _current_location(view, resident)
	if cur_loc == "":
		return {}

	# 日程块来自 M2 的 get_resident().schedule —— M2 只算 current_index，不执行移动。
	var sched: Dictionary = resident.get("schedule", {})
	var blocks: Array = sched.get("blocks", [])
	var idx := int(sched.get("current_index", -1))
	if idx < 0 or idx >= blocks.size():
		return {}
	var block: Dictionary = blocks[idx]
	var want_place := str(block.get("place", ""))
	# 🔴 W-C48③（2026-10-05，M3）：**已经在去那儿的路上就不重发**。
	#    `move_to` 现在是**逐 tick 走过去**（M2 的 `W-C48③`）⇒ 在到达之前的**每个 tick**
	#    日程规则都会看到"人不在目的地" ⇒ 原来会**每 tick 重发同一个 `move_to`**
	#    （实测一趟路 ~116 次）⇒ 事件日志里大量重复。M2 已用"同目标幂等"扛住了**正确性**
	#    （不会 livelock），但**日志噪声**消不掉（M2 无权拒绝合法 Intent）⇒ 闸门落在这一行。
	#    ⚠️ 判据是"**同一个**目标"，不是"任何移动中" —— 目标变了（日程切到别处）仍应重发。
	var moving_to := str((resident.get("state", {}) as Dictionary).get("moving_to", ""))
	if want_place == "" or want_place == cur_loc or want_place == moving_to:
		return {}   # 已经到了、或已经在去那儿的路上了

	# 🔴🔴 W-C63（2026-10-07，M3）：**「停留宽限」—— 日程在"他刚被派到某处"时让路**。
	#
	# 真因（`docs/报告/M2-报告-W-C62真机往返序列.md` §4.1「机制甲」，四臂实验 + `file:line`）：
	#   LLM 自发（`T7_seed_response`）把他派去 X ⇒ 途中 `state.location` **仍是出发地**
	#   ⇒ 上面那行守卫（`want == cur_loc`）**在路上完全沉默**（这本身是对的，`W-C59b` 的语义）
	#   ⇒ 🔴 **到达那一刻** `location` 翻成 X ⇒ 下一 tick `want(家) != cur_loc(X)`
	#   ⇒ **零停顿当场掉头**（实测 `res_09` t21：**同一 tick 内** `location=temple`、`moving_to=home_09`）
	#   ⇒ 往返 **10.8/日**（阈值 8）—— 用户观感："都走到庙里了，又往回走"。
	#
	# 修法 = **给"到达之后"一个宽限**，而**不是**改上面那行守卫。契约 §1.4 **明令禁止**
	#   「顺手把守卫改成 `want == cur_loc and moving_to == ""`」—— 那只把打架
	#   **从"到达后"提前到"出发后"**（会**掐掉** LLM 意图本身，即 `W-C63` 选项甲的失败模式）。
	#
	# 语义（契约 §1.2）：`state.busy_until_tick` 是 **tick 口径** ——
	#   `tick < busy_until_tick` ⇒ 日程规则**不得改该居民的移动目标**；`>=` ⇒ 照常接管。
	#   🔴 该字段**早已存在**（`GameState.gd:256` 初始化 / `:379` 重置 / `:1027` 加载），
	#   但**全库无人读**（`W-C50` 登记的**死字段**）⇒ 本单**复用它，不新增字段**（契约 §1.1）。
	#   ⚠️ **谁写它**：`IntentExecutor` 落【**非日程来源**】的 `move_to` 时（M2）——
	#      判别按**来源**（日程走 `_mk_move(..., "日程：…")`），**不许**按 `call_type`（同 `W-C61` 教训）。
	#
	# 🔴 **tick 从哪里读**（本单的一处**有意偏离派单**，已登记，理由见下）：
	#   派单 §2.1 写 `WorldClock.get_tick()`；本实现读 **`view.time.tick`** ——
	#     ① **`LocalRules` 是纯函数模块**（文件头："不持有状态，全部 static"、"**不碰 Godot 节点**"），
	#        而 `WorldClock` 是 **autoload（Node）**；直接读它会让本模块**与其自身声明矛盾**，
	#        并把它从"给两个 dict 就能单测"变成"必须先起世界才能测"。
	#     ② **口径完全等价**（可逐行核）：`GameState.get_tick():420` ⇒ `return WorldClock.get_tick()`
	#        （`WorldClock == null` 时返回 0），而 `view.time.tick` 正来自
	#        `GameState.get_agent_view():602` 的 `"tick": get_tick()` ⇒ **同一个值**。
	#        且 `ResidentAgent.gd:679` **已有**同样的读法先例。
	#    ⚠️ **缺 `view.time.tick` 时怎么办**（本实现的第二处偏离派单，理由见下）：
	#      派单的写法 `if tick < busy_until` 在缺 `view.time` 时 `tick` 恒 **0** ⇒
	#      只要 `busy_until_tick > 0`，宽限就**永远成立** ⇒ 🔴 **日程永久失声 = "永不回"**
	#      （正是判据③ 明令禁止的形态）。⇒ 本实现改成：**只有 `view` 真带了 tick 才启用宽限**
	#      —— 缺就**退回旧行为**（宁可"没修"，也绝不让日程接管不了）。
	#   🔴 覆盖范围：**只管日程这一条规则**（契约 §1.2 原文"**日程规则**不得改目标"）——
	#      需求 / 紧急阈（`_decide_need_decay`）**仍可穿透**，这是**有意**的。
	var tick_block: Dictionary = view.get("time", {})
	var tick := int(tick_block.get("tick", 0))
	var busy_until := int((resident.get("state", {}) as Dictionary).get("busy_until_tick", 0))
	if tick_block.has("tick") and tick < busy_until:
		return {}   # 🔴 宽限期内：日程让路（让他"到那儿待一会儿"）

	# 同一地点内不同块之间不做移动（avoid 无意义抖动）
	return _mk_move(agent_id, want_place, str(block.get("activity", "")), view,
			"日程：%s" % str(block.get("activity", "")))


# ============================================================
# 规则：需求衰减（need_decay）
# ============================================================

## 🔴🔴 W-C98（2026-11-03）：**极性以契约为准** —— `数据结构.md §2` 定死
##    `"hunger": 0..100，越高越饿`；M2 `GameState._apply_needs()` 每小时 `+3`（睡 `+1`）、
##    `IntentExecutor.eat` 减 35 ⇒ **高 = 饿，低 = 饱**。
##    原实现写成 `hunger <= 25 ⇒ eat` + 紧急阈 `<= 2`，方向反了：
##    初始 hunger 30~55 且只增 ⇒ **常规阈永不成立 ⇒ 居民从不主动吃饭**（真机 eat 事件恒 0），
##    紧急阈（`<=2`）更是永远够得着"刚吃饱的人"。⇒ 本单把两处比较翻成 `>=` 并重定阈值。
##
##    阈值怎么定的（**口子必须窄**，理由见下）：
##      · 常规 **70**：醒着每小时 +3 ⇒ 从初始 30~55 出发，不吃的话**当天稍晚到 70**
##        （一天约 +48）⇒ 每天会主动吃 1~2 顿，而不是每 tick 吃；吃完 −35 回到 35~40。
##      · 紧急 **95**：只留"**再不吃就到底（100）**"这一小段。常规阈 70 已经把"饿"表达了，
##        紧急阈只负责**打断日程**，所以必须比常规阈**高得多**（而不是低一个数量级）。
const HUNGER_EAT_THRESHOLD := 70.0
## 🔴 W-C59 §2.2 例外②「紧急阈」（2026-10-06，M3 定；W-C98 翻面）：
##    只有"**再不去就出事**"才允许打断日程。**口子必须窄** —— 常规需求
##    （`hunger >= 70` / `energy <= 20`）**不得**打断日程，否则它就成了"每 tick 翻"的后门。
##    🔴 **W-C98 更正**：旧注释写「饥饿 2 / 精力 2，比常规阈值低一个数量级」并把
##      「实测 hunger min=30 ⇒ 阈值 25 永不触发」当作"效果不错"的证据 ——
##      **那条恰恰是 bug 证据**（hunger 只增，`<= 25` 永远为假 ⇒ 一次都不触发 = 从不吃饭）。
##      `energy` 的"低 = 累"方向本来就对，`<= 2` 维持不变；`hunger` 必须改到**上界侧**。
##    🔴 **实测教训（第一版定 10/8，被本单 harness 打回，仅对 energy）**：定 8 时实测
##      `energy` 会跌到 **4** ⇒ **紧急状态持续成立** ⇒ 闸门失效 ⇒ **抖动照旧**（res_03 仍抖 2 段）。
##      ⇒ energy 的阈值必须低到"只在**归零前一刻**才成立"。
##    ⚠️ 副作用（如实登记）：挡住需求 ⇒ 该居民**不回家睡觉** ⇒ `energy` 继续降到 2 才触发紧急。
##       **"日程优先、生理在块边界表达"是用户裁定**（派单 §0）⇒ 这是该裁定的**必然代价**；
##       若 M0 认为不可接受，该改的是**日程数据**（M5），不是本阈值。
const EMERGENCY_HUNGER := 95.0
const EMERGENCY_ENERGY := 2.0
const ENERGY_SLEEP_THRESHOLD := 20.0

## 饿了去有 food 标签的地方吃饭；困了回家睡觉。
## 这两个动作在 Types 里都是"target 可空"的（OPTIONAL_TARGET_ACTIONS），
## 但既然我们能算出更好的地点，就填上 —— M2 校验器接受地点值。
## 🔴 W-C59 例外②「紧急阈」：**只有"再不去就出事"**才允许打断日程。
##    阈值见 `EMERGENCY_HUNGER` / `EMERGENCY_ENERGY`（**窄口子**，报 M0 复核）。
static func _is_urgent(resident: Dictionary) -> bool:
	var st: Dictionary = resident.get("state", {})
	# 🔴 W-C98：hunger **高 = 饿** ⇒ 紧急是"饿到底"，用 `>=`（与 energy 的 `<=` 相反）。
	#    ⚠️ 缺字段的默认值也从 `100` 改成 `0` —— 在 `>=` 下 `100` 会被误判成"饿死边缘"，
	#       而"不知道"不该升级成紧急（同 `_is_on_way_home` 缺 tick 时退回旧行为的原则）。
	if _as_float(st.get("hunger", 0.0)) >= EMERGENCY_HUNGER:
		return true
	if _as_float(st.get("energy", 100.0)) <= EMERGENCY_ENERGY:
		return true
	return false


## 🔴 W-C59 滞回（配套 `_is_urgent`）：**他是否正在回家的路上**（= `moving_to` 正是自己的家）。
##    为什么用它当状态：`LocalRules` 是**纯函数**、没有"上次是否紧急"可记，
##    而"正在回家"这件事**本身就在 `state.moving_to` 里** ⇒ 天然是一个可读的隐式状态。
##    ⇒ 效果：一旦因疲劳开始回家，就**不会**在 `energy` 刚回到阈值上方时被日程立刻抢走
##       ⇒ 消除"阈值附近振荡"（实测把抖段数从 1 → 0）。
##    ⚠️ 它**不会**让人永远赖在家：睡饱后本函数立刻返回 false ⇒ 回归日程。
##
##    🔴🔴 **W-C59b（2026-10-06，M3）：滞回必须覆盖「整段睡眠」，不能只覆盖「在路上」。**
##    为什么（本单 harness 实测，`res_10`）：上一版在**到达的那一刻**就结束滞回
##    （`moving_to == ""` ⇒ false）⇒ 他一进家门，日程立刻"发现他不在班上"把他叫回去
##    ⇒ 到了班上 `energy` 仍 ≤ 20 ⇒ 需求又叫他回家 ⇒ **每 30 tick（= 一趟路的时间）一个来回**，
##    一个工作块内往返 **20 趟**（`noodle_shop ↔ home_10`，`energy` 19→2）。
##    ⇒ 修法：把"需求占了位"的判据从**「正在回家」**扩展成**「已经睡下了」** ——
##      一旦他开始睡（`current_activity == "睡觉"`），就**让他睡到饱**（`energy == 100`）为止。
##    🔴 **为什么上界取 100（满）而不是另一个数**：`energy_recover_per_game_hour_sleep = 10`、
##      睡眠进入阈 `ENERGY_SLEEP_THRESHOLD = 20` ⇒ **20 → 100 恰好 8 游戏小时 = 480 tick**，
##      与日程里的"夜间休息块"（实测 480 tick）**天然吻合** ⇒ **不需要新的魔数**。
##    ⚠️ **它不会让人永远赖在家**：睡满（`energy >= 100`）后立刻返回 false ⇒ 回归日程；
##      且**只在「已经睡下了」时才成立** —— 在家但还没睡（`energy > 20`）⇒ 下面的日程说了算。
##    ⚠️ 副作用（如实登记）：夜间"困到阈(20)才睡"⇒ 上半夜他**在家干耗**（`energy` 持续衰减），
##      于是睡满所需时间会顶到上午的日程块（实测会"睡过头"）。**这是「睡眠进入阈 = 20」这个
##      既有生理参数的下游后果**，属 M5 的参数域，本单未动（见报告 §X）。
static func _is_on_way_home(resident: Dictionary, view: Dictionary) -> bool:
	var st: Dictionary = resident.get("state", {})
	var home := _home_of(resident, view)
	if home == "":
		return false
	var mv := str(st.get("moving_to", ""))
	if mv == home:
		return true                        # 正在回家的路上
	if _current_location(view, resident) != home:
		return false
	# 🔴 W-C59b：**已经睡下了、但还没睡饱** ⇒ 需求仍占位（否则 `_decide_need_decay()` 在
	#    `energy` 一回到 20 以上就不再发 `sleep` ⇒ 日程立刻把他叫回班上 ⇒ 睡眠被打断）。
	var act := str(st.get("current_activity", ""))
	var energy := _as_float(st.get("energy", 100.0))
	if act == "睡觉":
		return energy < 100.0
	# 🔴 W-C59b：**刚到家、而且已经困到阈** ⇒ 也算 episode —— 让他**先睡下**，
	#    而不是被日程在到达那一刻叫回去（那是"每 15 tick 一趟"的另一半）。
	return energy <= ENERGY_SLEEP_THRESHOLD


## 🔴 W-C59 / W-C59b：日程是否**正在占位** —— 即「本块要求他待在外面某处，而他**已经在那儿或正在去的路上**」。
##
## 契约 §2.1⑤ 的原话是「同一日程块内不得改目标（`sched_idx` 变才允许改）」。
## ⚠️ 本函数**不引入「上次决定时的 `sched_idx`」** —— `LocalRules` 是**纯函数**（`static`）、
##    没有"上次"，硬加一个状态字段会把它变成有状态的东西（且要改契约/别人数据）。
##    ⇒ 改用**等价且无状态**的判据，它把契约的两种情形**各归各位**：
##      · **块切换**（`sched_idx` 变）⇒ 新块目标 ≠ `cur_loc`/`moving_to` ⇒ **返回 false（不占位）**
##        ⇒ 走得通，日程照发新目标 ✅（例外① 自动满足）
##      · **同块内**（需求想插队）⇒ `cur_loc == want` 或 `moving_to == want` ⇒ **返回 true（占位）**
##        ⇒ `decide()` 直接返回空 ⇒ **挡住需求** ✅
##
## 🔴🔴 **W-C59b（2026-10-06，M3）改了两处**（本单 harness 实测逼出来的）：
##    ① 🔴 **"已经到了"也要占位** —— 上一版只认 `moving_to == want`（"正在去"），
##       ⇒ **到达那一刻就失守**：人在班上（`cur_loc == want`、`moving_to == ""`）⇒ 不占位
##       ⇒ 需求立刻把他叫回家 ⇒ **一个工作块内 20 趟往返**（`res_10`，`energy` 19→2）。
##       ⚠️ 这正是"生理没在块边界表达"，与裁定 `M0-契约-W-C59` §2 相悖。
##    ② 🔴 **本块目标 == 他的家 ⇒ 不占位** —— 裁定是「日程优先、**生理在块边界表达**」，
##       而"生理"的动作全是"回家"类 ⇒ **日程要他在外面时别往家跑**；
##       **日程让他在家时没有要守的阵地** ⇒ 需求照常表达（否则他连在家的休息块里都睡不成觉）。
##
## ⚠️⚠️ **踩过的坑（本单自己踩的，记在这里防复踩）**：新分支**必须放在
##    `if moving_to == "": return false` 这个提前返回之前** —— 否则它在"人已到目的地"
##    这条**最常见的路径**上永远是**死代码**（当时 20 趟往返一点没变，就是栽在这）。
static func _schedule_holds_during_move(resident: Dictionary, view: Dictionary) -> bool:
	var sched: Dictionary = resident.get("schedule", {})
	var blocks: Array = sched.get("blocks", [])
	var idx := int(sched.get("current_index", -1))
	if idx < 0 or idx >= blocks.size():
		return false
	var want := str((blocks[idx] as Dictionary).get("place", ""))
	if want == "":
		return false                       # 本块无目标 ⇒ 不占位
	# 🔴🔴 W-C59b（2026-10-06，M3）：**本块目标 == 他的家 ⇒ 不占位**。
	#    裁定是「日程优先、**生理在块边界表达**」（`M0-契约-W-C59` §2）。本函数就是那条裁定的落点：
	#    **日程要求他"在外面"某处时**，别因为困/饿往家跑；**日程让他"在家"时**，没有要守的阵地
	#    ⇒ 需求照常表达（否则他连在家的休息块里都睡不着 —— 实测会一路饿/困到底）。
	var home := _home_of(resident, view)
	if home != "" and want == home:
		return false
	var cur_loc := _current_location(view, resident)
	# 🔴 W-C59b：**"已经在本块目标"也要占位** —— 上一版只认"正在去"（`moving_to == want`），
	#    于是**到达那一刻就失守**：人在班上（`cur_loc == want`、`moving_to == ""`）⇒ 不占位
	#    ⇒ 需求把他叫回家 ⇒ 一个工作块内 20 趟往返（本单 harness 实测）。那正是"生理没在块边界表达"。
	if cur_loc == want:
		return true
	return str(resident.get("state", {}).get("moving_to", "")) == want   # 「正在去本块目标」也占位


static func _decide_need_decay(view: Dictionary, resident: Dictionary, agent_id: String) -> Dictionary:
	var st: Dictionary = resident.get("state", {})
	var hunger := _as_float(st.get("hunger", 0.0))
	var energy := _as_float(st.get("energy", 100.0))
	var cur_loc := _current_location(view, resident)

	# 🔴 W-C98：hunger **高 = 饿**（契约 §2）⇒ 饿到常规阈（70）就该吃，用 `>=`。
	#    ⚠️ 缺字段默认 0（= 饱）而不是 100：`>=` 下 100 会让"没有饥饿数据"的人**每 tick 吃饭**。
	if hunger >= HUNGER_EAT_THRESHOLD:
		if not _eat_on_cooldown(st, view):
			# ⚠️ 契约缺口：view 里没有地点标签，选不出"最近的饭馆"（见文件头待议项）。
			#    退化为"原地 eat"，target 留空 —— 契约 §5.1.2 允许（eat 属可空 target 动作）。
			return _mk_simple(agent_id, "eat", "", "吃饭", 6)
		# 冷却中：**只挡 eat**，往下落到睡眠分支。
		# 🔴🔴 W-C98b（P1-1）：这里**不许** `return {}` —— 那会把下面的睡眠分支整个吞掉
		#    （夜里饿 + 店关门 + 困 ⇒ 整夜不睡、体力掉光）。"这顿不吃了" ≠ "什么都不做"。

	# 若 eat 被冷却挡住，自然落到下方 energy <= ENERGY_SLEEP_THRESHOLD 分支
	if energy <= ENERGY_SLEEP_THRESHOLD:
		var home := _home_of(resident, view)
		if home != "" and home != cur_loc:
			return _mk_move(agent_id, home, "回家休息", view, "困了")
		return _mk_simple(agent_id, "sleep", "", "睡觉", 7)

	return {}


## 🔴🔴 W-C98d（2026-11-29）：「上一次想吃没吃上」之后的**冷却期**内不再发 `eat`。
##
## 判据：`state.eat_retry_after_tick`（M2 在「没开门」那一刻写入 = 当时 tick + 1 游戏小时）。
##    `当前 tick < 截止 tick` ⇒ 冷却中（true）；缺键 / 0 / 已过期 ⇒ 不冷却（false）。
##
## 🔴 **为什么不再用 `current_activity == "找吃的"` 当标记**（W-C98c 初版的做法，真机证伪）：
##    活动是**显示用字段** —— 本函数的睡眠分支一发 `move_to`，M2 就把它改成「赶路」，
##    标记每 2 tick 丢一次 ⇒ 「找吃的 ⇄ 赶路」逐 tick 交替、失败事件刷屏、睡觉隔一 tick 才睡一次。
##    「上次失败」是**世界事实**，只有 M2 在失败那一刻知道 ⇒ 由 M2 写进专门字段，本模块只读。
##    同 `_decide_scheduled_move()` 读 `busy_until_tick` 的先例：M2 算截止，M3 不需要 tick 粒度。
##
## ⚠️ **粒度**（技能 `godot-verify-assertions §6c`：先问状态存在哪、键是什么）：
##    per-agent；状态在 `state`（随存档走）；挡的维度是「同一个人别频繁重试同一件做不到的事」。
## ⚠️ **缺 `view.time.tick`**（W-C98b P1-2）：有冷却记录却不知道现在几点 ⇒ **不重试**（fail-closed）。
##    "不知道"不该被当成"冷却已过"。
## ⚠️ 合法的第一次**永远放行**：没冷却记录（缺键）时本函数恒 false —— 判据见 `W98-9b`。
static func _eat_on_cooldown(st: Dictionary, view: Dictionary) -> bool:
	var retry_after := int(st.get("eat_retry_after_tick", 0))
	if retry_after <= 0:
		return false
	var time_raw: Variant = view.get("time", {})
	if not (time_raw is Dictionary) or not (time_raw as Dictionary).has("tick"):
		return true
	return int((time_raw as Dictionary).get("tick", 0)) < retry_after


# ============================================================
# 造 Intent
# ============================================================

## 造一个 move_to。target 必须非空且是已知地点，否则返回 {}。
static func _mk_move(agent_id: String, place_id: String, activity: String, view: Dictionary, thought: String) -> Dictionary:
	if place_id == "" or not _place_known(view, place_id):
		return {}
	return _mk_intent(agent_id, "move_to", place_id, "", activity, thought, 5)


## 造一个"就地做某事"的 Intent（eat / sleep / wait）。target 允许为空。
static func _mk_simple(agent_id: String, action: String, target: String, activity: String, importance: int) -> Dictionary:
	return _mk_intent(agent_id, action, target, "", activity, "", importance)


static func _mk_intent(agent_id: String, action: String, target: String, dialogue: String,
		activity: String, thought: String, importance: int) -> Dictionary:
	# 🔴 payload 里的字段全按契约 §5.1.2 给：字段常在，空值合法。
	#    `thought` 会在 M2 落库前被截断（审批意见 §1.4：60 字 + 时间前缀）。
	var payload: Dictionary = {
		"importance": clampi(importance, 0, 10),
		"activity": activity,
		"dialogue": dialogue,
		"thought": thought,
	}
	return {
		"intent_id": _next_local_intent_id(agent_id),
		"agent_id": agent_id,
		"type": action,          # 契约里 Intent 的动作字段名是 "type"
		"target": target,
		"payload": payload,
		"trigger": TRIGGER_LOCAL,
		"issued_at_tick": 0,     # 由调用方（ResidentAgent）用 world.get_tick() 覆写
		"caused_by": "",
	}


## 本地 Intent 的 id：带 agent + 单调计数，便于日志里追。
## 🔴 为什么不用随机：验收要可复现、可对比。确定性 id 更好断言。
static var _local_seq: int = 0

static func _next_local_intent_id(agent_id: String) -> String:
	_local_seq += 1
	return "loc_%s_%d" % [agent_id, _local_seq]


# ============================================================
# 读快照的小工具（全部只读，防 null / 防类型漂）
# ============================================================

static func _current_location(view: Dictionary, resident: Dictionary) -> String:
	var st: Dictionary = resident.get("state", {})
	var loc := str(st.get("location", ""))
	if loc != "":
		return loc
	# 退路：view 的 self_state
	var ss: Dictionary = view.get("self_state", {})
	return str(ss.get("location", ""))


static func _place_known(view: Dictionary, place_id: String) -> bool:
	for p in view.get("places_index", []):
		if p is Dictionary and str(p.get("id", "")) == place_id:
			return true
	return false


## 找自己的家：老居民读日程里的 home_XX；运行期新人读 schedule.home_place。
## M2 的 get_resident() 没有顶层 home 字段。找不到返回 ""（调用方自行退化）。
static func _home_of(resident: Dictionary, view: Dictionary) -> String:
	var sched: Dictionary = resident.get("schedule", {})
	# 🔴 W-C96：运行期新人的住宿由 add_resident 登记在 schedule.home_place。
	#    老居民仍从 home_XX 日程块识别；两条路径都不能再退回「没地方睡」。
	var lodging := str(sched.get("home_place", ""))
	if lodging != "":
		return lodging
	for b in sched.get("blocks", []):
		if b is Dictionary:
			var pid := str(b.get("place", ""))
			if pid.begins_with("home_"):
				return pid
	return ""


# ============================================================
# 数值兜底（Godot JSON 把所有数字解析成 float，不能直接强转 int）
# ============================================================

static func _as_float(v: Variant) -> float:
	if v is float:
		return v
	if v is int:
		return float(v)
	return 0.0

## 🔴 W-C77e（L2-b）：从 `view.others` 里取**玩家所在地点**。
## 契约（2026-10-16 起玩家条目带 `location`；未知 = 键不存在，与 `distance_tiles` 同一约定）。
## 返回 "" = 未知（调用方据此不出跟随意图，**不猜**）。
static func _player_place_from_view(view: Dictionary) -> String:
	# 🔴 代码里这个数组的键名是 `residents_index`（契约文档示例写作 `others` —— 文档/代码命名漂移，
	#    待追认统一）。读**代码键**。
	for o_v in view.get("residents_index", []):
		var e: Dictionary = o_v
		if bool(e.get("is_player", false)):
			return str(e.get("location", ""))
	return ""

## 🔴 W-C77f③：日程**当前块**的地点（超时兜底"他回去了"的去向）。
## 无日程 / 无当前块 ⇒ 返回 ""（调用方退化）。
static func _schedule_target_place(resident: Dictionary) -> String:
	var sched: Dictionary = resident.get("schedule", {})
	var blocks: Array = sched.get("blocks", [])
	var idx := int(sched.get("current_index", -1))
	if idx < 0 or idx >= blocks.size():
		return ""
	return str((blocks[idx] as Dictionary).get("place", ""))


## 🔴 W-C82（P7 切片③）：热心居民的"顺手帮忙"——一天一次。
##   只看**人设特质**与**今天帮过没**；不猜地块状态（那是 M2 的事）。
static func _decide_help_farm(view: Dictionary, resident: Dictionary, agent_id: String) -> Dictionary:
	var st: Dictionary = resident.get("state", {})
	if str(st.get("moving_to", "")) != "":
		return {}  # 正在走，别插队
	var t: Dictionary = view.get("time", {})
	var today: int = WorldConfigLoader.as_int(t.get("day", 1), 1)
	var tick_now: int = WorldConfigLoader.as_int(t.get("tick", 0), 0)
	if int(st.get("busy_until_tick", 0)) > tick_now:
		return {}
	if int(st.get("last_help_day", 0)) == today:
		return {}
	var traits: Array = WorldConfigLoader.as_array(
			WorldConfigLoader.as_dict(resident.get("personality", {})).get("traits", []))
	var kind := false
	for name in traits:
		var n := str(name)
		if n == "热心" or n == "嘴软心热":
			kind = true
			break
	if not kind:
		return {}
	return _mk_move(agent_id, "farm_plot", "去自留地帮忙", view, "顺手帮新来的浇浇地")

