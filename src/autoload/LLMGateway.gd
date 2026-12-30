## LLM 统一出海口（Autoload 单例名：LLMGateway）
##
## 🔴 归属模块：M1（LLM 接口层）
##    已实现 ILlm 契约（src/contract/ILlm.gd）。M0 阶段这里是占位骨架，本次填实。
##
## 职责：
##   · 实现 ILlm 契约
##   · 请求队列 + 并发控制（默认上限 3，HTTPRequest 节点池）
##   · prompt 组装裁剪（按 trim_priority，交给 PromptAssembler）
##   · JSON 剥围栏 + schema 校验 + 白名单 + 失败重试（交给 JSONValidator）
##   · 令牌桶配额、日成本熔断（交给 EconomyGuard）
##   · 调用日志 llm_calls.jsonl（交给 CallLog）
##
## 🔴 禁止：本层不得含任何游戏业务语义（不懂"居民""日程"是什么）。
##    meta 里的 agent_id / call_type 只用来分类记账，M1 不解释它们的含义。
##
## 配置来源：config/llm_config.json
## 密钥来源：环境变量 或 secrets/secrets.json（已 gitignore）
##
## 契约参考：
##   docs/契约/接口定义.md   §4 I-LLM
##   docs/契约/数据结构.md   §4 PromptPack / §5 Schema 与 LLMResult
##
## ============================================================
## 几个刻意的实现选择（改动前先看这里）
## ============================================================
##
## ① **全异步，绝不阻塞主线程。**
##    request() 只做校验、裁剪、入队，立刻返回 request_id。
##    真正发请求的是 HTTPRequest 节点（引擎原生异步），响应走信号回调。
##    连 Mock 都刻意延后一帧才回调 —— 否则调用方会写出
##    "调用完立刻用结果"的同步代码，等真 API 接上就全崩。
##
## ② **重试只重试"有救"的失败。**
##    超时 / 400 / 401 / 403 一律不重试（见 LLMProvider.is_retryable）。
##    只对 429、5xx、连接故障、JSON 不合法、schema 不符重试。
##    重试次数取 config 的 max_retries（默认 2，即最多 3 次尝试），
##    退避间隔取 retry_backoff_sec（默认 1s、3s）。
##    ⚠️ 注意：文档 docs/模块划分与并行开发.md 里写的"重试 1 次"与 config 不一致，
##    以 config 为准（config 是数据，改起来不用动代码）。
##
## ③ **重试时往 prompt 里加纠正提示**（契约文档里承诺过这条）：
##    上一次输出不合法时，末尾追加一条 user 消息说明错在哪。
##    实测比"原样重发"有效得多。
##
## ④ **配额在入队时扣，不等成功。**
##    否则同一帧涌入 10 个请求时，前 10 个都会通过，配额形同虚设。
##
## ⑤ **prompt 超预算 = 拒绝**，返回 0 并发 quota_exceeded（契约 §4.1 的约定）。
##    这不是"每个居民的小时配额"，是"这次请求的上下文塞不下"。
##    两者共用同一个信号 —— 契约就是这么定的，别自行发明新信号。
##
## ⑥ **熔断只报数，不做业务决策。**
##    成本超限时 M1 拒发 + 发 cost_threshold_reached，至于"切离线模式"
##    是 M2/M3 的事（config 注释里也是这么写的）。
extends ILlm


const CONFIG_PATH := "res://config/llm_config.json"
const SECRETS_PATH := "res://secrets/secrets.json"
const SECRETS_FALLBACK_PATH := "user://secrets.json"

## 最近结果最多留多少条，供排查用（防止长时间运行内存涨）
const RECENT_MAX := 128


# ============================================================
# 配置
# ============================================================

var _cfg: Dictionary = {}
var _provider: LLMProvider = null
var _economy: EconomyGuard = null
var _call_log: CallLog = null

var _max_concurrency: int = 3
var _max_prompt_tokens: int = 6000
var _timeout_sec: float = 10.0
var _max_retries: int = 2
var _backoff: Array = [1.0, 3.0]
var _default_max_output_tokens: int = 400
var _temp_normal: float = 0.4
var _temp_high: float = 0.8
var _fail_streak_limit: int = 3


# ============================================================
# 运行时状态
# ============================================================

## HTTPRequest 节点池（并发上限个）
var _http_pool: Array = []
var _http_busy: Dictionary = {}      # instance_id -> true
var _http_jobs: Dictionary = {}      # instance_id -> job
var _active_http: int = 0

## 待发队列（FIFO；重试任务走 push_front 插队）
var _queue: Array = []

## 进行中的任务：request_id -> job
var _running: Dictionary = {}

## Mock 待回调任务
var _mock_pending: Array = []
var _mock_drain_scheduled: bool = false

var _next_request_id: int = 1
var _fail_streak: int = 0
var _pumping: bool = false

## request_id -> LLMResult，仅保留最近 RECENT_MAX 条（非契约，供排查）
var _recent: Dictionary = {}
var _recent_order: Array = []


func _ready() -> void:
	_cfg = strip_underscore_keys(_load_dict(CONFIG_PATH))
	if _cfg.is_empty():
		push_error("LLMGateway: 读不到或解析不了 %s —— M1 无法工作，所有请求都会返回 0" % CONFIG_PATH)
		return

	_max_concurrency = maxi(1, int(_cfg.get("max_concurrency", 3)))
	_max_prompt_tokens = int(_cfg.get("max_prompt_tokens", 6000))
	_timeout_sec = float(_cfg.get("timeout_sec", 10.0))
	_max_retries = maxi(0, int(_cfg.get("max_retries", 2)))
	_default_max_output_tokens = maxi(1, int(_cfg.get("max_output_tokens", 400)))

	if _cfg.get("retry_backoff_sec") is Array:
		var raw: Array = _cfg["retry_backoff_sec"]
		if not raw.is_empty():
			_backoff = []
			for v in raw:
				_backoff.append(float(v))

	if _cfg.get("temperature") is Dictionary:
		var temps: Dictionary = _cfg["temperature"]
		_temp_normal = float(temps.get("normal", ContractTypes.TEMPERATURE_NORMAL))
		_temp_high = float(temps.get("high_tension", ContractTypes.TEMPERATURE_HIGH_TENSION))

	if _cfg.get("fallback") is Dictionary:
		var fb: Dictionary = _cfg["fallback"]
		_fail_streak_limit = int(fb.get(
			"fail_streak_to_low_power", ContractTypes.FAIL_STREAK_TO_LOW_POWER))

	_economy = EconomyGuard.new()
	_economy.configure(_cfg)

	_call_log = CallLog.new()
	if _cfg.get("logging") is Dictionary:
		_call_log.configure(_cfg["logging"])

	_build_http_pool()

	var want := str(_cfg.get("active_provider", "mock"))
	set_provider(want)
	if _provider == null:
		push_warning("LLMGateway: provider '%s' 不可用，回退到 mock" % want)
		set_provider("mock")

	print("[LLMGateway] 就绪：%s ｜ 并发上限 %d ｜ 输入预算 %d token ｜ HTTP 池 %d ｜ 调用日志 %s"
		% [
			get_active_provider(),
			_max_concurrency,
			_max_prompt_tokens,
			_http_pool.size(),
			"开" if (_call_log != null and _call_log.enabled) else "关",
		])


func _build_http_pool() -> void:
	for i in _max_concurrency:
		var http := HTTPRequest.new()
		http.name = "HttpSlot%d" % i
		http.timeout = _timeout_sec
		http.accept_gzip = true
		http.request_completed.connect(_on_http_completed.bind(http))
		add_child(http)
		_http_pool.append(http)


# ============================================================
# Provider 管理
# ============================================================

## 切换模型服务商："deepseek" | "doubao" | "qwen" | "mock"
## 名字不存在时忽略并打 WARNING（契约要求）。
func set_provider(provider_name: String) -> void:
	if _cfg.is_empty():
		push_warning("LLMGateway.set_provider: 配置没加载成功，忽略切换请求")
		return

	if not ContractTypes.PROVIDERS.has(provider_name):
		push_warning("LLMGateway.set_provider: 未知 provider '%s'（可选：%s），已忽略"
			% [provider_name, ", ".join(PackedStringArray(ContractTypes.PROVIDERS))])
		return

	var providers: Dictionary = {}
	if _cfg.get("providers") is Dictionary:
		providers = _cfg["providers"]

	if not (providers.get(provider_name) is Dictionary):
		push_warning("LLMGateway.set_provider: config 里没有 providers.%s，已忽略" % provider_name)
		return

	var seg: Dictionary = providers[provider_name]
	var p: LLMProvider = null
	match provider_name:
		"mock":
			p = MockProvider.new()
		"deepseek":
			p = DeepSeekProvider.new()
		_:
			# 豆包 / 通义都是 OpenAI 兼容接口，基类直接可用
			p = LLMProvider.new()

	p.setup(provider_name, seg)

	if not p.is_offline():
		p.api_key = _load_api_key(provider_name, p.api_key_env)
		if p.api_key == "":
			push_warning("LLMGateway: provider '%s' 没有 API Key（环境变量 %s 与 secrets/secrets.json 都没有）—— 请求会直接失败"
				% [provider_name, p.api_key_env])

	_provider = p

	if not _queue.is_empty() or not _running.is_empty():
		push_warning("LLMGateway.set_provider: 切换时还有 %d 个排队 / %d 个进行中的请求，未完成的部分会用新 provider 发出去"
			% [_queue.size(), _running.size()])


func get_active_provider() -> String:
	if _provider == null:
		return ""
	return _provider.provider_name


func get_provider_model() -> String:
	if _provider == null:
		return ""
	return _provider.model


## 当前 provider 实例（非契约）。给测试与 M6 观测用，正常业务代码不该碰它。
func get_provider_object() -> LLMProvider:
	return _provider


## 读一个 config JSON，自动剥掉 `_` 前缀的注释键（全项目通用约定）。
## 其他模块读配置时统一走这里，免得各写一份剥键逻辑。
static func read_config(path: String) -> Dictionary:
	var v: Variant = strip_underscore_keys(_load_json(path))
	if v is Dictionary:
		return v
	if path != "":
		push_error("LLMGateway.read_config: %s 解析结果不是对象" % path)
	return {}


# ============================================================
# 核心请求
# ============================================================

## 发起异步请求，**立即返回** request_id（> 0）。
## 返回 0 表示被拒（配额耗尽 / 成本超限 / prompt 塞不下），此时会同步发出相应信号。
func request(prompt_pack: Dictionary, schema: Dictionary, meta: Dictionary) -> int:
	if _provider == null:
		push_error("LLMGateway.request: provider 未就绪（配置没加载？），请求被丢弃")
		return 0

	var agent_id := str(meta.get("agent_id", ""))
	var call_type := str(meta.get("call_type", ""))

	# 🔴 世界时间只透传，不主动获取 —— L1 无权反查 L3 世界状态（契约 ILlm.request 的 meta 约定）。
	#    调用方没给就记 -1：0 是合法值（第 0 天 / 第 0 tick），不能用它表示"没给"。
	var tick := int(meta.get("tick", -1))
	var day := int(meta.get("day", -1))

	# ---- 契约校验：PromptPack 结构（含"必须有 trim_priority=0 的块"）----
	var pack_check := ContractTypes.validate_prompt_pack(prompt_pack)
	if not pack_check["ok"]:
		return _reject_input(agent_id, call_type, tick, day, "invalid_prompt",
			"PromptPack 不合法：%s" % str(pack_check["error"]))

	if schema.is_empty():
		return _reject_input(agent_id, call_type, tick, day, "schema_mismatch", "schema 为空")

	# ---- 容量自检：缺 Key 就别发，省得等超时 ----
	if not _provider.is_available():
		return _reject_input(agent_id, call_type, tick, day, "provider_unavailable",
			"provider '%s' 不可用（缺 API Key，或 base_url / model 没配）" % _provider.provider_name)

	# ---- 门禁：令牌桶（游戏时间）+ 日成本（现实时间）----
	# 🔴 `W-C61`：**两个时钟语义不同，必须分别取**（详见 `EconomyGuard` 头部注释）——
	#    配额跟游戏节奏走（否则开局 T2 高峰一波就打满 ⇒ 玩家"第二次就没人理"），
	#    成本守线跟现实时间走（真钱与游戏节奏无关）。
	var quota_clock := _quota_clock_sec()
	var cost_clock := _now_sec()
	# 🔴 `W-C61` 丙（`W-C63` §2.2，2026-10-07）：**玩家对话走独立配额**（不占居民次数桶）。
	#    判据 = meta 里的**显式**标记 `player_initiated` —— **只由 T1 发起点设**
	#    （`ResidentAgent._handle_dialogue_route()`，见 `ResidentAgent.gd` 的 meta 注释）。
	#    ⚠️⚠️ **绝不能**写成 `call_type == "dialogue"`：T8（居民⇄居民被搭话）/
	#       T9（旁听）**也标同一个值**（`ResidentAgent.gd:413`，那处**故意不设**本标记）
	#       ⇒ 按字面判 = 把玩家专属额度白送给 NPC 自己 ⇒ 配额形同虚设。
	#    🔴 仍受日成本守线约束（`check()` 里 budget 分支在豁免之前，不受本标记影响）。
	var player_initiated := bool(meta.get("player_initiated", false))
	var gate := _economy.check(agent_id, quota_clock, cost_clock, not player_initiated)
	if not gate["allowed"]:
		if str(gate["reason"]) == "quota":
			_log_reject(agent_id, call_type, tick, day, "quota", "该居民小时配额已耗尽")
			quota_exceeded.emit(agent_id)
		else:
			_log_reject(agent_id, call_type, tick, day, "budget", "当日成本已达硬上限")
			cost_threshold_reached.emit(_economy.daily_cost())
		return 0

	# ---- 组装 prompt（含按 trim_priority 裁剪）----
	var asm := PromptAssembler.assemble(prompt_pack, _max_prompt_tokens)
	if not asm["ok"]:
		var msg := str(asm["error"])
		if bool(asm.get("over_budget_after_trim", false)):
			# 契约 §4.1：裁完 priority>0 仍超预算 → 拒绝，发 quota_exceeded
			_log_reject(agent_id, call_type, tick, day, "quota", msg)
			quota_exceeded.emit(agent_id)
			return 0
		return _reject_input(agent_id, call_type, tick, day, "invalid_prompt", msg)

	var messages: Array = asm["messages"]

	# ---- provider 自检（DeepSeek 的 "json" 字样要求等）----
	var pre := _provider.preflight(messages)
	if not pre["ok"]:
		return _reject_input(agent_id, call_type, tick, day, "invalid_prompt", str(pre["error"]))

	# ---- 过闸：扣额度（与上面 `check()` 用**同一个** quota_clock 与**同一个**豁免判据）----
	_economy.consume(agent_id, quota_clock, not player_initiated)

	# ---- 温度：默认 → PromptPack → meta 覆盖 ----
	var temperature := _temp_normal
	if prompt_pack.get("temperature") != null:
		temperature = float(prompt_pack["temperature"])
	if str(meta.get("temperature_mode", "")) == "high_tension":
		temperature = _temp_high

	var rid := _alloc_request_id()
	var job: Dictionary = {
		"request_id": rid,
		"tick": tick,
		"day": day,
		"agent_id": agent_id,
		"call_type": call_type,
		"messages": messages,
		"schema": schema,
		"schema_name": str(schema.get("name", prompt_pack.get("schema_name", ""))),
		"temperature": temperature,
		"max_tokens": maxi(1, int(prompt_pack.get("max_output_tokens", _default_max_output_tokens))),
		"attempts": 0,
		"max_attempts": 1 if meta.get("single_attempt",false) else 1 + _max_retries,
		"t0_ms": 0,
		"trimmed": asm["trimmed"],
		"prompt_tokens_est": int(asm["tokens_est"]),
		# 🔴 2026-10-09（W-C40）：`job` 必须**显式接住** meta 里的 `trigger`，
		#    否则 `_write_log` 里的 `job.get("trigger","")` 恒取空串 ⇒ 日志字段落空（假接头）。
		#    `action` **不在这里接** —— 发请求时 LLM 还没产出动作，
		#    成功路径由 `_finish_ok` 从解析结果补进 job（失败路径按契约留 `""`）。
		"trigger": str(meta.get("trigger", "")),
	}

	_queue.append(job)
	_pump()
	return rid


## 估算 prompt_pack 的输入 token 数。
## 🔴 M3 必须在 request() 之前调用并据此裁剪 —— 别等超限再处理，那时钱已经花了。
func estimate_tokens(prompt_pack: Dictionary) -> int:
	return PromptAssembler.estimate_pack(prompt_pack)


## 校验原始输出文本，返回 {"ok": bool, "data": Dictionary, "error": String}
## 正常流程由 M1 内部调用；公开是为了让 M3 调试时能单独验证。
func validate_output(raw_text: String, schema: Dictionary) -> Dictionary:
	var r := JSONValidator.validate(raw_text, schema)
	return {
		"ok": bool(r["ok"]),
		"data": r["data"],
		"error": str(r["error"]),
	}


# ============================================================
# 调度
# ============================================================

func _pump() -> void:
	if _provider == null:
		return
	# 防重入：完成回调里 M3 可能立刻再发一个请求，
	# 那时我们应该让它排进队列、由当前这轮循环继续处理，而不是嵌套开泵。
	if _pumping:
		return
	_pumping = true

	if _provider.is_offline():
		while not _queue.is_empty():
			_start_mock(_queue.pop_front())
	else:
		while not _queue.is_empty() and _active_http < _max_concurrency:
			_start_http(_queue.pop_front())

	_pumping = false


func _start_http(job: Dictionary) -> void:
	var http := _acquire_http()
	if http == null:
		# 槽位全忙：塞回队首，等下一次 _pump
		_queue.push_front(job)
		return

	job["attempts"] = int(job["attempts"]) + 1
	job["t0_ms"] = _now_ms()

	var body := JSON.stringify(_provider.build_body(
		job["messages"], float(job["temperature"]), int(job["max_tokens"])))
	# 玩家在暂停模拟的调查场景主动发起的单次闲聊也需接收响应。
	http.process_mode = Node.PROCESS_MODE_ALWAYS if job.max_attempts==1 and job.get("trigger")=="ferry_chat" else Node.PROCESS_MODE_INHERIT
	var err := http.request(
		_provider.build_url(),
		_provider.build_headers(),
		HTTPClient.METHOD_POST,
		body
	)

	if err != OK:
		_settle(job, false, "http_error",
			"HTTPRequest.request() 失败：%s（%d）" % [error_string(err), err],
			{"in": 0, "out": 0}, 0)
		return

	_active_http += 1
	var iid := http.get_instance_id()
	_http_busy[iid] = true
	_http_jobs[iid] = job
	_running[int(job["request_id"])] = job


func _start_mock(job: Dictionary) -> void:
	job["attempts"] = int(job["attempts"]) + 1
	job["t0_ms"] = _now_ms()
	_running[int(job["request_id"])] = job
	_mock_pending.append(job)

	if not _mock_drain_scheduled:
		_mock_drain_scheduled = true
		call_deferred("_drain_mock")


func _drain_mock() -> void:
	_mock_drain_scheduled = false
	var batch: Array = _mock_pending.duplicate()
	_mock_pending.clear()

	for raw in batch:
		var job: Dictionary = raw
		if _provider == null or not _provider.is_offline():
			# 等待期间 provider 被切走了 —— 别把假数据当真结果用
			_settle(job, false, "http_error",
				"provider 在请求进行中被切换，原 mock 结果作废", {"in": 0, "out": 0}, 0)
			continue
		var mock := _provider as MockProvider
		var res := mock.make_offline_call(job["messages"], job["schema"])
		_handle_raw(job,
			int(res.get("http_code", 200)),
			str(res.get("body_text", "")),
			str(res.get("transport_reason", "")))

	_pump()


func _acquire_http() -> HTTPRequest:
	for h in _http_pool:
		if not _http_busy.has((h as HTTPRequest).get_instance_id()):
			return h
	return null


func _release_http(http: HTTPRequest) -> void:
	var iid := http.get_instance_id()
	_http_busy.erase(iid)
	_http_jobs.erase(iid)


func _on_http_completed(
	result: int,
	response_code: int,
	_headers: PackedStringArray,
	body: PackedByteArray,
	http: HTTPRequest
) -> void:
	var iid := http.get_instance_id()
	var job: Dictionary = {}
	if _http_jobs.get(iid) is Dictionary:
		job = _http_jobs[iid]
	_release_http(http)
	_active_http = maxi(0, _active_http - 1)

	if job.is_empty():
		# 池子里的槽位收到一个不属于任何任务的结果 —— 只可能是切换 provider 期间的残留
		push_warning("LLMGateway: 收到无主 HTTP 响应，已忽略")
		_pump()
		return

	if result != HTTPRequest.RESULT_SUCCESS:
		var reason := "timeout" if result == HTTPRequest.RESULT_TIMEOUT else "http_error"
		_settle(job, false, reason,
			"HTTP 传输失败：%s（%d）" % [error_string(result), result],
			{"in": 0, "out": 0}, 0)
		_pump()
		return

	_handle_raw(job, response_code, body.get_string_from_utf8(), "")
	_pump()


# ============================================================
# 结果收敛
# ============================================================

func _handle_raw(job: Dictionary, http_code: int, body_text: String, transport_reason: String) -> void:
	if transport_reason != "":
		_settle(job, false, transport_reason,
			"传输层失败：%s" % transport_reason, {"in": 0, "out": 0}, 0)
		return

	var parsed := _provider.parse_http_response(http_code, body_text)
	var tokens: Dictionary = parsed["tokens"]

	if not parsed["ok"]:
		_settle(job, false, str(parsed["reason"]), str(parsed["error"]), tokens, http_code)
		return

	var checked := JSONValidator.validate(str(parsed["content"]), job["schema"])
	if not checked["ok"]:
		_settle(job, false, str(checked["reason"]), str(checked["error"]), tokens, http_code)
		return

	_settle(job, true, "", "", tokens, http_code, checked["data"])


func _settle(
	job: Dictionary,
	ok: bool,
	reason: String,
	error: String,
	tokens: Dictionary,
	http_code: int,
	data: Dictionary = {}
) -> void:
	if ok:
		_finish_ok(job, data, tokens)
		return

	var attempts := int(job["attempts"])
	var max_attempts := int(job.max_attempts)
	if _provider != null and _provider.is_retryable(reason, http_code) and attempts < max_attempts:
		_schedule_retry(job, reason, error, attempts)
		return

	_finish_fail(job, reason, error, tokens)


func _schedule_retry(job: Dictionary, reason: String, error: String, attempts: int) -> void:
	# 🔴 重试时加纠正提示 —— 实测比原样重发有效得多
	if reason == "invalid_json" or reason == "schema_mismatch":
		job["messages"] = _with_retry_hint(job["messages"], error)

	_running.erase(int(job["request_id"]))

	var delay := _backoff_for(attempts)
	var t := Timer.new()
	t.name = "Retry%d" % int(job["request_id"])
	t.one_shot = true
	t.wait_time = delay
	add_child(t)
	t.timeout.connect(_on_retry_timeout.bind(t, job))
	t.start()

	push_warning("LLMGateway: req#%d 第 %d 次尝试失败（%s），%.1fs 后重试：%s"
		% [int(job["request_id"]), attempts, reason, delay, error.substr(0, 160)])


func _on_retry_timeout(t: Timer, job: Dictionary) -> void:
	t.queue_free()
	# 重试优先级高于新请求：插队首，避免重试被后面涌入的请求饿死
	_queue.push_front(job)
	_pump()


func _backoff_for(attempts: int) -> float:
	if _backoff.is_empty():
		return 1.0
	var idx := clampi(attempts - 1, 0, _backoff.size() - 1)
	return float(_backoff[idx])


func _with_retry_hint(messages: Array, error: String) -> Array:
	var out: Array = messages.duplicate(true)
	out.append({
		"role": "user",
		"content": "你上一次的输出不合法：%s\n请只输出一个 JSON 对象，不要任何解释文字、不要 markdown 代码块。"
			% error.substr(0, 200),
	})
	return out


func _finish_ok(job: Dictionary, data: Dictionary, tokens: Dictionary) -> void:
	if _provider == null:
		return

	var rid := int(job["request_id"])
	var latency := _now_ms() - int(job["t0_ms"])
	var cost := _provider.cost_of(tokens)

	_economy.record(tokens, latency, true, cost)
	_fail_streak = 0
	_running.erase(rid)

	var result: Dictionary = {
		"ok": true,
		"data": data,
		"error": "",
		"tokens": tokens,
		"latency_ms": latency,
		"attempts": int(job["attempts"]),
		"request_id": rid,
		"provider": _provider.provider_name,
	}
	_remember(rid, result)
	# 🔴 2026-10-09（W-C40）：把 LLM **真正产出的动作名**记进 job，供 `_write_log` 落盘。
	#    为什么在这里补：发请求时（`request()` 组装 job）还不知道会产出什么动作，
	#    只有成功解析出 `data` 之后才知道 ⇒ 唯一能拿到它的位置就是这里。
	#    ⚠️ M1 **只透传不解释** —— 不校验它是不是合法动作（那是 M3/M2 的事），
	#    取不到就是 `""`（失败调用 / 非动作类 schema）。
	#    ⚠️ **只在成功路径补** —— 失败路径按契约仍写 `""`（"没产出动作"是事实）。
	job["action"] = str(data.get("action", ""))
	_write_log(job, true, "", "", tokens, latency, cost)
	_emit_cost_events()
	request_completed.emit(rid, result)


func _finish_fail(job: Dictionary, reason: String, error: String, tokens: Dictionary) -> void:
	if _provider == null:
		return

	var rid := int(job["request_id"])
	var latency := _now_ms() - int(job["t0_ms"])

	_economy.record(tokens, latency, false, 0.0)
	_fail_streak += 1
	_running.erase(rid)

	if _fail_streak >= _fail_streak_limit:
		push_warning("LLMGateway: 连续失败 %d 次，建议切离线模式（阈值见 config.llm_config.json 的 fallback.fail_streak_to_low_power）"
			% _fail_streak)

	var result := ContractTypes.empty_llm_result(rid, error)
	result["latency_ms"] = latency
	result["attempts"] = int(job["attempts"])
	result["provider"] = _provider.provider_name
	result["tokens"] = tokens
	_remember(rid, result)
	_write_log(job, false, reason, error, tokens, latency, 0.0)
	request_failed.emit(rid, reason, int(job["attempts"]))


## 拒绝一个请求（**还没发出去**就失败的路径）。
##
## 🔴 reason 必须由调用方明确传入 —— 这里曾经硬编码 "schema_mismatch"，
##    结果"缺 API Key"也被记成 schema 问题，把失败原因分类彻底搞错。
##    取值必须是 ContractTypes.FAIL_REASONS 里的值。
func _reject_input(agent_id: String, call_type: String, tick: int, day: int,
		reason: String, error: String) -> int:
	push_error("LLMGateway: 请求被拒 —— %s" % error)
	var rid := _alloc_request_id()
	_log_reject(agent_id, call_type, tick, day, reason, error)

	var result := ContractTypes.empty_llm_result(rid, error)
	if _provider != null:
		result["provider"] = _provider.provider_name
	_remember(rid, result)

	# 延后一帧再发信号 —— 保证 request() 一定是"先返回、后回调"
	call_deferred("_emit_rejected", rid, reason, error)
	return rid


func _emit_rejected(rid: int, reason: String, _error: String) -> void:
	request_failed.emit(rid, reason, 0)


# ============================================================
# 配额与统计（契约方法）
# ============================================================

func get_quota_state(agent_id: String) -> Dictionary:
	if _economy == null:
		return {"remaining": 0, "window_reset_in_sec": 0, "max_per_hour": 0}
	return _economy.quota_state(agent_id, _quota_clock_sec(), _now_sec())


func reset_all_quota() -> void:
	if _economy != null:
		_economy.reset_all()


func get_daily_cost() -> float:
	if _economy == null:
		return 0.0
	return _economy.daily_cost()


func get_daily_stats() -> Dictionary:
	if _economy == null:
		return {}
	return _economy.daily_stats()


# ============================================================
# 非契约的补充接口（给 M6 观测与测试用，加字段不影响契约）
# ============================================================

func get_pending_count() -> int:
	return _queue.size()


func get_active_count() -> int:
	return _running.size()


## 连续失败是否已达"建议离线"的阈值。M1 只报数，切不切是 M2/M3 的决定。
func is_low_power_suggested() -> bool:
	return _fail_streak >= _fail_streak_limit


func get_fail_streak() -> int:
	return _fail_streak


func reset_fail_streak() -> void:
	_fail_streak = 0


## 给 Mock 注入故障（非 mock provider 时忽略）
func set_mock_fault(mode: String, times: int = 1) -> void:
	if _provider is MockProvider:
		(_provider as MockProvider).set_fault(mode, times)


func clear_mock_fault() -> void:
	if _provider is MockProvider:
		(_provider as MockProvider).clear_fault()


## 取最近某次请求的完整结果（成功或失败都存）。仅保留最近 RECENT_MAX 条。
func get_last_result(request_id: int) -> Dictionary:
	if _recent.get(request_id) is Dictionary:
		return _recent[request_id]
	return {}


func get_config_value(key: String, default: Variant = null) -> Variant:
	return _cfg.get(key, default)


## 🔴 仅供测试与调试：直接操纵当日成本，用来验证成本熔断信号。
##    正常流程里成本只随真实调用累加。
func debug_set_daily_cost(v: float) -> void:
	if _economy != null:
		_economy.debug_set_daily_cost(v)


## 🔴 仅供测试与调试：清空成本、统计、令牌桶
func debug_reset_economy() -> void:
	_fail_streak = 0
	if _economy != null:
		_economy.debug_reset()


## 🔴 仅供测试与调试：等待队列排空（异步跑测试时用）
func debug_is_idle() -> bool:
	return _queue.is_empty() and _running.is_empty() and _mock_pending.is_empty() and _active_http == 0


## 🔴 仅供测试与调试：运行中的 HTTP 请求数
func debug_active_http() -> int:
	return _active_http


## 🔴 2026-10-09（W-C40）仅供测试与调试：从**已落盘的日志文件**里取最后一条记录。
##    为什么需要它：`trigger` / `action` 这两个字段的**值**是经 `meta` → `job` →
##    `_write_log` 这条链落到 `llm_calls.jsonl` 的，任何一环断了都会**静默留空串**。
##    没有这个观察口，就只能在真机上跑长跑再看磁盘文件 —— 单测里测不出来（假接头）。
##    🔴 **故意读文件而不是读内存** —— 验的就是"真的落盘了"，读内存会绕过序列化那一段。
##
##    `agent_id` 非空时只认该 agent 的记录（从末尾往前找）——
##    因为该日志是**多人共享的追加文件**，别的验收/别的运行也会往里写；
##    不做过滤 ⇒ 可能读到别人刚写的行 ⇒ 假红/假绿。
##    没有文件 / 没有记录时返回 `{}`。
func debug_last_call_record(agent_id: String = "") -> Dictionary:
	if _call_log == null:
		return {}
	var p := _call_log.path()
	if not FileAccess.file_exists(p):
		return {}
	var f := FileAccess.open(p, FileAccess.READ)
	if f == null:
		return {}
	var lines: PackedStringArray = []
	while not f.eof_reached():
		var ln := f.get_line()
		if ln.strip_edges() != "":
			lines.append(ln)
	f.close()
	# 从末尾往前找：命中 agent_id（或未指定过滤）即返回。
	for i in range(lines.size() - 1, -1, -1):
		var parsed: Variant = JSON.parse_string(lines[i])
		if not (parsed is Dictionary):
			continue
		var d: Dictionary = parsed
		if agent_id != "" and str(d.get("agent_id", "")) != agent_id:
			continue
		return d
	return {}


# ============================================================
# 内部工具
# ============================================================

func _alloc_request_id() -> int:
	var rid := _next_request_id
	_next_request_id += 1
	return rid


func _remember(rid: int, result: Dictionary) -> void:
	_recent[rid] = result
	_recent_order.append(rid)
	while _recent_order.size() > RECENT_MAX:
		var old: int = _recent_order.pop_front()
		_recent.erase(old)


func _write_log(
	job: Dictionary,
	ok: bool,
	reason: String,
	error: String,
	tokens: Dictionary,
	latency_ms: int,
	cost: float
) -> void:
	if _call_log == null or not _call_log.enabled:
		return
	var prompt_body := ""
	if _call_log.log_prompt_body:
		prompt_body = JSON.stringify(job["messages"])
	_call_log.append(_call_log.make_record(
		int(job["request_id"]),
		int(job.get("tick", -1)),
		int(job.get("day", -1)),
		str(job["agent_id"]),
		str(job["call_type"]),
		_provider.provider_name if _provider != null else "",
		_provider.model if _provider != null else "",
		str(job["schema_name"]),
		ok,
		reason,
		error,
		int(job["attempts"]),
		int(job.get("max_attempts", 1)),
		tokens,
		latency_ms,
		cost,
		job["trimmed"],
		int(job["prompt_tokens_est"]),
		prompt_body,
		# 🔴 2026-10-09（W-C40）：`trigger` 由 M3 经 meta 传入（缺省 `""`）；
		#    `action` 在成功路径由 `_finish_ok` 从解析结果补进 job（缺省 `""`）。
		#    两者都只是**透传**，M1 不解释其语义。
		str(job.get("trigger", "")),
		str(job.get("action", ""))
	))


## 被拒的请求也要留痕 —— 否则"为什么今天没调用"会查不出原因
func _log_reject(agent_id: String, call_type: String, tick: int, day: int, reason: String, error: String) -> void:
	if _call_log == null or not _call_log.enabled:
		return
	# 被拒的请求压根没进队列，所以 attempt / max_attempts 都记 0
	# —— 表示"一次都没尝试过"，区别于"重试次数用满"（那是 attempts == max_attempts）
	_call_log.append(_call_log.make_record(
		-1, tick, day, agent_id, call_type,
		_provider.provider_name if _provider != null else "",
		_provider.model if _provider != null else "",
		"", false, reason, error, 0, 0,
		{"in": 0, "out": 0}, 0, 0.0, PackedStringArray(), 0, ""
	))


func _emit_cost_events() -> void:
	if _economy == null:
		return
	if _economy.take_warn_trigger():
		push_warning("LLMGateway: 当日 LLM 成本已达 ¥%.4f（警告线 ¥%.2f）"
			% [_economy.daily_cost(), _economy.warn_cny])
		cost_threshold_reached.emit(_economy.daily_cost())
	if _economy.take_stop_trigger():
		push_error("LLMGateway: 当日 LLM 成本已达 ¥%.4f，超过硬上限 ¥%.2f —— 后续请求将被拒绝"
			% [_economy.daily_cost(), _economy.hard_stop_cny])
		cost_threshold_reached.emit(_economy.daily_cost())


## 🔴 `W-C61`：**配额时钟 = 游戏时间**（世界开始以来的累计游戏秒），来自 `WorldClock`。
##
## 为什么不能直接用 `WorldClock.get_game_seconds()`：它是 **0..86399 的日内秒**，
## 跨日会**回绕** ⇒ 桶的"窗口是否翻页"判据（`now - window_start >= window`）会算错
## （如 23:59 发一次、次日 00:01 再发，差值成了 -86340，窗口永远不翻）。
##
## `get_day()` 从 1 起算、`get_game_seconds()` 是日内秒 ⇒ 合成后**单调递增、跨日不回绕**：
##   day=1,gs=21600 → 21600 ｜ day=1,gs=86399 → 86399 ｜ day=2,gs=0 → 86400  ✓ 连续
## 该式与 `WorldClock` 内部口径（`start + tick * granularity`）**恒等**，不是另一套算法。
##
## ⚠️ 单位是**游戏秒**，与 `EconomyGuard.game_window_sec`（3600 = 1 游戏小时）同单位。
## 🔴 L1 只读时间、不解释业务含义 —— `WorldClock` 是 autoload，且在 `LLMGateway` 之前加载
##    （`project.godot` 顺序：EventBus → WorldClock → GameState → LLMGateway）。
func _quota_clock_sec() -> float:
	return float((WorldClock.get_day() - 1) * ContractTypes.SECONDS_PER_GAME_DAY
			+ WorldClock.get_game_seconds())


## 🔴 `W-C61`：**成本时钟 = 现实时间**（unix 时间戳），**保持不动**。
##    它是唯一防"真钱跑飞"的兜底 —— 配额改游戏时间后，单居民**现实**每小时上限
##    从 5 抬到约 **428.6 次**（现读算式：1 现实小时 = 3600 ÷ 1008 × 24 = **85.7 游戏小时**
##    ⇒ 5 次/游戏小时 × 85.7 = 428.6）⇒ 这把闸门更不能动。
##    🔴 **更正**：契约 §3 与本注释早先写的"约 85 / 1 现实小时 ≈ 17 游戏小时"是**单位混算**
##      （85.7 是"游戏小时**数**"，不是"次数"；17 ≈ 1008÷60 分子分母量纲不同）。
##      M3 的独立实测（`Δunix 94.0s / Δtick 136` ⇒ 0.691 现实秒/tick）与本算式同结论。
func _now_sec() -> float:
	return Time.get_unix_time_from_system()


func _now_ms() -> int:
	return Time.get_ticks_msec()


func _load_api_key(provider_name: String, env_name: String) -> String:
	if env_name != "":
		var v := OS.get_environment(env_name)
		if v != "":
			return v

	var secrets := _load_dict(SECRETS_PATH)
	if secrets.is_empty():
		secrets = _load_dict(SECRETS_FALLBACK_PATH)
	if secrets.get(provider_name) is Dictionary:
		var seg: Dictionary = secrets[provider_name]
		return str(seg.get("api_key", ""))
	return ""


static func _load_dict(path: String) -> Dictionary:
	var v: Variant = _load_json(path)
	if v is Dictionary:
		return v
	return {}


static func _load_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("LLMGateway: 打不开 %s（错误码 %d）" % [path, FileAccess.get_open_error()])
		return null
	var text := f.get_as_text()
	f.close()

	var parser := JSON.new()
	if parser.parse(text) != OK:
		push_error("LLMGateway: %s 解析失败（第 %d 行）：%s"
			% [path, parser.get_error_line(), parser.get_error_message()])
		return null
	return parser.data


## 递归剥掉 `_` 前缀的注释键（全部 config JSON 的通用约定）
static func strip_underscore_keys(obj: Variant) -> Variant:
	if obj is Dictionary:
		var src: Dictionary = obj
		var out: Dictionary = {}
		for k in src.keys():
			if str(k).begins_with("_"):
				continue
			out[k] = strip_underscore_keys(src[k])
		return out
	if obj is Array:
		var arr: Array = []
		for v in (obj as Array):
			arr.append(strip_underscore_keys(v))
		return arr
	return obj
