## 调查模式选项，旧 sound / still 配置可以原样读入。键值用 Godot Key 表示。
extends RefCounted
const PATH := "user://ferry_preferences.cfg"
const ACTIONS := {KEY_F:"互动",KEY_R:"追查",KEY_M:"地图",KEY_V:"街坊",KEY_T:"时段",KEY_TAB:"手账"}
const KEYS := [KEY_F,KEY_R,KEY_M,KEY_V,KEY_T,KEY_TAB]
const SPEED := [1.0,1.45,2.0]
const LEVELS := ["关闭","轻声","标准","响亮"]
const AUDIO := ["music","room","sound"]
const DEFAULT := {"music":2,"room":2,"sound":2,"captions":true,"still":false,"speed":1}

static func defaults() -> Dictionary:
	var result := DEFAULT.duplicate()
	result.keys_input=KEYS.duplicate()
	return result

static func allowed(code: int) -> bool:
	return code==KEY_TAB or (code>=KEY_A and code<=KEY_Z and code not in [KEY_A,KEY_S,KEY_D,KEY_W,KEY_H,KEY_P])

static func read(path := PATH) -> Dictionary:
	var cfg := ConfigFile.new()
	var result := defaults()
	if not FileAccess.file_exists(path) or cfg.load(path)!=OK: return result
	var legacy = cfg.get_value("play","sound",true)
	for key in AUDIO:
		var level = cfg.get_value("mix",key,2 if legacy!=false else 0)
		if level is int and level>=0 and level<LEVELS.size(): result[key]=level
	for key in ["captions","still"]:
		var v = cfg.get_value("play",key,result[key])
		if v is bool: result[key]=v
	var speed = cfg.get_value("play","speed",1)
	if speed is int and speed>=0 and speed<SPEED.size(): result.speed=speed
	var keys = cfg.get_value("play","keys_input",[])
	if keys is Array and keys.size()==KEYS.size():
		for code in keys:
			if not code is int or not allowed(code) or keys.count(code)!=1: return result
		result.keys_input=keys
	return result

static func write(opts: Dictionary,path := PATH) -> bool:
	var cfg := ConfigFile.new()
	for key in AUDIO: cfg.set_value("mix",key,opts[key])
	for key in ["still","captions","speed","keys_input"]: cfg.set_value("play",key,opts[key])
	return cfg.save(path)==OK

static func bind_key(opts: Dictionary,index: int,code: int) -> bool:
	if index<0 or index>=KEYS.size() or not allowed(code): return false
	var table: Array=opts.keys_input
	var old := table.find(code)
	if old>=0: table[old]=table[index]
	table[index]=code
	return true

static func action(opts: Dictionary,code: int) -> int:
	var i: int=opts.keys_input.find(code)
	if i>=0: return KEYS[i]
	return KEY_NONE if code in KEYS else code

static func label(opts: Dictionary,key: int) -> String:
	return OS.get_keycode_string(opts.keys_input[KEYS.find(key)])

static func speed(opts: Dictionary,accelerate: bool) -> float:
	return 2.65 if accelerate else SPEED[opts.speed]
