extends SceneTree
## Тест карты мира (M, этап 12 шаг 1): python3 scripts/tools/run_headless.py res://scripts/tools/test_world_map.gd
## Картинка и реки, масштаб к курсору, выключение управления, сдвиг и щелчок, перенос игрока, берег вместо глубокой воды.

const SCENE_PATH := "res://scenes/generated_world.tscn"
const TIMEOUT_MS := 120000
const MapView := preload("res://scripts/ui/world_map_view.gd")

var fails := 0
var gen: Node3D
var t0 := 0


func _init() -> void:
	var scene := (load(SCENE_PATH) as PackedScene).instantiate()
	gen = scene.get_node("ChunkContainer") as Node3D
	t0 = Time.get_ticks_msec()
	root.add_child.call_deferred(scene)
	_run()


func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - t0 > TIMEOUT_MS:
		print("SCRIPT ERROR: тайм-аут")
		quit(1)
		return true
	return false


func _check(ok: bool, msg: String) -> void:
	print((">> OK: " if ok else ">> ПРОВАЛ: ") + msg)
	if not ok:
		fails += 1


func _press(code: Key) -> void:
	var e := InputEventKey.new()
	e.keycode = code
	e.physical_keycode = code
	e.pressed = true
	root.push_input(e)


func _button(map: MapView, index: MouseButton, at: Vector2, down: bool) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = index
	e.position = at
	e.pressed = down
	map._on_mouse(e)


func _run() -> void:
	while not bool(gen.get("_gen_player_placed")):
		await process_frame
	var player := get_first_node_in_group("player") as Node3D
	var controller := player.get_node("PlayerController")
	var pivot := player.get_node("SpringArmPivot")
	var overlay := root.find_children("*", "DebugStatsOverlay", true, false)[0]
	_press(KEY_M)
	var map := overlay.get("_map_view") as MapView
	_check(map != null and map.visible, "M открывает карту")
	_check(not controller.can_process() and not pivot.can_process(), "управление и камера выключены")
	while map._texture == null:
		await process_frame
	var img := map._image
	var kinds := {}
	for i in range(0, img.n * img.n, 97):
		kinds["море" if img.is_sea(i) else ("озеро" if img.is_lake(i) else "земля")] = i
	_check(img.image.get_width() == 1000 and kinds.size() == 3, "картинка: море, озёра и земля (%.2f с)" % img.seconds)
	_check(img.river_count > 5000 and map._rivers.mesh == img.rivers, "отрезков рек %d" % img.river_count)

	var at := map._area.size * Vector2(0.55, 0.4)
	var p := map.to_world(at)
	_button(map, MOUSE_BUTTON_WHEEL_UP, at, true)
	_button(map, MOUSE_BUTTON_WHEEL_UP, at, true)
	_check(map._zoom > 1.5 and map.to_world(at).distance_to(p) < 1.0, "колесо приближает к курсору")
	for i in 40:
		_button(map, MOUSE_BUTTON_WHEEL_DOWN, at, true)
	_check(is_equal_approx(map._zoom, 1.0) and map._centre.distance_to(Vector2(32000, 32000)) < 1.0, "отдаление — мир целиком посередине")

	# Перетаскивание не переносит
	for i in 8:
		map.zoom_at(at, 1.25)
	var centre := map._centre
	var before := player.global_position
	_button(map, MOUSE_BUTTON_LEFT, at, true)
	var m := InputEventMouseMotion.new()
	m.position = at + Vector2(30, 0)
	m.relative = Vector2(30, 0)
	map._on_mouse(m)
	_button(map, MOUSE_BUTTON_LEFT, m.position, false)
	_check(map.visible and map._centre.x < centre.x and player.global_position.distance_to(before) < 5.0, "перетаскивание сдвигает карту")

	_press(KEY_TAB)
	_check(map._weather_on, "Tab включает погоду")
	_press(KEY_ESCAPE)
	_check(not map.visible and controller.can_process() and pivot.can_process(), "Esc закрывает, управление вернулось")

	# Море и озеро — на берег
	for name: String in ["море", "озеро"]:
		var found := Vector2.INF
		var wet := 0.0
		for i in range(0, img.n * img.n, 89):
			if (img.is_sea(i) if name == "море" else img.is_lake(i)):
				var c := Vector2(i % img.n + 0.5, floorf(float(i) / img.n) + 0.5) * img.step_m
				wet = map._depth(c)
				if wet > 2.0:
					found = map.dry_point(c)
					if found != Vector2.INF:
						break
		_check(found != Vector2.INF and map._depth(found) <= map.DRY_DEPTH_M, "%s глубиной %.1f м — перенос на берег" % [name, wet])

	# Щелчок по суше
	_press(KEY_M)
	map._zoom = 1.0
	map._clamp_centre()
	var land := gen.call("random_land_point", 15000.0, RandomNumberGenerator.new()) as Vector2
	var want := map.dry_point(map.to_world(map.to_screen(land)))
	_button(map, MOUSE_BUTTON_LEFT, map.to_screen(land), true)
	_button(map, MOUSE_BUTTON_LEFT, map.to_screen(land), false)
	var l := gen.to_local(player.global_position)
	_check(not map.visible and Vector2(l.x, l.z).distance_to(want) < 2.0, "щелчок переносит игрока и закрывает карту")
	# До посадки на землю мир держит игрока (hold_player); потом управление должно работать
	while bool(gen.get("_gen_player_placed")):
		await process_frame
	while not bool(gen.get("_gen_player_placed")) or not player.can_process():
		await process_frame
	_check(controller.can_process() and pivot.can_process(), "после посадки управление включено")
	print("ИТОГ: %s" % ("PASSED" if fails == 0 else "ПРОВАЛОВ %d" % fails))
	quit(0 if fails == 0 else 1)
