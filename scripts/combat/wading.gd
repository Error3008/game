extends RefCounted
## Брод (этап 7.5): глубина воды под персонажем и что она меняет — скорость, бег, разгон, рывок. Одинаково для игрока
## и врагов. Уровень глади даёт узел группы WATER_GROUP методом water_level_at(точка в мире) (world_generation.gd);
## узла нет (арена, дуэли, тесты) — глубина 0, всё как на суше. Числа — CharacterStats, группа Wading.

## Стопа коснулась дна в воде: точка на глади над стопой (м мира), горизонтальная скорость персонажа, м/с.
## По нему — круги и брызги (fx/water_fx.gd).
signal stepped(point: Vector3, speed: float)

const WATER_GROUP := &"water_surface"
## Как часто меряется глубина, с (между замерами она подтягивается плавно).
const MEASURE_S := 0.1
const SMOOTH_RATE := 12.0
## Длина цикла клипов Walk и Wade_Fwd, с (в дереве анимаций они смешиваются с общим тактом).
const WALK_CYCLE_S := 0.875
const WADE_CYCLE_S := 1.5416666
## Касание стопы: кость поднялась над ступнями тела выше первого, потом опустилась ниже второго, м.
## Опорная стопа во всех клипах — 0,025; самый низкий шаг (боевой вбок) поднимает её до 0,13.
const FOOT_UP_M := 0.10
const FOOT_DOWN_M := 0.055
## Кости ноги от стопы к бедру (без L/R) — по ним точка, где нога выходит из воды.
const LEG_BONES: Array[String] = ["Foot.", "LowLeg.", "UpLeg."]

## Глубина от ступней до глади, м (0 — не в воде): по последнему замеру и плавная.
var measured_m: float = 0.0
var depth_m: float = 0.0
## Уровень глади над последним местом замера, м мира (NAN — воды нет).
var surface_y: float = NAN

var _stats: CharacterStats = CharacterStats.new()
var _water: Node = null
var _timer: float = 0.0
var _skeleton: Skeleton3D = null
var _legs: Array[PackedInt32Array] = []
var _lifted: Array[bool] = [false, false]


func update(actor: Node3D, stats: CharacterStats, delta: float) -> void:
	_stats = stats
	_timer -= delta
	if _timer <= 0.0:
		_timer = MEASURE_S
		_measure(actor)
	depth_m = lerpf(depth_m, measured_m, clampf(SMOOTH_RATE * delta, 0.0, 1.0))
	if absf(depth_m - measured_m) < 0.001:
		depth_m = measured_m
	_track_feet(actor)


## Точка, где нога side (0 — левая, 1 — правая) пересекает гладь; гладь выше бедра — над бедром.
func leg_point(actor: Node3D, side: int) -> Vector3:
	if not _find_legs(actor):
		return Vector3(actor.global_position.x, surface_y, actor.global_position.z)
	var a := _bone_pos(_legs[side][0])
	for i in range(1, LEG_BONES.size()):
		var b := _bone_pos(_legs[side][i])
		if b.y >= surface_y and b.y > a.y:
			a = a.lerp(b, clampf(inverse_lerp(a.y, b.y, surface_y), 0.0, 1.0))
			break
		a = b
	return Vector3(a.x, surface_y, a.z)


func _track_feet(actor: Node3D) -> void:
	if measured_m <= 0.0 or not _find_legs(actor):
		_lifted[0] = false
		_lifted[1] = false
		return
	for side in 2:
		var h := _bone_pos(_legs[side][0]).y - actor.global_position.y
		if h > FOOT_UP_M:
			_lifted[side] = true
		elif h < FOOT_DOWN_M and _lifted[side]:
			_lifted[side] = false
			var body := actor as CharacterBody3D
			var v := body.velocity if body != null else Vector3.ZERO
			stepped.emit(leg_point(actor, side), Vector2(v.x, v.z).length())


func _bone_pos(bone: int) -> Vector3:
	return _skeleton.global_transform * _skeleton.get_bone_global_pose(bone).origin


func _find_legs(actor: Node3D) -> bool:
	if is_instance_valid(_skeleton):
		return not _legs.is_empty()
	_legs.clear()
	_skeleton = actor.find_child("Skeleton3D", true, false) as Skeleton3D
	if _skeleton == null:
		return false
	for s: String in ["L", "R"]:
		var ids := PackedInt32Array()
		for b in LEG_BONES:
			ids.append(_skeleton.find_bone(b + s))
		if ids.has(-1):
			_legs.clear()
			return false
		_legs.append(ids)
	return true


func _measure(actor: Node3D) -> void:
	if not is_instance_valid(_water):
		_water = actor.get_tree().get_first_node_in_group(WATER_GROUP)
	surface_y = float(_water.call(&"water_level_at", actor.global_position)) if _water != null else NAN
	measured_m = 0.0 if is_nan(surface_y) else maxf(surface_y - actor.global_position.y, 0.0)


## Множитель скорости: 1 до wade_from_m, у колена, у бедра и у края глубокой воды — свои доли, между ними плавно.
func speed_factor() -> float:
	var d := depth_m
	if d <= _stats.wade_from_m:
		return 1.0
	if d <= _stats.wade_knee_m:
		return remap(d, _stats.wade_from_m, _stats.wade_knee_m, 1.0, _stats.wade_knee_speed)
	if d <= _stats.wade_full_m:
		return remap(d, _stats.wade_knee_m, _stats.wade_full_m, _stats.wade_knee_speed, _stats.wade_full_speed)
	return remap(minf(d, _stats.wade_deep_m), _stats.wade_full_m, _stats.wade_deep_m, _stats.wade_full_speed, _stats.wade_deep_speed)


## Сколько осталось от бега: 1 — бежит как на суше, 0 (от колена) — бег равен ходьбе.
func run_share() -> float:
	return 1.0 - clampf(inverse_lerp(_stats.wade_from_m, _stats.wade_knee_m, depth_m), 0.0, 1.0)


## Доля брода: 0 — суша, 1 — от wade_full_m.
func share() -> float:
	return smoothstep(_stats.wade_from_m, _stats.wade_full_m, depth_m)


## Скорость, под которую сделана смесь «ходьба ↔ брод» (t — доля брода в дереве): длина шага / длина цикла.
func clip_speed(t: float) -> float:
	var stride := lerpf(_stats.walk_clip_speed * WALK_CYCLE_S, _stats.wade_clip_speed * WADE_CYCLE_S, t)
	return stride / lerpf(WALK_CYCLE_S, WADE_CYCLE_S, t)


## Скорость рывка бегом в бою (погоня ИИ): сверх боевого шага calm — это бег, он гаснет вместе с бегом. На суше — speed.
func burst_speed(speed: float, calm: float) -> float:
	return lerpf(minf(speed, calm), speed, run_share()) * speed_factor()


func accel_factor() -> float:
	return lerpf(1.0, _stats.wade_accel, share())


func decel_factor() -> float:
	return lerpf(1.0, _stats.wade_decel, share())


func dash_allowed() -> bool:
	return measured_m <= _stats.wade_knee_m
