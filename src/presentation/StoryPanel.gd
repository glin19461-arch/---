## M4 表现层 —— 「小镇故事」面板（W-C17 · 第 20 日总结）
##
## 🔴 归属模块：M4（表现层）
##
## 职责：展示 M3 聚合出的「小镇故事」长文本。用户已定：**简单做** —— 一屏 + 滚动。
##
## 🔴 三条不可违反（与 `DialoguePanel` 同一套约定）：
##   1. **只渲染，不产生内容** —— 故事文本由 M3 产出、作为一个 `event_type="story"`
##      的事件经 M2 的 `_commit_event` 提交；M4 只订阅 `EventBus.event_committed`
##      （见 `TownView._on_event_committed`），收到就 `show_story()`。本类**不聚合、
##      不判定天数、不调 LLM**（架构自检会扫本目录）。
##   2. **起始隐藏** —— 没有任何 story 事件前**不得出现**（防"开屏就弹"）。
##   3. **底板 `mouse_filter` 不能是 STOP** —— 与 `DialoguePanel` P1-1 同一条约定：
##      底板吃掉的鼠标事件会到不了 `TownView._unhandled_input`，被盖住的居民永久点不到。
##      ⚠️ 子控件不受父级 IGNORE 影响：关闭按钮 / 滚动区各自保持 STOP（见下），
##         所以「穿透底板、拦截滚动与按钮」两件事同时成立。
##
## 样式常量一律走 `PresentationConfig`，本文件不写字面量。
class_name StoryPanel
extends CanvasLayer


const PANEL_NODE := "StoryPanelBox"
const TITLE_NODE := "StoryTitle"
const SCROLL_NODE := "StoryScroll"
const TEXT_NODE := "StoryText"
const CLOSE_NODE := "StoryCloseButton"


var _panel: PanelContainer = null
var _title_label: Label = null
var _scroll: ScrollContainer = null
var _text: RichTextLabel = null
var _close_button: Button = null

var _built: bool = false


# ============================================================
# 构建
# ============================================================

func build() -> void:
	if _built:
		return
	_built = true

	_panel = PanelContainer.new()
	_panel.name = PANEL_NODE
	_panel.custom_minimum_size = Vector2(
			PresentationConfig.STORY_PANEL_WIDTH,
			PresentationConfig.STORY_PANEL_HEIGHT)
	_panel.add_theme_stylebox_override("panel", _make_panel_style())
	# 🔴 底板**不吃鼠标事件**（与 DialoguePanel P1-1 同一条约定，见文件头第 3 条）。
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var box := VBoxContainer.new()
	box.name = "Box"
	box.add_theme_constant_override("separation", PresentationConfig.HUD_LINE_SEPARATION)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(box)

	# --- 标题行（标题 + 关闭按钮）---
	var header := HBoxContainer.new()
	header.name = "Header"
	header.add_theme_constant_override("separation", PresentationConfig.HUD_LINE_SEPARATION)
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(header)

	_title_label = Label.new()
	_title_label.name = TITLE_NODE
	_title_label.text = PresentationConfig.STORY_PANEL_TITLE
	_title_label.add_theme_font_size_override("font_size", PresentationConfig.STORY_FONT_SIZE_TITLE)
	_title_label.add_theme_color_override("font_color", PresentationConfig.STORY_TITLE_COLOR)
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(_title_label)

	_close_button = Button.new()
	_close_button.name = CLOSE_NODE
	_close_button.text = PresentationConfig.STORY_CLOSE_TEXT
	_close_button.add_theme_font_size_override("font_size", PresentationConfig.STORY_FONT_SIZE)
	# 🔴 显式写 STOP：关闭按钮**必须**拦截鼠标（否则点不到）。理由同 DialoguePanel。
	_close_button.mouse_filter = Control.MOUSE_FILTER_STOP
	_close_button.pressed.connect(_on_close_pressed)
	header.add_child(_close_button)

	# --- 正文滚动区 ---
	_scroll = ScrollContainer.new()
	_scroll.name = SCROLL_NODE
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	# 🔴 显式写 STOP：滚动区**必须**接收滚轮事件（否则"一屏 + 滚动"的滚动是死的）。
	#    这是本面板**唯一**的 STOP 容器 —— 底板/标题行都不拦（见文件头第 3 条）。
	_scroll.mouse_filter = Control.MOUSE_FILTER_STOP
	box.add_child(_scroll)

	_text = RichTextLabel.new()
	_text.name = TEXT_NODE
	_text.bbcode_enabled = true
	_text.fit_content = true
	_text.scroll_active = false
	_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_text.add_theme_font_size_override("normal_font_size", PresentationConfig.STORY_FONT_SIZE)
	_text.add_theme_color_override("default_color", PresentationConfig.STORY_TEXT_COLOR)
	# 🔴 行距：`RichTextLabel` 默认偏紧，故事是长文 ⇒ 用户真机反馈"挤成一块"。
	#    样式常量一律走 `PresentationConfig`（本文件不写字面量）。
	_text.add_theme_constant_override("line_separation", PresentationConfig.STORY_LINE_SEPARATION)
	# 文本本身不吃点击 —— 让滚轮落到外层 `_scroll`（它是唯一的 STOP 容器）。
	_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_scroll.add_child(_text)

	add_child(_panel)
	_anchor_center()
	# 🔴 起始隐藏（文件头第 2 条）：没收到 story 事件前不出现。
	hide_story()


func _make_panel_style() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = PresentationConfig.STORY_PANEL_BG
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


## 把面板**居中**（固定尺寸，直接写 anchor + offset）——
## 🔴 不用 `set_anchors_and_offsets_preset()`（DialoguePanel P1-2 的坑）：
##    该 preset 按**当时的** `combined_minimum_size` 算 offset，而 `custom_minimum_size`
##    要到之后才生效 ⇒ 偏多少取决于子控件文字长度，不可预测。
##    直接写 anchor=0.5 + offset=±半宽/半高，与"最小尺寸何时生效"无关。
func _anchor_center() -> void:
	if _panel == null:
		return
	var w: float = PresentationConfig.STORY_PANEL_WIDTH
	var h: float = PresentationConfig.STORY_PANEL_HEIGHT
	_panel.anchor_left = 0.5
	_panel.anchor_right = 0.5
	_panel.anchor_top = 0.5
	_panel.anchor_bottom = 0.5
	_panel.offset_left = -w * 0.5
	_panel.offset_right = w * 0.5
	_panel.offset_top = -h * 0.5
	_panel.offset_bottom = h * 0.5
	_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_panel.grow_vertical = Control.GROW_DIRECTION_BOTH


# ============================================================
# 对外接口
# ============================================================

## 显示面板并设置正文。**M4 只渲染，不改文本内容**（原样显示 M3 给的字符串）。
func show_story(text: String) -> void:
	if not _built:
		build()
	if _text != null:
		_text.text = text
	visible = true


## 隐藏面板。
## 🔴 顺带**显式交还键盘焦点** —— 与 `DialoguePanel.set_target("")` 同一条约定：
##    焦点若被本面板的关闭按钮持有，不释放的话世界收不到键盘（W-C54 的第二条通路）。
func hide_story() -> void:
	visible = false
	var vp: Viewport = get_viewport()
	if vp != null:
		vp.gui_release_focus()


func _on_close_pressed() -> void:
	hide_story()


# ============================================================
# 验收接口
# ============================================================

func is_built() -> bool:
	return _built


## 面板是否可见（起始隐藏 / show / hide 三态都由它反映）
func is_story_visible() -> bool:
	return _panel != null and _panel.is_visible_in_tree()


func panel_node() -> PanelContainer:
	return _panel


func title_node() -> Label:
	return _title_label


func scroll_node() -> ScrollContainer:
	return _scroll


func text_node() -> RichTextLabel:
	return _text


func close_node() -> Button:
	return _close_button


## 面板底板的鼠标过滤模式（验收用：必须**不是** STOP，否则吃掉点击）
func panel_mouse_filter() -> int:
	return _panel.mouse_filter if _panel != null else -1


## 当前正文（验收用）
func story_text() -> String:
	return _text.text if _text != null else ""
