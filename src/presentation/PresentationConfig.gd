## M4 · 表现层常量表
##
## 🔴 归属模块：M4（表现层）
##
## 为什么有这个文件：
##   1. **换算集中** —— 「格 → 像素」的换算只在本文件实现一处，
##      与 MANUAL.md 附录 C.1.1「换算集中，不得硬编码魔数」同一个精神。
##      其他表现层文件**不得**再写 `* 16` 这种字面量。
##   2. **验收引用常量而不是字面量** —— 断言里写 `PresentationConfig.MAX_FRAME_STEP_PX`
##      而不是 `32`。将来调参时，改一处、断言跟着走，不会「改了实现忘了改断言」。
##
## 注意：本文件**不读世界状态**（不引用 GameState / MockWorldState）。
##       它只提供常量与纯函数，可被任意表现层文件引用。
class_name PresentationConfig
extends RefCounted


# ============================================================
# 时间与坐标换算
# ============================================================

## 每格多少像素。**权威来源是 config/world_config.json 的 map.tile_size（当前 16）**。
## 🔴 这里写 16 是**兜底默认值**，不是硬编码 —— 见 `px_per_cell()` 会优先读配置。
##    本值仅在配置读不到时生效（零依赖可跑）。
const DEFAULT_TILE_SIZE := 16


## 读取每格像素数（优先配置，读不到用兜底）。
## 用静态缓存，避免每次调用都读盘。
static var _cached_tile_size: int = 0


static func px_per_cell() -> int:
	if _cached_tile_size > 0:
		return _cached_tile_size
	var tile: int = DEFAULT_TILE_SIZE
	# 局部加载，避免本文件顶部引用 autoload（脚本模式下 autoload 常量注册晚于编译）
	var loader_script: GDScript = load("res://src/world/WorldConfigLoader.gd")
	if loader_script != null:
		var wcfg: Dictionary = loader_script.load_world_config()
		var map_cfg: Dictionary = wcfg.get("map", {})
		if map_cfg is Dictionary and map_cfg.has("tile_size"):
			var v: Variant = map_cfg["tile_size"]
			if v is float or v is int:
				tile = int(v)
	if tile <= 0:
		tile = DEFAULT_TILE_SIZE
	_cached_tile_size = tile
	return _cached_tile_size


## 仅供验收使用：清掉缓存，强制下次重读配置
static func reset_cache() -> void:
	_cached_tile_size = 0


## 格坐标 → 像素坐标（Vector2）。**全项目唯一的换算点。**
static func grid_to_px(gx: float, gy: float) -> Vector2:
	var t := float(px_per_cell())
	return Vector2(gx * t, gy * t)


## 格坐标数组 [x, y] → Vector2（**单位仍是格，不换算像素**）。宽容非法输入（返回 ZERO，不崩）。
## 🔴 供"按格插值"的路径使用（W-C44）：与 `grid_array_to_px` 同一套校验，只是**不乘 tile**。
## ⚠️ 非法输入也返回 ZERO（与 `grid_array_to_px` 口径一致）。
static func cells_array_to_vec(arr: Variant) -> Vector2:
	if not (arr is Array) or (arr as Array).size() < 2:
		return Vector2.ZERO
	var a: Array = arr
	var xv: Variant = a[0]
	var yv: Variant = a[1]
	if not (xv is float or xv is int) or not (yv is float or yv is int):
		return Vector2.ZERO
	return Vector2(float(xv), float(yv))


## 格坐标数组 [x, y] → 像素坐标。宽容非法输入（返回 ZERO，不崩）。
static func grid_array_to_px(arr: Variant) -> Vector2:
	var c: Vector2 = cells_array_to_vec(arr)
	return grid_to_px(c.x, c.y)


## 地点 rect [x, y, w, h]（格）→ Rect2（像素）
static func grid_rect_to_px(rect_cells: Variant) -> Rect2:
	if not (rect_cells is Array) or (rect_cells as Array).size() < 4:
		return Rect2()
	var r: Array = rect_cells
	for i in range(4):
		var v: Variant = r[i]
		if not (v is float or v is int):
			return Rect2()
	return Rect2(
		grid_to_px(float(r[0]), float(r[1])),
		grid_to_px(float(r[2]), float(r[3]))
	)


# ============================================================
# 相机
# ============================================================

## 缩放档位。1.0 = 1 格 = tile_size 像素（即「原始大小」）。
## 0.5× 时全图 6400×4800 像素 == 3200×2400，仍大于视口 1280×720，
## 所以任何档位下都还有可平移空间，不会出现「缩到看不见」。
##
## 🔴 2026-10-02 加 0.3 档（用户裁决）→ 2026-10-04 再加 0.2 档（M5 铺量后）：
##    开局居民 5 → 10（config/agents_config.json），初始位置跨度随之扩大。
##    **t=0 口径**（config `initial_state.position`，即"开屏那一刻"）：
##      世界 px x ∈ [320, 5440] 跨度 **5120** ｜ y ∈ [928, 4432] 跨度 **3504**
##    ⇒ 一屏看全所需 `zoom`：
##      x 向 1280/5120 = 0.2500 ｜ y 向 720/3504 = **0.2055** ⇒ 取更小 = **0.2055**
##    ⇒ 0.3 / 0.25 **都看不全**（0.25 实测仍漏 7 人），**0.2 是第一个能看全 10 人的档**。
##    🔴 实测数据由**非 headless** 脚本产出（本结论依赖视口 1280×720；
##      headless 视口是 1280×1280，不能用来算这个）：
##      逐档实测越界人数 = 0.30 漏 9 人 / 0.25 漏 7 人 / **0.20 漏 0 人**
##      （探针已随交付清理；复现方式见 `docs/模块报告/M4-交付报告-C第4步外观同步.md §3`）。
##
##    ⚠️ 口径警告：居民会按 schedule 走动，**快照里的位置是活的**；
##      "开屏即看全"只对 **t=0**（initial_state）成立。别拿 tick 后的快照算跨度。
##
## 🔴 **W-C76b（2026-10-12 用户第二轮反馈）补 1.5 / 3.0 两档**：
##    用户反馈「（用按钮）**只有原生状态和放大状态两种**」⇒ 范围内原本只有
##    `1.0 / 2.0 / 4.0` 三档（且 2.0 是启动档 ⇒ 往上一跳就到 4.0，感觉只有"两档"）。
##    现补 `1.5`、`3.0` ⇒ **玩家可调范围**（下标 3~7）= `1.0 / 1.5 / 2.0 / 3.0 / 4.0` **五档**。
##    ⚠️ 只**加档、不改**既有档位的值 ⇒ 上面前 4 条判据（0.2 能看全 / 0.3 看不全 / 升序）全部照旧。
const ZOOM_LEVELS := [0.2, 0.3, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0]

## **开屏交代镜头档**下标 —— 指向 **0.2×**（开屏即看全 10 位居民）。
## 🔴 **W-C76（2026-10-12）语义收窄**：`WHOLE_TOWN`（全镇俯瞰）模式**已删除**
##    ⇒ 本常量**只剩一个用途**：开屏交代镜头（`_begin_opening()`）的那 2.5 秒。
##    ⚠️ 它**不属于**玩家可调范围（见 `USER_ZOOM_*_INDEX`）—— 0.2× 是"开屏看一眼全镇"的
##       特例档，玩家滑不到它。
## `.tscn` 里**不再硬写 zoom** —— 档位的**唯一事实来源**是 `PresentationConfig`。
const ZOOM_DEFAULT_INDEX := 0

## 相机移动速度（像素/现实秒，按当前缩放折算）。
## 🔴 **W-C77g 起不再用于玩家移动**（玩家速度 = `_player_world_speed_px()`，与 NPC 同款、恒定）；
##    本常量只剩**开屏交代镜头**等旧用途（保留待清）。
const CAMERA_PAN_SPEED := 600.0

## 🔴🔴 **W-C77h（2026-10-24 用户）玩家移动速度档**：行走(1×) / 快走(2×) / 奔跑(3×)。
##    乘数乘在**世界速度**上（`_player_world_speed_px()`）⇒ 与 NPC 的相对速度恒定、与 zoom 无关。
##    切换键：Q（前一档）/ E（后一档）；HUD 显示当前模式（小地图下方）。
const SPEED_MODE_MULTIPLIERS := [1.0, 2.0, 3.0]
const SPEED_MODE_LABELS := ["行走", "快走", "奔跑"]

## 🔴 W-C110（#7）：郊区高草丛 —— 进高草 `0.5×` 移速（踏草滞重，用户裁定档位）。
const TALL_GRASS_SPEED_MULTIPLIER := 0.5
## 高草踩踏晃动 + 飞叶动画的时长（现实秒；`MapRenderer.tick_grass_fx` 驱动）。
const TALL_GRASS_RUSTLE_SEC := 0.38

## 🔴 W-C86（B6 试玩 T1）：**世界时间倍速**档 —— 与上面「移动速度」是两件事，别混。
##    取值必须是 `WorldClock.VALID_SPEEDS` 的子集（0=暂停，单独用空格切换）。
##    为什么需要：首茬萝卜 6 个浇水日 ≈ 100.8 分钟现实 ⇒ 没有倍速，农场闭环在真机永远验不到。
const TIME_SPEED_STEPS := [1, 4, 16]

## 🔴 W-C87（B6 试玩 T2）：**农事失败要说人话**。
##    血案：2026-10-28 真机日志 `[tool] 锄头 @(196,268) ok=false err=not_in_farm_plot` ——
##    界面上**什么都没发生**，玩家只能靠猜。这张表把错误码翻成一句能照做的提示。
const ACTION_HINT_BY_ERROR := {
	"not_in_farm_plot": "这里不能种 —— 去卫生所北边的「河湾自留地」",
	"already_tilled": "这块已经锄过了，直接撒种（按 3）",
	"no_tile": "这块还没锄 —— 先按 1 锄地",
	"not_soil": "这块已经有作物了",
	"no_seed": "没有种子 —— 去老街杂货铺按 R 买",
	"wrong_season": "这个季节种不了它（28 天/季）",
	"not_ready": "还没熟 —— 每天得浇一次水",
	"dead": "这棵枯了 —— 用锄头清掉重种",
	"no_money": "钱不够",
	"unknown_item": "不认识这东西（items.json 缺条目）",
	"unknown_crop": "不认识这作物（crops.json 缺条目）",
	# 🔴 W-C89（B2 验收发现）：下面 4 个码 GameState 也会产，之前漏了 ⇒ 玩家会看到英文码。
	"no_item": "背包里没有这件东西",
	"not_crop": "这块地上没有作物",
	"not_a_crop": "这个不是作物，卖不了",
	"unknown_resident": "找不到这个人",
}

## 成功时的一句话（按工具下标：0 锄头 / 1 水壶 / 2 种子袋）。
const ACTION_HINT_OK := ["锄好了", "浇过水了", "种下了"]

## 🔴 W-C78（P5）：工具标签（数字键 1/2/3 切换；左键点地块执行）。
const TOOL_LABELS := ["锄头", "水壶", "种子袋"]

## 🔴 W-C79（用户：「操作说明单独做个按钮」）：帮助面板文案（HUD「?」按钮或 H 键开关）。
const HELP_TEXT := "操作说明（H 或 ? 关闭）\n\n移动：WASD 或方向键\n速度：Q 慢一档 / E 快一档（行走·快走·奔跑）\n缩放：左上角滑块（地面速度不受缩放影响）\n时间：T 切 ×1/×4/×16 · 空格暂停（种地等不及就用它）\n对话：点居民 → 输入框打字 → 回车\n工具：1 锄头　2 水壶　3 种子袋\n　　　左键点地块执行；点成熟作物 = 收获\n种田：杂货铺按 R 买萝卜种子（5 包 100 金）\n　　　去河湾自留地（卫生所正北）：1 锄 → 3 种 → 2 浇\n　　　每天浇水才长；成熟后左键收获\n卖货：杂货铺内按 F 卖出全部作物
送礼：点选居民 → G（送 1 个作物，他会记住）
地图：点左上小地图 / 按 M 展开大地图（带地名）\nP：暂停游戏　 ESC：逐层关闭面板，再取消选中"


## 🔴 W-C79：自留地色板（与 FarmRenderer 同源 —— 改颜色只改这里）
const FARM_SOIL_DRY := Color(0.45, 0.32, 0.20)
const FARM_SOIL_WET := Color(0.28, 0.19, 0.11)
const FARM_DEAD := Color(0.45, 0.40, 0.35)

## 🔴 **W-C76b（2026-10-12 用户第二轮反馈）玩家可调缩放范围**（跟随视角；`ZOOM_LEVELS` 的下标）。
##
## 用户第一轮裁定：「保留可跟随的镜头视角，同时增添在『一定合理范围内』可以调节视角大小」
##   ⇒ 范围 **1.0× ~ 4.0×**。
## 用户第二轮反馈：「**我不想要按钮，而是可以滑动的设计**」+「那两个按钮我试过**只有原生状态和
##   放大状态两种**」⇒ 两点改动：
##     ① 操作方式 **按钮 → `HSlider` 滑块**（见 `Hud.gd` 的 `ZoomSlider`）；
##     ② 🔴 **档位加密**：原来范围内只有 `1.0 / 2.0 / 4.0` **三档**（拖起来像"跳两下"）⇒
##        在 `ZOOM_LEVELS` 里补 `1.5 / 3.0`（并顺带把 2.0~4.0 之间拉开），
##        使范围内变成 **1.0 / 1.5 / 2.0 / 3.0 / 4.0 共 5 档**，滑动手感连续得多。
##
## 🔴 与 `ZOOM_DEFAULT_INDEX` **不是一回事**：那个是**开屏特例档**（0.2×），**不在**本范围内。
const USER_ZOOM_MIN_INDEX := 3
const USER_ZOOM_MAX_INDEX := 7


# ============================================================
# 玩家跟随相机常量（正式功能；见 docs/流程/派单/M4-派单-甲跟随相机.md → docs/流程/派单/M4-派单-甲转正.md）
# ============================================================
#
# 🔴 长期保留：相机那半（两种模式 + 缩放 + 边界 + 平滑）**是正式功能**。
#    将来会被替换的只有「玩家坐标只活在表现层」那半（P1「乙」）—— **与这两个常量无关**。
#    （转正说明全文见 `PlayerAvatar.gd` 文件头。）

## 开屏「全镇交代镜头」时长（秒）—— **W-C27**（2026-10-04 用户裁定）。
##
## 行为：出生点落定后，相机先在 `ZOOM_DEFAULT_INDEX`（全镇档 **0.2×**）停这么久
##   —— 这一刻**看得到全部 10 位居民**（正是 `ZOOM_DEFAULT_INDEX` 注释里写的"开屏即看全 10 位居民"）；
##   到点再切回 `FOLLOW_ZOOM_INDEX`（2.0× 贴近档），由每帧跟随逻辑**平滑拉近**（不是跳变）。
##
## 🔴 为什么必须有它（不是"顺手加的镜头"）：
##   2.0× 视野只有 **640×360 px**，而 t=0 居民**相邻间距 449~1000 px、最大 5136 px（= 8 个视野宽）**
##   ⇒ **任何「聚集中心」型出生点都看不见人**。逐个实测（真机、非 headless）：
##     ① 包围盒中心 0 位 / ② 质心 0 位 / ③ 中位数中心 0 位 / ④ 南带六人中心 0 位 / **⑤ 离质心最近的那位居民 1 位**。
##   ⇒ 只挪出生点**无法**满足"开屏看到居民"；开屏必须先给全场档。
##   （明细见 `docs/模块报告/M4-交付报告-出生点.md`）
##
## 🔴 **W-C27b（2026-10-04）：上面 5 个候选里，出生点最终选定 ⑤「离质心最近的那位居民」。**
##   理由：①~④ 全是"中心"型 ⇒ 2.0× 视野内**必然是 0 位**（人缝）；只有 ⑤ 是"贴着某位居民"型 ⇒ 1 位。
##   ⇒ **这 5 行不是"全都不可用"** —— 是"只有 ⑤ 可用，其余是**反例**，留着当判据的依据"
##     （`HOME_OFFSET_PX` 那条注释里还记了 ① 的落点，供反向验证对照）。
##   算法见 `TownView.residents_center()`；选定经过见 `docs/模块报告/M4-交付报告-出生点2.md`。
##
## 🔴 **W-C27c（2026-10-04）：开场期相机锚点 = t=0 居民的「包围盒中心」**（W-C27 时是"锚在玩家"）。
##   · **两个量、两套口径，别混**：**出生点**（玩家落点）= 上面 ⑤「最贴居民」型；
##     **开场锚点**（相机）= ①「包围盒中心」型。
##   · 为什么开场能用 ①（上面不是说 ① 是 0 位吗）：① 的结论是在 **2.0×** 下测的（半高仅 180 px）；
##     而开场是 **0.2×**（半高 **1800 px**）≥ 居民 y 跨度的一半 **1728 px** ⇒ ① 在 0.2× 下
##     **恰好**装得下全部居民（纵向余量 72 px/侧 —— 紧，但成立）。
##     ⇒ **两档用不同锚点是应当的，不是妥协。**
##   · 旧口径（锚在玩家）的后果：出生点南移 ⇒ 0.2× 的 y 夹取区间 `[1800,3000]` 把相机顶到
##     上限 ⇒ 视野上沿抬升 ⇒ 最北的居民出画 ⇒ 开场只剩 **9/10**（W-C27b 实测）。
##   · 判据：验收 **㉔⑥「开场期相机视野覆盖 t=0 全部居民」**（W-C27c 补的，填上原"无判据区"）；
##     **改人数 / 改日程后它会红 = 设计好的提醒**（与 ㉓⑧ 档位锁同款）。
##     明细见 `docs/模块报告/M4-交付报告-开场锚点.md`。
const OPENING_FULLVIEW_SECONDS := 2.5

## 出生点相对「离质心最近的那位居民」的**退让距离**（世界像素）—— **W-C27b**。
##
## 🔴 为什么要退让（不是"随手加的偏移"）：玩家块 `AVATAR_BLOCK_SIZE`=24、居民块 `RESIDENT_BLOCK_SIZE`=20，
##   **精确重合 = 视觉上"我站在他身上"**，比"站在旁边"更怪。
##   两块的中心距必须 **> (24+20)/2 = 22 px** 才不重叠（正方形块，横竖对角同口径）。
##
## 🔴 为什么取 **48（= 3 格，`tile_size`=16）**：
##   · **>22 的下限之上留够视觉间隙**：中心距 48 ⇒ 屏幕间隙 `(48-22) × 2.0×` = **52 px** ⇒ 2.0× 下
##     一眼看出是"两个块、并排站着"，而不是"糊成一坨"。（取 32 = 2 格只剩 20 px，偏挤。）
##   · **远小于 2.0× 视野半宽高** ⇒ 偏移**永远不会**把那位居民挤出画面：真机 half=320×180、
##     headless half=320×320（视口 1280×1280）⇒ 48 相对最小者仍有 3.75× 余量，
##     两种视口下结论一致（不靠"真机恰好更宽"这种巧合）。
##   · **3 格的整数倍** ⇒ 与 tile 网格对齐，像素风下不产生半格错位感。
##
## 🔴 **退让方向 = 从该居民指向质心**（不是固定 +X/±Y）：
##   质心必然落在居民们的**包围盒内**（它是凸组合）⇒ 从"盒内一点"朝"盒内一点"走 48 px **仍在盒内**
##   ⇒ 落点**保证**不比居民更靠外 ⇒ **不会触及地图边界**，世界层的夹取（P1「乙」起由
##   `IWorld.set_player_position()` 负责）在这条路径上**不会被触发**
##   （若真被夹回来，可能被拉回**正好压在**那位居民身上 = 反而制造了要避免的重合）。
##   ⚠️ 这依赖"包围盒在地图内"这一条 —— 它与"居民画得出来"是同一个前提，不是新增假设。
##
## 🔴 **改人数 / 改日程后本条不必改，但 `verify_presentation_checks.gd` ㉓⑧ 的档位锁会红**
##   （它把验收环境的实测落点写死了）⇒ 那是**设计好的提醒**：出生点必须跟着居民走，重测一次即可。
const HOME_OFFSET_PX := 48.0

## 跟随视角使用的缩放档下标（指向 `ZOOM_LEVELS[5]` = **2.0×**）。
##
## 理由（档位由 M4 自选，见派单 §1.2 / §6）：
##   · `4.0×`（末档）太贴近 —— 可视区仅 320×180 px ≈ 20×11 格，
##     周边地点与邻居全出画，像"贴脸看地面"，**没有"走在镇里"的感觉**；
##   · `1.0×`（`USER_ZOOM_MIN_INDEX`）又接近全镇俯瞰 —— 可视 1280×720 px = 80×45 格，
##     与"镜头跟在我身后"的预期不符；
##   · **`2.0×`** 可视 640×360 px ≈ 40×22.5 格：既看得清自己，
##     又能看到周边一圈地点与邻近居民 ⇒ **参与感最好**。
## 🔴 **W-C76b（2026-10-12）**：`ZOOM_LEVELS` 补了 `1.5`/`3.0` 两档 ⇒ 2.0× 的下标从 **4 → 5**。
##    ⚠️ 只改**下标**、不改**它指向的值**（仍是 2.0×）—— 所有下游（开屏换档 / 跟随默认档 /
##       验收 ㉑C ㉔③ ㉝0）都读本常量，改一处即可，**别去改那些断言里的数字**。
const FOLLOW_ZOOM_INDEX := 5

## 跟随相机的**平滑率**（1/秒）。**指数趋近**：每帧收敛系数 = `1 - exp(-RATE * delta)`，帧率无关。
##
##   · 取 12.0 → 约 0.08 秒收敛 63%、0.25 秒收敛 95% ⇒ 走起来"镜头跟得上但不硬跳"。
##   · ⚠️ **只在"每帧跟随"里用**。**模式切换时是立即对齐（不平滑）** ——
##     否则断言 A（"切换后相机 == 玩家夹取位"）会读到平滑中间值。
##   · 🔴 平滑**只做体感**：任何断言都**不得依赖平滑后的中间值**（派单 §5）。
##   · 🔴 相机平滑是**屏幕观感**的事，与居民插值（W-C44 起改为"按 tick 比例线性插值"）**两套机制**，
##     不要因为名字里都有 "RATE" 就合并 —— 那个是时间比例，这个是收敛速率。
const CAMERA_FOLLOW_RATE := 12.0


# ============================================================
# 居民插值（W-C44：按 tick 时长线性插值，**状态放格坐标**）
# ============================================================
##
## 🔴 口径（W-C44 起，唯一）：
##   1. 插值的**状态** = 格坐标上的两个点 prev_cells / cur_cells；参数 = **本 tick 已过的现实时间比例**
##      `r ∈ [0,1]`；渲染位置 = `grid_to_px(lerp(prev_cells, cur_cells, r))`。
##   2. 🔴 **本条路径不得出现"像素口径的插值参数"**。旧实现的 `LERP_RATE`（指数趋近速率）
##      与 `SNAP_EPSILON_PX`（吸附阈值）**已随 W-C44 删除** —— 线性按比例插值两者都不需要
##      （等 r 增量 ⇒ 等位移；r 到 1 就精确落在 cur）。
##   3. `r` 由 `TownView` 从 `WorldClock` 取（`pending_reality_seconds / seconds_per_tick_reality`）
##      后传进来 ⇒ 表现层**不自己算时间**。
##   4. ⚠️ 注：`grid_to_px` 是**线性**变换 ⇒ "在格坐标 lerp"与"在像素坐标 lerp"**数学等价**。
##      把状态放格坐标的意义是**口径清晰**（"位置是什么"用格、"怎么画"才用像素），**不为改数值**。

## 相邻两帧位置差的上界（**世界像素** —— 与世界状态同尺度，**与相机缩放无关**）。
## **它只用来抓「瞬移」，不是抓「微小抖动」，也不是插值参数。**
## 依据（W-C44 后）：单帧位移 = 本 tick 位移 × Δr，而 `Δr = frame_delta / seconds_per_tick_reality`
##   ⇒ 一个 tick 的位移被摊到「每 tick 有多少帧」上。⚠️ **帧数由 `WorldClock` 的时间基现算，
##   本注释不写死** —— 时间基可被配置改动（如 300 → 1008），写死必过期。
##   一次 tick 的位移通常 ≤ 数格（tile 16 px）⇒ 单帧至多几像素；取 2 倍 tile_size（32 世界像素）
##   作宽松上界：**真正的瞬移**（一步跳到位）是几十~几百像素，必然超。
const MAX_FRAME_STEP_PX := 32.0


# ============================================================
# 居民色块
# ============================================================

## 色块边长（像素）
const RESIDENT_BLOCK_SIZE := 20.0

## 居民名字标签与色块的距离（像素）
const RESIDENT_LABEL_OFFSET_Y := 20.0

## 兜底色（配置读不到、色表也没命中时）
const RESIDENT_FALLBACK_COLOR := Color(0.75, 0.75, 0.78)

## 相机缩放小于此值时隐藏居民名字（避免缩太小名字糊成一团）
const LABEL_HIDE_BELOW_ZOOM := 0.6


# ============================================================
# 地点渲染
# ============================================================

## 地点矩形描边宽度（像素）
const PLACE_BORDER_WIDTH := 2.0

## 地点名字字号
const PLACE_LABEL_FONT_SIZE := 11

## 网格线间隔（格）
const GRID_STEP_CELLS := 20

## 网格线颜色与宽度
const GRID_LINE_COLOR := Color(1, 1, 1, 0.05)
const GRID_LINE_WIDTH := 1.0

## 背景色
const BACKGROUND_COLOR := Color(0.10, 0.11, 0.13)

## 地点按 tags 的配色（v1 色块占位）。键为 tag，值为 Color。
## 🔴 只用 tags 里的**第一个**命中的标签，保证同一地点颜色稳定。
const PLACE_TAG_COLORS := {
	"private": Color(0.35, 0.30, 0.42),
	"food":    Color(0.42, 0.34, 0.24),
	"work":    Color(0.26, 0.34, 0.40),
	"social":  Color(0.24, 0.36, 0.32),
	"public":  Color(0.30, 0.33, 0.30),
}

## 没命中任何 tag 时的地点色
const PLACE_DEFAULT_COLOR := Color(0.30, 0.32, 0.33)

## 地点描边色
const PLACE_BORDER_COLOR := Color(1, 1, 1, 0.22)


# ============================================================
# 帧率 / 性能验收阈值（headless 下用「工作量」代替 fps）
# ============================================================
#
# 🔴 为什么不用 fps 断言：headless 模式 Godot 不渲染（无 vsync、无 GPU 提交），
#    Engine.get_frames_per_second() 返回的是空转循环速度，与真实性能无关。
#    写 `fps >= 60` 要么恒真（无意义）、要么在受限环境恒假（假失败）—— 两头都是假断言。
#
# 替代：测「每帧工作量」这个可测性质。

## 单帧「取快照 + diff + 更新全部 ResidentView 位置」的耗时上界（微秒）。
## 8 ms = 60fps 帧预算（16.67ms）的一半，留给渲染与其余逻辑。
const MAX_FRAME_WORK_USEC := 8000

## 耗时测量重复次数（取中位数）
const PERF_SAMPLE_COUNT := 100

## 场景节点数上界（防节点泄漏）。
## 当前规模（2026-10-04 实测，10 居民 + 30 地点）：**全场景树 52 节点**，余量 74%。
##   · 地点**不占节点** —— `MapRenderer` 用 `_draw()` 画，子树恒 1 节点；
##     节点增长主要来自"每位居民一个 ResidentView（含 Label）"。
##   · 🔴 数值**刻意留大**（判据是"防泄漏"，不是"精确容量"）：
##     调太高（如 ×2 到 400）⇒ 泄漏到 399 都不报警 ⇒ **判据失效**。
##     上调门槛：实测 > 140（余量 < 30%）再议。
const MAX_SCENE_NODES := 200


# ============================================================
# HUD（第 2 步之一）
# ============================================================
#
# 🔴 半透明底的颜色/透明度、字号、内边距**一律走本文件常量**，
#    Hud.gd 里**不许写字面量**（主对话第 2 步裁决明文要求）。

## HUD 半透明底板颜色（RGBA，A 为透明度）
const HUD_BG_COLOR := Color(0.0, 0.0, 0.0, 0.55)

## 底板内边距（四边，像素）
const HUD_PADDING := 8

## 底板圆角半径
const HUD_CORNER_RADIUS := 4

## 底板距屏幕边缘的留白（**左上角锚定**）。
##
## 🔴 2026-10-02 由「左下」改「左上」（用户裁决）：0.3 档下相机 y 被 `limit_bottom`
##    夹住，居民带整体下移到屏幕下部，左下角 HUD 会**遮住最左那位居民**
##    （`HUD_PANEL_WIDTH` + 本值 ≈ 占屏幕 x ∈ [12, 332]）。
##    挪到左上即让开居民带。语义：**距左边 / 距上边**。
const HUD_SCREEN_MARGIN := 12

## 底板固定宽度（像素）。居民列表用自动换行，需要宽度上界。
const HUD_PANEL_WIDTH := 320.0

## 底板内各行之间的间隔
const HUD_LINE_SEPARATION := 4

## 标题行（天数/时刻）字号
const HUD_FONT_SIZE_TITLE := 16

## 正文字号
const HUD_FONT_SIZE := 13

## 文本颜色
const HUD_TEXT_COLOR := Color(0.92, 0.94, 0.97, 1.0)

## 次要文本颜色（占位符、离线标记）
const HUD_DIM_TEXT_COLOR := Color(0.66, 0.70, 0.76, 1.0)
## 🔴 W-C87：操作失败提示色（暖黄，压得住背景又不刺眼）
const HUD_WARN_COLOR := Color(1.0, 0.82, 0.35, 1.0)

## 离线模式标记文本
const HUD_OFFLINE_TEXT := "［离线模式］"

## 无数据时的占位文本（🔴 绝不编造内容）
const HUD_TIME_PLACEHOLDER := "--"
const HUD_TODAY_PLACEHOLDER := "（暂无）"
const HUD_UNKNOWN_RESIDENT := "［未知居民］"
const HUD_UNKNOWN_PLACE := "?"

## 暂停（speed == 0）时的标记
const HUD_PAUSED_TEXT := "暂停"

## 🔴 种子类别 → 中文前缀。**只是文案，不得用于语义判定。**
##    用途：让读者知道这条每日信息属于哪一类 —— 因为 `daily_seed` 五类里
##    **只有 weather 是天气**（其余是物件 / 人物 / 事件 / 摩擦），
##    把非 weather 的 desc 当"天气"显示 = 撒谎。
##    栏名因此定为「今日」而非「天气」（主对话第 2 步裁决）。
## 🔴 本表与契约 `Types.gd` 的 `SEED_CATEGORIES` 是**查表型消费方**：契约加新类别而
##    本表不同步 ⇒ `.get(cat, "")` 静默返回空串 ⇒ **类别前缀无声消失**（不崩不红）。
##    ⇒ `verify_presentation_checks.gd` 的 **㉖d** 有配置驱动守门盯着这件事。
const HUD_SEED_CATEGORY_LABELS := {
	"weather": "天气",
	"object": "物件",
	"person": "人物",
	"event": "事件",
	"conflict": "摩擦",  # 2026-10-05 契约第 5 类（W-C13 / P2-A）
}


# ============================================================
# 小地图（W-C76 · 2026-10-12 用户裁定：左上角整体换成小地图）
# ============================================================
#
# 🔴 为什么必须有它：`WHOLE_TOWN`（全镇俯瞰）已删除 ⇒ 小地图成为**唯一能看全局**的地方。
#    它与"删掉不跟随视角"是**配套的一对**，不是两件无关的装饰。
#
# 数据来源：快照 `places[]`（含 `rect`）+ `residents[]`（含 `position`）。
# 玩家点位由 `TownView` 每帧经 `Hud.set_player_position()` 灌入（玩家**不在**快照 residents 里）。

## 小地图画布尺寸（像素，逻辑坐标；`_draw()` 里按世界包围盒等比映射进去）
const MINIMAP_WIDTH := 176.0
const MINIMAP_HEIGHT := 132.0

## 小地图底色 / 边框
const MINIMAP_BG_COLOR := Color(0.05, 0.06, 0.08, 0.92)
const MINIMAP_BORDER_COLOR := Color(0.35, 0.40, 0.47, 0.85)
const MINIMAP_BORDER_WIDTH := 1.0

## 地点色块（与主地图同源：直接复用 `place_color()` 的结果，见 `MapRenderer`）
const MINIMAP_PLACE_ALPHA := 0.55

## 居民点
const MINIMAP_RESIDENT_DOT_COLOR := Color(0.98, 0.86, 0.36, 0.96)
const MINIMAP_RESIDENT_DOT_RADIUS := 2.5

## 玩家点（比居民点大一圈，颜色区分）
const MINIMAP_PLAYER_DOT_COLOR := Color(0.36, 0.85, 1.0, 1.0)
const MINIMAP_PLAYER_DOT_RADIUS := 3.5

## 地图下方缩放**滑块**（🔴 用户 2026-10-12 第二轮：「**我不想要按钮，而是可以滑动的设计**」）
##
## `HSlider`：`min_value = USER_ZOOM_MIN_INDEX`、`max_value = USER_ZOOM_MAX_INDEX`、`step = 1`
## ⇒ 拖动一格 = 换一档（范围内 5 档）。
const MINIMAP_SLIDER_WIDTH := 176.0
const MINIMAP_SLIDER_HEIGHT := 16.0
## 滑块右侧的**倍率读数**（如 `2.0×`）—— 让玩家知道"我现在是几倍"。
const MINIMAP_ZOOM_VALUE_FORMAT := "%.1f×"
const MINIMAP_ZOOM_VALUE_WIDTH := 44.0


# ============================================================
# 对话 → 行为的「可见反馈」（W-C77 · 2026-10-12 改动 4 · L1）
# ============================================================
#
# 🔴 要解决的问题（用户原话）：「**人物如果不想回答我，可以选择直接离去**」+
#    「人物对话**只停留在实际对话，不会影响到人物行为**」。
#
#    真机证据（`simulation.jsonl` 6209+）：玩家连说 3 次「你好」，小林选的 action 是
#    **`wait`**（"原地等 1800 游戏秒"）⇒ 玩家屏幕上**什么都没有**
#    ⇒ **玩家分不清"他无视我"和"程序坏了"**。
#
# 🔴 判据：`agent_spoke` 里 `content` 为空时，用 `action` 换一句**旁白式注解**。
#    ⚠️ 注解**不是台词**（不由 M3 生成、不进对话历史）—— 它是 M4 的 UI 说明文字，
#       所以用 `（）` 括起、与台词视觉可分。
#    🔴 **必须与 `ContractTypes.ACTION_WHITELIST` 一一对应**（缺一个 ⇒ `.get()` 静默返回空串
#       ⇒ 那个动作的玩家反馈**无声消失**）⇒ 验收有「配置驱动守门」（同 ㉖d 的种子类别守门）。
const ACTION_NOTE_LABELS := {
	"move_to": "（走了）",
	"talk_to": "（张了张嘴，到底没出声）",
	"wait": "（没接话）",
	"eat": "（低头吃起东西，没理你）",
	"sleep": "（躺下就睡）",
	"work": "（自顾自忙去了）",
	"argue_with": "（脸色一沉，别过头去）",
	"comfort": "（拍了拍你，没说话）",
	"avoid": "（避开了你）",
	"observe": "（打量了你一眼）",
	"follow": "（跟了上来）",
}

## `action` → 旁白注解。未知动作返回**空串**（调用方据此"不画"）。
## 🔴 文案**只在本表**，别在 TownView / ResidentView 里写第二份。
static func action_note_label(action: String) -> String:
	return str(ACTION_NOTE_LABELS.get(action, ""))


# ============================================================
# 对话 UI
# ============================================================

## 气泡最大宽度（像素）
const BUBBLE_MAX_WIDTH := 220.0

## 气泡最大显示行数（超出即截断，并标 `…`）
const BUBBLE_MAX_LINES := 3

## 气泡相对居民头顶的偏移（像素）。**必须大于色块高度**，否则会盖住居民。
const BUBBLE_OFFSET_Y := -(RESIDENT_BLOCK_SIZE + 12.0)

## 气泡停留时间（现实秒）
## 🔴 W-C90：气泡**最短**寿命。实际寿命取 `max(本值, 打字 + 可读 + 1.0)` ——
##    106 字的长句要打 3.5 秒，固定 6 秒只剩 2.5 秒可读（用户实测"读不完就被换掉"）。
const BUBBLE_LIFETIME_SEC := 6.0

## 🔴 W-C90：对话节流（`TalkScheduler`）。**全部按真实时间**，不受 `set_speed` 影响。
const TALK_COOLDOWN_SEC := 0.8        ## 同一人两句之间的空档（< 此值会读成一句）
const TALK_READ_BASE := 0.9           ## 可读时长 = clamp(BASE + n*PER_CHAR, MIN, MAX)
const TALK_READ_PER_CHAR := 0.0714    ## ≈ 1/14：18 字 ⇒ 2.19s
const TALK_READ_MIN := 1.2
const TALK_READ_MAX := 4.0            ## 再长的时间玩家只会觉得卡
const TALK_QUEUE_MAX := 2             ## 每人最多排 2 句：第 3 句进来丢最旧的
const TALK_CHATTY_STALE_SEC := 1.5    ## 闲聊等超过这个时长还没轮到 ⇒ 丢（宁缺不堵）
const TALK_PREEMPT_GRACE_SEC := 0.15  ## 高优先级插队：当前闲聊**打完再给 0.15s**就走

## 打字机速度（字/秒）
const TYPEWRITER_CHARS_PER_SEC := 30.0

## 气泡底色（RGBA）
const BUBBLE_BG_COLOR := Color(0.10, 0.11, 0.14, 0.92)

## 气泡边框色
const BUBBLE_BORDER_COLOR := Color(1.0, 1.0, 1.0, 0.30)

## 气泡边框宽度
const BUBBLE_BORDER_WIDTH := 1.0

## 气泡内边距（像素）
const BUBBLE_PADDING := 6

## 气泡字号
const BUBBLE_FONT_SIZE := 12

## 气泡文字颜色
const BUBBLE_TEXT_COLOR := Color(0.95, 0.96, 0.98, 1.0)

## 气泡内行距
const BUBBLE_LINE_SEP := 2

## 气泡淡出时长（秒）—— 生命周期最后这段时间里渐隐
const BUBBLE_FADE_SEC := 0.6

## 处于「对话态」（快照 dialogue_active 里有它）时的描边色
const DIALOGUE_HIGHLIGHT_COLOR := Color(1.0, 0.92, 0.55, 0.95)

## 对话态描边宽度（像素）
const DIALOGUE_HIGHLIGHT_WIDTH := 3.0


# ============================================================
# 对话输入 UI（第 2 步之二）
# ============================================================

## 输入面板距屏幕**右边缘**与**底边**的留白（面板锚在右下角）
## 🔴 语义已改（2026-10-02 补正 P1-3）：原注释为「距屏幕底边」，
##    现同时作为**右边距** —— 因为面板锚点已从左下/中下改为**右下**。
const DIALOGUE_PANEL_MARGIN := 16

## 输入面板宽度（像素）
## 🔴 补正 P1-3（方案 C：缩窄 + 靠右）：**560 → 360**。
##    原因：560 宽 + 居中时横跨屏幕中轴，0.25 档会盖住中轴上的居民（小林 + 老周），
##    而被底板盖住的居民**鼠标点不到**（功能缺陷，见 P1-1）。
##    缩窄靠右后左边缘 = viewport.x − 16 − 360；1280 宽下 = **904**，
##    让开 0.25 档居民带的最右一位（老周 x ≤ 863），留 41px 余量。
##    ⚠️ 若换更窄的视口，需重算 —— 见 `tests/tmp/zoom_hud_occlusion.gd` 的实测输出。
const DIALOGUE_PANEL_WIDTH := 360.0

## 输入框高度（像素，多行）
const DIALOGUE_INPUT_HEIGHT := 56.0

## 输入面板字号
const DIALOGUE_FONT_SIZE := 14

## 未选中目标时的提示
const DIALOGUE_NO_TARGET_TEXT := "点一位居民开始对话"

## 选中目标时的提示模板（%s = 居民名）
const DIALOGUE_TARGET_FORMAT := "对 %s 说…"

## 发送按钮文字
const DIALOGUE_SEND_TEXT := "发送"

## 输入面板底色（RGBA）
const DIALOGUE_PANEL_BG := Color(0.06, 0.07, 0.09, 0.86)

## 输入面板文字颜色
const DIALOGUE_TEXT_COLOR := Color(0.94, 0.96, 0.99, 1.0)

# ------------------------------------------------------------------
# 🔴 W-C75（2026-10-11）：**对话记录区**（面板上显示最近几轮，可回看）
#
# 为什么需要（用户实测）：气泡 `BUBBLE_LIFETIME_SEC = 6.0` 秒就消失，
#   而玩家通常正低头打字 ⇒ **错过就没了**，会误以为"NPC 没回答"。
#   ⇒ 面板留一份文字记录，玩家随时能往上翻。
# ⚠️ 记录只在**本地 UI**，不是权威数据（权威 = 事件流）；用途是"让玩家看得见"。
# ------------------------------------------------------------------
## 记录区高度（px）——输入框之上
const DIALOGUE_LOG_HEIGHT := 132.0
const DIALOGUE_LOG_FONT_SIZE := 13
const DIALOGUE_LOG_BG := Color(0.02, 0.03, 0.04, 0.78)
const DIALOGUE_LOG_TEXT_COLOR := Color(0.86, 0.90, 0.94, 1.0)
## 记录区最多保留的**行数**（超出从最旧的丢）——防无限增长
const DIALOGUE_LOG_MAX_LINES := 24
## 玩家自己那行的前缀（记录区里区分"谁说的"）
const DIALOGUE_LOG_YOU_PREFIX := "你："
## 居民那行的前缀格式（`%s` = 显示名）
const DIALOGUE_LOG_OTHER_FORMAT := "%s："
## 记录区为空时的占位（不画空气泡）
const DIALOGUE_LOG_EMPTY_TEXT := "（还没有对话记录）"

## 被选中居民的描边色（区别于「对话态」的描边，这是「我选中了谁」）
const RESIDENT_SELECTED_COLOR := Color(1.0, 0.62, 0.30, 1.0)

## 选中描边宽度（像素）。画在「对话态描边」之外一圈 —— 两级可同时存在
const RESIDENT_SELECTED_WIDTH := 2.0


# ============================================================
# 「小镇故事」面板（W-C17 第 20 日总结）
# ============================================================
#
# 用户已定：**面板简单做** —— 一屏 + 滚动（`docs/流程/派单/M0-派单-W-C17-20日小镇故事.md §阶段 4`）。
# 🔴 本面板**只渲染** M3 传来的故事文本（订阅 `EventBus.event_committed` 的 `story` 事件），
#    **不聚合、不判定天数、不调 LLM** —— 与 `DialoguePanel` 一样是纯展示层。

## 标题文本
const STORY_PANEL_TITLE := "小镇故事"

## 面板固定尺寸（像素）。一屏：居中一块，正文超出即由内部 `ScrollContainer` 滚动。
## 🔴 高度取 480 —— 1280×720 真机视口下上下各留 ≥ 120 px，不顶满（星露谷式"卡片"观感）。
const STORY_PANEL_WIDTH := 760.0
const STORY_PANEL_HEIGHT := 480.0

## 面板字号（标题 / 正文）
const STORY_FONT_SIZE_TITLE := 20
const STORY_FONT_SIZE := 15

## 🔴 正文**行距**（像素）。`RichTextLabel` 默认行距偏紧 —— 故事是**长文**，
##    用户看真机截图后的反馈就是"正文挤成一块、读起来吃力"。取 8（约半个字高）。
const STORY_LINE_SEPARATION := 8

## 关闭按钮文字
const STORY_CLOSE_TEXT := "关闭"

## 面板底色 / 标题色 / 正文色（与对话面板同一套暗色系，保证辨识度）
## 🔴 底色 alpha 0.94 → **0.98**：故事面板压在**彩色地图**上，0.94 仍能透出底下色块，
##    长文阅读受干扰（用户反馈"底色偏透"）。0.98 基本不透，又保留一点"卡片浮在上面"的层次。
const STORY_PANEL_BG := Color(0.06, 0.07, 0.09, 0.98)
const STORY_TITLE_COLOR := Color(0.98, 0.90, 0.62, 1.0)
const STORY_TEXT_COLOR := Color(0.93, 0.95, 0.98, 1.0)


# ============================================================
# 居民点击（第 2 步之二）
# ============================================================

## 点击命中热区的**额外**半径（像素）。
## 像素风方块只有 RESIDENT_BLOCK_SIZE(20) 大小，严格矩形判定会「点不准」，
## 故在方块矩形外扩这个值做热区。取 0 = 严格矩形。
const RESIDENT_PICK_PADDING := 6.0


# ============================================================
# 「思考中…」占位（第 2 步之二）
# ============================================================

## 思考中占位文本
const THINKING_TEXT := "思考中…"

## 思考中占位相对居民头顶的偏移（像素，同样必须让开色块）
const THINKING_OFFSET_Y := -(RESIDENT_BLOCK_SIZE + 10.0)

## 思考中占位字号
const THINKING_FONT_SIZE := 12

## 思考中占位文字颜色
const THINKING_TEXT_COLOR := Color(1.0, 0.85, 0.45, 1.0)

## 🔴 超时兜底阈值（现实秒）。
##
## 契约 §3.2 要求 M3 在**成功或失败**时都 emit `agent_thinking(id, false)`。
## 但万一漏发，「思考中…」会永久残留、看起来像游戏卡死。
## 因此 M4 侧设一个兜底：`thinking=true` 持续超过本值即自行复位。
##
## 🔴 **复位时必须 `push_warning`（带 agent_id 与累计秒）** ——
##    否则这个兜底会把「M3 漏发 false」这个**真 bug 藏起来**，比 UI 卡死更糟。
##    语义是「兜底 + 报警」，不是「假装没事」。
const THINKING_TIMEOUT_SEC := 20.0


# ============================================================
# 纯函数
# ============================================================

## 给出地点配色（按 tags 首个命中）
static func place_color(tags: Variant) -> Color:
	if tags is Array:
		for t in (tags as Array):
			var key := str(t)
			if PLACE_TAG_COLORS.has(key):
				return PLACE_TAG_COLORS[key]
	return PLACE_DEFAULT_COLOR


## 把文字截断到最多 max_lines 行、每行 max_chars 字，超出补 `…`。
## 返回 {"text": String, "truncated": bool}
static func truncate_for_bubble(text: String, max_chars_per_line: int, max_lines: int) -> Dictionary:
	if max_chars_per_line <= 0 or max_lines <= 0:
		return {"text": text, "truncated": false}
	var limit := max_chars_per_line * max_lines
	if text.length() <= limit:
		return {"text": text, "truncated": false}
	return {"text": text.substr(0, limit - 1) + "…", "truncated": true}


## 种子类别的中文前缀（未知类别返回空串 —— 调用方据此决定不加前缀）。
## 🔴 这是**文案**，不参与任何逻辑判断（主对话第 2 步裁决明文要求）。
static func seed_category_label(category: String) -> String:
	return str(HUD_SEED_CATEGORY_LABELS.get(category, ""))
