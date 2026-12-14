extends SceneTree
## Карты мира в трёх масштабах без окна (этап 2.0 roadmap мира): весь мир, регион и окрестность точки старта,
## в режимах «биомы» и «по высоте». Берёт ChunkContainer из generated_world.tscn (без добавления в дерево).
## Запуск: godot --headless -s res://scripts/tools/render_world_maps.gd [-- <папка>]  (по умолчанию res://saves/maps);
## плюс карта маски гор по всему миру.

const SCENE_PATH := "res://scenes/generated_world.tscn"


func _init() -> void:
	var out_dir := "res://saves/maps"
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		out_dir = args[0]
	var root_scene := (load(SCENE_PATH) as PackedScene).instantiate()
	var gen: Node = root_scene.get_node("ChunkContainer")
	var t0 := Time.get_ticks_msec()
	var saved: PackedStringArray = gen.render_world_maps(out_dir)
	var expected := 7
	if _mountain_report(gen, out_dir):
		saved.append(out_dir + "/world_mountain_mask.png")
	print("Готово: %d карт за %.1f с" % [saved.size(), (Time.get_ticks_msec() - t0) / 1000.0])
	root_scene.free()
	quit(0 if saved.size() == expected else 1)


## Карта маски гор по всему миру (белое — горы, синее — море) и сводка: наибольшая высота,
## доля суши и доля суши под горами (по сетке карты).
func _mountain_report(gen: Node, out_dir: String) -> bool:
	var s: TerrainSampler = gen._sampler
	const SIZE := 512
	var view: Array = gen.maps_world_view()
	var span: float = view[1]
	var origin: Vector2 = (view[0] as Vector2) - Vector2(span, span) * 0.5
	var step := span / SIZE
	var img := Image.create(SIZE, SIZE, false, Image.FORMAT_RGB8)
	var land := 0
	var mountain := 0
	var hilly := 0
	var max_h := -INF
	var max_pos := Vector2.ZERO
	for y in range(SIZE):
		for x in range(SIZE):
			var pos := origin + Vector2(x, y) * step
			var h := s.height_m(pos)
			var m := s.mountain_mask(pos)
			if h > s.water_level:
				land += 1
				if m > 0.5:
					mountain += 1
				elif s.hill_area(pos) > 0.5:
					hilly += 1
				img.set_pixel(x, y, Color(m, m, m).lerp(Color(0.2, 0.5, 0.2), 0.25 * (1.0 - m)))
			else:
				img.set_pixel(x, y, Color(0.1, 0.2, 0.45))
			if h > max_h:
				max_h = h
				max_pos = pos
	print("Горы: наибольшая высота %.0f м в (%.0f, %.0f); суша %.1f%% мира на карте, под горами (маска > 0.5) %.1f%% суши, под холмами (вне гор) %.1f%% суши; сетка %.0f м"
			% [max_h, max_pos.x, max_pos.y, 100.0 * land / (SIZE * SIZE), 100.0 * mountain / maxi(land, 1),
			100.0 * hilly / maxi(land, 1), step])
	var path := out_dir + "/world_mountain_mask.png"
	return img.save_png(path) == OK
