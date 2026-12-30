## M1 · 成本与配额护栏
##
## 🔴 归属模块：M1（LLM 接口层）
##
## 三件事：
##   ① 令牌桶 —— 单居民每【游戏小时】最多 N 次调用（默认 5）
##   ② 日成本记账 —— 累计当日花费，超警告线 / 硬上限时给一次性触发
##   ③ 统计 —— 调用数、token、错误数，供 get_daily_stats() 返回
##
## 🔴 本类不发射信号、不做业务决策 —— 它只回答"能不能发"和"花了多少"。
##    信号由 LLMGateway 发，要不要降级由 M3/M2 决定。
##
## 🔴🔴 `W-C61`（2026-10-06）：**两个时钟语义不同，必须分开传**。
##    原先 `check(agent_id, now_sec)` 用**同一个**时间戳同时喂「小时桶」和「日成本重置」
##    ⇒ 改一个必连带改另一个（用户报「与居民对话后第二次就看不到回复」的根因就在这）。
##      · `quota_clock_sec` = **游戏时间**（累计游戏秒，来自 WorldClock）⇒ 喂次数桶。
##        理由：**玩家与居民交互的节奏跟的是游戏节奏**，不是墙上那口钟。
##        （时间基 300 → 1008 后，1 现实小时 = **85.7 游戏小时** ⇒ 单居民现实小时上限
##         5 → **约 428.6 次**；相对游戏节奏的紧张度 = 1008/300 = **3.36 倍**。
##         🔴 别把"85.7 游戏小时"读成"85 次" —— 那是量纲混算，契约 §3 原文即错在此。）
##      · `cost_clock_sec`  = **现实时间**（unix 时间戳）⇒ 喂日成本重置。
##        理由：**真钱与游戏节奏无关** —— 成本守线是唯一防「钱跑飞」的兜底，绝不能跟游戏时间走。
##
## 两个刻意的设计选择：
##
##   · **令牌桶在入队时就扣，不等请求成功**。理由：一次涌入 10 个请求时，
##     若等结果回来再扣，前 10 个都会通过，配额形同虚设。代价是失败请求
##     也占额度 —— 但失败请求本来就不该被无限重发。
##
##   · **跨日重置按真实日期（YYYY-MM-DD），不按游戏日**。理由：钱是按真实时间
##     花的，就该按真实日期算（M1 不解释「游戏日」的业务含义，只认传进来的那个时间戳）。
class_name EconomyGuard
extends RefCounted


## 🔴 W-C61：窗口宽度，单位 = **游戏秒**（不是现实秒）。3600 游戏秒 = 1 游戏小时。
##    为什么单位必须跟着配额时钟走：`_bucket_of()` 用
##    `quota_clock_sec - window_start >= game_window_sec` 判窗口是否翻页 ——
##    两个量必须同单位，否则要么永不重置、要么每帧重置。
var game_window_sec: int = 3600
var per_agent_limit: int = 5
var warn_cny: float = 10.0
var hard_stop_cny: float = 30.0

## agent_id -> {"count": int, "window_start": float}
var _buckets: Dictionary = {}

var _daily_cost: float = 0.0
var _stats: Dictionary = {}
var _day_stamp: String = ""

var _warn_fired: bool = false
var _stop_fired: bool = false


func _init() -> void:
	_reset_stats()


func configure(cfg: Dictionary) -> void:
	var quota := {}
	if cfg.get("quota") is Dictionary:
		quota = cfg["quota"]
	# 🔴 W-C61：字段改名 `per_hour_per_agent` → `per_game_hour_per_agent`（不留旧名，防同名不同义）。
	#    ⚠️ config 尚未改名时读不到 ⇒ 回落到默认 5（值与旧配置相同，**行为等价、不会静默跑飞**）。
	per_agent_limit = int(quota.get("per_game_hour_per_agent", per_agent_limit))
	warn_cny = float(quota.get("daily_cost_warn_cny", warn_cny))
	hard_stop_cny = float(quota.get("daily_cost_hard_stop_cny", hard_stop_cny))


# ============================================================
# ① 令牌桶
# ============================================================

## 能不能发。不扣额度。
## 返回 {allowed, reason: "quota"|"budget"|"", remaining, window_reset_in_sec, max_per_hour}
##
## 🔴 `W-C61`：两个时钟**分开收** —— `quota_clock_sec`（游戏时间）管次数桶、
##    `cost_clock_sec`（现实时间）管日成本重置。**别拿一个值喂两个机制。**
## 🔴 `consume_quota = false` ⇒ 本次**不查次数桶**（配额豁免类请求）。
##    ⚠️ **日成本（budget）对它照样生效** —— 豁免的是次数，不是钱。
func check(agent_id: String, quota_clock_sec: float, cost_clock_sec: float,
		consume_quota: bool = true) -> Dictionary:
	roll_day(cost_clock_sec)

	if _daily_cost >= hard_stop_cny:
		return {
			"allowed": false,
			"reason": "budget",
			"remaining": 0,
			"window_reset_in_sec": 0,
			"max_per_hour": per_agent_limit,
		}

	var b := _bucket_of(agent_id, quota_clock_sec)
	var remaining := maxi(0, per_agent_limit - int(b["count"]))
	if consume_quota and remaining <= 0:
		return {
			"allowed": false,
			"reason": "quota",
			"remaining": 0,
			"window_reset_in_sec": _window_reset_in_sec(b, quota_clock_sec),
			"max_per_hour": per_agent_limit,
		}

	return {
		"allowed": true,
		"reason": "",
		"remaining": remaining,
		"window_reset_in_sec": _window_reset_in_sec(b, quota_clock_sec),
		"max_per_hour": per_agent_limit,
	}


## 扣一次额度。入队时调用。
## 🔴 `consume_quota = false` ⇒ **不扣**（与 `check()` 的豁免口径必须成对使用，
##    否则会出现「check 放行、consume 却扣了」的错配）。
func consume(agent_id: String, quota_clock_sec: float, consume_quota: bool = true) -> void:
	if not consume_quota:
		return
	var b := _bucket_of(agent_id, quota_clock_sec)
	b["count"] = int(b["count"]) + 1
	_buckets[agent_id] = b


## 契约要求的返回结构
## 🔴 `W-C61`：同样收两个时钟 —— `quota_clock_sec` 定窗口，`cost_clock_sec` 只用于跨日重置。
func quota_state(agent_id: String, quota_clock_sec: float, cost_clock_sec: float) -> Dictionary:
	roll_day(cost_clock_sec)
	var b := _bucket_of(agent_id, quota_clock_sec)
	return {
		"remaining": maxi(0, per_agent_limit - int(b["count"])),
		"window_reset_in_sec": _window_reset_in_sec(b, quota_clock_sec),
		"max_per_hour": per_agent_limit,
	}


func reset_all() -> void:
	_buckets.clear()


func _bucket_of(agent_id: String, quota_clock_sec: float) -> Dictionary:
	var b: Variant = _buckets.get(agent_id)
	if b is Dictionary:
		var bd: Dictionary = b
		# 固定窗口：超过窗口宽度就整体重置（两个量同单位 = 游戏秒，见 `game_window_sec` 注释）
		if quota_clock_sec - float(bd["window_start"]) >= float(game_window_sec):
			bd["count"] = 0
			bd["window_start"] = quota_clock_sec
			_buckets[agent_id] = bd
		return bd
	var fresh: Dictionary = {"count": 0, "window_start": quota_clock_sec}
	_buckets[agent_id] = fresh
	return fresh


func _window_reset_in_sec(b: Dictionary, quota_clock_sec: float) -> int:
	var left := float(game_window_sec) - (quota_clock_sec - float(b["window_start"]))
	return maxi(0, int(ceil(left)))


# ============================================================
# ② 日成本
# ============================================================

## 按真实日期跨日重置。返回 true 表示发生了重置。
## 🔴 `W-C61`：这里收的**必须是现实时间**（`cost_clock_sec`），**不是**游戏时间 ——
##    成本守线防的是真钱，与游戏节奏无关。**改这里 = 把唯一的兜底弄坏。**
func roll_day(cost_clock_sec: float) -> bool:
	var stamp := Time.get_date_string_from_unix_time(int(cost_clock_sec))
	if _day_stamp == "":
		_day_stamp = stamp
		return false
	if stamp == _day_stamp:
		return false

	_day_stamp = stamp
	_daily_cost = 0.0
	_warn_fired = false
	_stop_fired = false
	_reset_stats()
	_buckets.clear()
	return true


func add_cost(cny: float) -> void:
	_daily_cost += cny


func daily_cost() -> float:
	return _daily_cost


## 一次性触发：成本首次越过警告线时返回 true（同一天只返回一次）
func take_warn_trigger() -> bool:
	if _warn_fired or _daily_cost < warn_cny:
		return false
	_warn_fired = true
	return true


## 一次性触发：成本首次越过硬上限时返回 true
func take_stop_trigger() -> bool:
	if _stop_fired or _daily_cost < hard_stop_cny:
		return false
	_stop_fired = true
	return true


func is_hard_stopped() -> bool:
	return _daily_cost >= hard_stop_cny


# ============================================================
# ③ 统计
# ============================================================

func record(tokens: Dictionary, latency_ms: int, ok: bool, cost: float) -> void:
	_stats["calls"] = int(_stats["calls"]) + 1
	_stats["tokens_in"] = int(_stats["tokens_in"]) + int(tokens.get("in", 0))
	_stats["tokens_out"] = int(_stats["tokens_out"]) + int(tokens.get("out", 0))
	_stats["cost"] = float(_stats["cost"]) + cost
	_stats["_latency_total_ms"] = int(_stats["_latency_total_ms"]) + latency_ms
	if not ok:
		_stats["errors"] = int(_stats["errors"]) + 1
	_daily_cost += cost


func daily_stats() -> Dictionary:
	var calls := int(_stats["calls"])
	var avg := 0
	if calls > 0:
		avg = int(round(float(_stats["_latency_total_ms"]) / float(calls)))
	return {
		"calls": calls,
		"tokens_in": int(_stats["tokens_in"]),
		"tokens_out": int(_stats["tokens_out"]),
		"cost": float(_stats["cost"]),
		"errors": int(_stats["errors"]),
		"latency_avg_ms": avg,
	}


func reset_stats() -> void:
	_reset_stats()


## 🔴 仅供测试与调试：把当日成本直接设成某个值（并清掉一次性触发标记）。
##    正常流程里成本只由 record() / add_cost() 累加，不该有人来直接赋值。
func debug_set_daily_cost(v: float) -> void:
	_daily_cost = v
	_warn_fired = false
	_stop_fired = false


## 🔴 仅供测试与调试：把统计与配额一起清干净
func debug_reset() -> void:
	_daily_cost = 0.0
	_warn_fired = false
	_stop_fired = false
	_buckets.clear()
	_reset_stats()


func _reset_stats() -> void:
	_stats = {
		"calls": 0,
		"tokens_in": 0,
		"tokens_out": 0,
		"cost": 0.0,
		"errors": 0,
		"_latency_total_ms": 0,
	}
