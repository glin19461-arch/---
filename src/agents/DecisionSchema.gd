## M3 · LLM 输出 schema（agent_decision）
##
## 🔴 归属模块：M3（Agent 认知层 · L2）
##
## 职责：给 `ILlm.request(pack, schema, meta)` 提供**纯 Dictionary** 的 schema 描述。
##
## 🔴 为什么是纯 Dictionary、不放 `src/contract/`：
##    schema 是「喂给 M1 的数据」，不是契约类型。M1 只把它透传给 provider 做校验，
##    provider 不解释它的业务含义（`ILlm.gd` 硬约束 1）。放进 contract 会造成
##    "契约层认识 agent_decision"的假象 —— 那是 M3 的业务语义。
##
## 结构依据：`docs/契约/数据结构.md §5.1`（schema 描述）+ §5.1.2（条件必填语义）
##
## 🔴 `required` 恒为全 5 字段 —— 这不是"漏了条件必填"：
##    契约 §5.1.2 明确定型为「**字段常在 + 空值合法性由 action 决定**」。
##    JSON schema 的 required 是静态列表，表达不了"依赖另一字段的值"，
##    所以类型检查保持简单，语义校验交给 `ContractTypes.validate_intent()`。
##    ⇒ 校验器必须先读 `action`，再决定 target / dialogue 是否可为空。
##
## 与 `tests/PromptFixture.decision_schema()` **同构**（那是测试夹具，这是产品代码）。
class_name DecisionSchema
extends RefCounted


## agent_decision —— 居民决策/对话共用的输出结构。
##
## 返回：
##   {
##     "name": "agent_decision",
##     "required": [...5 字段...],
##     "types": {...},
##     "enums": {"action": ACTION_WHITELIST},
##     "ranges": {"importance": [0, 10]},
##     "example": {...},
##   }
##
## 🔴 `enums.action` 直接引用 `ContractTypes.ACTION_WHITELIST` —— 不手抄一份。
##    手抄必然漂（本项目已多次踩"两份手抄的判据"坑）。
static func agent_decision() -> Dictionary:
	return {
		"name": "agent_decision",
		"required": ["thought", "action", "target", "dialogue", "importance"],
		"types": {
			"thought": "string",
			"action": "string",
			"target": "string",
			"dialogue": "string",
			"importance": "int",
			# 🔴 E1（2026-10-03）：关系演化出口（契约 `数据结构.md §5.1.4`）。
			#    **不进 `required`** —— 硬规则 3「缺省 = 0，向后兼容」。
			#    ⚠️ 类型写死 `"int"`、范围引用 `ContractTypes` 常量（见下方 ranges）——
			#       项目已有"两份手抄的判据必然漂"的先例（`enums.action` 就是这么做的）。
			"affinity_delta": "int",
			"familiarity_delta": "int",
		},
		"enums": {"action": ContractTypes.ACTION_WHITELIST.duplicate()},
		"ranges": {
			"importance": [0, 10],
			# 🔴 引用契约常量构造 `[min, max]`，**不手抄 -20/20 / 0/10**
			#    ⇒ 契约改界时这里自动跟随，不会漂。
			"affinity_delta": [ContractTypes.AFFINITY_DELTA_MIN, ContractTypes.AFFINITY_DELTA_MAX],
			"familiarity_delta": [ContractTypes.FAMILIARITY_DELTA_MIN, ContractTypes.FAMILIARITY_DELTA_MAX],
		},
		# 🔴 example 里的 target 用**真实存在的 id**，但验收必须断言
		#    "LLM 输出的 target ∈ 真实 ID 集" —— 模型有照抄 example 的倾向，
		#    所以不能靠 example 正确来保证输出正确。
		"example": {
			"thought": "老周今天脸色发白，得问问他咋回事",
			"action": "talk_to",
			"target": "res_04",
			"dialogue": "老周，你今天气色不行啊",
			"importance": 6,
			# 🔴 E1：示范"关系变化"怎么写 —— 小模型主要靠 example 学。
			#    （本步**不改 M5 提示词**，先看 example 够不够 —— 方案 §4.3「先实测，再改」。）
			"affinity_delta": 1,
			"familiarity_delta": 2,
		},
	}


## agent_daily_summary —— 每日总结的输出结构（W-C17）。
##
## 依据：契约 `docs/契约/数据结构.md §5.1.1`（REQ-027，2026-10-01 批准）
##      + `src/llm/prompts/daily_summary.tmpl:29-33`（模板头，两者逐字一致）。
##
## 🔴 为什么另开一个 schema、不复用 `agent_decision`（理由同模板头 `:35-38`）：
##    每日总结**没有「动作」可做** —— 硬套 `agent_decision` 就得填
##    action / target / dialogue 三个没意义的字段，而 M6 的日志统计会按
##    `call_type` / `action` 分组 ⇒ 脏字段直接污染统计口径。
##
## 字段：
##   summary      : string   —— 今天的总结（用居民自己的口气）
##   mood         : string   —— 一天下来的心情（一个词/短句）
##   importance   : int      —— 今天对"他"有多重要（range [0, 10]）
##   in_character : bool     —— 今天像不像他自己（人设漂移自评，见模板头 `:18-20`）
##
## 🔴 `ranges.importance` 的 `[0, 10]` 与 `agent_decision` 同界 ——
##    本项目 `importance` 的唯一口径就是 `ContractTypes.clamp_importance()`（0..10），
##    这里**不引用常量构造**是因为契约常量 `IMPORTANCE_MIN/MAX` 不存在
##    （`agent_decision` 的 `importance` 也写的是字面量 `[0, 10]`）。
static func agent_daily_summary() -> Dictionary:
	return {
		"name": "agent_daily_summary",
		"required": ["summary", "mood", "importance", "in_character"],
		"types": {
			"summary": "string",
			"mood": "string",
			"importance": "int",
			"in_character": "bool",
		},
		"ranges": {"importance": [0, 10]},
		"example": {
			"summary": "今儿那盘棋他又悔了三次，我没提。散场的时候他走得比谁都快。",
			"mood": "挺得意",
			"importance": 4,
			"in_character": true,
		},
	}


## agent_newcomer —— 「造一个即将搬进青云镇的人」的输出结构（`W-C94` / P8-S3b）。
##
## 依据：`ContractTypes.CALL_TYPES` 新增的第 4 类 `"newcomer"`
##      （契约 `docs/契约/数据结构.md §5.1.1` 的 call_type 表）。
##
## 字段：
##   name   : string —— 姓名（镇上的叫法，2~3 字，别是现代名字）
##   traits : array  —— 性格标签，2~4 个短词（`NewcomerFactory.valid()` 只要求非空）
##   lines  : string —— **第一人称**人设自述，**120~260 字**（原池子里一位候选的量级）
##   mood   : string —— 可选。搬来那天的心情（缺省由 `NewcomerFactory` 兜底）
##
## 🔴 为什么**必须**带 `example`：
##    `MockProvider.build_payload()`（`src/llm/MockProvider.gd:152`）优先读 `schema.example`
##    ⇒ 没有 example 时走 `synthesize_from_schema()`，`array` 型字段只会得到 `[]`
##    ⇒ `NewcomerFactory.valid()` 恒 false ⇒ **mock 路径根本走不到"生成成功"那一支**，
##    验收就成了"测了个假的"（本项目反复踩过的假绿形态）。
##
## 🔴 `lines` 的长度口径放在 `example` 与模板里，**不做成 ranges 常量**：
##    M1 的 `JSONValidator` 只校验 int/float 的 ranges（`_coerce()` 没有字符串长度类型），
##    写成 ranges 会被当成死配置 ⇒ 长度判据统一由 `NewcomerFactory.valid()` 把关。
static func newcomer() -> Dictionary:
	return {
		"name": "agent_newcomer",
		"required": ["name", "traits", "lines"],
		"types": {
			"name": "string",
			"traits": "array",
			"lines": "string",
			# 可选字段 —— 不进 `required`（缺省由工厂兜底，与 `affinity_delta` 同策略）
			"mood": "string",
		},
		"example": {
			"name": "程木",
			"traits": ["手稳", "认死理", "怕生"],
			"lines": "我是从上游青石坳搬下来的，原先跟着师傅做木工，手上有把用惯了的旧刨子。人不算机灵，认死理，答应下的事一定要做到；可要是谁糊弄我，我能记上一整个冬天。头些天多半缩在客栈里，怕人生地不熟走错了路；等认熟了门，就爱往有木料味儿的地方去。夜里睡得浅，院里有响动就会醒。",
			"mood": "局促",
		},
	}
