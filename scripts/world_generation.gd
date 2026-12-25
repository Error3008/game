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

## Радиус земли для картинки, км: далёкое рисуется ниже, за горизонтом (shaders/earth.gdshaderinc).
## Бой, столкновения и координаты плоские. 0 — плоская земля.
@export_range(0.0, 10000.0, 1.0, "suffix:km") var earth_radius_km : float = 300.0:
	set(value):
		earth_radius_km = value
		if is_inside_tree():
			_apply_earth()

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
## Где доля голых биомов (камень, снег) больше этого — объектов нет (траву убирает плотность травы биома).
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

@export_group("Климат")
## Температура: крупный шум (пусто — гладкий симплекс, 3 октавы), размер пятна и падение с высотой (за км над водой).
@export var temperature_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var temperature_noise_size : float = 16000.0
@export_range(0.0, 5.0, 0.01) var temperature_lapse_per_km : float = 0.5
## Влажность: крупный шум (пусто — гладкий симплекс, 3 октавы) и размер пятна.
@export var humidity_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var humidity_noise_size : float = 20000.0
## Мелкие пятна влажности (прежний шум леса): поляны и рощи; их доля во влажности.
@export var forest_noise : FastNoiseLite
@export_range(1.0, 1000000.0, 0.0001, "exp", "suffix:m") var forest_noise_size : float = 100000.0
@export_range(0.0, 1.0, 0.01) var humidity_patch_mix : float = 0.5

@export_group("Биомы")
## Биомы: один водный и биомы суши (слои по приоритету — см. BiomeData). Новый биом — ресурс в этом списке.
@export var biomes : Array[BiomeData] = [
	preload("res://resources/world/biomes/ocean.tres"),
	preload("res://resources/world/biomes/plains.tres"),
	preload("res://resources/world/biomes/hills.tres"),
	preload("res://resources/world/biomes/forest.tres"),
	preload("res://resources/world/biomes/steppe.tres"),
	preload("res://resources/world/biomes/taiga.tres"),
	preload("res://resources/world/biomes/rock_cliff.tres"),
	preload("res://resources/world/biomes/rock_high.tres"),
	preload("res://resources/world/biomes/snow.tres"),
	preload("res://resources/world/biomes/sand.tres"),
	preload("res://resources/world/biomes/wet_meadow.tres"),
]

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
## Цвет издали (там, где травинки не рисуются): насколько трава закрывает землю (× плотность травы биома)
## и тон травы между корнем (0) и верхушкой (1).
@export_range(0.0, 1.0, 0.01) var far_grass_cover : float = 0.8
@export_range(0.0, 1.0, 0.01) var far_grass_tone : float = 0.6
## Сколько чанков травы загружать на GPU за один кадр. 1 = плавнее, 2-3 = быстрее.
@export var grass_uploads_per_frame : int = 1
## Сколько чанков геометрии добавлять в сцену за один кадр.
## 1 = максимально плавно, 2-3 = быстрее появление мира.
@export var spawn_chunks_per_frame : int = 2

## Загрузка чанков (потоки, очереди, порционный спавн); создаётся в _ready, настройки копирует _configure_streamer().
var streamer : ChunkStreamer = null
## Дальний вид до ~30 км (этапы 6.2 и 12): кольца рельефа и деревья-пластинки на видеокарте (far_ring.gd),
## без коллизии; только в игре и с окном.
const FarRing := preload("res://scripts/world/far_ring.gd")
@export var enable_far_terrain : bool = true
var far_ring : FarRing = null
## Средний пояс (этап 5.5): деревья и крупные валуны «виден издалека» за ближними чанками.
const MidObjects := preload("res://scripts/world/mid_objects.gd")
@export var enable_mid_objects : bool = true
## До какого расстояния рисуются дальние копии деревьев, м; дальше — полог в дальнем рельефе.
@export_range(200.0, 1000.0, 10.0, "suffix:m") var mid_objects_radius : float = 500.0
## То же только для деревьев тех пород, что дальше рисуются пластинками (этап 12, шаг 5.4); валуны — до
## mid_objects_radius. 380 экономит в лесу 0,2–0,3 мс, но с высоты видно лысое кольцо: пластинок меньше, чем
## деревьев, а вне лесных биомов их нет.
@export_range(200.0, 1000.0, 10.0, "suffix:m") var mid_trees_radius : float = 500.0
## Без деревьев-пластинок: полог леса в дальнем рельефе проявляется от mid_objects_radius минус это расстояние до
## mid_objects_radius, м. С пластинками — там, где они кончаются (far_ring.gd, trees_far_m, trees_fade_m).
@export_range(0.0, 500.0, 10.0, "suffix:m") var canopy_fade_m : float = 200.0
var mid_objects : MidObjects = null
## Вода мира (этап 7.0.11): сетка высот и проход воды одной фоновой задачей при загрузке (world_water.gd).
## Пока только расчёт, без вида; только в игре.
const WorldWater := preload("res://scripts/world/world_water.gd")
@export var enable_water : bool = true
var water : WorldWater = null
## Ближний круг ждёт воду (этап 7.2, решение владельца): чанки режутся руслами с первого раза, на глазах
## ничего не перестраивается. Точка круга — локальные координаты мира, м.
var _ring_waits_water : bool = false
var _ring_wait_point : Vector2 = Vector2.ZERO
## Гладь океана (этап 7.1): сетка на уровне воды за игроком, шейдер ocean.gdshader; только в игре и с окном.
const OceanSurface := preload("res://scripts/world/ocean_surface.gd")
@export var enable_ocean : bool = true
var ocean : OceanSurface = null
## Расстановка объектов; собирается в prepare_generation() до старта потоков, потоки только читают.
var object_scatter : ObjectScatter = null
## Рельеф чанка (сетка, меш, коллизия) и трава; собираются в prepare_generation(), потоки только читают.
var chunk_builder : ChunkBuilder = null
var grass_builder : GrassBuilder = null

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
## Ближний круг (этап 6.1в): игрок ставится на землю, как только в сцене все чанки этого радиуса
## вокруг центра, — не дожидаясь всего круга загрузки; враги — когда загружен весь круг.
## 5 чанков = 80 м — как спираль поиска земли у посадки игрока.
@export_range(1, 20) var player_ring_radius : int = 5
var _gen_player_placed : bool = false
var _player_pending : bool = false
var _enemies_pending : bool = false
var _enemies_placed : bool = false
## Номер загрузки: растёт в _start_ring, отложенная посадка или спавн прошлой загрузки (телепорт во время ожидания) не срабатывает.
var _ring_epoch : int = 0
## Посадка игрока и временный спавн врагов; создаётся в _ready, настройки копирует _configure_spawner().
var spawner : WorldSpawner = null

## Поток кнопок карт (get_map_image, get_world_maps): карты строятся в фоне, редактор не замирает.
var _map_thread : Thread = null
## Точка старта (считается в _apply_config).
var _start : Vector2 = Vector2.ZERO

## Изгиб земли: на сколько метров ниже точка на расстоянии 1 м, дальше — по квадрату; 0 — земля плоская.
func earth_curve() -> float:
	return 0.5 / (earth_radius_km * 1000.0) if earth_radius_km > 0.0 else 0.0

func _apply_earth() -> void:
	RenderingServer.global_shader_parameter_set(&"earth_curve", earth_curve())

func _ready() -> void:
	_apply_earth()
	_configure_spawner()
	_configure_streamer()
	if not Engine.is_editor_hint():
		add_to_group(WATER_GROUP)
		var overlay := DebugStatsOverlay.new()
		overlay.world = self
		get_parent().add_child.call_deferred(overlay)
		var free_cam := DebugFreeCamera.new()   # F2 — свободная камера, G — загрузка за ней
		free_cam.world = self
		get_parent().add_child.call_deferred(free_cam)
		if place_player_on_ground:
			spawner.hold_player()
		generate_chunks()

## Узел мира уходит из дерева (выход из игры, смена сцены): дожидаемся рабочих потоков,
## иначе они обращаются к уже удалённому узлу и игра падает. Незапущенные чанки сразу выходят
## по флагу отмены, так что ждём только те, что уже считаются (десятки мс).
func _exit_tree() -> void:
	RenderingServer.global_shader_parameter_set(&"earth_curve", 0.0)   # другие сцены — плоские
	if _map_thread != null:
		_map_thread.wait_to_finish()
		_map_thread = null
	if streamer != null:
		streamer.wait_all()
	_free_far_ring()
	if mid_objects != null:
		mid_objects.wait_all()
	_stop_water()

func _process(_delta: float) -> void:
	if streamer.poll_stop():
		return  # ждём старые потоки перед очисткой — ничего больше не трогаем

	if _gen_measuring:
		gen_stats.add_frame(_delta)
	_update_gen_measure()

	_follow_player()
	_share_tasks()
	streamer.process_queues()
	if far_ring != null:
		far_ring.process()
	if mid_objects != null:
		mid_objects.process()
	if water != null and water.poll():
		_on_water_ready()

	# --- Посадка игрока: когда в сцене ближний круг (коллайдеры уже есть) ---
	if _player_pending and streamer.ring_in_scene(player_ring_radius):
		_player_pending = false
		_place_player_deferred()
	# --- Простой спавн врагов: после посадки, когда появились все чанки (враги по всему кругу) ---
	if _enemies_pending and _gen_player_placed and streamer.chunks_in_scene():
		_enemies_pending = false
		_spawn_enemies_deferred()

## Сколько фоновых задач на ходу у чанков и среднего пояса вместе (этап 12, шаг 6.3): больше двух — оконная
## система поздно отдаёт кадр, рывки. Если круг отстаёт (ближайший незапрошенный чанк ближе края на
## BEHIND_CHUNKS) — на одну больше; если дошло до круга посадки — все, как при загрузке.
const MOVE_TASKS := 2
const BEHIND_CHUNKS := 2

func _share_tasks() -> void:
	streamer.task_limit = streamer.max_tasks
	if mid_objects != null:
		mid_objects.task_limit = mid_objects.max_tasks
	if not _gen_player_placed or streamer.filling() or (mid_objects != null and mid_objects.filling()):
		return
	var near := streamer.nearest_request()
	if near <= player_ring_radius:
		return
	var total := MOVE_TASKS + (1 if near < generate_radius - BEHIND_CHUNKS else 0)
	if mid_objects != null:
		mid_objects.task_limit = 1
		if mid_objects.busy():
			total -= maxi(1, mid_objects.tasks_running())
	streamer.task_limit = total

## Посадка через физический шаг: только что добавленные коллайдеры чанков могут стать видны лучам не сразу.
func _place_player_deferred() -> void:
	var epoch := _ring_epoch
	await get_tree().physics_frame
	if not is_inside_tree() or epoch != _ring_epoch:
		return
	gen_stats.mark("ближний круг в сцене")
	_configure_spawner()
	spawner.place_player_on_ground()
	gen_stats.mark("игрок на земле")
	_gen_player_placed = true

func _spawn_enemies_deferred() -> void:
	var epoch := _ring_epoch
	await get_tree().physics_frame
	if not is_inside_tree() or epoch != _ring_epoch:
		return
	gen_stats.mark("все чанки в сцене")
	_spawn_enemies_around_player()
	gen_stats.mark("враги")
	_enemies_placed = true

## Центр загрузки — чанк игрока (после того как игрок поставлен; до этого — стартовый круг).
## Враги-заглушка, под которыми чанк выгружен, замирают (иначе провалятся), и оживают, когда он снова загружен.
## Если задан stream_anchor (свободная камера F2, клавиша G) — центр загрузки он, а игрок заморожен,
## пока его чанк не загружен (иначе провалится, когда загрузка уйдёт за камерой).
func _follow_player() -> void:
	if Engine.is_editor_hint() or not _gen_player_placed:
		return
	var player := get_tree().get_first_node_in_group("player") as Node3D
	var center := stream_anchor if is_instance_valid(stream_anchor) else player
	if center != null:
		_rebase_origin(center)
		streamer.set_center(_chunk_under(center))
		var local := to_local(center.global_position)
		if far_ring != null:
			far_ring.set_center(Vector2(local.x, local.z), center.global_position)
			var cc := _chunk_under(center)
			if far_ring.near_mask_stale(cc, streamer.loaded_version):
				far_ring.set_near_chunks(streamer.loaded_chunks(), cc, chunk_size * cell_size, streamer.loaded_version)
				_near_water_bed(streamer.water_material())
		if mid_objects != null:
			mid_objects.set_center(Vector2(local.x, local.z))
		if ocean != null:
			ocean.set_center(Vector2(local.x, local.z))
			if far_ring != null and not ocean.has_heights():
				var hs := far_ring.near_heights()
				if not hs.is_empty():
					ocean.bind_heights(hs[0] as Texture2D, int(hs[1]), float(hs[2]))
	_update_lod(center)
	if player != null:
		_update_player_freeze(player)
	for e: Node in spawner.enemies:
		var enemy := e as Node3D
		if enemy == null or not is_instance_valid(enemy):
			continue
		var on_ground := streamer.is_loaded(_chunk_under(enemy))
		enemy.process_mode = Node.PROCESS_MODE_INHERIT if on_ground else Node.PROCESS_MODE_DISABLED

## Центр загрузки вместо игрока (отладка: свободная камера, DebugFreeCamera). null — грузим вокруг игрока.
var stream_anchor : Node3D = null
## Игрок заморожен этим миром из-за stream_anchor (а не посадкой/телепортом — те через spawner).
var _player_frozen_by_anchor : bool = false

## Пока загрузка привязана к якорю, игрок заморожен; после отвязки — оживает, когда его чанк загружен.
func _update_player_freeze(player: Node3D) -> void:
	if is_instance_valid(stream_anchor):
		if not _player_frozen_by_anchor:
			_player_frozen_by_anchor = true
			player.process_mode = Node.PROCESS_MODE_DISABLED
	elif _player_frozen_by_anchor and streamer.is_loaded(_chunk_under(player)):
		_player_frozen_by_anchor = false
		player.process_mode = Node.PROCESS_MODE_INHERIT

## Отладка (свободная камера F2): дальность — трава, пластинки и средние деревья, цвет рельефа, скрытие
## объектов по дальности — считается от центра загрузки (игрока), а не от камеры. Задаёт DebugFreeCamera.
## Если центр загрузки — сама камера, ничего не меняется. В обычной игре false — всё от камеры.
var lod_from_center : bool = false
## Высота точки дальности над ногами центра, м (≈ где камера в обычной игре).
const LOD_EYE_HEIGHT_M := 1.65
var _lod_active : bool = false
var _lod_point : Vector3 = Vector3.ZERO

## Точка, от которой считается дальность (трава на процессоре, chunk_streamer.gd): камера или центр загрузки.
func lod_point(camera_pos: Vector3) -> Vector3:
	return _lod_point if _lod_active else camera_pos

func _update_lod(center: Node3D) -> void:
	var on := lod_from_center and center != null and center != get_viewport().get_camera_3d()
	if on:
		_lod_point = center.global_position + Vector3(0.0, LOD_EYE_HEIGHT_M, 0.0)
		RenderingServer.global_shader_parameter_set(&"lod_center", _lod_point)
	if on != _lod_active:
		RenderingServer.global_shader_parameter_set(&"lod_override", on)
		_lod_active = on
		if not on:
			_restore_lod_ranges()
	if on:
		_update_lod_ranges()

## Скрытие по дальности от _lod_point вместо движка: дальность узла запоминается в мета и выключается,
## видимость ставится вручную (как у движка — по центру коробки узла). Новые узлы подхватываются сами.
func _update_lod_ranges() -> void:
	for n: Node in get_tree().get_nodes_in_group(ChunkStreamer.LOD_RANGED_GROUP):
		var g := n as GeometryInstance3D
		if g == null:
			continue
		if not g.has_meta(&"lod_range"):
			g.set_meta(&"lod_range", Vector2(g.visibility_range_begin, g.visibility_range_end))
			g.visibility_range_begin = 0.0
			g.visibility_range_end = 0.0
		var r : Vector2 = g.get_meta(&"lod_range")
		var d := _lod_point.distance_to((g.global_transform * g.get_aabb()).get_center())
		g.visible = d >= r.x and (r.y <= 0.0 or d < r.y)

## Вернуть движку скрытие по дальности (выход из отладки).
func _restore_lod_ranges() -> void:
	for n: Node in get_tree().get_nodes_in_group(ChunkStreamer.LOD_RANGED_GROUP):
		var g := n as GeometryInstance3D
		if g == null or not g.has_meta(&"lod_range"):
			continue
		var r : Vector2 = g.get_meta(&"lod_range")
		g.visibility_range_begin = r.x
		g.visibility_range_end = r.y
		g.remove_meta(&"lod_range")
		g.visible = true

## Перенос начала координат (3.4): когда игрок отходит от нуля сцены дальше этого, мир и игрок
## сдвигаются обратно к нулю — иначе точность float падает (на 28 км дрожит меч).
const REBASE_DISTANCE_M := 4000.0
## Сдвиг кратен этому шагу (круглые числа в позициях; сама генерация от сдвига не зависит).
const REBASE_STEP_M := 1024.0
## Группа узлов, которые держат точки в координатах сцены сами (след меча): им зовётся shift_origin(offset).
const ORIGIN_SHIFT_GROUP := &"origin_shift"
## Сколько раз переносили начало координат (для панели F3).
var rebase_count : int = 0

## Если игрок (или якорь загрузки) дальше REBASE_DISTANCE_M от нуля сцены — переносим всё на кратное REBASE_STEP_M.
## Двигаются: мир (чанки, коллизии, даль, враги — его дети), игрок (камера — его дочерний узел)
## и группа ORIGIN_SHIFT_GROUP. Генерация считается в локальных координатах мира — не меняется.
func _rebase_origin(center: Node3D) -> void:
	var p := center.global_position
	if Vector2(p.x, p.z).length() < REBASE_DISTANCE_M:
		return
	var offset := Vector3(-snappedf(p.x, REBASE_STEP_M), 0.0, -snappedf(p.z, REBASE_STEP_M))
	global_position += offset
	var player := get_tree().get_first_node_in_group("player") as Node3D
	if player != null:
		player.global_position += offset
	get_tree().call_group(ORIGIN_SHIFT_GROUP, "shift_origin", offset)
	streamer.update_scene_to_start()  # ветер и маска травы в шейдерах считают от старта
	rebase_count += 1
	print("Перенос начала координат №%d: сдвиг (%.0f, %.0f) м" % [rebase_count, offset.x, offset.z])

## Чанк под узлом (по его мировой позиции).
## Ближней глади — маска ближних чанков и опускание дальней земли (дно за краем чанков ниже настоящего).
func _near_water_bed(mat: ShaderMaterial) -> void:
	if mat == null or far_ring == null:
		return
	far_ring.apply_near_mask(mat)
	mat.set_shader_parameter("bed_sink_m", far_ring.sink_m)

func _chunk_under(node: Node3D) -> Vector2i:
	var local := to_local(node.global_position)
	return get_chunk_coords(Vector2(local.x, local.z))

## Отметки замера и сводка: когда потоки закончили и когда догрузилась вся трава.
func _update_gen_measure() -> void:
	if not _gen_measuring:
		return
	if not _gen_threads_marked and streamer.threads_done():
		_gen_threads_marked = true
		gen_stats.mark("потоки закончили")
	if _enemies_placed and streamer.grass_queue_size() == 0:
		_gen_measuring = false
		gen_stats.mark("трава загружена (конец)")
		gen_stats.add_count("узлов в сцене", int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)))
		gen_stats.add_count("память, МБ", int(Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0))
		gen_stats.add_count("видеопамять, МБ", int(Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0))
		if print_gen_stats:
			gen_stats.print_summary("%d чанков, радиус %d" % [streamer.coords.size(), generate_radius])

## Создаёт загрузчик чанков (если нет) и копирует в него сборщики и настройки из инспектора.
func _configure_streamer() -> void:
	if streamer == null:
		streamer = ChunkStreamer.new()
		streamer.world = self
	streamer.chunk_builder = chunk_builder
	streamer.object_scatter = object_scatter
	streamer.grass_builder = grass_builder
	streamer.gen_stats = gen_stats
	streamer.deep_edge.enabled = enable_water
	if _sampler != null:
		streamer.deep_edge.water_level = _sampler.water_level
	streamer.chunk_size = chunk_size
	streamer.cell_size = cell_size
	streamer.objects_seed = objects_seed
	streamer.enable_grass = enable_grass
	streamer.render_enabled = _render_enabled
	streamer.grass_lod_distance = grass_lod_distance
	streamer.grass_uploads_per_frame = grass_uploads_per_frame
	streamer.spawn_chunks_per_frame = spawn_chunks_per_frame
	streamer.start_point = _start
	streamer.radius = generate_radius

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
	for c: Vector2 in streamer.coords:
		min_c = min_c.min(c)
		max_c = max_c.max(c)
	spawner.spawn_enemies(min_c * chunk_world_size, (max_c + Vector2.ONE) * chunk_world_size)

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
	sc.setup(_cfg.world_seed)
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
	gb.texture_step = grass_texture_step
	gb.setup(grass_mesh, grass_material)
	return gb

func _build_sampler(cfg: WorldConfig) -> TerrainSampler:
	var s := TerrainSampler.new()
	s.micro_noise = micro_noise
	s.micro_noise_size = micro_noise_size
	s.forest_noise = forest_noise
	s.forest_noise_size = forest_noise_size
	s.temperature_noise = temperature_noise
	s.temperature_noise_size = temperature_noise_size
	s.temperature_lapse_per_km = temperature_lapse_per_km
	s.humidity_noise = humidity_noise
	s.humidity_noise_size = humidity_noise_size
	s.humidity_patch_mix = humidity_patch_mix
	s.set_biomes(biomes)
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
	s.bare_cover_limit = bare_cover_limit
	s.far_grass_cover = far_grass_cover
	s.far_grass_tone = far_grass_tone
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

func clear_generated_chunks():
	_configure_streamer()
	# Потоки останавливаются по флагу; чистим сразу или (если ещё считают) когда закончат, без фриза.
	streamer.stop(_do_clear_chunks)

func _do_clear_chunks() -> void:
	if spawner != null:
		spawner.free_enemies()
	# Фактическое удаление чанков — вызывается только когда потоки точно завершены
	print("Cleared generated chunks: ", streamer.free_chunks())
	if mid_objects != null:
		mid_objects.wait_all()
		mid_objects.free_tiles()

## Дальние кольца живут и после телепорта (узлы по глобальным номерам клеток), убираются только
## перед новой генерацией (другой сид) и при выходе.
func _free_far_ring() -> void:
	if far_ring != null:
		far_ring.free_all()
		far_ring = null
	if ocean != null:
		ocean.free_all()
		ocean = null

func generate_chunks():
	prepare_generation()
	_configure_streamer()
	# Сначала очищаем старые чанки (возможно, после остановки старых потоков), потом стартуем
	streamer.stop(func() -> void:
		_do_clear_chunks()
		_free_far_ring()
		_do_start_generation())

## Подготовка к генерации в основном потоке: список объектов, ресурсы травы, запекание кривых.
## Вызывается из generate_chunks(); тесты вызывают её сами, чтобы считать данные чанков без сцены.
func prepare_generation() -> void:
	_apply_config()
	_render_enabled = DisplayServer.get_name() != "headless"
	object_scatter = _build_scatter()
	chunk_builder = _build_chunk_builder()
	grass_builder = _build_grass_builder()

func _do_start_generation() -> void:
	var start := start_point()
	global_position = Vector3(-start.x, 0, -start.y)
	# Замер — с начала ожидания воды; круг стартует в _on_water_ready (без воды — сразу, ниже).
	gen_stats.start()
	_gen_measuring = true
	_ring_waits_water = true
	_ring_wait_point = start
	var far := enable_far_terrain and _render_enabled and not Engine.is_editor_hint() and far_ring == null
	if far:
		far_ring = FarRing.new()
		far_ring.world = self
		far_ring.sampler = _sampler
		far_ring.hole_radius = (generate_radius - 1.5) * chunk_size * cell_size
		var unload := streamer.unload_margin if streamer != null else 2
		if streamer != null:
			streamer.water_material_ready = _near_water_bed
		far_ring.water_sink_from_m = (generate_radius + unload + 1) * chunk_size * cell_size
	if streamer != null:
		streamer.far_swap_m = 0.0
	if enable_mid_objects and _render_enabled and not Engine.is_editor_hint():
		if mid_objects == null:
			mid_objects = MidObjects.new()
			mid_objects.world = self
			mid_objects.max_tasks = maxi(1, floori(OS.get_processor_count() * 0.5))
		mid_objects.scatter = object_scatter
		mid_objects.fade_in_start = (generate_radius - 1.5) * chunk_size * cell_size
		mid_objects.fade_in_end = mid_objects.fade_in_start + 20.0
		mid_objects.outer_m = mid_objects_radius
		mid_objects.tree_outer_m = mid_objects_radius
		mid_objects.card_items.clear()
		if far and far_ring.trees_enabled:
			mid_objects.tree_outer_m = minf(mid_trees_radius, mid_objects_radius)
			for it: SpawnableItem in FarRing.FarTrees.make_tree_set(_sampler.biomes).items:
				mid_objects.card_items[it] = true
		mid_objects.setup()
		if streamer != null:
			# Ближние копии «видных издалека» гаснут там же, где проявляются дальние, — без наложения.
			streamer.far_swap_m = mid_objects.fade_in_start
		if far:
			# Полог (подъём земли на высоту крон) — там, где кончаются отдельные деревья: ближе он давал высокие
			# борта у воды. Без пластинок — сразу за дальними копиями.
			var trees_end := far_ring.trees_far_m if far_ring.trees_enabled else mid_objects_radius
			var fade_m := far_ring.trees_fade_m if far_ring.trees_enabled else canopy_fade_m
			far_ring.canopy_fade_start = maxf(0.0, trees_end - fade_m)
			far_ring.canopy_fade_end = trees_end
			far_ring.trees_near_m = minf(380.0, mid_objects.tree_outer_m)   # пластинки вырастают, где гаснут копии
	if enable_ocean and _render_enabled and not Engine.is_editor_hint() and ocean == null:
		ocean = OceanSurface.new()
		ocean.world = self
		ocean.water_level = water_level
		if far:
			ocean.far_m = FarRing.reach_m()
		ocean.setup()
	if far:
		far_ring.setup()   # атлас пород снимается, пока игрок ждёт ближний круг
	_stop_water()   # новая генерация — вода считается заново
	_start_water()
	if water == null:
		_ring_waits_water = false
		_start_ring(start, false)

## Вода — в начале генерации, ближний круг её ждёт (≈ 1 с); один раз на генерацию.
func _start_water() -> void:
	if water != null or not enable_water or Engine.is_editor_hint():
		return
	if streamer != null:
		streamer.deep_edge.set_mask(null, WorldWater.STEP_M)   # край глубины — по маске новой воды
	water = WorldWater.new()
	water.sampler = _sampler
	water.use_gpu = _render_enabled
	water.start()

func _stop_water() -> void:
	if water != null:
		water.wait()
		water = null

func _on_water_ready() -> void:
	if _gen_measuring:
		gen_stats.mark("вода готова")
	var t := water.times
	print("Вода мира: сетка %d×%d по %.0f м, высоты (%s) %.2f с%s, проход (%s) %.2f с, всего %.2f с%s" % [
			water.n, water.n, WorldWater.STEP_M, water.heights_source, t.get("высоты", 0.0),
			", сборка шейдера %.2f с" % t["сборка шейдера"] if t.has("сборка шейдера") else "",
			water.pass_source, t.get("проход", 0.0), t.get("всего", 0.0),
			"" if water.gpu_error == "" else " (видеокарта: %s)" % water.gpu_error])
	if ocean != null:
		ocean.bind_sea_mask(water.sea_mask, WorldWater.STEP_M)
	if streamer != null and water.sea_mask != null:
		streamer.deep_edge.set_mask(water.sea_mask, WorldWater.STEP_M)
	if water.rivers != null:
		var r := water.rivers
		print("Реки мира: участков %d, узлов %d, подтянуто к дну %d, водопадов %d, порогов %d, подбор уровня %s; сеть %.2f с, разрезы %.2f + %.2f с, линии %.2f с, уровень %.2f с, цепочки %.2f с, всего %.2f с" % [
				r.edge_count(), r.nodes.size(), r.pulled, r.falls.size(), r.rapids.size(), str(r.fit_bad),
				r.times.get("сеть", 0.0), r.times.get("разрезы", 0.0), r.times.get("разрезы русла", 0.0),
				r.times.get("линии", 0.0), r.times.get("уровень", 0.0), r.times.get("цепочки", 0.0), t.get("реки", 0.0)])
	if water.carve != null:
		var rc := water.carve
		print("Прорез русел: кусков %d, продлено устьев %d, истоков %d, наибольший врез %.1f м, память %.2f МБ, сборка %.3f с" % [
				rc.count, rc.tails, rc.heads, rc.max_cut, rc.memory_bytes() / 1048576.0, t.get("прорез", 0.0)])
	if water.lakes != null:
		var lm := water.lakes
		var big := 0
		var sp := 0.0
		for i in lm.count:
			if lm.area_km2[i] >= 1.0:
				big += 1
			sp = maxf(sp, lm.spread[i])
		print("Озёра: %d (от 1 км²: %d; спущено реками: %d), опущено до берега %d (до %.2f м), до реки %d (до %.2f м), переливается %d, разброс уровня в озере до %.3f м, память %.2f МБ, сборка %.3f + %.2f с (расстояние до воды %.2f)" % [
				lm.count - lm.drained, big, lm.drained, lm.lowered - lm.sunk, lm.lower_max, lm.sunk, lm.sunk_max, lm.open_left, sp,
				lm.memory_bytes() / 1048576.0, lm.build_time, lm.ext_time, lm.near_time])
	if water.river_water != null:
		var rw := water.river_water
		print("Вода рек: кусков %d, концов на уровне озера/моря %d, с пеной %d (из них пятно под водопадом/порогами %d), память %.2f МБ, сборка %.3f с" % [
				rw.count, rw.at_floor, rw.foam_pieces, rw.foot_pieces, rw.memory_bytes() / 1048576.0, t.get("вода рек", 0.0)])
	# Прорез — до первого чанка (круг ждёт воду), поэтому чанки и объекты режутся с первого раза.
	if chunk_builder != null:
		chunk_builder.carve = water.carve
		var fw := chunk_builder.fresh_water
		fw.river_water = water.river_water
		fw.lakes = water.lakes
		fw.sea_mask = water.sea_mask
		fw.sea_step = WorldWater.STEP_M
		fw.sea_level = water_level
		var near := chunk_builder.water_near
		near.river_water = water.river_water
		near.lakes = water.lakes
		near.sea_level = water_level
	if object_scatter != null:
		object_scatter.set_carve(water.carve, water.river_water, water.lakes)
	if far_ring != null:
		far_ring.set_carve(water.carve, water.river_water, water.lakes)
		far_ring.set_sea(water.sea_mask, WorldWater.STEP_M, water_level)
		far_ring.set_fresh(water.fresh_sum, water.n, WorldWater.STEP_M)
	if streamer != null and _render_enabled:
		streamer.prepare_water_material()
	if _ring_waits_water:
		_ring_waits_water = false
		_start_ring(_ring_wait_point, false)

## Загрузка ближнего кольца с нуля вокруг точки point (локальные координаты мира, м): замер,
## затем посадка игрока и враги (в _process), после посадки — дальний рельеф (_follow_player).
## restart_measure = false — замер уже идёт (начат при ожидании воды).
func _start_ring(point: Vector2, restart_measure := true) -> void:
	if restart_measure:
		gen_stats.start()
	_gen_measuring = true
	_gen_threads_marked = false
	_gen_player_placed = false
	_enemies_placed = false
	_ring_epoch += 1
	_configure_streamer()
	streamer.start(get_chunk_coords(point))
	_player_pending = true
	_enemies_pending = true

## Отладочный телепорт (T/Y на панели замера): игрок переносится в точку point (локальные координаты мира, м),
## ближнее кольцо и даль строятся заново вокруг неё. Мир не сдвигается — игрок правда далеко
## от нуля сцены (проверка точности, этап 3.4).
func teleport_to(point: Vector2) -> void:
	if Engine.is_editor_hint() or _sampler == null:
		return
	var player := get_tree().get_first_node_in_group("player") as Node3D
	if player == null:
		return
	spawner.hold_player()
	var h := maxf(_sampler.height_m(point), water_level)
	player.global_position = to_global(Vector3(point.x, h + 2.0, point.y))
	if player is CharacterBody3D:
		(player as CharacterBody3D).velocity = Vector3.ZERO
	_rebase_origin(player)  # на новом месте числа снова малы
	print("Телепорт: (%.0f, %.0f), %.1f км от старта" % [point.x, point.y, point.distance_to(_start) / 1000.0])
	if _ring_waits_water:
		_ring_wait_point = point   # круг ещё ждёт воду — стартует сразу у новой точки
		return
	_configure_streamer()
	streamer.stop(func() -> void:
		_do_clear_chunks()
		_start_ring(point))

## Рельеф мира: высота, горы, температура в точке. До начала генерации — null.
func terrain_sampler() -> TerrainSampler:
	return _sampler

## Сторона мира, м.
func world_size_m() -> float:
	return _cfg.world_size if _cfg != null else 64000.0

## Земля в точке (м, локальные координаты мира) с прорезом русел: в реке и озере — дно.
func bed_m(point: Vector2) -> float:
	var h := _sampler.height_m(point)
	if water != null and water.ready and water.carve != null:
		h -= water.carve.cut_at(point.x, point.y, h).x
	return h

## Верх земли или воды в точке (м, локальные координаты мира): рельеф с руслами, реки, озёра, море.
## Для отладочной камеры (J). Вода ещё не посчитана — рельеф без русел.
func surface_m(point: Vector2) -> float:
	if _sampler == null:
		return water_level
	var h := bed_m(point)
	if water != null and water.ready and water.carve != null:
		var fw := chunk_builder.fresh_water
		if fw.enabled():
			var lv := fw.point_level(point, h)[0]
			if not is_nan(lv):
				h = maxf(h, lv)
	return maxf(h, water_level)

## Группа узла, у которого персонажи спрашивают уровень воды (scripts/combat/wading.gd).
const WATER_GROUP := &"water_surface"

## Уровень глади реки, озера или моря (м, мировые координаты сцены) в точке pos у ступней; NAN — воды нет
## или гладь ниже pos. Та же логика, что у рисуемой глади (fresh_water_mesh.gd point_level, маска моря).
func water_level_at(pos: Vector3) -> float:
	if water == null or not water.ready or chunk_builder == null:
		return NAN
	var l := to_local(pos)
	var p := Vector2(l.x, l.z)
	var fw := chunk_builder.fresh_water
	var lv := NAN
	if fw.enabled():
		lv = fw.point_level(p, l.y)[0]
		if lv <= l.y:
			lv = NAN
	if fw.sea_mask != null and water_level > l.y and (is_nan(lv) or lv < water_level) and fw._is_sea(p):
		lv = water_level
	return NAN if is_nan(lv) else to_global(Vector3(l.x, lv, l.z)).y

## Случайная точка на суше (выше уровня воды) не ближе min_dist_m от старта; до 50 попыток,
## иначе последняя проверенная. Локальные координаты мира, м.
func random_land_point(min_dist_m: float, rng: RandomNumberGenerator) -> Vector2:
	var size := _cfg.world_size if _cfg != null else 64000.0
	var p := _start
	for i in 50:
		p = Vector2(rng.randf_range(0.0, size), rng.randf_range(0.0, size))
		if p.distance_to(_start) >= min_dist_m and _sampler.height_m(p) > water_level + 2.0:
			return p
	return p

func get_chunk_coords(world_pos: Vector2) -> Vector2i:
	var chunk_world_size := chunk_size * cell_size
	
	var chunk_x := floori(world_pos.x / chunk_world_size)
	var chunk_z := floori(world_pos.y / chunk_world_size)
	
	return Vector2i(chunk_x, chunk_z)
