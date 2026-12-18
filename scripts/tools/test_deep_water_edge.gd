extends SceneTree
## Тест края глубокой воды (этап 7.1 Г), без окна, только с `--fixed-fps 60`:
##   python3 scripts/tools/run_headless.py --physics res://scripts/tools/test_deep_water_edge.gd
## Берег у открытого моря, телепорт, ждём чанки и маску моря. Тело с формой и маской игрока (после
## посадки; сам игрок заморожен) ведём от берега в море 5 м/с: оно должно встать там, где дно ~1.2 м под водой, и не пройти
## дальше. Лучи по слою мира края не видят (камера), по слою края — видят.

const SCENE_PATH := "res://scenes/generated_world.tscn"
const TIMEOUT_MS := 180000
const EdgeScript := preload("res://scripts/world/deep_water_edge.gd")
const WALK_SPEED := 5.0
const WALK_S := 25.0

var gen: Node3D
var player: CharacterBody3D
var body: CharacterBody3D   # копия формы и маски игрока
var phase := 0
var wait := 0
var t0 := 0
var shore := Vector2.ZERO
var sea_dir := Vector2.RIGHT
var walk_t := 0.0
var fails := 0
var max_depth := 0.0   # самое глубокое дно под телом за проход (с мелким шумом высоты, как у сетки)


func _init() -> void:
	var scene := (load(SCENE_PATH) as PackedScene).instantiate()
	gen = scene.get_node("ChunkContainer") as Node3D
	t0 = Time.get_ticks_msec()
	root.add_child.call_deferred(scene)


func _check(ok: bool, msg: String) -> void:
	if ok:
		print(">> OK: " + msg)
	else:
		fails += 1
		print(">> ПРОВАЛ: " + msg)


func _ready_all() -> bool:
	var s := gen.get("streamer") as ChunkStreamer
	return bool(gen.get("_gen_player_placed")) and s.chunks_in_scene() and s.spawn_queue_size() == 0 \
			and s.deep_edge.ready() and s.get("_edge_wait").is_empty()


func _pick_shore() -> bool:
	var sampler := gen.get("_sampler") as TerrainSampler
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var start := gen.call("start_point") as Vector2
	for i in 4000:
		var p := start + Vector2(rng.randf_range(-20000, 20000), rng.randf_range(-20000, 20000))
		var h := sampler.height_m(p)
		if h < 0.5 or h > 3.0:
			continue
		for k in 16:
			var d := Vector2.from_angle(k * TAU / 16.0)
			if sampler.height_m(p + d * 60.0) < -3.0 and sampler.height_m(p + d * 150.0) < -15.0 \
					and sampler.height_m(p + d * 400.0) < -25.0 and sampler.height_m(p - d * 40.0) > h:
				shore = p
				sea_dir = d
				print("берег: (%.0f, %.0f), высота %.1f м, к морю %s" % [p.x, p.y, h, d])
				return true
	return false


func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - t0 > TIMEOUT_MS:
		print("ТАЙМ-АУТ на фазе %d" % phase)
		print("SCRIPT ERROR: тайм-аут")
		quit(1)
		return true
	if player == null:
		player = get_first_node_in_group("player") as CharacterBody3D
		return false
	match phase:
		0:
			if _ready_all():
				if not _pick_shore():
					print("SCRIPT ERROR: берег не найден")
					quit(1)
					return true
				gen.call("teleport_to", shore)
				wait = 0
				phase = 1
		1:
			if _ready_all():
				wait += 1
				if wait > 60:
					_check(player.collision_mask & EdgeScript.LAYER != 0,
							"маска игрока видит слой края (%d)" % player.collision_mask)
					# тело — в 2 м от берега на суше
					body = CharacterBody3D.new()
					body.collision_layer = 0
					body.collision_mask = player.collision_mask
					for ch in player.get_children():
						if ch is CollisionShape3D:
							var cs := (ch as CollisionShape3D).duplicate() as CollisionShape3D
							body.add_child(cs)
					player.process_mode = Node.PROCESS_MODE_DISABLED
					root.add_child(body)
					var p := shore - sea_dir * 2.0
					var h := (gen.get("_sampler") as TerrainSampler).height_m(p)
					body.global_position = gen.to_global(Vector3(p.x, h + 0.3, p.y))
					phase = 2
		3:
			_finish()
			return true
	return false


func _physics_process(delta: float) -> bool:
	if phase != 2:
		return false
	walk_t += delta
	var dir := gen.global_transform.basis * Vector3(sea_dir.x, 0.0, sea_dir.y)
	body.velocity.x = dir.x * WALK_SPEED
	body.velocity.z = dir.z * WALK_SPEED
	body.velocity.y = 0.0 if body.is_on_floor() else body.velocity.y - 9.8 * delta
	body.move_and_slide()
	var sampler := gen.get("_sampler") as TerrainSampler
	var l := gen.to_local(body.global_position)
	var q := Vector2(l.x, l.z)
	max_depth = maxf(max_depth, float(gen.get("water_level")) - sampler.height_m(q) - sampler.micro_height(q))
	if walk_t >= WALK_S:
		phase = 3
	return false


func _finish() -> void:
	var sampler := gen.get("_sampler") as TerrainSampler
	var wl := float(gen.get("water_level"))
	var local := gen.to_local(body.global_position)
	var p := Vector2(local.x, local.z)
	var along := (p - shore).dot(sea_dir)
	var depth := wl - sampler.height_m(p) - sampler.micro_height(p)
	print("игрок встал в %.1f м от берега к морю (вбок %.1f м), глубина дна %.2f м, тело на высоте %.2f" % [
			along, (p - shore).dot(sea_dir.orthogonal()), depth, local.y])
	_check(along > 0.0, "игрок дошёл до воды (не застрял на берегу)")
	_check(depth > 0.9 and depth < 1.4, "встал у глубины ~1.2 м")
	_check(max_depth < 1.4, "по пути тело не заходило глубже 1.4 м (макс %.2f)" % max_depth)
	# Лучи: по слою мира край не виден, по слою края — виден
	var space := body.get_world_3d().direct_space_state
	var a := body.global_position + Vector3.UP * 1.0
	var dir := gen.global_transform.basis * Vector3(sea_dir.x, 0.0, sea_dir.y)
	var b := a + dir * 6.0
	var q1 := PhysicsRayQueryParameters3D.create(a, b, 1)
	var hit1 := space.intersect_ray(q1)
	var q8 := PhysicsRayQueryParameters3D.create(a, b, EdgeScript.LAYER)
	q8.hit_back_faces = true
	var hit8 := space.intersect_ray(q8)
	_check(hit1.is_empty() or (hit1["collider"] as Node).name != "DeepWaterEdge", "луч по слою мира край не видит")
	_check(not hit8.is_empty(), "луч по слою края упирается в край")
	if fails == 0:
		print("ALL DEEP WATER EDGE TESTS PASSED 100%!")
	else:
		print("SCRIPT ERROR: провалов %d" % fails)
	quit(0 if fails == 0 else 1)
