## M3 · 居民 Agent（每个居民一个实例）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 实现 `IAgent`（src/contract/IAgent.gd）：7 个方法 + 2 个信号。
## 本类同时是**三层路由的调用方** —— 它负责维护 `prev_state`（判定所需的状态包）。
##
## 硬约束（读一遍再改这个文件）：
##   1. **extends RefCounted** —— 不碰 Godot 节点。IAgent 就是 RefCounted，
##      本类不得出现 `get_node` / `$` / `extends Node` / 任何 SceneTree 操作。
##   2. **不直接发 HTTP** —— 要 LLM 只能经 ILlm（第 4 步接，本步不接）。
##   3. **不直接改世界状态** —— 只能产出 Intent 交给 `world.submit_intent()`。
##   4. **on_tick 必须立即返回** —— 不得阻塞等 LLM（第 4 步的异步化在这条上做文章）。
##
## 🔴 第 3 步范围：**三层路由打通到"决定该走 LLM"，但不真调 LLM**。
##    所以 `_llm` / `_schema` 这些成员本步仍不引入。
##
## 🔴 `MockAgent` 边界（审批意见 §1.5）：本文件**不得出现 `MockAgent` 字样**。
##    依赖方向是 MockAgent → ResidentAgent，反之就是循环依赖。验收脚本会扫。
##
## 🔴 第 4 步范围：**真调 LLM（决策路径）**。
##    · `llm_enabled` 默认 **false** —— 不注入 `_llm` 时行为与第 3 步**逐字节一致**（零调用）
##    · 对话能力（receive_*）留第 5 步；每日总结 / 降级策略细节留第 6 步
##
## 🔴 第 5 步范围：**真调 LLM（对话路径 / T1）**。
##    · `receive_player_dialogue()` 是 T1 链根（`AgentManager` 订阅 `IWorld.player_input_received` 后转发而来）
##    · 模板换成 `dialogue.tmpl`（`call_type = "dialogue"`），schema 仍**复用** `agent_decision`
##    · **dialogue 路径的 target 由 M3 强制覆盖成 `ContractTypes.PLAYER_ID`**（路由决定，不由 LLM 产出）
##    · `agent_spoke` 在 `_land_llm_intent` 里**统一 emit**（tick 路径与对话路径都覆盖）
##    · 居民对居民（`receive_dialogue`）→ **2026-10-03 契约已定形**（T8_addressed），
##      **实现派 M3**；路径裁决见 `docs/契约/接口定义.md` §8.4。
##      每日总结 / 降级策略细节仍留后续步骤。
class_name ResidentAgent
extends IAgent


## 🔴 「target 是居民」的动作集合 —— 与 `_target_exists()` 的分组**必须一致**。
##
## 为什么单独抽出来（第 5 步）：dialogue 路径要用它判断"是否该把 LLM 给的 target
## 覆盖成 `ContractTypes.PLAYER_ID`"。若写成两处字面量必然漂 ⇒ 抽成**唯一来源**。

## 🔴 在飞**对话**请求的上限（第 5 步；M0 审批 §七-D2 批准 = 3）。
##
## 为什么不是"一律不丢、改排队"：那要动 `_pending` 的结构（加一层队列），是另一个量级，
##   不该在第 5 步顺手做。
## 为什么是 3：与 `config/llm_config.json` 的 `max_concurrency = 3`（M1 的 HTTP 池上限）对齐 ——
##   超过 3 个只会排在 HTTP 池外空等，同步堆积内存与 `thinking` 状态。
## ⚠️ **这是策略选择，不是缺陷**（M0 要求写进交付报告）：
##   玩家快速连说时，超出的句子会被**丢弃 + `push_warning`**，而**不是**排队等回来。
##   丢弃时可观测（`_last_llm_failure = "dialogue_dropped"`）—— 别把它当成"打字没反应"的 bug。
const MAX_DIALOGUE_IN_FLIGHT := 3

## 🔴🔴 W-C99（2026-12-01）：**LLM 失败 / 预算到顶时，给玩家对话的本地模板回话**。
##    病根：`_fallback_local()` 只发 `wait`（发呆），玩家说话后屏幕上**什么都没有**
##    —— B6 审查与课程报告都登记过「预算到顶仍会回话」是假达成。
##    ⚠️ **这是模板，不是模型产出**：文案显式标注"本地兜底"，**不冒充人格台词**
##    （M0 口径：宁可明说降级，不编一句假的"他说的"）；也**不写入** `_player_dialogue`
##    对话历史 —— 写进去会污染下一轮发给模型的 prompt（模型会以为真说过这句）。
##    ⚠️ 只在 **T1（玩家对话）路径**的兜底里发；tick 路径的兜底保持沉默（没玩家在等）。
const FALLBACK_PLAYER_LINE := "（有点累，先缓缓……）"


## 🔴 `W-C69`（2026-10-09）**与玩家的对话历史上限**（消息条数，含 user + assistant）。
##    = **最近 6 条消息**。
##    ⚠️ `W-C74`（2026-10-10）改口径：此前等价于"最近 3 轮往返（3×2）"，但缓冲现在**也装
##      居民主动发言**（单条 `assistant`）⇒ 6 条不再恰好等于 3 轮。语义统一为"**最近 6 条消息**"。
##    为什么需要上限：history **每条都会进 input token** ⇒ 不限轮数会随对话线性涨成本
##      （现档单次 dialogue `input ≈ 1900` token；3 轮 ≈ +250~400 ⇒ **单次成本 +13% 量级**）。
##    为什么是 6 条：够让 LLM 看出"我们在连续对话"（不再是每次重新见面），
##      又不至于把记忆/人设挤掉（`PromptAssembler` 有裁剪预算）。
##    ⚠️ 这是**成本与连贯性的折中**，不是"越多越好"。
const PLAYER_HISTORY_MAX_MESSAGES := 6


## 本地规则的开关
var local_rules_enabled: bool = true

## 🔴 LLM 封顶开关。**默认 false** —— 不显式打开就永远零调用。
##    第 3 步及以前的所有验收都依赖这个默认值（`llm_calls.jsonl` 行数不变）。
var llm_enabled: bool = false

var _agent_id: String = ""
var _name: String = ""
var _world: IWorld = null
var _config: Dictionary = {}
var _rules: Dictionary = {}

var _router: DecisionRouter = null

## 🔴 第 4 步引入：LLM 通道（经 `ILlm`，**不直接发 HTTP**）。
##    由 `attach_llm()` 注入；未注入时保持 null ⇒ 即使 `llm_enabled = true` 也不发。
var _llm: ILlm = null

## 🔴 在飞的请求：`request_id -> {tick, trigger, rule, kind, estimated_cost}`
##    用途：① 回调时知道"这次请求是为哪次触发发的"（回调不带 trigger）
##         ② `kind` 区分 tick 决策 / 玩家对话（第 5 步）—— 落地时**据此覆盖 target**
##         ③ `_dialogue_in_flight()` 用它统计在飞对话数
##    ⚠️ 第 5 步起**允许同时有多个**（用 `rid` 做 key，天然支持）：
##       tick 路径仍受"同 tick 只发一个"的守卫（`_handle_llm_route`），
##       对话路径受 `MAX_DIALOGUE_IN_FLIGHT` 限制 —— **两者各自独立计数**，互不挤占。
var _pending: Dictionary = {}

## 🔴 游戏日成本闸门（与其它 agent 共享同一个实例，由 `AgentManager` 注入）。
##    未注入时新建一个私有的 —— 单测直接 new ResidentAgent 时也能工作。
var _cost_guard: DecisionCostGuard = null

## 🔴 记忆流（第 4 步：`thought` 落库的目标）。
##    懒建于 `_memories()`；`AgentManager` 会长期持有 agent 实例，
##    所以这个实例自然活过 tick。
var _memory: MemoryStream = null
## 🔴 W-C83：灵魂状态（4 维 0..1，认知层内部量 —— **不进 `resident.state`**）
var _soul: Dictionary = {}
## 灵魂**基线**（由人设特质算一次，之后每天向它回归）
var _soul_baseline: Dictionary = {}
## 最近一次跨天巩固的统计（验收可读）
var _last_consolidate: Dictionary = {}

## 上一次产出的 Intent（供 get_ui_state 透出，便于观测）
var _last_intent: Dictionary = {}

## 上一次的路由决策（三层路由的结果，供观测/验收）
var _last_decision: Dictionary = {}

## 🔴 **调用方维护**的判定状态包（TriggerJudge 只读它，不写）
##   见 TriggerJudge 文件头的字段清单。
var _prev_state: Dictionary = {}

## 本 tick 感知到的事件（由外部通过 push_event() 注入；tick 末清空）
var _events_this_tick: Array = []

## 本地路径连续被拒次数（submit_intent 返回 ""）
var _local_fail_streak: int = 0
## 阻塞起点（累计游戏秒）；-1 = 未阻塞
var _blocked_since_abs: int = -1

## thinking 的当前值（信号去重用：只在状态**真的变化**时发）
var _thinking: bool = false

## 每个 tick 最多决策一次 —— 用 tick 号去重
var _last_decided_tick: int = -1

## 最近一次 LLM 失败原因（观测用；空 = 最近一次成功或没发过）
var _last_llm_failure: String = ""
## 最近一次落地失败原因（Intent 被 M2 拒 / target 非法等）
var _last_landing_error: String = ""

## 🔴 **仅供验收/调试**：resident 快照覆盖。null = 正常（走 `IWorld.get_resident`）。
##    见 `_resident_of()` 的注释 —— 用来精确构造"同地点 T2"这类场景。
##    ⚠️ 类型必须是 `Variant`：GDScript 的 `Dictionary` **不允许赋 null**
##       （`var x: Dictionary = null` 是编译期错误）。
var _resident_override_for_test: Variant = null
## 🔴 W-C13（起因闸门）验收钩子：最近一次**发给 LLM 的 PromptPack**（decision 路）。
##    为什么要它：`pack` 在 `_handle_llm_route()` 里是**局部变量**，验收拿不到 ⇒
##    「起因真的进了 prompt 正文」这条（第 ③ 层证据）就没有观测点。
##    ⚠️ **只读钩子**，不改任何生产行为（与 `get_last_decision()` 同类）。
var _last_pack_for_test: Dictionary = {}

## 🔴 `W-C69`（2026-10-09）：**与玩家的对话历史**（**内存，不落盘**）。
##    扁平列表：`[{role:"user",content:玩家说的}, {role:"assistant",content:我说的}, ...]`。
##    🔴🔴 `W-C74`（2026-10-10）**扩容了写入方**：此前**只有** T1 的成对往返写它；现在
##      **居民主动对玩家说的话**（`T10`/`T5`，`target == player`）也写一条 `assistant`
##      （`_remember_my_utterance`）⇒ 序列**不再严格交替**（可能连续两条 `assistant`）。
##      裁剪随之改成**按条**（`_trim_player_dialogue`）。
##    ⚠️ **T8（被搭话）/ T9（旁听）仍刻意不写**：那是"居民⇄居民"的对话，
##      与"跟玩家的对话"混在一条 history 里会让居民**把跟邻居说的话当成跟玩家说的**
##      （串味）。`W-C74` 的判据 `target == player` **天然排除**它们（它们 target 是居民）。
##    ⚠️ 易失：进程内有效，重开游戏即清空 —— **对话本就是"当场"的事**（与星露谷同口径）。
var _player_dialogue: Array = []



# ============================================================
# IAgent · setup
# ============================================================

## config 期望含：
##   {agent_id, name, rules:{...}?}
##   `rules` 是 decision_rules.json 解析结果（可选）
##
## 🔴 签名**严格保持契约的 2 参**（`IAgent.setup(config, world)`）。
##    LLM 通道不从这里进 —— 走独立的 `attach_llm()` / `attach_cost_guard()`。
##    为什么：改签名会破坏契约；且"世界依赖"与"LLM 依赖"是两个正交的注入点，
##    分开注入让"不接 LLM"的旧验收（第 1~3 步）**一行都不用改**。
func setup(config: Dictionary, world: IWorld) -> void:
	_config = config.duplicate(true)
	_world = world
	_agent_id = str(config.get("agent_id", ""))
	_name = str(config.get("name", ""))
	_rules = config.get("rules", {}) if (config.get("rules") is Dictionary) else {}
	# 🔴 W-C83：灵魂基线由**人设特质**算出（`SoulState.TRAIT_BIAS`），初始状态 = 基线。
	#    人设从世界读（`setup` 的 config 只带 id/name/rules —— 别在这里假设它含 personality）。
	var pers: Dictionary = {}
	if world != null:
		var r0: Dictionary = world.get_resident(_agent_id)
		var p0: Variant = r0.get("personality", {})
		if p0 is Dictionary:
			pers = p0
	_soul_baseline = SoulState.baseline_for(pers)
	_soul = SoulState.initial(pers)
	_last_consolidate = {}

	_router = DecisionRouter.new()
	_router.configure(_rules)
	_router.local_enabled = local_rules_enabled
	_router.triggers_enabled = true
	# 🔴 由 llm_enabled 决定 —— 默认 false。
	_router.llm_enabled = llm_enabled

	_prev_state = _fresh_prev_state()
	_last_intent = {}
	_last_decision = {}
	_events_this_tick = []
	_local_fail_streak = 0
	_blocked_since_abs = -1
	_last_decided_tick = -1
	_last_llm_failure = ""
	_last_landing_error = ""
	# 注意：`_pending` **不清空** —— 在飞请求属于外部生命周期，
	# 重新 setup 不该假装它没发生过（清了会漏回调）。正常用法是 setup 只调一次。


## 🔴 注入 LLM 通道（第 4 步）。**同时**把 `llm_enabled` 打开。
##
## 为什么不放在 setup 里：见 setup 的注释（正交注入点 + 不改契约签名）。
##
## llm 为 null 时忽略并打 WARNING（不静默 —— "以为接上了其实没接"是最难查的坑）。
func attach_llm(llm: ILlm) -> void:
	if llm == null:
		push_warning("ResidentAgent.attach_llm(%s): 传入 null，忽略（保持零调用）" % _agent_id)
		return
	_llm = llm
	llm_enabled = true
	if _router != null:
		_router.llm_enabled = true
	# 🔴 只在首次连接时连信号（重复 attach 会重复回调 —— 同一请求落两次）
	if not llm.request_completed.is_connected(_on_llm_completed):
		llm.request_completed.connect(_on_llm_completed)
	if not llm.request_failed.is_connected(_on_llm_failed):
		llm.request_failed.connect(_on_llm_failed)


## 🔴 注入共享的成本闸门（第 4 步）。
## 不注入时自动建私有实例（保证单测直接 new 也能工作）。
func attach_cost_guard(guard: DecisionCostGuard) -> void:
	if guard != null:
		_cost_guard = guard


## 关闭 LLM 通道（回到零调用）。验收与调试用。
func detach_llm() -> void:
	llm_enabled = false
	if _router != null:
		_router.llm_enabled = false



func get_agent_id() -> String:
	return _agent_id


func get_name() -> String:
	return _name


# ============================================================
# IAgent · on_tick（三层路由入口）
# ============================================================

## 🔴 契约要求：必须**立即返回**，不得阻塞等 LLM。
##    第 4 步起：`ROUTE_LLM` 分支会在**不阻塞**的前提下发起异步请求（或走本地兜底）。
func on_tick(tick: int) -> void:
	if _world == null or _agent_id == "":
		return
	if tick == _last_decided_tick:
		return
	_last_decided_tick = tick

	# 🔴 W-C97c（B1/B3 P1）：**受伤倒下 = 这一 tick 什么都不做**。
	#    世界侧已把 `runtime.incapacitated` 置 true ⇒ 不跑 LocalRules、不发 LLM（不白烧 token）、
	#    不提交任何 Intent。感知流清空（伤好之后不该"补看"这一段时间里攒的事件）。
	#    ⚠️ 不拦 `on_new_day()` —— 记忆日切/巩固照跑（他还没死，只是起不来）。
	var self_res := _world.get_resident(_agent_id)
	if bool((self_res.get("runtime", {}) as Dictionary).get("incapacitated", false)):
		_events_this_tick.clear()
		return

	# 🔴 每个 tick **只取一次快照、只决策一次**（验收⑧）。
	var view := _world.get_agent_view(_agent_id)
	var resident := _resident_of(view)
	if view.is_empty() or resident.is_empty():
		return

	var local_decision: Dictionary = {}
	if local_rules_enabled:
		local_decision = _router.decide_local(view, resident)

	var decision := _router.route_decision(view, resident, local_decision, _prev_state, _events_this_tick)
	_last_decision = decision

	var route := str(decision.get("route", DecisionRouter.ROUTE_NONE))
	match route:
		DecisionRouter.ROUTE_LOCAL:
			_handle_local(local_decision, view, tick)
		DecisionRouter.ROUTE_LLM:
			# 🔴 第 4 步：真调 LLM（异步）。关着就是第 3 步行为（仅记账）。
			_handle_llm_route(decision, view, resident, tick)
		_:
			pass

	_advance_prev_state(view, resident)
	_events_this_tick = []


## 取本 tick 的 resident 快照。
##
## 🔴 默认走 `IWorld.get_resident()` —— 生产路径**逐字节不变**。
##    仅当验收显式注入 `resident_override_for_test` 时改用它。
##
## 为什么要这个钩子：本模块的 LLM 断言需要**精确构造**"当前日程块与所在地点相同、
## 但块下标变了"的场景（= M0 发现的『同地点 T2 → 花钱』路径）。
## 用真实世界做不到 —— `reset_world()` 后 `current_index` 从 -1 起步，
## 自然推进到"同地点且不触发需求衰减"的时点要几十秒现实时间且状态不可控
## （hunger 会增长到触发 eat → 路由变 local）。
## 用 override 让场景可控，同时**不污染任何生产行为**。
func _resident_of(_view: Dictionary) -> Dictionary:
	if _resident_override_for_test is Dictionary:
		var ov: Dictionary = _resident_override_for_test
		if not ov.is_empty():
			return ov
	return _world.get_resident(_agent_id)


# ============================================================
# 层次3 · LLM 决策（第 4 步）
# ============================================================

## 🔴 **唯一判据**：本决策是否由「感知到某个事件」触发 ⇒ 返回该事件的 `event_id`，否则 `""`。
##
## 依据 `docs/契约/日志schema.md` §3.1（`caused_by` 填法表）：
##   · **链根**（日程切换 / 玩家输入 / 种子注入 / 本地规则 / 系统事件）⇒ `""`
##   · **"感知到某事件"而触发**（居民 A 说话 B 听到、B 看到 A 劝架）⇒ 被感知事件的 `event_id`
##
## 实现口径：`TriggerJudge._hit()` 把感知到的事件 id 放进命中的 `context.event_id`
##   （T1（玩家对话）见 `TriggerJudge.gd:164`、T3（社交冲突）见 `:246`）。
##   ⇒ 有 `context.event_id` 就是"感知型"，没有就是链根。
##
## 🔴 为什么抽成一个函数：判据只有一处，断言才好写、RV 才好做。
##    若散在调用点上，"填了没" 与 "填对了没" 会各写一半。
func _caused_by_of(decision: Dictionary) -> String:
	var ctx: Dictionary = decision.get("context", {})
	return str(ctx.get("event_id", ""))


## 🔴 2026-10-10（`W-C73`）：decision 的**目标对象 id**（`context.target`），供 T5 的
##    「对同一对象」冷却记账用（见 `_note_trigger(..., target)`）。
##    非 T5 的 decision 也可能带 target（T10 的 target 由 LLM 产出，发起时 context 里没有）
##    ⇒ 取不到就返回 `""`（⇒ `_note_trigger` 不写 per-target 结构，行为与旧版一致）。
func _target_of_decision(decision: Dictionary) -> String:
	var ctx: Variant = decision.get("context", {})
	if not (ctx is Dictionary):
		return ""
	return str((ctx as Dictionary).get("target", ""))


## 🔴 **本函数必须立即返回** —— 里面不得出现 `await`。
##
## 三种去向：
##   ① LLM 关着 / 没注入 → 仅记账（= 第 3 步行为，零调用）
##   ② 已有在飞请求   → 不重复发（同 tick 只允许一个）
##   ③ 成本闸门拦住   → 立即本地兜底，不发
##   否则：组装 pack → request → 登记 pending → thinking=true
func _handle_llm_route(decision: Dictionary, view: Dictionary, resident: Dictionary, tick: int) -> void:
	var rule_id := str(decision.get("rule", ""))
	var trigger := str(decision.get("trigger", ""))

	# ---- ① 零调用封顶（默认路径）----
	if not llm_enabled or _llm == null:
		_note_trigger(rule_id, view, _target_of_decision(decision))
		return

	# ---- ② 已有在飞请求：不重复发，但也**不重复记账** ----
	#    （记账已在首次发出时做过；这里直接返回，避免配额被重复扣）
	if not _pending.is_empty():
		return

	# ---- ③ 成本闸门（🔴 在扣动扳机之前拦，不是事后统计）----
	var guard := _guard()
	var day := _cur_day(view)
	if not guard.allow(day):
		_last_llm_failure = "budget"
		push_warning("ResidentAgent(%s): 本游戏日已达成本上限（%d 次），改走本地兜底"
				% [_agent_id, guard.calls_total()])
		_fallback_local(view, tick, trigger)
		return
	if guard.should_warn(day):
		guard.mark_warned()
		push_warning("ResidentAgent(%s): 本游戏日 LLM 调用已达目标线（%d 次 ≈ ¥%.4f）"
				% [_agent_id, guard.calls_total(), guard.estimated_cost(day)])

	# ---- 组装 prompt ----
	# 🔴 D-1（2026-10-03）：T8「别人对我说了话」与 T1「玩家对我说了话」在**语义上同类**
	#    ⇒ 必须走 `dialogue.tmpl`（含 `partner` 块「有人跟你说话了」）。
	#    改之前这里恒走 `build_pack()` ⇒ `decision.tmpl`，里面**没有任何块**告诉 LLM
	#    "有人刚跟你说话" ⇒ 居民只看到「你原本打算：{{goal}}」⇒ 回应必然是 `move_to`（去干活）。
	#    判据：**触发器 == T8 就走对话模板，其余走决策模板**。
	#    ⚠️ 分叉只看 `trigger`，**不碰** T1 —— T1 走的是另一条路（`_handle_dialogue_route`），
	#       两条路在"发起处"就分开了，这里改不到它。
	var ctx: Dictionary = decision.get("context", {})
	var is_addressed := trigger == "T8_addressed"
	# 🔴 2026-10-04（T9 旁听 · L2 跨第三方）：T9 也是"听到有人说话" ⇒ **同样走 `dialogue.tmpl`**。
	#    与 T8 的区别只有两点：① `kind` 用 "overheard"（见下方 `_pending` 的注释）；
	#    ② 模板入参 `is_overheard = true` —— 措辞（「对**别人**说」而不是「对我说」）
	#       归 M5 的模板，M3 只负责把入参传下去（M0 裁决 R5）。
	var is_overheard := trigger == "T9_overheard"
	# 🔴 2026-10-04（P1 · T10）：居民**主动**找玩家。它走**决策模板**（不是对话模板）——
	#    理由：`dialogue.tmpl` 的 `partner` 块语义是「**有人跟我说话**」，
	#    而 T10 是**我**要开口 ⇒ 措辞不匹配；且"主动"必须包含"我决定不去搭话"，
	#    那正是 `decision.tmpl`（从十个动作里挑一个）能表达的。
	#    ⚠️ `kind` 用新值 `"approach"`，**绝不能用 `"dialogue"`** ——
	#    `_land_llm_intent()` 会把 `kind == "dialogue"` 的 target **强制覆盖成玩家**（T1 专用）。
	#    T10 的 target 由 **LLM 自己**产出（prompt 里能看到玩家）。
	var is_approach := trigger == "T10_approach_player"
	# 🔴 W-C17（2026-10-09）：T6 每日总结走**第三个模板**（`daily_summary.tmpl`）。
	#    判据用 **rule id**（`T6_daily_summary`），不是契约 trigger（`T6_summary`）——
	#    `decision.get("rule")` 来自 config 规则 id，与 `_note_trigger()` 同口径。
	var is_summary := rule_id == "T6_daily_summary"
	var is_dialogue_like := is_addressed or is_overheard
	var memories := _retrieve_memories(view)
	# 🔴 W-C84：温度与长度上限都过一遍灵魂状态（基线时与旧值相同）
	var temperature := _soul_temperature(_temperature_for(trigger))
	var pack: Dictionary
	if is_summary:
		# 🔴 每日总结：把"今天的事"拼进 prompt（`today_events` 是 daily_summary.tmpl 的专属变量）。
		#    变量来源：persona_lines / day / today_seed / status 由 `build_vars` 出，
		#    `today_events` 由本行的 `build_today_events()` 出。
		var today := _cur_day(view)
		pack = PromptBuilder.build_daily_summary_pack(
				view, resident, memories,
				PromptBuilder.build_today_events(memories, today),
				ContractTypes.TEMPERATURE_NORMAL, _soul_max_tokens(300), SoulState.describe(_soul))
	elif is_dialogue_like:
		pack = PromptBuilder.build_dialogue_pack(
				view, resident, memories,
				str(ctx.get("actor_name", "")),   # partner_name：谁在说
				str(ctx.get("content", "")),      # partner_line：说了什么
				temperature,
				is_overheard,                     # 🆕 旁听标记（T8/T1 恒 false）
				str(ctx.get("target_name", "")),  # 🆕 旁听时"他这话是对谁说的"（T8/T1 传 ""）
				400, [], SoulState.describe(_soul))  # 🔴 W-C83：灵魂状态行
	else:
		# 🔴 2026-10-04（`W-C30` 甲-A · M0 批）：把**触发本次决策的起因**传给 prompt。
		#    根因：`DecisionRouter` 早就把起因写进了 `plan["reason"]`，但**无人消费**，
		#    且 `decision.tmpl` 没有「起因」槽 ⇒ LLM 从来不知道自己是"为什么被叫醒的"。
		#    T10 受害最深：它的**全部语义**就是「玩家在附近」，而那恰恰是唯一没告诉 LLM 的东西
		#    ⇒ 实测 15 次触发里 14 条 target 是【地点】、thought 与玩家无关。
		#    🔴 **闸门落在这一行**（M0 裁决 §2.4 / 本单 §1.3）：只给 T10 传值。
		#      为什么闸门在 M3 而不在模板：**"哪个触发器的语义靠 reason 承载"是语义判断**，
		#      "槽位"才是 M5 的事。⇒ M5 改措辞、M3 改闸门，边界干净。
		#      ⚠️ 将来「甲-B」（放开到全部 trigger）= **删掉这个 `if` 的三元**，
		#         `PromptBuilder` 一行都不用动（空值不发块已由它保证）。
		#    🔴 传的是 `decision["reason"]`（**不是**已删的 `prompt_hint`）—— 见 `DecisionRouter`。
		# 🔴 2026-10-05（`W-C13` 甲-B · M3）：闸门从「**只 T10**」放开到
		#    「**语义靠起因承载**的 trigger」。加进清单的每一条都要能回答
		#    "这条 trigger 的语义是否靠起因承载？"——
		#      · `T10_approach_player` —— 全部语义是"玩家在附近"（原闸门，保留）
		#      · `T3_conflict` 🔴 —— 全部语义就是"**感知到别人的冲突**"；
		#        实测不带起因时 LLM 会去吃饭（content = "去王大爷家吃了一顿"）——
		#        即「机制通了、语义没通」。
		#    ⚠️ 用的是**契约 trigger 值**（`T3_conflict`），**不是** config 的 rule id
		#       （`T3_social_conflict`）—— 见 `TriggerJudge.RULE_TO_TRIGGER`；写错会静默不生效。
		# 🔴🔴 2026-10-09（`W-C42`）：**改读 `cause`（LLM 起因口径），不再读 `reason`（诊断口径）。**
		#    为什么：此前二者**共用一个字段** ⇒ T3 那句
		#    `"同地点（plaza）感知到 res_02 的冲突，重要性 9 ≥ 5"` **原样进了 LLM prompt**
		#    ⇒ 人话里混着裸 id / 门槛数 = 噪音。现在 `TriggerJudge._hit()` 分两串产出：
		#      · `reason` = 诊断口径（含 id/门槛，**只给路由日志**）
		#      · `cause`  = LLM 起因口径（**人话**，逐字进 prompt）
		#    ⇒ 本闸门 = "**这条 trigger 的 LLM 起因是人话吗**" ⇒ 按 `trigger` **白名单**放行。
		#    ⚠️ 用**契约 trigger 值**（如 `T3_conflict`），**不是** config 的 rule id
		#       （`T3_social_conflict`）—— 见 `TriggerJudge.RULE_TO_TRIGGER`；写错会静默不生效。
		#    ⚠️ 只有走**本分支（`decision.tmpl`）**的 trigger 才该在这里 ——
		#       `T1`/`T8`/`T9` 走 `dialogue.tmpl`（**没有 `trigger_reason` 槽**）
		#       ⇒ 把它们加进来是**死数据**（槽都没有，填了也不发）。T1/T8 的语境自带、
		#       T9 的"说了什么"由 `partner_overheard` 块承载。
		#    🔴 本次放开 `T4`/`T5`（措辞已在 `TriggerJudge` 里改成人话）：
		#      · `T4_schedule_blocked` —— 语义是"想去做某事却一直没成"；
		#      · `T5_encounter` —— 语义是"路上碰到了熟人"。
		#    ⚠️ 未放开：`T2`/`T6`/`T7` 的 `cause` 仍为空（它们语义不靠起因承载，
		#       `cause` = `""` ⇒ `PromptBuilder` **整块不发**）。
		# 🔴🔴 W-C73（2026-10-10）：白名单此前误写 **config rule id** `"T5_valuable_encounter"`，
		#    判据比的却是**契约 trigger 值**（`decision["trigger"]` = `"T5_encounter"`，
		#    见 `TriggerJudge.RULE_TO_TRIGGER`）⇒ **永远匹配不上** ⇒ T5 的 `cause` 从没进过
		#    prompt ⇒ 模型不知"我为什么开口"，只凭空输出默认招呼「新来的吧」（`W-C42` 遗留坑）。
		#    ⇒ 必须写契约值。另三条恰好值相同（契约值与 rule id 同名），只有 T5 异构 ⇒ 只在 T5 显形。
		var reason_bearing := [
			"T10_approach_player",
			"T3_conflict",
			"T4_schedule_blocked",
			"T5_encounter",
		]
		# 🔴 读 `cause`（不是 `reason`）。`cause` 为空 ⇒ 传空串 ⇒ 块整块不发。
		var trigger_reason := str(decision.get("cause", "")) \
				if reason_bearing.has(trigger) else ""
		# 🔴🔴 W-C72（2026-10-10）：把「跟玩家之前聊过的话」也送进 `decision.tmpl`。
		#    为什么需要：走本分支的 `T10_approach_player`（居民**主动**找玩家）此前
		#    **既不读也不写**这份历史（`W-C69` 只挂在 `kind=="dialogue"` = T1 那条路上）
		#    ⇒ 已跟玩家聊 3 轮，主动搭话时仍问「新来的吧」（用户 2026-10-10 实测）。
		#    ⚠️ `_player_dialogue` 是"**跟玩家**说的话"—— `T5`/`T3`/`T4` 的对面可能是
		#       **居民**，故模板里该块措辞刻意写「你跟**这位玩家**之前聊过的话」（不笼统）。
		#    ⚠️ 空缓冲 ⇒ 空串 ⇒ `PromptBuilder` **整块不发**（不会凭空多一句废话）。
		#    🔴 传参用**位置参**（第 7 位）—— GDScript 不支持跳过中间位置参、也不支持关键字参。
		pack = PromptBuilder.build_pack(view, resident, memories, temperature, _soul_max_tokens(400),
				trigger_reason, _player_dialogue, _cur_abs(view),
				SoulState.describe(_soul))  # 🔴 W-C83：灵魂状态行（第 9 位）

	# 🔴 发之前先自检 pack（省一次注定失败的往返）
	#    `validate_prompt_pack` 会检查"必须有 trim_priority=0 的块"等结构要求。
	var pc := ContractTypes.validate_prompt_pack(pack)
	if not pc["ok"]:
		# 🔴 这是 M3 自己的 bug，不静默降级
		_last_llm_failure = "invalid_prompt"
		push_error("ResidentAgent(%s): 组装出的 PromptPack 不合法 —— %s"
				% [_agent_id, str(pc["error"])])
		_fallback_local(view, tick, trigger)
		return

	var meta := {
		"agent_id": _agent_id,
		# 🔴 D-1：T8 走的也是对话模板 ⇒ 日志口径必须跟着标 "dialogue"
		#    （与 `_handle_dialogue_route` 的 meta 同口径；统计"对话类调用"时才不会漏 T8）
		# 🔴 2026-10-04（T9）：旁听同理 —— 它走的也是 `dialogue.tmpl`。
		# 🔴 W-C17（2026-10-09）：T6 每日总结的日志口径是 `"daily_summary"`
		#    （∈ `ContractTypes.CALL_TYPES`）—— M6 按 call_type 分组统计时要能区分。
		"call_type": "daily_summary" if is_summary else ("dialogue" if is_dialogue_like else "decision"),
		# 🔴🔴 W-C61 丙 / W-C63 §2.2（2026-10-07）：这里**故意不设** `player_initiated`。
		#    理由：T8/T9 是**居民之间**的对话，**不是**玩家发起 ⇒ 它们**必须继续消耗配额**。
		#    缺省即 false ⇒ M1 侧 `consume_quota` 保持 true ⇒ 仍扣。
		#    ⚠️⚠️ **千万不要在这里补 `"player_initiated": true`** ——
		#       那会让"居民互相搭话"也不占额度 ⇒ 配额形同虚设
		#       （正是 `W-C61` 契约 §2② 要拦的"NPC 把额度烧光"）。
		#    🔴 **有网**：`tests/verify_llm.gd` 的「T8/T9 形状的 dialogue **仍扣**」断言
		#       会在改错时**立刻报红**（RV-A 实测过它就是为抓这个而写）。
		# 🔴 世界时间只能由 M3 传给 M1（L1 无权反查 L3）
		"tick": tick,
		"day": day,
		# 🔴 2026-10-09（W-C40）：**为什么调**（命中的规则 id）—— M1 只透传进日志。
		#    为什么需要：查"某动作发生了多少次"此前要绕一大圈（日志不记 ⇒ 只能反查事件流，
		#    而事件流又不含动作名）。本字段让 `llm_calls.jsonl` 里直接能按规则筛。
		#    `action` **不在这里传** —— 发请求时还不知道 LLM 会产出什么动作
		#    （见 `_on_llm_completed` 的补记说明）。
		"trigger": trigger,
	}
	# 组装 temperature 已在 pack 里；meta 里的 high_tension 只是冗余提示，不用。

	# ---- 发请求（立即返回 rid）----
	_last_pack_for_test = pack.duplicate(true)   # 🔴 W-C13 验收钩子（只读，不改行为）
	# 🔴 W-C17：T6 用 `agent_daily_summary` schema（不是 `agent_decision`）——
	#    两者的输出字段完全不同（无 action/target/dialogue，改判据见 `DecisionSchema.agent_daily_summary()`）。
	var rid := _llm.request(pack,
			DecisionSchema.agent_daily_summary() if is_summary else DecisionSchema.agent_decision(),
			meta)

	# 🔴 rid <= 0 = **不会有 request_failed 回调**的四种情形：
	#    provider 未就绪 / quota / budget / 裁完仍超预算
	#    ⇒ 必须就地兜底，不能等回调（等不到）
	if rid <= 0:
		_last_llm_failure = "rejected_before_send"
		_fallback_local(view, tick, trigger)
		return

	# 🔴 rid > 0 也**不代表**"已入队"：`_reject_input` 那 4 条也返回真实 rid，
	#    它们的 `request_failed` 走 `call_deferred` —— **异帧**才到。
	#    ⇒ 且等且记，绝不假设"这一帧就有结果"。
	_pending[rid] = {
		"tick": tick,
		"trigger": trigger,
		"rule": rule_id,
		# 🔴 D-1（2026-10-03）：`kind` 供落地时分叉（`_land_llm_intent` 读它）。
		#    ⚠️⚠️ **值必须是"addressed"，绝不能用 "dialogue"** ——
		#    `_land_llm_intent` 的 `:451` 那段是 **T1 专用**：
		#      `if kind == "dialogue" and action in RESIDENT_TARGET_ACTIONS: target = PLAYER_ID`
		#    T1 需要它（玩家问话，唯一回话对象就是玩家）；
		#    **T8 绝不能命中它** —— B 被 A 搭话，回话对象是 **A**。
		#    若这里写 "dialogue" ⇒ target 被篡改成 player ⇒ 关系记错人 / M4 画错线 /
		#    `caused_by` 链也错（链的"下一跳"指向了错的人）⇒ **整条链白做**（坑 D）。
		#    ⇒ 判据不成立（不是 "dialogue"）⇒ :451 不执行 ⇒ T8 的 target 原样保留。
		#  🔴 2026-10-04（T9）：旁听用**第三个值** "overheard"（同样不命中 :451 那段）。
		#    与 T8 分开取值是**必须的** —— 两者在日志/观测里要能区分（一个是被搭话、一个是旁听），
		#    合成同一个值会让 M6 的触发审计失真。
		#  🔴（P1 · T10）主动找玩家用**第四个值** "approach"：同样**不命中** :451
		#    ⇒ target 由 LLM 决定，**不被强制改成玩家**（M0 派单 §2 的硬要求）。
		#  🔴（W-C17 · T6）每日总结用**第五个值** "summary" —— 回调按它分流到
		#    `_save_reflection_memory()`（**不走** `_land_llm_intent()` 那条动作路，
		#    因为 daily_summary 的输出里**没有 action**）。
		"kind": "summary" if is_summary else ("addressed" if is_addressed else ("overheard" if is_overheard else ("approach" if is_approach else ""))),
		"estimated_cost": DecisionCostGuard.COST_PER_CALL_CNY,
		# 🔴 2026-10-03（M0 · caused_by 生产路径）：把"感知到的事件 id"一路带到 Intent。
		#    见 `_caused_by_of()` 的说明（唯一判据）。
		"caused_by": _caused_by_of(decision),
	}
	_note_trigger(rule_id, view, _target_of_decision(decision))
	guard.note_call(day, _agent_id)
	_set_thinking(true)


# ============================================================
# LLM 回调槽（第 4 步）
# ============================================================

## 请求成功。落地成 Intent 并提交世界。
func _on_llm_completed(request_id: int, result: Dictionary) -> void:
	# 🔴 只处理**自己的**请求：ILlm 的信号是全局广播的，所有 agent 都收到。
	if not _pending.has(request_id):
		return
	var ctx: Dictionary = _pending[request_id]
	_pending.erase(request_id)
	_set_thinking(false)   # 🔴 先落 false：后面任何分支 return 都不会残留 true

	if not bool(result.get("ok", false)):
		# 防御性：契约说 ok 时才 emit completed，但别假设
		_last_llm_failure = "not_ok"
		_fallback_local_current(ctx, "not_ok")
		return

	var data: Variant = result.get("data", {})
	if not (data is Dictionary) or (data as Dictionary).is_empty():
		_last_llm_failure = "empty_data"
		_fallback_local_current(ctx, "empty_data")
		return

	# 🔴 W-C17（2026-10-09）：T6 每日总结的落地**不走动作路** ——
	#    它产出的是 `reflection` 记忆，不是 Intent（`agent_daily_summary` schema 里
	#    **没有** action / target / dialogue）。若误走 `_land_llm_intent()`，
	#    `action` 恒空 ⇒ `invalid_action` ⇒ 退本地兜底 ⇒ **reflection 永远落不了库**。
	var d: Dictionary = data
	if str(ctx.get("kind", "")) == "summary":
		var view := _world.get_agent_view(_agent_id)
		_save_reflection_memory(str(d.get("summary", "")), str(d.get("mood", "")),
				int(d.get("importance", 0)), view)
		return

	_land_llm_intent(d, ctx)


## 请求失败（含重试耗尽 / 本地门禁拒发）。
func _on_llm_failed(request_id: int, reason: String, _attempts: int) -> void:
	if not _pending.has(request_id):
		return
	var ctx: Dictionary = _pending[request_id]
	_pending.erase(request_id)
	_set_thinking(false)   # 🔴 失败路径必须落 false（契约 ILlm.gd:120）
	_last_llm_failure = reason
	# 🔴 M3 收到后必须走本地兜底，不得让玩家看到报错（契约 ILlm.gd:120）
	_fallback_local_current(ctx, reason)


# ============================================================
# LLM 输出 → Intent 落地
# ============================================================

## 把 LLM 的 `data` 落成 Intent 并提交；任何一步不对就退回本地兜底。
func _land_llm_intent(data: Dictionary, ctx: Dictionary) -> void:
	var view := _world.get_agent_view(_agent_id)
	if view.is_empty():
		_last_landing_error = "view_empty_at_landing"
		return

	var action := str(data.get("action", ""))
	var target := str(data.get("target", ""))
	var dialogue := str(data.get("dialogue", ""))
	var thought := str(data.get("thought", ""))
	var importance := int(data.get("importance", 0))

	# ---- ①' 🔴 第 5 步：dialogue 路径上，把「居民类动作」的 target **强制覆盖成玩家** ----
	#
	# 依据不是我发明的规则，是**既有契约口径**（`数据结构.md §3.0.1` + 本文件 trigger 的注释）：
	#   「🔴 **trigger 由 M3 填** —— **LLM 不产出 trigger**」。
	#   同理：**玩家问话的唯一合理回话对象就是玩家本人** —— 这是**路由决定**，
	#   不是 LLM 的创作内容。契约"必走 LLM"管的是**句子的来源**，`target` 不在此列。
	#
	# 🔴 不覆盖的后果（M0 审批 §3.2 实测过）：`dialogue.tmpl:110` 明写 `talk_to →【居民】ID`、
	#   而【可用居民 ID】清单里**没有玩家**，`DecisionSchema` 的示例又是 `"target":"res_04"`
	#   ⇒ LLM 极可能照抄一个 `res_XX`。那个 id **能通过** `_target_exists()` ⇒
	#   `conversation_partner` 指向**错的居民**、关系记错人、M4 画错线 —— **但气泡照样画**
	#   ⇒ 验收标准"居民能回一句"**照样绿**（假绿形态⑤：会失败但验错了东西）。
	#
	# ⚠️ 只覆盖**居民类动作**（`RESIDENT_TARGET_ACTIONS`）：`move_to`/`work` 的 target 是**地点**，
	#   覆盖了会把"想走开"变成"跟玩家说话"。
	if str(ctx.get("kind", "")) == "dialogue" and ContractTypes.RESIDENT_TARGET_ACTIONS.has(action):
		target = ContractTypes.PLAYER_ID

	# ---- ① 动作合法性（schema 的 enums 已拦，这里防御性再查）----
	if not ContractTypes.is_valid_action(action):
		_last_landing_error = "invalid_action:%s" % action
		push_warning("ResidentAgent(%s): LLM 返回非法动作「%s」，改本地兜底" % [_agent_id, action])
		_fallback_local_view(view, ctx, "invalid_action")
		return

	# ---- ② 动作与 target 的搭配（契约 §5.1.2）----
	if ContractTypes.ACTIONS_REQUIRING_TARGET.has(action) and target == "":
		_last_landing_error = "missing_target:%s" % action
		_fallback_local_view(view, ctx, "missing_target")
		return
	if ContractTypes.ACTIONS_REQUIRING_DIALOGUE.has(action) and dialogue == "":
		_last_landing_error = "missing_dialogue:%s" % action
		_fallback_local_view(view, ctx, "missing_dialogue")
		return

	# ---- ③ 🔴 target 必须真实存在（防 LLM 编 ID）----
	if target != "":
		var ok_target := _target_exists(target, action, view)
		if not ok_target:
			_last_landing_error = "unknown_target:%s" % target
			push_warning("ResidentAgent(%s): LLM 编了一个不存在的 target「%s」，改本地兜底"
					% [_agent_id, target])
			_fallback_local_view(view, ctx, "unknown_target")
			return

	# ---- ④ 构造 Intent ----
	var tick := int(ctx.get("tick", _world.get_tick()))
	# 🔴 E1（2026-10-03）：关系变化量（契约 `数据结构.md §5.1.4`）。
	#    方向是 **actor 对 target 单向**；**只在 target 是真实居民**时才有意义 ——
	#    空 / 地点 / player 一律**不装这两个键**（装了 ⇒ M2 会给"去河边"记一笔好感 = 语义假绿）。
	#    夹取用契约函数（越界不拒绝，夹到边界 —— 与 importance 同策略）。
	var payload_out: Dictionary = {
		"importance": ContractTypes.clamp_importance(importance),
		"activity": "",
		"dialogue": dialogue,
		"thought": thought,
	}
	# ⚠️ 守卫两个条件缺一不可：
	#    ① `ContractTypes.RESIDENT_TARGET_ACTIONS.has(action)` —— 只有"对人"的动作才谈关系
	#       （`move_to` 的 target 是地点，即便 id 恰好命中也不该记）。
	#    ② `_is_real_resident_target(...)` —— 排除空 / 地点 / **player** / 自己。
	#    🔴 注意本处守卫**不依赖 `kind`**（与 T1 的 target 覆盖不同）——
	#       因为判据是"target 本身是不是居民"，与"谁发起的"无关。
	if ContractTypes.RESIDENT_TARGET_ACTIONS.has(action) and _is_real_resident_target(target, view):
		# ⚠️ 用**单行**赋值 —— GDScript 不容许 `=` 后直接换行（指令文件里是伪代码缩进，
		#    照抄会报 `Expected an expression after "="`，本步实踩）。
		payload_out["affinity_delta"] = ContractTypes.clamp_affinity_delta(int(data.get("affinity_delta", 0)))
		payload_out["familiarity_delta"] = ContractTypes.clamp_familiarity_delta(int(data.get("familiarity_delta", 0)))

	var intent := {
		"intent_id": _next_llm_intent_id(),
		"agent_id": _agent_id,
		"type": action,
		"target": target,
		"payload": payload_out,
		# 🔴 trigger 由 M3 填（来自本次路由命中的规则）—— LLM 不产出 trigger
		"trigger": str(ctx.get("trigger", "")),
		"issued_at_tick": tick,
		# 🔴 2026-10-03（M0 · caused_by 生产路径）：由"感知型触发"带上被感知事件的 id。
		#    取值在 `_handle_llm_route()` 里算好存进 ctx（唯一判据 `_caused_by_of()`）。
		#    链根（T7_seed / T2 / T6 / 兜底等）⇒ ctx 里没有 `caused_by` ⇒ 落回 ""。
		"caused_by": str(ctx.get("caused_by", "")),
	}

	# ---- ⑤ 契约校验 ----
	var v := ContractTypes.validate_intent(intent)
	if not v["ok"]:
		_last_landing_error = "validate_intent:%s" % str(v["error"])
		push_warning("ResidentAgent(%s): LLM Intent 校验不过 —— %s，改本地兜底"
				% [_agent_id, str(v["error"])])
		_fallback_local_view(view, ctx, "validate_intent")
		return

	# ---- ⑥ 提交世界 ----
	_last_intent = intent.duplicate(true)
	var event_id := _world.submit_intent(intent)
	if event_id == "":
		# 被 M2 拒（极少见 —— 上面已做过前置校验）
		_local_fail_streak += 1
		if _blocked_since_abs < 0:
			_blocked_since_abs = _cur_abs(view)
		_last_landing_error = "submit_rejected"
		return

	_local_fail_streak = 0
	_blocked_since_abs = -1
	_last_landing_error = ""
	_last_llm_failure = ""

	# ---- ⑥' 🔴 第 5 步：居民真的说了话 → 通知表现层（气泡）----
	#
	# 🔴🔴 2026-10-11（`W-C75`）：判据从 `action == "talk_to"` **放宽到"任何会说话的对人动作"**。
	#    **真机实测**（用户第三次试玩）：老周用 `argue_with` 回了 **4 次**（顶嘴），
	#      `agent_spoke` **一次都没发** ⇒ M4 没有气泡 ⇒ 玩家屏幕上**什么都没有**
	#      ⇒ 用户报「**经常不回答**」（实测 **9 条回复里 4 条不可见 = 44%**）。
	#    🔴 **同一处还漏了别的东西**：下面「居民主动发言进历史」（`W-C74`）也被这道
	#      `talk_to` 判据挡住了 ⇒ **顶嘴时说的话同样没进对话历史** ⇒ 一并修好。
	#    判据用 `RESIDENT_TARGET_ACTIONS`（`talk_to`/`argue_with`/`comfort`/`avoid` ——
	#      与 M2 `IntentExecutor` 用的是**同一份常量**，不另写清单 ⇒ 不会漂）。
	#    ⚠️ `move_to` 等**地点类**动作不在该清单里 ⇒ 不会误出气泡。
	#
	# 🔴 为什么放在**这里**（`_land_llm_intent`）而不只放 dialogue 路径：
	#   tick 路径若 LLM 选了 `talk_to`（居民对居民说话），**同样该出气泡** —— 同一件事别分两处写。
	#
	# 🔴 位置必须在 `submit_intent` **成功之后**：只有世界真的记下了，才配让画面出气泡
	#   （先 emit 后失败 = 画了一句不存在的话）。
	#
	# 🔴 event 结构与 `AgentSourceMock.speak_line()` **同构**（那是 M4 自测用的参考实现）：
	#   M4 侧只读 `content`（`ResidentView.gd:155`），其余键是 EventRecord 同构（便于日后对账）。
	#   `event_id` 直接用 `submit_intent` 的返回值 ⇒ 把"气泡"与"M2 的事件"钉在同一个 id 上。
	# 🔴🔴 2026-10-12（`W-C77` 改动 4 · **L1**）**第二次放宽**：
	#    · 旧判据 `ContractTypes.RESIDENT_TARGET_ACTIONS.has(action) and dialogue != ""` 还剩两个洞：
	#      ① **`move_to` + 台词**（例如「我还有事，先走了」）**被整条丢弃** —— 话说了，屏幕上没有；
	#      ② **T1 且无台词**（LLM 选 `wait` = 无视玩家）**什么都不发** ⇒ 玩家分不清
	#         「他无视我」和「程序坏了」（真机实测：连说 3 次「你好」，小林 3 次 `wait`，屏幕零变化）。
	#    · 新判据：**有台词就发**（任何动作 —— 说了话就该被听见）；
	#      **T1（玩家刚跟我说话）即使无台词也发**（`content` 留空 ⇒ M4 用 `action` 换旁白注解，
	#      见 `PresentationConfig.ACTION_NOTE_LABELS`）。
	#    ⚠️ 注解**不是台词**：`content` 仍是**空串**，M3 **不生成任何文案**、也不写进对话历史。
	#    ⚠️ 只对 **T1** 开"无台词也发"：T8/T9（居民↔居民）的无台词动作没有玩家视角的可见性需求，
	#       开了会往屏幕上灌无关旁白。
	var has_line := dialogue != ""
	var player_just_spoke := str(ctx.get("kind", "")) == "dialogue"   # T1 专用（见 `_pending` 三值）
	if has_line or player_just_spoke:
		agent_spoke.emit(_agent_id, {
			"event_id": event_id,
			"actor": _agent_id,
			"actor_name": _name,
			"content": dialogue,
			# 🔴 与 M2 `IntentExecutor._derive_event_type()` **同源**（同一份 `CONFLICT_ACTIONS`）：
			#    此前这里**硬编码** `"dialogue"` ⇒ `argue_with` 的气泡自称 dialogue、
			#    而事件流里记的是 `conflict` —— 两处口径打架（本单顺带对齐）。
			"event_type": "conflict" if ContractTypes.CONFLICT_ACTIONS.has(action) else "dialogue",
			# 🔴 M4 可据此区分样式（顶嘴 / 安抚 / 躲闪）—— 新增**可选**字段，
			#    M4 暂不消费（气泡配色属美术阶段，见 `W-C71`）。
			"action": action,
			"game_time": "",
		})
		# ---- 🔴 W-C69：T1（玩家对话）成功后，把这一轮**成对**记进对话历史 ----
		# 判据 `kind == "dialogue"` = **T1 专用**（`_pending` 三值：dialogue / addressed / overheard，
		#   见 `_handle_llm_route` 的注释）。T8/T9 **刻意不记** —— 见 `_player_dialogue` 的声明注释。
		# ⚠️ 放在 `submit_intent` **成功之后**（本行块已在 `event_id != ""` 之后）：
		#    世界没记下的话，不该进"我们聊过什么"的历史。
		if str(ctx.get("kind", "")) == "dialogue":
			_remember_player_turn(str(ctx.get("player_text", "")), dialogue, _cur_abs(view))
		# 🔴🔴 2026-10-10（`W-C74` 缺口 B）：**居民主动对玩家说的话**（T10/T5）也要进历史。
		##   为什么需要：`W-C69`/`W-C72` 只解决了"居民能**读到**玩家历史"，但**居民自己主动说的
		##     话从没被记下**（只有 T1 的成对往返才写）⇒ 玩家回话时（T1），居民**不记得自己刚
		##     说过「新来的吧」** ⇒ 又问一遍（真机实测：小林 tick12/14 主动招呼，tick24 又问）。
		##   判据 = **`target == player` 且 `kind != "dialogue"`**：
		##     · `kind == "dialogue"`（T1）⇒ 上面那个分支已处理（成对写），不能重复；
		##     · `kind == "addressed"`（T8）/`"overheard"`（T9）⇒ target 是**居民** ⇒ 天然排除
		##       （`target == player` 不成立）⇒ 不会串味（那两句是"跟邻居说的"）。
		##   ⚠️ 写的是**一条 `assistant`**（居民单方发言，没有配对的 `user`）—— 这会打破
		##      `W-C69` 原本"成对交替"的强约束 ⇒ 裁剪同步改成**按条**（见 `_trim_player_dialogue`）。
		##      安全性：`build_dialogue_pack` 的 history 契约只要求**末条是 user**，而发送时
		##      恒会 `append` 玩家当前那句 ⇒ 恒满足。
		elif target == ContractTypes.PLAYER_ID:
			_remember_my_utterance(dialogue, _cur_abs(view))

	# ---- ⑦ 🔴 thought 落记忆（契约 §5.1.3）----
	_save_thought_memory(thought, importance, view)


static var _llm_seq: int = 0

## LLM Intent 的 id（确定性，便于日志里追）
func _next_llm_intent_id() -> String:
	_llm_seq += 1
	return "llm_%s_%d" % [_agent_id, _llm_seq]


## 🔴 `thought` 落库（契约 `数据结构.md §5.1.3`）：
##   · `type = "observation"`（不是 reflection —— 那是 daily_summary 的 summary）
##   · **截断 60 字**
##   · **必须带 `[DayD HH:MM]` 时间前缀**
##   · `MemoryStream.append()` 要求 **10 个必填字段**（`MemoryStream.REQUIRED_FIELDS`），
##     缺一个直接返回 ""；**`id` 不用传**（`append()` 内部自生成）
func _save_thought_memory(thought: String, importance: int, view: Dictionary) -> void:
	var text := thought.strip_edges()
	if text == "":
		return
	if text.length() > 60:
		text = text.substr(0, 60)

	var day := _cur_day(view)
	var gsec := _cur_gsec(view)
	var tick := int((view.get("time", {}) as Dictionary).get("tick", 0))
	var prefixed := "[Day%d %02d:%02d] %s" % [day, int(gsec / 3600) % 24, int(gsec / 60) % 60, text]

	var entry := {
		# 🔴 **不传 `id`** —— 它由 `MemoryStream.append()` 内部无条件生成
		#    （`MemoryStream.gd:63`）。原先这里有个 `"id": ""` 的占位 hack，
		#    因为 `REQUIRED_FIELDS` 曾错误地含 `id`；M0 验收裁决 §四.2 已从必填表移除，故删。
		"agent_id": _agent_id,
		"tick": tick,
		"game_seconds": gsec,
		"day": day,
		"type": "observation",
		"content": prefixed,
		"importance": ContractTypes.clamp_importance(importance),
		"entities": [],
		"keywords": [],
		"created_at_reality_ts": Time.get_unix_time_from_system(),
	}
	var mid := _memories().append(entry)
	if mid == "":
		# append 拒绝（缺字段/类型非法）—— 不静默
		push_warning("ResidentAgent(%s): thought 落记忆被拒（字段不全？）" % _agent_id)


## 🔴 W-C17：把 LLM 的每日总结落成一条 `reflection` 记忆。
##
## 🔴 `type = "reflection"` 在 `ContractTypes.MEMORY_TYPES`（`Types.gd:137`）里**早已合法**，
##    但全库**从无写入方** —— 本函数是**第一个**（这也是"反思机制 v1"的落点，
##    见 `daily_summary.tmpl:14-16`）。
##
## 🔴 10 个必填字段见 `MemoryStream.REQUIRED_FIELDS`（`MemoryStream.gd:32`）；
##    **不传 `id`**（`append()` 内部无条件生成）。
##
## 与 `_save_thought_memory()` 的差异：
##   · `type` = `"reflection"`（不是 `"observation"`）
##   · **不截断 60 字** —— 每日总结允许一两句话；且**必须**由我们自己带 `[DayD]` 前缀
##     （content 里存的是"总结 + 心情"，不是原始 thought）。
##   · `game_seconds` / `day` / `tick` 取自**落库那一刻**的 view（而非发请求时）——
##     与 `_save_thought_memory` 同口径（都用落库时快照）。
func _save_reflection_memory(summary: String, mood: String, importance: int, view: Dictionary) -> void:
	var text := summary.strip_edges()
	if text == "":
		# 空总结没有意义（且会让今天的"故事"缺一块）—— 不静默，记警告。
		push_warning("ResidentAgent(%s): 每日总结为空，未落 reflection 记忆" % _agent_id)
		return
	var day := _cur_day(view)
	var gsec := _cur_gsec(view)
	var tick := int((view.get("time", {}) as Dictionary).get("tick", 0))
	var m := mood.strip_edges()
	var entry := {
		# 🔴 **不传 `id`** —— 由 `MemoryStream.append()` 内部生成
		"agent_id": _agent_id,
		"tick": tick,
		"game_seconds": gsec,
		"day": day,
		"type": "reflection",
		"content": "[Day%d] %s（心情：%s）" % [day, text, m],
		"importance": ContractTypes.clamp_importance(importance),
		"entities": [],
		"keywords": [],
		"created_at_reality_ts": Time.get_unix_time_from_system(),
	}
	var mid := _memories().append(entry)
	if mid == "":
		push_warning("ResidentAgent(%s): reflection 落记忆被拒（字段不全？）" % _agent_id)


# ============================================================
# 本地兜底（LLM 不可用 / 失败时）
# ============================================================

## 兜底：用 `wait` 原地等一小段。**不改世界、不产生冲突事件**。
##
## 🔴 契约 ILlm.gd:120：「M3 收到后必须走本地兜底动作，不得让玩家看到报错」。
##    本步只保证"有兜底、不崩、thinking 落 false"；
##    低电量模式 / 发呆 30 分钟等**策略细节留第 6 步**。
##
## 🔴🔴 W-C99：第 4 参 `player_just_spoke` —— **T1（玩家对话）路径**传 `true`：
##    兜底除发 `wait` 外，再 `agent_spoke.emit()` 一条**模板回话**（`FALLBACK_PLAYER_LINE`），
##    让玩家至少看到一句"他在理我"（而不是点了没反应）。⚠️ 只在 `submit_intent`
##    **成功后**发（世界没记下的话不配上屏，与 `_land_llm_intent` 同纪律）；
##    **不写** `_player_dialogue` 历史（模板不是模型产出，写进历史会污染 prompt）。
##    tick 路径调用传缺省 `false` ⇒ 行为逐字节不变（对照断言 `W99F-6` 锁着）。
func _fallback_local(view: Dictionary, tick: int, trigger: String, player_just_spoke: bool = false) -> void:
	var intent := {
		"intent_id": _next_llm_intent_id(),
		"agent_id": _agent_id,
		"type": "wait",
		"target": "",
		"payload": {"importance": 1, "activity": "发呆", "dialogue": "", "thought": ""},
		"trigger": trigger,
		"issued_at_tick": tick,
		"caused_by": "",
	}
	_last_intent = intent.duplicate(true)
	var event_id := _world.submit_intent(intent)
	if event_id == "":
		_local_fail_streak += 1
		if _blocked_since_abs < 0:
			_blocked_since_abs = _cur_abs(view)
	else:
		_local_fail_streak = 0
		_blocked_since_abs = -1
		if player_just_spoke:
			# 🔴 W-C99：结构 = `_land_llm_intent` 的 agent_spoke **同构 8 键**（M4 只读 content）。
			agent_spoke.emit(_agent_id, {
				"event_id": event_id,
				"actor": _agent_id,
				"actor_name": _name,
				"content": FALLBACK_PLAYER_LINE,
				"event_type": "dialogue",
				"action": "wait",
				"game_time": "",
			})


## 兜底（回调回来时，view 需重新取 —— 世界可能已经前进）
func _fallback_local_current(ctx: Dictionary, _why: String) -> void:
	var view := _world.get_agent_view(_agent_id)
	if view.is_empty():
		return
	_fallback_local_view(view, ctx, _why)


func _fallback_local_view(view: Dictionary, ctx: Dictionary, _why: String) -> void:
	_fallback_local(view, int(ctx.get("tick", _world.get_tick())), str(ctx.get("trigger", "")))


# ============================================================
# 依赖访问（懒建私有兜底）
# ============================================================

func _guard() -> DecisionCostGuard:
	if _cost_guard == null:
		_cost_guard = DecisionCostGuard.new()
	return _cost_guard


## 🔴 记忆流：本步**懒建**（每个 agent 一个私有实例）。
##    ⚠️ 已知边界：M2 的世界没有"记忆"存储（记忆属 M3 认知层），
##    所以现在没有跨 tick 的持久记忆 —— thought 会落进这个实例，
##    但 `AgentManager` 需要负责让实例活过 tick（见 AgentManager.gd）。
## 🔴 W-C83：跨天 —— 记忆巩固 + 灵魂回归基线。**零 LLM 成本**。
## 由 `AgentManager._on_tick_advanced` 在检测到 `day` 变化时调用（每天一次）。
func on_new_day(day: int) -> void:
	_last_consolidate = _memories().consolidate(day)
	_soul = SoulState.drift(_soul, _soul_baseline)


## 🔴 W-C83 验收钩子：当前灵魂状态（只读快照）。
func get_soul_for_test() -> Dictionary:
	return _soul.duplicate(true)


## 🔴 W-C83 验收钩子：灵魂基线（只读快照）。
func get_soul_baseline_for_test() -> Dictionary:
	return _soul_baseline.duplicate(true)


## 🔴 W-C83 验收钩子：最近一次跨天巩固的统计。
func get_last_consolidate_for_test() -> Dictionary:
	return _last_consolidate.duplicate(true)


func _memories() -> MemoryStream:
	if _memory == null:
		_memory = MemoryStream.new()
	return _memory


## 🔴 `W-C17`：读本 agent 的**全部 `reflection` 记忆**（供 M3 的 20 日「小镇故事」聚合）。
##
## 与 `get_memory_for_test()` 的区别：**这是生产接口**（那条名字带 `for_test`，只给验收用）。
## 🔴 只读（返回的是副本）—— 调用方不得据此改记忆。
func get_reflections() -> Array:
	var out: Array = []
	# 🔴🔴 W-C67 修正（真机实测抓到）：**必须用 `all()`，不能用 `retrieve()`**。
	#    原实现写 `retrieve(0, [], -1, -1.0)` 并注释「top_k=-1 ⇒ 不限条数」—— **那个注释是错的**：
	#    `MemoryStream.retrieve` 的判据是 `top_k if top_k > 0 else MEMORY_TOP_K`
	#    ⇒ 传 -1 = **走默认 8**（`ContractTypes.MEMORY_TOP_K`，且 `verify_agents_memory_checks.gd:211`
	#    有断言把"传 -1 取 8"钉死为**契约行为**）⇒ 记忆一多，reflection 就被挤出前 8。
	#    真机后果：`_reflection_count_for_day` 数不到 10 人 ⇒ 故事永远"没到齐"。
	for e in _memories().all():
		if str((e as Dictionary).get("type", "")) == "reflection":
			out.append((e as Dictionary).duplicate(true))
	return out


## 🔴 检索本 agent 的记忆（top-K）。
## query_keywords 用"当前位置 + 当前日程活动"的粗关键词 —— 契约 §11.1 的 relevance 项。
## 🔴 W-C84：`topic_texts` 非空时启用**话题召回**（"正在聊什么"也算检索词）。
##
## 改前：关键词只有自己的地点/活动 ⇒ 玩家问「还记得那筐萝卜吗」时，关键词里没有"萝卜"
##       ⇒ relevance 恒 0 ⇒ **永远想不起相关的事**（记忆全按"最近/最重要"排）。
##
## 为什么**两路检索再拼接**，而不是把话题词并进同一组关键词：
##   契约 §11.1 的 relevance 是 **Jaccard（|交|/|并|）** —— 关键词加得越多、分母越大，
##   原本能命中的记忆分数反而**被稀释**。⇒ 分开检索：话题命中**必进**（排前面），
##   其余名额用基础检索按"最近/最重要"补齐。检索公式本身**一个字没改**。
func _retrieve_memories(view: Dictionary, topic_texts: Array = []) -> Array:
	var ms := _memories()
	if ms.is_empty():
		return []
	var tick := int((view.get("time", {}) as Dictionary).get("tick", 0))
	var kw := _query_keywords(view)
	var base_hits := ms.retrieve(tick, kw)
	var topic_kw := _topic_keywords(ms, topic_texts)
	if topic_kw.is_empty():
		return base_hits
	# 🔴 W-C89（B1 验收发现）：话题命中必须**按相关性**取，不能用总分排 —— 否则旧事会被
	#   "最近但无关"的记忆挤出 top-K（W-C84 注释里的"必进"原来不成立）。
	var topic_hits := ms.retrieve_by_relevance(tick, topic_kw)
	# 拼接：话题命中在前，其余按基础检索顺序补到 top-K（同一条不重复）
	var out: Array = []
	var seen: Dictionary = {}
	for it in topic_hits + base_hits:
		var eid := str(((it as Dictionary).get("entry", {}) as Dictionary).get("id", ""))
		if eid == "" or seen.has(eid):
			continue
		seen[eid] = true
		out.append(it)
		if out.size() >= ContractTypes.MEMORY_TOP_K:
			break
	return out


## 🔴 W-C84：从"正在说的话"里挑出**记忆自己用过的关键词**（不引分词器）。
##
## 词表 = 记忆流里出现过的全部 `keywords`（谁记过什么，就能被什么召回）——
## 自 tuning、零维护：不需要维护一份停用词表，也不会因为"萝卜"是新词而召回不到。
## 只取长度 ≥ 2 的词（单字命中率太脏）。
func _topic_keywords(ms: MemoryStream, texts: Array) -> Array:
	if texts.is_empty():
		return []
	var vocab: Dictionary = {}
	for e in ms.all():
		for k in ((e as Dictionary).get("keywords", []) as Array):
			var ks := str(k)
			if ks.length() >= 2:
				vocab[ks] = true
	if vocab.is_empty():
		return []
	var out: Array = []
	for t in texts:
		var s := str(t)
		if s == "":
			continue
		for k in vocab.keys():
			if s.contains(str(k)) and not out.has(str(k)):
				out.append(str(k))
	return out


static func _query_keywords(view: Dictionary) -> Array:
	var out: Array = []
	var ss: Dictionary = view.get("self_state", {})
	# 地点 id 与名字都放进去（记忆里可能记的是哪个地点）
	for k in [str(ss.get("location", "")), str(ss.get("location_name", "")),
			str(ss.get("current_activity", ""))]:
		if k != "" and not out.has(k):
			out.append(k)
	return out


## T3（冲突）用高温，让反应更有戏剧性（`llm_config.json` temperature.high_tension）
##
## 🔴 用**契约常量**，不写死数字（第 5 步顺手修，M0 审批 §六-6）：
##    契约已有 `TEMPERATURE_NORMAL` / `TEMPERATURE_HIGH_TENSION`（`src/contract/Types.gd`），
##    且 M1 的 `LLMGateway.gd:137` 已经在用它们 —— **只有本处写死** ⇒ 属契约漂移
##    （与 `AgentManager.gd` 那 2 处方法名漂移同族）。
##    📌 返回值不变（0.4 / 0.8）⇒ 零行为变化。
## 🔴 W-C84：**灵魂 → 生成参数**（零 prompt token 成本）。
##
## 为什么用生成参数而不是改模板：`dialogue.tmpl` 已顶到 token 上限（A-17a 2153/2200），
## 再塞"话少就说短点"要削别的内容；而"话少的人答得短"用 `max_output_tokens` 表达更直接。
##   · 表达欲 → 回答长度上限：0.6×..1.4×（**基线 0.5 时恰好 1.0×，零行为变化**）
##   · 创造力 → 温度：±0.15（**基线时不变**）
func _soul_max_tokens(base: int) -> int:
	var e := float(_soul.get(SoulState.KEY_EXPRESSION, SoulState.BASE_VALUE))
	var mult := 0.6 + 0.8 * e
	return maxi(int(round(float(base) * mult)), 80)


func _soul_temperature(base: float) -> float:
	var c := float(_soul.get(SoulState.KEY_CREATIVITY, SoulState.BASE_VALUE))
	return clampf(base + (c - SoulState.BASE_VALUE) * 0.3, 0.1, 1.0)


static func _temperature_for(trigger: String) -> float:
	if trigger == "T3_conflict":
		return ContractTypes.TEMPERATURE_HIGH_TENSION
	return ContractTypes.TEMPERATURE_NORMAL


## target 是否真实存在。
## 🔴 按动作类型决定查哪个集合（契约 `数据结构.md §3.1.1` 表，逐条对应）：
##    move_to / work → 地点；talk_to/argue_with/comfort/avoid → 居民（**玩家 `player` 亦合法**）
##    eat/sleep → **地点**（或空）；observe → **地点或居民**（🔴 均**不含玩家**）；wait → 必须空。
##    🔴 2026-10-04（`W-C33`）：本条此前写「eat/sleep/observe/wait … 任一匹配即通过」——
##       **与契约表不符**，会让 `observe+player` / `eat+居民` 漏过本防线（实测前者被 M2 拒 25 次/20 日）。
##
## 🔴 第 5 步新增：**玩家（`ContractTypes.PLAYER_ID`）是合法的对话对象** ——
##    对居民类动作**单独放行这一个值**（`talk_to` / `argue_with` / `comfort` / `avoid`）。
##    ⚠️ **只放行这一个**，绝不放宽成"任意非空字符串"；也**只放行给居民类动作** ——
##       `observe` / `eat` / `sleep` **都不放行它**（契约 §3.1.1 · `W-C33`）。
##    ⚠️ 注：P1（2026-10-04）后玩家**已进** `residents_index`（`others` 里带 `is_player: true`）——
##       但 M2 的 `residents` 表**仍不含**他 ⇒ 两道防线的放行都要**单独处理**，别指望表里查得到。
##       🔴 本函数是「防 LLM 编 ID」的**第一道**防线（不是唯一 —— 2026-10-03 更正）：
##       M2 侧的 `IntentExecutor._check_target_semantics()`（`:176`）与存在层（`:67-77`）
##       **也会拒**非法 target。`ContractTypes.validate_intent()` 只做**结构**校验，
##       `GameState.submit_intent()` 自身不校验 —— 但它**委托 `_executor.execute()` 会校验**。
##       🔴 判据：「表层函数不校验」≠「这条链不校验」。
func _target_exists(target: String, action: String, view: Dictionary) -> bool:
	var place_ids := _id_set(view.get("places_index", []))
	var resident_ids := _id_set(view.get("residents_index", []))
	resident_ids[_agent_id] = true   # 自己也算存在的 id（observe 自己？允许）

	if action == "move_to" or action == "work":
		return place_ids.has(target)
	# 🔴 居民类动作（`RESIDENT_TARGET_ACTIONS` 是**唯一来源**，与 dialogue 路径的 target 覆盖共用）
	if ContractTypes.RESIDENT_TARGET_ACTIONS.has(action):
		return resident_ids.has(target) or target == ContractTypes.PLAYER_ID
	# 🔴 W-C33（2026-10-04）：以下按契约 §3.1.1 表**逐条分开**，不再"任一匹配即可"。
	#    旧写法 `place_ids has OR resident_ids has` 让 `observe+player` / `eat+居民` 都过了
	#    第一道防线 —— 前者实测被世界层拒 **25 次/20 日**（E-5）；后者是同一族的理论缺口。
	if action == "observe":
		# 契约 §3.1.1：observe 的 target = 空 / 地点 ID / **居民 ID**（🔴 **不含玩家**）。
		# ⚠️ `resident_ids` **含玩家条目**（`_id_set` 不传 `skip_players` —— 那是**故意**为
		#    `talk_to` 保留 `player` 的，见其注释）⇒ 这里必须**显式拒** `PLAYER_ID`。
		if target == ContractTypes.PLAYER_ID:
			return false
		return place_ids.has(target) or resident_ids.has(target)
	if action == "wait":
		# 契约 §3.1.1：wait 的 target 必须为空（外层调用点的 `if target != ""` 已拦，此处兜底）。
		return false
	# eat / sleep：契约 §3.1.1 = **地点 ID 或空**。世界层对"非 observe 的 OPTIONAL 动作"
	#    只认 `graph.has_place` ⇒ 本防线必须**同口径**，否则"过了 M3、被 M2 拒"= 白烧一次调用。
	return place_ids.has(target)


## 把 `[{id, name, ...}]` 形状的列表折成 `{id: true}`。
##
## 🔴 `skip_players`（2026-10-04 · P1）：`get_agent_view().others` / `residents_index` 自本日起
##    **含玩家条目**（带 `is_player: true`）。凡把这个列表当「**真实居民**白名单」用的调用方，
##    都必须传 `true` —— 否则玩家会被当成居民。
##    ⚠️ 而 `_target_exists()`（`move_to`/`talk_to` 等）**不传** ⇒ 保留 `player` 可作 target
##       （居民必须能对玩家说话）—— 两处语义不同，**不要合并**。
static func _id_set(items: Variant, skip_players: bool = false) -> Dictionary:
	var out: Dictionary = {}
	if not (items is Array):
		return out
	for it in (items as Array):
		if it is Dictionary:
			var e: Dictionary = it
			if skip_players and bool(e.get("is_player", false)):
				continue
			out[str(e.get("id", ""))] = true
	return out


## 🔴 E1（2026-10-03）：target 是否是**真实居民**（关系演化记录的唯一合法对象）。
##
## 契约 `数据结构.md §5.1.4` 硬规则 2：「只在 `target` 是真实居民时有意义 ——
##   空 / 地点 / `player` ⇒ 一律按 0」。
##
## 🔴 **为什么不复用 `_target_exists()`**（M0 指派书已警告，我逐字读后确认）：
##    `_target_exists()` 对居民类动作是
##        `resident_ids.has(target) or target == ContractTypes.PLAYER_ID`
##    —— 它**故意放行 `player`**（T1 玩家对话路径需要）。**语义不同，不能借用** ——
##    借用的后果：`target = "player"` 也会被当成"真实居民"⇒ 给玩家记关系 ⇒ 违反契约硬规则 2。
##
## 判据（**唯一**）：target 非空 **且** 出现在 `view.residents_index` 里（**跳过玩家条目**）。
##    ⇒ 自动排除：空串、地点 id（在 `places_index` 不在 `residents_index`）、
##       **`player`**、以及**自己**（`residents_index` 不含自己，见 GameState.gd:487-488）。
##
## 🔴 **2026-10-04（P1）：本判据曾经"靠 `player` 不在 residents 表"来排除玩家 —— 那个前提已被推翻。**
##    M2 按契约把玩家放进 `others`（= `residents_index`，带 `is_player: true`）
##    ⇒ 若仍直接取 id 集合，`target == "player"` 会被当成**真实居民** ⇒ **给玩家记关系**
##    （违反 `数据结构.md §5.1.4` 硬规则 2）。⇒ **显式用 `is_player` 跳过**（那正是该标记的用途）。
##    ⚠️ 这一处是「**往共享视图里新增内容**」的连带事故：`others` 加玩家 ⇒ 砸了一个
##       把 `others` 当**白名单**用的判据（本项目铁律：新增共享视图内容要 grep「谁当全集用」）。
static func _is_real_resident_target(target: String, view: Dictionary) -> bool:
	if target == "":
		return false
	return _id_set(view.get("residents_index", []), true).has(target)


# ============================================================
# 层次1 落地 + 调用方状态维护
# ============================================================

func _handle_local(local_decision: Dictionary, view: Dictionary, tick: int) -> void:
	var intent := local_decision.duplicate(true)
	intent["issued_at_tick"] = tick
	_last_intent = intent.duplicate(true)

	# 🔴 不直接改世界：只提交，由 M2 校验 + 落地
	var event_id := _world.submit_intent(intent)

	# 调用方状态：本地失败计数（T4 的 requires_local_failure 依据）
	if event_id == "":
		_local_fail_streak += 1
		if _blocked_since_abs < 0:
			_blocked_since_abs = _cur_abs(view)
	else:
		_local_fail_streak = 0
		_blocked_since_abs = -1


## 记一次触发（第 3 步引入：仅记账）
##
## 🔴 2026-10-10（`W-C73` 第②层）：加可选参 `target` —— T5 的冷却**改按对象分别记**
##    （`last_trigger_abs_by_target[rule_id][target_id]`）。`target == ""` 时**不写**
##    该结构（只有 T5 有此需求；别的规则传空串即可）。
##    ⚠️ 旧的 per-agent `last_trigger_abs[rule_id]` **照旧写**（作兜底，见
##       `TriggerJudge._last_trigger_abs_for()`）—— 删了它老 `prev_state` 就没得回退。
func _note_trigger(rule_id: String, view: Dictionary, target: String = "") -> void:
	if rule_id == "":
		return
	var day := _cur_day(view)
	var cur_abs := _cur_abs(view)

	var counts: Dictionary = _prev_state.get("trigger_counts", {})
	counts[rule_id] = int(counts.get(rule_id, 0)) + 1

	_prev_state["trigger_counts"] = counts

	var lasts: Dictionary = _prev_state.get("last_trigger_abs", {})
	lasts[rule_id] = cur_abs
	_prev_state["last_trigger_abs"] = lasts

	# 🔴 2026-10-10（`W-C73`）：**对同一对象**的独立冷却（目前只有 T5 用）。
	if target != "":
		_write_last_abs_by_target(rule_id, target, cur_abs)
		# 🔴🔴 2026-10-10（`W-C74` 缺口 A）：**T10 与 T5 无互斥** —— 两条独立规则，
		#    同一居民可在相邻 tick 连发两次招呼（真机实测：tick12 T10 + tick14 T5，差 2 游戏分钟）。
		#    ⇒ 修法：`T10`（主动靠近玩家）命中 ⇒ **同时消耗「T5 对玩家」的冷却**
		#      （语义：两者都是"对玩家开口"）。
		#    🔴 必须**同步**写在这里：`_note_trigger` 在**评估命中时**调用（不依赖异步回调）。
		#      若只靠 `player_acquainted` 传播，会受 LLM 回调时序影响 ⇒ 挡不住相邻 tick。
		if rule_id == "T10_approach_player" and target == ContractTypes.PLAYER_ID:
			_write_last_abs_by_target("T5_valuable_encounter", ContractTypes.PLAYER_ID, cur_abs)
		# 🔴🔴 2026-10-11（`W-C75` 步骤③）：**`T1`（玩家主动说话）与 `T10`（我主动搭话）也无互斥**。
		##   真机实测：玩家 15:10 说「你好」并得到回应 ⇒ **15:13（2 分钟后）`T10` 又主动开口**
		##     「刚才没问完…」⇒ 对玩家就是"重复"。
		##   修法：玩家刚跟我说过话 ⇒ **写「T10 对玩家」的冷却**（`T10` 的 `cooldown_game_sec`
		##     已由 M5 从 0 改为 3600）⇒ 1 游戏小时内我不再主动找他。
		##   ⚠️ 与 `W-C74` 的 `T10⇒T5` 是同一族（"两条规则无互斥"），只是这次是 `T1⇒T10`。
		if rule_id == "T1_player_dialogue" and target == ContractTypes.PLAYER_ID:
			_write_last_abs_by_target("T10_approach_player", ContractTypes.PLAYER_ID, cur_abs)

	# T6 被处理过 → 标记当日已总结（否则会每 tick 重复命中）
	if rule_id == "T6_daily_summary":
		_prev_state["summarized_day"] = day


## 🔴 2026-10-10（`W-C73`/`W-C74`）：写一条「对某对象的最近触发时刻」
##   （per-target 冷却的最小写入口，`_note_trigger` 与 T10⇒T5 的联动都走它）。
func _write_last_abs_by_target(rule_id: String, target: String, cur_abs: int) -> void:
	var by_target: Dictionary = _prev_state.get("last_trigger_abs_by_target", {})
	var per_rule: Dictionary = by_target.get(rule_id, {})
	per_rule[target] = cur_abs
	by_target[rule_id] = per_rule
	_prev_state["last_trigger_abs_by_target"] = by_target


## tick 末推进 prev_state（下一 tick 的"上一状态"就是这一 tick 的现状）
func _advance_prev_state(view: Dictionary, resident: Dictionary) -> void:
	var day := _cur_day(view)
	# 跨日 → 清当日配额计数（TriggerJudge.day_rolled_over 是纯查询）
	if TriggerJudge.day_rolled_over(_prev_state, day):
		_prev_state["trigger_counts"] = {}
		if _local_fail_streak != 0:
			_local_fail_streak = 0

	_prev_state["schedule_index"] = int((resident.get("schedule", {}) as Dictionary).get("current_index", -1))
	_prev_state["day"] = day
	_prev_state["blocked_since_abs"] = _blocked_since_abs
	_prev_state["local_fail_streak"] = _local_fail_streak
	# 🔴🔴 2026-10-10（`W-C73` 第③层 · `W-C74` 收窄口径）：**玩家是否真的跟我说过话**。
	##   由 `TriggerJudge.judge_t5` 读 —— 说过话 ⇒ 玩家不再是陌生人 ⇒ T5 不再招呼他。
	##   🔴🔴 `W-C74` 改口径：从「`_player_dialogue` 非空」改成「**存在 `role == "user"` 的条目**」。
	##     为什么必须改：`W-C74` 起 `_player_dialogue` 还会装**居民主动说的话**（一条 `assistant`，
	##     缺口 B）⇒ 若仍用"非空"，则"居民单方招呼过你、你根本没理他"也会被当成"聊过"
	##     ⇒ T5 对玩家**永久关闭**（过头）。⇒ 判据精确到"**玩家**说过话"。
	##     ⚠️ 于是职责正交：**"短时间内不重复招呼"** = 冷却（缺口 A）；**"聊过后不再招呼"** = 本标志。
	_prev_state["player_acquainted"] = _has_player_turn()


## 🔴 `W-C74`：历史里**有没有玩家（`role=user`）说过的话** —— `player_acquainted` 的唯一判据。
func _has_player_turn() -> bool:
	for h in _player_dialogue:
		if h is Dictionary and str((h as Dictionary).get("role", "")) == "user":
			return true
	return false


static func _fresh_prev_state() -> Dictionary:
	return {
		"schedule_index": -1,
		"day": 0,
		"summarized_day": 0,
		"trigger_counts": {},
		"last_trigger_abs": {},
		# 🔴 2026-10-10（`W-C73`）：per-target 冷却（T5）+ 玩家是否已聊过
		"last_trigger_abs_by_target": {},
		"player_acquainted": false,
		"blocked_since_abs": -1,
		"local_fail_streak": 0,
	}


static func _cur_day(view: Dictionary) -> int:
	return int((view.get("time", {}) as Dictionary).get("day", 1))


static func _cur_gsec(view: Dictionary) -> int:
	return int((view.get("time", {}) as Dictionary).get("game_seconds", 0))


static func _cur_abs(view: Dictionary) -> int:
	return TriggerJudge.abs_seconds(_cur_day(view), _cur_gsec(view))


# ============================================================
# IAgent · 对话入口
# ============================================================

## 收到别的居民的对话。对应触发规则 **T8_addressed**（2026-10-03 M0 新增契约）。
##
## 🔴 **实现路径已裁决（2026-10-03 M0，见 `docs/契约/接口定义.md` §8.4）**：
##    本方法**不会被生产路径直接调用** —— 走的是「`AgentManager` 订 `event_committed`
##    → `push_event()` 喂给**听众** → 下一 tick `TriggerJudge.judge_t8` 命中」那条链
##    （与 T1 同一条 `caused_by` 管道）。
##
## 🔴 **当前仍是空实现**（本步只做契约定形 + 签名对齐，功能实现派 M3）：
##    ① 若改走"直接调用"路线，就在这里 `push_event()` 造一条 dialogue 事件喂进自己的感知流，
##       并保证 `caused_by = source_event_id`；
##    ② 无论哪条路线，**都必须有轮次上限**（否则 A 回 B → B 再回 A 自激）——
##       四层上限见 `接口定义.md` §8.4。
##
## `source_event_id` —— 说话者那条对话的 `EventRecord.event_id`（空串 = 上游没给 ⇒ 按链根处理）。
func receive_dialogue(from_agent_id: String, text: String, source_event_id: String = "") -> void:
	if from_agent_id == "" or text == "":
		return
	pass


## 收到玩家的对话（**T1 链根**）。
##
## 🔴 契约（`IAgent.gd:64`）：内部**必走 LLM**，不得查表返回固定回应。
##    居民的回应必须基于其自身人设（含底线条款）自由生成 —— 这是"完全自由"的落地。
##
## 🔴 第 5 步：真正的发起在 `_handle_dialogue_route()`。
##    本方法只做入口校验，**保持"无 LLM 时零调用、零 emit"**（第 3/4 步的零成本基线靠它）。
func receive_player_dialogue(player_text: String, source_event_id: String = "") -> void:
	if player_text == "":
		return
	# 🔴 W-C83：被搭话 ⇒ 表达欲与"往心里去"各涨一点（每天向基线回归，不会累积成话痨）
	_soul = SoulState.nudge(_soul, SoulState.KEY_EXPRESSION, 0.04)
	_soul = SoulState.nudge(_soul, SoulState.KEY_IMPRESSION, 0.02)
	_handle_dialogue_route(player_text, source_event_id)


## 玩家对「我」说话 → 走 LLM 生成回应（第 5 步）。
##
## 🔴 **必须立即返回** —— 内部不得 `await`（异步经 `ILlm` 回调，见契约 ILlm）。
##
## 四种去向：
##   ① LLM 关着 / 未注入 → **不回应**（⚠️ **不是**查表回应 —— 契约禁止固定回应）
##   ② 在飞对话请求已满 → 丢弃 + 告警（`MAX_DIALOGUE_IN_FLIGHT`，策略选择）
##   ③ 成本闸门拦住     → 本地兜底（`wait`）
##   否则：组 dialogue pack → `request` → 登记 pending → `thinking = true`
##
## 🔴 与 `_handle_llm_route()` 的分工：本函数是**事件驱动**（玩家随时可能说话），
##    那条是 **tick 驱动**。两者**只在"发起"处分叉** ——
##    下游（`_on_llm_completed` / `_on_llm_failed` / `_land_llm_intent` / `_fallback_local`）**完全共用**。
##
## 🔴 `source_event_id`（2026-10-03 M0 · caused_by 生产路径）：玩家那句话在 M2 落成的
##    `EventRecord.event_id`。本居民**因听到这句话而生的回应**，其 `caused_by` 必须指向它 ——
##    否则 L2 级联反应链在"玩家 → 居民"这一跳就断了（`docs/契约/日志schema.md` §3.1）。
##    空串 = 上游没给（例如直接调 `receive_player_dialogue()` 的旧调用方）⇒ 按链根处理，与旧行为一致。
func _handle_dialogue_route(player_text: String, source_event_id: String = "") -> void:
	# ---- ① LLM 未就绪：零调用、零 emit（**绝不编台词** —— 那就是"查表返回固定回应"）----
	if not llm_enabled or _llm == null:
		_last_llm_failure = "dialogue_no_llm"
		return

	# ---- ② 在飞对话请求上限（M0 审批 §七-D2 批准 = 3）----
	if _dialogue_in_flight() >= MAX_DIALOGUE_IN_FLIGHT:
		_last_llm_failure = "dialogue_dropped"
		push_warning("ResidentAgent(%s): 对话请求在飞已达上限 %d，本句丢弃（策略选择，非故障）"
				% [_agent_id, MAX_DIALOGUE_IN_FLIGHT])
		return

	var view := _world.get_agent_view(_agent_id)
	if view.is_empty():
		_last_llm_failure = "dialogue_view_empty"
		return
	var resident := _resident_of(view)
	if resident.is_empty():
		_last_llm_failure = "dialogue_resident_empty"
		return

	# ---- ③ 成本闸门（与 tick 路径**同一把闸门、同一判据**；T1 不受 M5 规则配额，但受这把）----
	var guard := _guard()
	var day := _cur_day(view)
	if not guard.allow(day):
		_last_llm_failure = "budget"
		push_warning("ResidentAgent(%s): 本游戏日已达成本上限（%d 次），玩家对话走本地兜底"
				% [_agent_id, guard.calls_total()])
		# 🔴 W-C99：T1 ⇒ 兜底带模板回话（玩家至少看到一句"他在理我"）
		_fallback_local(view, _world.get_tick(), "T1_player", true)
		return

	# ---- 组装 dialogue pack（模板 dialogue.tmpl；变量比 decision 多 partner_name/partner_line）----
	# 🔴 W-C84：把玩家这句话本身当检索话题（"主动想起"）
	var memories := _retrieve_memories(view, [player_text])
	# 🔴 称谓走 `ContractTypes.PLAYER_DISPLAY_NAME`（**唯一来源**；2026-10-04 起不再有第二份定义）
	# 🔴 W-C69：把「之前几轮」带进 history（甲方案 = 本 agent 的内存缓冲 `_player_dialogue`）。
	#    第 6~9 参是 `build_dialogue_pack` 的既有可选参（temperature / is_overheard /
	#    overheard_target_name / max_output_tokens）—— **必须写全**，才能把 `prior_history`
	#    送到第 10 位（GDScript **不支持**跳过中间的位置参数，也不支持关键字参数）。
	var pack := PromptBuilder.build_dialogue_pack(
			view, resident, memories, ContractTypes.PLAYER_DISPLAY_NAME, player_text,
			_soul_temperature(_temperature_for("T1_player")), false, "",
			_soul_max_tokens(400), _player_dialogue,
			SoulState.describe(_soul))  # 🔴 W-C83：灵魂状态行（第 11 位）
	# 🔴 W-C69 验收钩子：T1 的 pack 此前**没有观测点**（`_last_pack_for_test` 只在
	#    `_handle_llm_route` 的 decision 路径设过）⇒ 断言够不到「历史真的进了 prompt」。
	#    与 `:469` 同一变量、同一语义（"最近一次发出去的 pack"），只读、不改生产行为。
	_last_pack_for_test = pack.duplicate(true)

	# 🔴 发之前先自检 pack（省一次注定失败的往返）
	var pc := ContractTypes.validate_prompt_pack(pack)
	if not pc["ok"]:
		# 🔴 这是 M3 自己的 bug，不静默降级
		_last_llm_failure = "invalid_prompt"
		push_error("ResidentAgent(%s): dialogue PromptPack 不合法 —— %s"
				% [_agent_id, str(pc["error"])])
		# 🔴 W-C99：T1 ⇒ 兜底带模板回话
		_fallback_local(view, _world.get_tick(), "T1_player", true)
		return

	var tick := _world.get_tick()
	var meta := {
		"agent_id": _agent_id,
		"call_type": "dialogue",   # 🔴 与 "decision" 区分（日志统计 / 验收断言用）
		# 🔴 W-C61 丙 / W-C63 §2.2（2026-10-07）：**显式**声明"本次是玩家发起的对话"。
		#    这是配额豁免的**唯一**判据（M1 侧 `LLMGateway.request()` 读它 ⇒ 传
		#    `EconomyGuard` 的第 4 参 `consume_quota = false`）。
		#    ⚠️⚠️ **不能用 `call_type == "dialogue"` 反推** —— T8（居民⇄居民被搭话）/
		#       T9（旁听）**也标 "dialogue"**（见本文件 `:413`），按字面判 = 把玩家专属
		#       额度白送给 NPC 自己 ⇒ 配额形同虚设（M3 核查报告已否证）。
		#    🔴 本字段**只在此处**（T1 专用入口 `_handle_dialogue_route`）出现；
		#       `_handle_llm_route` 那处**故意不设**（缺省 false ⇒ 仍扣配额）。
		"player_initiated": true,
		# 🔴🔴 W-C70（2026-10-12）：**补 `trigger`** —— `W-C40` 让 `LLMGateway.job` 读
		##   `meta["trigger"]` 落盘到 `llm_calls.jsonl`，但**本处 meta 此前不含该键**
		##   ⇒ **T1（玩家对话）的调用在日志里 `trigger` 恒为空串** ⇒ 查日志时看不出
		##   "这条是玩家对话触发的"（与 tick 路径的调用混在一起）。
		##   ⚠️ 值必须与 `_pending` 的那份**一致**（`"T1_player"` = 契约值，见
		##      `TriggerJudge.RULE_TO_TRIGGER` / `Types.gd` 的 `TRIGGERS`）——
		##      同一概念两份写法 = 漂移源。
		"trigger": "T1_player",
		# 🔴 世界时间只能由 M3 传给 M1（L1 无权反查 L3）
		"tick": tick,
		"day": day,
	}
	var rid := _llm.request(pack, DecisionSchema.agent_decision(), meta)

	# 🔴 rid <= 0 = **不会有 request_failed 回调**的四种情形 ⇒ 必须就地兜底（等不到回调）
	if rid <= 0:
		_last_llm_failure = "rejected_before_send"
		# 🔴 W-C99：T1 ⇒ 兜底带模板回话
		_fallback_local(view, tick, "T1_player", true)
		return

	_pending[rid] = {
		"tick": tick,
		# 🔴 契约值："T1_player"（TriggerJudge.RULE_TO_TRIGGER 映射 + Types.gd 的 TRIGGERS）
		"trigger": "T1_player",
		"rule": "T1_player_dialogue",
		# 🔴 `kind` 是落地时的**分叉依据**：dialogue 路径要把 target 强制覆盖成玩家
		"kind": "dialogue",
		# 🔴 W-C69：把玩家原话一并带下去 —— 落地成功时 `_land_llm_intent` 要用它
		#    **成对**写入对话历史（user=玩家这句 / assistant=居民回的这句）。
		#    为什么不在**发请求前**就写 user：那样若本次调用失败走兜底，历史里会留下
		#    **两条连续 user**（末条 user 的契约约束仍满足，但交替被破坏、且"我回过什么"缺失）
		#    ⇒ 改成**只在成功落地时成对追加**，交替天然成立。
		"player_text": player_text,
		"estimated_cost": DecisionCostGuard.COST_PER_CALL_CNY,
		# 🔴 2026-10-03（M0 · caused_by 生产路径）：T1 链的 `caused_by` = 玩家那条事件的 id。
		#    与 tick 路径同口径（`_caused_by_of(decision)`）—— 落地时由 `_land_llm_intent()` 统一取用。
		"caused_by": source_event_id,
	}
	# 🔴 与 `_handle_llm_route` **同序**：记账 → 扣额 → thinking。
	#    记账在 tick 外调也安全 —— `_advance_prev_state()` 只在**跨日**清 `trigger_counts`。
	# 🔴 `W-C75` 步骤③：**传 `PLAYER_ID`** —— `_note_trigger` 靠它判断"这是玩家跟我说话"
	#    ⇒ 联动写「T10 对玩家」的冷却（否则玩家刚说完，2 分钟后 T10 又来搭话）。
	_note_trigger("T1_player_dialogue", view, ContractTypes.PLAYER_ID)
	guard.note_call(day, _agent_id)
	_set_thinking(true)


## 在飞的**对话**请求数（`ctx.kind == "dialogue"`）。
##
## 🔴 为什么要单独数（而不是用 `_pending.size()`）：
##    `_pending` 里同时可能有 tick 决策请求 —— 若混在一起数，
##    一个居民"正在做决策"就会把玩家的对话挤掉。
func _dialogue_in_flight() -> int:
	var n := 0
	for rid in _pending.keys():
		var ctx: Variant = _pending[rid]
		if ctx is Dictionary and str((ctx as Dictionary).get("kind", "")) == "dialogue":
			n += 1
	return n


# ============================================================
# IAgent · get_ui_state
# ============================================================

func get_ui_state() -> Dictionary:
	# 🔴 第 4 步新增 `llm` 子树（方案 §3.1-E：观测要暴露成本闸门与在飞状态）。
	#    ⚠️ 只暴露**观测值**，不含任何"控制开关" —— HUD 拿它显示，不拿它改行为。
	var guard := _guard()
	return {
		"agent_id": _agent_id,
		"name": _name,
		"thinking": _thinking,
		"last_intent": _last_intent.duplicate(true),
		"local_rules_enabled": local_rules_enabled,
		"llm": {
			"enabled": llm_enabled,
			"attached": _llm != null,
			"pending": _pending.size(),
			"cost_guard": guard.snapshot(),
			"calls_of_agent": guard.calls_of(_agent_id),
			"last_failure": _last_llm_failure,
			"last_landing_error": _last_landing_error,
			"last_route": str(_last_decision.get("route", "")),
		},
	}


# ============================================================
# thinking 信号（去重发送）
# ============================================================

## 🔴 只在状态真的变化时 emit（契约 §1.3：失败路径也必须发 false；
##    第 4 步所有 return 前都调它，保证不残留 true）。
func _set_thinking(value: bool) -> void:
	if value == _thinking:
		return
	_thinking = value
	agent_thinking.emit(_agent_id, _thinking)


func is_thinking() -> bool:
	return _thinking


# ============================================================
# 观测辅助（非 IAgent 契约方法，供验收/调试/外部喂事件用）
# ============================================================

## 外部把本 tick 感知到的事件喂进来（tick 末自动清空）。
##
## 🔴 **生产路径**（2026-10-03 更新 · caused_by 第 2 步）：
##    · **T1（玩家对话）走显式调用**：`IWorld.player_input_received` → `AgentManager._on_player_input_received()`
##      → `receive_player_dialogue()`（详见那个槽的注释）。
##    · **T8（被搭话）走本方法**：`IWorld.event_committed` → `AgentManager._on_event_committed()`
##      → `push_event(ev)`（**听众自己**）。⇒ 下一 tick `TriggerJudge.judge_t8` 命中，
##      `context.event_id` 带出说话者那条事件的 id ⇒ `Intent.caused_by`（契约 §3.1）。
##      🔴 这是"居民对居民"这条链的**接线点**，接线方案见 `docs/契约/接口定义.md` §8.4。
##    · **T3（社交冲突）仍未接线** —— 后续议题。
##    ⇒ `_events_this_tick` 因此在**生产路径上不再恒空**。
##
## 🔴 为什么保留（本方法此前是纯验收钩子，现在成了生产入口）：
##    ① 它是"事件驱动"这个扩展点的唯一入口；
##    ② `_events_this_tick` 是 `DecisionRouter.route_decision()` 的**既有入参**
##       （调用处见 `on_tick`；签名见 `DecisionRouter.route_decision`）；
##    ③ T3 接线时会复用它。
##
## 📌 定位：**生产入口（T8）+ 验收/调试钩子**（与 `set_prev_state_for_test()` 同类的那部分仍保留）。
## 🔴🔴 W-C88（B6：「583 段对话 0 段提种地」的根因）：
##   此前 `push_event()` **只**把事件塞进 `_events_this_tick`，而它在 `on_tick` 末尾
##   **每 tick 清空一次** ⇒ 目击到的农事/送礼**只在下一次决策里出现一瞬**，之后查无此事。
##   ⇒ "居民记住了"这句话**从来没成立过**（P7 切片①只做到了"感知一瞬"）。
##   本方法按事件类型把它落成 `observation` 记忆（importance 按类型给，之后由日切巩固接管）。
const EVENT_MEMORY_IMPORTANCE := {
	"farm": 5,      # 农事（玩家收获 / 帮忙 / 偷菜）
	"gift": 6,      # 收礼：往心里去
	"conflict": 6,  # 冲突
	"story": 4,     # 20 日小镇故事
	"population": 7,  # 🔴 W-C92：有人搬来/搬走/死了 —— 全镇都该记得（比收礼更重）
}
## 去重：同一条事件可能被多条路径投递 ⇒ 只记第一次（不然一次收获能写 3 条一样的话）。
## 🔴 W-C89（B3 验收发现）：满 cap 时**淘汰最老**，不能 `clear()` —— 清空丢的是"去重史"，
##    热窗口内的同一条事件会被重复写成多条 observation。
var _remembered_event_ids: Dictionary = {}
var _remembered_event_order: Array = []
const REMEMBERED_EVENT_ID_CAP := 64


func _remember_event(ev: Dictionary) -> void:
	var et := str(ev.get("event_type", ""))
	if not EVENT_MEMORY_IMPORTANCE.has(et):
		return   # 对话有自己的记忆路径；action/spontaneous 是噪音，不记
	var content := str(ev.get("content", "")).strip_edges()
	if content == "":
		return
	var eid := str(ev.get("event_id", ""))
	if eid != "":
		if _remembered_event_ids.has(eid):
			return
		_remembered_event_ids[eid] = true
		_remembered_event_order.append(eid)
		while _remembered_event_order.size() > REMEMBERED_EVENT_ID_CAP:
			var oldest := str(_remembered_event_order.pop_front())
			_remembered_event_ids.erase(oldest)
	# 关键词只取**已知专名**（地点名/人名）：这样"话题召回"能靠它命中
	var kw: Array = []
	for k in [str(ev.get("target_name", "")), str(ev.get("actor_name", ""))]:
		if k != "" and not kw.has(k):
			kw.append(k)
	if _world == null:
		# 🔴 W-C89（B3 验收发现）：空世界时静默写 tick=0 的记忆 = 垃圾（recency≈0 永不召回，
		#    第二天就被日切忘掉，而且**没有任何日志**）。宁可明说。
		push_warning("ResidentAgent(%s): 未注入世界，跳过事件记忆「%s」" % [_agent_id, content])
		return
	var tick := _world.get_tick()
	var gsec := _world.get_game_seconds()
	var day := _world.get_day()
	var entry := {
		"agent_id": _agent_id, "tick": tick, "game_seconds": gsec, "day": day,
		"type": "observation", "content": content,
		"importance": int(EVENT_MEMORY_IMPORTANCE[et]),
		"entities": [], "keywords": kw,
		"created_at_reality_ts": int(Time.get_unix_time_from_system()),
	}
	_memories().append(entry)


func push_event(ev: Dictionary) -> void:
	if not ev.is_empty():
		# 🔴 W-C83：**感知到的事会改"此刻的他"**（不是改关系，改的是说话的状态）。
		#    只认两类有明确语义的事件；其余不动（不猜）。
		var et := str(ev.get("event_type", ""))
		if et == "gift" and str(ev.get("target", "")) == _agent_id:
			_soul = SoulState.nudge(_soul, SoulState.KEY_IMPRESSION, 0.10)
			_soul = SoulState.nudge(_soul, SoulState.KEY_EXPRESSION, 0.03)
		elif et == "conflict":
			_soul = SoulState.nudge(_soul, SoulState.KEY_EXPRESSION, 0.06)
			_soul = SoulState.nudge(_soul, SoulState.KEY_IMPRESSION, 0.05)
		_events_this_tick.append(ev.duplicate(true))
		_remember_event(ev)   # 🔴 W-C88：落成记忆（否则下个 tick 就查无此事）


## 🔴 2026-10-03（M0）：`_events_this_tick` 的**只读快照**。
##
## 为什么需要它：T8 的端到端断言（B-7a/b/c/d）要验"事件**真的喂到了**目标 agent"，
## 而 `_events_this_tick` 是私有成员（`_` 前缀 + 无读取端 —— M0 实查确认
## `grep -rn "_events_this_tick" tests/` 此前**零命中**）。
## 没有本方法，验收只能去订 `agent_spoke`（那是 M3 自己拼的**气泡事件**，字段不同）
## —— 正是 `godot-verify-assertions` §11.2b「同名同构的另一个对象」那个坑。
##
## 📌 定位：**验收 / 调试只读入口**（与 `get_prev_state()` / `get_last_decision()` 同类），
##    **不参与生产逻辑**（返回的是深拷贝，调用方改不到内部状态）。
func get_events_for_test() -> Array:
	return _events_this_tick.duplicate(true)


func get_prev_state() -> Dictionary:
	return _prev_state.duplicate(true)


## 🔴 W-C13 验收钩子：最近一次**发出去的** PromptPack（只读快照）。
##    ⚠️ 2026-10-09（`W-C69`）：此前**只有** decision 路（`_handle_llm_route`）设它；
##       T1 的 dialogue 路补齐写入点后，这里拿到的是「最近一次**任一**路径」的 pack。
func get_last_pack_for_test() -> Dictionary:
	return _last_pack_for_test.duplicate(true)


## 🔴 `W-C69` 验收钩子：与玩家的对话历史（只读快照，**内存缓冲**，不落盘）。
func get_player_dialogue_for_test() -> Array:
	return _player_dialogue.duplicate(true)


## 🔴 `W-C69`：把一轮「玩家说的 + 我回的」追加进 `_player_dialogue`，并滚动裁剪。
##
## 两条设计约束（改之前先读）：
##   ① **两边都非空才记**：任一侧为空 ⇒ 丢弃本轮（空轮次只会污染 prompt）。
##   ② 🔴🔴 **W-C74 改**：裁剪从「**成对**删」改成「**按条**删」（`_trim_player_dialogue`）。
##     原因：缓冲现在**同时承载双方发言** —— 除本函数的成对往返，还有 `_remember_my_utterance`
##     追加的**单条** `assistant`（居民主动对玩家说的话）⇒ "长度恒偶数 / 恒以 user 开头"
##     这两个旧不变量**不再成立、也不再必要**。真正的硬约束只有一条（发送侧保证）：
##     `build_dialogue_pack` 的 history **末条必须是 user** —— 发送时恒会 `append` 玩家当前句 ⇒ 恒满足。
func _remember_player_turn(player_text: String, my_reply: String, at_abs: int = -1) -> void:
	if player_text == "" or my_reply == "":
		return
	_player_dialogue.append(_hist_entry("user", player_text, at_abs))
	_player_dialogue.append(_hist_entry("assistant", my_reply, at_abs))
	_trim_player_dialogue()


## 🔴🔴 `W-C74`（缺口 B）：记一条**居民自己主动对玩家说的话**（T10/T5）。
##   与 `_remember_player_turn` 的区别：这是**单方发言**，没有配对的 `user`。
##   ⇒ 下次玩家开口时，`build_dialogue_pack` 的 history 里就带上"我：新来的？"⇒ 居民不再自问自答。
func _remember_my_utterance(text: String, at_abs: int = -1) -> void:
	var t := text.strip_edges()
	if t == "":
		return
	_player_dialogue.append(_hist_entry("assistant", t, at_abs))
	_trim_player_dialogue()


## 🔴🔴 W-C75 步骤②：历史条目的**唯一构造点**（`role` / `content` / **`at_abs`**）。
##
## 🔴 **为什么要带 `at_abs`**（用户给的判据）：LLM 需要知道"那话是多久以前说的"，
##   才能用对措辞（「今早你…」 vs 「上次你…」）—— 见 `PromptBuilder.render_player_history`。
## ⚠️ `at_abs < 0`（不知道时刻）⇒ **不写该键**（向后兼容：老调用方 / 单测手工构造的条目
##   渲染出来与 `W-C72` 时**逐字相同**）。
static func _hist_entry(role: String, content: String, at_abs: int) -> Dictionary:
	var e := {"role": role, "content": content}
	if at_abs >= 0:
		e["at_abs"] = at_abs
	return e


## 🔴 `W-C73`/`W-C74`：滚动裁剪（**按条**）—— 缓冲超上限时从最旧的开始丢。
##   ⚠️ 单点实现（两处写入方都调它）：裁剪只此一处，避免两套口径漂移。
func _trim_player_dialogue() -> void:
	while _player_dialogue.size() > PLAYER_HISTORY_MAX_MESSAGES:
		_player_dialogue.pop_front()


func get_last_decision() -> Dictionary:
	return _last_decision.duplicate(true)


func get_last_intent() -> Dictionary:
	return _last_intent.duplicate(true)


func get_router() -> DecisionRouter:
	return _router


func get_local_fail_streak() -> int:
	return _local_fail_streak


func get_blocked_since_abs() -> int:
	return _blocked_since_abs


## 🔴 仅供验收/调试：直接注入 `prev_state`（跳过"上一 tick 自然推进"）。
##    **不得**在产品路径调用 —— 它绕过 `_advance_prev_state()` 的一致性维护。
func set_prev_state_for_test(ps: Dictionary) -> void:
	_prev_state = ps.duplicate(true)


## 🔴 仅供验收/调试：拿到内部记忆流（验 thought 是否落库）。
func get_memory_for_test() -> MemoryStream:
	return _memory


## 🔴 仅供验收/调试：注入 resident 快照（见 `_resident_of()`）。
##    传 `null` 恢复"走 IWorld.get_resident"。
func set_resident_override_for_test(res: Variant) -> void:
	_resident_override_for_test = res if (res is Dictionary) else null
