extends SceneTree
## Тест края глубокой воды (этап 7.1 Г), без окна, только с `--fixed-fps 60`:
##   python3 scripts/tools/run_headless.py --physics res://scripts/tools/test_deep_water_edge.gd
## Берег у открытого моря, телепорт, ждём чанки и маску моря. Тело с формой и маской игрока (после
## посадки; сам игрок заморожен) ведём от берега в море 5 м/с: оно должно встать там, где дно ~1.2 м под водой, и не пройти
## дальше. Лучи по слою мира края не видят (камера), по слою края — видят.
## Второй случай (7.3 Б3) — озеро: берег глубокого озера (без реки на пути), то же тело ведём от берега к середине;
## глубина — от уровня озера до земли с прорезом русел.

const SCENE_PATH := "res://scenes/generated_world.tscn"
const TIMEOUT_MS := 180000
const EdgeScript := preload("res://scripts/world/deep_water_edge.gd")
const WorldWaterScript := preload("res://scripts/world/world_water.gd")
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
var case := 0          # 0 — море, 1 — озеро
var lake_level := 0.0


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
					var h := _ground(p)
					body.global_position = gen.to_global(Vector3(p.x, h + 0.3, p.y))
					phase = 2
		3:
			_finish()
			if case == 1 or fails > 0:
				_report()
				return true
			# озеро
			body.queue_free()
			body = null
			player.process_mode = Node.PROCESS_MODE_INHERIT
			case = 1
			walk_t = 0.0
			max_depth = 0.0
			if not _pick_lake():
				print("SCRIPT ERROR: берег озера не найден")
				quit(1)
				return true
			gen.call("teleport_to", shore)
			wait = 0
			phase = 1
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
	var l := gen.to_local(body.global_position)
	max_depth = maxf(max_depth, _depth(Vector2(l.x, l.z)))
	if walk_t >= WALK_S:
		phase = 3
	return false


## Земля под точкой (координаты мира, м): рельеф с прорезом русел и мелким шумом, как у сетки чанка.
func _ground(p: Vector2) -> float:
	var sampler := gen.get("_sampler") as TerrainSampler
	var h := sampler.height_m(p)
	var w := gen.get("water") as WorldWaterScript
	if w != null and w.carve != null:
		h -= w.carve.cut_at(p.x, p.y, h).x
	return h + sampler.micro_height(p)


## Глубина воды над землёй в точке: море или озеро.
func _depth(p: Vector2) -> float:
	return (float(gen.get("water_level")) if case == 0 else lake_level) - _ground(p)


## Берег глубокого озера: середина глубже 3 м; по лучу от неё наружу — берег (глубина < 0) не дальше 3 км,
## от берега внутрь глубина не убывает (допуск 5 см) до 1.6 м не дальше 80 м, а 1.2 м — не ближе 10 м (пологий), рек на пути нет, не море.
func _pick_lake() -> bool:
	var w := gen.get("water") as WorldWaterScript
	if w == null or w.lakes == null:
		return false
	var lakes := w.lakes
	var rw := w.river_water
	var wl := float(gen.get("water_level"))
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var start := gen.call("start_point") as Vector2
	var cnt := PackedInt32Array([0, 0, 0, 0, 0])   # середин, лучей: река или другое озеро, нет берега, берег не простой, не мелеет
	for i in 20000:
		var c := start + Vector2(rng.randf_range(-20000, 20000), rng.randf_range(-20000, 20000))
		if lakes.share_at(c) < 0.99:
			continue
		var lv := lakes.level_at(c)
		if lv <= wl + 1.0 or lv - _ground(c) < 3.0:
			continue
		cnt[0] += 1
		for k in 16:
			var d := Vector2.from_angle(k * TAU / 16.0)
			var sh := Vector2.INF
			for m in 1500:
				var q := c + d * float(m * 2)
				if lakes.level_at(q) != lv or (rw != null and not rw.water_at(q.x, q.y).is_empty()):
					cnt[1] += 1
					break
				if lv - _ground(q) < 0.0:
					sh = q
					break
			if sh == Vector2.INF:
				cnt[2] += 1
				continue
			if lv - _ground(sh + d * 6.0) > 0.0:
				cnt[3] += 1
				continue
			var ok := false
			var prev := -1.0
			var m12 := -1
			for m in 80:
				var dd := lv - _ground(sh - d * float(m))
				if dd < prev - 0.05:
					break
				prev = maxf(prev, dd)
				if dd > 1.2 and m12 < 0:
					m12 = m
				if dd > 1.6:
					ok = m12 >= 10   # пологий берег: до 1.2 м не меньше 10 м
					break
			if not ok:
				cnt[4] += 1
				continue
			shore = sh
			sea_dir = -d
			lake_level = lv
			print("берег озера: (%.0f, %.0f), уровень %.1f м, к середине %s" % [sh.x, sh.y, lv, -d])
			return true
	print("отбор озёр: середин %d, лучей — река или другое озеро %d, без берега %d, берег не простой %d, крутой или не мелеет %d" % [
			cnt[0], cnt[1], cnt[2], cnt[3], cnt[4]])
	return false


func _finish() -> void:
	var local := gen.to_local(body.global_position)
	var p := Vector2(local.x, local.z)
	var along := (p - shore).dot(sea_dir)
	var depth := _depth(p)
	print("[%s] игрок встал в %.1f м от берега к воде (вбок %.1f м), глубина дна %.2f м, тело на высоте %.2f" % [
			"море" if case == 0 else "озеро", along, (p - shore).dot(sea_dir.orthogonal()), depth, local.y])
	_check(along > 0.0, "игрок дошёл до воды (не застрял на берегу)")
	_check(depth > 0.9 and depth < 1.4, "встал у глубины ~1.2 м")
	_check(max_depth < 1.4, "по пути тело не заходило глубже 1.4 м (макс %.2f)" % max_depth)
	# Брод (7.5): глубина под ступнями, которую мир отдаёт персонажам, — та же
	var feet := body.global_position
	var lv := float(gen.call("water_level_at", feet))
	_check(absf((lv - feet.y) - depth) < 0.15, "глубина для брода %.2f м" % (lv - feet.y))
	_check(is_nan(float(gen.call("water_level_at", feet + Vector3.UP * 3.0))), "над гладью воды нет")
	if case == 1:
		_check_rivers()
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


## Брод в реках: на серединах кусков уровень для персонажа равен глади реки; время одного замера.
func _check_rivers() -> void:
	var rw := (gen.get("water") as WorldWaterScript).river_water
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var pts: Array[Vector3] = []
	var want := PackedFloat32Array()
	for i in 4000:
		var o := rng.randi_range(0, rw.count - 1) * rw.F
		var p := Vector2(rw.piece[o] + rw.piece[o + 2], rw.piece[o + 1] + rw.piece[o + 3]) * 0.5
		var r := rw.water_at(p.x, p.y)
		var g := _ground(p)
		if r.is_empty() or r[1] < 1.0 or r[0] < g + 0.2 or int(r[5]) != 0 or r[8] > 0.0:
			continue
		pts.append(gen.to_global(Vector3(p.x, g, p.y)))
		want.append(r[0])
	var bad := 0
	var us := Time.get_ticks_usec()
	for i in pts.size():
		var lv := float(gen.call("water_level_at", pts[i]))
		if is_nan(lv) or absf(lv - want[i]) > 0.05:
			bad += 1
	var each := float(Time.get_ticks_usec() - us) / maxf(pts.size(), 1.0)
	_check(pts.size() > 300 and bad == 0, "реки: %d мест, расхождений %d, замер %.0f мкс" % [pts.size(), bad, each])


func _report() -> void:
	if fails == 0:
		print("ALL DEEP WATER EDGE TESTS PASSED 100%!")
	else:
		print("SCRIPT ERROR: провалов %d" % fails)
	quit(0 if fails == 0 else 1)
