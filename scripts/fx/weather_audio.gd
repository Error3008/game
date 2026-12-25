extends Node
## Звуки погоды: слабый дождь, ливень и ветер — три бесшовные петли без места в мире. Создаёт код в рабочем
## потоке при загрузке (как SoundBank); любую можно заменить файлом через overrides.

const RATE: int = 22050
const LOOP_S := 7.0
const FADE_S := 0.8        ## стык петли: конец перетекает в начало
const RMS := 0.12          ## одинаковая средняя громкость петель
const RAIN := &"rain"
const DOWNPOUR := &"downpour"
const WIND := &"wind"
const IDS: Array[StringName] = [RAIN, DOWNPOUR, WIND]

@export var overrides: Dictionary = {}  ## StringName -> AudioStream
@export var volume_db: Dictionary = {&"rain": -9.0, &"downpour": -4.0, &"wind": -5.0}

var levels: Dictionary = {}   ## громкость каждой петли, 0…1
var _players: Dictionary = {}
var _made: Dictionary = {}
var _task: int = -1


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		return
	_task = WorkerThreadPool.add_task(_make_all, false, "weather sounds")


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _make_all() -> void:
	for id: StringName in IDS:
		if not overrides.has(id):
			_made[id] = make_loop(id)


func _process(_delta: float) -> void:
	if _task < 0 or not WorkerThreadPool.is_task_completed(_task):
		return
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	for id: StringName in IDS:
		var p := AudioStreamPlayer.new()
		p.stream = (overrides[id] if overrides.has(id) else _made[id]) as AudioStream
		add_child(p)
		_players[id] = p
	set_process(false)


## rain — сила дождя, gale — ветер, gale_now — он же с порывами (порыв громче и выше тоном).
func set_levels(rain: float, gale: float, gale_now: float) -> void:
	levels[RAIN] = sqrt(clampf(rain * 2.0, 0.0, 1.0)) * (1.0 - 0.5 * rain)
	levels[DOWNPOUR] = smoothstep(0.25, 1.0, rain)
	levels[WIND] = clampf(gale_now, 0.0, 1.2)
	for id: StringName in _players:
		var p := _players[id] as AudioStreamPlayer
		var v: float = levels[id]
		if v < 0.01:
			if p.playing:
				p.stop()
			continue
		p.volume_db = float(volume_db.get(id, 0.0)) + linear_to_db(v)
		if id == WIND:
			p.pitch_scale = clampf(0.85 + 0.2 * gale + 0.5 * (gale_now - gale), 0.6, 1.5)
		if not p.playing:
			p.play()


static func make_loop(id: StringName) -> AudioStreamWAV:
	var n: int = int(LOOP_S * RATE)
	var sides: Array[PackedFloat32Array] = []
	for side in 2:
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(String(id)) + side
		sides.append(_seamless(_wind(n, rng) if id == WIND else _rain(n, id == DOWNPOUR, rng), n))
	var bytes := PackedByteArray()
	bytes.resize(n * 4)
	for i in n:
		bytes.encode_s16(i * 4, int(clampf(sides[0][i], -1.0, 1.0) * 32767.0))
		bytes.encode_s16(i * 4 + 2, int(clampf(sides[1][i], -1.0, 1.0) * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = RATE
	wav.stereo = true
	wav.data = bytes
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_end = n
	return wav


## Шорох капель: ровный шум без низа и отдельные щелчки капель; у ливня — ещё низкий гул.
static func _rain(n: int, heavy: bool, rng: RandomNumberGenerator) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(n + int(FADE_S * RATE))
	var a_top: float = 1.0 - exp(-TAU * (5200.0 if heavy else 7000.0) / RATE)
	var a_low: float = 1.0 - exp(-TAU * (500.0 if heavy else 1500.0) / RATE)
	var a_hum: float = 1.0 - exp(-TAU * 260.0 / RATE)
	var chance: float = (900.0 if heavy else 260.0) / RATE   # капель в секунду
	var hum_gain: float = 1.4 if heavy else 0.0
	var top: float = 0.0
	var low: float = 0.0
	var hum: float = 0.0
	var tick: float = 0.0
	for i in out.size():
		var x: float = rng.randf() * 2.0 - 1.0
		top += (x - top) * a_top
		low += (top - low) * a_low
		hum += (x - hum) * a_hum
		if rng.randf() < chance:
			tick = maxf(tick, rng.randf() * rng.randf() * 3.0)
		tick *= 0.985
		out[i] = (top - low) * (0.5 + tick) + hum * hum_gain
	return out


## Ветер: шум в узкой полосе, полоса медленно ходит вверх и вниз. Ход укладывается в петлю целое число раз.
static func _wind(n: int, rng: RandomNumberGenerator) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(n + int(FADE_S * RATE))
	var l1: float = 0.0
	var l2: float = 0.0
	var low: float = 0.0
	var a: float = 0.0
	var a_low: float = 1.0 - exp(-TAU * 90.0 / RATE)
	var p0: float = rng.randf() * TAU
	var gain: float = 1.0
	for i in out.size():
		if i % 64 == 0:
			var t: float = TAU * float(i) / float(n)
			var w: float = 0.5 + 0.28 * sin(t * 2.0 + p0) + 0.22 * sin(t * 5.0 + p0 * 1.7)
			a = 1.0 - exp(-TAU * lerpf(220.0, 620.0, w) / RATE)
			gain = lerpf(0.55, 1.0, w)
		l1 += (rng.randf() * 2.0 - 1.0 - l1) * a
		l2 += (l1 - l2) * a
		low += (l2 - low) * a_low
		out[i] = (l2 - low) * gain
	return out


## Хвост за концом петли плавно переходит в её начало; громкость — к общей средней.
static func _seamless(x: PackedFloat32Array, n: int) -> PackedFloat32Array:
	var fade: int = x.size() - n
	for i in fade:
		var k: float = float(i) / float(fade) * PI * 0.5
		x[i] = x[i] * sin(k) + x[n + i] * cos(k)
	x.resize(n)
	var sum: float = 0.0
	for v: float in x:
		sum += v * v
	var gain: float = RMS / maxf(sqrt(sum / n), 1e-6)
	for i in n:
		x[i] *= gain
	return x
