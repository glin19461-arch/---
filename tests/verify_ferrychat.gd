## 只在无密钥的临时副本里运行。最后一项用真实网关 + 内置 mock 验证 500 不重发。
extends SceneTree
const Chat = preload("res://src/agents/FerryChat.gd")
const Neighbours = preload("res://src/agents/FerryNeighbours.gd")
const Life = preload("res://src/world/FerryLife.gd")
var failed := 0
var count := 0

class Recorder:
	var sent := 0
	var available := true
	var pack := {}
	func is_available() -> bool: return available
	func get_provider_object(): return self
	func estimate_tokens(_pack) -> int: return 90
	func request(prompt,_schema,_meta) -> int:
		sent+=1
		pack=prompt
		return sent

func _initialize() -> void:
	process_frame.connect(_run,CONNECT_ONE_SHOT)

func _check(id: String,yes: bool) -> void:
	print(("PASS " if yes else "FAIL ")+id+" 走访与闲聊")
	count+=1
	if not yes: failed+=1

func _run() -> void:
	var id := "res_02"
	var g := Recorder.new()
	var c := Chat.new()
	c.start(g,id,"早安","清晨")
	_check("C01",g.sent==0)
	g=Recorder.new()
	c=Chat.new()
	c.enabled=true
	g.available=false
	c.start(g,id,"今天下雨吗","清晨")
	_check("C02",g.sent==0 and c.used==0)
	g=Recorder.new()
	c.start(g,id,"船上有谁？","清晨")
	_check("C03",g.sent==0 and Chat.plot("获救者的姓名"))
	g=Recorder.new()
	c=Chat.new()
	c.enabled=true
	c.limit=1
	c.start(g,id,"早安","清晨")
	c.start(g,id,"喝茶吗","午后")
	_check("C04",g.sent==1 and c.used==1)
	g=Recorder.new()
	c=Chat.new()
	c.enabled=true
	var old := c.start(g,id,"喝茶吗","清晨")
	var current := c.start(g,id,"早安","午后")
	_check("C05",not c.active(id,old) and not c.active("res_08",current) and c.active(id,current))
	var reply := {"ok":true,"data":{"line":"芝麻烧饼还有呢。"},"request_id":1}
	_check("C06",c.finish(id,current,reply)=="" and c.active(id,current))
	c=Chat.new()
	c.enabled=true
	current=c.start(g,id,"早安","午后")
	c.cancel()
	_check("C07",not c.active(id,current) and c.pending==0 and c.actor=="")
	current=c.start(g,id,"赶集吗","午后")
	reply.request_id=g.sent
	reply.data.line="那张船票在我手里。"
	_check("C08",c.finish(id,current,reply)=="")
	current=c.start(g,id,"去哪儿吃饭","午后")
	reply.request_id=g.sent
	reply.data.line="隔壁的馄饨不错。"
	_check("C09",c.finish(id,current,reply)==reply.data.line and not c.active(id,current))
	var ok := Life.PEOPLE.size()==10
	for who in Life.PEOPLE:
		var d := {"log":[],"phase":0,"marks":[],"proof":[],"life":Life.fresh()}
		var a := Neighbours.followup(d,who)
		d.log.append({"who":"我","text":a[0],"id":"res_03" if who!="res_03" else "res_04","scope":"追问"})
		ok=ok and Neighbours.followup(d,who)==a
		d.log.append({"who":"我","text":a[0],"id":who,"scope":"追问"})
		var b := Neighbours.followup(d,who)
		d.log.append({"who":"我","text":b[0],"id":who,"scope":"追问"})
		var next := Neighbours.followup(d,who)
		ok=ok and a[0]!=b[0] and b[0]!=next[0] and a[0]!=next[0] and not next[1].is_empty()
	_check("C10",ok)
	var gateway=root.get_node("LLMGateway")
	gateway.set_provider("mock")
	if gateway.get_active_provider()!="mock":
		quit(2)
		return
	gateway.set_mock_fault(MockProvider.FAULT_HTTP_500,1)
	c=Chat.new()
	c.enabled=true
	current=c.start(gateway,id,"今天天气真好","午后")
	var result: Dictionary={}
	var deadline := Time.get_ticks_msec()+12000
	while current>0 and Time.get_ticks_msec()<deadline:
		result=gateway.get_last_result(c.pending)
		if not result.is_empty(): break
		await process_frame
	_check("C11",current>0 and not result.get("ok",true) and result.get("attempts")==1 and result.get("provider")=="mock")
	print("街坊闲聊：通过 %d / 失败 %d" % [count-failed,failed])
	quit(0 if count==11 and failed==0 else 1)
