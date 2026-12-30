## 主菜单与调查场景共用。音量包络、雨声切换和静音只影响本游戏。
extends Node
const O=preload("res://src/presentation/ferry/FerryOptions.gd")
const I=preload("res://src/presentation/ferry/Ink.gd")
const STREAMS := [preload("res://assets/audio/ferry_return.ogg"),preload("res://assets/audio/ferry_river.ogg"),preload("res://assets/audio/ferry_rain.ogg")]
const CUES := {"wood":"木梆","punch":"票钳咔哒","bell":"渡铃","whistle":"短哨",
	"bowl":"碗筷轻碰","paper":"翻动纸页","peg":"木片落位"}
const DB := [-80.0,-10.0,0.0,5.0]
static var playhead := 0.0
static var cache := {}
var loops: Array[AudioStreamPlayer]=[]
var voices: Array[AudioStreamPlayer]=[]
var options: Dictionary
var caption: Label
var remaining := 0.0
var weather := 0
var quiet := false
var title := false
var indoors := false
var voice := 0
var cue_page := ""

func start(host: Node,ui: Control,opt: Dictionary,is_title := false) -> void:
	name="FerryAudio"
	options=opt
	title=is_title
	process_mode=Node.PROCESS_MODE_ALWAYS
	host.add_child(self)
	for i in 3:
		var player := AudioStreamPlayer.new()
		add_child(player)
		player.stream=STREAMS[i].duplicate()
		player.stream.loop=true
		player.volume_db=-80
		loops.append(player)
	for i in 4:
		var player := AudioStreamPlayer.new()
		add_child(player)
		voices.append(player)
	caption=I.text(ui,"",Rect2(456,7,368,36),17,I.IVORY,true)
	caption.add_theme_stylebox_override("normal",I.Style.box(Color("071d25f7"),I.EDGE,1))
	caption.z_index=42
	caption.hide()

func _exit_tree() -> void:
	if not loops.is_empty() and is_instance_valid(loops[0]) and loops[0].playing:
		playhead=loops[0].get_playback_position()

func configure(opt: Dictionary) -> void:
	options=opt
	if not opt.captions: caption.hide()
	for player in voices:
		if opt.sound==0: player.stop()

func _process(dt: float) -> void:
	if not title and caption.visible:
		var stage=get_parent()
		var current: String=stage.pages.page
		if current!=cue_page and remaining<1.38:
			caption.hide()
		else:
			cue_page=current
			caption.position.y=548 if stage.hud.visible else 7
	if remaining>0:
		remaining-=dt
		if remaining<=0: caption.hide()
	for i in loops.size():
		var player := loops[i]
		var level: int=options.music if i==0 else options.room
		var target := -80.0
		if level!=0:
			if i==0: target=float(DB[level])+(-9 if title else (-26 if quiet else -15))
			if i==1 and weather!=2: target=float(DB[level])+(-28 if indoors else -15)
			if i==2 and weather==2: target=float(DB[level])+(-24 if indoors else -18)
		if target>-80 and not player.playing:
			player.play(playhead if i==0 else 0.0)
		if not player.playing: continue
		player.volume_db=move_toward(player.volume_db,target,dt*(190 if level==0 else 55))
		if target<=-80 and player.volume_db<=-79:
			if i==0: playhead=player.get_playback_position()
			player.stop()

static func synth(cue: String) -> AudioStreamWAV:
	if cache.has(cue): return cache[cue]
	var wave := AudioStreamWAV.new()
	wave.format=AudioStreamWAV.FORMAT_16_BITS
	wave.mix_rate=22050
	var buf := PackedByteArray()
	var n := 28000 if cue=="bell" else 4800
	buf.resize(n*2)
	var rng := RandomNumberGenerator.new()
	rng.seed=796
	for i in n:
		var t := i/22050.0
		var sample := 0.0
		match cue:
			"bell": sample=(sin(t*4800)+0.44*sin(t*13120)+0.20*sin(t*21600))*exp(-4.4*t)
			"wood": sample=(sin(t*2070)+0.5*sin(t*3390)+0.23*rng.randf_range(-1,1))*exp(-29*t)
			"whistle": sample=0.51*sin(10400*t+1.1*sin(t*46.0))*sin(PI*i/n)
			"bowl":
				sample=(sin(t*8260)+0.43*sin(t*15100))*exp(-27*t)*0.51
				if t>0.079: sample+=sin((t-0.079)*12450)*exp(-34*(t-0.079))*0.23
			"paper": sample=rng.randf_range(-0.33,0.33)*sin(PI*i/n)*abs(sin(32*t))
			"peg": sample=(sin(t*3200)+0.5*sin(t*6100))*exp(-63*t)*0.64
			_:
				var u := fmod(t,0.105)
				sample=(sin(7600*u)+rng.randf_range(-1,1))*exp(-120*u)
		buf.encode_s16(i*2,int(sample*4700))
	wave.data=buf
	cache[cue]=wave
	return wave

func cue(kind: String,note := "") -> void:
	if options.captions:
		caption.text="〔 "+(note if note!="" else CUES.get(kind,"轻响"))+" 〕"
		cue_page="" if title else get_parent().pages.page
		caption.position.y=548 if not title and get_parent().hud.visible else 7
		caption.show()
		remaining=1.55
	if not options.sound: return
	voice=(voice+1)%voices.size()
	var next := voices[voice]
	next.stream=synth(kind)
	next.volume_db=DB[options.sound]
	next.play()
