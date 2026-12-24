class_name SoundBank
extends RefCounted
## Заглушки звуков боя: короткие эффекты, синтезированные кодом (шум, затухающие синусы).
## Это временная замена: любой звук подменяется файлом через CombatAudio.overrides без правок кода.
## Синтез детерминирован (фиксированный seed), результат кэшируется.

const RATE: int = 22050

const SWING_LIGHT: StringName = &"swing_light"
const SWING_HEAVY: StringName = &"swing_heavy"
const HIT: StringName = &"hit"
const BLOCK: StringName = &"block"
const PARRY: StringName = &"parry"
const GUARD_BREAK: StringName = &"guard_break"
const KILL: StringName = &"kill"
const DASH: StringName = &"dash"
const KICK: StringName = &"kick"
const HEAL: StringName = &"heal"
## Шаг по воде: звонкий плеск на мелком и глухой бульк на глубоком (CombatAudio смешивает их по глубине).
const WATER_STEP: StringName = &"water_step"
const WATER_STEP_DEEP: StringName = &"water_step_deep"

const IDS: Array[StringName] = [
	SWING_LIGHT, SWING_HEAVY, HIT, BLOCK, PARRY, GUARD_BREAK, KILL, DASH, KICK, HEAL,
	WATER_STEP, WATER_STEP_DEEP,
]

static var _cache: Dictionary = {}


## variant — другой случайный рисунок того же звука (для частых звуков, чтобы повтор не резал слух).
static func get_stream(id: StringName, variant: int = 0) -> AudioStreamWAV:
	var key: String = "%s/%d" % [id, variant]
	if not _cache.has(key):
		_cache[key] = _to_wav(_normalize(_build(id, variant), 0.9))
	return _cache[key] as AudioStreamWAV


## Сырые отсчёты звука (для тестов и склейки).
static func _build(id: StringName, variant: int = 0) -> PackedFloat32Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(String(id)) + variant
	match id:
		SWING_LIGHT:
			return _whoosh(0.24, 350.0, 1500.0, 0.8, rng)
		SWING_HEAVY:
			var w: PackedFloat32Array = _whoosh(0.44, 200.0, 850.0, 1.0, rng)
			_mix(w, _thump(0.2, 90.0, 50.0, 0.25, 14.0), int(0.04 * RATE))
			return w
		HIT:
			var h: PackedFloat32Array = _thump(0.2, 150.0, 45.0, 1.0, 16.0)
			_mix(h, _noise_burst(0.07, 2500.0, 1.0, 45.0, rng), 0)
			return h
		BLOCK:
			var b: PackedFloat32Array = _ring([620.0, 1130.0, 1870.0, 2900.0], [18.0, 26.0, 36.0, 48.0], 0.35, 1.0)
			_mix(b, _noise_burst(0.03, 6000.0, 0.8, 120.0, rng), 0)
			return b
		PARRY:
			var p: PackedFloat32Array = _ring([1400.0, 2350.0, 3650.0, 5200.0], [8.0, 11.0, 14.0, 18.0], 0.7, 1.0)
			_mix(p, _noise_burst(0.025, 8000.0, 0.8, 150.0, rng), 0)
			return p
		GUARD_BREAK:
			var g: PackedFloat32Array = _ring([410.0, 760.0, 1290.0, 2100.0], [10.0, 14.0, 20.0, 28.0], 0.7, 0.8)
			_mix(g, _thump(0.5, 110.0, 35.0, 1.0, 7.0), 0)
			_mix(g, _noise_burst(0.5, 3500.0, 0.7, 7.0, rng), 0)
			return g
		KILL:
			var k: PackedFloat32Array = _thump(0.7, 95.0, 28.0, 1.0, 5.0)
			_mix(k, _noise_burst(0.35, 1200.0, 0.6, 9.0, rng), 0)
			return k
		DASH:
			return _whoosh(0.2, 450.0, 1800.0, 0.5, rng)
		KICK:
			var kk: PackedFloat32Array = _thump(0.16, 120.0, 60.0, 0.9, 20.0)
			_mix(kk, _noise_burst(0.05, 1800.0, 0.6, 60.0, rng), 0)
			return kk
		HEAL:
			var hl: PackedFloat32Array = _thump(0.12, 330.0, 270.0, 0.5, 18.0)
			_mix(hl, _thump(0.14, 300.0, 230.0, 0.5, 16.0), int(0.14 * RATE))
			return hl
		WATER_STEP:
			var ws: PackedFloat32Array = _splash(0.34, 0.012, 600.0, 4200.0, 13.0, 1.0, rng)
			_bubbles(ws, 7, 0.03, 0.24, 700.0, 1700.0, 0.22, rng)
			return ws
		WATER_STEP_DEEP:
			var wd: PackedFloat32Array = _splash(0.6, 0.07, 90.0, 650.0, 7.0, 1.0, rng)
			_bubbles(wd, 6, 0.08, 0.42, 170.0, 420.0, 0.3, rng)
			return wd
	return PackedFloat32Array([0.0])


## Шум через двойной фильтр низких частот (мягкий «воздух», без шипения); срез нарастает и спадает.
static func _whoosh(dur: float, f_lo: float, f_hi: float, gain: float, rng: RandomNumberGenerator) -> PackedFloat32Array:
	var n: int = int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var l1: float = 0.0
	var l2: float = 0.0
	var s1: float = 0.0
	var s2: float = 0.0
	for i in n:
		var t: float = float(i) / float(n)
		var bell: float = pow(sin(PI * t), 1.5)
		var fc: float = lerpf(f_lo, f_hi, sin(PI * t))
		var a: float = 1.0 - exp(-TAU * fc / RATE)
		var a_slow: float = 1.0 - exp(-TAU * (fc * 0.3) / RATE)
		var x: float = rng.randf_range(-1.0, 1.0)
		l1 += (x - l1) * a
		l2 += (l1 - l2) * a
		s1 += (x - s1) * a_slow
		s2 += (s1 - s2) * a_slow
		out[i] = (l2 - s2) * bell * gain * 4.0
	return out


## Синус с падающей частотой и экспоненциальным затуханием (удар, «бум»).
static func _thump(dur: float, f0: float, f1: float, gain: float, decay: float) -> PackedFloat32Array:
	var n: int = int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var phase: float = 0.0
	for i in n:
		var t: float = float(i) / float(RATE)
		var f: float = lerpf(f0, f1, clampf(t / dur, 0.0, 1.0))
		phase += TAU * f / RATE
		out[i] = sin(phase) * exp(-decay * t) * gain
	return out


## Сумма негармоничных синусов с разным затуханием (металлический звон).
static func _ring(freqs: Array[float], decays: Array[float], dur: float, gain: float) -> PackedFloat32Array:
	var n: int = int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	for k in freqs.size():
		var amp: float = gain / float(freqs.size()) / (1.0 + 0.3 * k)
		for i in n:
			var t: float = float(i) / float(RATE)
			out[i] += sin(TAU * freqs[k] * t) * exp(-decays[k] * t) * amp
	return out


## Короткий всплеск шума, сглаженный фильтром с частотой среза cutoff.
static func _noise_burst(dur: float, cutoff: float, gain: float, decay: float, rng: RandomNumberGenerator) -> PackedFloat32Array:
	var n: int = int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var a: float = 1.0 - exp(-TAU * cutoff / RATE)
	var lp: float = 0.0
	for i in n:
		lp += (rng.randf_range(-1.0, 1.0) - lp) * a
		out[i] = lp * exp(-decay * float(i) / float(RATE)) * gain
	return out


## Плеск: шум в полосе f_lo..f_hi, нарастает за attack секунд и гаснет; верх гаснет раньше низа.
static func _splash(dur: float, attack: float, f_lo: float, f_hi: float, decay: float, gain: float, rng: RandomNumberGenerator) -> PackedFloat32Array:
	var n: int = int(dur * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var l1: float = 0.0
	var l2: float = 0.0
	var low: float = 0.0
	var a_low: float = 1.0 - exp(-TAU * f_lo / RATE)
	for i in n:
		var t: float = float(i) / float(RATE)
		var a: float = 1.0 - exp(-TAU * lerpf(f_hi, f_hi * 0.35, t / dur) / RATE)
		l1 += (rng.randf_range(-1.0, 1.0) - l1) * a
		l2 += (l1 - l2) * a
		low += (l2 - low) * a_low
		out[i] = (l2 - low) * minf(t / attack, 1.0) * exp(-decay * maxf(t - attack, 0.0)) * gain
	return out


## Пузырьки: count коротких «бульков» с растущей частотой, начала — от t0 до t1 секунд.
## gain — доля от пика уже готового звука dst.
static func _bubbles(dst: PackedFloat32Array, count: int, t0: float, t1: float, f_lo: float, f_hi: float, gain: float, rng: RandomNumberGenerator) -> void:
	var peak: float = 0.0
	for v: float in dst:
		peak = maxf(peak, absf(v))
	for k in count:
		var f: float = rng.randf_range(f_lo, f_hi)
		var amp: float = peak * gain * rng.randf_range(0.4, 1.0)
		# чем ниже тон, тем дольше звучит пузырёк
		var dur: float = 18.0 / f + 0.02
		_mix(dst, _thump(dur, f, f * 1.5, amp, 5.0 / dur), int(rng.randf_range(t0, t1) * RATE))


## Добавляет src в dst со сдвигом offset (dst при необходимости растёт).
static func _mix(dst: PackedFloat32Array, src: PackedFloat32Array, offset: int) -> void:
	if dst.size() < offset + src.size():
		dst.resize(offset + src.size())
	for i in src.size():
		dst[offset + i] += src[i]


static func _normalize(data: PackedFloat32Array, peak: float) -> PackedFloat32Array:
	var m: float = 0.0
	for v: float in data:
		m = maxf(m, absf(v))
	if m > 0.0001:
		var k: float = peak / m
		for i in data.size():
			data[i] *= k
	# Короткое затухание на конце, чтобы не щёлкало.
	var fade: int = mini(data.size(), int(0.005 * RATE))
	for i in fade:
		data[data.size() - 1 - i] *= float(i) / float(fade)
	return data


static func _to_wav(data: PackedFloat32Array) -> AudioStreamWAV:
	var bytes := PackedByteArray()
	bytes.resize(data.size() * 2)
	for i in data.size():
		bytes.encode_s16(i * 2, int(clampf(data[i], -1.0, 1.0) * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = RATE
	wav.stereo = false
	wav.data = bytes
	return wav
