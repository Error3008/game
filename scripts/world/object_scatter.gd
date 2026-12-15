@tool
class_name ObjectScatter
extends RefCounted
## Расстановка объектов (деревья и пр.) по сетке со сдвигом по хэшу ячейки.
## Мир — чистая функция координат: результат чанка не зависит от соседей и порядка генерации.
## Готовится в основном потоке (setup), затем scatter(c) зовут из рабочих потоков — только чтение.

## Высота цилиндра, если у объекта нет меша (м). Обычно высота берётся по AABB меша * масштаб.
const TRUNK_COLLISION_HEIGHT_FALLBACK : float = 6.0
## Насколько цилиндр ствола уходит под землю (м), чтобы на склоне не было щели у основания.
const TRUNK_COLLISION_SINK : float = 1.0

var sampler : TerrainSampler
var chunk_size : int = 16
var cell_size : float = 1.0
var water_level : float = 0.0
var objects_seed : int = 1337
## Без окна MultiMesh не строятся (заглушка рисования не потокобезопасна).
var render_enabled : bool = true
## Типы объектов, по убыванию spacing_radius (крупные ставятся первыми).
var items : Array[SpawnableItem] = []

# Копии собственных шумов спавна объектов с сидом от сида мира (null — своего шума нет).
var _spawn_noises : Array[FastNoiseLite] = []
# Множители биомов для каждого типа (TerrainSampler.object_factors), по порядку items.
var _factors : Array[PackedFloat32Array] = []
var _placeholder_meshes : Dictionary = {}


## Подготовка в основном потоке: типы объектов из списков биомов sampler (без повторов),
## заглушки моделей, шумы и кривые. Звать после того, как у sampler заданы биомы.
func setup(world_seed: int) -> void:
	items = []
	for b in sampler.biomes:
		for it in (b as BiomeData).objects:
			if it != null and not items.has(it):
				items.append(it)
	# Крупные — первыми; при равном радиусе — по имени, чтобы порядок (и сиды типов) не зависел от случая.
	items.sort_custom(func(a: SpawnableItem, b: SpawnableItem) -> bool:
		if a.spacing_radius != b.spacing_radius:
			return a.spacing_radius > b.spacing_radius
		return a.name < b.name)

	_factors = []
	_spawn_noises = []
	for it in items:
		_factors.append(sampler.object_factors(it))
		# Заглушки — заранее, чтобы потоки только читали кэш
		if it.mesh == null:
			placeholder_mesh(it)
		# Кривые — запекаем здесь, чтобы первый sample_baked() в потоках не гонялся
		if it.spawn_curve:
			it.spawn_curve.bake()
		# Свой шум объекта: копия, сид = сид шума + сид мира (при сиде мира 0 — как задан)
		var n : FastNoiseLite = null
		if it.spawn_noise != null:
			n = TerrainSampler.noise_copy(it.spawn_noise, it.spawn_noise.seed + world_seed, it.spawn_noise_size)
		_spawn_noises.append(n)


## Модель-заглушка для объекта без меша; кэш по spacing_radius.
func placeholder_mesh(item: SpawnableItem) -> Mesh:
	var key := item.spacing_radius
	if _placeholder_meshes.has(key):
		return _placeholder_meshes[key]

	# Пропорциональный прямоугольник с коричневым материалом
	var width := item.spacing_radius * 0.4
	var height := item.spacing_radius * 1.2

	var box := BoxMesh.new()
	box.size = Vector3(width, height, width)

	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.28, 0.17, 0.09) # Коричневый оттенок
	box.material = mat

	_placeholder_meshes[key] = box
	return box


## Вес спавна типа ti в точке: биомы, в списках которых есть этот тип (вес × плотность объектов),
## умноженные на маску собственного шума объекта, если он задан.
func spawn_weight_at(ti: int, pos: Vector2) -> float:
	var w := sampler.objects_weight(pos, _factors[ti])
	var noise := _spawn_noises[ti]
	if noise != null and w > 0.0:
		var item := items[ti]
		var raw_n := (noise.get_noise_2dv(pos) + 1.0) * 0.5
		if item.spawn_curve != null:
			raw_n = item.spawn_curve.sample_baked(raw_n)
		w *= smoothstep(item.spawn_threshold - 0.08, item.spawn_threshold + 0.08, raw_n)
	return w


## Объекты чанка c: {"objects": [{item, multimesh, transforms, trunks, trunk_heights}],
## "grass_obstacles": [Vector3(x, z, радиус ствола)]} — препятствия для маски травы,
## включая стволы соседей, задевающие край чанка.
func scatter(c: Vector2) -> Dictionary:
	var result: Array = []
	
	var chunk_world_size := chunk_size * cell_size
	var chunk_world_min_x := c.x * chunk_world_size
	var chunk_world_max_x := (c.x + 1) * chunk_world_size
	var chunk_world_min_z := c.y * chunk_world_size
	var chunk_world_max_z := (c.y + 1) * chunk_world_size
	
	# Кандидаты объектов, прошедшие проверку в зоне выборки чанка (включая halo).
	# Используются для детерминированной проверки коллизий между объектами без швов.
	var placed_candidates: Array[Dictionary] = []
	# Препятствия для маски травы: Vector3(x, z, trunk_radius * scale).
	# Включают деревья из halo-зоны соседей, чьи стволы перекрывают край текущего чанка.
	var grass_obstacles: Array[Vector3] = []
	
	for ti in range(items.size()):
		var item : SpawnableItem = items[ti]
		var type_seed := objects_seed + ti
		var type_spacing := item.spacing_radius
		var type_trunk := item.trunk_radius
		var type_cell_size := type_spacing * 2.0
		var max_offset := type_spacing * 0.72
		
		# Динамический радиус охвата за пределы границ чанка:
		# Учитывает максимальное смещение и радиус влияния (коллизия крон / ствол).
		# Гарантирует покрытие при любых нестандартных радиусах объектов.
		var max_reach := max_offset + maxf(type_spacing, type_trunk)
		var min_cx := floori((chunk_world_min_x - max_reach) / type_cell_size)
		var max_cx := ceili((chunk_world_max_x + max_reach) / type_cell_size)
		var min_cz := floori((chunk_world_min_z - max_reach) / type_cell_size)
		var max_cz := ceili((chunk_world_max_z + max_reach) / type_cell_size)
		
		var transforms: Array[Transform3D] = []
		# Стволы для коллизии: Vector4(локальный x, y ЦЕНТРА цилиндра, локальный z, радиус * масштаб)
		# и параллельный массив высот цилиндров (высота меша * масштаб + заглубление под землю).
		var trunks: Array[Vector4] = []
		var trunk_heights := PackedFloat32Array()
		var mesh_top := item.mesh.get_aabb().end.y if item.mesh != null else TRUNK_COLLISION_HEIGHT_FALLBACK
		mesh_top = maxf(mesh_top, 0.5)
		var base_collision_radius := item.trunk_collision_radius if item.trunk_collision_radius > 0.0 else type_trunk
		
		for cx in range(min_cx, max_cx + 1):
			for cz in range(min_cz, max_cz + 1):
				var center_x := (float(cx) + 0.5) * type_cell_size
				var center_z := (float(cz) + 0.5) * type_cell_size
				
				# 1. Проверка маски спавна (собственный шум или лесной покров)
				var spawn_weight := spawn_weight_at(ti, Vector2(center_x, center_z))
				if spawn_weight <= 0.05:
					continue
				
				# 2. Детерминированный хэш ячейки
				var h := WorldHash.cell_hash(cx, cz, type_seed)
				var spawn_roll := WorldHash.to_float(h, 0)
				if spawn_roll > (spawn_weight * item.density_multiplier):
					continue
				
				# 3. Случайное смещение внутри ячейки (БЕЗ clampf — устраняет просеки)
				var offset_x_pos := (WorldHash.to_float(h, 1) * 2.0 - 1.0) * max_offset
				var offset_z_pos := (WorldHash.to_float(h, 2) * 2.0 - 1.0) * max_offset
				var world_x := center_x + offset_x_pos
				var world_z := center_z + offset_z_pos
				
				var pos2d := Vector2(world_x, world_z)
				var h_center := sampler.height_m(pos2d)
				if h_center <= water_level:
					continue
				# Голая гора (камень, снег) — без деревьев.
				if sampler.bare_at(pos2d, h_center) > sampler.bare_cover_limit:
					continue
				
				# 4. Проверка крутизны склона
				if item.check_slope:
					var step := 0.5
					var h_dx := (sampler.height_m(Vector2(world_x + step, world_z)) - sampler.height_m(Vector2(world_x - step, world_z))) / (2.0 * step)
					var h_dz := (sampler.height_m(Vector2(world_x, world_z + step)) - sampler.height_m(Vector2(world_x, world_z - step))) / (2.0 * step)
					var slope_tan := sqrt(h_dx * h_dx + h_dz * h_dz)
					var slope_deg := rad_to_deg(atan(slope_tan))
					if slope_deg > item.max_slope:
						continue
				
				var rot_y := WorldHash.to_float(h, 3) * TAU
				var scale_factor := lerpf(item.scale_min, item.scale_max, WorldHash.to_float(h, 4))
				var eff_spacing := type_spacing * scale_factor
				var eff_trunk := type_trunk * scale_factor
				
				# 5. Проверка коллизий с разделением радиусов (крона vs ствол vs детали)
				if item.check_collisions and not placed_candidates.is_empty():
					var collided := false
					for obs in placed_candidates:
						var dx : float = world_x - obs["x"]
						var dz : float = world_z - obs["z"]
						var dist_sq := dx * dx + dz * dz
						
						var min_dist : float = 0.0
						if obs["is_obstacle"]:
							if item.collide_only_with_trunks or not item.is_obstacle:
								# Мелкие детали (камни/кусты/грибы) проверяют коллизию только со стволом дерева!
								min_dist = eff_spacing + obs["trunk_radius"]
							else:
								# Дерево против дерева — дистанция крон
								min_dist = eff_spacing + obs["spacing_radius"]
						else:
							if item.collide_only_with_trunks:
								continue
							else:
								min_dist = eff_spacing + obs["spacing_radius"]
						
						if dist_sq < (min_dist * min_dist):
							collided = true
							break
					if collided:
						continue
				
				# Регистрируем успешного кандидата в общем пуле
				placed_candidates.append({
					"x": world_x,
					"z": world_z,
					"spacing_radius": eff_spacing,
					"trunk_radius": eff_trunk,
					"is_obstacle": item.is_obstacle,
				})
				
				# Добавляем в маску травы, если ствол касается территории чанка
				if item.is_obstacle:
					if (world_x >= chunk_world_min_x - eff_trunk and world_x <= chunk_world_max_x + eff_trunk and
						world_z >= chunk_world_min_z - eff_trunk and world_z <= chunk_world_max_z + eff_trunk):
						grass_obstacles.append(Vector3(world_x, world_z, eff_trunk))
				
				# 6. Строгое правило владения: в 3D-модель чанка объект попадает ТОЛЬКО если его центр внутри чанка
				var is_inside_chunk := (
					world_x >= chunk_world_min_x and world_x < chunk_world_max_x and
					world_z >= chunk_world_min_z and world_z < chunk_world_max_z
				)
				if not is_inside_chunk:
					continue
				
				var world_y := h_center + sampler.micro_height(pos2d)
				var local_pos := Vector3(
					world_x - chunk_world_min_x,
					world_y,
					world_z - chunk_world_min_z
				)
				if item.has_trunk_collision:
					var col_height := mesh_top * scale_factor + TRUNK_COLLISION_SINK
					trunks.append(Vector4(local_pos.x, local_pos.y + (col_height * 0.5 - TRUNK_COLLISION_SINK),
							local_pos.z, base_collision_radius * scale_factor))
					trunk_heights.append(col_height)
				if item.mesh == null:
					var trunk_height := type_spacing * 1.2
					local_pos.y += (trunk_height * 0.5) * scale_factor
				
				var t := Transform3D()
				t = t.scaled(Vector3(scale_factor, scale_factor, scale_factor))
				t = t.rotated(Vector3.UP, rot_y)
				t.origin = local_pos
				transforms.append(t)
		
		if not transforms.is_empty():
			# Собираем MultiMesh полностью в фоновом потоке! Без окна (headless) не строим:
			# заглушка рисования не потокобезопасна, а положения нужны только данным (transforms).
			var mm : MultiMesh = null
			if render_enabled:
				mm = MultiMesh.new()
				mm.transform_format = MultiMesh.TRANSFORM_3D
				mm.instance_count = transforms.size()
				if item.mesh != null:
					mm.mesh = item.mesh
				else:
					mm.mesh = placeholder_mesh(item)
			
				var buf := PackedFloat32Array()
				buf.resize(transforms.size() * 12)
				for i in range(transforms.size()):
					var t : Transform3D = transforms[i]
					var base_off := i * 12
					buf[base_off + 0] = t.basis.x.x
					buf[base_off + 1] = t.basis.y.x
					buf[base_off + 2] = t.basis.z.x
					buf[base_off + 3] = t.origin.x
				
					buf[base_off + 4] = t.basis.x.y
					buf[base_off + 5] = t.basis.y.y
					buf[base_off + 6] = t.basis.z.y
					buf[base_off + 7] = t.origin.y
				
					buf[base_off + 8] = t.basis.x.z
					buf[base_off + 9] = t.basis.y.z
					buf[base_off + 10] = t.basis.z.z
					buf[base_off + 11] = t.origin.z
				mm.buffer = buf
			
			result.append({
				"item": item,
				"multimesh": mm,
				"transforms": transforms,
				"trunks": trunks,
				"trunk_heights": trunk_heights,
			})
	
	return {
		"objects": result,
		"grass_obstacles": grass_obstacles
	}
