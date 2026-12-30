## 调查进度的可达性、证据依赖和发布范围。此类不持有界面或世界的引用。
extends RefCounted

const PERIODS := ["第一日 · 清晨", "第一日 · 午后", "第一日 · 夜访", "第二日 · 清晨", "第二日 · 午后", "第二日 · 揭幕前", "次晨 · 回访"]
const CHAPTERS := ["半碗面","空船的铃声","没写完的名字","留在展牌上的话"]
const FINALS := {"lamp":"留一盏灯","voice":"有人应声","hold":"暂不落款"}
const NEED := {
	"D2":["D1","E04","E06","E07"], "D3":["D2","E08","E09","E10","E11"],
	"D4":["D3","E12"]
}
const SOLUTION := {
	"D2":["east","empty","rescue"],
	"D3":["lin","post","chuan"],
	"D4":["total","removed","unsigned"]
}
const NEXT_PHASE := ["D1","D1","E06","D2","D3","D4"]
const PROOF := ["E04","E06","E07","E08","E09","E10","E11","E12"]
const MARKS := ["D2","D3","D4","directory","public","private","amends","draft","consent","declined","letter","witnessed","playback","revisited","credits"]
const ROOMS := ["town","noodle","archive"]
const ARCHIVE := Vector2(640,580)
const EXIT := Vector2(2920,3600)
const ORDER := ["box","noodle","dock","school","watch","workshop","clinic","plaza"]
const SITE := {"school":Vector2(2920,3552),"watch":Vector2(720,2256),
	"workshop":Vector2(1536,2856),"clinic":Vector2(3424,3592),"plaza":Vector2(3180,2370)}
const INSIDE := {"files":Vector2(823,337),"teacher":Vector2(476,346)}
const TASKS := {
	"E04":"去青云小学核对首航回执", "E07":"凭旧票压纹，去旧票箱找底联",
	"E06":"夜访老街茶馆，核对回埠的梆声", "E08":"带底联去卫生所，核对担架过板时间",
	"directory":"带铜牌记录查广场的商户名录","E09":"在广场约小林，核实伤者身份",
	"E10":"去木工坊，查验乙三位残桩","E11":"请阿岚在渡口复述靠岸经过",
	"E12":"回小学找老周，对照删节与原稿"
}
const WHERE := {"E04":"school","E07":"box","E06":"watch","E08":"clinic","directory":"plaza","E09":"plaza","E10":"workshop","E11":"dock","E12":"school"}

static func owns(d: Dictionary, key: String) -> bool:
	return key in d.marks or key in d.proof

static func ready(d: Dictionary, code: String) -> bool:
	if code not in NEED: return false
	for k in NEED[code]:
		if not owns(d,k): return false
	return true

static func chapter(d: Dictionary) -> int:
	if owns(d,"D3"): return 4
	if owns(d,"D2"): return 3
	if owns(d,"D1"): return 2
	return 1

static func objective(d: Dictionary) -> String:
	if d.ending != "": return "post"
	if not owns(d,"D1"): return "initial"
	if not owns(d,"E04"): return "E04"
	if not owns(d,"E07"): return "E07"
	if d.phase < 2: return "time"
	if not owns(d,"E06"): return "E06"
	if not owns(d,"D2"): return "D2"
	if d.phase < 3: return "time"
	for key in ["E08","directory","E09","E10","E11","D3"]:
		if not owns(d,key): return key
	if d.phase < 4: return "time"
	if not owns(d,"E12"): return "E12"
	if not owns(d,"D4"): return "D4"
	if d.phase < 5: return "time"
	return "publish"

static func step(d: Dictionary) -> String:
	var code := objective(d)
	if code == "time": return "打开手账，前往"+PERIODS[int(d.phase)+1]
	if code == "post": return "到渡口读展牌，或回面馆给母亲写信"
	if code == "publish": return "到渡口校订展牌，决定如何发表"
	if code == "E09" and owns(d,"public"): return "等到午后，向阿May 取信" if d.phase < 4 else "到广场找阿May 取回密封的自述"
	if code in NEED: return "打开手账，复原"+str({"D2":"当晚航次","D3":"落水顺序","D4":"纪要原文"}[code])
	return TASKS.get(code,"查阅手账")

static func advance(d: Dictionary) -> bool:
	var phase := int(d.phase)
	if phase >= 5 or not owns(d,NEXT_PHASE[phase]): return false
	d.phase = phase + 1
	d.hint = 0
	return true

## 按位验证，不接受只凑齐道具的答案。前缀保存在案卷中。
static func place(d: Dictionary, code: String, token: String) -> bool:
	if not ready(d,code) or owns(d,code): return false
	var row: Array = d.layout[code]
	if token == "undo":
		if row.is_empty(): return false
		row.pop_back()
		return true
	if row.size() >= SOLUTION[code].size() or token != SOLUTION[code][row.size()]: return false
	row.append(token)
	if row.size() == SOLUTION[code].size():
		d.marks.append(code)
		d.hint = 0
	return true

static func validate(d: Dictionary) -> bool:
	if typeof(d.phase) not in [TYPE_INT,TYPE_FLOAT] or d.phase != int(d.phase) or d.phase < 0 or d.phase > 6: return false
	if not d.layout is Dictionary or not d.ending is String: return false
	for i in int(d.phase):
		if not owns(d,NEXT_PHASE[i]): return false
	for code in SOLUTION:
		var row = d.layout.get(code)
		if not row is Array or row.size() > SOLUTION[code].size(): return false
		if not row.is_empty() and not ready(d,code): return false
		if row != SOLUTION[code].slice(0,row.size()): return false
		if owns(d,code) != (row.size() == SOLUTION[code].size()): return false
	if d.scene == "archive" and not owns(d,"opened"): return false
	if owns(d,"E04") and not owns(d,"opened"): return false
	if owns(d,"E07") and not owns(d,"paired"): return false
	if owns(d,"E06") and d.phase < 2: return false
	if owns(d,"E08") and (not owns(d,"D2") or d.phase < 3): return false
	if owns(d,"directory") and not owns(d,"E08"): return false
	if owns(d,"public") and not owns(d,"directory"): return false
	if owns(d,"public") and owns(d,"private"): return false
	if owns(d,"public"):
		# JSON 数值读取后为浮点数。数值相等且是完整时段才合法。
		var posted = d.get("posted_at",-1)
		if typeof(posted) not in [TYPE_INT,TYPE_FLOAT] or (posted!=3 and posted!=4) or posted>d.phase: return false
	if owns(d,"letter") and d.phase < 4: return false
	if owns(d,"private") and not owns(d,"directory"): return false
	if owns(d,"letter") and not owns(d,"public"): return false
	if owns(d,"E09") != (owns(d,"private") or owns(d,"letter")): return false
	if owns(d,"E11") != (owns(d,"witnessed") or owns(d,"playback")): return false
	if owns(d,"E11") and (not owns(d,"D2") or d.phase < 3): return false
	if owns(d,"E12") and (not owns(d,"D3") or d.phase < 4): return false
	if owns(d,"amends") and not owns(d,"letter"): return false
	if owns(d,"draft") and (not owns(d,"D4") or (owns(d,"public") and not owns(d,"amends"))): return false
	if owns(d,"consent") and (not owns(d,"draft") or owns(d,"declined")): return false
	if owns(d,"declined") and not owns(d,"draft"): return false
	if d.ending == "voice" and not owns(d,"consent"): return false
	if d.phase == 6: return d.ending in FINALS
	return d.ending == "" and not owns(d,"revisited") and not owns(d,"credits")
