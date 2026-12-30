## 契约 · I-World 接口（M2 世界状态层提供）
##
## 契约版本：v1.0（冻结于 2026-10-01）
##
## 🔴 除主对话外，任何对话不得修改本文件。
## 完整说明见 docs/契约/接口定义.md §2，数据结构见 docs/契约/数据结构.md。
##
## 提供方：M2 世界状态层（WorldState，建议注册为 autoload）
## 消费方：M3 Agent 认知层、M4 表现层
##
## 设计约束（三条硬性）：
##   1. 🔴 M2 不知道 LLM 存在 —— 本接口不得出现任何 LLM 相关概念
##   2. 🔴 M3 不得绕过 Intent 直接改状态 —— 一切改变经 submit_intent 由 M2 校验
##   3. 🔴 时间换算只在本类与 WorldClock 中实现，业务模块只认 tick 与 game_seconds
##
## 继承说明：本类继承 Node，以便 M2 的实现可作为 Godot autoload 注册。
class_name IWorld
extends Node

## 归乡调查。每个世界持有独立案卷，和原模拟档分离。接口见《接口定义》调查模式。
func get_investigation() -> RefCounted:
	return null


# ============================================================
# 时间读取
# ============================================================

## 当前 tick 计数（从游戏开始累计，单调整增）
func get_tick() -> int:
	push_error("IWorld.get_tick() 未实现")
	return 0


## 当前游戏日，从 1 开始
func get_day() -> int:
	push_error("IWorld.get_day() 未实现")
	return 1


## 当前游戏日内已过的秒数，范围 0..86399。
## 🔴 这是表达"时刻"的唯一单位 —— 不要用 tick 序号表达"下午2点"。
func get_game_seconds() -> int:
	push_error("IWorld.get_game_seconds() 未实现")
	return 0


## "HH:MM" 格式，仅供显示
func get_game_time_string() -> String:
	push_error("IWorld.get_game_time_string() 未实现")
	return ""


## 当前 tick 粒度（游戏内秒）。默认 60，取值 10..300。
## 见 MANUAL.md 附录 C.1.1：粒度必须可配置，不得硬编码。
func get_tick_granularity_sec() -> int:
	push_error("IWorld.get_tick_granularity_sec() 未实现")
	return ContractTypes.TICK_GRANULARITY_DEFAULT


# ============================================================
# 世界读取
# ============================================================

## 全量世界快照，供 M4 渲染。
## 结构见 docs/契约/数据结构.md §6
func get_world_snapshot() -> Dictionary:
	push_error("IWorld.get_world_snapshot() 未实现")
	return {}


## 当日种子事件 {id, category, desc}；无则返回 {}
## 结构见 docs/契约/数据结构.md §12
func get_daily_seed() -> Dictionary:
	push_error("IWorld.get_daily_seed() 未实现")
	return {}


## 🔴 `W-C94`（2026-10-31 · P8-S3b）新增：**人口史只读快照**。
##
## 返回：`[{day, tick, kind, agent_id, name, event_id, reason}, ...]`（按发生顺序；`kind ∈ arrive/leave/die`）
##
## 为什么进契约：M3 要判「**本局是不是已经有人搬来**」——
## 这是"新人只生成一次"的闸门（`AgentManager._maybe_request_arrival()`）。
## M3 只认 `IWorld`、**不得**直连 `GameState` 单例（否则换世界实现就编译不过）。
## 🔴 只读：M3 不得用它改人口（加人仍只能走 M2 的 `add_resident`）。
func get_population_log() -> Array:
	push_error("IWorld.get_population_log() 未实现")
	return []


## 当前倍速：1 | 4 | 16 | 0（0 = 暂停）
func get_speed() -> int:
	push_error("IWorld.get_speed() 未实现")
	return 1


## 是否处于成本熔断后的"离线模式"（全本地规则，不调 LLM）
func is_offline_mode() -> bool:
	push_error("IWorld.is_offline_mode() 未实现")
	return false


## 🔴 `W-C94`（2026-10-31 · P8-S3b）新增：**运行期加一位居民**（有人搬来）。
##
## `def` 与 `config/agents_config.json` 的一条同形
## （`name` / `personality{traits,lines}` / `initial_state{mood,location}` /
##  `initial_relations` / `schedule_template`；`id` 由实现方分配）。
## 返回新居民 id；失败返回 `""`（与 `submit_intent` 同口径，**不抛异常**）。
##
## 为什么进契约：`W-C93` 起"到来"是**世界层的公开操作**，而 `S3b` 把它改成由 **M3 驱动**
## （LLM 生成 → 缓存 → 调这里落地）⇒ M3 手里只有 `IWorld`，必须能调到。
## 🔴 实现方还要负责：**双向关系**、`population=arrive` 事件、人口史（这三件漏一件，
##    新居民就是"半个人"—— 别人看他是陌生人 / 面板上看不见 / 读档后消失）。
func add_resident(_def: Dictionary, _reason: String = "投亲") -> String:
	push_error("IWorld.add_resident() 未实现")
	return ""


# ============================================================
# 居民与地点读取
# ============================================================

## 单个居民的完整状态。结构见 docs/契约/数据结构.md §2
## agent_id 不存在时返回 {}
func get_resident(agent_id: String) -> Dictionary:
	push_error("IWorld.get_resident() 未实现")
	return {}


## 全部居民 id，顺序稳定（供 UI 列表使用）
func get_all_resident_ids() -> PackedStringArray:
	push_error("IWorld.get_all_resident_ids() 未实现")
	return PackedStringArray()


## 🔴 M3 组装 prompt 专用视图。结构见 docs/契约/数据结构.md §7
## 与 get_resident 的区别：本方法返回的内容不含 runtime 内部字段。
func get_agent_view(agent_id: String) -> Dictionary:
	push_error("IWorld.get_agent_view() 未实现")
	return {}


## 半径 radius（格）内的其他居民 id，不含自己
func get_nearby_agents(agent_id: String, radius: int) -> Array:
	push_error("IWorld.get_nearby_agents() 未实现")
	return []


# ============================================================
# P1「乙」新增（2026-10-04）—— 玩家进世界状态
# ============================================================
# 🔴 目的：让「玩家在哪」成为**世界状态的一部分**（原先只活在 M4 的表现层内部
#    ⇒ M3 根本看不到玩家 ⇒ T5 偶遇不可能遇到玩家）。
#
# 🔴 三条硬约束（详见 docs/流程/派单/M2-派单-P1玩家进世界状态.md §2）：
#   ① **玩家是「独立实体」，不是第 11 个居民** —— 塞进 `_residents` 会让
#      **所有"遍历全部居民"的循环自动包含它**（护栏 `居民数`、`agent_count` 断言、
#      L2 的 `min_actors` 统计口径全变）。
#   ② **`get_agent_view().others` 含玩家，但"遍历全部居民"的地方不许含** ——
#      前者给居民感知用、后者给统计/护栏/存档用，**两者必须分开**。
#   ③ 玩家位置是 `GameState` 的一部分 ⇒ **存档（REQ-030）必须含它**。

## 玩家在世界里的位置 `[x, y]`（**浮点**世界像素，0-based）。
## 🔴 **是 `float`，不是整数**（`W-C66`，2026-10-09 口径明确）：位置**逐帧累加** ⇒
##    **存储与读写不取整**；`int()` **只在「格换算/比对」时**显式取整
##    （像素→格的**唯一**取整点 = 实现方的 `_player_tile_pos()`，各实现各一份）。
## 🔴 **未就绪时必须返回 `[]`，不许返回 `[0,0]`** —— `[0,0]` 会被消费方当成
##    "玩家在地图左上角"（M2 派单的 E-6 就是守这条）。
## ## 未实现时的默认返回 = `[]`（降级态：消费方应据此判断"玩家不可见"）。
func get_player_position() -> Array:
	return []


## 由 **M4 表现层**写入玩家位置（方向合法：L4 表现 → L3 世界）。
## ## 参数 `pos_px` 为 `[x, y]`（**浮点**世界像素）—— **不取整**（见上方 `get_player_position`）。
## ## 🔴 实现方负责**边界夹取**（碰撞/可行走区在 P1 之后再加）——
## ##    口径 = `clampf(pos, 0.0, float(map_px − 1))`，**上界仍是 `W*T − 1`**（像素 0-based）。
## ##    **不许表现层再夹一次**（两处夹 = 两个口径）。
func set_player_position(pos_px: Array) -> void:
	push_error("IWorld.set_player_position() 未实现")


# ------------------------------------------------------------
# 🔴 两个 API 的返回形状**不同**，玩家的表示方式也因此不同（2026-10-04 更正）
# ------------------------------------------------------------
# 🔴 **本文件初版把这两个 API 混成一个说法了** —— 由 M2 在动手前抓出（它拒绝猜、也拒绝
#    擅自改 M3 的文件）。**以下是实测校正版**：
#
# **① `get_agent_view(me).others` —— 元素是【字典】**（现状即如此，返回 `{"id","name"}`）
#     玩家的条目 = {
#       "id":   ContractTypes.PLAYER_ID,            # "player"
#       "name": ContractTypes.PLAYER_DISPLAY_NAME,  # "新来的邻居"（**不许写"玩家"字面量**）
#       "is_player": true                           # 🔴 消费方靠它显式区分
#     }
#     ⇒ **本 API 的玩家必须带 `is_player`**（因为元素本来就是字典，加一个键零成本）。
#
# **② `get_nearby_agents(id, R)` —— 元素是【id 字符串】**（现状即如此，`out.append(id)`）
#     玩家的表示 = **就是字符串 `ContractTypes.PLAYER_ID`**。
#     ⇒ 🔴 **本 API 不许改成返回字典** —— 两个消费方（`AgentManager.gd:82` 的
#        `ids.append(str(id))`、T5 的距离判定）都按**字符串**用；
#        改成字典后 `str(dict)` 会得到**垃圾串**，**不报编译错**，
#        而是让 **T5 永不触发 / 旁听全部被跳过** ⇒ **静默假绿**。
#     ⇒ 消费方想认出玩家：**比 `ContractTypes.PLAYER_ID`**（**唯一来源，不是魔串**）。
#
# 🔴 **两 API 的共同底线**：玩家的显示名**只能**取 `ContractTypes.PLAYER_DISPLAY_NAME`；
#    **不许**写"玩家"字面量，**不许**用裸 `"player"` 字面量（用常量）。
#
# 🔴 **`others` 的 `distance_tiles`（2026-10-04 `W-C29` 新增）**：每个 `others` 元素带
#    "该条目到 me 的距离"（**格**，`round`）。🔴 **键缺席 = 未知**（玩家位置未就绪时）
#    ⇒ 消费方判据**唯一**是 `.has("distance_tiles")`，**禁止** `.get(..., 0)`。
#    玩家位置是**像素** ⇒ 换算**只有** `_player_tile_pos()` 一处，**实现方与消费方都不许再换一次**。
#    🔴 **两个实现必须同形状**（`GameState` 与 `MockWorldState`）——
#    `MockWorldState` 曾因 `others` 不含玩家而与真机漂移（P1 遗留、长期无断言覆盖），已修。
#    权威定义见 `docs/契约/接口定义.md §2.9`。


## 地点信息 {id, name, rect, tags}；不存在返回 {}
func get_place(place_id: String) -> Dictionary:
	push_error("IWorld.get_place() 未实现")
	return {}


## 该坐标所在地点 id；不在任何地点内返回 ""
func get_place_at(position: Vector2i) -> String:
	push_error("IWorld.get_place_at() 未实现")
	return ""


## 地点 id 序列（含起点终点）；不可达返回 []
func find_path(from_place: String, to_place: String) -> PackedStringArray:
	push_error("IWorld.find_path() 未实现")
	return PackedStringArray()


# ============================================================
# 写入（唯一入口）
# ============================================================

## 提交单个 Intent，校验通过则落成事件并返回 event_id。
## 校验失败返回 ""，并打 WARNING 日志（不抛异常、不崩溃）。
##
## 🔴 M3 不得通过其他途径修改状态。这保证「LLM 无权修改世界」是架构上做不到。
## 结构见 docs/契约/数据结构.md §3

## 请求某居民「停下」（**玩家点他准备对话**时用）。契约 `W-C53`。
##
## 🔴 **这不是 Intent** —— Intent 是 M3 的推理产物；本方法承载**玩家输入**，不经 M3 推理
##    （与 `set_player_position` 同族：玩家直接作用世界）。
##
## 语义：
##   · 该居民**立即停止推进移动**
##   · 🔴 **保留 `moving_to`（不清空）** ⇒ 对话结束后继续走完本来要去的地方
##   · `location` 不变（契约 §2「逻辑归属」）；`position` 留原地 ——
##     其约束由 §2 的**例外**覆盖（`moving_to != ""` ⇒ 可在路径上）⇒ **本契约零新增约束**
##
## 幂等；`agent_id` 不存在或无此居民 ⇒ 静默返回（不崩）。
func request_resident_stop(_agent_id: String) -> void:
	pass

func submit_intent(intent: Dictionary) -> String:
	push_error("IWorld.submit_intent() 未实现")
	return ""


## 批量提交。返回成功落成的事件 id 数组，顺序与输入对应，失败的为 ""。
func submit_intents(intents: Array) -> PackedStringArray:
	push_error("IWorld.submit_intents() 未实现")
	return PackedStringArray()


## 🔴 `W-C17`：提交一个由 **M3 自身产出**的事件（当前唯一用途 = `event_type="story"` 的
##    20 日「小镇故事」聚合文本）。校验通过则落成并返回 `event_id`；失败返回 `""`。
##
## 🔴 **用途限定（不得越界）**：本方法**只承载 M3 的「产出」**（如故事文本），
##    **不得**用它修改居民/世界状态 —— 那必须走 `submit_intent()`
##    （本节上方 :210 的硬约束「M3 不得通过其他途径修改状态」仍然有效）。
##    一句话：`submit_intent` 管「改世界」；`commit_event` 管「M3 记自己的账」。
##
## 结构见 docs/契约/日志schema.md §2（走同一个 `validate_event_record` 校验）。
func commit_event(_ev: Dictionary) -> String:
	push_error("IWorld.commit_event() 未实现")
	return ""


# ============================================================
# 玩家输入落点（M4 调用）
# ============================================================

## 提交玩家输入。
## payload = {"type": "dialogue", "target_agent_id": String, "text": String}
## 结构见 docs/契约/接口定义.md §6
##
## 🔴 text 不做任何预设范围限制（用户已确认"干预完全自由"）。
##    不提供选项菜单、不做关键词过滤。居民回应由居民基于人设决定。
func submit_player_input(payload: Dictionary) -> void:
	push_error("IWorld.submit_player_input() 未实现")


# ============================================================
# 控制
# ============================================================

## 设置倍速：1 | 4 | 16 | 0（0 = 暂停）。非法值忽略并打 WARNING。
func set_speed(speed: int) -> void:
	push_error("IWorld.set_speed() 未实现")


## 切换离线模式。通常由成本熔断自动触发，M4 不直接调用。
func set_offline_mode(offline: bool) -> void:
	push_error("IWorld.set_offline_mode() 未实现")



# ============================================================
# 玩家操作 · 农耕与经济（🔴 W-C85）
#
# 为什么这组必须在契约里（2026-10-27 B2 审计）：M4 直接调 `GameState.till_tile()` 等 14 个能力，
# 而它们**不在 IWorld 上** ⇒ 换个世界实现就编译不过；`MockWorldState` 的同名方法成**死桩**
# （从没被契约要求过，也就从没被验过）。
# ⇒ 契约补上后：M4 只依赖接口；两个实现都必须真有这些方法（Mock 可以返回"不支持"的温和默认）。
# ============================================================

## 玩家的**格坐标** `[x, y]`；未就绪 ⇒ `[]`。（像素坐标见 `get_player_position()`）
func get_player_tile_pos() -> Array:
	push_error("IWorld.get_player_tile_pos() 未实现")
	return []


## 全部地格对象的**快照**（副本，`{"x,y": {...}}`）。渲染层画地格用；空田 ⇒ `{}`。
## 🔴 为什么给副本：表现层只读 —— 拿引用就等于允许它改世界。
func get_tiles_snapshot() -> Dictionary:
	push_error("IWorld.get_tiles_snapshot() 未实现")
	return {}


## 每格像素（渲染层把格换算成像素用）。**只读**，世界就绪前返回兜底值。
func get_tile_px() -> int:
	push_error("IWorld.get_tile_px() 未实现")
	return 16


## 读某格的地格对象；未锄/未种 ⇒ `{}`。结构见 `数据结构.md` 附 · W-C78。
func get_tile(_x: int, _y: int) -> Dictionary:
	push_error("IWorld.get_tile() 未实现")
	return {}


## 锄地。返回 `{ok: bool, error: String}`。
func till_tile(_x: int, _y: int) -> Dictionary:
	push_error("IWorld.till_tile() 未实现")
	return {"ok": false, "error": "not_implemented"}


## 浇水。返回 `{ok, error}`。
func water_tile(_x: int, _y: int) -> Dictionary:
	push_error("IWorld.water_tile() 未实现")
	return {"ok": false, "error": "not_implemented"}


## 播种（消费背包里的 1 个种子）。返回 `{ok, error, crop?}`。
func plant_tile(_x: int, _y: int, _seed_item: String) -> Dictionary:
	push_error("IWorld.plant_tile() 未实现")
	return {"ok": false, "error": "not_implemented"}


## 收获（成熟才成功；产出进背包）。返回 `{ok, error, item?, count?}`。
func harvest_tile(_x: int, _y: int) -> Dictionary:
	push_error("IWorld.harvest_tile() 未实现")
	return {"ok": false, "error": "not_implemented"}


## 玩家钱。
func get_player_money() -> int:
	push_error("IWorld.get_player_money() 未实现")
	return 0


## 玩家背包 `{item_id: count}`（副本）。
func get_player_inventory() -> Dictionary:
	push_error("IWorld.get_player_inventory() 未实现")
	return {}


## 物品定义（`config/items.json` 的一条）；未知 ⇒ `{}`。
func get_item_def(_item_id: String) -> Dictionary:
	push_error("IWorld.get_item_def() 未实现")
	return {}


## 作物定义（`config/crops.json` 的一条）；未知 ⇒ `{}`。
func get_crop_def(_crop_id: String) -> Dictionary:
	push_error("IWorld.get_crop_def() 未实现")
	return {}


## 卖出背包里全部作物。返回 `{ok, count, money}`。
func sell_all_crops() -> Dictionary:
	push_error("IWorld.sell_all_crops() 未实现")
	return {"ok": false, "count": 0, "money": 0}


## 买物品（钱不够则拒）。返回 `{ok, error, price?}`。
func buy_item(_item_id: String, _count: int) -> Dictionary:
	push_error("IWorld.buy_item() 未实现")
	return {"ok": false, "error": "not_implemented"}


## 背包里第一个作物 id；没有 ⇒ `""`（UI 的"送什么"用）。
func first_crop_item() -> String:
	push_error("IWorld.first_crop_item() 未实现")
	return ""


## 送 1 个作物给居民（扣物 + 落 `gift` 事件）。返回 `{ok, error}`。
func gift_item(_agent_id: String, _item_id: String) -> Dictionary:
	push_error("IWorld.gift_item() 未实现")
	return {"ok": false, "error": "not_implemented"}


# ============================================================
# 信号
# ============================================================

## 每个 tick 推进后广播。M3 订阅后判断"是否到了行动时刻"。
signal tick_advanced(tick: int, day: int, game_seconds: int)

## 事件落成后广播。
## event 为完整 EventRecord，结构见 docs/契约/日志schema.md §2
## 消费方：M4 渲染、M6 记录
signal event_committed(event: Dictionary)

## 每日注入种子事件后广播。M3 据此触发 T7。
signal seed_injected(seed: Dictionary)

## 收到玩家输入后广播。M3 订阅后处理（对应触发规则 T1）。
signal player_input_received(payload: Dictionary)

## 离线模式切换时广播。M4 据此显示/隐藏提示。
signal offline_mode_changed(offline: bool)

## 倍速变化时广播。M4 据此更新 HUD。
signal speed_changed(speed: int)
