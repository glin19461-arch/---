## 每次主动发送最多一个请求。仅传本次自由输入和公开的人物设定。
extends RefCounted
const Cast = preload("res://src/agents/FerryNeighbours.gd")
const Life = preload("res://src/world/FerryLife.gd")
const SUBJECTS := ["船","渡","票","钳","救","身份","死","签","名","谁","约","证","案","真相","水灾","汛","溺","伤","展","灯","当年","林家","当晚","说过","秘密","乘客","落水","事故","调查","叛","凶","口供","私","赔","原谅","方棠","许川","泵","哨","桩","六年","假","册","时间","几点","几人","原因","哪天","纪要","上岸","留餐","后悔","小满","阿May","阿岚","小林","老陈","李婶","王大爷","孙婆婆","铁匠","老周"]
var enabled := false
var used := 0
var limit := 3
var serial := 0
var actor := ""
var pending := 0

func cancel() -> void:
	serial+=1
	actor=""
	pending=0

static func plot(text: String) -> bool:
	for word in SUBJECTS:
		if word in text: return true
	for digit in "0123456789一二三四五六七八九十":
		if digit in text: return true
	return false

static func local_reply(id: String,text: String) -> String:
	if plot(text): return "这得对着原件问。你想听我亲眼见过的事，还是有东西拿给我看？"
	if "谢谢" in text or "再见" in text: return "慢走。下次路过，记得叫我一声。"
	if "天气" in text or "雨" in text: return "屋檐还滴着水，青石板滑。要是没伞，就在我这儿歇一会儿。"
	if "你好" in text or "早安" in text: return "认出你了，小时候总爱在街口跑。"+str(Cast.LINES[id][4])
	return Cast.LINES[id][4]

func start(gateway,id: String,text: String,period: String) -> int:
	cancel()
	if id not in Life.PEOPLE or not enabled or used>=limit or text.strip_edges()=="" or text.length()>80 or plot(text): return 0
	if gateway==null or gateway.get_provider_object()==null or not gateway.get_provider_object().is_available(): return 0
	var instruction := "你是青云镇的%s，职业是%s。现在是%s。只能闲聊天气、手艺和日常，不能谈案件、指认任何人、约定或引入新事实。口吻参考「%s」。仅输出 JSON 对象，字段 line 为不超过三十个汉字的一句话。" % [Life.PEOPLE[id],Cast.LINES[id][0],period,Cast.LINES[id][4]]
	var pack := {"blocks":[{"label":"persona","text":instruction,"trim_priority":0}],
		"history":[{"role":"user","content":text}],"max_output_tokens":110}
	var schema := {"name":"ferry_chat","required":["line"],"types":{"line":"string"}}
	if gateway.estimate_tokens(pack)>600: return 0
	var rid: int=gateway.request(pack,schema,{"agent_id":id,"call_type":"dialogue","player_initiated":true,"single_attempt":true,"trigger":"ferry_chat"})
	if rid<=0: return 0
	used+=1
	pending=rid
	actor=id
	return serial

func active(id: String,turn: int) -> bool:
	return enabled and pending>0 and turn==serial and id==actor

func finish(id: String,turn: int,result: Dictionary) -> String:
	if not active(id,turn) or result.get("request_id")!=pending: return ""
	cancel()
	if not result.get("ok") or not result.get("data") is Dictionary: return ""
	var line = result.data.get("line")
	if not line is String or line.length()>48 or plot(line) or "\n" in line: return ""
	return line.strip_edges()
