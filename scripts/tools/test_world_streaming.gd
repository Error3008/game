extends SceneTree
## Этап 3 roadmap мира: подгрузка чанков на ходу, перенос начала координат и телепорт (логика, без окна).
##
## Одна загрузка generated_world.tscn, сценарии подряд:
##   1. старт: игрок на земле, высота совпадает с рельефом, чанков вне радиуса нет, дублей нет;
##   2. ходьба WALK_M м (20 м/с, как бег с запасом; без окна шаг ждёт подгрузку земли впереди): кольцо следует за игроком, после остановки — то же, что на старте;
##   3. перенос начала координат: телепорт на 3,8 км (переноса ещё нет), затем пешком через порог 4 км —
##      ровно один перенос, шаг в координатах мира как обычный, высота не прыгает, чанков в этот кадр
##      пропадает не больше, чем в обычный кадр ходьбы (т. е. ничего не перегружается);
##   4. телепорт на ≥20 км (случайная суша, сид фиксирован) — перенос, игрок у нуля сцены, на земле;
##      обратно к старту — отпечаток чанков совпадает со стартовым бит в бит.
## Отпечаток чанков — по коллизии рельефа, стволам и числу объектов (не по сетке отрисовки: без окна
## у заглушки отрисовки бывает гонка `wrong RID` при сборке сеток в потоках — с окном её нет, тест её не считает).
## Дальний рельеф без окна не строится — его вид проверяется снимками с окном.

const SCENE_PATH := "res://scenes/generated_world.tscn"
const WALK_M := 600.0
const STEP_M := 1.0 / 3.0         # м за физический кадр (20 м/с)
const HEIGHT_TOL_M := 3.0         # игрок над рельефом (капсула, мелкий шум)
const TIMEOUT_MS := 170000
const SETTLE_FRAMES := 60

var gen: Node3D
var player: CharacterBody3D
var failures := 0
var frames := 0
var phase := 0
var phase_frame := 0
var t0 := 0

var fp_home := ""
var dir := Vector2.ZERO
var walked := 0.0
var prev_local := Vector3.ZERO
var prev_ids := {}
var prev_rebase := 0
var rebase_at_walk_start := 0
var max_removed := 0
var max_step := 0.0
var wait_frames := 0               # кадров ходьбы, когда земля под следующим шагом ещё не загрузилась
var rng := RandomNumberGenerator.new()


func _init() -> void:
	var scene := (load(SCENE_PATH) as PackedScene).instantiate()
	gen = scene.get_node("ChunkContainer") as Node3D
	t0 = Time.get_ticks_msec()
	root.add_child.call_deferred(scene)


func _fail(msg: String) -> void:
	failures += 1
	push_error(msg)
	print("   !! " + msg)


func _streamer() -> ChunkStreamer:
	return gen.get("streamer") as ChunkStreamer


func _rebases() -> int:
	return int(gen.get("rebase_count"))


## Всё загружено и игрок поставлен.
func _placed() -> bool:
	var s := _streamer()
	return bool(gen.get("_gen_player_placed")) and s.chunks_in_scene() and s.spawn_queue_size() == 0 \
			and (s.get("_unload_queue") as Array).is_empty() and player.process_mode != Node.PROCESS_MODE_DISABLED


func _chunk_nodes() -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for ch: Node in gen.get_children():
		var mi := ch as MeshInstance3D
		if mi != null and not mi.is_queued_for_deletion():
			out.append(mi)
	return out


func _ids() -> Dictionary:
	var d := {}
	for mi: MeshInstance3D in _chunk_nodes():
		d[mi.get_instance_id()] = true
	return d


## Отпечаток загруженных чанков: позиция (локальная в мире), сумма вершин коллизии рельефа, стволы, объекты.
func _fingerprint() -> String:
	var lines: PackedStringArray = []
	for mi: MeshInstance3D in _chunk_nodes():
		var faces_sum := Vector3.ZERO
		var faces_n := 0
		var trunks := 0
		var inst := 0
		for sub: Node in mi.get_children():
			if sub is StaticBody3D and sub.has_meta(WorldSpawner.TRUNK_BODY_META):
				# Формы стволов — прямо в физическом сервере, без узлов-детей.
				trunks += PhysicsServer3D.body_get_shape_count((sub as StaticBody3D).get_rid())
			elif sub is StaticBody3D:
				for cs: Node in sub.get_children():
					var shape := (cs as CollisionShape3D).shape as ConcavePolygonShape3D
					if shape != null:
						var f := shape.get_faces()
						faces_n += f.size()
						for p: Vector3 in f:
							faces_sum += p
			elif sub is MultiMeshInstance3D and (sub as MultiMeshInstance3D).multimesh != null:
				inst += (sub as MultiMeshInstance3D).multimesh.instance_count
		lines.append("%s|%d|%s|%d|%d" % [mi.position, faces_n, faces_sum, trunks, inst])
	lines.sort()
	return "\n".join(lines).md5_text()


## Общие проверки на месте: игрок на земле, высота как у рельефа, чанков вне радиуса нет, дублей нет,
## число узлов чанков = число загруженных в ChunkStreamer.
func _check_here(tag: String) -> void:
	var local := gen.to_local(player.global_position)
	var xz := Vector2(local.x, local.z)
	var sampler := gen.get("_sampler") as TerrainSampler
	var h := sampler.height_m(xz) + sampler.micro_height(xz)
	var lim := (float(gen.get("generate_radius")) + 3.0) * 16.0
	var far_chunks := 0
	var seen := {}
	var dups := 0
	var nodes := _chunk_nodes()
	for mi: MeshInstance3D in nodes:
		if seen.has(mi.position):
			dups += 1
		seen[mi.position] = true
		if Vector2(mi.position.x + 8.0, mi.position.z + 8.0).distance_to(xz) > lim:
			far_chunks += 1
	print("[%s] игрок (%.0f, %.1f, %.0f), рельеф %.1f, на полу %s, от нуля сцены %.2f км, чанков %d (в streamer %d), вне радиуса %d, дублей %d, переносов %d" % [
		tag, local.x, local.y, local.z, h, player.is_on_floor(), player.global_position.length() / 1000.0,
		nodes.size(), _streamer().loaded_count(), far_chunks, dups, _rebases()])
	if not player.is_on_floor():
		_fail("%s: игрок не на земле" % tag)
	if absf(local.y - h) > HEIGHT_TOL_M:
		_fail("%s: игрок на %.1f м, рельеф %.1f м" % [tag, local.y, h])
	if far_chunks > 0:
		_fail("%s: %d чанков вне радиуса" % [tag, far_chunks])
	if dups > 0:
		_fail("%s: %d дублей чанков" % [tag, dups])
	if nodes.size() != _streamer().loaded_count():
		_fail("%s: узлов чанков %d, а в streamer %d" % [tag, nodes.size(), _streamer().loaded_count()])


## Направление от старта, где на 3,8–4,2 км суша (для прохода через порог пешком).
func _pick_dir() -> Vector2:
	var sampler := gen.get("_sampler") as TerrainSampler
	var wl := float(gen.get("water_level"))
	var st: Vector2 = gen.call("start_point")
	for i in 36:
		var d := Vector2.from_angle(TAU * i / 36.0)
		var ok := true
		for r: float in [3800.0, 3900.0, 4000.0, 4100.0, 4200.0]:
			if sampler.height_m(st + d * r) < wl + 2.0:
				ok = false
		if ok:
			return d
	return Vector2.RIGHT


func _next(p: int) -> void:
	phase = p
	phase_frame = frames


func _finish() -> void:
	print("ИТОГ: %s" % ("OK" if failures == 0 else "ПРОВАЛОВ %d" % failures))
	print("PASSED" if failures == 0 else "FAILED")
	quit(0 if failures == 0 else 1)


## Шаг пешком по направлению; на каждом кадре — непрерывность в координатах мира и разбор кадра переноса.
func _walk_step() -> void:
	var local := gen.to_local(player.global_position)
	var step := Vector2(local.x - prev_local.x, local.z - prev_local.z).length()
	max_step = maxf(max_step, step)
	var ids := _ids()
	var removed := 0
	for k: int in prev_ids:
		if not ids.has(k):
			removed += 1
	var rc := _rebases()
	if rc != prev_rebase:
		print("   перенос на %.0f м пути: шаг в мире %.3f м, высота %.2f → %.2f, чанков пропало %d (в обычный кадр до %d), от нуля сцены %.2f км" % [
			walked, step, prev_local.y, local.y, removed, max_removed, player.global_position.length() / 1000.0])
		if step > 1.0:
			_fail("перенос: скачок в координатах мира %.3f м" % step)
		if absf(local.y - prev_local.y) > 1.0:
			_fail("перенос: высота прыгнула %.2f → %.2f" % [prev_local.y, local.y])
		if removed > maxi(max_removed, 2):
			_fail("перенос: пропало %d чанков (перезагрузка?)" % removed)
		prev_rebase = rc
	else:
		max_removed = maxi(max_removed, removed)
	prev_ids = ids
	prev_local = local
	# Без окна кадры идут быстрее реального времени, а чанки грузятся в реальном — ждём землю под
	# следующим шагом, иначе тест обгоняет подгрузку и игрок падает за край загруженного.
	var nxt := player.global_position + Vector3(dir.x, 0.0, dir.y) * (STEP_M + 2.0)
	var ground := player.get_world_3d().direct_space_state.intersect_ray(
			PhysicsRayQueryParameters3D.create(nxt + Vector3.UP * 200.0, nxt + Vector3.DOWN * 200.0, 1))
	if ground.is_empty():
		wait_frames += 1
		return
	player.global_position += Vector3(dir.x, 0.0, dir.y) * STEP_M
	walked += STEP_M


func _start_walk() -> void:
	walked = 0.0
	max_step = 0.0
	wait_frames = 0
	max_removed = 0
	prev_local = gen.to_local(player.global_position)
	prev_ids = _ids()
	prev_rebase = _rebases()
	rebase_at_walk_start = prev_rebase


func _physics_process(_delta: float) -> bool:
	frames += 1
	if player == null:
		player = get_first_node_in_group("player") as CharacterBody3D
		if player == null:
			return false
	if Time.get_ticks_msec() - t0 > TIMEOUT_MS:
		_fail("тайм-аут на фазе %d" % phase)
		_finish()
		return true
	match phase:
		0:
			if _placed():
				_next(1)
		1:
			if frames - phase_frame == SETTLE_FRAMES:
				print("1. Старт")
				_check_here("старт")
				fp_home = _fingerprint()
				dir = _pick_dir()
				print("2. Ходьба %.0f м по (%.2f, %.2f)" % [WALK_M, dir.x, dir.y])
				_start_walk()
				_next(2)
		2:
			_walk_step()
			if walked >= WALK_M:
				print("   прошли %.0f м, наибольший шаг за кадр %.3f м, ждали подгрузку %d кадров" % [walked, max_step, wait_frames])
				if _rebases() != rebase_at_walk_start:
					_fail("ходьба у старта: перенос не ожидался (%d)" % _rebases())
				_next(3)
		3:
			if _placed() and frames - phase_frame >= SETTLE_FRAMES:
				_check_here("после ходьбы")
				print("3. Перенос начала координат: телепорт на 3,8 км, затем пешком через 4 км")
				var st: Vector2 = gen.call("start_point")
				gen.call("teleport_to", st + dir * 3800.0)
				if _rebases() != 0:
					_fail("телепорт на 3,8 км: перенос не ожидался")
				_next(4)
		4:
			if _placed() and frames - phase_frame >= SETTLE_FRAMES:
				_check_here("3,8 км")
				_start_walk()
				_next(5)
		5:
			_walk_step()
			if walked >= 500.0:
				print("   прошли %.0f м, наибольший шаг за кадр %.3f м, ждали подгрузку %d кадров" % [walked, max_step, wait_frames])
				if _rebases() - rebase_at_walk_start != 1:
					_fail("через порог: переносов %d, ожидался 1" % (_rebases() - rebase_at_walk_start))
				_next(6)
		6:
			if _placed() and frames - phase_frame >= SETTLE_FRAMES:
				_check_here("после переноса")
				if player.global_position.length() > 1500.0 + 1000.0:
					_fail("после переноса игрок далеко от нуля сцены")
				print("4. Телепорт на ≥20 км и обратно")
				rng.seed = 7
				prev_rebase = _rebases()
				gen.call("teleport_to", gen.call("random_land_point", 20000.0, rng))
				if _rebases() != prev_rebase + 1:
					_fail("телепорт вдаль: переноса не было")
				_next(7)
		7:
			if _placed() and frames - phase_frame >= SETTLE_FRAMES:
				_check_here("вдали")
				var p := player.global_position
				if Vector2(p.x, p.z).length() > 4000.0:
					_fail("вдали: игрок в %.0f м от нуля сцены" % Vector2(p.x, p.z).length())
				gen.call("teleport_to", gen.call("start_point"))
				_next(8)
		8:
			if _placed() and frames - phase_frame >= SETTLE_FRAMES:
				_check_here("дома")
				var same := _fingerprint() == fp_home
				print("   отпечаток дома совпал: %s" % same)
				if not same:
					_fail("дома: отпечаток чанков не совпал со стартовым")
				_finish()
				return true
	return false
