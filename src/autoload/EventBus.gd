## 全局事件总线（Autoload 单例名：EventBus）
##
## 🔴 归属模块：M2（世界状态层）
##
## 职责（就一件事）：
##   把 I-World 的全局信号**镜像转发**一份，让订阅方不必持有 GameState 的引用。
##
## 它**只做转发**：
##   · 不持有业务状态
##   · 不做任何决策
##   · 不修改任何东西
##
## 接线方式：GameState 在自己的 `_ready()` 里把自己的信号接到本类的转发方法上。
##   为什么不反过来（EventBus 去连 GameState）：
##   autoload 顺序是 EventBus → WorldClock → GameState，
##   EventBus._ready() 跑的时候 GameState 这个单例**还不存在**，
##   反过来连就得用 call_deferred 或延迟查找，多一个"什么时候才接上"的不确定点。
##   由后建的 GameState 主动接，顺序天然正确，且 EventBus 无需知道 GameState 是谁。
##
## 🔴 使用警告：同一个信号**只能在 GameState 和 EventBus 里选一处订阅**。
##    两边都订 = 你的回调会被调用两次，而且症状是"偶尔多做一次"，
##    不是明显报错 —— 属于最难查的那类 bug。
##    约定：M4 表现层统一订 EventBus（不必拿引用）；
##         M3 认知层手里本来就有 world 引用，直接订 GameState 即可。
##
## 契约参考：docs/契约/接口定义.md §2.6（信号定义）、§5（M4 订阅哪些）
extends Node


## 每个 tick 推进后转发一次
signal tick_advanced(tick: int, day: int, game_seconds: int)

## 事件落成后转发（EventRecord 结构见 docs/契约/日志schema.md §2）
signal event_committed(event: Dictionary)

## 每日种子注入后转发
signal seed_injected(seed: Dictionary)

## 收到玩家输入后转发（结构见契约 §6 I-Input）
signal player_input_received(payload: Dictionary)

## 离线模式切换后转发
signal offline_mode_changed(offline: bool)

## 倍速变化后转发
signal speed_changed(speed: int)


func _ready() -> void:
	# 这里刻意什么都不做 —— 接线由 GameState 主动发起（见文件头说明）。
	pass


# ============================================================
# 转发（由 GameState 连接过来）
# ============================================================

func relay_tick_advanced(tick: int, day: int, game_seconds: int) -> void:
	tick_advanced.emit(tick, day, game_seconds)


func relay_event_committed(event: Dictionary) -> void:
	event_committed.emit(event)


func relay_seed_injected(seed: Dictionary) -> void:
	seed_injected.emit(seed)


func relay_player_input_received(payload: Dictionary) -> void:
	player_input_received.emit(payload)


func relay_offline_mode_changed(offline: bool) -> void:
	offline_mode_changed.emit(offline)


func relay_speed_changed(speed: int) -> void:
	speed_changed.emit(speed)
