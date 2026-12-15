extends SceneTree
## Проверка вида мира С ОКНОМ (то, что без окна не видно: шейдеры травы и деревьев, дальний рельеф, дымка).
## Запуск: `godot --path . --fixed-fps 60 -s res://scripts/tools/world_visual_check.gd [-- --out ПАПКА]`
## (не через раннер тестов: там всё без окна). Снимки — в ПАПКУ (по умолчанию user://visual_check/):
##   1_start.png          — старт, всё догружено (трава, даль — ждём, пока дальний рельеф достроится);
##   2_far.png            — после телепорта на ≥20 км и переноса начала координат: низкая суша у воды вне леса
##                          (там у травы рваная маска — сломанный шейдер травы виден сразу, в лесу трава сплошная);
##   3_after_rebase.png   — тот же вид после переноса начала координат с уже загруженной травой
##                          (мир и игрок уводятся на 5 км от нуля сцены, затем настоящий перенос).
## Автоматически сверяется только 2 ↔ 3: кадры должны почти совпасть (отличие — колыхание травы).
## Остальное — смотреть глазами: трава сплошная (не квадратами чанков), даль без щелей, дымка.

const SCENE_PATH := "res://scenes/generated_world.tscn"
const TIMEOUT_MS := 90000
const SETTLE_FRAMES := 120
## Доля пикселей кадра, отличающихся больше чем на DIFF_LEVEL (из 255), допустимая для 2 ↔ 3.
const MAX_DIFF_SHARE := 0.05
const DIFF_LEVEL := 40

var gen: Node3D
var player: Node3D
var phase := 0
var wait := 0
var t0 := 0
var out_dir := "user://visual_check"
var failures := 0


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var i := args.find("--out")
	if i >= 0 and i + 1 < args.size():
		out_dir = args[i + 1]
	DirAccess.make_dir_recursive_absolute(out_dir)
	var scene := (load(SCENE_PATH) as PackedScene).instantiate()
	gen = scene.get_node("ChunkContainer") as Node3D
	t0 = Time.get_ticks_msec()
	root.add_child.call_deferred(scene)


func _all_loaded() -> bool:
	var s := gen.get("streamer") as ChunkStreamer
	var far: Variant = gen.get("far_terrain")
	var far_ready : bool = far == null or (int((far as Object).call("tile_count")) > 0 and not bool((far as Object).call("busy")))
	return bool(gen.get("_gen_player_placed")) and s.chunks_in_scene() and s.spawn_queue_size() == 0 \
			and s.grass_queue_size() == 0 and far_ready


func _shot(file: String) -> Image:
	var img := root.get_viewport().get_texture().get_image()
	var path := out_dir.path_join(file)
	img.save_png(path)
	print("снимок %s (переносов %d, от нуля сцены %.2f км)" % [ProjectSettings.globalize_path(path),
			int(gen.get("rebase_count")), player.global_position.length() / 1000.0])
	return img


## Доля пикселей, где хоть один канал отличается больше чем на DIFF_LEVEL.
func _diff_share(a: Image, b: Image) -> float:
	var w := mini(a.get_width(), b.get_width())
	var h := mini(a.get_height(), b.get_height())
	var bad := 0
	var total := 0
	for y in range(0, h, 4):
		for x in range(0, w, 4):
			var ca := a.get_pixel(x, y)
			var cb := b.get_pixel(x, y)
			total += 1
			if maxf(maxf(absf(ca.r - cb.r), absf(ca.g - cb.g)), absf(ca.b - cb.b)) * 255.0 > DIFF_LEVEL:
				bad += 1
	return float(bad) / float(maxi(total, 1))


var far_img: Image


## Точка ≥20 км от старта: суша чуть выше воды, вне леса (сид фиксирован — место всегда одно).
func _pick_shore() -> Vector2:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var sampler := gen.get("_sampler") as TerrainSampler
	var wl := float(gen.get("water_level"))
	var p := Vector2.ZERO
	var obj_f := sampler.object_factors(null)
	for i in 400:
		p = gen.call("random_land_point", 20000.0, rng)
		var ph := sampler.height_m(p)
		if ph > wl and ph < wl + 8.0 and sampler.objects_weight(p, obj_f) < 0.1:
			print("берег найден за %d попыток: (%.0f, %.0f), высота %.1f м" % [i + 1, p.x, p.y, sampler.height_m(p)])
			return p
	print("берег не найден — случайная суша")
	return p


func _process(_delta: float) -> bool:
	if player == null:
		player = get_first_node_in_group("player") as Node3D
		if player == null:
			return false
	if Time.get_ticks_msec() - t0 > TIMEOUT_MS:
		print("ТАЙМ-АУТ на фазе %d" % phase)
		failures += 1
		_finish()
		return true
	match phase:
		0:
			if _all_loaded():
				wait += 1
				if wait > SETTLE_FRAMES:
					_shot("1_start.png")
					gen.call("teleport_to", _pick_shore())
					wait = 0
					phase = 1
		1:
			if _all_loaded():
				wait += 1
				if wait > SETTLE_FRAMES:
					far_img = _shot("2_far.png")
					var off := Vector3(5000.0, 0.0, 0.0)
					gen.global_position += off
					player.global_position += off
					gen.call("_rebase_origin", player)
					wait = 0
					phase = 2
		2:
			wait += 1
			if wait == 2:
				var share := _diff_share(far_img, _shot("3_after_rebase.png"))
				print("2 ↔ 3: отличается %.1f%% пикселей (допуск %.0f%%)" % [share * 100.0, MAX_DIFF_SHARE * 100.0])
				if share > MAX_DIFF_SHARE:
					failures += 1
					print("   !! вид после переноса начала координат изменился")
				_finish()
				return true
	return false


func _finish() -> void:
	print("ИТОГ: %s — снимки посмотреть глазами" % ("OK" if failures == 0 else "ПРОВАЛОВ %d" % failures))
	quit(0 if failures == 0 else 1)
