extends RefCounted
##
## 🔴 M0 · 一次性排查钩子（`QYZ_TRACE_RENDER=1` 时启用）—— **只读观察器，不改任何游戏状态。**
##
## ============================================================================
## 它解决什么问题
## ============================================================================
##
## 用户连续 6 轮报「居民在原地小范围来回移动」，而所有探针都报「没事」。
## 本轮从 15 秒录屏抽帧量化出：**幅度 ≈ 1 格、周期 ≈ 2 现实秒、地点标注不变**。
##
## ⇒ 「原地抖动」只可能来自两处之一：
##    ① **世界层** `state.position` 在相邻格之间反复改（⇒ 根因在 `IntentExecutor`）；
##    ② 世界层不动，**渲染层插值**在两点之间来回播（⇒ 根因在 `ResidentView`）。
##
## 本观察器**同时**记录这两层，让两者在时间轴上对齐 ⇒ 一眼看出是谁在动。
##
## ============================================================================
## 怎么用
## ============================================================================
##
##   QYZ_TRACE_RENDER=1  QYZ_TRACE_AGENT=res_03 \
##     godot --path .
##
##   产出：`user://qyz_trace_render.jsonl`（每次运行**截断重开**）
##     行 1 = `{"kind":"header","agent":…}`
##     之后交替出现：
##       `{"kind":"world",  "world_cell_x":…, "location":…, "moving_to":…, "tick":…}`  ← 每 tick 一行
##       `{"kind":"render", "prev_x":…, "cur_x":…, "r":…, "pos_px_x":…}`              ← 每渲染帧一行
##
##   ⚠️ 分析口径：`world_cell_*` / `prev_*` / `cur_*` / `interp_*` 都是**格坐标**；
##      **只有** `pos_px_*` 是**像素**。对齐时用 **`tick` 边界**做锚，不要直接比数值。
##
## ============================================================================
## 🔴 安全约束（必须遵守）
## ============================================================================
##   · **默认完全关闭**：不设环境变量 ⇒ 不建文件、不写一行、**行为一字不变、零开销**。
##   · **只读**：本类只读状态 + 写trace文件，**绝不改任何游戏状态**。
##   · **只盯一个居民**（默认 `res_03`）：否则 10 人 × 60fps = 600 行/秒，会拖慢游戏。
##   · ⚠️ 一次性工具 —— 问题定位后应删除本文件与两处调用点。

const TRACE_PATH := "user://qyz_trace_render.jsonl"

## 开关：`QYZ_TRACE_RENDER=1` 时由 `TownView._init_race_trace()` 置真。
static var enabled: bool = false

## 盯谁（`QYZ_TRACE_AGENT` 可覆盖）。
static var agent: String = "res_03"

## 输出句柄（全实例共享；由 `enable()` 打开一次）。
static var _f: FileAccess = null


## 启用 trace 并把文件**截断重开**（保证一份文件 = 一次运行）。
## 返回是否真的启用成功（被 `--headless` 等场景也可用）。
static func enable() -> bool:
	var env := OS.get_environment("QYZ_TRACE_RENDER")
	if env != "1":
		return false
	var want_agent := OS.get_environment("QYZ_TRACE_AGENT")
	if want_agent != "":
		agent = want_agent
	_f = FileAccess.open(TRACE_PATH, FileAccess.WRITE)
	if _f == null:
		push_warning("[RACE_TRACE] 打不开 %s ⇒ trace 关闭" % TRACE_PATH)
		enabled = false
		return false
	_f.store_line('{"kind":"header","agent":"%s","start":%d}'
			% [agent, Time.get_unix_time_from_system()])
	enabled = true
	return true


## 记一行**世界层**位置（由 `TownView._trace_world()` 每 tick 调）。
## 🔴 参数是**格坐标**（契约 `数据结构.md:67`：居民 `state.position` = `[x, y]` 格）
##    ⇒ 字段名用 `world_cell_*`，**不要**叫 `*_px`（2026-10-07 踩过：旧名 `world_px_x`
##    装的是格值，导致"格 vs 像素"对不上号）。
static func world(cell_x: float, cell_y: float, location: String, moving_to: String,
		busy_until_tick: int, tick: int) -> void:
	if not enabled or _f == null:
		return
	_f.store_line(JSON.stringify({
		"kind": "world",
		"agent_id": agent,
		"world_cell_x": cell_x, "world_cell_y": cell_y,
		"location": location, "moving_to": moving_to,
		"busy_until_tick": busy_until_tick, "tick": tick,
	}))


## 记一行**渲染层**插值状态（由 `ResidentView._trace_frame()` 每渲染帧调）。
## 🔴 调用方必须自己判 `agent_id == agent`（各 `ResidentView` 实例各自持有 `agent_id`）。
static func render(agent_id: String, prev: Vector2, cur: Vector2, r: float,
		interp: Vector2, pos_px: Vector2, moved_px: float) -> void:
	if not enabled or _f == null or agent_id != agent:
		return
	_f.store_line(JSON.stringify({
		"kind": "render",
		"agent_id": agent_id,
		"prev_x": prev.x, "prev_y": prev.y,
		"cur_x": cur.x, "cur_y": cur.y,
		"r": r,
		"interp_x": interp.x, "interp_y": interp.y,
		"pos_px_x": pos_px.x, "pos_px_y": pos_px.y,
		"moved_px": moved_px,
	}))


## 关闭并落盘（`finish()` 时调；`TownView._exit_tree()` 调）。
static func close() -> void:
	if _f != null:
		_f.flush()
		_f.close()
		_f = null
	enabled = false
