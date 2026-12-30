## M4 表现层 —— 对话输入面板
##
## 🔴 归属模块：M4（表现层）
##
## 职责：屏幕底部中央的输入条 —— 显示当前对话目标 + 多行输入框 + 发送按钮。
##       发送时**原样**把文本交给 `TownView.submit_player_dialogue()`。
##
## 🔴 三条不可违反（契约 `docs/契约/接口定义.md §6.1`）：
##   1. `text` **不做任何预设范围限制** —— 不 trim、不截断、不过滤任何字符。
##      （"空文本不发送"是唯一前置判断，它不改变文本内容。）
##   2. 用 `TextEdit` **不是** `LineEdit` —— 后者单行会把换行吃掉，等于偷偷截断。
##   3. 本类**不生成任何回应** —— 回应由 M3 决定，经 `agent_spoke` 回来才画。
##
## 样式常量一律走 `PresentationConfig`，本文件不写字面量。
class_name DialoguePanel
extends CanvasLayer


## 玩家按下发送（TownView 连它 → submit_player_dialogue）
signal submit_requested(target_agent_id: String, text: String)

const PANEL_NODE := "DialoguePanelBox"
const TARGET_NODE := "TargetLabel"
const INPUT_NODE := "DialogueInput"
const SEND_NODE := "SendButton"
## 🔴 W-C75：对话记录区节点名（验收按名取，不靠位置）
const LOG_NODE := "DialogueLog"


var _panel: PanelContainer = null
var _target_label: Label = null
var _text_edit: TextEdit = null
var _send_button: Button = null

# 🔴🔴 W-C75（2026-10-11）：**对话记录区**。
##   动机（用户实测）：气泡只活 `BUBBLE_LIFETIME_SEC`(6.0) 秒 ⇒ 低头打字就错过 ⇒
##     玩家以为"NPC 没回答"（实测 9 条回复里 4 条是 `argue_with`，连气泡都没有）。
##   ⇒ 面板留一份**可回看**的文字记录。
##   ⚠️ 这是**纯 UI 备忘**，不是权威数据（权威 = 事件流 `simulation.jsonl`）。
var _log: RichTextLabel = null
## 记录行（`你：xxx` / `老周：xxx`），**超上限从最旧丢**
var _log_lines: Array = []

var _built: bool = false
var _target_id: String = ""


# ============================================================
# 构建
# ============================================================

func build() -> void:
	if _built:
		return
	_built = true

	_panel = PanelContainer.new()
	_panel.name = PANEL_NODE
	_panel.custom_minimum_size = Vector2(PresentationConfig.DIALOGUE_PANEL_WIDTH, 0.0)
	_panel.add_theme_stylebox_override("panel", _make_panel_style())
	# 🔴 补正 P1-1（功能缺陷修复）：底板**不吃鼠标事件**。
	#    居民点选在 `TownView._unhandled_input` 里；GUI 一旦消费掉事件，
	#    `_unhandled_input` 就**收不到** ⇒ 被面板盖住的居民会永久点不到。
	#    这里把底板设成 IGNORE —— 鼠标事件**穿透底板**，落到 `_unhandled_input`。
	#    ⚠️ 子控件不受父级 IGNORE 影响：输入框 / 发送按钮各自保持 STOP（见下），
	#       所以「穿透底板、拦截控件」两件事同时成立。
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var box := VBoxContainer.new()
	box.name = "Box"
	box.add_theme_constant_override("separation", PresentationConfig.HUD_LINE_SEPARATION)
	# 中间层容器也不吃点击（只有输入框 / 发送按钮拦）—— 见 `_panel` 处 P1-1 说明
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(box)

	# 🔴 W-C75：**对话记录区**（加在目标标签**之上** —— 先 add 的先显示）。
	#    只读、可滚动、不吃鼠标（同底板 P1-1 约定）。
	_log = RichTextLabel.new()
	_log.name = LOG_NODE
	_log.bbcode_enabled = false
	_log.scroll_active = true
	_log.scroll_following = true          # 新行自动滚到底
	_log.fit_content = false
	_log.custom_minimum_size = Vector2(0.0, PresentationConfig.DIALOGUE_LOG_HEIGHT)
	_log.add_theme_font_size_override("normal_font_size", PresentationConfig.DIALOGUE_LOG_FONT_SIZE)
	_log.add_theme_color_override("default_color", PresentationConfig.DIALOGUE_LOG_TEXT_COLOR)
	_log.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var log_style := StyleBoxFlat.new()
	log_style.bg_color = PresentationConfig.DIALOGUE_LOG_BG
	var lp: int = PresentationConfig.HUD_PADDING
	log_style.content_margin_left = lp
	log_style.content_margin_right = lp
	log_style.content_margin_top = lp
	log_style.content_margin_bottom = lp
	log_style.corner_radius_top_left = PresentationConfig.HUD_CORNER_RADIUS
	log_style.corner_radius_top_right = PresentationConfig.HUD_CORNER_RADIUS
	log_style.corner_radius_bottom_left = PresentationConfig.HUD_CORNER_RADIUS
	log_style.corner_radius_bottom_right = PresentationConfig.HUD_CORNER_RADIUS
	_log.add_theme_stylebox_override("normal", log_style)
	box.add_child(_log)
	_refresh_log()

	_target_label = Label.new()
	_target_label.name = TARGET_NODE
	_target_label.text = PresentationConfig.DIALOGUE_NO_TARGET_TEXT
	_target_label.add_theme_font_size_override("font_size", PresentationConfig.DIALOGUE_FONT_SIZE)
	_target_label.add_theme_color_override("font_color", PresentationConfig.HUD_DIM_TEXT_COLOR)
	# 纯展示，不吃点击 —— 与底板同样的理由（P1-1）
	_target_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(_target_label)

	var row := HBoxContainer.new()
	row.name = "Row"
	row.add_theme_constant_override("separation", PresentationConfig.HUD_LINE_SEPARATION)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(row)

	_text_edit = TextEdit.new()
	_text_edit.name = INPUT_NODE
	_text_edit.custom_minimum_size = Vector2(0.0, PresentationConfig.DIALOGUE_INPUT_HEIGHT)
	_text_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_text_edit.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_text_edit.add_theme_font_size_override("font_size", PresentationConfig.DIALOGUE_FONT_SIZE)
	# 🔴 显式写 STOP：输入框**必须**拦截鼠标（否则点不进输入框）。
	#    不依赖引擎默认值 —— 默认值在不同 Godot 版本里变过，写死才可断言。
	_text_edit.mouse_filter = Control.MOUSE_FILTER_STOP
	_text_edit.gui_input.connect(_on_input_gui_input)
	row.add_child(_text_edit)

	_send_button = Button.new()
	_send_button.name = SEND_NODE
	_send_button.text = PresentationConfig.DIALOGUE_SEND_TEXT
	_send_button.add_theme_font_size_override("font_size", PresentationConfig.DIALOGUE_FONT_SIZE)
	# 🔴 显式写 STOP：发送按钮**必须**拦截鼠标（否则点不到发送）。理由同上。
	_send_button.mouse_filter = Control.MOUSE_FILTER_STOP
	_send_button.pressed.connect(_on_send_pressed)
	row.add_child(_send_button)

	add_child(_panel)
	_anchor_bottom_right()


func _make_panel_style() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = PresentationConfig.DIALOGUE_PANEL_BG
	var p: int = PresentationConfig.HUD_PADDING
	s.content_margin_left = p
	s.content_margin_right = p
	s.content_margin_top = p
	s.content_margin_bottom = p
	var r: int = PresentationConfig.HUD_CORNER_RADIUS
	s.corner_radius_top_left = r
	s.corner_radius_top_right = r
	s.corner_radius_bottom_left = r
	s.corner_radius_bottom_right = r
	return s


## 把面板锚到**右下角**（方案 C：缩窄 + 靠右，让开屏幕中轴的居民带）。
##
## 🔴 补正 P1-2：**不用 `set_anchors_and_offsets_preset()`**。
##    根因（实测确认）：该 preset 在 `PRESET_MODE_MINSIZE` 下按**当时的**
##    `combined_minimum_size` 算 offset —— 而那时它还只有子控件的最小宽（≈142），
##    `custom_minimum_size = 360` 要到**之后**才生效。于是 offset 按 142 算（±71），
##    左边缘落在 640−71 = **569**；随后宽度被撑到 360，Godot 保持左边缘、
##    向右长 ⇒ 右边缘 = 569+360 = **929**（旧版 560 宽时是 1129）。
##    ⇒ 面板整体**偏右**，且偏多少**取决于子控件文字长度** —— 不可预测。
##
##    改成**直接写 anchor + offset**：左边缘 = −(宽+边距)，右边缘 = −边距，
##    与"最小尺寸何时生效"完全无关，任何时序下结果一致。
func _anchor_bottom_right() -> void:
	if _panel == null:
		return
	var w: float = PresentationConfig.DIALOGUE_PANEL_WIDTH
	var m: float = float(PresentationConfig.DIALOGUE_PANEL_MARGIN)
	# 锚点全部贴右下角（1,1）
	_panel.anchor_left = 1.0
	_panel.anchor_right = 1.0
	_panel.anchor_top = 1.0
	_panel.anchor_bottom = 1.0
	# offset 是相对锚点的偏移（负 = 向左 / 向上）
	_panel.offset_left = -w - m
	_panel.offset_right = -m
	_panel.offset_bottom = -m
	# 高度由内容决定，**不手算**：让它在底边之上**向上生长**。
	# 起点给一个足够的初值，引擎会按 combined_minimum_size 回填。
	_panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_panel.offset_top = -m - _panel.get_combined_minimum_size().y


# ============================================================
# 目标选择
# ============================================================

## 设置对话目标。`agent_id == ""` 表示未选中（显示提示语）。
## 选中时**输入框自动获焦**（点击居民 → 立刻可打字）。
func set_target(agent_id: String, display_name: String) -> void:
	# 🔴🔴 W-C75：**目标一换 ⇒ 记录清空**（覆盖"选中→取消"/"A→B"/"取消→重选同一人"三种）。
	##   语义 = "这是一段新对话"。
	##   ⚠️ 用户"退出聊天框再点回来"必然经过一次"取消选中" ⇒ 记录与 M3 历史**同时**断段，
	##     两边行为一致（M3 侧由 `W-C75` 的 `dialogue_end` 通路负责）。
	if agent_id != _target_id:
		clear_log()
	_target_id = agent_id
	if _target_label != null:
		if agent_id == "":
			_target_label.text = PresentationConfig.DIALOGUE_NO_TARGET_TEXT
		else:
			_target_label.text = PresentationConfig.DIALOGUE_TARGET_FORMAT % display_name
	if agent_id != "" and _text_edit != null:
		_text_edit.grab_focus()
	elif agent_id == "":
		# 🔴 W-C54：取消选中 ⇒ **显式交还键盘焦点**。
		#    只让输入框"失焦"不够 —— 焦点可能被别的控件（如"发送"按钮）持有；
		#    必须让 viewport 释放焦点，否则「取消选中后 WASD/方向键仍然无效」。
		#    （实测：点空白地图**不会**自动释放焦点 —— 这是 W-C54 的第二条通路。）
		var vp: Viewport = get_viewport()
		if vp != null:
			vp.gui_release_focus()


func target_id() -> String:
	return _target_id


# ============================================================
# 发送
# ============================================================

## 返回**是否真的发出去了**（🔴 `W-C57` 要用它决定"要不要失焦"：
## 空文本 / 未选中 ⇒ `false` ⇒ **不失焦**，留着他继续打字）。
## ⚠️ 本方法同时挂在 `pressed` 信号上（`Button.pressed` 会忽略返回值，无副作用）。
func _on_send_pressed() -> bool:
	var text: String = ""
	if _text_edit != null:
		text = _text_edit.text
	# 🔴 唯一的前置判断：没选目标 / 空文本 → 不发送。
	#    它**不改变文本内容**（不 trim、不截断）—— 只决定"发不发"。
	if _target_id == "" or text == "":
		return false
	submit_requested.emit(_target_id, text)
	# 🔴 W-C75：玩家这行也进记录区（在面板内直接记 ⇒ 不依赖 TownView 回传）
	append_line(PresentationConfig.DIALOGUE_LOG_YOU_PREFIX, text)
	if _text_edit != null:
		_text_edit.text = ""
	return true


## `Enter` 发送 / `Shift+Enter` 换行（🔴 `W-C46` —— 用户**问过两次**）。
##
## 🔴 为什么必须用 `_text_edit.accept_event()`：
##    `TextEdit` **默认就把 `Enter` 当换行**（内置行为，不是"未处理的事件"）。
##    要挡住**内置行为**，必须让**事件本身**被判定为"已接受" —— `accept_event()` 正是干这个的。
##    ⚠️ `accept_event()` 是 **`Control`** 的方法 ⇒ 要挂在 `_text_edit` 上调用；
##       `CanvasLayer`（本类）没有这个方法（旧注释踩过这个坑）。
##    `accept_event()` 同时等价于 `set_input_as_handled()` ⇒ 事件**不会**继续冒泡到
##    `_unhandled_input`（满足 `W-C54` 那条"别穿透"的要求）。
##
## 🔴 `Shift+Enter` 直接 `return`（**不拦截**）⇒ 放行给 `TextEdit` 自己插换行。
##
## 🔴 `W-C57`（用户 2026-10-06 澄清「**我想要失焦**」）：`Enter` **真发出去**之后
##    让输入框**失焦** ⇒ 键盘交还世界，可以直接按键移动（`W-C54` 的守卫是"有焦点不吃方向键"）。
##    ❌ **不收起对话面板**（用户明确没要那个）—— 面板留着，只是"退出输入态"。
##    ⚠️ 三条边界：
##      · `Shift+Enter`（换行）**绝不**失焦 —— 上面已经 `return`，走不到这里；
##      · 空文本 / 未选中（没真发出去）**不**失焦 —— 用 `sent` 判别；
##      · `release_focus()` 只动**本输入框**；`Enter` 事件既然到了它的 `gui_input`，
##        说明焦点本来就在它身上 ⇒ 释放后焦点持有者变 `null`（这就是"失焦"）。
func _on_input_gui_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var k: InputEventKey = event
		if k.pressed and not k.echo and k.keycode == KEY_ENTER:
			# `Shift+Enter` = 换行（不发送）⇒ 什么都不做，让 TextEdit 走内置路径
			if k.shift_pressed:
				return
			# `Enter`（含 `Ctrl+Enter`，向后兼容）= 发送
			var sent: bool = _on_send_pressed()
			if _text_edit != null:
				# `Enter` 是发送键 ⇒ 永远不插换行（挡住 `TextEdit` 的内置换行）
				_text_edit.accept_event()
				# `W-C57`：**真的发出去了**才失焦
				if sent:
					_text_edit.release_focus()


# ============================================================
# 对话记录区（🔴 W-C75）
# ============================================================

## 追加一行记录。`prefix` = 说话人前缀（`你：` / `老周：`），`text` = 原话。
##
## 🔴 三条约定：
##   ① **原话照抄**（不 trim、不截断）—— 契约 §6.1「text 不做任何预设范围限制」同源；
##   ② 空 text **不记**（空行只会挤掉真内容）；
##   ③ 超 `DIALOGUE_LOG_MAX_LINES` 从**最旧**丢（滚动窗口，防无限增长）。
func append_line(prefix: String, text: String) -> void:
	# ⚠️ 判空写 `== ""`，**不**用 `strip_edges()` —— 本文件有**源码级守卫**
	#    「不得出现 strip/trim/substr/left(/min(」（契约 §6.1 逐字透传的防漂措施，
	#    `_block_dialogue_ui` 扫**整个文件**）。本函数只记不改文本，但守卫扫全文件
	#    ⇒ 为一行判空去动别人的守卫不值得 ⇒ 换个写法绕开。
	if text == "":
		return
	_log_lines.append(prefix + text)
	while _log_lines.size() > PresentationConfig.DIALOGUE_LOG_MAX_LINES:
		_log_lines.pop_front()
	_refresh_log()


## 清空记录（换对话目标时调 —— 见 `set_target`）。
func clear_log() -> void:
	_log_lines.clear()
	_refresh_log()


## 把 `_log_lines` 渲染进 RichTextLabel（单点刷新，避免多处 set_text 漂移）。
## 同一个人**连续多行**时，第二行起用缩进表示"还是他在说"（可读性）。
func _refresh_log() -> void:
	if _log == null:
		return
	# 🔴 **W-C76（2026-10-12 用户裁定）**：**无记录时整个记录区不显示**（连占位高度一起收起）。
	#    动机：用户看到"输入框上方挂着一个空盒子"（里面写着「（还没有对话记录）」）觉得碍眼。
	#    ⚠️ 判据是**有没有记录**，不是"记录区有没有被建出来" —— 所以这里切的是 `visible`，
	#       而不是销毁/重建节点（`append_line` / `clear_log` 仍然照常写 `_log_lines`）。
	#    ⚠️ 容器里 `visible=false` 的 Control **不占布局高度** ⇒ 面板自然贴合输入框
	#       （不需要额外把 `custom_minimum_size.y` 归零，那会是第二处口径）。
	if _log_lines.is_empty():
		_log.text = PresentationConfig.DIALOGUE_LOG_EMPTY_TEXT
		_log.visible = false
		return
	_log.visible = true
	var out := PackedStringArray()
	for i in _log_lines.size():
		var line := str(_log_lines[i])
		if i > 0 and _same_speaker(str(_log_lines[i - 1]), line):
			out.append("    " + line)
		else:
			out.append(line)
	_log.text = "\n".join(out)


## 两行是否**同一个说话人**（比 `：` 之前那段前缀）。
## ⚠️ 用 `split` 而**不**用 `substr`/`left(` —— 同 `append_line` 处说明的源码级守卫。
static func _same_speaker(a: String, b: String) -> bool:
	var pa := a.split("：")
	var pb := b.split("：")
	if pa.size() < 2 or pb.size() < 2:
		return false
	return pa[0] == pb[0]


# ============================================================
# 验收接口
# ============================================================

func is_built() -> bool:
	return _built


func panel_node() -> PanelContainer:
	return _panel


## 面板底板的鼠标过滤模式（验收 ⑯ 用：必须 **不是** STOP，否则吃掉点击）
func panel_mouse_filter() -> int:
	return _panel.mouse_filter if _panel != null else -1


func input_node() -> TextEdit:
	return _text_edit


func send_node() -> Button:
	return _send_button


func input_text() -> String:
	return _text_edit.text if _text_edit != null else ""


func set_input_text(t: String) -> void:
	if _text_edit != null:
		_text_edit.text = t


func target_label_text() -> String:
	return _target_label.text if _target_label != null else ""


# 🔴 W-C75 验收钩子（只读）

## 记录区节点（RichTextLabel）。
func log_node() -> RichTextLabel:
	return _log


## 记录区**纯文本**（逐行 `prefix+text`，**不含渲染缩进** —— 缩进是画的时候加的，不算数据）。
func log_text() -> String:
	return "\n".join(PackedStringArray(_log_lines))


## 记录**行数**。
func log_line_count() -> int:
	return _log_lines.size()
