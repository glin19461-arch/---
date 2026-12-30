## 只处理调查中的人物位置、约定、旁证与消息范围。沿用案卷，不写入模拟日志。
extends RefCounted

const PEOPLE := {
	"res_02":"李婶", "res_08":"赵铁匠", "res_09":"孙婆婆", "res_05":"阿May",
	"res_10":"小满", "res_07":"阿岚", "res_06":"老陈", "res_04":"老周",
	"res_01":"王大爷", "res_03":"小林"
}
const PLACE := {
	"res_01":"木工坊", "res_02":"面包店", "res_03":"青云广场", "res_04":"小学",
	"res_05":"咖啡馆", "res_06":"茶馆", "res_07":"渡口", "res_08":"铁匠铺",
	"res_09":"土地庙", "res_10":"面馆", "stamp":"杂货铺", "meal":"渡口"
}
const SITE := {
	"res_01":Vector2(1636,2910), "res_02":Vector2(2336,2432), "res_03":Vector2(3270,2400),
	"res_04":Vector2(3020,3608), "res_05":Vector2(4096,2432), "res_06":Vector2(809,2320),
	"res_07":Vector2(5236,2464), "res_08":Vector2(1104,3060), "res_09":Vector2(3744,928),
	"res_10":Vector2(3100,1950), "stamp":Vector2(1168,2250), "meal":Vector2(5182,2358)
}
const SOURCES := {"S01":"res_02","S02":"meal","S03":"stamp","S04":"res_08","S05":"res_09","S06":"res_05"}
const PAIRS := {"bread":["S01","S02"],"tool":["S03","S04"],"lamp":["S05","S06"]}
const HOSTS := {"bread":"res_02","tool":"res_08","lamp":"res_09"}
const TITLES := {"bread":"少一个面包","tool":"谁换了钳口","lamp":"无名灯"}
const FINISH := {"bread":["reserve"],"tool":["after"],"lamp":["quiet","crowd"]}
const PUBLIC := ["S01","S02","S03","S04","E02","E03","E04","E05","E06","E10"]

static func fresh() -> Dictionary:
	return {"items":[],"jobs":{},"shown":{},"met":[],"pins":[],"invited":[],"lamp_date":-1}

static func spot(d: Dictionary, id: String) -> Vector2:
	if id=="res_10" and not ("D1" in d.marks or "together" in d.marks or "later" in d.marks or "noodle" in d.visited):
		return Vector2(4980,2396)
	if id=="res_03" and "public" in d.marks and "letter" not in d.marks:
		return Vector2.ZERO
	if id=="res_05" and "public" in d.marks and "letter" not in d.marks:
		return Vector2(3096,2436)
	if d.phase==5 and id in d.life.invited and can_attend(d,id):
		var i: int = PEOPLE.keys().find(id)
		return Vector2(4790+110*(i%5),2150 if i<5 else 2670)
	return SITE.get(id,Vector2.ZERO)

static func can_attend(d: Dictionary,id: String) -> bool:
	for job in HOSTS:
		if HOSTS[job]==id: return d.life.jobs.get(job) in FINISH[job]
	if id=="res_05" and "S06" not in d.life.items: return false
	return true

static func present(d: Dictionary, id: String) -> bool:
	if id not in SITE: return false
	if d.scene=="noodle": return id=="res_10"
	if d.scene=="archive": return id=="res_04"
	var point := spot(d,id)
	return point!=Vector2.ZERO and Vector2(d.x,d.y).distance_to(point)<=145.0

static func visible_item(d: Dictionary, id: String, item: String) -> bool:
	if id not in PEOPLE or (item not in d.proof and item not in d.life.items): return false
	if item in PUBLIC: return true
	match item:
		"E01","E07","E11": return id in ["res_07","res_06","res_04"]
		"E08","E09": return id=="res_03"
		"E12": return id=="res_04"
		"S05","S06": return id in ["res_05","res_09"]
	return false

static func heard(d: Dictionary,id: String) -> String:
	# 广场当面听见的只有阿May。跨时段才有二手消息，不转述私信内容。
	if "public" not in d.marks or id not in ["res_05","res_02","res_10"]: return ""
	if id!="res_05" and d.phase<=d.posted_at: return ""
	if "amends" in d.marks: return "cleared"
	return "heard" if id=="res_05" else "retold"

static func apply(d: Dictionary, verb: String, key: String, value: String) -> bool:
	if "opened" not in d.marks: return false
	var s: Dictionary = d.life
	var jobs: Dictionary = s.jobs
	if verb=="pin":
		if not key.is_valid_int() or str(int(key))!=key or int(key)<0 or int(key)>=d.log.size(): return false
		if key in s.pins: s.pins.erase(key)
		else: s.pins.append(key)
		return true
	if verb in ["meet","show","invite"]:
		if key not in PEOPLE or not present(d,key): return false
		if verb=="invite":
			if d.phase>=5 or key in s.invited or key in ["res_03","res_07","res_10","res_04","res_06"]: return false
			s.invited.append(key)
		if verb=="show":
			if not visible_item(d,key,value): return false
			if not s.shown.has(key): s.shown[key]=[]
			if value not in s.shown[key]: s.shown[key].append(value)
		if key not in s.met: s.met.append(key)
		return true
	if d.phase>=6: return false
	if verb=="take":
		if key not in SOURCES or key in s.items or not present(d,SOURCES[key]): return false
		if key=="S06" and "S05" not in s.items: return false
		if key=="S06" and "public" in d.marks and "letter" not in d.marks: return false
		s.items.append(key)
		return true
	if key not in HOSTS or not present(d,HOSTS[key]): return false
	var status: String = jobs.get(key,"")
	if verb=="promise":
		if value not in ["yes","later","no"] or status in FINISH[key] or status=="waiting" or value==status: return false
		jobs[key]=value
		return true
	if verb=="resolve":
		if status!="yes" or value not in FINISH[key]: return false
		for token in PAIRS[key]:
			if token not in s.items: return false
		if key=="lamp":
			s.lamp_date=mini(int(d.phase)+1,5)
			if value=="quiet":
				jobs.lamp="waiting"
				return true
		jobs[key]=value
		return true
	if verb=="keep" and key=="lamp" and status=="waiting" and d.phase>=s.lamp_date and "E09" in d.proof:
		jobs.lamp="quiet"
		return true
	return false

static func valid(d: Dictionary) -> bool:
	var s = d.get("life")
	if not s is Dictionary or not s.get("jobs") is Dictionary or not s.get("shown") is Dictionary: return false
	for field in ["items","met","pins","invited"]:
		if not s.get(field) is Array: return false
		var unique := {}
		for id in s[field]:
			if not id is String or id in unique: return false
			unique[id]=true
			if field=="pins":
				if not id.is_valid_int() or str(int(id))!=id or int(id)<0 or int(id)>=d.log.size(): return false
			elif field=="items":
				if id not in SOURCES: return false
			elif id not in PEOPLE: return false
	for id in s.invited:
		if id not in s.met or id in ["res_03","res_07","res_10","res_04","res_06"]: return false
	if "S06" in s.items and "S05" not in s.items: return false
	for id in s.shown:
		if id not in s.met or not s.shown[id] is Array: return false
		for token in s.shown[id]:
			if not token is String or s.shown[id].count(token)>1 or not visible_item(d,id,token): return false
	for job in s.jobs:
		if job not in PAIRS: return false
		var status = s.jobs[job]
		if status in ["yes","no","later"]: continue
		if status not in FINISH[job] and not (job=="lamp" and status=="waiting"): return false
		for item in PAIRS[job]:
			if item not in s.items: return false
	var day = s.get("lamp_date")
	if typeof(day) not in [TYPE_FLOAT,TYPE_INT] or day!=int(day): return false
	var lamp: String = s.jobs.get("lamp","")
	if lamp in ["quiet","waiting","crowd"]:
		if day<1 or day>5 or day>d.phase+1: return false
		if lamp=="quiet" and ("E09" not in d.proof or day>d.phase): return false
	elif day!=-1: return false
	return true
