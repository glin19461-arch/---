## 时长、路径长度和巡更信号仅用于演出。日期与结论由原件和案卷决定。
extends RefCounted
const SIGNALS := [
	[0.0,"wood","20:34　木梆　● ○"],
	[0.36,"wood","20:34　木梆　● ●"],
	[1.38,"whistle","20:42　短哨　● ○ ○"],
	[1.71,"whistle","20:42　短哨　● ● ○"],
	[2.04,"whistle","20:42　短哨　● ● ●"],
	[3.22,"bell","20:48　渡铃　◆"]
]

static func distance(path: PackedVector2Array,from: Vector2) -> float:
	var total := 0.0
	for p in path:
		total+=absf(p.x-from.x)+absf(p.y-from.y)
		from=p
	return total

static func travel(total: float,left: float) -> float:
	if total<=0: return 0.0
	return clampf(1.0-left/total,0.0,1.0)

static func step(diff: Vector2,dt: float,speed: float) -> Vector2:
	var axis := Vector2(diff.x,0) if absf(diff.x)>0.05 else Vector2(0,diff.y)
	return axis.limit_length(speed*clampf(dt,0.0,0.04))
