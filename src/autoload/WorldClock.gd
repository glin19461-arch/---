## 时间系统（Autoload 单例名：WorldClock）
##
## 🔴 归属模块：M2（世界状态层）
##
## 职责：
##   · 持有 tick 计数、游戏日、当日秒数
##   · 按 tick_granularity_sec 推进，发 tick_advanced 信号
##   · 🔴 现实时间 ↔ 游戏时间的换算**只在本文件与 ContractTypes 中实现**
##      其他任何模块一律只认 tick 与 game_seconds，不得自行换算
##
## 配置来源：config/world_config.json（归属 M2）
##   tick_granularity_sec（默认 60，范围 10~300）
##   reality_seconds_per_game_day（默认 300）
##   start_game_seconds（默认 21600 = 06:00）
##   default_speed（默认 1）
##
## 契约参考：
##   docs/契约/接口定义.md   §2.1 时间读取
##   MANUAL.md              附录 C.1.1
##
## 🔴 三条实现约束（MANUAL 附录 C.1.1）：
##   1. 不得硬编码 60 / 1440 / 288 这类魔数 —— 全部从配置来
##   2. 换算集中在本文件
##   3. 业务逻辑与粒度解耦（日程用游戏内秒数表达，不用 tick 序号）
##
## 🔴 为什么把"推进"做成可喂参数的函数：
##    验收要在 1 秒内跑完 1440 tick。如果只能靠真 Timer 等现实时间
##    （16× 下跑 1 游戏日要 18.75 秒真实时间），验收又慢又飘，
##    而且"16× 到底准不准"这件事永远测不准。
##    现在 advance_reality_time(delta) 可以被喂合成的 delta，
##    于是 1440 tick 是**算出来的**，可以断言"恰好等于 1440"。
##
## 时间换算公式（时刻用游戏内秒表达，tick 序号只用于内部计数）：
##   绝对游戏秒 = start_game_seconds + tick * tick_granularity_sec
##   day         = 1 + 绝对游戏秒 / 86400
##   game_seconds = 绝对游戏秒 % 86400        （0..86399）
##
## 注意：day 从 1 开始；第 1 天从 start_game_seconds（默认 06:00）起步，
##       所以第 1 天只有 18 小时。一个"整游戏日"= 1440 tick @粒度60。
extends Node


signal tick_advanced(tick: int, day: int, game_seconds: int)
signal speed_changed(speed: int)


## 合法倍速。0 = 暂停。契约 §2.5 / §2.6
const VALID_SPEEDS := [0, 1, 4, 16]

## 本文件内不得出现的魔数的唯一合法来源（全部可被配置覆盖）
const FALLBACK_GRANULARITY := 60
const FALLBACK_REALITY_SEC_PER_DAY := 300.0
const FALLBACK_START_SEC := 21600

## 🔴 浮点容差。累加 1440 次之后，300.0 会变成 299.99999999999994 ——
##    数值上微不足道，但 floor() 之后会少一个 tick，那正是"漂移"。
##    加 1e-9 秒（相对误差约 5e-9）把它扶正，不会造成提前跳 tick。
const TICK_EPSILON := 1e-9


var tick: int = 0
var tick_granularity_sec: int = FALLBACK_GRANULARITY
var reality_seconds_per_game_day: float = FALLBACK_REALITY_SEC_PER_DAY
var start_game_seconds: int = FALLBACK_START_SEC
var speed: int = 1

## 关掉它之后 _process 不再自动推进（验收/调试时手动喂 delta 用）
var auto_run: bool = true

var _accumulator: float = 0.0


func _ready() -> void:
	apply_config(WorldConfigLoader.load_world_config())


func _process(delta: float) -> void:
	if auto_run:
		advance_reality_time(delta)


# ============================================================
# 配置
# ============================================================

func apply_config(cfg: Dictionary) -> void:
	if not cfg.is_empty():
		var g := WorldConfigLoader.as_int(cfg.get("tick_granularity_sec", FALLBACK_GRANULARITY), FALLBACK_GRANULARITY)
		tick_granularity_sec = ContractTypes.clamp_tick_granularity(g)
		var r := WorldConfigLoader.as_float(cfg.get("reality_seconds_per_game_day", FALLBACK_REALITY_SEC_PER_DAY), FALLBACK_REALITY_SEC_PER_DAY)
		reality_seconds_per_game_day = r if r > 0.0 else FALLBACK_REALITY_SEC_PER_DAY
		var s := WorldConfigLoader.as_int(cfg.get("start_game_seconds", FALLBACK_START_SEC), FALLBACK_START_SEC)
		start_game_seconds = ((s % ContractTypes.SECONDS_PER_GAME_DAY) + ContractTypes.SECONDS_PER_GAME_DAY) % ContractTypes.SECONDS_PER_GAME_DAY
		var sp := WorldConfigLoader.as_int(cfg.get("default_speed", 1), 1)
		speed = sp if VALID_SPEEDS.has(sp) else 1
	else:
		push_warning("WorldClock: world_config.json 读不到，使用内置默认值（粒度 %d）" % FALLBACK_GRANULARITY)
	_accumulator = 0.0


## 一个 tick 需要多少**现实**秒（1× 时）
func seconds_per_tick_reality() -> float:
	return float(tick_granularity_sec) * reality_seconds_per_game_day / float(ContractTypes.SECONDS_PER_GAME_DAY)


## 一个游戏日需要多少 tick（由粒度决定；粒度 60 → 1440）
func ticks_per_game_day() -> int:
	return ContractTypes.ticks_per_game_day(tick_granularity_sec)


# ============================================================
# 时间读取（契约 §2.1）
# ============================================================

func get_tick() -> int:
	return tick


func get_day() -> int:
	return 1 + (start_game_seconds + tick * tick_granularity_sec) / ContractTypes.SECONDS_PER_GAME_DAY


func get_game_seconds() -> int:
	return (start_game_seconds + tick * tick_granularity_sec) % ContractTypes.SECONDS_PER_GAME_DAY


func get_game_time_string() -> String:
	return ContractTypes.game_seconds_to_time_string(get_game_seconds())


func get_tick_granularity_sec() -> int:
	return tick_granularity_sec


func get_speed() -> int:
	return speed


# ============================================================
# 控制（契约 §2.5）
# ============================================================

func set_speed(new_speed: int) -> void:
	if not VALID_SPEEDS.has(new_speed):
		push_warning("WorldClock.set_speed: 非法倍速 %d（合法值 %s），已忽略" % [new_speed, str(VALID_SPEEDS)])
		return
	if speed == new_speed:
		return
	speed = new_speed
	speed_changed.emit(speed)


func reset() -> void:
	tick = 0
	_accumulator = 0.0


## 🔴 P1（2026-10-04）存档用：把时钟恢复到某个 tick。
## 🔴 为什么只需要一个 int：`tick` 是**唯一**的时间状态 ——
##    `get_day()` / `get_game_seconds()` 全部由它派生（见上方 :119-124）。
##    所以存档只要存 tick，恢复时写回它，整个时间线就完整还原。
##    不复用 `reset()`（那是归零），也不裸写 `tick`（不够显式、没有校验）。
func set_tick(t: int) -> void:
	if t < 0:
		push_warning("WorldClock.set_tick: 非法 tick %d（必须 ≥ 0），已忽略" % t)
		return
	tick = t
	_accumulator = 0.0


func set_auto_run(enabled: bool) -> void:
	auto_run = enabled


# ============================================================
# 推进
# ============================================================

## 喂入 delta_sec 秒**现实时间**，按当前倍速推进整数个 tick。
## 返回本次实际推进了几个 tick（没满一个 tick 时返回 0，余量留到下次）。
##
## 🔴 这是唯一的时间推进入口 —— _process 只是它的调用方。
##    验收脚本直接喂合成的 delta，于是"推进了多少 tick"可以被精确断言。
func advance_reality_time(delta_sec: float) -> int:
	if delta_sec <= 0.0:
		return 0
	if speed <= 0:
		return 0                                  # 暂停：不推进，也不攒余量
	var per_tick := seconds_per_tick_reality()
	if per_tick <= 0.0:
		return 0
	_accumulator += delta_sec * float(speed)
	var whole := int(floor(_accumulator / per_tick + TICK_EPSILON))
	if whole <= 0:
		return 0
	_accumulator -= float(whole) * per_tick
	if _accumulator < 0.0:
		_accumulator = 0.0
	for _i in range(whole):
		tick += 1
		tick_advanced.emit(tick, get_day(), get_game_seconds())
	return whole


## 当前未满一个 tick 的余量（现实秒）。验收用来看"余量是否被正确保留"。
func pending_reality_seconds() -> float:
	return _accumulator
