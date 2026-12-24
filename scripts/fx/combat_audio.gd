class_name CombatAudio
extends Node
## Звук боя. Слушает события всех актёров (удар, блок, парирование, слом, смерть, замах, дэш,
## пинок, фляга, шаг по воде) и играет звук из пула позиционных плееров. Сами звуки берутся из SoundBank
## (синтез-заглушки); любой можно заменить файлом через overrides: {id: AudioStream}.

const GROUP: StringName = &"combat_audio"

@export var enabled: bool = true
@export var pool_size: int = 12
@export var pitch_variation: float = 0.08  ## ± случайный сдвиг высоты, чтобы удары не звучали одинаково
@export var swing_peak: float = 0.45  ## доля длины свиста до его пика; пик ставится на конец замаха
@export var max_distance: float = 40.0
@export var unit_size: float = 8.0
@export var overrides: Dictionary = {}  ## StringName -> AudioStream (замена заглушки)
## Громкость по видам, дБ.
@export var volume_db: Dictionary = {
	&"swing_light": -10.0, &"swing_heavy": -6.0, &"hit": -2.0, &"block": -4.0, &"parry": -3.0,
	&"guard_break": 0.0, &"kill": 0.0, &"dash": -12.0, &"kick": -6.0, &"heal": -10.0,
	&"water_step": -13.0, &"water_step_deep": -11.0,
}
@export_group("Water steps")
@export var step_pool_size: int = 8  ## свои плееры, чтобы шаги не обрывали звуки боя
@export var step_variants: int = 4  ## сколько разных рисунков у заглушки шага
@export var step_shallow_db: float = -9.0  ## добавка на самом мелком; к step_loud_m сходит к нулю
@export var step_loud_m: float = 0.5
@export var step_dull_from_m: float = 0.3  ## отсюда плеск начинает переходить в глухой бульк
@export var step_dull_full_m: float = 1.0
@export var step_run_db: float = 5.0  ## добавка на беге
@export var step_walk_speed: float = 1.6
@export var step_run_speed: float = 4.0

var _players: Array[AudioStreamPlayer3D] = []
var _next: int = 0
var _step_players: Array[AudioStreamPlayer3D] = []
var _next_step: int = 0
var _swing_serial: Dictionary = {}  ## актёр -> номер его последнего замаха


func _ready() -> void:
	add_to_group(GROUP)
	if DisplayServer.get_name() == "headless":
		enabled = false
	for i in pool_size:
		_players.append(_make_player())
	for i in step_pool_size:
		_step_players.append(_make_player())
	if enabled:
		# синтез заранее, чтобы первый шаг в воду не дёрнул кадр
		for id: StringName in [SoundBank.WATER_STEP, SoundBank.WATER_STEP_DEEP]:
			for v in step_variants:
				SoundBank.get_stream(id, v)
	for actor: Node in get_tree().root.find_children("*", "CombatCharacter3D", true, false):
		_watch(actor as CombatCharacter3D)
	get_tree().node_added.connect(_on_node_added)


func _make_player() -> AudioStreamPlayer3D:
	var p := AudioStreamPlayer3D.new()
	p.top_level = true
	p.max_distance = max_distance
	p.unit_size = unit_size
	add_child(p)
	return p


func _on_node_added(node: Node) -> void:
	if node is CombatCharacter3D:
		_watch(node as CombatCharacter3D)


func _watch(actor: CombatCharacter3D) -> void:
	if not actor.hit_received.is_connected(_on_hit_received):
		actor.hit_received.connect(_on_hit_received.bind(actor))
		actor.action_started.connect(_on_action_started.bind(actor))
		actor.wading.stepped.connect(_on_water_step.bind(actor.wading))


## Исход удара -> id звука; &"" если звучать нечему.
static func sound_for_hit(result: Dictionary, victim: CombatCharacter3D) -> StringName:
	if result.get("dodged", false):
		return &""
	if not victim.is_alive():
		return SoundBank.KILL
	if result.get("was_guard_broken", false):
		return SoundBank.GUARD_BREAK
	if result.get("was_parried", false):
		return SoundBank.PARRY
	if result.get("was_blocked", false):
		return SoundBank.BLOCK
	if float(result.get("final_damage", 0.0)) > 0.0:
		return SoundBank.HIT
	return &""


## Действие актёра -> id звука; &"" если на старте действия звука нет (замах звучит в активной фазе).
static func sound_for_action(action: StringName) -> StringName:
	match action:
		&"dash":
			return SoundBank.DASH
		&"kick":
			return SoundBank.KICK
		&"heal":
			return SoundBank.HEAL
	return &""


func _on_hit_received(_info: DamageInfo, result: Dictionary, victim: CombatCharacter3D) -> void:
	var id: StringName = sound_for_hit(result, victim)
	if id != &"":
		play(id, victim.global_position + Vector3.UP * 1.2)


func _on_action_started(action: StringName, _data: Variant, actor: CombatCharacter3D) -> void:
	var swing: StringName = &""
	if action == &"attack_light":
		swing = SoundBank.SWING_LIGHT
	elif action == &"attack_heavy" or action == &"technique":
		swing = SoundBank.SWING_HEAVY
	if swing != &"":
		var serial: int = int(_swing_serial.get(actor, 0)) + 1
		_swing_serial[actor] = serial  # новый удар обесценивает таймер прежнего
		var delay: float = swing_delay(actor, swing)
		if delay <= 0.0:
			_play_swing(actor, swing, serial)
		else:
			# Id, а не сам актёр: удалённый за время задержки объект не конвертируется в типизированный
			# аргумент — Godot падает на вызове до проверок внутри (2026-12-09).
			get_tree().create_timer(delay).timeout.connect(_play_swing_deferred.bind(actor.get_instance_id(), swing, serial))
		return
	var id: StringName = sound_for_action(action)
	if id != &"":
		play(id, actor.global_position + Vector3.UP * 1.0)


func _on_water_step(point: Vector3, speed: float, wading: CombatCharacter3D.Wading) -> void:
	if not enabled or _step_players.is_empty():
		return
	var layers: Dictionary = water_step_layers(wading.depth_m, speed)
	for id: StringName in layers:
		var custom: Variant = overrides.get(id)
		var stream: AudioStream = custom as AudioStream if custom is AudioStream else SoundBank.get_stream(id, randi() % maxi(step_variants, 1))
		_start(_step_players[_next_step], stream, float(volume_db.get(id, 0.0)) + float(layers[id]), point)
		_next_step = (_next_step + 1) % _step_players.size()


## Слои шага по воде: id звука -> добавка громкости, дБ. Мельче — тише, глубже — глуше, на беге — громче.
func water_step_layers(depth: float, speed: float) -> Dictionary:
	var db: float = lerpf(step_shallow_db, 0.0, clampf(depth / step_loud_m, 0.0, 1.0))
	db += step_run_db * clampf(inverse_lerp(step_walk_speed, step_run_speed, speed), 0.0, 1.0)
	var dull: float = smoothstep(step_dull_from_m, step_dull_full_m, depth)
	var out: Dictionary = {}
	# доли по мощности: на переходе общая громкость не проваливается
	if dull < 0.98:
		out[SoundBank.WATER_STEP] = db + linear_to_db(sqrt(1.0 - dull))
	if dull > 0.02:
		out[SoundBank.WATER_STEP_DEEP] = db + linear_to_db(sqrt(dull))
	return out


## Через сколько секунд (игрового времени) запускать свист, чтобы его пик пришёлся на конец замаха.
func swing_delay(actor: CombatCharacter3D, swing: StringName) -> float:
	var profile: WeaponData = actor.get_current_attack_profile()
	if profile == null and actor.attack_component != null:
		profile = actor.attack_component.weapon_data
	if profile == null:
		return 0.0
	var scale: float = maxf(actor.attack_component.attack_speed_scale, 0.1) if actor.attack_component != null else 1.0
	var windup: float = profile.windup_time / scale
	var lead: float = stream_for(swing).get_length() * swing_peak
	return maxf(windup - lead, 0.0)


## Свист звучит, только если удар ещё идёт (не отменён hit-react, парированием, дэшем).
func _play_swing_deferred(actor_id: int, swing: StringName, serial: int) -> void:
	var actor := instance_from_id(actor_id) as CombatCharacter3D
	if actor == null:
		return
	_play_swing(actor, swing, serial)


func _play_swing(actor: CombatCharacter3D, swing: StringName, serial: int) -> void:
	if not is_instance_valid(actor) or not actor.is_alive():
		return
	if int(_swing_serial.get(actor, 0)) != serial:
		return
	if actor.attack_component == null or actor.attack_component.phase == MeleeAttackComponent.PHASE_IDLE:
		return
	play(swing, actor.global_position + Vector3.UP * 1.2)


func stream_for(id: StringName) -> AudioStream:
	var custom: Variant = overrides.get(id)
	if custom is AudioStream:
		return custom as AudioStream
	return SoundBank.get_stream(id)


## Проигрывает звук id в точке; возвращает плеер (null, если выключено).
func play(id: StringName, point: Vector3) -> AudioStreamPlayer3D:
	if not enabled or _players.is_empty():
		return null
	var p: AudioStreamPlayer3D = _players[_next]
	_next = (_next + 1) % _players.size()
	_start(p, stream_for(id), float(volume_db.get(id, 0.0)), point)
	return p


func _start(p: AudioStreamPlayer3D, stream: AudioStream, db: float, point: Vector3) -> void:
	p.stream = stream
	p.volume_db = db
	p.pitch_scale = 1.0 + randf_range(-pitch_variation, pitch_variation)
	p.global_position = point
	p.play()
