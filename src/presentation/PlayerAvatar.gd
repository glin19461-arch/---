## M4 · 玩家化身（"我走在镇里"的那双脚）—— **正式功能**
##
## 归属模块：M4（表现层）
##
## ============================================================================
## 这是什么
## ============================================================================
##
## 出处：`docs/流程/派单/M4-派单-甲跟随相机.md`（解法「甲」：玩家跟随相机），
##       2026-10-04 由 `docs/流程/派单/M4-派单-甲转正.md` **转正为正式功能**（用户裁定「两个都保留」）。
## 作用：一个亮黄色块代表「我」，配合 `TownView` 的「跟随模式」相机，
##       让人能**玩到**"我走在镇里"的体感。
##
## ============================================================================
## 🔴 转正说明：哪一半长期保留 / 哪一半已交给世界层（接手必读）
## ============================================================================
##
## **长期保留**（不要删）：
##   · `TownView.CamMode` 的两种相机模式（`WHOLE_TOWN` / `FOLLOW_PLAYER`）；
##   · 跟随的缩放档（`PresentationConfig.FOLLOW_ZOOM_INDEX`）；
##   · **相机**的边界夹取（`TownView.clamp_camera_position()` —— 注意：是**相机**的，不是玩家的）；
##   · 平滑收敛（`PresentationConfig.CAMERA_FOLLOW_RATE`）。
##
## **已交给世界层**（✅ 2026-10-04 P1「乙」第 3 步做完，见 `docs/流程/派单/M4-派单-P1玩家读世界状态.md`）：
##   · 玩家**坐标的来源** —— 不再是本节点的 `position`，而是 `IWorld.get_player_position()`；
##     本节点只在 `sync_from_world()` 里把它**读**出来、写进 `position`（渲染用）；
##   · **移动输入** —— 从「直接推 `position`」改成「给世界层发意图」（`IWorld.set_player_position()`）；
##   · 🔴 **边界夹取** —— 已**移交世界层**（`GameState`/`MockWorldState` 的 `set_player_position()`
##     负责 `clampf(px, 0.0, W*T-1)`；🔴 `W-C66` 起为**浮点**像素、读写不取整）。
##     **本节点不再夹** —— 两处夹 = 两套口径。
##     （原先本文件有 `clamp_to_world()` / `is_inside_world()` / `set_world_size()`，本步已删除。）
##   · **碰撞**仍然不做（`docs/流程/裁决/M0-裁决-P1第1步.md §5-4` 已登记为后续）。
##
## ============================================================================
## 当前版本的已知边界（不是 bug，是这一版有意留的）
## ============================================================================
##
## · 玩家位置**活在世界状态里**（`GameState._player_position`，M2 领地）；本节点只是**显示**它；
## · 位置是**浮点世界像素**（🔴 `W-C66`：世界层用 `clampf`、读写**不取整**
##   ⇒ 无 1 px 量化 ⇒ 斜向与高刷帧率不再丢位移）；
## · **不做碰撞**（可走穿地点/建筑）；边界由世界层夹；
## · 不接事件流 —— 居民**不会**"遇到"玩家、不会被搭话 ⇒ **不涨 LLM 调用**。
##
## 🔴 不用 `class_name`：由 `TownView._ensure_scripted_child()` 以 `set_script()` 挂载
##    （同 `MapRenderer` / `ResidentLayer` 的路子）—— 好处是**不注册全局类名**，
##    并发期不会和别人抢类名，增删这个节点都不动全局符号表。
##
## 🔴 **方法名是鸭子类型接线**（`TownView` 用 `has_method()` + `call()`）：改名/删除
##    **不会报编译错**，而是**静默不接线**。⇒ 验收里有一组守门断言（E-0）。
extends Node2D


## 色块颜色。🔴 刻意用**亮黄** —— 与 10 位居民的色表（橙/青/铁锈/麦/玫红系）区分开，
## 一眼能认出"这是我"。
const AVATAR_COLOR := Color(1.0, 0.86, 0.22)

## 描边色（深色，保证在浅色地点块上也看得清轮廓）
const AVATAR_BORDER_COLOR := Color(0.12, 0.10, 0.06)

## 色块边长（像素）。比居民色块（`RESIDENT_BLOCK_SIZE` = 20）略大 —— "我"比 NPC 醒目。
const AVATAR_BLOCK_SIZE := 24.0

## 描边宽度（像素）
const AVATAR_BORDER_WIDTH := 2.0


## 世界层引用（P1「乙」第 3 步）。🔴 位置**只**从这里读、移动意图**只**往这里发。
##
## 由 `TownView._build_nodes()` 注入（同一次装配里，`world` 已由 `_resolve_world()` 解析好）。
var _world: IWorld = null

## 出生点是否**已落定**（W-C26：`set_home_position()` 只生效一次）。
var _home_set: bool = false

## 当前位置是否可用（= 世界状态已就绪）。`false` ⇒ 本节点**不可见**（见 `sync_from_world()`）。
var _pos_ready: bool = false

## 🔴 P9-S2（W-C100）：玩家像素贴图（Sprite2D 子节点）。素材缺失 ⇒ 色块兜底。
var _sprite: Sprite2D = null
var _last_pos: Vector2 = Vector2.ZERO

## 🔴 W-C104 升级：角色 id（`player` / `player_m` / `player_f` …）—— 决定加载哪套贴图。
var _char_id: String = "player"

## 🔴 P9-S3b（W-C102）：玩家走路帧表（player_walk.png 的 8 帧 32×32）。
var _walk_frames: Array = []
## 🔴 W-C103：侧面段（可选；素材缺 ⇒ 空 ⇒ 水平移动退回 front 段）。
var _walk_side_frames: Array = []
## 🔴 W-C104：back 段（可选；素材缺 ⇒ 空 ⇒ 向上移动退回 front 段）。
var _walk_back_frames: Array = []
## 🔴 W-C104 升级：left 段（可选，4dir 纸原生朝左）—— 向左移动优先用它（flip_h=false）；
##    缺失 ⇒ 向左退回 side 段 + flip_h 镜像。
var _walk_left_frames: Array = []
## 🔴 W-C104：当前帧段（idle/side/left/back/front）—— 换段即重置帧序，不等 120ms。
var _active_seg: String = ""
var _idle_tex: Texture2D = null
var _frame_last_ms: int = 0
var _frame_idx: int = 0
## 🔴 W-C105：待机朝向目标（世界像素方向向量；ZERO = 无目标 ⇒ 正面 idle）。
var _look_dir: Vector2 = Vector2.ZERO
## 🔴 W-C105：上一帧是否在移动（`set_facing_target` 据此决定要不要立刻换待机贴图）。
var _is_moving: bool = false
## 🔴 W-C107：最后一次真实移动方向 —— 松键/停步后待机仍朝该方向站（不再弹回正面）。
var _last_move_dir: Vector2 = Vector2.ZERO

## 🔴 W-C110（#7）：高草丛半身遮挡 —— 进入高草时懒建 `TallGrassCover`
##    （Sprite2D 用 tall_grass.png 下半 16px 草叶，只罩下半身/脚踝，躯干脸全露；
##    `z_index = 1` 相对 ⇒ 永远画在本角色自己身前、绝不盖住站在南侧的角色）。
##    节点只在首次入草时创建 ⇒ 不在草里时场景节点数零增长（6a 判据不破）。
var _in_tall_grass: bool = false
var _grass_cover: Sprite2D = null


func _ready() -> void:
	_ensure_sprite()


## 🔴 W-C104 升级：换角色皮肤（如 player → player_f）。
##    清掉旧贴图与全部帧段数组后按新 `_char_id` 重建；空串按 "player" 处理。
func set_character_id(cid: String) -> void:
	_char_id = cid if cid != "" else "player"
	if _sprite != null and is_instance_valid(_sprite):
		_sprite.free()
		_sprite = null
	_walk_frames.clear()
	_walk_side_frames.clear()
	_walk_left_frames.clear()
	_walk_back_frames.clear()
	_active_seg = ""
	_idle_tex = null
	_frame_idx = 0
	_ensure_sprite()
	# 🔴 W-C107：换皮不丢朝向 —— 非移动态立刻按 eff_dir（look > last_move）重挂待机贴图
	if not _is_moving:
		_apply_idle_texture()


## 惰性建 Sprite2D（idle 32×32 + walk 8 帧表 + 可选 side/left/back 段；素材缺失 ⇒ 色块兜底）。
func _ensure_sprite() -> void:
	if _sprite != null and is_instance_valid(_sprite):
		return
	var base := "res://assets/characters/%s_" % _char_id
	var p_idle := base + "idle.png"
	if not ResourceLoader.exists(p_idle):
		return                      # 素材缺 ⇒ 色块兜底
	_idle_tex = load(p_idle)
	_walk_frames.clear()
	var p_walk := base + "walk.png"
	if ResourceLoader.exists(p_walk):
		var wt: Texture2D = load(p_walk)
		if wt != null:
			for i in range(8):
				var at := AtlasTexture.new()
				at.atlas = wt
				at.region = Rect2(i * 32, 0, 32, 32)
				_walk_frames.append(at)
	# 🔴 W-C103：side 段（可选）—— 存在才加载
	_walk_side_frames.clear()
	var p_side := base + "walk_side.png"
	if ResourceLoader.exists(p_side):
		var st: Texture2D = load(p_side)
		if st != null:
			for i in range(8):
				var at2 := AtlasTexture.new()
				at2.atlas = st
				at2.region = Rect2(i * 32, 0, 32, 32)
				_walk_side_frames.append(at2)
	# 🔴 W-C104：back 段（可选）—— 存在才加载
	_walk_back_frames.clear()
	var p_back := base + "walk_back.png"
	if ResourceLoader.exists(p_back):
		var bt: Texture2D = load(p_back)
		if bt != null:
			for i in range(8):
				var at3 := AtlasTexture.new()
				at3.atlas = bt
				at3.region = Rect2(i * 32, 0, 32, 32)
				_walk_back_frames.append(at3)
	# 🔴 W-C104 升级：left 段（可选，4dir 纸原生朝左）—— 存在才加载
	_walk_left_frames.clear()
	var p_left := base + "walk_left.png"
	if ResourceLoader.exists(p_left):
		var lt: Texture2D = load(p_left)
		if lt != null:
			for i in range(8):
				var at4 := AtlasTexture.new()
				at4.atlas = lt
				at4.region = Rect2(i * 32, 0, 32, 32)
				_walk_left_frames.append(at4)
	if _idle_tex == null and _walk_frames.is_empty():
		return
	_sprite = Sprite2D.new()
	_sprite.name = "PixelBody"
	_sprite.texture = _idle_tex
	_sprite.offset = Vector2(0, -10)
	add_child(_sprite)
	# 🔴 W-C104：贴图就位 ⇒ 立刻重绘清掉兜底色块（_sprite 建好前 _draw 画过色块）
	queue_redraw()


func _process(delta: float) -> void:
	if _sprite == null or not is_instance_valid(_sprite):
		_ensure_sprite()
		return
	# 🔴 W-C103/W-C104：按**世界像素位移方向**选段 + 镜像。
	#    素材侧没有方向字段，方向 = 本帧 position - _last_pos（世界层驱动，每帧落一次）。
	var dir := position - _last_pos
	# 🔴 W-C105：**帧率无关**的慢速判定 —— 位移 ÷ delta 得像素速度，>4px/s 才算"在动"。
	#    旧口径 `dir.length() > 0.5` 是"每帧绝对位移"：240fps 下 1× 速度每帧仅 ~0.28px
	#    ⇒ 被误判成静止（贴图闪 idle）。速度口径与帧率无关，1× 慢速也能正确播走路帧。
	var speed_px: float = dir.length() / maxf(delta, 0.0001)
	var moving: bool = dir.length() > 0.001 and speed_px > 4.0
	_is_moving = moving
	_update_depth_z()   # 🔴 W-C108：位置每帧可能变 ⇒ 深度随行重算
	if moving:
		_last_move_dir = dir   # 🔴 W-C107：记住最后移动方向，停步后待机朝它站
	_last_pos = position
	var now_ms: int = Time.get_ticks_msec()
	if not moving:
		_active_seg = "idle"
		_frame_idx = 0
		_frame_last_ms = now_ms
		_apply_idle_texture()
		return
	# 🔴 W-C104 升级：四方向原生段优先，缺段才镜像/退回（与 ResidentView._animate_sprite 同口径）。
	var horizontal := absf(dir.x) > absf(dir.y)
	var seg: String = ""
	var frames: Array = []
	if horizontal:
		if dir.x < 0.0:
			# 向左：left 原生段优先（flip_h=false）；缺 ⇒ side 镜像；再缺 ⇒ front
			if not _walk_left_frames.is_empty():
				seg = "left"
				frames = _walk_left_frames
				_sprite.flip_h = false
			elif not _walk_side_frames.is_empty():
				seg = "side"
				frames = _walk_side_frames
				_sprite.flip_h = true
			else:
				seg = "front"
				frames = _walk_frames
				_sprite.flip_h = false
		else:
			# 向右：side 段（素材朝右）；缺 ⇒ front
			if not _walk_side_frames.is_empty():
				seg = "side"
				frames = _walk_side_frames
				_sprite.flip_h = false
			else:
				seg = "front"
				frames = _walk_frames
				_sprite.flip_h = false
	else:
		# 垂直：向上且有 back 段 ⇒ back；其余（向下/斜向/缺 back）⇒ front
		if dir.y < 0.0 and not _walk_back_frames.is_empty():
			seg = "back"
			frames = _walk_back_frames
			_sprite.flip_h = false
		else:
			seg = "front"
			frames = _walk_frames
			_sprite.flip_h = false
	if frames.is_empty():
		return
	# 🔴 W-C104：换段即重置帧序（不等 120ms）—— 四方向即时切换
	if seg != _active_seg:
		_active_seg = seg
		_frame_idx = 0
		_frame_last_ms = now_ms
		_sprite.texture = frames[0]
	elif now_ms - _frame_last_ms >= 120:
		_frame_last_ms = now_ms
		_frame_idx = (_frame_idx + 1) % frames.size()
		_sprite.texture = frames[_frame_idx]


## 🔴 W-C105：待机朝向目标（世界像素坐标；null/非 Vector2 ⇒ 无目标 ⇒ 正面 idle）。
##    静止时立刻换成对应方向的"站立帧"（对话中看对方 / 选中时看玩家）。
func set_facing_target(target_world_pos: Variant) -> void:
	if target_world_pos is Vector2:
		var d: Vector2 = (target_world_pos as Vector2) - position
		_look_dir = d if d.length() > 0.01 else Vector2.ZERO
	else:
		_look_dir = Vector2.ZERO
	if not _is_moving:
		_apply_idle_texture()


## 🔴 W-C105：待机贴图 —— 有朝向目标 ⇒ 用对应方向 walk 段**第 2 帧**（`[1]`，中性站姿）
##    当"站立朝向"；缺段 ⇒ 退回下一优先级；无目标 ⇒ `_idle_tex`（无 idle 退 walk 第 1 帧）。
func _apply_idle_texture() -> void:
	if _sprite == null or not is_instance_valid(_sprite):
		return
	# 🔴 W-C107：优先级 = 显式朝向目标(_look_dir) > 最后移动方向(_last_move_dir) > 正面 idle
	var eff_dir: Vector2 = _look_dir if _look_dir != Vector2.ZERO else _last_move_dir
	if eff_dir != Vector2.ZERO:
		if absf(eff_dir.x) > absf(eff_dir.y):
			if eff_dir.x < 0.0:
				# 看左：left 原生段优先；缺 ⇒ side 镜像
				if _walk_left_frames.size() > 1:
					_sprite.texture = _walk_left_frames[1]
					_sprite.flip_h = false
					return
				elif _walk_side_frames.size() > 1:
					_sprite.texture = _walk_side_frames[1]
					_sprite.flip_h = true
					return
			else:
				# 看右：side 段
				if _walk_side_frames.size() > 1:
					_sprite.texture = _walk_side_frames[1]
					_sprite.flip_h = false
					return
		else:
			if eff_dir.y < 0.0:
				# 看上：back 段
				if _walk_back_frames.size() > 1:
					_sprite.texture = _walk_back_frames[1]
					_sprite.flip_h = false
					return
			else:
				# 看下：front 段
				if _walk_frames.size() > 1:
					_sprite.texture = _walk_frames[1]
					_sprite.flip_h = false
					return
	_sprite.flip_h = false
	if _idle_tex != null:
		_sprite.texture = _idle_tex
	elif not _walk_frames.is_empty():
		_sprite.texture = _walk_frames[0]


## 注入世界层引用（由 `TownView` 调用）。注入后立刻同步一次位置。
func set_world_ref(w: IWorld) -> void:
	_world = w
	sync_from_world()


## 🔴 P1「乙」第 3 步的**核心**：从**世界状态**读玩家位置，写进 `position`（仅供渲染）。
##
## 降级（派单 §1① 的红线）：世界层**未就绪**时 `get_player_position()` 返回 `[]` ⇒
##   **不当作 `(0,0)`**，而是**整个不画**（`visible = false`）—— 画面不撒谎。
##
## ⚠️ 时机由 `TownView` 驱动（`_refresh()` / `_process()` 各调一次），
##    排在 `_update_follow_camera()` **之前** —— 让相机用的是**本帧**的位置。
func sync_from_world() -> void:
	if _world == null:
		_set_position_ready(false)
		return
	var p: Array = _world.get_player_position()
	if p.size() != 2:
		# 🔴 未就绪 / 非法 ⇒ 不画。绝不写 position = (0,0)（那会被当成"玩家在地图左上角"）
		_set_position_ready(false)
		return
	position = Vector2(float(p[0]), float(p[1]))
	_update_depth_z()   # 🔴 W-C108：Y-Sort —— 南（y 大）画在北之上，屋顶层再盖头顶
	_set_position_ready(true)


## 🔴 W-C108 Y-Sort：z_index = 10 + clampi(y*0.5, 0, 2400)。
##    全图 y∈[0,4800] ⇒ z∈[10,2410]；低于 BuildingRoofLayer(2500)、高于地图(0)。
func _update_depth_z() -> void:
	z_index = 10 + clampi(int(position.y * 0.5), 0, 2400)


## 位置可用性 + 可见性一起切（两者必须同进同退：不可用却可见 ⇒ 画在旧位置 = 撒谎）。
func _set_position_ready(ready: bool) -> void:
	if _pos_ready == ready and visible == ready:
		return
	_pos_ready = ready
	visible = ready
	queue_redraw()


## 当前是否有有效位置（验收用）。`false` ⇒ 本节点不可见。
func is_position_ready() -> bool:
	return _pos_ready


## 🔴 W-C110：进入/离开高草丛（`TownView._sync_tall_grass` 每帧驱动，幂等）。
##    进入 ⇒ 懒建 TallGrassCover 并显示；离开 ⇒ 隐藏（节点保留，零重复分配）。
func set_in_tall_grass(flag: bool) -> void:
	if _in_tall_grass == flag:
		return
	_in_tall_grass = flag
	if flag:
		_ensure_grass_cover()
	elif _grass_cover != null and is_instance_valid(_grass_cover):
		_grass_cover.visible = false


func is_in_tall_grass() -> bool:
	return _in_tall_grass


## 懒建高草遮挡层：tall_grass.png 的下半 16px（Rect2(0,16,32,16)）= 脚踝高度草叶，
## 盖在角色贴图下半身上 ⇒ 半身没草、上半身清晰（宝可梦绿宝石式）。
func _ensure_grass_cover() -> void:
	if _grass_cover != null and is_instance_valid(_grass_cover):
		_grass_cover.visible = true
		return
	var p := "res://assets/tiles/tall_grass.png"
	if not ResourceLoader.exists(p):
		return                      # 素材缺 ⇒ 只记状态不画遮挡（降级安全）
	var tex: Texture2D = load(p)
	if tex == null:
		return
	_grass_cover = Sprite2D.new()
	_grass_cover.name = "TallGrassCover"
	_grass_cover.texture = tex
	_grass_cover.region_enabled = true
	_grass_cover.region_rect = Rect2(0.0, 16.0, 32.0, 16.0)
	# 角色贴图（offset 0,-10 ⇒ 占 y∈[-26,6]）；遮挡层对齐底边、盖下半 16px ⇒ y∈[-10,6]
	_grass_cover.offset = Vector2(0.0, -2.0)
	_grass_cover.z_index = 1
	_grass_cover.visible = true
	add_child(_grass_cover)


## 🔴 W-C26 出生点：由 `TownView` 传入**居民聚集中心**（世界像素），**只生效一次**。
##
## 🔴 P1「乙」第 3 步：落点**写进世界状态**（派单 §2 note"落点现在要写进世界状态"），
##    不再直接设 `position`。世界层负责夹边界（🔴 `W-C66` 后为浮点、不取整），写完立刻回读。
##
## 🔴 为什么是 `TownView` 算好、这里只接一个坐标：`PlayerAvatar` **不该知道"居民"这个概念**
##    （它只管显示自己）—— 保持本文件可被整体替换（见文件头）。
##
## ⚠️ `_world == null` 时**直接返回、且不置 `_home_set`** —— 让 `TownView._arm_home_position()`
##    的"下一帧再试"语义仍然成立（它每帧都会跑）。若这里置了 `_home_set` 却写不进去，
##    出生点就**永久丢失**了。
func set_home_position(pos_px: Vector2) -> void:
	if _home_set:
		return
	if _world == null:
		return
	_home_set = true
	_world.set_player_position([pos_px.x, pos_px.y])
	sync_from_world()


## 出生点是否已落定（验收用）。
func is_home_set() -> bool:
	return _home_set


## 按**世界像素位移**移动 —— 🔴 不是直接改本地 `position`，而是**给世界层发意图**。
##
## 位移量由调用方按当前缩放折算（与 `TownView.pan_camera` 同口径）。
##
## 流程（三步，缺一不可）：
##   ① 从**世界状态**读当前位置（未就绪 ⇒ 不动：不崩、不当作 `(0,0)`）；
##   ② 加上位移，`set_player_position()` 交给世界层（**边界夹取在世界层**）；
##   ③ **立刻回读** —— 世界层可能夹取（🔴 `W-C66` 后为浮点、不取整），同帧把结果反映到渲染
##      （⇒ 验收不需要"再多跑一帧"才看到效果）。
func move_by(delta_px: Vector2) -> void:
	if _world == null or delta_px == Vector2.ZERO:
		return
	var cur: Array = _world.get_player_position()
	if cur.size() != 2:
		return
	_world.set_player_position([float(cur[0]) + delta_px.x, float(cur[1]) + delta_px.y])
	sync_from_world()


## 贴图就位判据（🔴 W-C104）：`_draw()` 与 `_process()` 共用同一份口径。
func _has_sprite() -> bool:
	return _sprite != null and is_instance_valid(_sprite) and _sprite.texture != null


func _draw() -> void:
	# 🔴 W-C104：贴图就位 ⇒ 色块与描边**都不画**（脚下无框）；
	#    只有素材缺失（兜底态）才画色块 + 黑边。
	if not _has_sprite():
		var r := Rect2(
			Vector2(-AVATAR_BLOCK_SIZE * 0.5, -AVATAR_BLOCK_SIZE * 0.5),
			Vector2(AVATAR_BLOCK_SIZE, AVATAR_BLOCK_SIZE)
		)
		draw_rect(r, AVATAR_COLOR, true)
		var border := Rect2(
			Vector2(-AVATAR_BLOCK_SIZE * 0.5, -AVATAR_BLOCK_SIZE * 0.5),
			Vector2(AVATAR_BLOCK_SIZE, AVATAR_BLOCK_SIZE)
		)
		draw_rect(border, AVATAR_BORDER_COLOR, false, AVATAR_BORDER_WIDTH)
