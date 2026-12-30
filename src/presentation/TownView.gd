## M4 · 主控制器（组装全部表现层，订阅世界信号）
##
## 🔴 归属模块：M4（表现层）
##
## 职责：把 MapRenderer / ResidentLayer / Camera / HUD 组装起来，
##       订阅 `EventBus` 的世界信号，驱动画面刷新。
##
## ============================================================================
## 三条关键纪律（方案 §5）
## ============================================================================
##
## 【5.1】渲染永远从 snapshot 出发，不做本地状态机
##   本类**不缓存任何世界业务量** —— 每次刷新都重新 `world.get_world_snapshot()`。
##   维护的只有「显示用的插值位置」（在 ResidentView 里）与相机/UI 瞬时状态。
##
## 【5.2】一切刷新挂在 tick_advanced 上，不起 Timer 轮询
##   本文件**没有 Timer**，也没有 while 轮询。
##   `_process` 只做「插值」这件**帧驱动的视觉平滑**，不查世界、不做逻辑。
##   （插值必须逐帧，跟 tick 频率无关；这不是「轮询」—— 轮询是"定时去问状态变没变"。）
##
## 【5.3】玩家输入是「提交」，不是「执行」
##   本类只把玩家的话递给 `world.submit_player_input()`，**绝不自己造回应**。
##   回应要等 `AgentSource.agent_spoke` 回来才画。M3 未就位时画面是「哑」的 —— 这是预期。
##
## ============================================================================
## 世界引用从哪来
## ============================================================================
##
## 优先用世界单例 `GameState`（autoload，M2 实现）；若不存在（纯 headless 验收环境），
## 自己 new 一个 `MockWorldState` 顶上 —— 保证**零依赖可跑**。
## 两者都是 `IWorld`，对 M4 完全同构（契约的价值就在这）。
extends Node2D

const PauseMenu = preload("res://src/presentation/PausePanel.gd")


# ============================================================
# 玩家跟随相机（正式功能；出处 docs/流程/派单/M4-派单-甲跟随相机.md → docs/流程/派单/M4-派单-甲转正.md）
# ============================================================
#
# 🔴 转正说明（哪一半长期保留 / 哪一半将来会被替换）**写在 `PlayerAvatar.gd` 文件头**，
#    动这里之前先读那段。一句话：**相机那半是长期的**（两种模式 + 缩放 + 边界 + 平滑），
#    **「玩家坐标只活在表现层」那半是临时的**（P1「乙」会让玩家进 `GameState`）。
#
# 当前版本的已知边界：玩家位置只在本文件的一个 `Vector2` 里、
# 不进 `GameState`(M2)、不接事件流（⇒ **不涨 LLM 调用**）、
# 不做碰撞（可走穿地点），但**夹在地图边界内**（否则相机会露出地图外）。

## 相机语义（🔴 **W-C76 · 2026-10-12 用户裁定：删掉「不跟随」视角**）。
##
##   · 现在**只有一种**相机行为：**锚定玩家、每帧跟随**（贴近档 + 平滑）。
##   · 原 `WHOLE_TOWN`（全镇俯瞰 + 平移相机 + 6 档缩放）**已删除** ——
##     "看全局"改由**左上角小地图**承担（见 `Hud.gd` / `PresentationConfig.MINIMAP_*`），
##     以及开屏那 2.5 秒的"交代镜头"（`_begin_opening()`，不算可切换视角）。
##   · 缩放：玩家可用 **1.0×~4.0×**（`USER_ZOOM_MIN_INDEX..USER_ZOOM_MAX_INDEX`），
##     🔴 由**小地图下方的滑块**驱动（用户 2026-10-12 二轮：「我不想要按钮，而是可以滑动的设计」）
##        —— 见 `_set_user_zoom_index()` / `Hud.zoom_index_requested`。
##
## ⚠️ 保留枚举是为了让"当前是跟随视角"这件事有**语义化**的表达（`is_follow_mode()`），
##    不再有第二个值 —— 别再往这里加模式，用户要的就是"只有跟随"。
enum CamMode { FOLLOW_PLAYER }


## 🔴 是否在装配期间唤醒 `AgentRuntime`（真游戏 = `true`；验收 = `false`，安全默认）。
##    由 `scenes/TownView.tscn` 根节点**显式**设 `true` —— 见 `docs/装配缺口-裁决.md §4.1②`。
##
## 🔴 默认必须 `false`：M4 验收走 `load("TownView.gd")` 直接建节点（**不加载 `.tscn`**）
##    ⇒ 本标志位恒为默认值 ⇒ `AgentRuntime` 必然 inert。
##    否则验收会**替真游戏把 agent 启动起来**（还绑到真 `GameState` 而非 `MockWorldState`）
##    = 自我污染 + 每次跑验收都写 `data/logs/simulation.jsonl`（给别的模块制造假红）。
##
## 🔴 为什么是**静态标志位**，而不是运行时判 `SceneTree.current_scene == self`：
##    后者挂在**引擎时序**上（启动加载主场景 vs `change_scene_to_packed` 未必一致），
##    一旦不成立 ⇒ 居民继续哑且**没人会发现**（静默失败）。
##    标志位是静态属性、无时序依赖、一行可 `grep` 审计。
@export var auto_start_agents: bool = false


## 🔴 是否在唤醒 agent 后**同时接上 LLM**（= 开始花钱）。真游戏 = `true`（由
##    `scenes/TownView.tscn` 根节点覆盖）；验收 = `false`（安全默认）。
##
## 与 `auto_start_agents` 的**正交性**（选项 C，2026-10-05 M0 裁决 §2.4）：
##   · `auto_start_agents` = 建 agent / 订阅 tick（**不花钱**）
##   · `auto_enable_llm`    = 接 LLM 通道（**花钱**，默认关）
##   ⇒ 「让镇子活起来」与「让居民开始思考」各自一个**显式**开关，不再由同一个开关兼职。
##
## 🔴 现状毛病（本单要修的）：`auto_start_agents=true` 看起来像"让镇子活起来"，
##    **实际只让 agent 起来、不会思考** ⇒ 玩家的每句话在
##    `ResidentAgent._handle_dialogue_route()` 被静默丢弃（`llm_enabled == false`）。
##
## ⚠️ **生效前提**：本开关只在 `auto_start_agents` 也为 `true` 时起作用
##    （唤醒阶段之后才接 LLM；没 agent 就没有东西可接）。
##    ⇒ 它不是"能脱离 `auto_start_agents` 独立生效"的开关，而是**从属于唤醒的第二道闸**。
##    ⇒ 这也是**安全方向**：只拨 `auto_enable_llm` 不拨 `auto_start_agents` ⇒ 什么都不发生、零成本。
##
## 🔴 默认必须 `false`（同 `auto_start_agents` 的理由）：任何**不显式打开**它的装配
##    （验收、脚本探针）都保持**零 LLM 调用**。
@export var auto_enable_llm: bool = false
# 主菜单传入的本局外观；直接装配时保持默认。
var player_character_id: String = ""


## 世界引用（IWorld 的实现：GameState 或 MockWorldState）
var world: IWorld = null

## agent 接线点（M3 就位前的 Mock）
var agent_source: AgentSource = null

var _map: Node2D = null
var _residents: Node2D = null
var _camera: Camera2D = null
var _hud: CanvasLayer = null
var _dialogue: CanvasLayer = null
## 「小镇故事」面板（W-C17 · 第 20 日总结）。收 `event_committed` 的 `story` 事件即弹。
var _story: CanvasLayer = null
var _pause_menu: PauseMenu

## 当前被玩家选中的居民 id（"" = 未选中）
var _selected_id: String = ""

## 当前缩放档位下标（指向 ZOOM_LEVELS）
var _zoom_index: int = PresentationConfig.ZOOM_DEFAULT_INDEX
## 🔴🔴 W-C77h（2026-10-24 用户）：玩家移动**速度档**（0=行走 1=快走 2=奔跑）。
##    Q（前一档）/ E（后一档）切换；乘数乘在 `_player_world_speed_px()` 上 ⇒ 与 zoom 无关。
var _speed_index: int = 0
## 🔴 W-C86（B6 试玩 T1）：**世界时间倍速**状态（与上面的玩家移动档**无关**）。
##    为什么需要：首茬萝卜 6 个浇水日 ≈ 100.8 分钟现实 ⇒ 没倍速，农场闭环在真机验不了。
var _time_speed_index: int = 0
var _time_paused: bool = false
## 🔴 W-C78（P5）：当前工具（0=锄头 1=水壶 2=种子袋）
var _tool_index: int = 0
## 🔴 W-C79：自留地视觉层（FarmRenderer）
var _farm_renderer: Node2D = null

## 🔴 W-C110（#7）：高草丛状态 —— 玩家/居民上次所在的 32px 草格
##    （跨格才 `trigger_grass_rustle`，同格不重复触发；离草重置哨兵值）。
var _player_grass_cell: Vector2i = Vector2i(-9999, -9999)
var _resident_grass_cells: Dictionary = {}

## 最近一次快照（只在「本次 tick 的渲染」生命周期内有效，不作为跨帧权威缓存）
var _last_snapshot: Dictionary = {}

## 已刷新次数（验收用）
var _refresh_count: int = 0

## 是否已装配完成
var _assembled: bool = false

## 上一帧快照是否为空（降级态）
var _degraded: bool = false

## 玩家跟随相机的状态（正式功能）：
##   玩家化身节点 / 「家」（相机复位目标，开屏前的初始位）
## 🔴 **W-C76（2026-10-12）**：`_cam_mode` 字段**已删除** —— 只剩一种视角（跟随），
##    再存一个恒为 `FOLLOW_PLAYER` 的字段 = 死状态。`is_follow_mode()` 直接返 `true`。
var _player: Node2D = null
## 🔴 W-C108：屋顶/树冠遮挡层（z=2500，纯 _draw 零子节点）—— `_build_nodes` 里创建。
var _roof_layer: Node2D = null
var _home_camera_position: Vector2 = Vector2.ZERO

## 出生点是否已落定（W-C26）。两条件（尺寸就绪 + 有居民快照）都满足才置 true，**只落一次**。
var _home_position_armed: bool = false

## 开屏「全镇交代镜头」（W-C27，2026-10-04 用户裁定）。
## 🔴 出生点落定后，相机先在**全场档**（`ZOOM_DEFAULT_INDEX` = 0.2×）停
##    `PresentationConfig.OPENING_FULLVIEW_SECONDS` 秒，到点再换回 `FOLLOW_ZOOM_INDEX`（2.0×）。
## 🔴 为什么：2.0× 视野 640×360 px，居民相邻间距 449~1000 px ⇒ 开屏**必然**看不见人。
##    这不是"顺手加的运镜"，是"开屏看到居民"的唯一可行手段（明细见 M4-交付报告-出生点.md）。
## ⚠️ 开场期间**视角仍是跟随**，**只有档位是全场档** ——
##    这样"跟随"的语义不被破坏，㉒ 段断言照旧成立。
##    🔴 **W-C27c 改**：开场期的**相机目标**不再是玩家，而是 `_opening_anchor`
##       （= t=0 居民**包围盒中心**）—— 见 `_begin_opening()` / `_update_follow_camera()`。
##       旧口径（锚在玩家）在出生点南移后会把相机夹到 y 上限、视野上沿抬升 ⇒ 最北的居民出画
##       （真机实测：开屏只剩 9/10；根因与取舍见 `docs/模块报告/M4-交付报告-开场锚点.md`）。
## ⚠️ 相机的「首次锚定」动作（W-C22 引入）就发生在 `_begin_opening()` 里 ——
##    必须等出生点落定（否则玩家还停在临时位置、尺寸未就绪时甚至是 (0,0) ⇒ 相机会锚错地方）。
var _opening_started: bool = false
var _opening_active: bool = false
var _opening_left: float = 0.0
## 开场镜头锚点（W-C27c）= 出生点落定那一刻，快照里全体居民的**包围盒中心**（世界像素）。
## 🔴 与出生点 `_player.position` **不是同一个点**（t=0 实测相距 ≈ 1600 px）——
##    前者服务"开屏一眼看全镇"，后者服务"贴着某位居民降生"。
## 🔴 由 `_arm_home_position()` 在**同一份快照**上顺带存下，**不**在 `_begin_opening()` 里重算：
##    否则两份快照可能不是同一帧 ⇒ 锚点与验收侧的期望值对不上。
## ⚠️ `_opening_anchor_valid == false`（快照里没有 `bbox_center` 等退化情形）⇒ 回退用玩家位置。
var _opening_anchor: Vector2 = Vector2.ZERO
var _opening_anchor_valid: bool = false


func _ready() -> void:
	_init_race_trace()   # 🔴 M0 一次性排查钩子（默认关闭，见方法注释）—— 必须早于 assemble()
	assemble()


## 🔴 M0 · 一次性排查钩子：`QYZ_TRACE_RENDER=1` 时，把「世界层位置」与「渲染层插值状态」
##    逐帧/逐 tick 落盘到 `user://qyz_trace_render.jsonl`。
##
## 目的：判定用户报的「原地抖动」到底是——
##   ① 世界层 `state.position` 在相邻格之间反复改（⇒ 修 `IntentExecutor`）；还是
##   ② 世界层不动、渲染层插值在两点之间来回播（⇒ 修 `ResidentView`）。
##
## 🔴 **默认完全关闭**：不设环境变量 ⇒ 不建文件、不写一行、行为一字不变、零开销。
## 🔴 **只读**：只读状态 + 写文件，**不改任何游戏状态**。详见 `src/presentation/RaceTrace.gd`。
## ⚠️ 一次性工具，定位后应删。
func _init_race_trace() -> void:
	var rt: GDScript = _race_script()
	if rt != null and rt.enable():
		print("[TRACE] 渲染层 trace 已启用 → user://qyz_trace_render.jsonl（只盯 %s）"
				% rt.agent)


## 排查钩子脚本（静态：只懒加载一次）。
static var _race_script_cache: GDScript = null
static var _race_load_tried: bool = false


static func _race_script() -> GDScript:
	if not _race_load_tried:
		_race_load_tried = true
		_race_script_cache = load("res://src/presentation/RaceTrace.gd")
	return _race_script_cache


func _exit_tree() -> void:
	# 🔴 落盘 trace（若开着）；关着时是 no-op。
	var rt: GDScript = _race_script()
	if rt != null:
		rt.close()


# ============================================================
# 装配
# ============================================================

## 幂等装配。可被验收脚本在未挂场景树时手动调用（配合 add_child 已在树上时）。
##
## 🔴 **调用顺序写死**（`docs/流程/审批/M4-方案审批-第2步之三.md §5.1`）：
##    `_resolve_agent_source()` 必须排在 `_wire_signals()` **之前** ——
##    因为 `_wire_signals()` 末尾要 `_connect_once(agent_source, ...)`，那时 `agent_source` 必须已非空。
func assemble() -> void:
	if _assembled:
		return
	_assembled = true

	_resolve_world()
	_build_nodes()
	_resolve_agent_source()   # 🔴 必须在 _wire_signals() 之前（见上）
	_wire_signals()
	_refresh()


## 解析世界引用：优先 autoload 单例，否则自建 Mock。
func _resolve_world() -> void:
	if world != null:
		return
	# 通过全局名取 autoload（不在顶部 const 引用，避免脚本模式编译期炸）
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var gs: Node = null
	if tree != null and tree.root != null:
		gs = tree.root.get_node_or_null("GameState")
	if gs != null and gs is IWorld:
		world = gs
	else:
		# 降级：自建 Mock（纯 headless / 单测环境）
		var ms: GDScript = load("res://src/world/MockWorldState.gd")
		if ms != null:
			var m: IWorld = ms.new()
			world = m


## 解析 agent 接线点：注入优先 → 真源 `AgentRuntime` → 降级 `AgentSourceMock`。
##
## 🔴 照抄 `_resolve_world()` 的模式，**顶部零 `const` 引用 autoload**：
##    `AgentRuntime` 没有 `class_name`（autoload 名本身即全局标识符）⇒ 用全局名取会
##    在**脚本模式编译期**炸 `Identifier not found`（同 `_event_bus()` / `:90` 注释）。
##    所以一律 `Engine.get_main_loop()` → `tree.root.get_node_or_null("AgentRuntime")` → `call()`。
##
## 🔴 只经 `get_agents()`（M0 门面）拿 `IAgent` 集合。**本文件绝不出现 `AgentManager` 字样。**
func _resolve_agent_source() -> void:
	# 步骤 0：真游戏才唤醒（静态标志位判据，见 `auto_start_agents` 注释）。
	_maybe_autostart_agents()
	# 步骤 1：已注入（验收脚本注入 Mock 的路子）→ 直接用，不覆盖。
	if agent_source != null:
		return
	# 步骤 2：找真源 —— `/root/AgentRuntime` 存在且已有 agent ⇒ 用 AgentSourceLive。
	var agents: Array = _agent_runtime_agents()
	if not agents.is_empty():
		var live_src: GDScript = load("res://src/presentation/AgentSourceLive.gd")
		if live_src != null:
			var live: AgentSource = live_src.new()
			# 用 call() 而非直接调 —— 避免脚本模式静态解析问题（同 bind 内部）
			live.call("bind", agents)
			agent_source = live
			return
	# 步骤 3：降级 AgentSourceMock（headless / 单测环境照旧）。
	var mock_script: GDScript = load("res://src/presentation/AgentSourceMock.gd")
	if mock_script != null:
		agent_source = mock_script.new()


## 步骤 0：仅当 `auto_start_agents == true`（真游戏）才唤醒 `AgentRuntime`；
##          若 `auto_enable_llm` 也为 `true`，唤醒后**顺带接上 LLM**（= 开始花钱）。
## 🔴 「绑定 ≠ 启动」：`AgentRuntime._ready()` 刻意惰性，**必须显式 `start()`** 才建 agent。
## 🔴 「启动 ≠ 花钱」：`start()` 只建 agent / 订阅 tick；**接 LLM 是第二道显式闸门**
##    （`AgentRuntime.enable_llm()`）⇒ 只拨唤醒开关的路径（验收）保持**零 LLM 调用**。
##
## 🔴 **顺序是硬约束，不能写反**：`enable_llm()` 必须在 `start()` **之后**。
##    实读 `AgentManager` 核对过：`build()` 建完 agent 只挂 `cost_guard`，
##    **不会**把已存的 `_llm` 补挂到新 agent 上（`attach_llm()` 只遍历**当时已存在**的 agent）。
##    ⇒ 先 `enable_llm()` 再 `start()` ⇒ 新建的 agent 拿不到通道 ⇒ **静默零调用**
##      （而 `llm_auto_attach == true` 之类的外观断言照样绿）。
func _maybe_autostart_agents() -> void:
	if not auto_start_agents:
		return
	var rt: Node = _agent_runtime_node()
	if rt == null:
		return
	if rt.has_method("start"):
		rt.call("start")
	# 🔴 第二道闸：必须紧跟在 start() 之后（理由见上）。
	if auto_enable_llm and rt.has_method("enable_llm"):
		rt.call("enable_llm")


## 取 `/root/AgentRuntime` 节点（不存在 / 未挂树时返回 null）。**不引用其类名。**
func _agent_runtime_node() -> Node:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return null
	return tree.root.get_node_or_null("AgentRuntime")


## 取真源 agent 集合（元素为 `IAgent`）；`AgentRuntime` 不可用 / 未 start 时返回 `[]`。
func _agent_runtime_agents() -> Array:
	var rt: Node = _agent_runtime_node()
	if rt == null or not rt.has_method("get_agents"):
		return []
	var agents: Variant = rt.call("get_agents")
	if agents is Array:
		return agents
	return []


## 建节点树（若场景里已有同名子节点，复用它 —— 支持 .tscn 声明式 + 代码兜底两条路）
func _build_nodes() -> void:
	_camera = _ensure_child("Camera2D", "Camera2D") as Camera2D
	if _camera != null:
		_camera.enabled = true
		_apply_camera_limits()
		# 记下"全镇模式的家"（= `.tscn` 写的初始 position），
		# 供从跟随模式切回时复位。必须在任何改动 position 的代码之前取。
		_home_camera_position = _camera.position
		# 🔴 启动档位**不在这里写**（W-C27，2026-10-04 用户裁定）：
		#    启动档 = **开屏交代镜头档** = `ZOOM_DEFAULT_INDEX`（0.2× 全镇），
		#    由 `_begin_opening()` **唯一**写入 —— 它就在同一次 `assemble()` 里同步跑到
		#    （`assemble()`：`_build_nodes()` → … → `_refresh()` → `_arm_home_position()` → `_begin_opening()`），
		#    且发生在**首帧绘制之前**，所以不存在"闪一下默认档"。
		# 🔴 为什么把这里的写入**删掉**（RV 实测，别加回来）：
		#    原实现在此处也写了同一个档位 ⇒ 与 `_begin_opening()` 的写入**同值重复** ⇒
		#    「删掉 `_begin_opening()` 里的换档」曾**一条断言都不红**（零判别力，假绿）。
		#    两处写同一值 = 冗余写，留着只会掩盖破坏。
		# ⚠️ 代价：若世界**始终没有居民**（`_arm_home_position()` 永远不落点）⇒ `_begin_opening()`
		#    也不会跑 ⇒ 档位停在引擎默认 1.0×。那是**降级态**（`_degraded`）下的合理表现，
		#    比"断言零判别力"更可取。
		# 🔴 `.tscn` 里仍**不硬写** `zoom` —— 档位的唯一事实来源是 `PresentationConfig`。

	_map = _ensure_scripted_child("MapRenderer", "res://src/presentation/MapRenderer.gd")
	# 🔴 W-C79：自留地视觉层（soil/作物色块）。放在地图之上、居民之下。
	_farm_renderer = _ensure_scripted_child("FarmRenderer", "res://src/presentation/FarmRenderer.gd")
	# 🔴 W-C85：注入**同一个** world 引用（可能是 autoload，也可能是测试注入的 Mock）
	if _farm_renderer != null and world != null and _farm_renderer.has_method("bind_world"):
		_farm_renderer.call("bind_world", world)
	_residents = _ensure_scripted_child("ResidentLayer", "res://src/presentation/ResidentLayer.gd")
	_connect_once(_residents, "speech_started", _on_speech_started)

	# 玩家化身（正式功能；转正说明见 `PlayerAvatar.gd` 文件头）
	_player = _ensure_scripted_child("PlayerAvatar", "res://src/presentation/PlayerAvatar.gd")
	# 🔴 P1「乙」第 3 步：把世界层引用注入玩家 —— 从此**位置只从世界读、移动意图只往世界发**。
	#    （玩家坐标不再由本节点自己存；见 `PlayerAvatar.gd` 文件头「已交给世界层」段。）
	if _player != null and _player.has_method("set_world_ref"):
		_player.call("set_world_ref", world)
	if _player != null and not player_character_id.is_empty():
		_player.call("set_character_id", player_character_id)

	# 🔴 W-C108：屋顶遮挡层 —— 必须在 `_map` 之后创建；绑定后地图进入"分层模式"
	#    （建筑只画墙脚、树冠上交本层；关掉时 MapRenderer 仍画整楼，见其 split_roof_enabled）。
	_roof_layer = _ensure_scripted_child("BuildingRoofLayer",
			"res://src/presentation/BuildingRoofLayer.gd")
	if _roof_layer != null and _map != null:
		_roof_layer.call("bind_map", _map)
		_map.set("split_roof_enabled", true)

	_hud = _ensure_hud()
	_dialogue = _ensure_dialogue_panel()
	_story = _ensure_story_panel()


## 对话输入面板接线。与 `_ensure_hud()` 同一个理由：**不能用 `_ensure_scripted_child()`**
## （它返回 `Node2D` 且内部硬 new `Node2D`，拿不到 / 建不出 `CanvasLayer`，且失败得静默）。
## `DialogueLayer` 已在 `.tscn` 里声明为 `CanvasLayer`，直接取它 + 挂脚本。
func _ensure_dialogue_panel() -> CanvasLayer:
	var node: Node = get_node_or_null("DialogueLayer")
	if node == null:
		node = CanvasLayer.new()
		node.name = "DialogueLayer"
		add_child(node)
	if node.get_script() == null:
		var ds: GDScript = load("res://src/presentation/DialoguePanel.gd")
		if ds != null:
			node.set_script(ds)
	var panel: CanvasLayer = node as CanvasLayer
	if panel != null and panel.has_method("build"):
		panel.call("build")
		# 玩家按发送 → 原样透传给世界（**M4 不生成回应**）
		_connect_once(panel, "submit_requested", _on_dialogue_submit_requested)
	return panel


## 「小镇故事」面板接线（W-C17）。与 `_ensure_dialogue_panel()` 同一个模式与同一个坑：
## **不能用 `_ensure_scripted_child()`**（它返回 `Node2D`、内部硬 new `Node2D`，拿不到 / 建不出
## `CanvasLayer`，且失败静默）。`StoryLayer` 已在 `.tscn` 里声明为 `CanvasLayer`，直接取它 + 挂脚本。
## 🔴 本面板**没有独立信号要接** —— 它由 `_on_event_committed()` 在收到 `story` 事件时驱动
##    （事件经 `EventBus` 来，**从信号出发、不直调**）。
func _ensure_story_panel() -> CanvasLayer:
	var node: Node = get_node_or_null("StoryLayer")
	if node == null:
		node = CanvasLayer.new()
		node.name = "StoryLayer"
		add_child(node)
	if node.get_script() == null:
		var ss: GDScript = load("res://src/presentation/StoryPanel.gd")
		if ss != null:
			node.set_script(ss)
	var panel: CanvasLayer = node as CanvasLayer
	if panel != null and panel.has_method("build"):
		panel.call("build")
	return panel


## 缩放档位套用（**唯一改 zoom 的地方**）。🔴 `idx` 在这里**不钳到用户范围** ——
## 它同时服务**开屏特例档**（`ZOOM_DEFAULT_INDEX` = 0.2×，在用户范围之外）。
## 玩家拖**滑块**走的是 `_set_user_zoom_index()`（那才是钳位的地方）。
func _apply_zoom_index(idx: int) -> void:
	if _camera == null:
		return
	var levels: Array = PresentationConfig.ZOOM_LEVELS
	if levels.is_empty():
		return
	_zoom_index = clampi(idx, 0, levels.size() - 1)
	var z: float = float(levels[_zoom_index])
	_camera.zoom = Vector2(z, z)
	# 🔴 W-C76b：档位一变就回推给 HUD 的滑块（**这是唯一改 zoom 的地方** ⇒ 也只有这里需要推）。
	#    否则"进开屏/接管镜头"改了档而滑块还停在旧位置 ⇒ UI 与画面不一致。
	#    ⚠️ `_hud` 可能尚未建出（`_build_nodes` 期间的调用）⇒ 必须判空。
	_push_zoom_to_hud()


## 把当前档位回推给 HUD（滑块位置 + 倍率读数）。`_hud` 未就绪时静默跳过。
## 🔴 W-C77h：HUD 建好/重建后推一次当前速度档（与 _push_zoom_to_hud 同族）。
func _push_speed_to_hud() -> void:
	if _hud != null and _hud.has_method("set_speed_mode"):
		_hud.call("set_speed_mode",
				"%s（Q/E 切换）" % str(PresentationConfig.SPEED_MODE_LABELS[_speed_index]))


func _push_zoom_to_hud() -> void:
	if _hud == null or not _hud.has_method("set_zoom_index"):
		return
	_hud.call("set_zoom_index", _zoom_index)
	_push_speed_to_hud()
	_push_economy_to_hud()
	_push_time_scale_to_hud()   # 🔴 W-C86


## 🔴 **W-C76b 玩家缩放（唯一入口）**：把档位**钳在** `USER_ZOOM_MIN_INDEX..USER_ZOOM_MAX_INDEX` 后套用。
##
## 与 `_apply_zoom_index()` 的分工：那个是**裸原语**（含开屏特例档），本方法是**玩家路径**。
## 由小地图下方的**滑块**触发（`Hud.zoom_index_requested`）。
##
## 🔴 为什么还要钳一次（滑块本身已限范围）：滑块是 UI，**接口不能信 UI** ——
##    验收/将来的手柄/快捷键都可能直接调本方法；钳在这里 = 只有一处口径（RV-2 就是打这一处）。
func _set_user_zoom_index(idx: int) -> void:
	_apply_zoom_index(clampi(idx,
			PresentationConfig.USER_ZOOM_MIN_INDEX,
			PresentationConfig.USER_ZOOM_MAX_INDEX))


## 裸档位步进（**仅验收/调试用** —— 不钳用户范围，可越界到开屏档）。
## 🔴 生产代码**不许**调它：玩家路径一律走 `_set_user_zoom_index()`。
func _step_zoom(step: int) -> void:
	_apply_zoom_index(_zoom_index + step)


# ============================================================
# 玩家跟随相机（正式功能 · 🔴 W-C76 起是**唯一**的视角）
# ============================================================
# 见 docs/流程/派单/M4-派单-甲跟随相机.md / docs/流程/派单/M4-派单-甲转正.md。

## 显式接管镜头：套贴近档（`FOLLOW_ZOOM_INDEX`）+ **立即**对齐玩家 + 结束开屏交代阶段。
## 🔴 **W-C76 改名/收窄**：原 `set_camera_mode(FOLLOW_PLAYER)` ——
##    `WHOLE_TOWN` 已删除 ⇒ 只剩「进跟随」这一个动作，故直接命名为 `enter_follow_mode()`。
## 🔴 保留"结束开屏"这一句（W-C27）：**显式接管镜头 = 开场交代阶段到此为止**（幂等）。
##    验收 ㉑ 段靠它保证"进跟随之后读到的**一定**是 2.0× 档"，不依赖开场计时。
## ⚠️ 立即对齐（`delta <= 0`）= 不平滑 —— 断言要读到**确定值**，不能是平滑中间值。
func enter_follow_mode() -> void:
	_opening_started = true
	_opening_active = false
	_apply_zoom_index(PresentationConfig.FOLLOW_ZOOM_INDEX)
	_update_follow_camera(0.0)   # delta <= 0 ⇒ 立即对齐


## 是否处于跟随视角（🔴 W-C76 起**恒为 true** —— 只剩这一种视角）。
## 保留它是因为"当前镜头是不是跟着玩家"这个语义**在验收里被反复读**（㉒① / ㉔①③）。
## ⚠️ 别再让它有 `false` 的分支：那意味着"不跟随视角"又回来了，而用户要的是删掉它。
func is_follow_mode() -> bool:
	return true


## 移动玩家（世界像素）。🔴 与旧的 `pan_camera` **同一套折算**（屏幕速度 / zoom）。
##
## 🔴 P1「乙」第 3 步：本方法只负责算**位移量**；真正的写入是
##    `PlayerAvatar.move_by()` → `IWorld.set_player_position()` ——
##    **边界夹取在世界层**（表现层不再夹一次）。
## 🔴 W-C77h：切换移动速度档（d = +1 下一档 / -1 上一档；边界钳住）。
##    同步把当前模式推给 HUD（小地图下方的速度行）。
func _cycle_speed(d: int) -> void:
	var n: int = PresentationConfig.SPEED_MODE_MULTIPLIERS.size()
	_speed_index = clampi(_speed_index + d, 0, n - 1)
	if _hud != null and _hud.has_method("set_speed_mode"):
		_hud.call("set_speed_mode",
				"%s（Q/E 切换）" % str(PresentationConfig.SPEED_MODE_LABELS[_speed_index]))


func move_player(dir: Vector2, delta: float) -> void:
	if _player == null or dir == Vector2.ZERO:
		return
	# 键盘已按最近按键选轴；其它输入取主轴，同幅优先横向。
	if dir.x != 0.0 and dir.y != 0.0:
		dir = Vector2(dir.x, 0.0) if absf(dir.x) >= absf(dir.y) else Vector2(0.0, dir.y)
	# 🔴🔴 **W-C77g（用户 10-21）**：玩家**世界速度**恒定、且与 NPC 同款 —— **不再除以 zoom**。
	#    旧实现 `SPEED×delta/zoom` ⇒ **屏幕速度**恒定、地面速度随 zoom 变（zoom 2× 时地面速度减半）
	#    —— 用户实测"人物相对地面速度随视角变化"的根源。
	#    新口径：世界 px/s = NPC 行走速度（同一套换算：walk_speed ÷60 × 粒度/每tick现实秒
	#    × WorldClock.speed × 格像素）⇒ 无论 zoom 如何，玩家与 NPC 的地面速度**恒等**。
	var step: Vector2 = dir.normalized() * _player_world_speed_px() * delta 			* float(PresentationConfig.SPEED_MODE_MULTIPLIERS[_speed_index])
	# 🔴 W-C110（#7）：高草丛内移速 ×0.5（踏草滞重）；出草立即恢复 ×1.0 ——
	#    判据与渲染层同源 `MapRenderer.is_in_tall_grass`（补丁矩形 + 不在实体内）。
	if _map != null and _map.has_method("is_in_tall_grass") \
			and bool(_map.call("is_in_tall_grass", player_position())):
		step *= float(PresentationConfig.TALL_GRASS_SPEED_MULTIPLIER)
	# 🔴 W-C108 硬要求「任何情况下不重叠」：步进先过 `WorldObstacles.resolve_player_move`
	#    —— 静态墙脚实体（轴分离滑动）+ 全部居民足印（含传送重叠时的逃逸规则）。
	var cur_pos := player_position()
	var target := cur_pos + step
	if _map != null and _map.has_method("solid_rects_px"):
		var solids: Array = _map.call("solid_rects_px")
		target = WorldObstacles.resolve_player_move(
				cur_pos, step, solids, _resident_view_positions())
	_player.call("move_by", target - cur_pos)


## 玩家**世界速度**（px / 现实秒）= NPC 的行走速度（同一换算式，改一处两边同步）。
func _player_world_speed_px() -> float:
	var cells_per_game_min: float = WorldConfigLoader.as_float(
			WorldConfigLoader.load_world_config().get("walk_speed_cells_per_game_min", 0.0), 0.0)
	var cells_per_real_sec: float = cells_per_game_min / 60.0 			* float(WorldClock.tick_granularity_sec) / WorldClock.seconds_per_tick_reality() 			* float(WorldClock.speed)
	return cells_per_real_sec * float(world.get_tile_px())


## 每帧跟随（相机那半 = 长期保留；数据来源那半 = P1 再换，见 `PlayerAvatar.gd` 文件头）。
## 指数趋近（帧率无关）；目标位置**必须先过 `clamp_camera_position`** ——
## 否则玩家贴边时画面会露出地图外（派单 §1.2 明写）。
## ⚠️ `delta <= 0` 走"立即对齐"分支：切模式与验收都用它，**不依赖平滑中间值**。
## 🔴 **W-C27c**：**开场期**（`_opening_active`）目标改成**开场锚点**（居民包围盒中心），
##    不是玩家 —— 否则 `_begin_opening()` 写进去的锚点在**下一帧就被拉回玩家**，"锚点"名存实亡。
func _update_follow_camera(delta: float) -> void:
	if _camera == null or _player == null:
		return
	var want: Vector2 = _player.position
	if _opening_active and _opening_anchor_valid:
		want = _opening_anchor
	var target: Vector2 = clamp_camera_position(want, _viewport_size())
	if delta <= 0.0:
		_camera.position = target
		return
	var k: float = 1.0 - exp(-PresentationConfig.CAMERA_FOLLOW_RATE * delta)
	_camera.position = _camera.position.lerp(target, k)


## 🔴 P1「乙」第 3 步：让玩家从**世界状态**同步一次位置。
##    真正的"读"发生在 `PlayerAvatar.sync_from_world()` 内部（本方法只管**驱动时机** ——
##    验收脚本只驱动 `_view._process()`，不驱动子节点，所以时机必须由本类掌握）。
##
## ⚠️ 必须排在 `_update_follow_camera()` 与 `_begin_opening()` **之前** ——
##    那两处用 `_player.position` 当跟随目标 / 兜底锚点，晚一帧就会用到旧值。
func _sync_player_from_world() -> void:
	if _player == null or not _player.has_method("sync_from_world"):
		return
	_player.call("sync_from_world")


## 🔴 W-C105：把「该看谁」同步给居民层与玩家化身 ——
##    居民侧（对话双方互瞰 / 被选中者看玩家 / 气泡说话者看对象）在 `ResidentLayer.sync_dialogue_facing`；
##    玩家侧：选中了一位居民 ⇒ 面向她；否则 ⇒ 回正面 idle。
##    ⚠️ `player_pos` 只在 `is_position_ready()` 时给（未落位 ⇒ null ⇒ 不瞎面向）。
func _sync_dialogue_facing() -> void:
	var ppos: Variant = null
	if _player != null and _player.has_method("is_position_ready"):
		if bool(_player.call("is_position_ready")):
			ppos = player_position()
	if _residents != null and _residents.has_method("sync_dialogue_facing"):
		_residents.call("sync_dialogue_facing", _selected_id, ppos)
	if _player != null and _player.has_method("set_facing_target"):
		if _selected_id != "" and _residents != null and _residents.has_method("view_of"):
			var sv: Node2D = _residents.call("view_of", _selected_id)
			_player.call("set_facing_target", sv.position if sv != null else null)
		else:
			_player.call("set_facing_target", null)


## 🔴 W-C110（#7）：高草丛每帧同步 —— 玩家与全部居民：
##    ① `set_in_tall_grass` 驱动半身草叶遮挡（Sprite2D 懒建，零常驻节点）；
##    ② 跨入新 32px 草格 ⇒ `trigger_grass_rustle`（同格不重复触发）；
##    ③ `tick_grass_fx(delta)` 推进/回收动画（MapRenderer 内无动画时零开销）。
##    ⚠️ `_map` 缺方法（老测试桩/降级）⇒ 整段跳过，不报错。
func _sync_tall_grass(delta: float) -> void:
	if _map == null or not (_map.has_method("is_in_tall_grass")
			and _map.has_method("trigger_grass_rustle")
			and _map.has_method("tick_grass_fx")):
		return
	# —— 玩家 ——
	if _player != null and _player.has_method("is_position_ready") \
			and bool(_player.call("is_position_ready")) \
			and _player.has_method("set_in_tall_grass"):
		var ppos := player_position()
		var in_g := bool(_map.call("is_in_tall_grass", ppos))
		_player.call("set_in_tall_grass", in_g)
		if in_g:
			var cell := Vector2i(int(floor(ppos.x / 32.0)), int(floor(ppos.y / 32.0)))
			if cell != _player_grass_cell:
				_player_grass_cell = cell
				_map.call("trigger_grass_rustle", ppos)
		else:
			_player_grass_cell = Vector2i(-9999, -9999)
	# —— 居民（NPC 走草同样没草 + 晃草；M2 寻路/速度不受影响，纯表现层）——
	if _residents != null and _residents.has_method("all_ids"):
		for rid in _residents.all_ids():
			var rv: Node2D = _residents.call("view_of", str(rid))
			if rv == null or not is_instance_valid(rv) \
					or not rv.has_method("set_in_tall_grass"):
				continue
			var rpos: Vector2 = rv.position
			var rin := bool(_map.call("is_in_tall_grass", rpos))
			rv.call("set_in_tall_grass", rin)
			var key := str(rid)
			if rin:
				var rcell := Vector2i(int(floor(rpos.x / 32.0)),
						int(floor(rpos.y / 32.0)))
				if _resident_grass_cells.get(key, Vector2i(-9999, -9999)) != rcell:
					_resident_grass_cells[key] = rcell
					_map.call("trigger_grass_rustle", rpos)
			else:
				_resident_grass_cells.erase(key)
	_map.call("tick_grass_fx", delta)


## 玩家化身节点（验收用；无玩家时 null）
func player_node() -> Node2D:
	return _player


## 屋顶/树冠遮挡层（验收用；未挂载时 null）
func roof_layer() -> Node2D:
	return _roof_layer


## 全部居民视图的世界像素位置（未就位/失效的跳过）。供碰撞与出生点避让共用。
func _resident_view_positions() -> Array:
	var out: Array = []
	if _residents != null and _residents.has_method("all_ids"):
		for rid in _residents.all_ids():
			var rv: Node2D = _residents.call("view_of", str(rid))
			if rv != null and is_instance_valid(rv):
				out.append(rv.position)
	return out


## pt 是否真的"被挡"：在任一实体的 char_half 外扩盒内，或在任一 NPC 的 48×40 足印盒内。
## （与 `WorldObstacles.resolve_player_move` 的碰撞几何逐字同口径 —— 不许用更宽的私货判据。）
func _pos_blocked(pt: Vector2, solids: Array, npcs: Array) -> bool:
	var ch := WorldObstacles.CHAR_HALF_PX
	for s in solids:
		var rr: Rect2 = (s as Rect2).grow_individual(ch.x, ch.y, ch.x, ch.y)
		if rr.has_point(pt):
			return true
	for q in npcs:
		if q is Vector2:
			var nr := Rect2(q - ch * 2.0, ch * 4.0)
			if nr.has_point(pt):
				return true
	return false


## 从 pt 出发按 16px 环确定性找最近的"不压实体 + 不贴 NPC"的点；找不到 ⇒ 原样返回。
func _nearest_clear_px(pt: Vector2, solids: Array, npcs: Array) -> Vector2:
	if not _pos_blocked(pt, solids, npcs):
		return pt
	for ring in range(1, 20):
		var rad := float(ring) * 16.0
		for i in 8:
			var a := TAU * float(i) / 8.0
			var cand := pt + Vector2(cos(a), sin(a)) * rad
			if not _pos_blocked(cand, solids, npcs):
				return cand
	return pt


## 玩家当前位置（世界像素；无玩家时 ZERO）。
##
## 🔴 **本方法返回的是"渲染出来的位置"**（= `_player.position`），**不是**世界状态的读接口 ——
##    这不是疏忽，是**判据需要**：E-1「世界状态里的玩家位置 == 渲染出的位置」必须**两边独立取值**
##    才有判别力。若这里改成读世界（`world.get_player_position()`），那条断言就退化成
##    "世界 vs 世界" = **恒真**（本项目明令禁止的假绿形态）。
##    世界状态的真值 ⇒ 用 `world.get_player_position()`（`world` 是 public 字段）。
func player_position() -> Vector2:
	if _player == null:
		return Vector2.ZERO
	return _player.position


## 地图像素尺寸（`MapRenderer` 是持有者）。未就绪时返回 ZERO。
func world_size_px() -> Vector2:
	if _map != null and _map.has_method("world_size_px"):
		return _map.world_size_px()
	return Vector2.ZERO


## 从快照算**出生点落点**（世界像素）—— **W-C27b**：`离质心最近的那位居民 + 朝质心退让`。
##
## 三步（改法见 `docs/流程/派单/M4-派单-出生点2.md §1`）：
##   ① 求全体居民位置的**质心**（均值）；
##   ② 取**离质心最近**的那位居民；
##   ③ 从那位居民**朝质心方向**退让 `PresentationConfig.HOME_OFFSET_PX` ⇒ 与居民**并排站**、不精确重合。
##
## 🔴 为什么不是"包围盒中心 / 质心 / 中位数中心"（W-C26 的旧算法）：2.0× 视野只有 **640×360 px**，
##    t=0 居民相邻间距 449~1000 px ⇒ **任何"中心"都必然落在人缝里 = 视野内 0 位**（逐个实测过，见
##    `PresentationConfig.OPENING_FULLVIEW_SECONDS` 的注释）。只有"贴着某位居民"才看得到人。
##
## 🔴 返回值 `{"has": bool, "center": Vector2, "bbox_center": Vector2}` —— **不要**拿
##    `center == Vector2.ZERO` 当"没有居民"的判据（(0,0) 也可能是合法落点 ⇒ 假红/假绿的温床）。
## 🔴 **W-C27c 新增键 `bbox_center`**（= 全体居民位置的**包围盒中心**）：它**只**服务
##    **开场镜头锚点**（见 `_arm_home_position` → `_opening_anchor` → `_begin_opening`）。
##    ⚠️ 它与 `center`（出生点）**是两个完全不同的量**，别混用：
##      · `center` = 贴着某位居民（出生点，W-C27b 定的）；`bbox_center` = 居民云的正中。
##      · 两者在 t=0 实测相距 ≈ 1600 px（`(2960,2768)` vs `(2962.99,4384.09)`）。
##    🔴 加这个键**没有动 `center` 的算法**（三步逐字保留）⇒ 派单 §2「不改出生点」成立；
##      证据：㉓⑧ 档位锁（出生点写死值）改动前后**同值**。
## 🔴 位置字段是**网格数组**，换算统一走 `PresentationConfig.grid_array_to_px`
##    （与 `ResidentLayer` 同一处口径，不在这里再写一遍换算）。
## 🔴 本函数是**落点的唯一算法来源** —— 验收侧 `verify_presentation_checks.gd` ㉓ 段刻意**不调它**、
##    自己独立复算一遍（"实现用错数据源/算错质心"才抓得到），另配 ㉓⑧ 档位锁防"两边同时错"。
func residents_center(snap: Dictionary) -> Dictionary:
	var out := {"has": false, "center": Vector2.ZERO, "bbox_center": Vector2.ZERO}
	var residents_raw: Variant = snap.get("residents", null)
	if not (residents_raw is Array) or (residents_raw as Array).is_empty():
		return out
	var pts: Array = []
	for r_v in (residents_raw as Array):
		if not (r_v is Dictionary):
			continue
		var rd: Dictionary = r_v
		var pos_v: Variant = rd.get("position", null)
		if not (pos_v is Array) or (pos_v as Array).size() < 2:
			continue   # 位置缺失 ⇒ 不计入（否则会被当成 (0,0) 拉到包围盒角上）
		pts.append(PresentationConfig.grid_array_to_px(pos_v))
	if pts.is_empty():
		return out

	# ① 质心（均值）+ **顺带**记包围盒（W-C27c：开场锚点要用它 —— 同一批 `pts` ⇒ 同一个时刻）
	# 🔴 「顺带」的含义：这一段**不参与** `center`（出生点）的计算 ⇒ 派单 §2「不改出生点算法」照旧成立。
	#    `bbox_center` 只服务**开场镜头锚点**（见 `_arm_home_position` / `_begin_opening`）。
	var sum := Vector2.ZERO
	var bb_min: Vector2 = pts[0]
	var bb_max: Vector2 = pts[0]
	for p_v in pts:
		var q: Vector2 = p_v
		sum += q
		bb_min.x = minf(bb_min.x, q.x)
		bb_min.y = minf(bb_min.y, q.y)
		bb_max.x = maxf(bb_max.x, q.x)
		bb_max.y = maxf(bb_max.y, q.y)
	var centroid: Vector2 = sum / float(pts.size())
	var bbox_center: Vector2 = (bb_min + bb_max) * 0.5

	# ② 离质心最近的那位居民（比较用**平方距离**：省开方，排序等价）
	var pick: Vector2 = pts[0]
	var pick_d2 := INF
	for p_v in pts:
		var p: Vector2 = p_v
		var d2: float = p.distance_squared_to(centroid)
		if d2 < pick_d2:
			pick_d2 = d2
			pick = p

	# ③ 朝质心方向退让 —— 方向而非固定轴：落点仍在居民包围盒内（凸性）⇒ 保证不比居民更靠外，
	#    不必依赖边界夹取把越界玩家拉回来（P1「乙」起夹取在世界层；拉回来可能正好压在居民身上）。
	var home: Vector2 = pick
	var offset: float = PresentationConfig.HOME_OFFSET_PX
	if pick_d2 > 0.0:
		var dist: float = sqrt(pick_d2)
		home = pick + (centroid - pick) / dist * minf(offset, dist)
	else:
		home = pick + Vector2(offset, 0.0)   # 退化：唯一居民正好落在质心上 ⇒ 用固定轴

	out["has"] = true
	out["center"] = home
	out["bbox_center"] = bbox_center
	return out


## 🔴 W-C26 出生点 arm：等「地图尺寸就绪」**且**「至少一份含居民的快照」两个条件都满足，
## 满足后**只落一次**（`_home_position_armed`），把出生点落点交给 `PlayerAvatar`。
##
## 为什么不能只等一个条件（派单 §1.1 的时序坑）：
##   · **快照先到**（还没有尺寸）⇒ 中心算得出来，但 `PlayerAvatar` 没有 `_world_size`、
##     夹不了边界；
##   · **尺寸先到**（还没有居民位置）⇒ 只能退回"地图中心" = **现状，问题依旧**。
## ⇒ 两条件都满足才落；未满足就**下一帧再试**（本方法在 `_refresh()` 里每帧都会跑）。
func _arm_home_position(snap: Dictionary) -> void:
	if _home_position_armed:
		return
	if world_size_px().x <= 0.0 or world_size_px().y <= 0.0:
		return   # 条件①未满足 ⇒ 下一帧再试
	var rc: Dictionary = residents_center(snap)
	if not bool(rc.get("has", false)):
		return   # 条件②未满足 ⇒ 下一帧再试（**不许**落"地图中心"就完事）
	_home_position_armed = true
	var home_pt: Vector2 = rc["center"]
	# 🔴 W-C108：出生点若**真的**压建筑实体或 NPC 足印 ⇒ 就近挪到干净位
	#    （判定与 `resolve_player_move` 同一份几何：实体外扩 char_half、NPC 48×40 盒）。
	if _map != null and _map.has_method("solid_rects_px"):
		var solids: Array = _map.call("solid_rects_px")
		var npcs := _resident_view_positions()
		if _pos_blocked(home_pt, solids, npcs):
			home_pt = _nearest_clear_px(home_pt, solids, npcs)
	if _player != null and _player.has_method("set_home_position"):
		_player.call("set_home_position", home_pt)
	# 🔴 W-C27c：在**同一份快照**上顺带记下**开场镜头锚点** = 全体居民的**包围盒中心**
	#    （与出生点 `rc["center"]` 是两个量 —— 见 `_opening_anchor` 的字段注释）。
	#    在这里存、由 `_begin_opening()` / `_update_follow_camera()` 用；中途**不再读快照**，
	#    避免"锚点与出生点来自不同帧"这种最难查的错位。
	var bc_v: Variant = rc.get("bbox_center", null)
	if bc_v is Vector2:
		_opening_anchor = bc_v
		_opening_anchor_valid = true


## 相机在场景里的**初始 position**（= `.tscn` 写的那个值，在 `_build_nodes()` 里、任何
## 改动 position 之前记下）。
## 🔴 **W-C76 起它的角色收窄**：原来还兼"从跟随切回全镇时的复位目标"，但 `WHOLE_TOWN`
##    已删除 ⇒ 现在它只是**一个只读参考点**（`.tscn` 与实际装配一致性核对用，见验收 ⑲h）。
##    ⚠️ 别再给它加"复位/回中"之类的用处 —— 相机已恒定跟随玩家，没有"回某处"这回事。
func home_camera_position() -> Vector2:
	return _home_camera_position


## 当前视口尺寸（headless 下也有值，取 viewport 的可见矩形）
func _viewport_size() -> Vector2:
	if is_inside_tree():
		var vp: Viewport = get_viewport()
		if vp != null:
			return vp.get_visible_rect().size
	return Vector2(1280, 720)


## HUD 接线。🔴 **不能用 `_ensure_scripted_child()`** —— 它有两个独立缺陷：
##   ① 返回类型是 `Node2D`，而 `CanvasLayer as Node2D` 恒为 null → 拿到 null；
##   ② 内部是 `Node2D.new()` 硬编码，**建不出 CanvasLayer**。
##   任一个都让 HUD 接不上，且**失败得静默**（不报错不崩，症状是"HUD 不显示"，
##   看起来像 UI bug，实际是类型转换失败）—— 属最难查的那类。
##
## 正解：`Hud` 节点已在 `.tscn` 里声明为 `CanvasLayer`，直接取它 + 挂脚本。
## 路径已由 `tests/tmp/probe_hud_path.gd` **实跑验证**（非推理）。
func _ensure_hud() -> CanvasLayer:
	var hud_node: Node = get_node_or_null("Hud")
	if hud_node == null:
		# 场景里没有 Hud 节点（理论上 .tscn 一定有）—— 兜底建一个
		hud_node = CanvasLayer.new()
		hud_node.name = "Hud"
		add_child(hud_node)
	# 挂脚本（.tscn 已挂则跳过 —— 两条路都通）
	if hud_node.get_script() == null:
		var hud_script: GDScript = load("res://src/presentation/Hud.gd")
		if hud_script != null:
			hud_node.set_script(hud_script)
	var hud: CanvasLayer = hud_node as CanvasLayer
	if hud != null and hud.has_method("build"):
		hud.call("build")
	# 🔴 W-C76b：小地图下方的**滑块**走**信号**回到本类 —— HUD 只发"玩家滑到了第几档"，
	#    由本类决定档位与钳位（`_set_user_zoom_index`）。HUD **不知道** `ZOOM_LEVELS` /
	#    档位下标与倍率的对应关系，避免"UI 层另存一份缩放逻辑"（两套口径 = 漂移源）。
	if hud != null and hud.has_signal("zoom_index_requested"):
		_connect_once(hud, "zoom_index_requested", _on_hud_zoom_index_requested)
	return hud


## 滑块 → 用户缩放（🔴 **钳位在 `USER_ZOOM_MIN_INDEX..USER_ZOOM_MAX_INDEX`**）。
## 来源见 `Hud.zoom_index_requested`。
func _on_hud_zoom_index_requested(idx: int) -> void:
	_set_user_zoom_index(idx)


## 给相机设地图边界（引擎级夹取：Camera2D 自己保证可视矩形不越出 limit 矩形）
##
## 为什么用 limit_* 而不是自己在 _process 里夹 position：
##   · limit_* 由引擎在绘制前统一夹取，`zoom` 变化时自动重算，不用手动同步
##   · 自己夹要处理"可视矩形比地图大"的退化情形（那时应居中而不是夹到某边），
##     引擎已经处理好了。手写只会引入分叉。
## 地图边界 = `MapRenderer.world_size_px()`（即 400×300 格 × tile_size）。
func _apply_camera_limits() -> void:
	if _camera == null or _map == null:
		return
	var ws: Vector2 = _map.world_size_px()
	if ws.x <= 0.0 or ws.y <= 0.0:
		# 地图尺寸还没就绪（降级快照）—— 不设 limit，避免把相机锁死在 0×0
		return
	_camera.limit_left = 0
	_camera.limit_top = 0
	_camera.limit_right = int(round(ws.x))
	_camera.limit_bottom = int(round(ws.y))
	_camera.limit_smoothed = false


## 供验收调用：把一个任意相机位置喂进夹取逻辑，返回夹取后的位置。
##
## 🔴 为什么需要它：Godot 的 limit_* 是**引擎在绘制阶段**生效的，
##    headless 下没有绘制阶段，`camera.global_position` 不会被引擎改写 ——
##    所以断言不能"设位置然后读回"，那读到的永远是原值（真机也不会通过）。
##    这里显式复算一遍引擎的夹取规则，让断言能验「规则本身」。
## 规则（与 Camera2D 的 limit 行为一致）：
##   可视半宽 = viewport/2/zoom；若地图比视口小 → 居中；否则夹到 [half, size-half]。
func clamp_camera_position(desired: Vector2, viewport_size: Vector2) -> Vector2:
	if _camera == null or _map == null:
		return desired
	var ws: Vector2 = _map.world_size_px()
	if ws.x <= 0.0 or ws.y <= 0.0:
		return desired
	var z: Vector2 = _camera.zoom
	if z.x <= 0.0 or z.y <= 0.0:
		z = Vector2.ONE
	var half: Vector2 = viewport_size / (2.0 * z)
	var out: Vector2 = desired
	# X 轴
	if ws.x >= half.x * 2.0:
		out.x = clampf(desired.x, half.x, ws.x - half.x)
	else:
		out.x = ws.x * 0.5
	# Y 轴
	if ws.y >= half.y * 2.0:
		out.y = clampf(desired.y, half.y, ws.y - half.y)
	else:
		out.y = ws.y * 0.5
	return out


func _ensure_child(child_name: String, node_type: String) -> Node:
	var existing: Node = get_node_or_null(child_name)
	if existing != null:
		return existing
	var n: Node = ClassDB.instantiate(node_type)
	if n == null:
		# 兜底：ClassDB 拿不到就手工 new（Camera2D 一定是内置类）
		match node_type:
			"Camera2D":
				n = Camera2D.new()
			_:
				n = Node2D.new()
	n.name = child_name
	add_child(n)
	return n


func _ensure_scripted_child(child_name: String, script_path: String) -> Node2D:
	var existing: Node = get_node_or_null(child_name)
	if existing != null:
		return existing as Node2D
	var script: GDScript = load(script_path)
	var n: Node2D = Node2D.new()
	if script != null:
		n.set_script(script)
	n.name = child_name
	add_child(n)
	return n


# ============================================================
# 信号接线
# ============================================================
#
# 🔴 统一订 `EventBus`，**不订 `GameState` 的同名信号**。
#    `src/autoload/EventBus.gd` 明文警告：同一个信号两边都订 → 回调跑两次，
#    症状是「偶尔多做一次」，不报错，属最难查的那类 bug。
#    验收里另有一条断言：这些信号在 EventBus 上的连接数 == 1。

func _wire_signals() -> void:
	var bus: Node = _event_bus()
	if bus == null:
		return
	_connect_once(bus, "tick_advanced", _on_tick_advanced)
	_connect_once(bus, "event_committed", _on_event_committed)
	_connect_once(bus, "seed_injected", _on_seed_injected)
	_connect_once(bus, "offline_mode_changed", _on_offline_mode_changed)
	_connect_once(bus, "speed_changed", _on_speed_changed)

	# agent 信号 —— 源已由 `_resolve_agent_source()` 在 `_wire_signals()` **之前**解析好
	# （真源 AgentSourceLive / 注入的 Mock / 降级 Mock）。🔴 本函数**不再自建源** ——
	# 否则 `_resolve_agent_source()` 的"步骤 1 注入优先"会被这段抢先塞一个 Mock 架空
	# （反向验证 RV-I 实测：把它留着，注入源/真源都会被这颗 Mock 顶掉）。
	if agent_source != null:
		_connect_once(agent_source, "agent_thinking", _on_agent_thinking)
		_connect_once(agent_source, "agent_spoke", _on_agent_spoke)


func _event_bus() -> Node:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return null
	return tree.root.get_node_or_null("EventBus")


## 只连一次（幂等）。重复装配不会导致回调跑两次。
func _connect_once(src: Object, sig: String, target: Callable) -> void:
	if src == null or not src.has_signal(sig):
		return
	if src.is_connected(sig, target):
		return
	src.connect(sig, target)


# ============================================================
# 刷新（唯一入口）
# ============================================================

## 从世界取一份**新的**快照，整份刷到画面上。
func _refresh() -> void:
	if world == null:
		_degraded = true
		return

	var snap: Dictionary = world.get_world_snapshot()
	_last_snapshot = snap
	_refresh_count += 1

	if _map != null and _map.has_method("apply_snapshot"):
		_map.apply_snapshot(snap)
		# 🔴 W-C108：屋顶项随快照重建 ⇒ 屋顶层同帧重绘（它读的是 _map.roof_draw_items()）
		if _roof_layer != null:
			_roof_layer.queue_redraw()
	if _residents != null and _residents.has_method("apply_snapshot"):
		_residents.apply_snapshot(snap)
	if _hud != null and _hud.has_method("apply_snapshot"):
		# 🔴 W-C76：小地图的映射基准是**主地图尺寸** —— 必须在 `apply_snapshot()` **之前**
		#    灌进去（`_map.apply_snapshot()` 刚跑完，此时尺寸已就绪）。
		if _hud.has_method("set_world_size_px"):
			_hud.call("set_world_size_px", world_size_px())
		_hud.call("apply_snapshot", snap)

	# 地图尺寸要等第一次 apply_snapshot 才就绪，所以这里补设一次相机边界。
	# （_build_nodes 时 _map 刚 new 出来，world_size_px() 可能还是 0×0。）
	_apply_camera_limits()
	# 🔴 W-C26 出生点：等「地图尺寸就绪」+「有至少一份含居民的快照」**两个条件**，只落一次。
	#    🔴 P1「乙」第 3 步起：落点是**写进世界状态**的（不再是直接设 `PlayerAvatar.position`），
	#       所以必须排在下一条"从世界读回"之前。
	_arm_home_position(snap)
	# 🔴 P1「乙」第 3 步：从世界状态读回玩家位置（读在 `PlayerAvatar.sync_from_world()` 内部）。
	#    ⚠️ 顺序写死：`_arm_home_position()` **之后**（落点要先进世界）、
	#       `_begin_opening()` **之前**（它用 `_player.position` 当锚点无效时的兜底）。
	_sync_player_from_world()
	# 🔴 W-C76：把玩家位置喂给小地图（**玩家不在快照 `residents` 里** —— 它只在世界层的
	#    `_player_position` 里，而快照不导出它）⇒ 由本类把**渲染用的那个位置**传下去。
	#    ⚠️ 必须在 `_sync_player_from_world()` **之后**：早一帧小地图上的人点就落旧位置。
	if _hud != null and _hud.has_method("set_player_position"):
		_hud.call("set_player_position", player_position())
	# 🔴 W-C27 开屏交代镜头：出生点落定后 → 先套**全场档** + 把相机锚到
	#    **t=0 居民包围盒中心**（W-C27c 改锚点；旧口径是"锚在玩家"），
	#    播 `OPENING_FULLVIEW_SECONDS` 秒再由 `_process()` 换回贴近档（平滑拉近）。
	#    ⚠️ 必须等出生点落定才对相机 —— 否则玩家还停在临时位置（尺寸未就绪时甚至 (0,0)）
	#       ⇒ 相机会对齐到**错的地方**（W-C22 那句"首次立即对齐"的判据就藏在这里，
	#         删掉本调用 ⇒ 相机停在「家」⇒ ㉒② 报红）。
	if _home_position_armed:
		_begin_opening()

	_degraded = (snap.is_empty()) or (not (snap.get("residents", []) is Array)) \
			or (snap.get("residents", []).size() == 0) and (snap.get("places", []).size() == 0)

	# 🔴 M0 · 一次性排查钩子：记**世界层**这一 tick 的位置（与渲染层 trace 对齐用）。
	_trace_world(snap)


## 🔴 M0 · 把世界层某一位居民这一 tick 的 `position`/`moving_to`/`location` 写一行。
##    只读、只在 `QYZ_TRACE_RENDER=1` 时写。详见 `_init_race_trace()`。
func _trace_world(snap: Dictionary) -> void:
	var rt: GDScript = _race_script()
	if rt == null or not rt.enabled:
		return
	var residents: Variant = snap.get("residents", [])
	if not (residents is Array):
		return
	for r in (residents as Array):
		if not (r is Dictionary):
			continue
		var rd: Dictionary = r
		if str(rd.get("id", "")) != rt.agent:
			continue
		# 🔴 snapshot 的 residents 条目里 `position`/`location` 是**顶层字段**
		#    （见 `GameState.get_world_snapshot():474-479`）—— **不在 `state` 子字典里**。
		#    而 `moving_to` / `busy_until_tick` **snapshot 里没有**（契约不要求），
		#    只能从 `GameState.get_resident()` 的内部 state 里另取。
		# 🔴 单位：`position` 是**格**（契约 `数据结构.md:67`）⇒ 命名用 `cx/cy`，别叫 px。
		var p: Variant = rd.get("position", [])
		var cx := -999.0
		var cy := -999.0
		if p is Array and (p as Array).size() >= 2:
			cx = float((p as Array)[0])
			cy = float((p as Array)[1])
		var moving_to := ""
		var busy_until := 0
		var inner: Dictionary = world.get_resident(rt.agent)   # 🔴 W-C89：走契约
		if not inner.is_empty():
			var ist: Variant = inner.get("state", {})
			if ist is Dictionary:
				moving_to = str((ist as Dictionary).get("moving_to", ""))
				busy_until = int((ist as Dictionary).get("busy_until_tick", 0))
		var tk := -1
		if WorldClock != null:
			tk = int(WorldClock.get_tick())
		rt.world(cx, cy, str(rd.get("location", "")), moving_to, busy_until, tk)
		return


# ============================================================
# 每帧（只做插值 —— 视觉平滑，不查世界、不做逻辑）
# ============================================================

func _process(delta: float) -> void:
	# 🔴 W-C44：居民插值参数是「本 tick 已过的现实时间比例 r」而不是 frame delta。
	#    取 r 的动作**集中在 TownView 一处**（表现层不自己算时间，见 ResidentView 注释）。
	if _residents != null and _residents.has_method("tick_interpolate"):
		_residents.tick_interpolate(_tick_fraction())
	if _residents != null and _residents.has_method("tick_ui"):
		_residents.tick_ui(delta)
	# 🔴 W-C53：选中期间**每帧**补请求"停住他"（易失语义 —— 只调一次他下一 tick 就走了）。
	_request_selected_stop()
	# 🔴 W-C54：有 GUI 焦点（对话输入框）时**不吃键盘移动**（输入框里打字 w/a/s/d 不该把人走起来）。
	# 🔴 W-C65：**有焦点期间每帧清空方向状态** —— 见 `_clear_move_direction()` 的长注释。
	#    一句话：#20「退出对话后人物不受控制往一个方向移动」的根因是「输入用了**无 release 语义**的
	#    物理键轮询」⇒ 残留（或丢失 release 的）按键会在守卫放开的**那一刻**驱动移动。
	#    有焦点时按下的键（含打字）一律**不可信**，故持续清空（含"守卫放开瞬间吃到残留按键"）。
	if _has_gui_focus():
		_clear_move_direction()
	else:
		_poll_pan_input(delta)
	# 🔴 W-C27 开屏交代镜头倒计时：到点换回贴近档（**只换档、不立即对齐** ——
	#    下面的 `_update_follow_camera()` 每帧平滑过去 ⇒ 视觉上是"拉近"而不是"跳一下"）。
	if _opening_active:
		_opening_left -= delta
		if _opening_left <= 0.0:
			_end_opening()
	# 🔴 P1「乙」第 3 步：每帧从世界状态刷新玩家位置。
	#    为什么每帧都要刷：世界状态可能被**外部**改动（别的模块 / 未来玩家逻辑）
	#    ⇒ 渲染必须跟着世界走，而不是"只在移动时更新自己"。
	#    ⚠️ 必须在 `_update_follow_camera()` **之前** —— 否则相机用的是上一帧的玩家位置。
	_sync_player_from_world()
	# 🔴 W-C105：每帧把「该看谁」同步给玩家与居民（对话互瞰 / 选中看玩家 / 气泡说话面向对象）。
	_sync_dialogue_facing()
	# 🔴 W-C110：高草丛 —— 半身遮挡 + 踩草动画 + rustle 触发（每帧驱动）。
	_sync_tall_grass(delta)
	_update_follow_camera(delta)


## 本 tick 已过的现实时间比例 `r ∈ [0,1]`，供居民线性插值用。
## 🔴 时间口径的唯一来源是 `WorldClock`（autoload）。取它走**全局名 + duck typing**
##    （同 `_resolve_world()` 的理由：脚本模式顶部零 `const` 引用 autoload，否则编译期炸）。
## 降级：`WorldClock` 不存在（纯单测 / 未注册）⇒ 返回 1.0 = 「直接落在目标点」，
##    **不做平滑也不报错**（宁可不动，不可乱动）。
func _tick_fraction() -> float:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return 1.0
	var clock: Node = tree.root.get_node_or_null("WorldClock")
	if clock == null:
		return 1.0
	var elapsed := 0.0
	if clock.has_method("pending_reality_seconds"):
		elapsed = float(clock.call("pending_reality_seconds"))
	var span := 0.0
	if clock.has_method("seconds_per_tick_reality"):
		span = float(clock.call("seconds_per_tick_reality"))
	if span <= 0.0:
		return 1.0
	return clampf(elapsed / span, 0.0, 1.0)


# ============================================================
# 开屏「全镇交代镜头」（W-C27）
# ============================================================

## 开始开屏交代阶段（幂等；只在出生点落定后调用一次）。
## 🔴 全程**视角仍是跟随** —— 只换档位，不动视角语义（见字段注释）。
## 🔴 **启动档（= 开场档 `ZOOM_DEFAULT_INDEX`）的唯一写入点就是这里** ——
##    `_build_nodes()` 特意**不再**写同一个值（同值重复写 ⇒ 断言零判别力，RV 实测过）。
func _begin_opening() -> void:
	if _opening_started:
		return
	_opening_started = true
	_opening_active = true
	_opening_left = PresentationConfig.OPENING_FULLVIEW_SECONDS
	_apply_zoom_index(PresentationConfig.ZOOM_DEFAULT_INDEX)
	# 开场就把相机锚到**开场锚点**（= t=0 居民包围盒中心，见 `_opening_anchor`）—— 不平滑，
	# 避免开屏那几帧从「家」飘过来（可见跳动）。
	# 🔴 在**全场档**下夹取：可视宽 == 地图宽（6400 == 6400）⇒ x 恒被夹到地图中心，
	#    这正是"全镇视角"应有的样子（整幅地图铺满屏宽）。
	# 🔴 **W-C27c 改锚点**（玩家 → 居民包围盒中心）：锚在玩家时，出生点一南移，0.2× 的 y 夹取
	#    区间（`[1800, 3000]`）就把相机顶到上限 3000 ⇒ 视野上沿 1200 ⇒ 最北的居民（y=1040）出画
	#    （真机实测：开屏 9/10）。锚点服务的是"开屏一眼看全镇"这个**目的**，
	#    而不是"玩家生在哪儿"这个**实现细节**。
	# ⚠️ `_opening_anchor_valid == false` 时回退玩家位置（保持旧行为的兜底）。
	if _camera != null and _player != null:
		var anchor: Vector2 = _opening_anchor if _opening_anchor_valid else _player.position
		_camera.position = clamp_camera_position(anchor, _viewport_size())


## 结束开屏交代阶段：只换回贴近档；相机交给每帧跟随逻辑平滑拉近。
func _end_opening() -> void:
	if not _opening_active:
		return
	_opening_active = false
	_apply_zoom_index(PresentationConfig.FOLLOW_ZOOM_INDEX)


## 开屏交代镜头是否仍在播（验收/调试用）。
func is_opening_active() -> bool:
	return _opening_active


# ============================================================
# 输入（相机 + 点击选人）
# ============================================================
#
# 🔴 分工纪律：`_unhandled_input` 只做「事件 → 意图」的转换，
#    一切**判定逻辑**放在可 headless 测的方法里（`pick_resident_at` / `zoom_in/out`）。
#    这样"不可 headless 测的部分"被压到最小 —— 只剩「坐标转换」这一句。

## 🔴 W-C54：当前是否有 GUI 控件持有**键盘焦点**（对话输入框 / 发送按钮 …）。
##
## 为什么需要：W-C54 时 `_poll_pan_input` 读的是 `Input.is_key_pressed()`（**全局轮询**，
## 完全不经过 GUI 焦点链）⇒「输入框有焦点时别走人」**没法靠事件冒泡实现**，只能在本判据处挡一刀。
## 🔴 W-C65 起方向改为**事件驱动**（`_move_keys_down`，见 `_poll_pan_input` 上方长注释）⇒
## 本判据的职责升级为「**有焦点 ⇒ 清空方向状态**」（`_process`：有焦点走 `_clear_move_direction()`，
## 否则走 `_poll_pan_input()`）—— 挡的仍是"有焦点时的按键"，但能覆盖 **release 丢失的残留键**。
##
## ⚠️ 无 viewport（纯单测 / 未入树）⇒ 返回 `false` = 保持旧行为（能动），**不做静默冻结**。
func _has_gui_focus() -> bool:
	var vp: Viewport = get_viewport()
	if vp == null:
		return false
	return vp.gui_get_focus_owner() != null


## 🔴 **W-C76（2026-10-12）：滚轮缩放已整个删除**（连同这里的 W-C52 / W-C54 两道闸）。
##
## 为什么删而不是留着：
##   · 用户明确要求「**不是滚轮，而是新增按钮**」调视角大小 ⇒ 缩放入口只剩小地图下方的 `−`/`＋`
##     （走 `_set_user_zoom_index()`，由 `Hud.zoom_index_requested` 触发）。
##   · 原 W-C52「跟随模式锁滚轮」闸的目的（别在跟随时缩到看不见人）**被新的显式范围取代**：
##     `USER_ZOOM_MIN_INDEX..USER_ZOOM_MAX_INDEX`（1.0×~4.0×）**在 API 层**就夹死了，
##     不再需要"事件链上的守卫"。
##   · 留着滚轮 = 两套口径（按钮钳位 / 滚轮另一套），是漂移源。
## ⚠️ `_has_gui_focus()` **保留** —— 方向键（`_poll_pan_input`）仍然要用它挡"输入框有焦点时的 WASD"。

# ============================================================
# 🔴 W-C65 · 移动方向的「事件驱动」状态（替代 `Input.is_key_pressed` 全局轮询）
# ============================================================
#
# 为什么必须换掉全局轮询（#20「退出对话后人物偶尔不受控制往一个方向移动，**且无法取消**」）：
#
#   `Input.is_key_pressed()` 读的是「物理键**当前**是否按下」，**没有 release 语义** ——
#   它只反映引擎 `Input` 单例的状态，而那个状态**只在收到 key-up 事件时才被清除**。
#   ⇒ 只要有一次 key-up 丢失（对话输入框 / 输入法吞键 / 应用失焦 alt-tab / 窗口切换），
#     该键就被**永久**当成"按着"。而 `_poll_pan_input` 的守卫 `_has_gui_focus()` 会在
#     **对话关闭的那一刻**由真变假 ⇒ 守卫放行 ⇒ **残留按键立刻驱动移动，松手也停不下来**。
#   （实测复现：`tests/tmp/wc65_probe.log` §SC2 —— 键按下 ⇒ 开对话（守卫挡住）⇒ 退对话 ⇒ 位移 (0,60)；
#     §SC4 —— 应用失焦后 `is_key_pressed` 仍为 true、人物继续移动。）
#
# ⇒ 正解 = 「输入是否生效，由**事件到达**决定，**不是**"物理键当前是否按着"」：
#   · `_input()` 记 key down / up 到 `_move_keys_down`，`_poll_pan_input` 只读这个状态；
#   · 在**两处主动清空**它（`_input` 收不到 release 时的兜底）：
#       ① `_has_gui_focus()` 为真期间**每帧清空**（见 `_process`）—— 需要**有状态可清**，
#          这正是本改动把方向"物化"成状态的原因；
#       ② `NOTIFICATION_APPLICATION_FOCUS_OUT`（应用失焦）。
#
# ⚠️ 为什么用 `_input` 而不是 `_unhandled_input`：`_input` 在 **GUI 之前**收到事件
#    ⇒ 对话输入框持有焦点时，"松开"仍能被记录（否则松开会被输入框吞掉 ⇒ 又留卡键）。
#    只**记录**、绝不 `set_input_as_handled()` ⇒ 不影响输入框打字。

## 玩家移动键（WASD + 方向键）。与 `_poll_pan_input` 的分流一一对应。
const MOVE_KEYCODES := [KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN, KEY_A, KEY_D, KEY_W, KEY_S]

## 🔴 W-C65：当前**真的按着**的移动键（keycode → true；由 `_input` 维护，**非轮询**）。
var _move_keys_down: Dictionary = {}
## 🔴 W-C105：移动键的**按下顺序**（最近按下的在末尾）—— 斜向时「最后按下的键赢」，
##    切掉 45° 对角（只走一个轴）。与 `_move_keys_down` 同生同死（press/release/clear 同步维护）。
var _move_key_order: Array[int] = []


## 🔴 W-C65：记录移动键的按下 / 松开（事件驱动）。
func _input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var k: InputEventKey = event
	if k.echo:
		return                      # 键重复只有 down、没有对应 up ⇒ 跳过，免得污染状态
	var code: int = k.keycode
	if code == 0:
		code = k.physical_keycode   # 某些平台 keycode 为 0 ⇒ 回落 physical
	if not MOVE_KEYCODES.has(code):
		return
	if k.pressed:
		_move_keys_down[code] = true
		# 🔴 W-C105：重复按下 ⇒ 挪到末尾（「最后按下」语义）；新键 ⇒ 追加
		_move_key_order.erase(code)
		_move_key_order.append(code)
	else:
		_move_keys_down.erase(code)
		_move_key_order.erase(code)


## 🔴 W-C65：清空移动方向状态（丢掉"没收到 release"的残留键）。
## 调用点：① `_process` 有 GUI 焦点时（每帧）② `_notification` 应用失焦时。
func _clear_move_direction() -> void:
	_move_keys_down.clear()
	_move_key_order.clear()          # 🔴 W-C105：顺序表与按下表同生命周期


## 🔴 W-C65：**应用级失焦**（alt-tab / 系统对话框）⇒ 系统可能丢掉 key-up ⇒ 清空，
## 防止"回到游戏后人物一直朝一个方向走、松手也停不下"（`Input` 单例自己**不清**键，已实测）。
## ⚠️ 输入法切换（窗口**仍聚焦**）**不触发**本通知 —— 那条路由 `_process` 的「有焦点期间每帧清空」兜底。
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_clear_move_direction()


## 某移动键当前是否**真的按着**（读事件驱动状态，**不读** `Input` 全局轮询）。
func _is_move_down(code: int) -> bool:
	return _move_keys_down.has(code)


## 🔴 W-C65：当前被记为"按下"的移动键数（验收 / 诊断用 —— 0 = 干净）。
func move_keys_down_count() -> int:
	return _move_keys_down.size()


## 键盘连续"移动"（每帧按**已记录的方向状态**推进 —— 按住才动，不能用单个 key 事件）。
##
## 🔴 W-C76：方向键**只有一种语义**了 —— 「**移动玩家**」。
##    原来的"按相机模式分流"（跟随=移动玩家 / 全镇=平移相机）随 `WHOLE_TOWN` 删除而消失。
## 🔴 W-C54：**调用点必须先过 `_has_gui_focus()`**（见 `_process`）—— 本方法自己不判焦点。
## 🔴 W-C65：方向来源是 `_move_keys_down`（**事件驱动**），**不再** `Input.is_key_pressed()`。
func _poll_pan_input(delta: float) -> void:
	if _camera == null:
		return
	# 🔴 W-C105：两轴各自合成（同轴相反键归零），**两轴都非零 ⇒ 斜向**。
	var hx := 0.0
	if _is_move_down(KEY_LEFT) or _is_move_down(KEY_A):
		hx -= 1.0
	if _is_move_down(KEY_RIGHT) or _is_move_down(KEY_D):
		hx += 1.0
	var vy := 0.0
	if _is_move_down(KEY_UP) or _is_move_down(KEY_W):
		vy -= 1.0
	if _is_move_down(KEY_DOWN) or _is_move_down(KEY_S):
		vy += 1.0
	var dir := Vector2.ZERO
	if hx != 0.0 and vy != 0.0:
		# 🔴 W-C105：**最后按下的键赢** —— 从 `_move_key_order` 末尾往回扫，
		#    先命中谁的轴就走谁（切掉 45° 对角 ⇒ 角色永远面朝四方向之一）。
		for i in range(_move_key_order.size() - 1, -1, -1):
			var code: int = _move_key_order[i]
			if [KEY_LEFT, KEY_RIGHT, KEY_A, KEY_D].has(code):
				dir = Vector2(hx, 0.0)
				break
			if [KEY_UP, KEY_DOWN, KEY_W, KEY_S].has(code):
				dir = Vector2(0.0, vy)
				break
		if dir == Vector2.ZERO:
			dir = Vector2(hx, 0.0)      # 兜底：顺序表异常 ⇒ 取水平轴
	else:
		dir = Vector2(hx, vy)
	if dir == Vector2.ZERO:
		return
	move_player(dir, delta)


func _open_pause_menu() -> void:
	_clear_move_direction()
	if _pause_menu == null:
		_pause_menu = PauseMenu.new()
		_pause_menu.name = "PauseMenu"
		add_child(_pause_menu)
	_pause_menu.open()


# 与画面叠放顺序一致，每次只处理一层。暂停面板在树暂停时自行处理按键。
func _close_top_layer() -> void:
	if _story != null and _story.call("is_story_visible"):
		_story.call("hide_story")
	elif _hud != null and _hud.call("is_map_visible"):
		_hud.call("close_map")
	elif _hud != null and _hud.call("is_help_visible"):
		_hud.call("set_help_visible", false)
		get_viewport().gui_release_focus()
	else:
		select_resident("")


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb: InputEventMouseButton = event
		if not mb.pressed:
			return
		# 🔴 W-C76：滚轮**不再**改缩放（用户要求改用按钮）⇒ 滚轮分支整段删除。
		if mb.button_index == MOUSE_BUTTON_LEFT:
			# 只做坐标转换 + 转发；判定在纯函数 pick_resident_at 里
			var world_pos: Vector2 = screen_to_world(mb.position)
			var hit := pick_resident_at(world_pos)
			if hit != "":
				select_resident(hit)
			else:
				# 🔴 W-C78（P5）：点空地 = 对地块执行当前工具
				_apply_tool_at(world_pos)
	elif event is InputEventKey:
		var k: InputEventKey = event
		# 🔴 W-C77h：Q/E 切换移动速度档（Q=前一档，E=后一档；在边界钳住不回绕）。
		if k.pressed and not k.echo and k.keycode == KEY_Q:
			_cycle_speed(-1)
		elif k.pressed and not k.echo and k.keycode == KEY_E:
			_cycle_speed(1)
		elif k.pressed and not k.echo and (k.keycode == KEY_1 or k.keycode == KEY_2 or k.keycode == KEY_3):
			# 🔴 W-C78：数字键切工具（1/2/3 = 锄头/水壶/种子袋）
			_tool_index = int(k.keycode) - int(KEY_1)
			_push_economy_to_hud()
		elif k.pressed and not k.echo and k.keycode == KEY_G:
			# 🔴 W-C82（P7 切片②）：把背包里第一个作物送 1 个给选中的居民
			_gift_selected()
		elif k.pressed and not k.echo and k.keycode == KEY_M:
			# 🔴 W-C80：M = 展开/收起全屏地图（点小地图同效）
			if _hud != null and _hud.has_method("toggle_map"):
				_hud.call("toggle_map")
		elif k.pressed and not k.echo and k.keycode == KEY_T:
			# 🔴 W-C86：T = 世界时间倍速循环（×1 → ×4 → ×16 → ×1）
			_cycle_time_speed()
		elif k.pressed and not k.echo and k.keycode == KEY_SPACE:
			# 🔴 W-C86：空格 = 暂停 / 继续（暂停时 T 也能继续）
			_toggle_time_pause()
		elif k.pressed and not k.echo and k.keycode == KEY_H:
			# 🔴 W-C79：操作说明面板（H 或 HUD 上的「?」按钮）
			if _hud != null and _hud.has_method("toggle_help"):
				_hud.call("toggle_help")
		elif k.pressed and not k.echo and k.keycode == KEY_F:
			# 🔴 W-C78：在杂货铺里按 F = 卖出全部作物
			if _player_place() == "shop":
				var r: Dictionary = world.sell_all_crops()
				print("[economy] 卖货：%d 件 / +%d 金（ok=%s）" % [int(r.get("count", 0)), int(r.get("money", 0)), str(r.get("ok", false))])
				_push_economy_to_hud()
		elif k.pressed and not k.echo and k.keycode == KEY_R:
			# 🔴 W-C78：在杂货铺里按 R = 买 5 包萝卜种子
			if _player_place() == "shop":
				var r2: Dictionary = world.buy_item("turnip_seed", 5)
				print("[economy] 买种：ok=%s err=%s 花费=%d" % [str(r2.get("ok", false)), str(r2.get("error", "")), int(r2.get("price", 0))])
				_push_economy_to_hud()
		elif k.pressed and not k.echo and k.keycode == KEY_P:
			var focus := get_viewport().gui_get_focus_owner()
			if not (focus is TextEdit or focus is LineEdit):
				get_viewport().set_input_as_handled()
				_open_pause_menu()
		elif k.pressed and not k.echo and k.keycode == KEY_ESCAPE:
			get_viewport().set_input_as_handled()
			_close_top_layer()


## 屏幕坐标 → 世界坐标（🔴 这是"不可 headless 测"的那一句，故单独一个方法）
func screen_to_world(screen_pos: Vector2) -> Vector2:
	if _camera == null:
		return screen_pos
	var vp: Vector2 = _viewport_size()
	# 相机可视矩形中心 = 相机位置；屏幕中心对应相机位置
	var z: Vector2 = _camera.zoom if _camera.zoom != Vector2.ZERO else Vector2.ONE
	return _camera.position + (screen_pos - vp * 0.5) / z


## 纯函数：世界坐标 → 居民 id（"" = 没点中）。
## **不掺任何转换逻辑** —— 转换在 screen_to_world，判定在 ResidentLayer.pick_resident_at。
func pick_resident_at(world_pos: Vector2) -> String:
	if _residents == null or not _residents.has_method("pick_resident_at"):
		return ""
	return str(_residents.pick_resident_at(world_pos))


## 选中一位居民（"" = 取消选中）。
func select_resident(agent_id: String) -> void:
	_selected_id = agent_id
	# 🔴 W-C53：选中某居民 ⇒ 请求世界层「本 tick 停住他」（`IWorld.request_resident_stop`，
	#    M2 已实现）。⚠️ 该接口是**易失**语义（标记只存活 1 个游戏 tick，M2 §1）⇒ **这里这一次
	#    只为"点下即停"**；**持续性由 `_request_selected_stop()` 每帧补请求**（见 `_process`）。
	#    ⚠️ `select_resident("")`（取消选中）**不调** —— 契约只规定"请求停"，没有"请求走"；
	#       停止请求后他自己接着走（**fail-open**，不会永久锁住 NPC）。
	if agent_id != "" and world != null:
		world.request_resident_stop(agent_id)
	if _residents != null and _residents.has_method("set_selected"):
		_residents.set_selected(agent_id)
	if _dialogue != null and _dialogue.has_method("set_target"):
		var nm: String = agent_id
		if agent_id != "" and _residents != null and _residents.has_method("view_of"):
			var v: Node2D = _residents.view_of(agent_id)
			if v != null and v.get("display_name") != null:
				nm = str(v.get("display_name"))
		_dialogue.call("set_target", agent_id, nm)


func selected_id() -> String:
	return _selected_id


## 🔴 W-C53：选中期间**每帧**请求世界层「停住他」。
##
## `IWorld.request_resident_stop()` 是**易失**语义 —— 标记只存活 **1 个游戏 tick**
## （M2 `IntentExecutor._stop_requests`，跑完即 `clear`）⇒ **只调一次他下一 tick 就走了**。
## 要「选中期间一直停」就必须**每帧补一次**（M2 报告 §1 的硬要求，派单 §1.3 的「甲」方案）。
##
## ⚠️ 世界层的 tick 频率**低于**渲染帧 ⇒ 每帧补请求能保证"每个 tick 至少被请求一次"。
## ⚠️ **fail-open**：漏调 / 崩溃 / 取消选中 ⇒ 他自己接着走（**不会永久锁住**）。
## 🔴 **本方法不判焦点** —— 有 GUI 焦点（在打字）时**照样**请求停（正确：你正在跟他说，
##    他当然该停）；焦点只挡**键盘移动**（`W-C54`），与"停"无关。
func _request_selected_stop() -> void:
	if _selected_id == "" or world == null:
		return
	world.request_resident_stop(_selected_id)


# ============================================================
# 世界信号回调
# ============================================================

func _on_speech_started(agent_id: String) -> void:
	if world != null:
		world.request_resident_stop(agent_id)


func _on_tick_advanced(_tick: int, _day: int, _game_seconds: int) -> void:
	# 🔴 唯一的刷新触发点。世界心跳一跳，画面就整份跟上。
	_refresh()
	# 停步请求只在下一 tick 生效，倍速一帧多 tick 也要逐次续。
	if world != null and _residents != null:
		for id in _residents.all_ids():
			var view: Node2D = _residents.view_of(id)
			if is_instance_valid(view) and view.is_speaking():
				world.request_resident_stop(id)


func _on_event_committed(event: Dictionary) -> void:
	# v1：气泡由 agent_spoke 驱动（见 _on_agent_spoke）。
	# event_committed 目前只记录，不外显 —— 避免同一句话被画两次。
	# （M2 的 talk_to 事件与 M3 的 agent_spoke 描述的是同一件事。）
	# 🔴 W-C17：**第 20 日「小镇故事」**作为 `event_type="story"` 的事件经此通路到达
	#    （M3 提交 → M2 `_commit_event` → EventBus 转发）。M4 只做「收到 story ⇒ 弹面板」，
	#    **不聚合、不判定天数** —— 所以这里只认事件类型，别的一概不碰。
	var et := str(event.get("event_type", ""))
	if et == "story":
		_show_story(str(event.get("content", "")))
	# 🔴 W-C105：`agent_spoke` **不带 target**（ResidentAgent 只发 content）—— NPC 对话/冲突
	#    的「谁对谁说」只能从这里的 EventRecord（actor/target 都已校验）拿。双向各记一次，
	#    双方都面向对方；player 侧由 sync_dialogue_facing 的 player_pos 分支处理，不记。
	if et == "dialogue" or et == "conflict":
		var actor := str(event.get("actor", ""))
		var target := str(event.get("target", ""))
		if _residents != null and _residents.has_method("record_speech_target"):
			if actor != "" and actor != ContractTypes.PLAYER_ID and target != "":
				_residents.call("record_speech_target", actor, target)
			if target != "" and target != ContractTypes.PLAYER_ID and actor != "":
				_residents.call("record_speech_target", target, actor)
	if _hud != null and _hud.has_method("on_event_committed"):
		_hud.on_event_committed(event)


## 把故事文本交给面板渲染（W-C17）。
## 🔴 单独抽一层：`_on_event_committed` 是**信号回调**（从信号出发），本方法只做转交 ——
##    这样反向验证"摘掉这一层调用 ⇒ 面板不出现"时，破坏点唯一、归因干净。
func _show_story(text: String) -> void:
	if _story != null and _story.has_method("show_story"):
		_story.call("show_story", text)


func _on_seed_injected(seed: Dictionary) -> void:
	if _hud != null and _hud.has_method("on_seed_injected"):
		_hud.on_seed_injected(seed)


func _on_offline_mode_changed(offline: bool) -> void:
	if _hud != null and _hud.has_method("on_offline_mode_changed"):
		_hud.on_offline_mode_changed(offline)


func _on_speed_changed(speed: int) -> void:
	if _hud != null and _hud.has_method("on_speed_changed"):
		_hud.on_speed_changed(speed)


func _on_agent_thinking(agent_id: String, thinking: bool) -> void:
	# 第 2 步之二兑现：把信号状态落到该居民头上（画在 ResidentView._draw()）。
	# 🔴 不读快照的 `thinking` 字段（恒 false），完全以此信号为准。
	if _residents != null and _residents.has_method("set_thinking"):
		_residents.set_thinking(agent_id, thinking)


func _on_agent_spoke(agent_id: String, event: Dictionary) -> void:
	# 🔴🔴 W-C77（改动 4 · L1）：**先算"这一下到底显示什么"** —— 台词 or 动作旁白注解。
	#    动机：玩家对居民说完话，居民可能**选了 `wait`（无视）而没有任何台词** ⇒
	#    以前屏幕**零变化** ⇒ 玩家分不清「他无视我」和「程序坏了」（真机实测）。
	#    ⇒ M3 现在对 T1 恒发一条（`content` 可能为空），由**本层**把 `action` 换成人话注解。
	var text: String = _spoke_display_text(event)
	if text == "":
		# 没有台词、也没有可注解的动作（未知 action）⇒ **不画**（不画空气泡）。
		# ⚠️ 这条不是"静默失败"：`action` 与注解表的一致性由验收**配置驱动守门**钉住。
		return
	var shown: Dictionary = event.duplicate()
	shown["action_note"] = str(event.get("content", "")).is_empty()
	shown["content"] = text
	# 第 2 步之二兑现：在该居民头顶弹气泡（打字机 + 生命周期由 SpeechBubble 自理）。
	if _residents != null and _residents.has_method("show_bubble"):
		_residents.show_bubble(agent_id, shown)
	# 🔴🔴 W-C75：气泡只活 6 秒 ⇒ **同时**往对话面板的记录区追加一行（可回看）。
	##   判据 `agent_id == _selected_id`：只记"我正对着说话的那个人"。
	##   ⚠️ 居民之间互相说话（李婶→老周）不会命中（我没选中他们）⇒ 不串进我的对话记录。
	if agent_id != "" and agent_id == _selected_id and _dialogue != null:
		_dialogue.call("append_line", _speaker_prefix_for(agent_id), text)


## 🔴 W-C77：**一次「居民回应」到底显示什么**（单一判据，气泡与记录区共用）。
##
##   · `content` 非空 ⇒ 就是那句话（原样）；
##   · `content` 为空 ⇒ 用 `action` 换**旁白注解**（如「（没接话）」）——「不想答」也要看得见；
##   · 两者都不成立 ⇒ 返回**空串**（调用方不画）。
##
## 🔴 注解文案**只在 `PresentationConfig.ACTION_NOTE_LABELS`** —— 本函数不做任何查表兜底文案，
##    否则"契约新增动作 → 此处静默编一句"就盖住了配置缺口。
static func _spoke_display_text(event: Dictionary) -> String:
	var content := str(event.get("content", ""))
	if content != "":
		return content
	return PresentationConfig.action_note_label(str(event.get("action", "")))


## 🔴 W-C75：记录区里居民那行的前缀（`老周：`）。取不到显示名时回落 id。
func _speaker_prefix_for(agent_id: String) -> String:
	var nm := agent_id
	if _residents != null and _residents.has_method("view_of"):
		var v: Node2D = _residents.view_of(agent_id)
		if v != null and v.get("display_name") != null:
			nm = str(v.get("display_name"))
	return PresentationConfig.DIALOGUE_LOG_OTHER_FORMAT % nm


## DialoguePanel 的 submit_requested → 透传给世界。
## 🔴 **逐字透传，不做任何 trim / 截断 / 过滤**（契约 §6.1）。
func _on_dialogue_submit_requested(target_agent_id: String, text: String) -> void:
	submit_player_dialogue(target_agent_id, text)


# ============================================================
# 玩家输入（提交，不是执行）
# ============================================================

## 提交玩家对话。**M4 不生成回应** —— 回应由 M3 决定，经 agent_spoke 回来才画。
func submit_player_dialogue(target_agent_id: String, text: String) -> void:
	if world == null:
		return
	world.submit_player_input({
		"type": "dialogue",
		"target_agent_id": target_agent_id,
		"text": text,   # 🔴 不做任何长度/内容限制（契约 §6）
	})


## 设置倍速（转交世界）
func request_speed(speed: int) -> void:
	if world == null:
		return
	world.set_speed(speed)


# ============================================================
# 验收用的查询接口
# ============================================================

func refresh_count() -> int:
	return _refresh_count


func last_snapshot() -> Dictionary:
	return _last_snapshot


func is_degraded() -> bool:
	return _degraded


func map_renderer() -> Node2D:
	return _map


func resident_layer() -> Node2D:
	return _residents


func camera_node() -> Camera2D:
	return _camera


## HUD 节点（验收用）。🔴 断言它 `is CanvasLayer` 且已挂脚本 ——
## 挡住"_ensure_scripted_child 拿到 null 却静默通过"那类失败。
func hud_node() -> CanvasLayer:
	return _hud


## 对话输入面板（验收用）。理由同 hud_node()。
func dialogue_node() -> CanvasLayer:
	return _dialogue


## 「小镇故事」面板（验收用）。理由同 hud_node()（W-C17）。
func story_node() -> CanvasLayer:
	return _story


## 当前缩放档位下标 / 档位值（验收用：证明启动真的套用了「当前模式的默认档」）。
func zoom_index() -> int:
	return _zoom_index


func zoom_level() -> float:
	if _camera == null:
		return 0.0
	return _camera.zoom.x


## 手动触发一次刷新（验收用）
func force_refresh() -> void:
	_refresh()

## 🔴 W-C78（P5）：把屏幕点换算成格并执行当前工具。
## 只有 `farm_plot` 内会成功（M2 侧校验）；失败只打日志，不弹 UI。
func _apply_tool_at(world_pos: Vector2) -> void:
	var tile := Vector2i(int(floor(world_pos.x / float(world.get_tile_px()))),
			int(floor(world_pos.y / float(world.get_tile_px()))))
	var r: Dictionary = {}
	# 🔴 W-C79（用户：「收获没接」）：**点成熟作物 = 收获**，与当前工具无关。
	#    未成熟的作物落回工具逻辑（水壶照样能浇、锄头不动它）。
	var t0: Dictionary = world.get_tile(tile.x, tile.y)
	if str(t0.get("kind", "")) == ContractTypes.TILE_KIND_CROP:
		var hr: Dictionary = world.harvest_tile(tile.x, tile.y)
		if bool(hr.get("ok", false)):
			print("[harvest] (%d,%d) 收获 %s ×%d" % [tile.x, tile.y,
					str(hr.get("item", "")), int(hr.get("count", 0))])
			# 🔴 W-C87：收获是**最爽的一刻**，必须给可见反馈
			_show_hint("收了 %d 个%s" % [int(hr.get("count", 0)), _item_name(str(hr.get("item", "")))])
			_push_economy_to_hud()
			if _farm_renderer != null:
				_farm_renderer.call("sync")
			return
		# not_ready / dead ⇒ 继续走工具（浇死苗会返回 dead；锄头对 crop 不生效）
	match _tool_index:
		0:
			r = world.till_tile(tile.x, tile.y)
		1:
			r = world.water_tile(tile.x, tile.y)
		_:
			# 种子袋：背包里第一个有货的种子
			var seed_id := ""
			for item_id in world.get_player_inventory().keys():
				var d: Dictionary = world.get_item_def(str(item_id))
				if str(d.get("kind", "")) == "seed":
					seed_id = str(item_id)
					break
			if seed_id == "":
				r = {"ok": false, "error": "no_seed"}
			else:
				r = world.plant_tile(tile.x, tile.y, seed_id)
	print("[tool] %s @(%d,%d) ok=%s err=%s" % [
		str(PresentationConfig.TOOL_LABELS[_tool_index]), tile.x, tile.y,
		str(r.get("ok", false)), str(r.get("error", ""))])
	# 🔴 W-C87：**成功/失败都必须给一句话**（真机血案：失败时界面毫无反应，玩家只能猜）
	if bool(r.get("ok", false)):
		_show_hint(str(PresentationConfig.ACTION_HINT_OK[
				clampi(_tool_index, 0, PresentationConfig.ACTION_HINT_OK.size() - 1)]))
	else:
		var code := str(r.get("error", ""))
		_show_hint(str(PresentationConfig.ACTION_HINT_BY_ERROR.get(code,
				"没成功：%s" % code if code != "" else "没成功")))
	_push_economy_to_hud()
	if _farm_renderer != null:
		_farm_renderer.call("sync")


## 🔴 W-C87：把一句话推到 HUD 提示行（空串 = 清空）。
func _show_hint(text: String) -> void:
	if _hud != null and _hud.has_method("set_hint_text"):
		_hud.call("set_hint_text", text)


## 🔴 W-C87：物品 id → 显示名（取不到就退回 id，别显示空）。
func _item_name(item_id: String) -> String:
	var d: Dictionary = world.get_item_def(item_id)
	var nm := str(d.get("name", ""))
	return nm if nm != "" else item_id


## 🔴 W-C82（P7 切片②）：送礼 —— 需先在场景里**点选一个居民**。
##   送的是背包里第一种作物，1 个；亲密度数值不在这里改（由 LLM 之后判断）。
func _gift_selected() -> void:
	if _selected_id == "":
		print("[gift] 先点选一个居民，再按 G")
		return
	var item := world.first_crop_item()
	if item == "":
		print("[gift] 背包里没有作物（先去种一茬或买点）")
		return
	var r: Dictionary = world.gift_item(_selected_id, item)
	print("[gift] -> %s 送 %s ok=%s err=%s" % [_selected_id, item,
			str(r.get("ok", false)), str(r.get("error", ""))])
	_push_economy_to_hud()


## 🔴 W-C86：切到下一档世界时间倍速（暂停中 ⇒ 先恢复再不动档位）。
func _cycle_time_speed() -> void:
	var steps: Array = PresentationConfig.TIME_SPEED_STEPS
	if _time_paused:
		_time_paused = false
		_apply_time_speed(int(steps[_time_speed_index]))
		return
	_time_speed_index = (_time_speed_index + 1) % steps.size()
	_apply_time_speed(int(steps[_time_speed_index]))


## 🔴 W-C86：暂停 / 继续（0 = 暂停，由 `WorldClock.VALID_SPEEDS` 允许）。
func _toggle_time_pause() -> void:
	var steps: Array = PresentationConfig.TIME_SPEED_STEPS
	if _time_paused:
		_time_paused = false
		_apply_time_speed(int(steps[_time_speed_index]))
	else:
		_time_paused = true
		_apply_time_speed(0)


## 🔴 W-C86：真正下发到世界 + 刷 HUD（**唯一出口** —— 测试也只走这里）。
func _apply_time_speed(v: int) -> void:
	request_speed(v)
	_push_time_scale_to_hud()


## 🔴 W-C86：时间倍速文本推给 HUD（与"移动速度"分开显示，防用户混淆）。
func _push_time_scale_to_hud() -> void:
	if _hud == null or not _hud.has_method("set_time_scale_text"):
		return
	# 🔴 W-C89（B3 验收发现）：**以世界为准**，别读本地 index ——
	#    否则 `world_config.json` 的 default_speed≠1 时，HUD 会显示 ×1 而世界跑 ×16。
	var cur: int = world.get_speed() if world != null else 1
	if cur == 0:
		_hud.call("set_time_scale_text", "暂停（T 或空格继续）")
	else:
		_hud.call("set_time_scale_text", "×%d（T 切换 · 空格暂停）" % cur)


## 🔴 W-C78：玩家当前所在地点（用于 F/R 的店铺判定）。
func _player_place() -> String:
	var tp: Array = world.get_player_tile_pos()
	if tp.size() != 2:
		return ""
	# 🔴 W-C89（B3 验收发现）：必须走 `world`（可能是测试注入的 Mock），不能直连单例
	return world.get_place_at(Vector2i(int(tp[0]), int(tp[1])))


## 🔴 W-C78：经济行推送（钱 / 背包计数 / 当前工具）。
func _push_economy_to_hud() -> void:
	if _hud == null or not _hud.has_method("set_economy_text"):
		return
	var inv: Dictionary = world.get_player_inventory()
	var seeds := 0
	var crops := 0
	for item_id in inv.keys():
		var d: Dictionary = world.get_item_def(str(item_id))
		if str(d.get("kind", "")) == "seed":
			seeds += int(inv[item_id])
		elif str(d.get("kind", "")) == "crop":
			crops += int(inv[item_id])
	_hud.call("set_economy_text", "🪙 %d ｜ 种子 %d ｜ 作物 %d ｜ 工具：%s（1/2/3）" % [
		world.get_player_money(), seeds, crops,
		str(PresentationConfig.TOOL_LABELS[_tool_index])])

