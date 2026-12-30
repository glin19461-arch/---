## 阶段 D。只在专属 user:// 临时目录内读写设置，不改变当前玩家的键位或音量。
## 继承已有脚本的启动隔离、计分和目录清理。另见 tools/verify_finish_rv.py。
extends "res://tests/verify_ferry.gd"

const Options = preload("res://src/presentation/ferry/FerryOptions.gd")
const Trail = preload("res://src/presentation/ferry/TrailPlayback.gd")
const TOTAL := 20
const DEFAULT_KEYS := [KEY_F, KEY_R, KEY_M, KEY_V, KEY_T, KEY_TAB]


func _run() -> void:
	_folder = "user://verify_finish_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	if DirAccess.dir_exists_absolute(_folder) or DirAccess.make_dir_absolute(_folder) != OK:
		printerr("无法建立独立的设置验收目录")
		quit(1)
		return
	_keys()
	_settings()
	_road()
	_watch()
	var clean := _cleanup()
	var complete := _passed + _failed == TOTAL
	if not clean or not complete:
		printerr("未完整执行，清理目录=%s，预期判据数=%d" % [clean, TOTAL])
	print("设置与演出：通过 %d / 失败 %d" % [_passed, _failed])
	quit(0 if clean and complete and _failed == 0 else 1)


func _keys() -> void:
	var initial := {"music":2, "room":2, "sound":2, "captions":true, "still":false,
			"speed":1, "keys_input":DEFAULT_KEYS}
	var opts := Options.defaults()
	var absent := _folder.path_join("missing.cfg")
	_check("K01", opts == initial and Options.read(absent) == initial and not FileAccess.file_exists(absent)
			and Options.ACTIONS == {KEY_F:"互动", KEY_R:"追查", KEY_M:"地图", KEY_V:"街坊", KEY_T:"时段", KEY_TAB:"手账"},
			"首次启动不写盘，六项默认操作、音量、字幕、动态和速度符合预设")
	_check("K02", Options.bind_key(opts, 0, KEY_G) and Options.action(opts, KEY_G) == KEY_F
			and Options.action(opts, KEY_F) == KEY_NONE and Options.action(opts, KEY_W) == KEY_W
			and Options.defaults().keys_input == DEFAULT_KEYS, "改键转交操作，旧键失效，移动键和新实例不受影响")
	opts = Options.defaults()
	_check("K03", Options.bind_key(opts, 0, KEY_TAB)
			and opts.keys_input == [KEY_TAB, KEY_R, KEY_M, KEY_V, KEY_T, KEY_F]
			and Options.action(opts, KEY_TAB) == KEY_F and Options.action(opts, KEY_F) == KEY_TAB
			and Options.bind_key(opts, 5, KEY_F) and opts.keys_input.count(KEY_F) == 1,
			"已占用的键互换，指回原键不引入重复绑定")
	opts = Options.defaults()
	_check("K04", not Options.bind_key(opts, -1, KEY_G) and not Options.bind_key(opts, 6, KEY_G)
			and opts.keys_input == DEFAULT_KEYS, "无效下标不写入任何操作")
	opts = Options.defaults()
	var safe := true
	for key in [KEY_A, KEY_S, KEY_D, KEY_W, KEY_H, KEY_P, KEY_ESCAPE, KEY_ENTER,
			KEY_SPACE, KEY_UP, KEY_SHIFT, KEY_0, KEY_NONE]:
		if Options.allowed(key) or Options.bind_key(opts, 0, key):
			safe = false
	for key in range(KEY_A, KEY_Z + 1):
		if key not in [KEY_A, KEY_S, KEY_D, KEY_W, KEY_H, KEY_P] and not Options.allowed(key):
			safe = false
	_check("K05", safe and Options.allowed(KEY_TAB) and opts.keys_input == DEFAULT_KEYS,
			"只允许非保留英文字母和 Tab，保留键无副作用")
	_check("K06", Options.bind_key(opts, 2, KEY_J)
			and Options.label(opts, KEY_M) == OS.get_keycode_string(KEY_J)
			and Options.label(opts, KEY_R) == OS.get_keycode_string(KEY_R), "按当前绑定显示操作提示")
	var speeds := [1.0, 1.45, 2.0]
	var exact := Options.SPEED.size() == speeds.size()
	for n in speeds.size():
		opts.speed = n
		if not is_equal_approx(Options.speed(opts, false), speeds[n]) or not is_equal_approx(Options.speed(opts, true), 2.65):
			exact = false
	_check("K07", exact, "逐档核对三种速度，按住加速均为 2.65 倍")


func _fixture(mix: Dictionary, play: Dictionary) -> Dictionary:
	var path := _folder.path_join("input.cfg")
	var cfg := ConfigFile.new()
	for key in mix:
		cfg.set_value("mix", key, mix[key])
	for key in play:
		cfg.set_value("play", key, play[key])
	if cfg.save(path) != OK:
		return {}
	return Options.read(path)


func _settings() -> void:
	var custom := {"music":3, "room":1, "sound":0, "still":true, "captions":false, "speed":2,
			"keys_input":[KEY_X, KEY_G, KEY_TAB, KEY_B, KEY_J, KEY_L]}
	var out := _folder.path_join("written.cfg")
	var disk := ConfigFile.new()
	_check("O01", Options.write(custom, out) and disk.load(out) == OK
			and disk.get_value("mix","room",-1) == 1 and disk.get_value("play","keys_input",[]) == custom.keys_input
			and Options.read(out) == custom, "真实设置文件保留分轨、字幕、减弱动态、速度和自定义键位")
	var old := _fixture({}, {"sound":false, "still":true})
	_check("O02", old.get("music") == 0 and old.get("room") == 0 and old.get("sound") == 0
			and old.get("still") == true and old.get("captions") == true, "旧版静音同时关闭三个声部，保留减弱动态")
	var mixed := _fixture({"music":1, "room":3}, {"sound":false})
	_check("O03", mixed.get("music") == 1 and mixed.get("room") == 3 and mixed.get("sound") == 0,
			"显式分轨优先，尚未配置的声部沿用旧版静音")
	var bad := _fixture({"music":4, "room":-1, "sound":"2"}, {"speed":3, "captions":0, "still":"开"})
	_check("O04", bad == Options.defaults() and _fixture({"music":false}, {"speed":-1}) == Options.defaults(),
			"音量、速度拒绝上下越界和错误类型，开关不接受整数或字符串")
	var rejected := true
	for keys in [[KEY_J,KEY_G,KEY_M,KEY_B,KEY_T,KEY_J], [KEY_F,KEY_G,KEY_M,KEY_W,KEY_T,KEY_TAB],
			[KEY_F,KEY_G,KEY_M,KEY_B,KEY_T,"TAB"], [KEY_F,KEY_G,KEY_M], "FGMBTX"]:
		var partial := _fixture({"sound":1}, {"speed":0, "keys_input":keys})
		if partial.get("keys_input") != DEFAULT_KEYS or partial.get("sound") != 1 or partial.get("speed") != 0:
			rejected = false
	_check("O05", rejected, "重复键、保留键、非整数和残表整组回退，不丢其他有效偏好")
	var enabled := _fixture({}, {"sound":true, "captions":false, "still":false})
	_check("O06", enabled.get("music") == 2 and enabled.get("room") == 2 and enabled.get("sound") == 2
			and enabled.get("captions") == false, "旧版有声恢复标准音量，同时尊重关闭字幕的选择")


func _road() -> void:
	var start := Vector2(-1, 2)
	var path := PackedVector2Array([Vector2(2,6), Vector2(2,-2), Vector2(2,-2), Vector2(7,-2)])
	# 进街首段 3+4，折回 8，重复点 0，最后横移 5。
	_check("T01", is_equal_approx(Trail.distance(path, start), 20.0)
			and Trail.distance(PackedVector2Array(), start) == 0, "逐段按四向路长计，包含首段和重复点")
	var first := Trail.step(Vector2(-7, 12), 0.02, 100)
	_check("T02", first.is_equal_approx(Vector2(-2,0))
			and Trail.step(Vector2(0,-8), 0.01, 100).is_equal_approx(Vector2(0,-1)),
			"首次斜向接入也严格单轴，按正常帧耗时和方向前进")
	_check("T03", Trail.step(Vector2(50,0), 0.25, 125).is_equal_approx(Vector2(5,0))
			and Trail.step(Vector2(0,80), 0.04, 125).is_equal_approx(Vector2(0,5))
			and Trail.step(Vector2(50,0), -0.01, 125) == Vector2.ZERO
			and Trail.step(Vector2(50,0), 0, 125) == Vector2.ZERO, "长帧只消费 40 ms，负时长与零时长不移动")
	var pos := Vector2.ZERO
	var bends := [Vector2(1,0), Vector2(1,3), Vector2(-1,3)]
	var frames := [Vector2(1,0), Vector2(1,2), Vector2(1,3), Vector2(-1,3)]
	var route_ok := true
	for goal in frames:
		if bends.is_empty():
			route_ok = false
			break
		var target: Vector2 = bends.front()
		pos += Trail.step(target - pos, 0.02, 100)
		if not pos.is_equal_approx(goal):
			route_ok = false
		if pos.is_equal_approx(target):
			bends.pop_front()
	_check("T04", route_ok and bends.is_empty(), "走到拐角再转向，短段不越界、连续转弯不滞留")
	_check("T05", is_equal_approx(Trail.travel(20, 5), 0.75) and Trail.travel(20, 20) == 0
			and Trail.travel(20, 0) == 1 and Trail.travel(20, -5) == 1 and Trail.travel(20, 30) == 0
			and Trail.travel(0, 3) == 0 and Trail.travel(-1, 3) == 0, "进度按剩余距离算并限制在 0～1")


func _watch() -> void:
	var cues := ["wood","wood","whistle","whistle","whistle","bell"]
	var delays := [0.0, 0.36, 1.38, 1.71, 2.04, 3.22]
	var captions := ["20:34　木梆　● ○", "20:34　木梆　● ●", "20:42　短哨　● ○ ○",
			"20:42　短哨　● ● ○", "20:42　短哨　● ● ●", "20:48　渡铃　◆"]
	var timing := Trail.SIGNALS.size() == 6
	var visual := timing
	for i in mini(6, Trail.SIGNALS.size()):
		var signal_row: Array = Trail.SIGNALS[i]
		if signal_row.size() != 3 or signal_row[1] != cues[i] or not is_equal_approx(signal_row[0], delays[i]):
			timing = false
		if signal_row.size() != 3 or signal_row[2] != captions[i]:
			visual = false
	_check("S01", timing, "旧簿六个声音按实时时刻播放两梆、三哨、一铃")
	_check("S02", visual, "静音仍能按点数和案发时刻读出 20:34、20:42、20:48")
