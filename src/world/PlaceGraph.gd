## M2 · 地点连通图与寻路
##
## 🔴 归属模块：M2（世界状态层）
##
## 数据来源：config/places.json（归属 M5，M2 只读）
##   { "places": [ {id, name, rect:[x,y,w,h], tags:[], open_hours:[start,end], owner?} ], 
##     "edges":  [ {from, to, weight} ] }
##
## 🔴 契约 数据结构.md §10 的红线：**寻路必须走 edges 连通图，不得用直线距离代替**。
##    直线距离会穿墙 —— 这是明令禁止的做法，不是"精度差一点"的问题。
##
## 单位：rect 用**格**，不是像素。
class_name PlaceGraph
extends RefCounted


var _places: Array = []                       # 按 places.json 的顺序，元素是规范化后的 Place
var _by_id: Dictionary = {}                   # place_id -> Place
var _adj: Dictionary = {}                     # place_id -> { neighbor_id: weight }
var _owner_home: Dictionary = {}              # agent_id -> place_id（来自 Place.owner）


# ============================================================
# 装载
# ============================================================

## 从 places.json 的内容装载。返回本次装载的告警条数（0 = 全干净）。
func load_from(data: Dictionary) -> int:
	_places = []
	_by_id = {}
	_adj = {}
	_owner_home = {}

	var warnings := 0

	for raw in WorldConfigLoader.as_array(data.get("places", [])):
		if not (raw is Dictionary):
			warnings += 1
			continue
		var p: Dictionary = raw
		var pid := WorldConfigLoader.as_string(p.get("id", ""), "")
		if pid == "":
			warnings += 1
			continue
		var rect := WorldConfigLoader.as_int_array(p.get("rect", []))
		if rect.size() != 4:
			push_warning("PlaceGraph: 地点 %s 的 rect 长度不是 4，已跳过" % pid)
			warnings += 1
			continue
		var open_hours := WorldConfigLoader.as_int_array(p.get("open_hours", [0, 86400]))
		if open_hours.size() != 2:
			open_hours = [0, 86400]
		var tags: Array = []
		for t in WorldConfigLoader.as_array(p.get("tags", [])):
			tags.append(str(t))
		var place: Dictionary = {
			"id": pid,
			"name": WorldConfigLoader.as_string(p.get("name", pid), pid),
			"rect": rect,
			"tags": tags,
			"open_hours": open_hours,
		}
		if _by_id.has(pid):
			push_warning("PlaceGraph: 地点 id 重复：%s（后者覆盖前者）" % pid)
			warnings += 1
		else:
			_places.append(place)
		_by_id[pid] = place
		_adj[pid] = {}
		var owner := WorldConfigLoader.as_string(p.get("owner", ""), "")
		if owner != "":
			_owner_home[owner] = pid

	# 边：无向图，每条只写一次 —— 两个方向都要能走
	for raw_e in WorldConfigLoader.as_array(data.get("edges", [])):
		if not (raw_e is Dictionary):
			warnings += 1
			continue
		var e: Dictionary = raw_e
		var a := WorldConfigLoader.as_string(e.get("from", ""), "")
		var b := WorldConfigLoader.as_string(e.get("to", ""), "")
		var w := WorldConfigLoader.as_float(e.get("weight", 1.0), 1.0)
		if w <= 0.0:
			w = 1.0
		if a == "" or b == "" or not _by_id.has(a) or not _by_id.has(b):
			push_warning("PlaceGraph: 边引用了不存在的地点（%s -> %s），已跳过" % [a, b])
			warnings += 1
			continue
		if a == b:
			warnings += 1
			continue
		_adj[a][b] = w
		_adj[b][a] = w

	return warnings


# ============================================================
# 查询
# ============================================================

func place_count() -> int:
	return _places.size()


func has_place(place_id: String) -> bool:
	return _by_id.has(place_id)


## 契约 §2.3 的 get_place() 只允许这 4 个键：id / name / rect / tags。
func get_place(place_id: String) -> Dictionary:
	if not _by_id.has(place_id):
		return {}
	var p: Dictionary = _by_id[place_id]
	return {
		"id": str(p["id"]),
		"name": str(p["name"]),
		"rect": (p["rect"] as Array).duplicate(),
		"tags": (p["tags"] as Array).duplicate(),
	}


func place_name(place_id: String) -> String:
	if not _by_id.has(place_id):
		return ""
	return str(_by_id[place_id]["name"])


func rect_of(place_id: String) -> Array:
	if not _by_id.has(place_id):
		return []
	return (_by_id[place_id]["rect"] as Array).duplicate()


## 全部地点 id，顺序与 places.json 一致
func all_place_ids() -> PackedStringArray:
	var out := PackedStringArray()
	for p in _places:
		out.append(str(p["id"]))
	return out


## 全部地点（供快照用，只含契约 §6 的 4 个键）
func all_places_minimal() -> Array:
	var out: Array = []
	for p in _places:
		out.append({
			"id": str(p["id"]),
			"name": str(p["name"]),
			"rect": (p["rect"] as Array).duplicate(),
			"tags": (p["tags"] as Array).duplicate(),
		})
	return out


## 该坐标落在哪个地点内；不在任何地点内返回 ""
func get_place_at(position: Vector2i) -> String:
	for p in _places:
		var r: Array = p["rect"]
		var x := int(r[0])
		var y := int(r[1])
		var w := int(r[2])
		var h := int(r[3])
		if position.x >= x and position.x < x + w and position.y >= y and position.y < y + h:
			return str(p["id"])
	return ""


## 地点矩形中心（格）。不住在任何地点内时的兜底坐标也用它。
func center_of(place_id: String) -> Vector2i:
	var r := rect_of(place_id)
	if r.size() != 4:
		return Vector2i.ZERO
	return Vector2i(int(r[0]) + int(r[2]) / 2, int(r[1]) + int(r[3]) / 2)


func neighbors(place_id: String) -> Array:
	if not _adj.has(place_id):
		return []
	var out: Array = []
	for k in (_adj[place_id] as Dictionary).keys():
		out.append(str(k))
	return out


func edge_exists(a: String, b: String) -> bool:
	if not _adj.has(a):
		return false
	return (_adj[a] as Dictionary).has(b)


func edge_weight(a: String, b: String) -> float:
	if not edge_exists(a, b):
		return -1.0
	return float((_adj[a] as Dictionary)[b])


## 某居民的家（places.json 里 owner 指向该居民的地点）；没有则 ""
func home_of(agent_id: String) -> String:
	return str(_owner_home.get(agent_id, ""))


func is_open(place_id: String, game_seconds: int) -> bool:
	if not _by_id.has(place_id):
		return false
	var oh: Array = _by_id[place_id]["open_hours"]
	var s := int(oh[0])
	var e := int(oh[1])
	if e <= s:
		return true
	return game_seconds >= s and game_seconds < e


func has_tag(place_id: String, tag: String) -> bool:
	if not _by_id.has(place_id):
		return false
	return (_by_id[place_id]["tags"] as Array).has(tag)


# ============================================================
# 寻路（Dijkstra，走 edges）
# ============================================================
# 🔴 契约 §10：不得用直线距离代替。下面全程只在 _adj 上走。

## 返回地点 id 序列（含起点终点）；不可达返回空数组。
## from == to 时返回单元素数组。
func find_path(from_place: String, to_place: String) -> PackedStringArray:
	var empty := PackedStringArray()
	if not _by_id.has(from_place) or not _by_id.has(to_place):
		return empty
	if from_place == to_place:
		var same := PackedStringArray()
		same.append(from_place)
		return same

	var n: int = _by_id.size()
	var dist: Dictionary = {}
	var prev: Dictionary = {}
	var visited: Dictionary = {}
	for pid in _by_id.keys():
		dist[pid] = INF
	dist[from_place] = 0.0

	# 🔴 循环上界 = 地点数。不用 while true —— 解析失败会让 Godot 空转不退出
	#    （开发日志里记过两次这个坑：M1 一次、M6 一次）。
	for _round in range(n):
		var cur := ""
		var best := INF
		for pid in dist.keys():
			if visited.has(pid):
				continue
			var d := float(dist[pid])
			if d < best:
				best = d
				cur = str(pid)
		if cur == "":
			break
		if cur == to_place:
			break
		visited[cur] = true
		var nbrs: Dictionary = _adj.get(cur, {})
		for nb in nbrs.keys():
			var nbs := str(nb)
			if visited.has(nbs):
				continue
			var nd := float(dist[cur]) + float(nbrs[nb])
			if nd < float(dist[nbs]):
				dist[nbs] = nd
				prev[nbs] = cur

	if not prev.has(to_place):
		return empty

	# 回溯。同样用有界循环，防止任何形式的死循环。
	var chain: Array = []
	var node := to_place
	var guard := 0
	while node != from_place and guard <= n:
		chain.append(node)
		if not prev.has(node):
			return empty
		node = str(prev[node])
		guard += 1
	if node != from_place:
		return empty
	chain.append(from_place)
	chain.reverse()

	var out := PackedStringArray()
	for c in chain:
		out.append(str(c))
	return out


## 按 edges 上的路径成本找"最近的"某个 tag 地点（如最近的 food 点）。
## 找不到返回 ""。
func nearest_with_tag(from_place: String, tag: String, require_open: bool, game_seconds: int) -> String:
	var best_id := ""
	var best_cost := INF
	for p in _places:
		var pid := str(p["id"])
		if not (p["tags"] as Array).has(tag):
			continue
		if require_open and not is_open(pid, game_seconds):
			continue
		if pid == from_place:
			return pid
		var path := find_path(from_place, pid)
		if path.is_empty():
			continue
		var cost := path_cost(path)
		if cost < best_cost:
			best_cost = cost
			best_id = pid
	return best_id


## 一条路径的总成本（逐跳权重求和）
func path_cost(path: PackedStringArray) -> float:
	if path.size() < 2:
		return 0.0
	var total := 0.0
	for i in range(path.size() - 1):
		var w := edge_weight(str(path[i]), str(path[i + 1]))
		if w < 0.0:
			return INF          # 路径里出现了 edges 上不存在的跳 —— 说明寻路有 bug
		total += w
	return total


## 路径是否每一步都存在于 edges 里（穿墙检测用）
func path_is_connected(path: PackedStringArray) -> bool:
	if path.size() < 2:
		return true
	for i in range(path.size() - 1):
		if not edge_exists(str(path[i]), str(path[i + 1])):
			return false
	return true


## 从 from_place 出发，离 target_place 按路径成本"最远"的邻居（avoid 动作用）。
## 确定性：成本并列时取 id 字典序最小的。
func farthest_neighbor_from(from_place: String, target_place: String) -> String:
	var nbrs := neighbors(from_place)
	var best_id := ""
	var best_cost := -1.0
	var sorted_nbrs: Array = nbrs.duplicate()
	sorted_nbrs.sort()
	for nb in sorted_nbrs:
		var nbs := str(nb)
		var path := find_path(nbs, target_place)
		var cost := INF
		if not path.is_empty():
			cost = path_cost(path)
		if cost > best_cost:
			best_cost = cost
			best_id = nbs
	return best_id
