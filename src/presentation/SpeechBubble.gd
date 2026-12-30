## M4 表现层 —— 对话气泡
##
## 🔴 归属模块：M4（表现层）
##
## 作为 `ResidentView` 的**子节点**挂载 → 位置自动跟随居民，无需每帧同步。
##
## 两条驱动：
##   · `show_text(t)` —— 由 `IAgent.agent_spoke` 到达时调用（经 TownView → ResidentLayer）
##   · `tick(delta)`  —— 打字机推进 + 生命周期倒计时（由 ResidentLayer 链式调用）
##
## 🔴 时间驱动（按 delta 累加），**不是帧驱动** —— 帧率无关。
## 🔴 内容截断只发生在**显示层** —— 玩家输入/居民原话的透传不受影响。
##
## 样式常量一律走 `PresentationConfig`，本文件不写字面量。
class_name SpeechBubble
extends Node2D


var _full_text: String = ""
var _visible_chars: float = 0.0
var _age: float = 0.0
var _active: bool = false
## 🔴 W-C90：本句的寿命（短句 = 6s；长句自动延长到"打完 + 可读 + 1s"）。
var _lifetime: float = PresentationConfig.BUBBLE_LIFETIME_SEC


func _ready() -> void:
	visible = false
	# 🔴 W-C108：气泡必须**永远**压在屋顶层（z=2500）之上 ——
	#    z_as_relative=false 让它不吃父节点 z；z_index=3000 > 2500。
	z_as_relative = false
	z_index = 3000


# ============================================================
# 驱动
# ============================================================

## 显示一句新台词（会重置打字机与倒计时）。
func show_text(t: String) -> void:
	_full_text = t
	# 🔴 W-C90：寿命按**这句话要多长**算，不写死 —— 否则长句读完前就被换掉。
	_lifetime = maxf(PresentationConfig.BUBBLE_LIFETIME_SEC,
			TalkScheduler.type_time(t) + TalkScheduler.read_time(t) + 1.0)
	_visible_chars = 0.0
	_age = 0.0
	_active = true
	visible = true
	modulate = Color(1, 1, 1, 1)
	queue_redraw()


## 🔴 W-C90：立刻显示全文（**打断时用这个，不要 `hide_now()`** ——
##    玩家眼看字消失比慢一点更难受）。寿命令牌不重置。
func finish_typing() -> void:
	if not _active:
		return
	_visible_chars = float(_full_text.length())
	queue_redraw()


## 立即收起（不淡出）
func hide_now() -> void:
	_active = false
	_full_text = ""
	visible = false
	queue_redraw()


## 每帧推进：打字机 → 生命周期 → 淡出。由 ResidentLayer 链式调用。
func tick(delta: float) -> void:
	if not _active:
		return
	_age += delta
	if _age >= _lifetime:
		hide_now()
		return
	# 打字机（封顶到全文长度）
	var total: float = float(_full_text.length())
	if _visible_chars < total:
		_visible_chars = minf(_visible_chars + delta * PresentationConfig.TYPEWRITER_CHARS_PER_SEC, total)
	# 尾部淡出
	var left: float = _lifetime - _age
	if left <= PresentationConfig.BUBBLE_FADE_SEC:
		var a: float = clampf(left / PresentationConfig.BUBBLE_FADE_SEC, 0.0, 1.0)
		modulate = Color(1, 1, 1, a)
	queue_redraw()


# ============================================================
# 绘制
# ============================================================

func _draw() -> void:
	if not _active or _full_text == "":
		return
	var font: Font = ThemeDB.fallback_font
	if font == null:
		return

	var fs: int = PresentationConfig.BUBBLE_FONT_SIZE
	var max_chars: int = maxi(1, int(PresentationConfig.BUBBLE_MAX_WIDTH / float(fs)))
	var shown: String = visible_text()
	var trunc: Dictionary = PresentationConfig.truncate_for_bubble(
		shown, max_chars, PresentationConfig.BUBBLE_MAX_LINES)
	var text: String = str(trunc["text"])
	var lines: PackedStringArray = _wrap(text, max_chars)
	if lines.is_empty():
		return

	var line_h: float = float(fs) + float(PresentationConfig.BUBBLE_LINE_SEP)
	var pad: float = float(PresentationConfig.BUBBLE_PADDING)

	# 量宽：按最长行估算（中文接近方块字，用 font_size 作字宽近似）
	var longest: int = 0
	for l in lines:
		longest = maxi(longest, str(l).length())
	var w: float = minf(PresentationConfig.BUBBLE_MAX_WIDTH,
		float(longest) * float(fs) + pad * 2.0)
	var h: float = float(lines.size()) * line_h + pad * 2.0

	# 气泡底边中心对齐 BUBBLE_OFFSET_Y（相对居民原点，向上展开）
	var rect := Rect2(Vector2(-w * 0.5, PresentationConfig.BUBBLE_OFFSET_Y - h), Vector2(w, h))

	draw_rect(rect, PresentationConfig.BUBBLE_BG_COLOR, true)
	draw_rect(rect, PresentationConfig.BUBBLE_BORDER_COLOR, false,
		PresentationConfig.BUBBLE_BORDER_WIDTH)

	var ty: float = rect.position.y + pad + float(fs)
	for l in lines:
		draw_string(font, Vector2(rect.position.x + pad, ty), str(l),
			HORIZONTAL_ALIGNMENT_LEFT, -1, fs, PresentationConfig.BUBBLE_TEXT_COLOR)
		ty += line_h


## 按每行字符数硬折行（中文宽度接近方块字，够用；像素风下不需要精确排版）
func _wrap(text: String, per_line: int) -> PackedStringArray:
	var out := PackedStringArray()
	if per_line <= 0:
		return out
	var t: String = text
	var i: int = 0
	while i < t.length():
		out.append(t.substr(i, per_line))
		i += per_line
	return out


# ============================================================
# 验收接口
# ============================================================

func is_active() -> bool:
	return _active


func full_text() -> String:
	return _full_text


func visible_text() -> String:
	return _full_text.substr(0, int(_visible_chars))


func visible_char_count() -> int:
	return int(_visible_chars)


## 🔴 W-C90：本句寿命（验收用：长句必须 > 6s）。
func lifetime() -> float:
	return _lifetime


func age() -> float:
	return _age
