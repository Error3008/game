@tool
#Этот скрипт закладывает основу. 
#При настройке не забудь использовать следующую архитектуру: 
#Для каждой местности должен быть шум спавна, 
#Для самой местности шум генерации, 
#А также кривые для каждого типа шума, чтобы можно было точно настроить параметры генерации.
extends Node3D

@export_group("Triggers")
## Карта по настройкам «Map 2D Debug» → res://saves/map.png (строится в фоне, ход работы — в консоль).
@export var get_map_image : bool = false:
	set(value):
		if value:
			_apply_config()
			_start_map_job(_render_map_image)
			
@export var generate : bool = false:
	set(value):
		if value:
			generate_chunks()

@export var clear_chunks : bool = false:
	set(value):
		if value:
			clear_generated_chunks()

## Три карты (мир / регион / окрестность точки старта) в режимах «биомы» и «по высоте» → res://saves/maps/.
@export var get_world_maps : bool = false:
	set(value):
		if value:
			_apply_config()
			_start_map_job(_render_world_maps.bind("res://saves/maps"))

@export_group("Map 2D Debug")
@export var debug_map_mode : WorldDebugMap.Mode = WorldDebugMap.Mode.BIOMES_SHADED
@export var draw_chunk_bounds : bool = true
@export var image_size : int = 1024
@export var offset_x : int = 0
@export var offset_y : int = 0
@export var zoom : float = 128.0
## Карты мира в трёх масштабах (кнопка get_world_maps): размер картинки, охват региона и окрестности
## (весь мир — по размеру мира из config).
@export var maps_image_size : int = 1024
@export_range(100.0, 100000.0, 1.0, "exp", "suffix:m") var region_map_size : float = 10000.0
@export_range(100.0, 100000.0, 1.0, "exp", "suffix:m") var local_map_size : float = 1000.0

@export_group("3D World Settings")
## Общие настройки мира (сид мира, размер чанка и клетки, масштаб высот, уровень воды).
## Пусто — значения по умолчанию WorldConfig (сегодняшний мир).
@export var config : WorldConfig
@export var generate_radius : int = 1
@export var micro_noise: FastNoiseLite
## Размер пятна каждого шума в метрах (частота = 1 / размер; частота в самом шуме не используется).
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var micro_noise_size : float = 66.66667

@export_group("Материк")
## Шум материка (пусто — гладкий симплекс, 5 октав). Сид и частота задаются кодом.
@export var continent_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var continent_noise_size : float = 20000.0
## Шум искажения координат — рваный берег (пусто — гладкий симплекс, 3 октавы).
@export var continent_warp_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var continent_warp_noise_size : float = 3000.0
## Сила искажения берега, м.
@export_range(0.0, 20000.0, 1.0, "suffix:m") var continent_warp_m : float = 1500.0
## Сколько суши: больше — материк крупнее.
@export_range(-1.0, 1.0, 0.01) var continent_land_bias : float = 0.25
## Насколько суша тянется к центру мира.
@export_range(0.0, 3.0, 0.01) var continent_dome : float = 0.8
## Ширина края мира, где суша гарантированно уходит в океан.
@export_range(0.0, 100000.0, 1.0, "suffix:m") var continent_edge_width_m : float = 8000.0
## Высота суши в глубине материка и глубина океана.
@export_range(0.0, 500.0, 0.1, "suffix:m") var continent_land_height_m : float = 50.0
@export_range(0.0, 1000.0, 0.1, "suffix:m") var continent_ocean_depth_m : float = 60.0

@export_group("Горы")
## Шум маски «где горы» (пусто — гладкий симплекс, 3 октавы).
@export var mountain_mask_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var mountain_mask_noise_size : float = 12000.0
## Порог маски (больше — гор меньше) и ширина мягкого края (предгорья).
@export_range(-1.0, 1.0, 0.01) var mountain_mask_threshold : float = 0.1
@export_range(0.0, 1.0, 0.01) var mountain_mask_margin : float = 0.15
## Глубина суши, где горы начинают расти и где выходят в полную силу.
@export_range(-1.0, 2.0, 0.01) var mountain_inland_from : float = 0.05
@export_range(-1.0, 2.0, 0.01) var mountain_inland_to : float = 0.3
## Гребневый шум хребтов (пусто — гребневый симплекс, 3 октавы).
@export var mountain_ridge_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var mountain_ridge_noise_size : float = 12000.0
## Шум изгиба хребтов (пусто — гладкий симплекс, 2 октавы) и его сила.
@export var mountain_warp_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var mountain_warp_noise_size : float = 2500.0
@export_range(0.0, 20000.0, 1.0, "suffix:m") var mountain_warp_m : float = 700.0
## Подъём всей горной области и высота хребтов над ним.
@export_range(0.0, 3000.0, 1.0, "suffix:m") var mountain_base_m : float = 150.0
@export_range(0.0, 5000.0, 1.0, "suffix:m") var mountain_ridge_height_m : float = 1210.0
## Острота вершин: больше — вершины острее, долины шире.
@export_range(0.5, 6.0, 0.01) var mountain_sharpness : float = 3.0
## Временный цвет гор: камень выше высоты или круче угла, снег выше высоты.
@export_range(0.0, 5000.0, 1.0, "suffix:m") var rock_height_m : float = 400.0
@export_range(0.0, 90.0, 0.1, "suffix:°") var rock_slope_deg : float = 35.0
@export_range(0.0, 5000.0, 1.0, "suffix:m") var snow_height_m : float = 1100.0
## Где доля камня и снега в цвете больше этого — деревьев и травы нет.
@export_range(0.0, 1.0, 0.01) var bare_cover_limit : float = 0.5
## Отладка: начинать на ближайшей высокой вершине (ищется в 8 км от обычного старта).
@export var start_on_peak : bool = false

@export_group("Холмы")
## Шум холмистых областей (пусто — гладкий симплекс, 3 октавы): где холмы, а где равнина.
@export var hill_area_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var hill_area_noise_size : float = 8000.0
## Порог (больше — холмов меньше) и ширина мягкого края между равниной и холмами.
@export_range(-1.0, 1.0, 0.01) var hill_area_threshold : float = 0.05
@export_range(0.0, 1.0, 0.01) var hill_area_margin : float = 0.25
## Шум холмов (пусто — гладкий симплекс, 3 октавы).
@export var hill_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var hill_noise_size : float = 1200.0
## Высота холмов в холмистых областях и волн на равнинах.
@export_range(0.0, 1000.0, 0.1, "suffix:m") var hill_height_m : float = 80.0
@export_range(0.0, 1000.0, 0.1, "suffix:m") var hill_plains_height_m : float = 5.0
## Шум отрогов на горах (пусто — гребневый симплекс, 3 октавы) и их высота (растёт с маской гор).
@export var spur_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var spur_noise_size : float = 2000.0
@export_range(0.0, 2000.0, 1.0, "suffix:m") var spur_height_m : float = 200.0
## Мелкий рельеф по всей суше (пусто — гладкий симплекс, 3 октавы): размер и неровность ± м.
@export var detail_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var detail_noise_size : float = 150.0
@export_range(0.0, 100.0, 0.1, "suffix:m") var detail_height_m : float = 1.5
## Затухание у берега: от какой глубины суши холмы начинают расти и где выходят в полную силу.
@export_range(-1.0, 2.0, 0.01) var hill_coast_from : float = 0.0
@export_range(-1.0, 2.0, 0.01) var hill_coast_to : float = 0.15

@export_group("Forest (Vegetation Cover)")
# Шум спавна лесного покрова поверх рельефа
@export var forest_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var forest_noise_size : float = 100000.0
@export var forest_curve : Curve
@export var forest_threshold : float = 0.5
@export var forest_blend_margin : float = 0.08

@export_group("Objects Generation (Jittered Grid)")
# Список типов объектов для спавна (деревья, валуны, кусты, грибы и т.д.).
# Нажми «+» в инспекторе чтобы добавить новый SpawnableItem.
@export var spawnable_items : Array[SpawnableItem]

@export_group("Enemies (временный простой спавн)")
## Рыцари, случайно разбросанные по всем сгенерированным чанкам (кроме зоны вокруг игрока). Заглушка до этапа 5.
@export var spawn_enemies : bool = true
@export var enemy_scene : PackedScene = preload("res://scenes/enemy.tscn")
@export var enemy_count : int = 10
## Радиус вокруг игрока, в котором враги не спавнятся (защита от ранних нападений).
@export var enemy_min_distance : float = 15.0
## Ставить ли игрока на землю после генерации (до этого он заморожен, чтобы не падать в пустоту).
@export var place_player_on_ground : bool = true
## Максимальный угол склона (градусы) для точки спавна игрока/врага.
@export var spawn_max_slope : float = 30.0
## Минимальная высота над водой (в метрах), ниже — не спавним.
@export var spawn_min_height : float = 1.0


@export_group("Grass Generation (GPU Carpet)")
## Включить процедурную генерацию травяного ковра на GPU
@export var enable_grass : bool = true
## 3D-меш травинки (по умолчанию загружается res://meshes/grass.res)
@export var grass_mesh : Mesh
## Шейдерный материал травы (по умолчанию загружается res://materials/grass_material.tres)
@export var grass_material : ShaderMaterial
## Расстояние между травинками в сетке (в метрах). 0.5м = ~1024 травинки на чанк 16x16м.
@export var grass_density_step : float = 0.5
## Максимальный уклон склона в градусах, на котором растёт трава
@export var grass_max_slope : float = 38.0
## Шаг детализации текстуры рельефа чанка (в метрах на пиксель). По умолчанию 0.25м (64x64 пикселей для 16м чанка).
@export var grass_texture_step : float = 0.25
## Дистанция LOD, за которой трава не рендерится (в метрах). 0 = без ограничений.
@export var grass_lod_distance : float = 60.0
## Сколько чанков травы загружать на GPU за один кадр. 1 = плавнее, 2-3 = быстрее.
@export var grass_uploads_per_frame : int = 1
## Сколько чанков геометрии добавлять в сцену за один кадр.
## 1 = максимально плавно, 2-3 = быстрее появление мира.
@export var spawn_chunks_per_frame : int = 2

var current_coords: Array

var task_id: int = -1
var cancel_generation: bool = false
## Расстановка объектов; собирается в prepare_generation() до старта потоков, потоки только читают.
var object_scatter : ObjectScatter = null
## Рельеф чанка (сетка, меш, коллизия) и трава; собираются в prepare_generation(), потоки только читают.
var chunk_builder : ChunkBuilder = null
var grass_builder : GrassBuilder = null

# Очередь отложенной загрузки травы: каждый элемент — словарь с данными одного чанка.
# Обрабатывается по grass_uploads_per_frame элементов за кадр в _process(),
# чтобы связывание нод и создание текстур происходило плавно.
var _grass_upload_queue : Array[Dictionary] = []

# Очередь отложенного добавления чанков геометрии в сцену.
# Заполняется из фоновых потоков через _enqueue_chunk (call_deferred).
# Обрабатывается по spawn_chunks_per_frame штук за кадр в _process().
var _chunk_spawn_queue : Array[Dictionary] = []

# task_id генерации, которую нужно дождаться перед очисткой (неблокирующий polling).
# -1 = нет ожидающей задачи.
## Замер генерации (этап 0 roadmap мира): сводка в консоль, когда игрок поставлен на землю.
@export var print_gen_stats : bool = true
var gen_stats := WorldGenStats.new()
var _gen_measuring : bool = false   # идёт генерация — копим кадры в gen_stats
var _gen_threads_marked : bool = false
# false без окна (headless): MultiMesh деревьев и травы не строим. Задаётся в generate_chunks (основной поток).
var _render_enabled : bool = true
# Рабочие копии полей WorldConfig (заполняет _apply_config); читаются потоками.
var chunk_size : int = 16
var cell_size : float = 1.0
var water_level : float = 0.0  # м
var objects_seed : int = 1337  # сид объектов и травы
var _cfg : WorldConfig = null
## Выборка рельефа (высота, веса, цвет); собирается из полей инспектора в _build_sampler().
var _sampler : TerrainSampler = null
var _gen_player_placed : bool = false
# Общие CylinderShape3D для стволов: ключ = Vector2i(радиус в 0.1 м, высота в 0.5 м). Только основной поток.
var _trunk_shape_cache : Dictionary = {}
var _enemies_pending : bool = false
## Посадка игрока и временный спавн врагов; создаётся в _ready, настройки копирует _configure_spawner().
var spawner : WorldSpawner = null

var _pending_clear_task_id : int = -1
var _waiting_to_clear : bool = false
## Поток кнопок карт (get_map_image, get_world_maps): карты строятся в фоне, редактор не замирает.
var _map_thread : Thread = null
## Точка старта (считается в _apply_config).
var _start : Vector2 = Vector2.ZERO

func _ready() -> void:
	_configure_spawner()
	if not Engine.is_editor_hint():
		var overlay := DebugStatsOverlay.new()
		overlay.world = self
		get_parent().add_child.call_deferred(overlay)
		if place_player_on_ground:
			spawner.hold_player()
		generate_chunks()

## Узел мира уходит из дерева (выход из игры, смена сцены): дожидаемся рабочих потоков,
## иначе они обращаются к уже удалённому узлу и игра падает. Незапущенные чанки сразу выходят
## по cancel_generation, так что ждём только те, что уже считаются (десятки мс).
func _exit_tree() -> void:
	cancel_generation = true
	if _map_thread != null:
		_map_thread.wait_to_finish()
		_map_thread = null
	for id: int in [task_id, _pending_clear_task_id]:
		if id != -1:
			WorkerThreadPool.wait_for_group_task_completion(id)
	task_id = -1
	_pending_clear_task_id = -1
	_waiting_to_clear = false

func _process(_delta: float) -> void:
	# --- Неблокирующее ожидание завершения старой генерации перед очисткой ---
	# Вместо wait_for_group_task_completion (полный фриз) проверяем готовность
	# каждый кадр. Как только старые потоки финишировали — чистим сцену и стартуем заново.
	if _waiting_to_clear and _pending_clear_task_id != -1:
		if WorkerThreadPool.is_group_task_completed(_pending_clear_task_id):
			_pending_clear_task_id = -1
			_waiting_to_clear = false
			_do_clear_chunks()
			_do_start_generation()
		return  # Пока ждём — ничего больше не трогаем

	if _gen_measuring:
		gen_stats.add_frame(_delta)
	_update_gen_measure()

	# --- Отложенная загрузка травы на GPU (по N чанков за кадр) ---
	# ImageTexture.create_from_image() вызывается здесь,
	# а не в spawn_chunk(), чтобы не блокировать фрейм разом для всех чанков.
	var uploads_done := 0
	while not _grass_upload_queue.is_empty() and uploads_done < grass_uploads_per_frame:
		var entry : Dictionary = _grass_upload_queue.pop_front()
		var t_up := Time.get_ticks_usec()
		_upload_grass_chunk(entry)
		gen_stats.add_time("загрузка травы", Time.get_ticks_usec() - t_up)
		uploads_done += 1

	# --- Отложенный спавн чанков геометрии (по N за кадр) ---
	# MeshInstance3D и MultiMeshInstance3D добавляются в сцену порционно,
	# чтобы не создавать пик нагрузки когда весь батч потоков завершается разом.
	var spawns_done := 0
	while not _chunk_spawn_queue.is_empty() and spawns_done < spawn_chunks_per_frame:
		var entry : Dictionary = _chunk_spawn_queue.pop_front()
		var t_sp := Time.get_ticks_usec()
		spawn_chunk(entry["pos"], entry["mesh"], entry["objects"], entry["terrain"], entry.get("col_shape", null))
		gen_stats.add_time("spawn_chunk", Time.get_ticks_usec() - t_sp)
		spawns_done += 1

	# --- Простой спавн врагов: когда все чанки появились (коллайдеры уже есть) ---
	if _enemies_pending and task_id != -1 and _chunk_spawn_queue.is_empty() \
			and WorkerThreadPool.is_group_task_completed(task_id):
		_enemies_pending = false
		# Ждём физический шаг: только что добавленные коллайдеры чанков могут стать видны лучам не сразу.
		await get_tree().physics_frame
		if not is_inside_tree():
			return
		gen_stats.mark("все чанки в сцене")
		_configure_spawner()
		spawner.place_player_on_ground()
		_spawn_enemies_around_player()
		gen_stats.mark("игрок на земле, враги")
		_gen_player_placed = true

## Отметки замера и сводка: когда потоки закончили и когда догрузилась вся трава.
func _update_gen_measure() -> void:
	if not _gen_measuring:
		return
	if not _gen_threads_marked and task_id != -1 and WorkerThreadPool.is_group_task_completed(task_id):
		_gen_threads_marked = true
		gen_stats.mark("потоки закончили")
	if _gen_player_placed and _grass_upload_queue.is_empty():
		_gen_measuring = false
		gen_stats.mark("трава загружена (конец)")
		gen_stats.add_count("узлов в сцене", int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)))
		gen_stats.add_count("память, МБ", int(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0))
		gen_stats.add_count("видеопамять, МБ", int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0))
		if print_gen_stats:
			gen_stats.print_summary("%d чанков, радиус %d" % [current_coords.size(), generate_radius])

## Общий цилиндр для ствола: размеры округляются (радиус до 0.1 м, высота до 0.5 м), чтобы вместо
## сотен одинаковых ресурсов было несколько штук. Вызывать только из основного потока.
func _get_trunk_shape(radius: float, height: float) -> CylinderShape3D:
	var key := Vector2i(maxi(1, roundi(radius * 10.0)), maxi(1, roundi(height * 2.0)))
	var shape := _trunk_shape_cache.get(key) as CylinderShape3D
	if shape == null:
		shape = CylinderShape3D.new()
		shape.radius = key.x * 0.1
		shape.height = key.y * 0.5
		_trunk_shape_cache[key] = shape
	return shape

## Создаёт спавнер (если нет) и копирует в него настройки из инспектора.
func _configure_spawner() -> void:
	if spawner == null:
		spawner = WorldSpawner.new()
		spawner.world = self
	spawner.enemy_scene = enemy_scene
	spawner.enemy_count = enemy_count
	spawner.enemy_min_distance = enemy_min_distance
	spawner.max_slope = spawn_max_slope
	spawner.min_height = spawn_min_height

## Временная заглушка: враги случайно по всем сгенерированным чанкам (кроме зоны вокруг игрока).
func _spawn_enemies_around_player() -> void:
	if not spawn_enemies:
		return
	# Границы всех сгенерированных чанков в локальных координатах этого узла.
	var chunk_world_size := chunk_size * cell_size
	var min_c := Vector2(INF, INF)
	var max_c := Vector2(-INF, -INF)
	for c: Vector2 in current_coords:
		min_c = min_c.min(c)
		max_c = max_c.max(c)
	spawner.spawn_enemies(min_c * chunk_world_size, (max_c + Vector2.ONE) * chunk_world_size)

func _upload_grass_chunk(entry: Dictionary) -> void:
	var chunk_node : MeshInstance3D = entry["chunk_node"]
	# Нода могла быть удалена если был вызов clear во время ожидания
	if not is_instance_valid(chunk_node) or chunk_node.is_queued_for_deletion():
		return
	
	var terrain_img      : Image          = entry["terrain_img"]
	var min_h            : float          = entry["min_h"]
	var max_h            : float          = entry["max_h"]
	var chunk_world_size : float          = entry["chunk_world_size"]
	var grass_mm         : MultiMesh      = entry["grass_multimesh"]
	var base_mat         : ShaderMaterial = entry["base_mat"]
	var chunk_world_pos  : Vector2        = entry["chunk_world_pos"]
	
	var grass_mm_inst := MultiMeshInstance3D.new()
	# MultiMesh геометрия уже полностью собрана в фоновом потоке — присваиваем мгновенно!
	grass_mm_inst.multimesh = grass_mm
	
	# AABB: Y по фактическим высотам, X/Z с запасом на jitter и scale_rnd
	var margin_below := 1.0
	var margin_above := 2.0
	var margin_xz    := 2.0
	grass_mm_inst.custom_aabb = AABB(
		Vector3(-margin_xz, min_h - margin_below, -margin_xz),
		Vector3(
			chunk_world_size + margin_xz * 2.0,
			(max_h + margin_above) - (min_h - margin_below),
			chunk_world_size + margin_xz * 2.0
		)
	)
	
	# LOD отсечение
	if grass_lod_distance > 0.0:
		grass_mm_inst.visibility_range_end = grass_lod_distance
		grass_mm_inst.visibility_range_end_margin = 5.0
	
	if base_mat != null:
		var mat_inst := base_mat.duplicate() as ShaderMaterial
		var tex := ImageTexture.create_from_image(terrain_img)
		mat_inst.set_shader_parameter("terrain_data", tex)
		mat_inst.set_shader_parameter("chunk_size_world", chunk_world_size)
		mat_inst.set_shader_parameter("chunk_world_pos", chunk_world_pos)
		grass_mm_inst.material_override = mat_inst
	
	chunk_node.add_child(grass_mm_inst)

## Переносит настройки рельефа из инспектора в новый TerrainSampler.
## Копирует WorldConfig в рабочие поля генератора и пересобирает выборку рельефа.
func _apply_config() -> void:
	var cfg := config if config != null else WorldConfig.new()
	_cfg = cfg
	chunk_size = cfg.chunk_size
	cell_size = cfg.cell_size
	water_level = cfg.water_level
	objects_seed = cfg.objects_seed()
	_sampler = _build_sampler(cfg)
	_start = _sampler.find_start_point()
	if start_on_peak:
		_start = _sampler.find_peak_near(_start)

## Расстановка объектов с текущими настройками; звать после _apply_config().
func _build_scatter() -> ObjectScatter:
	var sc := ObjectScatter.new()
	sc.sampler = _sampler
	sc.chunk_size = chunk_size
	sc.cell_size = cell_size
	sc.water_level = water_level
	sc.objects_seed = objects_seed
	sc.render_enabled = _render_enabled
	sc.setup(spawnable_items, _cfg.world_seed)
	return sc

func _build_chunk_builder() -> ChunkBuilder:
	var cb := ChunkBuilder.new()
	cb.sampler = _sampler
	cb.chunk_size = chunk_size
	cb.cell_size = cell_size
	return cb

## Трава с текущими настройками; загрузка ресурсов — здесь, в основном потоке.
func _build_grass_builder() -> GrassBuilder:
	var gb := GrassBuilder.new()
	gb.chunk_size = chunk_size
	gb.cell_size = cell_size
	gb.water_level = water_level
	gb.density_step = grass_density_step
	gb.max_slope = grass_max_slope
	gb.bare_limit = _sampler.bare_cover_limit
	gb.texture_step = grass_texture_step
	gb.setup(grass_mesh, grass_material)
	return gb

func _build_sampler(cfg: WorldConfig) -> TerrainSampler:
	var s := TerrainSampler.new()
	s.micro_noise = micro_noise
	s.micro_noise_size = micro_noise_size
	s.forest_noise = forest_noise
	s.forest_noise_size = forest_noise_size
	s.forest_curve = forest_curve
	s.forest_threshold = forest_threshold
	s.forest_blend_margin = forest_blend_margin
	s.continent_noise = continent_noise
	s.continent_noise_size = continent_noise_size
	s.continent_warp_noise = continent_warp_noise
	s.continent_warp_noise_size = continent_warp_noise_size
	s.continent_warp_m = continent_warp_m
	s.continent_land_bias = continent_land_bias
	s.continent_dome = continent_dome
	s.continent_edge_width_m = continent_edge_width_m
	s.continent_land_height_m = continent_land_height_m
	s.continent_ocean_depth_m = continent_ocean_depth_m
	s.mountain_mask_noise = mountain_mask_noise
	s.mountain_mask_noise_size = mountain_mask_noise_size
	s.mountain_mask_threshold = mountain_mask_threshold
	s.mountain_mask_margin = mountain_mask_margin
	s.mountain_inland_from = mountain_inland_from
	s.mountain_inland_to = mountain_inland_to
	s.mountain_ridge_noise = mountain_ridge_noise
	s.mountain_ridge_noise_size = mountain_ridge_noise_size
	s.mountain_warp_noise = mountain_warp_noise
	s.mountain_warp_noise_size = mountain_warp_noise_size
	s.mountain_warp_m = mountain_warp_m
	s.mountain_base_m = mountain_base_m
	s.mountain_ridge_height_m = mountain_ridge_height_m
	s.mountain_sharpness = mountain_sharpness
	s.rock_height_m = rock_height_m
	s.rock_slope_deg = rock_slope_deg
	s.snow_height_m = snow_height_m
	s.bare_cover_limit = bare_cover_limit
	s.hill_area_noise = hill_area_noise
	s.hill_area_noise_size = hill_area_noise_size
	s.hill_area_threshold = hill_area_threshold
	s.hill_area_margin = hill_area_margin
	s.hill_noise = hill_noise
	s.hill_noise_size = hill_noise_size
	s.hill_height_m = hill_height_m
	s.hill_plains_height_m = hill_plains_height_m
	s.spur_noise = spur_noise
	s.spur_noise_size = spur_noise_size
	s.spur_height_m = spur_height_m
	s.detail_noise = detail_noise
	s.detail_noise_size = detail_noise_size
	s.detail_height_m = detail_height_m
	s.hill_coast_from = hill_coast_from
	s.hill_coast_to = hill_coast_to
	s.apply_world_config(cfg)
	return s

## Запускает построение карт в отдельном потоке; пока поток работает, новые нажатия пропускаются.
func _start_map_job(job: Callable) -> void:
	if _map_thread != null:
		print("Карта ещё строится — дождись конца (ход работы в консоли).")
		return
	print("Карта: строится в фоне, ход работы будет в консоли.")
	_map_thread = Thread.new()
	_map_thread.start(func() -> void:
		job.call()
		_finish_map_job.call_deferred())


func _finish_map_job() -> void:
	if _map_thread != null:
		_map_thread.wait_to_finish()
		_map_thread = null


## Точка старта (игра и карты): ищется сама (TerrainSampler.find_start_point). Звать после _apply_config().
func start_point() -> Vector2:
	return _start


## Охват карты мира [центр, размер]: весь мир с запасом.
func maps_world_view() -> Array:
	return [Vector2(_cfg.world_size, _cfg.world_size) * 0.5, _cfg.world_size * 1.25]


func get_map_image_f() -> void:
	_apply_config()
	_render_map_image()


## Карта по настройкам «Map 2D Debug»; выборка рельефа — уже собранная (_apply_config). Можно звать из потока.
func _render_map_image() -> void:
	var dm := WorldDebugMap.new()
	dm.sampler = _sampler
	dm.water_level = water_level
	dm.mode = debug_map_mode
	dm.image_size = image_size
	dm.offset = Vector2(offset_x, offset_y)
	dm.zoom = zoom
	dm.draw_zone = draw_chunk_bounds
	dm.zone_center = start_point()
	dm.zone_radius = generate_radius * chunk_size * cell_size
	dm.progress_label = "Карта"
	var map := dm.render()

	DirAccess.make_dir_recursive_absolute("res://saves")
	var err_map = map.save_png("res://saves/map.png")

	if err_map == OK:
		print("Map successfully saved to res://saves/map.png")
	else:
		print("Error saving map: ", err_map)

## Карты мира в трёх масштабах: весь мир, регион и окрестность вокруг точки старта; каждая — биомы и «по высоте».
## Файлы <масштаб>_<режим>.png в out_dir (saves/map.png не трогает). Возвращает пути сохранённых файлов.
func render_world_maps(out_dir: String) -> PackedStringArray:
	_apply_config()
	return _render_world_maps(out_dir)


## То же без пересборки выборки рельефа (её собирает _apply_config в основном потоке). Можно звать из потока.
func _render_world_maps(out_dir: String) -> PackedStringArray:
	var sampler := _sampler
	var start := start_point()
	var world_view := maps_world_view()
	DirAccess.make_dir_recursive_absolute(out_dir)
	# [имя, центр, охват м, шаг изолиний м]
	var views : Array = [
		["world", world_view[0], world_view[1], 50.0],
		["region", start, region_map_size, 20.0],
		["local", start, local_map_size, 5.0],
	]
	var saved := PackedStringArray()
	for v: Array in views:
		var center : Vector2 = v[1]
		var span : float = v[2]
		for m: WorldDebugMap.Mode in [WorldDebugMap.Mode.BIOMES_SHADED, WorldDebugMap.Mode.ELEVATION]:
			var t0 := Time.get_ticks_msec()
			var dm := WorldDebugMap.new()
			dm.sampler = sampler
			dm.water_level = water_level
			dm.mode = m
			dm.image_size = maps_image_size
			dm.zoom = span / maps_image_size
			dm.offset = center - Vector2(span, span) * 0.5
			dm.contour_step_m = v[3]
			dm.draw_grid = true
			dm.draw_zone = true
			dm.zone_center = start
			dm.zone_radius = generate_radius * chunk_size * cell_size
			dm.draw_start = true
			dm.start_point = start
			var path := "%s/%s_%s.png" % [out_dir, v[0], "biomes" if m == WorldDebugMap.Mode.BIOMES_SHADED else "elevation"]
			dm.progress_label = "Карта %s" % path.get_file()
			var err := dm.render().save_png(path)
			if err == OK:
				saved.append(path)
				print("Карта %s: %.1f м/пикс, %d мс" % [path, dm.zoom, Time.get_ticks_msec() - t0])
			else:
				push_error("Карта %s не сохранена: %s" % [path, error_string(err)])
	return saved

func get_chunk_coords_in_radius(center: Vector2, radius: int) -> Array[Vector2]:
	var chunks: Array[Vector2] = []
	var radius_squared = radius * radius

	for x in range(-radius, radius + 1):
		for y in range(-radius, radius + 1):
			if x * x + y * y <= radius_squared:
				chunks.append(center + Vector2(x, y))

	chunks.sort_custom(func(a, b): 
		return center.distance_squared_to(a) < center.distance_squared_to(b)
	)

	return chunks

func clear_generated_chunks():
	# Сигнализируем потокам остановиться
	cancel_generation = true
	# Сбрасываем очереди — данные от старой генерации больше не нужны
	_grass_upload_queue.clear()
	_chunk_spawn_queue.clear()
	
	if task_id != -1:
		if WorkerThreadPool.is_group_task_completed(task_id):
			# Потоки уже завершились — чистим немедленно
			task_id = -1
			_do_clear_chunks()
		else:
			# Потоки ещё работают — запоминаем id и ждём в _process без блокировки
			_pending_clear_task_id = task_id
			task_id = -1
			_waiting_to_clear = true
	else:
		_do_clear_chunks()

func _do_clear_chunks() -> void:
	if spawner != null:
		spawner.free_enemies()
	# Фактическое удаление чанков — вызывается только когда потоки точно завершены
	var removed := 0
	for child in get_children():
		if child is MeshInstance3D:
			child.free()
			removed += 1
	print("Cleared generated chunks: ", removed)

func generate_chunks():
	prepare_generation()
	# Сначала очищаем старые чанки (возможно асинхронно), потом стартуем
	if task_id != -1:
		# Старая генерация ещё идёт — откладываем, _process запустит после завершения
		cancel_generation = true
		_grass_upload_queue.clear()
		_pending_clear_task_id = task_id
		task_id = -1
		_waiting_to_clear = true
	else:
		_do_clear_chunks()
		_do_start_generation()

## Подготовка к генерации в основном потоке: список объектов, ресурсы травы, запекание кривых.
## Вызывается из generate_chunks(); тесты вызывают её сами, чтобы считать данные чанков без сцены.
func prepare_generation() -> void:
	_apply_config()
	_render_enabled = DisplayServer.get_name() != "headless"
	# Предварительное выпекание кэша всех Curve в основном потоке,
	# чтобы исключить гонку потоков (data race) при первом sample_baked()
	_sampler.bake_curves()
	object_scatter = _build_scatter()
	chunk_builder = _build_chunk_builder()
	grass_builder = _build_grass_builder()

func _do_start_generation() -> void:
	var start := start_point()
	var pos_of_chunk := get_chunk_coords(start)
	current_coords = get_chunk_coords_in_radius(pos_of_chunk, generate_radius)
	global_position = Vector3(-start.x, 0, -start.y)
	
	cancel_generation = false
	gen_stats.start()
	_gen_measuring = true
	_gen_threads_marked = false
	_gen_player_placed = false
	task_id = WorkerThreadPool.add_group_task(generate_single_chunk, current_coords.size())
	_enemies_pending = true

func generate_single_chunk(index : int):
	if cancel_generation:
		return

	var c : Vector2 = current_coords[index]
	var t_chunk := Time.get_ticks_usec()
	var t_phase := t_chunk

	# --- Кэш высот и цветов (grid_size × grid_size = (chunk_size+1)²) ---
	var grid_size := chunk_size + 1
	var grid := chunk_builder.grid(c)
	var heights : Array[float] = grid["heights"]
	var raw_h   : Array[float] = grid["raw_h"]
	t_phase = _stat_phase("высоты", t_phase)

	var built := chunk_builder.build_mesh(grid)
	var chunk_mesh : ArrayMesh = built["mesh"]
	var chunk_col_shape : ConcavePolygonShape3D = built["collision"]
	t_phase = _stat_phase("сетка+коллизия", t_phase)

	var grid_data := object_scatter.scatter(c)
	var chunk_objects : Array = grid_data["objects"]
	var grass_obstacles : Array = grid_data["grass_obstacles"]
	t_phase = _stat_phase("объекты", t_phase)
	for entry: Dictionary in chunk_objects:
		gen_stats.add_count("объектов (деревья и пр.)", (entry["transforms"] as Array).size())
		gen_stats.add_count("стволов с коллизией", (entry.get("trunks", []) as Array).size())

	var terrain_data : Dictionary = {}
	if enable_grass and _render_enabled:
		# Передаём уже построенные кэши — grass_builder.terrain_image
		# больше не вызывает шумы повторно для тех же точек.
		terrain_data = grass_builder.terrain_image(c, grass_obstacles, heights, raw_h, grid["bare"], grid_size)
		t_phase = _stat_phase("текстура травы", t_phase)
		var chunk_seed := WorldHash.cell_hash(int(c.x), int(c.y), objects_seed)
		terrain_data["multimesh"] = grass_builder.build_multimesh(chunk_seed)
		t_phase = _stat_phase("травинки", t_phase)
		gen_stats.add_count("травинок", (terrain_data["multimesh"] as MultiMesh).instance_count)
	gen_stats.add_time("чанк в потоке всего", Time.get_ticks_usec() - t_chunk)
	gen_stats.add_count("чанков", 1)

	# Передаём данные в главный поток через очередь — _process контролирует темп.
	call_deferred("_enqueue_chunk", c, chunk_mesh, chunk_objects, terrain_data, chunk_col_shape)

## Записать время фазы с момента since и вернуть «сейчас» (начало следующей фазы).
func _stat_phase(phase: String, since: int) -> int:
	var now := Time.get_ticks_usec()
	gen_stats.add_time(phase, now - since)
	return now

## Вызывается через call_deferred из фонового потока.
## Кладёт готовые данные чанка в очередь; _process добавит ноду в сцену в нужный кадр.
func _enqueue_chunk(pos_of_chunk: Vector2, mesh_data: ArrayMesh, chunk_objects: Array, terrain_data: Dictionary, col_shape: Shape3D = null) -> void:
	_chunk_spawn_queue.push_back({
		"pos":       pos_of_chunk,
		"mesh":      mesh_data,
		"objects":   chunk_objects,
		"terrain":   terrain_data,
		"col_shape": col_shape,
	})

func spawn_chunk(pos_of_chunk : Vector2, mesh_data: ArrayMesh, chunk_objects : Array = [], terrain_data : Dictionary = {}, col_shape: Shape3D = null) -> void:
	var chunk_node = MeshInstance3D.new()
	chunk_node.mesh = mesh_data
	
	var mat = StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	chunk_node.material_override = mat
	
	# Статическая физическая коллизия рельефа чанка (создана в фоне)
	if col_shape:
		var static_body := StaticBody3D.new()
		static_body.collision_layer = 1
		static_body.collision_mask = 0
		var collision_shape := CollisionShape3D.new()
		collision_shape.shape = col_shape
		static_body.add_child(collision_shape)
		chunk_node.add_child(static_body)
	
	# Коллизия стволов деревьев (отдельный StaticBody3D, слой 1). Высота цилиндра — по AABB меша
	# * масштаб (считается в потоке), над кроной стены нет.
	#
	# TODO (производительность, СНАЧАЛА ЗАМЕРИТЬ: число стволов на чанк и время этого блока в spawn_chunk):
	# [3] Не создавать ноды CollisionShape3D, а добавлять шейпы прямо в физический сервер:
	#     body = PhysicsServer3D.body_create(); body_set_mode(STATIC); body_set_space(get_world_3d().space);
	#     body_add_shape(body, shape.get_rid(), Transform3D(Basis.IDENTITY, pos)); слой/маску задать через
	#     body_set_collision_layer/mask. RID тела хранить на чанке и освобождать (PhysicsServer3D.free_rid)
	#     при выгрузке чанка/в _do_clear_chunks — иначе утечка. Убирает сотни узлов на чанк.
	# [4] Держать коллизию стволов только у чанков рядом с игроком и врагами (радиус 2-3 чанка):
	#     дальше блок не создавать/удалять, при приближении создавать порциями (как grass_uploads_per_frame).
	#     Данные "trunks"/"trunk_heights" уже лежат в chunk_objects — их надо сохранить на чанке для
	#     отложенного создания. Самый большой выигрыш на больших мирах; не забыть про врагов вдали от игрока.
	var trunk_body: StaticBody3D = null
	var t_trunks := Time.get_ticks_usec()
	for entry in chunk_objects:
		var trunk_list: Array = entry.get("trunks", [])
		var trunk_heights: PackedFloat32Array = entry.get("trunk_heights", PackedFloat32Array())
		for ti in trunk_list.size():
			var trunk: Vector4 = trunk_list[ti]
			if trunk_body == null:
				trunk_body = StaticBody3D.new()
				trunk_body.collision_layer = 1
				trunk_body.collision_mask = 0
				trunk_body.set_meta(WorldSpawner.TRUNK_BODY_META, true)
				chunk_node.add_child(trunk_body)
			var cyl := _get_trunk_shape(trunk.w, trunk_heights[ti])
			var shape_node := CollisionShape3D.new()
			shape_node.shape = cyl
			trunk_body.add_child(shape_node)
			shape_node.position = Vector3(trunk.x, trunk.y, trunk.z)
	gen_stats.add_time("стволы (коллизия)", Time.get_ticks_usec() - t_trunks)
	
	# =========================================================================
	# СПАВН ОБЪЕКТОВ ЧЕРЕЗ MULTIMESH
	# MultiMesh полностью собран в фоновом потоке generate_single_chunk.
	# Здесь только связываем ресурс с MultiMeshInstance3D без фризов в кадре.
	# =========================================================================
	for entry in chunk_objects:
		var mm : MultiMesh = entry.get("multimesh", null)
		if mm == null:
			continue
		var mm_inst := MultiMeshInstance3D.new()
		mm_inst.multimesh = mm
		chunk_node.add_child(mm_inst)
	
	# =========================================================================
	# СПАВН ТРАВЫ — ОТЛОЖЕННАЯ ЗАГРУЗКА ЧЕРЕЗ ОЧЕРЕДЬ
	# multimesh травы УЖЕ собран в фоне.
	# Очередь нужна лишь для того, чтобы ImageTexture.create_from_image()
	# распределялся по кадрам без единовременного лока GPU.
	# =========================================================================
	if enable_grass and not terrain_data.is_empty():
		var chunk_world_size := chunk_size * cell_size
		var base_mat : ShaderMaterial = grass_builder.material
		
		# Мировая позиция угла чанка (с учётом смещения генератора)
		var start := start_point()
		var abs_chunk_x := pos_of_chunk.x * chunk_world_size - start.x
		var abs_chunk_z := pos_of_chunk.y * chunk_world_size - start.y
		
		_grass_upload_queue.push_back({
			"chunk_node":       chunk_node,
			"terrain_img":      terrain_data["image"],
			"min_h":            terrain_data["min_height"],
			"max_h":            terrain_data["max_height"],
			"chunk_world_size": chunk_world_size,
			"grass_multimesh":  terrain_data["multimesh"],
			"base_mat":         base_mat,
			"chunk_world_pos":  Vector2(abs_chunk_x, abs_chunk_z),
		})
	
	add_child(chunk_node)
	
	chunk_node.position = Vector3(
		pos_of_chunk.x * chunk_size * cell_size,
		0,
		pos_of_chunk.y * chunk_size * cell_size
	)

func get_chunk_coords(world_pos: Vector2) -> Vector2i:
	var chunk_world_size := chunk_size * cell_size
	
	var chunk_x := floori(world_pos.x / chunk_world_size)
	var chunk_z := floori(world_pos.y / chunk_world_size)
	
	return Vector2i(chunk_x, chunk_z)
