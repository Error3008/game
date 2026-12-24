class_name WorldSpawner
extends RefCounted
## Посадка игрока на землю и временный спавн врагов (заглушка до этапа 5).
## Работает только в основном потоке, после того как коллизия чанков появилась в сцене.

## Метка на StaticBody3D стволов: лучи спавна пропускают такие тела (см. _ground_point).
const TRUNK_BODY_META : StringName = &"is_trunk_body"
## Невидимый край у глубокой воды — свой слой (камера и лучи его не видят); игрок и враги в него упираются.
const LAYER_DEEP_EDGE : int = preload("res://scripts/world/deep_water_edge.gd").LAYER

## Радиус и высота центра сферы проверки "не в стволе" при спавне игрока/врага (м).
const SPAWN_CLEARANCE_RADIUS : float = 0.5
const SPAWN_CLEARANCE_HEIGHT : float = 1.2
## Поиск места для игрока спиралью вокруг стартовой точки: радиус и шаг (м).
const PLAYER_SPAWN_SEARCH_RADIUS : float = 80.0
const PLAYER_SPAWN_SEARCH_STEP : float = 4.0
## Высота, с которой луч ищет землю: выше самых высоких гор (~1,5 км).
const RAY_TOP_Y : float = 5000.0

const ENEMY_BUILDS : Array[String] = [
	"res://resources/stats/enemy_armored.tres",
	"res://resources/stats/enemy_agile.tres",
	"res://resources/stats/enemy_balanced.tres",
]
const ENEMY_PERSONALITIES : Array[String] = [
	"res://resources/ai/personality_duelist.tres",
	"res://resources/ai/personality_bully.tres",
	"res://resources/ai/personality_turtle.tres",
]

## Узел мира: враги добавляются его детьми, через него берутся дерево сцены и физика.
var world : Node3D
var enemy_scene : PackedScene
var enemy_count : int = 10
## Радиус вокруг игрока, в котором враги не спавнятся (м).
var enemy_min_distance : float = 15.0
## Максимальный угол склона (градусы) для точки спавна игрока/врага.
var max_slope : float = 30.0
## Минимальная высота над водой (м), ниже — не спавним.
var min_height : float = 1.0
## Заспавненные враги (их же считает панель F3).
var enemies : Array[Node] = []

var _held_player : Node = null  # заморожен до готовности земли


## Замораживает игрока до готовности земли: иначе он падает с y≈45 в пустоту, пока нет коллайдера.
func hold_player() -> void:
	_held_player = world.get_tree().get_first_node_in_group("player")
	if _held_player != null:
		_held_player.process_mode = Node.PROCESS_MODE_DISABLED


func release_player() -> void:
	if is_instance_valid(_held_player):
		_held_player.process_mode = Node.PROCESS_MODE_INHERIT
		if _held_player is CollisionObject3D:
			(_held_player as CollisionObject3D).collision_mask |= LAYER_DEEP_EDGE
	_held_player = null


## Ставит игрока на ближайшую подходящую точку к его стартовым (x, z) спиралью наружу и размораживает.
## Если подходящей точки нет — размораживает на месте (с предупреждением), чтобы игра не зависла.
func place_player_on_ground() -> void:
	var player := _held_player as Node3D
	if Engine.is_editor_hint() or player == null or not is_instance_valid(player):
		release_player()
		return
	var space := world.get_world_3d().direct_space_state
	var clearance_query := _make_clearance_query()
	var origin := player.global_position
	var found : Variant = null
	var radius := 0.0
	while found == null and radius <= PLAYER_SPAWN_SEARCH_RADIUS:
		var steps := 1 if radius == 0.0 else 12
		for i in steps:
			var angle := TAU * float(i) / float(steps)
			found = _ground_point(space, origin.x + cos(angle) * radius, origin.z + sin(angle) * radius, clearance_query)
			if found != null:
				break
		radius += PLAYER_SPAWN_SEARCH_STEP
	if found == null:
		push_warning("world_generation: не нашли землю для игрока в радиусе %.0f м, оставляем на месте." % PLAYER_SPAWN_SEARCH_RADIUS)
	else:
		player.global_position = (found as Vector3) + Vector3.UP * 0.2
		if player is CharacterBody3D:
			(player as CharacterBody3D).velocity = Vector3.ZERO
	release_player()


## Временная заглушка: случайные точки в прямоугольнике area_min..area_max (локальные координаты мира),
## кроме зоны вокруг игрока.
func spawn_enemies(area_min: Vector2, area_max: Vector2) -> void:
	if Engine.is_editor_hint() or enemy_scene == null:
		return
	var player := world.get_tree().get_first_node_in_group("player") as Node3D
	if player == null:
		return
	free_enemies()

	var space := world.get_world_3d().direct_space_state
	var center := player.global_position
	var clearance_query := _make_clearance_query()

	var spawned := 0
	for attempt in enemy_count * 30:
		if spawned >= enemy_count:
			break
		var local_xz := Vector2(randf_range(area_min.x, area_max.x), randf_range(area_min.y, area_max.y))
		var world_xz := world.to_global(Vector3(local_xz.x, 0.0, local_xz.y))
		if Vector2(world_xz.x - center.x, world_xz.z - center.z).length() < enemy_min_distance:
			continue # слишком близко к игроку
		var pos : Variant = _ground_point(space, world_xz.x, world_xz.z, clearance_query)
		if pos == null:
			continue

		var enemy := enemy_scene.instantiate() as Node3D
		enemy.set("stats", load(ENEMY_BUILDS.pick_random()))
		enemy.set("personality", load(ENEMY_PERSONALITIES.pick_random()))
		world.add_child(enemy)
		if enemy is CollisionObject3D:
			(enemy as CollisionObject3D).collision_mask |= LAYER_DEEP_EDGE
		enemy.global_position = (pos as Vector3) + Vector3.UP * 0.2
		# Тело НЕ вращаем: cmd_face_point считает угол как мировой для $pawn.
		var pawn := enemy.get_node_or_null("pawn") as Node3D
		if pawn != null:
			pawn.rotation.y = randf() * TAU
		enemies.append(enemy)
		spawned += 1
	if spawned < enemy_count:
		push_warning("world_generation: заспавнено %d из %d врагов (мало подходящих точек)." % [spawned, enemy_count])


func free_enemies() -> void:
	for e in enemies:
		if is_instance_valid(e):
			e.queue_free()
	enemies.clear()


## Сфера-проверка "не в стволе" (см. _ground_point).
func _make_clearance_query() -> PhysicsShapeQueryParameters3D:
	var clearance := SphereShape3D.new()
	clearance.radius = SPAWN_CLEARANCE_RADIUS
	var query := PhysicsShapeQueryParameters3D.new()
	query.shape = clearance
	query.collision_mask = 1
	return query


## Подходящая точка на земле для спавна в мировых (x, z) или null.
## Луч вниз по коллизии рельефа (слой 1), затем фильтры: вода/пляж, крутой склон,
## и сфера над землёй — на слое 1 с ней может пересечься только ствол (или будущее препятствие).
func _ground_point(space: PhysicsDirectSpaceState3D, x: float, z: float,
		clearance_query: PhysicsShapeQueryParameters3D) -> Variant:
	var query := PhysicsRayQueryParameters3D.create(Vector3(x, RAY_TOP_Y, z), Vector3(x, -100.0, z), 1)
	var hit := space.intersect_ray(query)
	# Луч сверху может попасть в верхнюю крышку цилиндра ствола (у деревьев конечная высота) —
	# тогда пропускаем это тело и ищем дальше вниз настоящую землю.
	var excluded : Array[RID] = []
	while not hit.is_empty() and (hit["collider"] as Object).has_meta(TRUNK_BODY_META) and excluded.size() < 8:
		excluded.append(hit["rid"])
		query.exclude = excluded
		hit = space.intersect_ray(query)
	if hit.is_empty():
		return null # за пределами сгенерированной области
	var pos : Vector3 = hit["position"]
	if pos.y < min_height or (hit["normal"] as Vector3).y < cos(deg_to_rad(max_slope)):
		return null # вода/пляж или крутой склон
	if world.has_method(&"water_level_at") and not is_nan(float(world.call(&"water_level_at", pos))):
		return null # озеро или река
	clearance_query.transform = Transform3D(Basis.IDENTITY, pos + Vector3.UP * SPAWN_CLEARANCE_HEIGHT)
	if not space.intersect_shape(clearance_query, 1).is_empty():
		return null # внутри ствола или вплотную к нему
	return pos
