## 契约 · 通用类型与校验工具
##
## 契约版本：v1.0（冻结于 2026-10-01）
##
## 🔴 除主对话外，任何对话不得修改本文件。
## 需要变更 → 走 docs/模块划分与并行开发.md §7 的申请流程。
##
## 配套文档：
##   docs/契约/接口定义.md
##   docs/契约/数据结构.md
##   docs/契约/日志schema.md
##
## 职责：
##   · 定义跨模块共用的常量（动作白名单、枚举、阈值）
##   · 提供 id 生成、时间换算、结构校验等纯函数
##   · 不持有任何状态，全部为 static
##
## 注意：本文件不依赖任何其他模块，可被 M1~M6 任意引用。
class_name ContractTypes
extends RefCounted

# ============================================================
# 版本
# ============================================================

## 契约版本。任何破坏性变更必须递增，并通知全部并行对话。
const CONTRACT_VERSION := "1.0"


# ============================================================
# 常量：动作白名单
# ============================================================

## Intent.type 白名单（硬约束）。
## 白名单外的动作一律被 M2 拒绝 —— 防止 LLM 输出引擎无法执行的动作导致状态机崩溃。
const ACTION_WHITELIST := [
	"move_to",      # 移动到 target 地点
	"talk_to",      # 对 target 居民说话（payload.dialogue 必填）
	"wait",         # 原地等待 payload.duration_sec
	"eat",          # 进食（自动找最近食物点）
	"sleep",        # 睡觉（自动回家）
	"work",         # 去工作地点
	"argue_with",   # 争吵（冲突类，供 T3 判断）
	"comfort",      # 安慰 target
	"avoid",        # 避开 target
	"observe",      # 观察周围或观察某人（不改变位置）
	                # 🔴 target 可空 / 可地点 / **可居民** —— 见 docs/契约/数据结构.md §3.1.1
	"follow",       # 🔴 W-C77e（L2-b）跟在 target（玩家/居民）身边：落 `state.intention`，
	                #    由 M3 层次1 的 follow_player 规则持续跟随（地点级）；何时停由模型自己决定（Q3）
]

## 🔴 W-C77e（L2-b）：这些动作**不打断**跟随（`state.intention` 保留）。
##    反之，白名单里**其余**动作（move_to 去别处 / work / eat / sleep / wait / avoid）
##    一旦由 **LLM 决策**（trigger != "local_rule"）产出 ⇒ 视为**隐式放弃**跟随（M2 侧清字段）。
##    🔴 本地规则（trigger == "local_rule"）**永不**清除 —— 身体的需求（能量/睡觉）不是"意愿"，
##       需求过去后跟随要继续（Q3：「太累了歇脚」歇完还得接着跟，除非模型自己改主意）。
const INTENTION_KEEPING_ACTIONS := ["talk_to", "argue_with", "comfort", "observe", "follow"]

## 🔴 W-C77e（L2-b）：`state.intention.kind` 的唯一合法值（第一批只做"跟着玩家"）。
const FOLLOW_KIND := "follow"

## ============================================================
## 🔴 W-C78（P5）：地格对象表 / 季节
## ============================================================

## 地格对象类型（`GameState._tiles` 的 `kind` 字段）。
const TILE_KIND_SOIL := "soil"   # 锄过、未种
const TILE_KIND_CROP := "crop"   # 种了作物

## 季节口径：**28 天/季**（星露谷同款），由 `season_of_day(day)` 派生，**不落库**。
const SEASON_DAYS := 28
const SEASONS := ["spring", "summer", "fall", "winter"]


## 地格键（"x,y"）—— **唯一**的拼接处（别在别处手拼字符串）。
static func tile_key(x: int, y: int) -> String:
	return "%d,%d" % [x, y]


## 第 N 天属于哪个季节（1-based day）。
static func season_of_day(day: int) -> String:
	var d: int = maxi(day - 1, 0)
	return str(SEASONS[(d / SEASON_DAYS) % SEASONS.size()])


## 🔴 W-C77f③：跟随**超时**（游戏分钟）—— 跟超过这个时长，居民"想起自己的日子"，
## 自己走向日程地点（LocalRules 产 move_to ⇒ M2 清跟随意图）。⇒ 跟随**不能无限压制日程**。
const FOLLOW_TIMEOUT_GAME_MIN := 240

## 🔴 对"人"的动作（target 允许居民或玩家）。**收编自 M3/M2 的两份手抄清单**（2026-10-15）——
##    之前 `ResidentAgent.gd` 与 `IntentExecutor.gd` **各抄一份**，注释还声称"同一份常量"
##    ⇒ 正是本项目「两份手抄的判据必然漂」的活案例 ⇒ 收进契约层，单一来源。
##    🔴 `follow` 入列：target 允许玩家（"跟着我"）或居民（自发想跟某邻居）。
const RESIDENT_TARGET_ACTIONS := ["talk_to", "argue_with", "comfort", "avoid", "follow"]

## 需要 target 字段非空的动作
const ACTIONS_REQUIRING_TARGET := [
	"move_to", "talk_to", "work", "argue_with", "comfort", "avoid",
]

## 对话类型动作（dialogue 必填）
const ACTIONS_REQUIRING_DIALOGUE := ["talk_to"]

## 冲突类动作（用于 T3 触发判定）
const CONFLICT_ACTIONS := ["argue_with", "avoid"]


## 🔴 玩家在本项目里的**合法 target id**（2026-10-03 补 · M0 裁决）。
##
## 背景（缺口是怎么发现的）：T1 玩家对话要求居民「回一句话」并**落成 `talk_to` Intent**
## （`docs/提示词/M3-Agent认知层.md:375`），但 `talk_to` 的 target 契约上必须是
## **居民 ID**（`数据结构.md §4.1`），而**玩家不在** M2 内部的 `residents` 表里
## （🔴 **2026-10-04 更正**：`residents_index` —— 即 `get_agent_view().others` —— **已含**玩家，
##  带 `is_player: true`；**不含**他的是 M2 内部那张 `residents` 表。原文写"玩家不在
##  `residents_index` 里"**已被推翻**）
## ⇒ **"居民对玩家说话"在契约上原本无法表达** ⇒ 补此常量。
##
## 用法：仅 `talk_to` / `argue_with` / `comfort` / `avoid` 的 `target` 可为它。
##       其 `EventRecord.actor` 侧已有对应约定：M2 落成玩家输入事件时用 `actor = "player"`
##       （`GameState.gd:651`）—— 本常量让**收话方**也用同一个 id。
##
## 🔴 不得放宽为「任意非空字符串」：放行面要**处处**只开这一个值。
##    「防 LLM 编 ID」有 **3 道**独立防线，加 `PLAYER_ID` 时必须**逐道**检查（2026-10-03 补正）：
##      ① M3 `ResidentAgent._target_exists()`      —— 居民类动作查 `residents_index`
##      ② M2 `IntentExecutor._check_target_semantics()` —— 语义层，**放行** player
##      ③ M2 `IntentExecutor.execute()` 存在层        —— `_reject("未知居民: %s")`
##    ⚠️ **别写行号**（2026-10-04）：原文的 `:159-163` / `:68-75` 早已漂掉 ⇒ 一律**指函数名**。
##    ⚠️ ① 不等于 ②③：`ContractTypes.validate_intent()` 只做**结构**校验（它自述不下探），
##       `GameState.submit_intent()` 自身也**不**校验，但**它委托的 `_executor.execute()`
##       会校验** ⇒ 只修 ① 会让 Intent 被 M2 静默拒绝（实测：M3 第 5 步 5 条验收红）。
##    🔴 教训：「表层函数不校验」≠「这条链不校验」—— 判据是**沿调用链走到真正拒绝的那一行**。
const PLAYER_ID := "player"


## 🔴 玩家的**显示名**（=`PLAYER_ID` 的人类可读对应物，2026-10-03 补 · M0 裁决）。
##
## 为什么放在**契约**而不是某个模块：`EventRecord.actor_name`（日志schema.md:71）
## 规定"发起者显示名"，而**玩家事件也会写它** —— 消费方横跨 M2（写事件）与 M3（prompt 称谓）
## ⇒ 放模块里必然引出**跨层引用**，而架构是**单向向下**（`架构说明.md:34`）
##   ⇒ M2（L3）**不得**引用 M3（L2）的常量。
##
## 🔴 **2026-10-04：值改为「新来的邻居」（不再是「玩家」）** —— 依据用户裁定：
##    「**npc 不把玩家定义为玩家是好事**，我的任务目标有沉浸带入感」。
##    ⇒ **在居民的世界里，玩家是一个人**（"新来的邻居"），**不是"游戏玩家"**。
##    ⚠️ **世界外不受限**：玩家自己的 HUD / 对话面板写"玩家"没问题。
##    🔴 改这里 ⇒ prompt 里不再出现"玩家"这个游戏概念 ⇒ **不再破第四面墙**。
## ✅ **同批已清理那两处镜像**（原注释记的"值相同纯属巧合"）：`PromptBuilder` 那份**删除**、
##    改为引用本常量；`GameState` / `IntentExecutor` 本来就读契约，只更新过期注释。
const PLAYER_DISPLAY_NAME := "新来的邻居"


# ============================================================
# 常量：关系变化量范围（2026-10-03 新增 · 关系演化出口）
# ============================================================

## 🔴 LLM 输出的 `affinity_delta` 合法范围（本次互动对 target 好感的变化量）。
## 语义见 `docs/契约/数据结构.md §5.1.4`。
## 超出范围**不拒绝**，夹到边界（与 importance 同策略 —— 越界是模型的小错，不该让整次决策作废）。
const AFFINITY_DELTA_MIN := -20
const AFFINITY_DELTA_MAX := 20

## 🔴 LLM 输出的 `familiarity_delta` 合法范围（熟悉度变化量，**只增不减**）。
## 下界 0 ⇒ 负数一律夹到 0（"见一面反而更不熟"没有意义）。
const FAMILIARITY_DELTA_MIN := 0
const FAMILIARITY_DELTA_MAX := 10


## 把 affinity_delta 夹到合法范围。
static func clamp_affinity_delta(v: int) -> int:
	return clampi(v, AFFINITY_DELTA_MIN, AFFINITY_DELTA_MAX)


## 把 familiarity_delta 夹到合法范围（**负数夹到 0**）。
static func clamp_familiarity_delta(v: int) -> int:
	return clampi(v, FAMILIARITY_DELTA_MIN, FAMILIARITY_DELTA_MAX)


# ============================================================
# 常量：枚举
# ============================================================

## 记忆类型
const MEMORY_TYPES := ["observation", "dialogue", "action", "reflection"]

## 事件类型（EventRecord.event_type）
##
## 🔴 `"story"` —— 2026-10-09（`W-C17`）新增：第 20 日的「小镇故事」聚合文本，
##    由 M3 **作为事件**提交（`actor = "system"`），复用 `EventBus.event_committed`
##    （M4 订阅）⇒ 故事自动进 `simulation.jsonl`（M6 可观测）。**一次性**（本进程只发一次）。
##    它**只过 `validate_event_record` 的白名单**，不参与 L1/L2 自发判定
##    （`EmergenceDetector.L1_EVENT_TYPES` 是独立常量，不含 `story`）。
## 🔴 `"farm"` —— 2026-10-27（P7 切片①）新增：**玩家的农事**（收获）落成的公共事件。
##    `actor = "player"`、`target = 地点 id`（当前 = `farm_plot`）、`content` 是给居民看的一句话。
##    **只过白名单**；不进 L1/L2 自发判定（`EmergenceDetector.L1_EVENT_TYPES` 不含它）。
## 🔴 `"gift"` —— 2026-10-27（P7 切片②）：**玩家送礼**（`actor=player`、`target=居民 id`）。
##    🔴 **不携带 affinity 数值**：契约规定亲密度由 LLM 按人设判断（`RelationshipIndex` 不造数）；
##    这里只落"发生过送礼"这个事实 ⇒ 目标居民记住它，之后对话里 LLM 自己决定怎么反应。
## 🔴 W-C92（P8-S2）：新增 **`population`** —— 人口变动（到来 / 离开 / 死亡）。
##    与 `farm`/`gift` 同族：**必须**在 `AgentManager._on_event_committed` 开分派口，
##    否则被"只处理对话"守卫静默丢弃（本项目已踩 5 次）。
const EVENT_TYPES := ["dialogue", "action", "conflict", "spontaneous", "seed", "system", "story", "farm", "gift", "population"]

## 触发规则（EventRecord.trigger）
##
## 🔴 `T8_addressed` —— 2026-10-03（M0 · caused_by 第 2 步）：居民 B **因听到居民 A 对他说话**
##    而生的回应。它**不是链根** —— `caused_by` 必须指向 A 那次对话的 `event_id`
##    （`docs/契约/日志schema.md` §3.1 填法表第 2 行）。详见 `IWorld.gd` 的 `event_committed`。
##
## ⚠️ **T8 不属于"自发"（口径乙，M0 2026-10-03 裁决）**：
##    日志schema §4.1 的链根分类表**不含 T8** ⇒ 它落 `_ => ROOT_SYSTEM` = **不算 L1**。
##    T8 触发的事件 `caused_by` 非空 ⇒ **不会**成为任何链的链根 ⇒ `classify_root_cause`
##    在正常链上根本不会看到 `T8_addressed`。**这是设计意图，不是漏配** ——
##    L1 的口径是"居民**主动**发起事情"，而"别人跟我说话我回一句"是被动的。
const TRIGGERS := [
	"T1_player", "T2_schedule", "T3_conflict", "T4_blocked",
	"T5_encounter", "T6_summary", "T7_seed", "T8_addressed",
	"T9_overheard", "T10_approach_player",
	"local_rule", "",
]

## LLM 调用类型（PromptPack.call_type）
##
## 🔴 `"newcomer"` —— 2026-10-31（`W-C94` / P8-S3b）新增的第 4 类：
##    **新人只生成一次**（`newcomer.tmpl` + `DecisionSchema.newcomer()`），
##    产出写进 `user://newcomer_cache.json`，以后从缓存复用（不再花 token）。
##    ⚠️ 本类型**没有对应的居民 agent**（meta.agent_id = `"system"`）——
##    它生成的是"还没搬来的人"，M6 按 call_type 分组统计时要能单独看见。
const CALL_TYPES := ["decision", "dialogue", "daily_summary", "newcomer"]

## 模型服务商
const PROVIDERS := ["deepseek", "doubao", "qwen", "mock"]

## 种子类别
## 🔴 2026-10-05 `W-C13`/P2-A：加第 5 类 `conflict`（人际冲突）—— 见 `docs/契约/CHANGELOG.md`。
##    ⚠️ 加类别是**契约扩充**：`.has()` 型消费方（`SeedSystem`）自动接受；
##    但**查表型**消费方（`PromptBuilder.SEED_CATEGORY_PREFIX`、`PresentationConfig.HUD_SEED_CATEGORY_LABELS`）
##    会**静默落兜底/空串** ⇒ 加类别时必须同时 grep 这两类。
const SEED_CATEGORIES := ["weather", "object", "person", "event", "conflict"]

## 地点标签
const PLACE_TAGS := ["public", "food", "social", "work", "private"]

## LLM 失败原因（request_failed 信号的 reason，也是调用日志里的 reason 字段）
##
## 🔴 分两组，区别很重要：
##   前一组 = 请求**已经发出去过**，问题在模型或网络那侧
##   后一组 = 请求**压根没发出去**，问题在我们自己的配置/配额这侧
##   曾经把它们混为一谈（全记成 schema_mismatch），排查时会误判方向 ——
##   实测就出过"缺 API Key"被记成"模型返回的 JSON 不合 schema"。
const FAIL_REASONS := [
	# —— 已发出：模型 / 网络层 ——
	"timeout",           # 请求超时
	"http_error",        # HTTP 状态异常，或响应外层结构坏了
	"invalid_json",      # 模型返回的内容不是合法 JSON
	"schema_mismatch",   # JSON 合法，但字段/类型/枚举不符 schema

	# —— 未发出：本地门禁层 ——
	"quota",                # 该居民小时令牌桶耗尽
	"budget",               # 当日成本越过硬上限
	"provider_unavailable", # 缺 API Key，或 base_url / model 没配
	"invalid_prompt",       # PromptPack 结构不合法 / 组装失败 / provider preflight 不过
]


# ============================================================
# 常量：阈值与默认值
# ============================================================

## tick 粒度允许范围（游戏内秒）。见 MANUAL.md 附录 C.1.1
const TICK_GRANULARITY_MIN := 10
const TICK_GRANULARITY_MAX := 300
const TICK_GRANULARITY_DEFAULT := 60

## 一个游戏日的秒数
const SECONDS_PER_GAME_DAY := 86400

## trim_priority 语义：
##   0 = 永不截断（persona）
##   数字越大越先被裁
const TRIM_NEVER := 0
const TRIM_LOWEST := 3

## 记忆检索参数
const MEMORY_TOP_K := 8
const MEMORY_W_RECENCY := 1.0
const MEMORY_W_IMPORTANCE := 1.0
const MEMORY_W_RELEVANCE := 0.6
const MEMORY_DECAY := 0.995

## ============================================================
## 🔴 W-C83（2026-10-27）：记忆**巩固**参数（日切调用，零 LLM 成本）
##   检索公式**不动**（§11.1 逐字实现）；巩固只改 `importance` 这个既有字段的**演化规则**。
## ============================================================

## 每天衰减几点重要性（重要记忆到 `PROTECT_FLOOR` 为止）。
const MEMORY_CONSOLIDATE_DECAY_PER_DAY := 1
## 达到这个重要性即视为「核心记忆」—— 衰减到 `PROTECT_FLOOR` 就不再掉，永不被遗忘。
const MEMORY_CONSOLIDATE_PROTECT := 8
const MEMORY_CONSOLIDATE_PROTECT_FLOOR := 6
## 重要性归零后，再熬过这么多天才真正忘掉（留出"想起来还能救"的窗口）。
const MEMORY_FORGET_AFTER_DAYS := 3
## 硬上限（防无界增长拖慢检索）；超出时优先丢"最不重要 + 最老"的，
## 🔴 核心记忆（≥ PROTECT）**永不丢**。
const MEMORY_MAX_ENTRIES := 240

## LLM 温度策略
const TEMPERATURE_NORMAL := 0.4
const TEMPERATURE_HIGH_TENSION := 0.8

## 默认输出上限
const MAX_OUTPUT_TOKENS_DEFAULT := 400

## 单居民每小时 LLM 调用上限（令牌桶）
const QUOTA_PER_HOUR_PER_AGENT := 5

## HTTP 并发上限（16GB 内存机器，保守取值）
const MAX_CONCURRENT_REQUESTS := 3

## 请求超时（秒）
const REQUEST_TIMEOUT_SEC := 10

## 连续失败多少次转"低电量模式"
const FAIL_STREAK_TO_LOW_POWER := 3

## 默认 wait 时长（游戏内秒）—— 对应"发呆 30 分钟"
const DEFAULT_WAIT_SEC := 1800

## 涌现验收阈值（对应 config/decision_rules.json 的 emergence 段）
const L1_MIN_DISTINCT_DAYS := 3
const L2_MIN_EVENTS := 3
const L2_MIN_ACTORS := 3
const L2_MAX_SPAN_GAME_SECONDS := 14400   # 240 游戏分钟
const VERIFY_WINDOW_DAYS := 20


# ============================================================
# id 生成
# ============================================================

## 事件 id，格式 evt_0001
static func make_event_id(n: int) -> String:
	return "evt_%04d" % n


## 意图 id，格式 int_0001
static func make_intent_id(n: int) -> String:
	return "int_%04d" % n


## 记忆 id，格式 m_0001
static func make_memory_id(n: int) -> String:
	return "m_%04d" % n


## 居民 id，格式 res_01
static func make_agent_id(n: int) -> String:
	return "res_%02d" % n


# ============================================================
# 时间换算
# ============================================================
# 🔴 现实时间 ↔ 游戏时间的换算只在本节与 WorldClock 中实现。
#    其他模块一律只认 tick 计数与 game_seconds，不得自行换算。


## 把游戏内秒数格式化为 "HH:MM"
static func game_seconds_to_time_string(game_seconds: int) -> String:
	var s := _wrap_seconds(game_seconds)
	return "%02d:%02d" % [s / 3600, (s % 3600) / 60]


## 一个游戏日需要多少 tick（由粒度决定）
## 默认 60 → 1440 tick
static func ticks_per_game_day(tick_granularity_sec: int) -> int:
	var g := clamp_tick_granularity(tick_granularity_sec)
	# 向上取整，保证最后不足一个粒度的余量也被推进
	return int(ceil(float(SECONDS_PER_GAME_DAY) / float(g)))


## 把 tick 计数换算为"当日秒数"
static func tick_to_game_seconds(tick: int, tick_granularity_sec: int) -> int:
	var g := clamp_tick_granularity(tick_granularity_sec)
	return _wrap_seconds(tick * g)


## 把"当日秒数"换算为当日内第几个 tick
static func game_seconds_to_tick_index(game_seconds: int, tick_granularity_sec: int) -> int:
	var g := clamp_tick_granularity(tick_granularity_sec)
	return _wrap_seconds(game_seconds) / g


## 把 tick 粒度夹到合法区间
static func clamp_tick_granularity(v: int) -> int:
	return clampi(v, TICK_GRANULARITY_MIN, TICK_GRANULARITY_MAX)


static func _wrap_seconds(s: int) -> int:
	var r := s % SECONDS_PER_GAME_DAY
	if r < 0:
		r += SECONDS_PER_GAME_DAY
	return r


# ============================================================
# 校验
# ============================================================

## 动作是否在白名单内
static func is_valid_action(action: String) -> bool:
	return ACTION_WHITELIST.has(action)


## 校验 Intent 结构。
## 返回 {"ok": bool, "error": String}
## 注意：本函数只做**结构校验**，不校验 agent_id / target 是否真实存在
##       （那需要 WorldState 的上下文，由 M2 在 submit_intent 内完成）。
static func validate_intent(intent: Dictionary) -> Dictionary:
	# 🔴 trigger 于 2026-10-01 加入必填（契约 §3）。
	#    它必须由 M3 填 —— T1~T7 里只有 T7_seed / local_rule 是 M2 能推的，
	#    其余 6 项（玩家对话 / 日程切换 / 冲突 / 阻塞 / 偶遇 / 日总结）只有 M3 知道。
	#    M2 收到后原样透传到 EventRecord.trigger（见 IntentExecutor._build_event）。
	var required := ["intent_id", "agent_id", "type", "target", "payload",
			"trigger", "issued_at_tick", "caused_by"]
	for key in required:
		if not intent.has(key):
			return _err("缺少字段: %s" % key)

	if str(intent["type"]) == "":
		return _err("type 不得为空")

	if not is_valid_action(str(intent["type"])):
		return _err("type 不在白名单: %s" % str(intent["type"]))

	if str(intent["target"]) == "" and ACTIONS_REQUIRING_TARGET.has(str(intent["type"])):
		return _err("动作 %s 需要 target" % str(intent["type"]))

	var payload: Dictionary = intent["payload"]
	if not (payload is Dictionary):
		return _err("payload 必须是 Dictionary")

	if ACTIONS_REQUIRING_DIALOGUE.has(str(intent["type"])):
		if str(payload.get("dialogue", "")) == "":
			return _err("动作 talk_to 的 payload.dialogue 不得为空")

	# ---- 🔴 关系变化量（2026-10-03 新增，可选键）----
	# 契约 `数据结构.md §5.1.4`：两个键**可选，缺省 0**；只校验"存在时必须是数字"。
	# 🔴 **越界不拒绝** —— 夹取交给 M2（与 importance 同策略：模型的小错不该作废整次决策）。
	for dk in ["affinity_delta", "familiarity_delta"]:
		if payload.has(dk):
			var dv: Variant = payload[dk]
			if not (dv is int or dv is float):
				return _err("payload.%s 必须是数字" % dk)

	return {"ok": true, "error": ""}


## 把 importance 夹到 0..10
static func clamp_importance(v: int) -> int:
	return clampi(v, 0, 10)


## 校验 trim_priority 是否合法
static func is_valid_trim_priority(p: int) -> bool:
	return p >= TRIM_NEVER and p <= TRIM_LOWEST


## 校验 PromptPack 结构。
## 🔴 校验项之一：必须存在至少一个 trim_priority == 0 的块（人设锚定）。
static func validate_prompt_pack(pack: Dictionary) -> Dictionary:
	if not pack.has("blocks"):
		return _err("缺少 blocks")

	var blocks: Array = pack["blocks"]
	if blocks.is_empty():
		return _err("blocks 不得为空")

	var has_anchor := false
	for b in blocks:
		if not (b is Dictionary):
			return _err("blocks 元素必须是 Dictionary")
		if not b.has("label") or not b.has("text") or not b.has("trim_priority"):
			return _err("block 缺少 label / text / trim_priority")
		if not is_valid_trim_priority(int(b["trim_priority"])):
			return _err("trim_priority 越界: %d" % int(b["trim_priority"]))
		if int(b["trim_priority"]) == TRIM_NEVER:
			has_anchor = true

	if not has_anchor:
		# 这条是防人设漂移的第一道墙：人设块必须永不截断
		return _err("必须存在至少一个 trim_priority == 0 的块（人设锚定）")

	return {"ok": true, "error": ""}


## 校验 EventRecord 是否含全部必填字段（只查存在性，不查类型）
## 注意：extra 之外的所有字段都必须存在，缺失会导致 M6 分析脚本崩溃。
static func validate_event_record(event: Dictionary) -> Dictionary:
	var required := [
		"event_id", "tick", "day", "game_seconds", "game_time",
		"actor", "actor_name",
		"event_type", "trigger", "caused_by",
		"target", "target_name",
		"content", "relation_delta",
		"llm_tokens", "latency_ms", "extra",
		# 🔴 2026-10-09（W-C40）：`action` —— 「哪个动作产生的这条事件」。
		#    起因：`EventRecord` 不含 `action` ⇒ `argue_with` 与 `avoid` 在事件流里
		#    **不可区分**（两者 `event_type` 都是 `"conflict"`，见 `_derive_event_type`）
		#    ⇒ 这正是「动作不可观测」那个坑的根源。
		#    取值 = `ACTION_WHITELIST` 里的动作名；**非动作类事件**（seed / story / system）
		#    ⇒ `""`（不是必填非空，只是必须存在）。
		"action",
		# 🔴 2026-10-09（W-C40 · `W-C41` 同窗口）：`actor_location` ——
		#    **actor 在事件发生那一刻的所在地点 id**。
		#    起因：`TriggerJudge.judge_t3`（同地点社交冲突）拿 `my_location` 与
		#    `_actor_locations()` 两处**取快照的时机不一致**：前者是 on_tick 开头的 view 快照、
		#    后者是**实时**读 GameState ⇒ 因 `AgentManager` 逐个调 on_tick，actor 排前面时
		#    **已被日程送走** ⇒ 真机上「同地点」几乎永不成立（W-C41）。
		#    ⇒ 修法（丙方案）：把 actor 的位置**在事件落成的那一刻写进事件**
		#    ⇒ 判定时直接读事件字段，两边同源同时刻，不再有错位。
		#    非动作类事件（seed / story）⇒ `""`。
		"actor_location",
	]
	for key in required:
		if not event.has(key):
			return _err("EventRecord 缺少字段: %s" % key)

	if not EVENT_TYPES.has(str(event["event_type"])):
		return _err("event_type 非法: %s" % str(event["event_type"]))

	if not TRIGGERS.has(str(event["trigger"])):
		return _err("trigger 非法: %s" % str(event["trigger"]))

	return {"ok": true, "error": ""}


# ============================================================
# 空值构造（保证字段齐全，避免下游判空）
# ============================================================

## 构造一个字段齐全的空 EventRecord，供各模块填值使用。
##
## 🔴 这是「骨架」不是「合法记录」：字段齐全但值为空，
##    因此 validate_event_record() 会**拒绝**它（event_type 为空串，不在枚举内）。
##    这是刻意的 —— 防止有人忘了填值就把脏数据写进日志。
##    正确顺序：empty_event_record() 拿骨架 → 逐字段填值 → validate → 提交。
static func empty_event_record() -> Dictionary:
	return {
		"event_id": "",
		"tick": 0,
		"day": 0,
		"game_seconds": 0,
		"game_time": "",
		"actor": "",
		"actor_name": "",
		"event_type": "",
		"trigger": "",
		"caused_by": "",
		"target": "",
		"target_name": "",
		"content": "",
		"relation_delta": {},
		"llm_tokens": {"in": 0, "out": 0},
		"latency_ms": 0,
		"extra": {},
		# 🔴 2026-10-09（W-C40）：「哪个动作产生的事件」。
		#    非动作类事件（seed / story / system）填 `""`。
		"action": "",
		# 🔴 2026-10-09（W-C40 / W-C41）：「actor 在事件发生那一刻的地点 id」。
		#    非动作类事件填 `""`。见 `validate_event_record()` 里的完整说明。
		"actor_location": "",
	}


## 构造一个空的 LLM 结果（失败时使用）
static func empty_llm_result(request_id: int, error: String) -> Dictionary:
	return {
		"ok": false,
		"data": {},
		"error": error,
		"tokens": {"in": 0, "out": 0},
		"latency_ms": 0,
		"attempts": 0,
		"request_id": request_id,
		"provider": "",
	}


static func _err(msg: String) -> Dictionary:
	return {"ok": false, "error": msg}
