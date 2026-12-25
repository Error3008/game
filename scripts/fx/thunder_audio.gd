extends Node3D
## Гром: близкий — треск и раскат, далёкий — глухой рокот. Приходит с задержкой по расстоянию, слышен с той
## стороны, где была молния. Звуки создаёт код в рабочем потоке при загрузке; замена файлами — overrides.

const RATE: int = 22050
const SOUND_MPS := 340.0
const NEAR_M := 1500.0         ## ближе — с треском
const QUIET_M := 6500.0        ## здесь гром едва слышен
const EAR_M := 10.0            ## источник держится у камеры: громкость задана расстоянием до молнии
const VOICES := 4              ## раскатов сразу
const IDS: Array[StringName] = [&"near_1", &"near_2", &"far_1", &"far_2"]

@export var overrides: Dictionary = {}  ## StringName -> AudioStream
@export var volume_db: float = -2.0

## Гром, который ещё в пути.
class Clap extends RefCounted:
	var left_s: float
	var distance: float
	var side: Vector3

var waiting: Array[Clap] = []
var _made: Dictionary = {}
var _players: Array[AudioStreamPlayer3D] = []
var _sides: Array[Vector3] = []
var _task: int = -1


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		return
	_task = WorkerThreadPool.add_task(_make_all, false, "thunder sounds")
	for i in VOICES:
		var p := AudioStreamPlayer3D.new()
		p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_DISABLED
		p.attenuation_filter_cutoff_hz = 20500.0
		p.panning_strength = 0.7
		add_child(p)
		_players.append(p)
		_sides.append(Vector3.FORWARD)


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


func _make_all() -> void:
	for id: StringName in IDS:
		if not overrides.has(id):
			_made[id] = make_clap(id)


## Молния на расстоянии distance, м; side — направление на неё.
func clap(distance: float, side: Vector3) -> void:
	var c := Clap.new()
	c.left_s = delay(distance)
	c.distance = distance
	c.side = side.normalized()
	waiting.append(c)


static func delay(distance: float) -> float:
	return distance / SOUND_MPS


## Громкость по расстоянию, дБ.
static func loudness(distance: float) -> float:
	return lerpf(0.0, -20.0, clampf(distance / QUIET_M, 0.0, 1.0))


func _process(delta: float) -> void:
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
	for i in range(waiting.size() - 1, -1, -1):
		waiting[i].left_s -= delta
		if waiting[i].left_s <= 0.0:
			_play(waiting[i])
			waiting.remove_at(i)
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam != null:
		for i in _players.size():
			_players[i].global_position = cam.global_position + _sides[i] * EAR_M


func _play(c: Clap) -> void:
	if _task >= 0:
		return   # звуки ещё не готовы
	for i in _players.size():
		if _players[i].playing:
			continue
		var id: StringName = IDS[randi() % 2 + (0 if c.distance < NEAR_M else 2)]
		_players[i].stream = (overrides[id] if overrides.has(id) else _made[id]) as AudioStream
		_players[i].volume_db = volume_db + loudness(c.distance)
		_players[i].pitch_scale = randf_range(0.88, 1.1)
		_sides[i] = c.side
		_players[i].play()
		return


## Раскат — низкий шум под неровной огибающей: звук приходит от разных кусков молнии. У близкого сперва треск.
static func make_clap(id: StringName) -> AudioStreamWAV:
	var near: bool = String(id).begins_with("near")
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(String(id))
	var length: float = 5.5 if near else 7.5
	var n: int = int(length * RATE)
	# удары раската: когда, сила, за сколько гаснет
	var hits: Array[Vector3] = []
	for i in (9 if near else 7):
		var at: float = pow(rng.randf(), 1.4) * length * 0.55
		hits.append(Vector3(at, rng.randf_range(0.35, 1.0) * exp(-at * 0.45), rng.randf_range(0.35, 0.9)))
	hits.append(Vector3(0.0, 1.0, 0.8))
	var cracks: Array[Vector3] = []
	if near:
		for i in 14:
			var at: float = pow(rng.randf(), 2.0) * 0.55
			cracks.append(Vector3(at, rng.randf_range(0.3, 1.0) * exp(-at * 3.0), rng.randf_range(0.012, 0.05)))
		cracks.append(Vector3(0.0, 1.2, 0.09))
	var rise: float = 0.02 if near else 0.22
	var a: float = 1.0 - exp(-TAU * (330.0 if near else 170.0) / RATE)
	var a_low: float = 1.0 - exp(-TAU * 28.0 / RATE)
	var a_top: float = 1.0 - exp(-TAU * 5000.0 / RATE)
	var a_mid: float = 1.0 - exp(-TAU * 500.0 / RATE)
	var l1: float = 0.0
	var l2: float = 0.0
	var low: float = 0.0
	var top: float = 0.0
	var mid: float = 0.0
	var roll: float = 0.0
	var crack: float = 0.0
	var out := PackedFloat32Array()
	out.resize(n)
	for i in n:
		if i % 32 == 0:
			var t: float = float(i) / RATE
			roll = _envelope(hits, t, rise)
			crack = _envelope(cracks, t, 0.001) if t < 1.2 else 0.0
		var x: float = rng.randf() * 2.0 - 1.0
		l1 += (x - l1) * a
		l2 += (l1 - l2) * a
		low += (l2 - low) * a_low
		var y: float = (l2 - low) * roll * (3.4 if near else 6.0)
		if crack > 0.001:
			top += (x - top) * a_top
			mid += (top - mid) * a_mid
			y += (top - mid) * crack * 0.9
		out[i] = tanh(y)
	var peak: float = 0.0
	for v: float in out:
		peak = maxf(peak, absf(v))
	var bytes := PackedByteArray()
	bytes.resize(n * 2)
	var tail: int = RATE   # последняя секунда сходит на нет
	for i in n:
		bytes.encode_s16(i * 2, int(out[i] / peak * 0.9 * minf(float(n - 1 - i) / tail, 1.0) * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = RATE
	wav.data = bytes
	return wav


static func _envelope(hits: Array[Vector3], t: float, rise: float) -> float:
	var sum: float = 0.0
	for h: Vector3 in hits:
		if t >= h.x:
			sum += h.y * minf((t - h.x) / rise, 1.0) * exp(-(t - h.x) / h.z)
	return sum
