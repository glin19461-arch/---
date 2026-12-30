## M4 表现层 —— HUD（时间 / 今日 / 离线 / **小地图**）
##
## 🔴 归属模块：M4（表现层）
##
## 职责：把快照里的「时间 / 每日信息 / 地点 / 居民位置」显示在屏幕**左上角**的半透明底板上。
##
## 🔴 **W-C76（2026-10-12 用户裁定）改版**：左上角原来是「时间 / 今日 / 离线 / **居民列表**」
##    四行文字（"某某 @ 某地" × 10 行），现**整体换成小地图** ——
##      · **删**：居民列表那一大块文字（用户："关于人物还有一堆的文本框"）
##      · **加**：小地图（镇子轮廓 + 地点 + 居民点 + 玩家点）+ **地图下方的 `−`/`＋` 缩放按钮**
##      · **留**：时间（顶部一行小字）/ 今日（底部一行小字）/ 离线（小角标）—— 见 §"信息去哪了"
##    ⚠️ 为什么必须做：同批**删掉了 `WHOLE_TOWN`（全镇俯瞰）** ⇒ 小地图成为**唯一能看全局**处。
##
## 🔴 信息去哪了（用户没明确说，M0 按"看时间是这个游戏的基本需要"保留为紧凑小字）：
##      · 时间 = 面板**顶部**一行（`TIME_NODE`）；
##      · 今日 = 面板**底部**一行（`TODAY_NODE`，字号最小）；
##      · 离线 = 紧随今日的一行暗色标记（`OFFLINE_NODE`）。
##    要"纯地图"的话，把这三行 `visible = false` 即可，数据层不受影响。
##
## 三条设计铁律（承自第 1 步 + 第 2 步裁决）：
##   1. **只读快照** —— `apply_snapshot()` 是唯一数据入口，绝不反向改世界。
##   2. **不起 Timer** —— 刷新跟着 TownView 的 `_refresh()`（挂 `tick_advanced`）。
##   3. **不基于 `residents[].thinking` 做任何显示** —— 见原位注释。
##
## 🔴 关于「今日」栏的语义（主对话第 2 步裁决明文）：
##    `daily_seed` 有 5 类，**只有 weather 是天气** ⇒ 本栏**不叫「天气」**，叫「今日」。
##
## 🔴 样式的颜色/字号/内边距一律走 `PresentationConfig` 常量，本文件不写字面量。
class_name Hud
extends CanvasLayer


## 🔴 W-C76b：小地图下方的**缩放滑块** → 请求把视角切到第 `idx` 档（`ZOOM_LEVELS` 的下标）。
##    **本类不决定档位**（`TownView` 才知道 `ZOOM_LEVELS` 与钳位范围）。
signal zoom_index_requested(idx: int)


const PANEL_NODE := "HudPanel"
const BOX_NODE := "HudBox"
const TIME_NODE := "TimeLabel"
const TODAY_NODE := "TodayLabel"
const OFFLINE_NODE := "OfflineLabel"
## 🔴 W-C76：`ResidentListLabel` **已删除**（被小地图取代）；下面三个是新增节点名。
const MINIMAP_NODE := "Minimap"
## 🔴 W-C76b：`ZoomOutButton` / `ZoomInButton` **已删除**（用户：「我不想要按钮，而是可以滑动的设计」）
##    ⇒ 换成**一个滑块** + 一个倍率读数。
const ZOOM_SLIDER_NODE := "ZoomSlider"
const ZOOM_VALUE_NODE := "ZoomValueLabel"
## 🔴 W-C77h（2026-10-24 用户）：玩家移动**速度档**显示（小地图下方）。
const SPEED_VALUE_NODE := "SpeedValueLabel"
## 🔴 W-C86：世界时间倍速显示
const TIME_VALUE_NODE := "TimeScaleLabel"
## 🔴 W-C87：农事/经济操作的一句话反馈
const HINT_VALUE_NODE := "HintLabel"
## 🔴 W-C99：重要事件（居民死亡 / 受伤前兆）独立一行 —— 不再与操作反馈共用 HintLabel。
##    病根：种一下地，讣告就被"锄了一下地"擦掉。
const IMPORTANT_NODE := "ImportantLabel"
## 🔴 W-C78（P5）：经济行（钱 / 背包计数 / 当前工具）
const ECONOMY_NODE := "EconomyLabel"
## 🔴 W-C79（用户：「操作说明单独做个按钮」）：帮助按钮 + 面板
const HELP_BUTTON_NODE := "HelpButton"
const HELP_PANEL_NODE := "HelpPanel"
## 🔴 W-C80：全屏地图面板
const MAP_OVERLAY_NODE := "MapOverlay"


var _panel: PanelContainer = null
var _box: VBoxContainer = null
var _time_label: Label = null
var _today_label: Label = null
var _offline_label: Label = null
## 🔴 W-C76：小地图控件（`Minimap.gd`）
var _minimap: Control = null
## 🔴 W-C76b：缩放滑块 + 倍率读数
var _zoom_slider: HSlider = null
var _zoom_value_label: Label = null
## 🔴 W-C77h：速度档显示
var _speed_value_label: Label = null
## 🔴 W-C86：世界时间倍速显示
var _time_value_label: Label = null
## 🔴 W-C87：操作反馈
var _hint_label: Label = null
## 🔴 W-C99：重要事件独立行（只承载 die / accident_warning，见 on_event_committed）。
var _important_label: Label = null
## 🔴 W-C78：经济行
var _economy_label: Label = null
## 🔴 W-C79：帮助
var _help_button: Button = null
var _help_panel: PanelContainer = null
## 🔴 W-C80：全屏地图（点小地图 / M 键展开）
var _map_overlay: Control = null
## 回推档位时**抑制信号**（见 `set_zoom_index`）
var _suppress_zoom_signal: bool = false
## 🔴 W-C76：玩家位置（**不在快照 `residents` 里**）—— 由 `TownView` 每帧灌入
var _player_pos: Vector2 = Vector2.ZERO
var _has_player_pos: bool = false

var _built: bool = false
var _degraded: bool = false

## 当前显示内容（供验收读取，避免断言去翻节点树）
var _time_text: String = ""
var _today_text: String = ""
var _list_text: String = ""
var _resident_names: Array[String] = []

## 上次的时间数据（speed 变化时要重算时间行文本）
var _day: int = -1
var _game_time: String = ""

## place_id → 地名索引（🔴 从**快照 places[]** 建，不读 config/places.json）
var _place_names: Dictionary = {}

var _offline: bool = false
var _speed: int = 1


# ============================================================
# 构建
# ============================================================

## 建节点树。幂等 —— 重复调用无副作用。
func build() -> void:
	if _built:
		return
	_built = true

	_panel = PanelContainer.new()
	_panel.name = PANEL_NODE
	_panel.custom_minimum_size = Vector2(PresentationConfig.HUD_PANEL_WIDTH, 0.0)
	_panel.add_theme_stylebox_override("panel", _make_panel_style())
	# 🔴 补正（第 2 轮 · 与对话面板 P1-1 **同源**）：底板**不吃鼠标事件**。
	#    居民点选在 `TownView._unhandled_input`；GUI 一旦消费事件，`_unhandled_input` 就收不到。
	#    HUD 底板是 `PanelContainer` ⇒ 默认 `MOUSE_FILTER_STOP`（实测），
	#    且子树里**没有**任何 STOP 子控件 ⇒ **吃点击的就是底板自己**。
	#    ⇒ 玩家把相机平移后，居民移进左上角 HUD 区域就会**点不到**。
	#    （"默认机位 × 6 档恰好 0 覆盖"是**巧合不是保证** —— 靠巧合成立的正确不算正确。）
	#    🔴 **W-C76 补正**：HUD 里**不再全是 Label** —— 小地图下方的 `−`/`＋` 是 `Button`。
	#       但**父级 IGNORE 不影响子控件**（`DialoguePanel` P1-1 同款）：按钮各自显式设 STOP
	#       ⇒ 「穿透底板、拦截按钮」两件事同时成立。小地图本身是只读的，显式设 IGNORE。
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE

	_box = VBoxContainer.new()
	_box.name = BOX_NODE
	_box.add_theme_constant_override("separation", PresentationConfig.HUD_LINE_SEPARATION)
	# 中间层容器也不吃点击（与对话面板 P1-1 同一处理）——
	# 显式写，免得"判据"依赖 Container 的引擎默认值（不同版本可能变）
	_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(_box)

	# ---- ① 时间（顶部一行）----
	_time_label = _make_label(TIME_NODE, PresentationConfig.HUD_FONT_SIZE_TITLE,
		PresentationConfig.HUD_TEXT_COLOR)
	_box.add_child(_time_label)

	# ---- ② 小地图（W-C76；取代原「居民列表」大块文字）----
	var minimap_script: GDScript = load("res://src/presentation/Minimap.gd")
	_minimap = Control.new()
	_minimap.name = MINIMAP_NODE
	if minimap_script != null:
		_minimap.set_script(minimap_script)
	_minimap.custom_minimum_size = Vector2(PresentationConfig.MINIMAP_WIDTH,
			PresentationConfig.MINIMAP_HEIGHT)
	# 只读控件、不吃鼠标（与底板 P1-1 同款）—— 否则会挡住底板上的点击穿透
	_minimap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(_minimap)

	# ---- ③ 地图下方的**缩放滑块**（🔴 用户 2026-10-12 第二轮：「我不想要按钮，而是可以滑动的设计」）----
	var zoom_row := HBoxContainer.new()
	zoom_row.name = "ZoomRow"
	zoom_row.add_theme_constant_override("separation", PresentationConfig.HUD_LINE_SEPARATION)
	zoom_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(zoom_row)

	_zoom_slider = HSlider.new()
	_zoom_slider.name = ZOOM_SLIDER_NODE
	# 🔴 范围直接取"玩家可调档位"常量 ⇒ UI 与 `TownView` 的钳位**同源**，
	#    不会出现"滑块能拖到某档、但接口把它钳回去"的错位。
	_zoom_slider.min_value = float(PresentationConfig.USER_ZOOM_MIN_INDEX)
	_zoom_slider.max_value = float(PresentationConfig.USER_ZOOM_MAX_INDEX)
	_zoom_slider.step = 1.0
	_zoom_slider.value = float(PresentationConfig.FOLLOW_ZOOM_INDEX)
	_zoom_slider.custom_minimum_size = Vector2(PresentationConfig.MINIMAP_SLIDER_WIDTH,
			PresentationConfig.MINIMAP_SLIDER_HEIGHT)
	# 🔴 显式写 STOP：滑块**必须**拦鼠标（否则拖不动，且会穿透到底板）。
	_zoom_slider.mouse_filter = Control.MOUSE_FILTER_STOP
	_zoom_slider.value_changed.connect(_on_zoom_slider_changed)
	zoom_row.add_child(_zoom_slider)

	_zoom_value_label = Label.new()
	_zoom_value_label.name = ZOOM_VALUE_NODE
	_zoom_value_label.custom_minimum_size = Vector2(PresentationConfig.MINIMAP_ZOOM_VALUE_WIDTH, 0.0)
	_zoom_value_label.add_theme_font_size_override("font_size", PresentationConfig.HUD_FONT_SIZE)
	_zoom_value_label.add_theme_color_override("font_color", PresentationConfig.HUD_DIM_TEXT_COLOR)
	_zoom_value_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	zoom_row.add_child(_zoom_value_label)
	_refresh_zoom_value()

	# ---- ③a2 时间倍速（🔴 W-C86：×1/×4/×16/暂停；与"移动速度"分开显示）----
	var time_row := HBoxContainer.new()
	time_row.name = "TimeRow"
	time_row.add_theme_constant_override("separation", PresentationConfig.HUD_LINE_SEPARATION)
	time_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(time_row)
	var time_prefix := Label.new()
	time_prefix.text = "时间："
	time_prefix.add_theme_font_size_override("font_size", PresentationConfig.HUD_FONT_SIZE)
	time_prefix.add_theme_color_override("font_color", PresentationConfig.HUD_TEXT_COLOR)
	time_prefix.mouse_filter = Control.MOUSE_FILTER_IGNORE
	time_row.add_child(time_prefix)
	_time_value_label = Label.new()
	_time_value_label.name = TIME_VALUE_NODE
	_time_value_label.text = "×1（T 切换 · 空格暂停）"
	_time_value_label.add_theme_font_size_override("font_size", PresentationConfig.HUD_FONT_SIZE)
	_time_value_label.add_theme_color_override("font_color", PresentationConfig.HUD_DIM_TEXT_COLOR)
	_time_value_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	time_row.add_child(_time_value_label)

	# ---- ③b 速度档（🔴 W-C77h：小地图下方，显示当前移动模式）----
	var speed_row := HBoxContainer.new()
	speed_row.name = "SpeedRow"
	speed_row.add_theme_constant_override("separation", PresentationConfig.HUD_LINE_SEPARATION)
	speed_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(speed_row)
	var speed_prefix := Label.new()
	speed_prefix.text = "速度："
	speed_prefix.add_theme_font_size_override("font_size", PresentationConfig.HUD_FONT_SIZE)
	speed_prefix.add_theme_color_override("font_color", PresentationConfig.HUD_TEXT_COLOR)
	speed_prefix.mouse_filter = Control.MOUSE_FILTER_IGNORE
	speed_row.add_child(speed_prefix)
	_speed_value_label = Label.new()
	_speed_value_label.name = SPEED_VALUE_NODE
	_speed_value_label.text = "行走（Q/E 切换）"
	_speed_value_label.add_theme_font_size_override("font_size", PresentationConfig.HUD_FONT_SIZE)
	_speed_value_label.add_theme_color_override("font_color", PresentationConfig.HUD_DIM_TEXT_COLOR)
	_speed_value_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	speed_row.add_child(_speed_value_label)

	# ---- ③b2 操作提示行（🔴 W-C87：失败必须说人话，别只 print）----
	_hint_label = _make_label(HINT_VALUE_NODE, PresentationConfig.HUD_FONT_SIZE,
		PresentationConfig.HUD_WARN_COLOR)
	_hint_label.text = ""
	_box.add_child(_hint_label)

	# ---- ③b3 重要事件行（🔴 W-C99：讣告/前兆独立显示，用同一个 WARN 警告色；
	#      与操作提示行**互不覆盖** —— 两行各写各的）----
	_important_label = _make_label(IMPORTANT_NODE, PresentationConfig.HUD_FONT_SIZE,
		PresentationConfig.HUD_WARN_COLOR)
	_important_label.text = ""
	_box.add_child(_important_label)

	# ---- ③c 经济行（🔴 W-C78：钱 / 背包 / 当前工具）----
	_economy_label = _make_label(ECONOMY_NODE, PresentationConfig.HUD_FONT_SIZE,
		PresentationConfig.HUD_DIM_TEXT_COLOR)
	_economy_label.text = "🪙 500 ｜ 工具：锄头"
	_box.add_child(_economy_label)

	# ---- ③d 操作说明按钮（🔴 W-C79：单独一个按钮，点了弹面板；H 键同效）----
	var help_row := HBoxContainer.new()
	help_row.name = "HelpRow"
	help_row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_box.add_child(help_row)
	_help_button = Button.new()
	_help_button.name = HELP_BUTTON_NODE
	_help_button.text = "操作说明（H）"
	_help_button.add_theme_font_size_override("font_size", PresentationConfig.HUD_FONT_SIZE)
	# 🔴 按钮**必须** STOP（否则点不到；与缩放滑块同款理由）
	_help_button.mouse_filter = Control.MOUSE_FILTER_STOP
	_help_button.pressed.connect(toggle_help)
	help_row.add_child(_help_button)

	# ---- ④ 今日（底部一行小字，字号最小）----
	_today_label = _make_label(TODAY_NODE, PresentationConfig.HUD_FONT_SIZE,
		PresentationConfig.HUD_TEXT_COLOR)
	_today_label.add_theme_font_size_override("font_size",
			maxi(10, PresentationConfig.HUD_FONT_SIZE - 2))
	_box.add_child(_today_label)

	# ---- ⑤ 离线角标 ----
	_offline_label = _make_label(OFFLINE_NODE, PresentationConfig.HUD_FONT_SIZE,
		PresentationConfig.HUD_DIM_TEXT_COLOR)
	_offline_label.text = PresentationConfig.HUD_OFFLINE_TEXT
	_offline_label.visible = false
	_box.add_child(_offline_label)

	add_child(_panel)
	_build_help_panel()
	_build_map_overlay()
	# 🔴 W-C80：点小地图 ⇒ 展开大地图
	if _minimap != null and _minimap.has_signal("map_clicked"):
		_minimap.connect("map_clicked", Callable(self, "open_map"))

	# 初始占位（尚未拿到快照）
	_time_text = PresentationConfig.HUD_TIME_PLACEHOLDER
	_today_text = PresentationConfig.HUD_TODAY_PLACEHOLDER
	_list_text = ""
	_time_label.text = _time_text
	_today_label.text = _today_text

	_anchor_top_left()


## 滑块拖动 → 请求换档。
## 🔴 `_suppress_zoom_signal`：`set_zoom_index()`（把档位回推 UI）会改 `value` ⇒ 触发 `value_changed`
##    ⇒ 若不放行会被当成"玩家拖动"再发一次信号（**回环**）。抑制标志让回推是**静默**的。
func _on_zoom_slider_changed(v: float) -> void:
	_refresh_zoom_value(v)
	if _suppress_zoom_signal:
		return
	zoom_index_requested.emit(int(round(v)))


## 刷新倍率读数（如 `2.0×`）。`v < 0` ⇒ 用滑块当前值。
func _refresh_zoom_value(v: float = -1.0) -> void:
	if _zoom_value_label == null or _zoom_slider == null:
		return
	var idx: int = int(round(v)) if v >= 0.0 else int(round(_zoom_slider.value))
	_set_zoom_value_text(idx)


## 把某个档位的倍率写进读数标签（越界档位**照样如实显示**）。
## 🔴 为什么单独拆出来：开屏那 2.5 秒档位是 `ZOOM_DEFAULT_INDEX`(0.2×)，**小于滑块下限** ⇒
##    滑块会被自身钳到下限，但**读数必须如实**（否则玩家看到"1.0×"而画面其实是 0.2×）。
func _set_zoom_value_text(idx: int) -> void:
	if _zoom_value_label == null:
		return
	var levels: Array = PresentationConfig.ZOOM_LEVELS
	if idx < 0 or idx >= levels.size():
		return
	_zoom_value_label.text = PresentationConfig.MINIMAP_ZOOM_VALUE_FORMAT % float(levels[idx])


## 🔴 W-C76b：**档位回推**（`TownView._apply_zoom_index()` 是唯一调用方）。
##    生产路径上"进开屏/接管镜头/拖滑块"都会改档 ⇒ 滑块必须跟着走，否则 UI 与画面不一致。
##    ⚠️ 开屏档（0.2×）**低于滑块下限** ⇒ 滑块被钳住、读数仍如实（见 `_set_zoom_value_text`）。
## 🔴 W-C77h：显示当前移动速度档（行走/快走/奔跑）。
## 🔴 W-C80：构建全屏地图（默认隐藏，点小地图 / M 键展开到屏幕正中央）。
func _build_map_overlay() -> void:
	var script_res: GDScript = load("res://src/presentation/MapOverlay.gd")
	_map_overlay = Control.new()
	_map_overlay.name = MAP_OVERLAY_NODE
	if script_res != null:
		_map_overlay.set_script(script_res)
	_map_overlay.visible = false
	add_child(_map_overlay)
	# 首次就把当前 model 灌进去（若已 apply 过）
	if _minimap != null and _minimap.has_method("places_model") and _map_overlay.has_method("apply_model"):
		_map_overlay.call("apply_model", _minimap.call("places_model"),
				_minimap.call("resident_points"), _world_px)


## 🔴 W-C80：展开大地图（屏幕正中央）。
func open_map() -> void:
	if _map_overlay == null:
		return
	# 🔴 Hud 是 CanvasLayer，没有 get_viewport_rect()；用视口可见矩形。
	var vp: Vector2 = get_viewport().get_visible_rect().size
	# 每次打开都重灌一次 model（居民点会动）
	if _minimap != null and _minimap.has_method("places_model"):
		_map_overlay.call("apply_model", _minimap.call("places_model"),
				_minimap.call("resident_points"), _world_px)
	_map_overlay.call("open_at", vp)


func close_map() -> void:
	if _map_overlay != null and _map_overlay.has_method("close"):
		_map_overlay.call("close")


func toggle_map() -> void:
	if is_map_visible():
		close_map()
	else:
		open_map()


func is_map_visible() -> bool:
	return _map_overlay != null and _map_overlay.visible


## 🔴 W-C79：构建帮助面板（默认隐藏）。放在 HUD 根（CanvasLayer）下、与 HUD 底板同级，
## 位置固定在屏幕左侧中上部（不随 HUD 面板高度变化）。
func _build_help_panel() -> void:
	_help_panel = PanelContainer.new()
	_help_panel.name = HELP_PANEL_NODE
	_help_panel.visible = false
	_help_panel.position = Vector2(24, 300)
	_help_panel.custom_minimum_size = Vector2(520, 340)
	_help_panel.mouse_filter = Control.MOUSE_FILTER_STOP  # 可见时挡住点击（防误触地块）
	var lbl := Label.new()
	lbl.name = "HelpText"
	lbl.text = PresentationConfig.HELP_TEXT
	lbl.add_theme_font_size_override("font_size", PresentationConfig.HUD_FONT_SIZE)
	lbl.add_theme_color_override("font_color", PresentationConfig.HUD_TEXT_COLOR)
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_help_panel.add_child(lbl)
	add_child(_help_panel)


## 🔴 W-C79：开关帮助面板（H 键 / 「?」按钮都走这里）。
func toggle_help() -> void:
	if _help_panel != null:
		_help_panel.visible = not _help_panel.visible


func is_help_visible() -> bool:
	return _help_panel != null and _help_panel.visible


func set_help_visible(v: bool) -> void:
	if _help_panel != null:
		_help_panel.visible = v


## 🔴 W-C78：经济行文本（钱 / 背包计数 / 当前工具）。
func set_economy_text(text: String) -> void:
	if _economy_label != null:
		_economy_label.text = text


## 🔴 W-C86：世界时间倍速文本（例 `×4（T 切换 · 空格暂停）` / `暂停（T 或空格继续）`）。
## 🔴 W-C87：操作反馈（空串 = 清空）。
func set_hint_text(label_text: String) -> void:
	if _hint_label != null:
		_hint_label.text = label_text


## 🔴 W-C99：重要事件行（居民死亡 / 受伤前兆）—— 独立于操作反馈，
##    不会被"锄了一下地"这类提示擦掉。空串 = 清空。
func set_important_text(label_text: String) -> void:
	if _important_label != null:
		_important_label.text = label_text


func set_time_scale_text(label_text: String) -> void:
	if _time_value_label != null:
		_time_value_label.text = label_text


func set_speed_mode(label_text: String) -> void:
	if _speed_value_label != null:
		_speed_value_label.text = label_text


func set_zoom_index(idx: int) -> void:
	if _zoom_slider == null:
		return
	_suppress_zoom_signal = true
	_zoom_slider.value = float(idx)
	_suppress_zoom_signal = false
	_set_zoom_value_text(idx)


func _make_panel_style() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = PresentationConfig.HUD_BG_COLOR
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


func _make_label(node_name: String, font_size: int, color: Color) -> Label:
	var l := Label.new()
	l.name = node_name
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", color)
	return l


## 底板锚定到屏幕**左上角**，尺寸取内容最小尺寸，向右下生长。
## 🔴 每次内容变化后都要重调 —— 内容高度变了，锚点偏移要跟着变。
func _anchor_top_left() -> void:
	if _panel == null:
		return
	_panel.set_anchors_and_offsets_preset(
		Control.PRESET_TOP_LEFT,
		Control.PRESET_MODE_MINSIZE,
		PresentationConfig.HUD_SCREEN_MARGIN)


# ============================================================
# 数据入口（唯一）
# ============================================================

## 用快照刷新 HUD。**只读** —— 不碰世界、不写文件。
func apply_snapshot(snap: Dictionary) -> void:
	if not _built:
		build()
	if _panel == null:
		return

	_degraded = false

	# --- 时间 ---
	var day_v: Variant = snap.get("day", null)
	var gt_v: Variant = snap.get("game_time", null)
	if day_v == null or gt_v == null or str(gt_v) == "":
		_day = -1
		_game_time = ""
		_degraded = true
	else:
		_day = int(day_v)
		_game_time = str(gt_v)
	_rebuild_time_text()

	# --- 今日（daily_seed）---
	_today_text = _format_today(snap.get("daily_seed", {}))
	_today_label.text = _today_text

	# --- 地名索引（🔴 从快照建立）---
	_place_names.clear()
	var places_v: Variant = snap.get("places", [])
	if places_v is Array:
		for p_v in (places_v as Array):
			if p_v is Dictionary:
				var pd: Dictionary = p_v
				var pid: String = str(pd.get("id", ""))
				if pid != "":
					_place_names[pid] = str(pd.get("name", ""))

	# --- 居民列表 ---
	# 🔴 **W-C76 保留**：这段解析**不再是"给文字框用"** —— 它的两个产物现在分别服务：
	#    · `_resident_names` / `_list_text` = **快照摘要**（验收读它，见 ⑤/⑥/⑦/⑬ 段）；
	#    · 与小地图**无关**（小地图读的是 `position` 像素，见 `Minimap.apply_model`）。
	#    ⚠️ 别因为"文字框删了"就把这段删掉 —— 验收的居民数一致性判据挂在这里。
	_resident_names.clear()
	var res_v: Variant = snap.get("residents", [])
	if res_v is Array:
		var lines: Array[String] = []
		for r_v in (res_v as Array):
			if not (r_v is Dictionary):
				continue
			var rd: Dictionary = r_v
			var nm: String = str(rd.get("name", ""))
			if nm == "":
				nm = PresentationConfig.HUD_UNKNOWN_RESIDENT
			_resident_names.append(nm)
			var loc_id: String = str(rd.get("location", ""))
			var loc_name: String = str(_place_names.get(loc_id, ""))
			if loc_name == "":
				loc_name = PresentationConfig.HUD_UNKNOWN_PLACE
			lines.append("%s @ %s" % [nm, loc_name])
		_list_text = "\n".join(lines)
	else:
		_degraded = true
		_list_text = ""

	# --- 🔴 W-C76：小地图模型（地点矩形 + 居民点）---
	if _minimap != null and _minimap.has_method("apply_model"):
		_minimap.call("apply_model", places_v, res_v, _world_px)
		# 🔴 W-C80：大地图吃**同一份** model（单一数据源，避免大小两图漂）
		# 🔴 W-C80b：**必须**用 `Minimap` 转换后的模型（rect=像素 Rect2）——
		#    直接喂原始快照（rect=格的数组）会让绘制期崩成黑屏（真机踩过）。
		if _map_overlay != null and _map_overlay.has_method("apply_model"):
			_map_overlay.call("apply_model", _minimap.call("places_model"),
					_minimap.call("resident_points"), _world_px)
	if _has_player_pos and _minimap != null and _minimap.has_method("set_player_position"):
		_minimap.call("set_player_position", _player_pos)
		if _map_overlay != null and _map_overlay.has_method("set_player_position"):
			_map_overlay.call("set_player_position", _player_pos, true)

	# 内容高度可能变了 → 重算锚点偏移
	_anchor_top_left()


## 主地图尺寸（像素）—— 小地图的映射基准。由 `TownView` 在灌快照前设一次。
var _world_px: Vector2 = Vector2.ZERO


## 设置主地图尺寸（小地图映射基准；下一帧 `apply_snapshot` 生效）。
## 由 `TownView._refresh()` 在 `apply_snapshot()` **之前**调用（那时地图已就绪）。
func set_world_size_px(ws: Vector2) -> void:
	_world_px = ws


## 🔴 W-C76：玩家位置（**世界像素**）。由 `TownView._refresh()` 每帧灌入 ——
##    玩家**不在**快照 `residents` 里（它只在世界层的 `_player_position`，快照不导出）。
##    ⚠️ 本方法**只重绘小地图**，不重取快照：位置每帧都在动，而快照只在 tick 变。
func set_player_position(pos: Vector2) -> void:
	_player_pos = pos
	_has_player_pos = true
	if _minimap != null and _minimap.has_method("set_player_position"):
		_minimap.call("set_player_position", pos)
	# 🔴 W-C80d：大地图的「我」也要跟手（每帧灌入，不只 tick）
	if _map_overlay != null and _map_overlay.has_method("set_player_position"):
		_map_overlay.call("set_player_position", pos, true)


## 把 `daily_seed` 格式化成「今日」栏文本。
## 形如 `天气：今天下了一整天暴雨，路面全是积水。`
## 空种子 → 占位符（**绝不编造**）。
func _format_today(seed_v: Variant) -> String:
	if not (seed_v is Dictionary):
		return PresentationConfig.HUD_TODAY_PLACEHOLDER
	var sd: Dictionary = seed_v
	if sd.is_empty():
		return PresentationConfig.HUD_TODAY_PLACEHOLDER
	var desc: String = str(sd.get("desc", ""))
	if desc == "":
		return PresentationConfig.HUD_TODAY_PLACEHOLDER
	var cat: String = str(sd.get("category", ""))
	var prefix: String = PresentationConfig.seed_category_label(cat)
	if prefix == "":
		return desc
	return "%s：%s" % [prefix, desc]


func _rebuild_time_text() -> void:
	if _day < 0 or _game_time == "":
		_time_text = PresentationConfig.HUD_TIME_PLACEHOLDER
	else:
		var t: String = "第 %d 天 %s" % [_day, _game_time]
		if _speed == 0:
			t += "（%s）" % PresentationConfig.HUD_PAUSED_TEXT
		elif _speed != 1:
			t += "（×%d）" % _speed
		_time_text = t
	if _time_label != null:
		_time_label.text = _time_text


# ============================================================
# 世界信号回调（第 1 步 TownView 已预留这 4 个调用点，本步兑现）
# ============================================================

## v1 **不显示**事件流 —— 事件气泡属"对话 UI"（第 2 步之二）。
## 这里接住但不外显，避免同一件事被画两次。
##
## 🔴 W-C97（P8-S5）：**两件事必须让玩家看见**（零 token，只借 HUD 那一行提示）：
##   ① `population` 的 `die` —— 人没了，不能只写进事件日志；
##   ② `system` 的 `accident_warning` —— 死亡**前兆**，玩家得有机会知道"他伤得不轻"。
##   其余事件（arrive / leave / action …）一律不碰：S4 已有镇门表现，重复画等于两套口径。
func on_event_committed(event: Dictionary) -> void:
	var et := str(event.get("event_type", ""))
	var extra_v: Variant = event.get("extra", {})
	var extra: Dictionary = extra_v if extra_v is Dictionary else {}
	var kind := str(extra.get("kind", ""))
	if (et == "population" and kind == "die") or (et == "system" and kind == "accident_warning"):
		var text := str(event.get("content", ""))
		if text != "":
			# 🔴 W-C99：改写**重要事件行**（此前写 HintLabel，被下一次操作反馈擦掉）。
			set_important_text(text)


## 新的每日种子被注入 → 立即更新「今日」栏（不必等下一次 tick）。
func on_seed_injected(seed: Dictionary) -> void:
	_today_text = _format_today(seed)
	if _today_label != null:
		_today_label.text = _today_text


func on_offline_mode_changed(offline: bool) -> void:
	_offline = offline
	if _offline_label != null:
		_offline_label.visible = offline
	_anchor_top_left()


func on_speed_changed(speed: int) -> void:
	_speed = speed
	_rebuild_time_text()


# ============================================================
# 验收接口
# ============================================================

func time_text() -> String:
	return _time_text


func today_text() -> String:
	return _today_text


func list_text() -> String:
	return _list_text


func resident_names() -> Array[String]:
	return _resident_names.duplicate()


func is_degraded() -> bool:
	return _degraded


func is_built() -> bool:
	return _built


func panel_node() -> PanelContainer:
	return _panel


func label_node(node_name: String) -> Label:
	match node_name:
		TIME_NODE:
			return _time_label
		TODAY_NODE:
			return _today_label
		OFFLINE_NODE:
			return _offline_label
	return null


## 🔴 W-C76：小地图控件（`Minimap.gd`；未建出时 null）。
func minimap_node() -> Control:
	return _minimap


## 🔴 W-C76b：缩放滑块（`ZoomSlider`；未建出时 null）。
func zoom_slider_node() -> HSlider:
	return _zoom_slider


## 🔴 W-C76b：倍率读数文本（如 `2.0×`；未建出时空串）。
func zoom_value_text() -> String:
	return _zoom_value_label.text if _zoom_value_label != null else ""


## 🔴 W-C76：玩家点是否已灌入（验收用）。
func has_player_position() -> bool:
	return _has_player_pos
