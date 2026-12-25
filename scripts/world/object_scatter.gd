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
const RiverCarve := preload("res://scripts/world/river_carve.gd")
const RiverWater := preload("res://scripts/world/river_water.gd")
const LakeMap := preload("res://scripts/world/lake_map.gd")
const WaterNear := preload("res://scripts/world/water_near.gd")
const RiverNet := preload("res://scripts/world/river_net.gd")

var sampler : TerrainSampler
var chunk_size : int = 16
var cell_size : float = 1.0
var water_level : float = 0.0
var objects_seed : int = 1337
## Без окна MultiMesh не строятся (заглушка рисования не потокобезопасна).
var render_enabled : bool = true
## Типы объектов, по убыванию spacing_radius (крупные ставятся первыми).
var items : Array[SpawnableItem] = []
## Прорез русел (river_carve.gd, этап 7.2): в русле объектов нет, на бортах — по прорезанной земле.
## Задаёт мир через set_carve, когда вода готова (до загрузки чанков); null — без прореза.
var carve : RiverCarve = null
## Вода рек и озёр (шаг Б5): объект не ставится, где земля выше глади меньше чем на SHORE_M.
## Задаётся вместе с прорезом (set_carve); null — не проверяется.
var river_water : RiverWater = null
var lakes : LakeMap = null
const SHORE_M := 0.2
## Спокойная вода (SpawnableItem.calm_water_only): река ближе CALM_REACH_M м от точки — не порог и не водопад,
## уклон глади не больше CALM_SLOPE, пена не больше CALM_FOAM.
const CALM_REACH_M := 8.0
const CALM_SLOPE := 0.02
const CALM_FOAM := 0.05
## Сырость у рек и озёр для весов биомов (water_near.gd, этап 7.4); без воды — 0.
var water_near := WaterNear.new()

# Копии собственных шумов спавна объектов с сидом от сида мира (null — своего шума нет).
var _spawn_noises : Array[FastNoiseLite] = []
# Множители биомов для каждого типа (TerrainSampler.object_factors), по порядку items.
var _factors : Array[PackedFloat32Array] = []
# Наибольший множитель биома для каждого типа: вес спавна не выше его (веса биомов в сумме 1).
var _max_factor := PackedFloat32Array()
# Запас за краем чанка для каждого типа, м (см. _setup_near_rules): чтобы объекты у края чанка
# решались так же, как в соседнем чанке, — с учётом столкновений и правила «только рядом с».
var _reach := PackedFloat32Array()
# Соседи для правила «только рядом с» (только те, что ставятся раньше), по порядку items.
var _near_targets : Array = []
var _placeholder_meshes : Dictionary = {}
# Средний пояс (см. _setup_far): номера типов «виден издалека» в items и их запас за краем плитки, м.
var _far_types := PackedInt32Array()
var _far_reach := PackedFloat32Array()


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
	_max_factor = PackedFloat32Array()
	_spawn_noises = []
	for it in items:
		var f := sampler.object_factors(it)
		_factors.append(f)
		var fmax := 0.0
		for v in f:
			fmax = maxf(fmax, v)
		_max_factor.append(fmax)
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
	_setup_near_rules()
	_setup_far()


## Насколько объект типа может отойти от центра своей ячейки, м: сдвиг в ячейке + радиус группы.
static func spread(it: SpawnableItem) -> float:
	return it.spacing_radius * 0.72 + (it.cluster_radius if is_cluster(it) else 0.0)


## Россыпь ли тип (в группе может быть больше одного объекта).
static func is_cluster(it: SpawnableItem) -> bool:
	return it.cluster_count.y > 1 and it.cluster_radius > 0.0


## Наибольший масштаб экземпляра типа.
static func max_scale(it: SpawnableItem) -> float:
	return maxf(it.scale_min, it.scale_max)


## Наибольшая дистанция, на которой тип it сверяет столкновение с более крупным типом o, м
## (как в проверке столкновений scatter(), при наибольших масштабах); -1 — не сверяет.
static func collision_reach(it: SpawnableItem, o: SpawnableItem) -> float:
	if not it.check_collisions:
		return -1.0
	var mine := it.spacing_radius * max_scale(it)
	if o.is_obstacle:
		if it.collide_only_with_trunks or not it.is_obstacle:
			return mine + o.trunk_radius * max_scale(o)
		return mine + o.spacing_radius * max_scale(o)
	if it.collide_only_with_trunks:
		return -1.0
	return mine + o.spacing_radius * max_scale(o)


## Запас за краем чанка для каждого типа и соседи для «только рядом с».
## need[i] — насколько далеко за краем решение «ставить ли объект типа i» должно совпадать с соседним
## чанком. Для своих объектов — 0. Идём от мелких к крупным: мелкий в зоне need сверяется с крупными
## на дистанции столкновения (и ищет соседей в радиусе «рядом с») — значит, крупных нужно знать ещё дальше.
## Обходимые ячейки — с запасом на соседей своего типа (их столкновения меж собой) и на сдвиг в ячейке.
func _setup_near_rules() -> void:
	_near_targets = []
	var need := PackedFloat64Array()
	for it in items:
		need.append(0.0)
		_near_targets.append([])
	_reach = PackedFloat32Array()
	_reach.resize(items.size())
	for ti in range(items.size() - 1, -1, -1):
		var it := items[ti]
		if not it.near_items.is_empty():
			if it.near_radius <= 0.0:
				push_warning("ObjectScatter: у «%s» список «только рядом с» задан, а радиус 0 — правило выключено." % it.name)
			else:
				var targets : Array[SpawnableItem] = []
				for t in it.near_items:
					if t == null:
						continue
					var tj := items.find(t)
					if tj < 0:
						push_warning("ObjectScatter: сосед «%s» для «%s» не стоит ни в одном биоме — «%s» не появится." % [t.name, it.name, it.name])
					elif tj >= ti:
						push_warning("ObjectScatter: сосед «%s» для «%s» ставится не раньше него (радиус меньше или равен) — не учитывается." % [t.name, it.name])
					else:
						targets.append(t)
						need[tj] = maxf(need[tj], need[ti] + it.near_radius)
				_near_targets[ti] = targets
		for j in range(ti):
			var c := collision_reach(it, items[j])
			if c >= 0.0:
				need[j] = maxf(need[j], need[ti] + c)
		# Соседи своего типа: у одиночных — столкновение двух экземпляров; россыпь с чужими группами не сверяется.
		var same := 0.0
		if it.check_collisions and not is_cluster(it):
			same = 2.0 * it.spacing_radius * max_scale(it)
		_reach[ti] = need[ti] + same + spread(it)
	_max_reach = 0.0
	_near_masks = []
	for ti in range(items.size()):
		_max_reach = maxf(_max_reach, _reach[ti])
		var mask := PackedByteArray()
		mask.resize(items.size())
		for t: SpawnableItem in _near_targets[ti]:
			mask[items.find(t)] = 1
		_near_masks.append(mask)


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


## Шаг сетки, по которой берутся веса биомов для объектов, м. Веса биомов меняются плавно (десятки м),
## а считать их дорого (высота, климат, холмы) — поэтому один расчёт на клетку 2×2 м в её центре
## (чистая функция клетки: результат не зависит от чанка), общий для всех типов объектов чанка.
const BIOME_CELL_M : float = 2.0


## Веса биомов для объектов в клетке BIOME_CELL_M, где лежит pos; cache — словарь на один scatter().
## cell_m — размер клетки (средний пояс берёт крупнее, FAR_BIOME_CELL_M); один cache — одна клетка.
func biome_weights_cell(pos: Vector2, cache: Dictionary = {}, cell_m: float = BIOME_CELL_M) -> PackedFloat32Array:
	var key := Vector2i(floori(pos.x / cell_m), floori(pos.y / cell_m))
	if cache.has(key):
		return cache[key]
	var center := (Vector2(key) + Vector2(0.5, 0.5)) * cell_m
	var h := sampler.height_m(center)
	# Сырость — от земли с прорезом (как в чанке), остальное — от рельефа без него.
	var wet := 0.0
	if river_water != null or lakes != null:
		wet = water_near.wetness(center.x, center.y, h - (carve.cut_at(center.x, center.y, h).x if carve != null else 0.0))
	var w := sampler.biome_weights(center, h, 0.0, wet)
	cache[key] = w
	return w


## Вес спавна типа ti в точке: биомы, в списках которых есть этот тип (вес × плотность объектов),
## умноженные на маску собственного шума объекта, если он задан.
func spawn_weight_at(ti: int, pos: Vector2, cache: Dictionary = {}, cell_m: float = BIOME_CELL_M) -> float:
	# Свой шум — первым: он дешевле весов биомов, а вне пятен веса уже не нужны.
	var mask := 1.0
	var noise := _spawn_noises[ti]
	if noise != null:
		var item := items[ti]
		var raw_n := (noise.get_noise_2dv(pos) + 1.0) * 0.5
		if item.spawn_curve != null:
			raw_n = item.spawn_curve.sample_baked(raw_n)
		mask = smoothstep(item.spawn_threshold - 0.08, item.spawn_threshold + 0.08, raw_n)
		if mask <= 0.0:
			return 0.0
	var bw := biome_weights_cell(pos, cache, cell_m)
	var f := _factors[ti]
	var w := 0.0
	for i in range(bw.size()):
		w += f[i] * bw[i]
	return w * mask


## Прорез русел (null — без прореза). Запас плиток сбрасывается: в нём места без прореза.
## Звать из основного потока, пока расстановка не идёт (мир ждёт воду до загрузки чанков).
func set_carve(c: RiverCarve, rw: RiverWater = null, lm: LakeMap = null) -> void:
	carve = c
	river_water = rw
	lakes = lm
	water_near.river_water = rw
	water_near.lakes = lm
	water_near.sea_level = water_level
	_tiles_mutex.lock()
	_tiles.clear()
	_tiles_mutex.unlock()


## Разрешено ли типу стоять в воде рек и озёр (правило «глубина воды» включено).
static func in_water(item: SpawnableItem) -> bool:
	return item.water_depth_range.y > 0.0


## Может ли тип стоять в квадрате min_x…max_x × min_z…max_z (м): false — ему нужна вода рек или озёр
## (глубина или сырость больше нуля), а её рядом точно нет. Быстрый отсев до проверок по ячейкам.
func _water_possible(item: SpawnableItem, min_x: float, min_z: float, max_x: float, max_z: float) -> bool:
	if item.water_depth_range.x <= 0.0 and item.wetness_range.x <= 0.0:
		return true
	if lakes != null:
		if lakes.near_flag.is_empty():
			return true
		# квадраты LakeMap.shore_at: без отметки озёр ближе ~30 м нет
		var last := lakes.n - 1
		for y in range(clampi(floori(min_z / lakes.step_m - 0.5), 0, last), clampi(floori(max_z / lakes.step_m - 0.5), 0, last) + 1):
			for x in range(clampi(floori(min_x / lakes.step_m - 0.5), 0, last), clampi(floori(max_x / lakes.step_m - 0.5), 0, last) + 1):
				if lakes.near_flag[y * lakes.n + x] != 0:
					return true
	if river_water == null:
		return false
	# Радиус квадрата + насколько тип может отойти от воды при своей наименьшей сырости.
	var reach := Vector2(max_x - min_x, max_z - min_z).length() * 0.5
	if item.water_depth_range.x <= 0.0:
		reach += WaterNear.RIVER_MAX_M * (1.0 - item.wetness_range.x)
	# Дальше предела поиска реки (он — от её оси) ответ «нет» ничего не значит — не отсеиваем.
	if reach > RiverWater.FAR_REACH_M * 0.5:
		return true
	return not river_water.water_at((min_x + max_x) * 0.5, (min_z + max_z) * 0.5, reach).is_empty()


## То же для клетки WATER_CELL_M вокруг точки (cache — на одну плитку): у реки большая часть плитки — суша,
## у озера — глубина, и веса биомов там считать незачем.
const WATER_CELL_M := 4.0
## Запас: на сколько земля в клетке может быть выше, чем в её середине, и неточность расстояния до озера, м.
const WATER_CELL_RISE_M := 4.0
const WATER_CELL_LAKE_M := 8.0
func _water_cell(item: SpawnableItem, x: float, z: float, cache: Dictionary) -> bool:
	if item.water_depth_range.x <= 0.0 and item.wetness_range.x <= 0.0:
		return true
	var key := Vector2i(floori(x / WATER_CELL_M), floori(z / WATER_CELL_M))
	if cache.has(key):
		return cache[key]
	var c := (Vector2(key) + Vector2(0.5, 0.5)) * WATER_CELL_M
	var reach := WATER_CELL_M * 0.71 + spread(item)
	var strip := 0.0 if item.water_depth_range.x > 0.0 else 1.0 - item.wetness_range.x
	var level := -INF
	if river_water != null:
		var r := river_water.water_at(c.x, c.y, reach + WaterNear.RIVER_MAX_M * strip)
		if not r.is_empty():
			level = r[0]
	if lakes != null:
		var s := lakes.shore_at(c)
		for i in range(0, s.size(), 2):
			if s[i + 1] <= reach + WaterNear.LAKE_M * strip + WATER_CELL_LAKE_M:
				level = maxf(level, s[i])
	var ok := level > -INF
	if ok and item.water_depth_range.y > 0.0:
		ok = level - _ground(c.x, c.y) <= item.water_depth_range.y + WATER_CELL_RISE_M
	cache[key] = ok
	return ok


## Спокойна ли вода у точки (r — ответ water_at с запасом CALM_REACH_M): рядом нет порогов, водопада
## (и его хвоста), пены и уклона глади.
static func _calm(r: PackedFloat32Array) -> bool:
	if r.is_empty():
		return true
	var kind := int(r[5])
	return kind != RiverNet.KIND_RAPIDS and kind != RiverNet.KIND_FALLS and kind != RiverWater.KIND_TAIL \
			and r[4] <= CALM_SLOPE and r[6] <= CALM_FOAM


## Высота земли с прорезом русел; NAN — объекту сюда нельзя: точка в русле (туда — только тем, кому можно
## в воду, и только под гладью), а для них сразу и глубина со спокойствием воды (река ищется один раз: это дорого).
## h — высота рельефа в точке, pos2d = Vector2(x, z).
func _carved(item: SpawnableItem, x: float, z: float, pos2d: Vector2, h: float) -> float:
	if not in_water(item):
		if carve == null:
			return h
		var rc := carve.cut_at(x, z, h)
		return NAN if rc.y > 0.0 else h - rc.x
	var r := river_water.water_at(x, z, CALM_REACH_M) if river_water != null else PackedFloat32Array()
	if item.calm_water_only and not _calm(r):
		return NAN
	var level := _level(r, pos2d)
	if item.water_depth_range.x > 0.0 and level == -INF:
		return NAN
	var cut := carve.cut_at(x, z, h) if carve != null else Vector2.ZERO
	var ground := h - cut.x
	if (cut.y > 0.0 and level <= ground) or not _depth_ok(item, level, ground):
		return NAN
	return ground


## Можно ли поставить объект типа item в точке pos2d (высота h_center): вода, высота над водой,
## «голое», крутизна склона. Общая для ближней и дальней расстановки. Тем, кому можно в воду, воду проверил _carved.
## x, z — в двойной точности (как в расстановке), pos2d = Vector2(x, z).
func _terrain_ok(item: SpawnableItem, x: float, z: float, pos2d: Vector2, h_center: float) -> bool:
	if not in_water(item):
		if h_center <= water_level or _fresh_level(x, z, pos2d) > h_center - SHORE_M:
			return false
		if item.calm_water_only and river_water != null and not _calm(river_water.water_at(x, z, CALM_REACH_M)):
			return false
	# Сырость «от и до»: близость к рекам и озёрам.
	if item.wetness_range.x > 0.0 or item.wetness_range.y < 1.0:
		var wet := water_near.wetness(x, z, h_center)
		if wet < item.wetness_range.x or wet > item.wetness_range.y:
			return false
	# Высота над водой «от и до» (от уровня океана; озёра и реки — пересмотреть).
	var above_water := h_center - water_level
	if above_water < item.water_height_range.x or above_water > item.water_height_range.y:
		return false
	# Голая гора (камень, снег) — без деревьев (валунам можно).
	if not item.allow_on_bare and sampler.bare_at(pos2d, h_center) > sampler.bare_cover_limit:
		return false
	# Крутизна склона
	if item.check_slope or item.min_slope > 0.0:
		var step := 0.5
		var hx0 := _ground(x - step, z)
		var hx1 := _ground(x + step, z)
		var hz0 := _ground(x, z - step)
		var hz1 := _ground(x, z + step)
		var h_dx := (hx1 - hx0) / (2.0 * step)
		var h_dz := (hz1 - hz0) / (2.0 * step)
		var slope_deg := rad_to_deg(atan(sqrt(h_dx * h_dx + h_dz * h_dz)))
		if (item.check_slope and slope_deg > item.max_slope) or slope_deg < item.min_slope:
			return false
	return true


## Глубина воды «от и до» для типа, которому можно в воду. level — гладь (-INF — воды нет), ground — земля.
## Гладь на уровне моря (устье) — уже море: там не ставится ничего.
func _depth_ok(item: SpawnableItem, level: float, ground: float) -> bool:
	if level > ground:
		return level > water_level + WaterNear.SEA_FADE_M \
				and level - ground >= item.water_depth_range.x and level - ground <= item.water_depth_range.y
	return item.water_depth_range.x <= 0.0 and ground > water_level


## Уровень глади рек и озёр в точке (как FreshWaterMesh.build: река — внутри глади, озеро — где доля > 0;
## из двух — выше); -INF — воды нет.
func _fresh_level(x: float, z: float, pos2d: Vector2) -> float:
	return _level(river_water.water_at(x, z) if river_water != null else PackedFloat32Array(), pos2d)


## То же по готовому ответу water_at (r).
func _level(r: PackedFloat32Array, pos2d: Vector2) -> float:
	var lv := -INF
	if not r.is_empty() and r[1] > 0.0:
		lv = r[0]
	if lakes != null:
		var ll := lakes.level_at(pos2d)
		if ll > LakeMap.NO_LAKE:
			lv = maxf(lv, ll)
	return lv


## Высота земли для крутизны: с прорезом бортов (в русле — врез по дну, без отказа).
func _ground(x: float, z: float) -> float:
	var h := sampler.height_m(Vector2(x, z))
	if carve == null:
		return h
	var rc := carve.cut_at(x, z, h)
	return h - rc.x


## Уже поставленные объекты одной расстановки (чанка или плитки пояса) — в сетке клеток CELL_M.
## Проверка «налезает ли» смотрит только клетки в пределах «свой радиус + наибольший чужой», а не весь
## список: ответ тот же (сравнение с каждым соседом то же, «есть хоть один» не зависит от порядка).
## Площадка задаётся заранее; точка за её краем пишется в крайнюю клетку (поиск тоже прижимается
## к краю), так что ничего не теряется — только проверяется лишний раз.
class PlacedGrid:
	const CELL_M := 4.0
	var _ox := 0.0
	var _oz := 0.0
	var _w := 1
	var _h := 1
	var _head := PackedInt32Array()   # последний объект в клетке, -1 — пусто
	var _next := PackedInt32Array()   # предыдущий объект той же клетки
	var x := PackedFloat64Array()
	var z := PackedFloat64Array()
	var spacing := PackedFloat64Array()
	var trunk := PackedFloat64Array()
	var obstacle := PackedByteArray()
	var type := PackedInt32Array()
	var group_x := PackedInt32Array()
	var group_z := PackedInt32Array()
	var max_spacing := 0.0             # наибольшая крона среди всех
	var max_spacing_small := 0.0       # наибольшая крона среди не-препятствий
	var max_trunk := 0.0               # наибольший ствол среди препятствий

	func _init(min_x: float, min_z: float, max_x: float, max_z: float) -> void:
		_ox = min_x
		_oz = min_z
		_w = maxi(1, ceili((max_x - min_x) / CELL_M))
		_h = maxi(1, ceili((max_z - min_z) / CELL_M))
		_head.resize(_w * _h)
		_head.fill(-1)

	func size() -> int:
		return x.size()

	func _cx(px: float) -> int:
		return clampi(floori((px - _ox) / CELL_M), 0, _w - 1)

	func _cz(pz: float) -> int:
		return clampi(floori((pz - _oz) / CELL_M), 0, _h - 1)

	func add(px: float, pz: float, sp: float, trunk_r: float, is_obstacle: bool, ti: int, grp: Vector2i) -> void:
		var i := x.size()
		x.append(px)
		z.append(pz)
		spacing.append(sp)
		trunk.append(trunk_r)
		obstacle.append(1 if is_obstacle else 0)
		type.append(ti)
		group_x.append(grp.x)
		group_z.append(grp.y)
		var cell := _cz(pz) * _w + _cx(px)
		_next.append(_head[cell])
		_head[cell] = i
		max_spacing = maxf(max_spacing, sp)
		if is_obstacle:
			max_trunk = maxf(max_trunk, trunk_r)
		else:
			max_spacing_small = maxf(max_spacing_small, sp)

	## Сталкивается ли объект (тип ti, точка px/pz, радиус кроны eff_spacing) с уже поставленными:
	## разделение радиусов — крона против кроны, мелочь против ствола.
	func collides(item: SpawnableItem, ti: int, cluster: bool, grp: Vector2i, px: float, pz: float,
			eff_spacing: float) -> bool:
		if not item.check_collisions or x.is_empty():
			return false
		var trunks_only := item.collide_only_with_trunks or not item.is_obstacle
		var reach := 0.0
		if item.collide_only_with_trunks:
			reach = max_trunk
		elif not item.is_obstacle:
			reach = maxf(max_trunk, max_spacing_small)
		else:
			reach = max_spacing
		reach += eff_spacing
		for cz in range(_cz(pz - reach), _cz(pz + reach) + 1):
			for cx in range(_cx(px - reach), _cx(px + reach) + 1):
				var i := _head[cz * _w + cx]
				while i >= 0:
					var j := i
					i = _next[i]
					# Россыпь не сверяется с чужими группами своего типа (иначе зависит от порядка обхода).
					if cluster and type[j] == ti and (group_x[j] != grp.x or group_z[j] != grp.y):
						continue
					var dx : float = px - x[j]
					var dz : float = pz - z[j]
					var min_dist : float = 0.0
					if obstacle[j] == 1:
						if trunks_only:
							# Мелкие детали (камни/кусты/грибы) проверяют коллизию только со стволом дерева
							min_dist = eff_spacing + trunk[j]
						else:
							# Дерево против дерева — дистанция крон
							min_dist = eff_spacing + spacing[j]
					else:
						if item.collide_only_with_trunks:
							continue
						min_dist = eff_spacing + spacing[j]
					if dx * dx + dz * dz < min_dist * min_dist:
						return true
		return false

	## Есть ли в радиусе r (r_sq = r²) объект одного из типов, отмеченных в mask (по номеру типа).
	func has_near(mask: PackedByteArray, px: float, pz: float, r: float, r_sq: float) -> bool:
		for cz in range(_cz(pz - r), _cz(pz + r) + 1):
			for cx in range(_cx(px - r), _cx(px + r) + 1):
				var i := _head[cz * _w + cx]
				while i >= 0:
					if mask[type[i]] == 1:
						var dx : float = px - x[i]
						var dz : float = pz - z[i]
						if dx * dx + dz * dz <= r_sq:
							return true
					i = _next[i]
		return false


## Наибольший запас за краем среди типов (для площадки сетки расстановки чанка).
var _max_reach := 0.0
## Маски «только рядом с» по номерам типов: _near_masks[ti][tj] == 1 — tj в списке соседей ti.
var _near_masks : Array[PackedByteArray] = []


## Средний пояс: размер клетки весов биомов, м. Крупнее ближних 2 м — в 16 раз меньше расчётов;
## веса меняются плавно, поэтому почти все дальние объекты стоят там же, где ближние.
const FAR_BIOME_CELL_M : float = 8.0


## Средний пояс: только типы «виден издалека» (far_visible), по тому же порядку, что items,
## и их запас за краем плитки — столкновения только между ними (мелочь и не отмеченные не ставятся).
## Правило «только рядом с» у дальних не учитывается (у деревьев и валунов его нет).
func _setup_far() -> void:
	_far_types = PackedInt32Array()
	for ti in range(items.size()):
		if items[ti].far_visible:
			_far_types.append(ti)
	var n := _far_types.size()
	var need := PackedFloat64Array()
	need.resize(n)
	_far_reach = PackedFloat32Array()
	_far_reach.resize(n)
	for a in range(n - 1, -1, -1):
		var it := items[_far_types[a]]
		for b in range(a):
			var c := collision_reach(it, items[_far_types[b]])
			if c >= 0.0:
				need[b] = maxf(need[b], need[a] + c)
		var same := 0.0
		if it.check_collisions and not is_cluster(it):
			same = 2.0 * it.spacing_radius * max_scale(it)
		_far_reach[a] = need[a] + same + spread(it)


## Есть ли вообще типы «виден издалека».
func has_far() -> bool:
	return not _far_types.is_empty()


## Средний пояс: объекты «виден издалека» в квадрате tile × tile_m (tile — номер плитки).
## Те же ячейки, хэши, сдвиги, масштабы и проверки, что в scatter(), но столкновения только между
## дальними типами и веса биомов по клеткам FAR_BIOME_CELL_M. Чистая функция плитки, для потоков.
## Ответ: [{"item": SpawnableItem, "points": PackedFloat32Array}] — на объект 5 чисел:
## x, y, z от угла плитки (y — от нуля мира), поворот вокруг вертикали, масштаб.
func scatter_far(tile: Vector2i, tile_m: float) -> Array:
	var result : Array = []
	var min_x := float(tile.x) * tile_m
	var max_x := min_x + tile_m
	var min_z := float(tile.y) * tile_m
	var max_z := min_z + tile_m
	var far_reach_max := 0.0
	for r in _far_reach:
		far_reach_max = maxf(far_reach_max, r)
	var placed := PlacedGrid.new(min_x - far_reach_max, min_z - far_reach_max, max_x + far_reach_max, max_z + far_reach_max)
	var weight_cache := {}
	for a in range(_far_types.size()):
		var ti := _far_types[a]
		var item : SpawnableItem = items[ti]
		var type_seed := objects_seed + WorldHash.name_hash(item.name)
		var type_cell_size := item.spacing_radius * 2.0
		var max_offset := item.spacing_radius * 0.72
		var reach := _far_reach[a]
		var cluster := is_cluster(item)
		var roll_limit := item.density_multiplier * _max_factor[ti]
		var points := PackedFloat32Array()
		for cx in range(floori((min_x - reach) / type_cell_size), ceili((max_x + reach) / type_cell_size) + 1):
			for cz in range(floori((min_z - reach) / type_cell_size), ceili((max_z + reach) / type_cell_size) + 1):
				var center_x := (float(cx) + 0.5) * type_cell_size
				var center_z := (float(cz) + 0.5) * type_cell_size
				var h := WorldHash.cell_hash(cx, cz, type_seed)
				var spawn_roll := WorldHash.to_float(h, 0)
				if spawn_roll > roll_limit:
					continue
				var spawn_weight := spawn_weight_at(ti, Vector2(center_x, center_z), weight_cache, FAR_BIOME_CELL_M)
				if spawn_weight <= 0.05 or spawn_roll > spawn_weight * item.density_multiplier:
					continue
				var offset_x := (WorldHash.to_float(h, 1) * 2.0 - 1.0) * max_offset
				var offset_z := (WorldHash.to_float(h, 2) * 2.0 - 1.0) * max_offset
				var members := 1
				if cluster:
					var span := item.cluster_count.y - item.cluster_count.x + 1
					members = clampi(item.cluster_count.x + int(WorldHash.to_float(h, 5) * float(span)), 1, item.cluster_count.y)
				var group_id := Vector2i(cx, cz)
				for k in range(members):
					var world_x := center_x + offset_x
					var world_z := center_z + offset_z
					var rot_i := 3
					var scale_i := 4
					if k > 0:
						var ang := WorldHash.to_float(h, 8 + k * 4) * TAU
						var rad := item.cluster_radius * sqrt(WorldHash.to_float(h, 9 + k * 4))
						world_x += cos(ang) * rad
						world_z += sin(ang) * rad
						rot_i = 10 + k * 4
						scale_i = 11 + k * 4
					var pos2d := Vector2(world_x, world_z)
					var h_center := _carved(item, world_x, world_z, pos2d, sampler.height_m(pos2d))
					if is_nan(h_center) or not _terrain_ok(item, world_x, world_z, pos2d, h_center):
						continue
					var scale_factor := lerpf(item.scale_min, item.scale_max, WorldHash.to_float(h, scale_i))
					var eff_spacing := item.spacing_radius * scale_factor
					if placed.collides(item, ti, cluster, group_id, world_x, world_z, eff_spacing):
						continue
					placed.add(world_x, world_z, eff_spacing, item.trunk_radius * scale_factor, item.is_obstacle, ti, group_id)
					if world_x < min_x or world_x >= max_x or world_z < min_z or world_z >= max_z:
						continue
					points.append(world_x - min_x)
					points.append(h_center + sampler.micro_height(pos2d))
					points.append(world_z - min_z)
					points.append(WorldHash.to_float(h, rot_i) * TAU)
					points.append(scale_factor)
		if not points.is_empty():
			result.append({"item": item, "points": points})
	return result


## Общий запас проверенных мест (этап 6.1г). Проверки места кандидата (бросок, веса биомов и шум,
## смещение в ячейке, высота, вода, «голое», крутизна) — чистая функция ячейки, от чанка не зависят.
## Поэтому они считаются один раз на плитку ~TILE_M × TILE_M м (целое число ячеек типа) и берутся
## из запаса всеми чанками, чья кайма её задевает. Столкновения — как раньше, в чанке.
const TILE_M : float = 32.0
# Vector3i(тип, плитка x, плитка z) -> [PackedInt32Array (cx, cz, член группы), PackedFloat64Array (x, z, высота)]
var _tiles : Dictionary = {}
var _tiles_mutex := Mutex.new()


## Сторона плитки типа ti в ячейках.
func _tile_cells(ti: int) -> int:
	return maxi(1, roundi(TILE_M / (items[ti].spacing_radius * 2.0)))


## Кандидаты типа ti в ячейках [min_cx..max_cx] × [min_cz..max_cz], прошедшие проверки места,
## в том же порядке, что обход «cx, затем cz, затем член группы»: [ячейки (cx, cz, k), точки (x, z, высота)].
## Внутри плитки записи идут в этом порядке; плитки одного столбца сливаются по cx.
func _candidates(ti: int, min_cx: int, max_cx: int, min_cz: int, max_cz: int) -> Array:
	var tc := _tile_cells(ti)
	var out_cells := PackedInt32Array()
	var out_pts := PackedFloat64Array()
	var tz0 := floori(float(min_cz) / tc)
	var tz1 := floori(float(max_cz) / tc)
	for tx in range(floori(float(min_cx) / tc), floori(float(max_cx) / tc) + 1):
		var col_cells : Array[PackedInt32Array] = []
		var col_pts : Array[PackedFloat64Array] = []
		var cursor := PackedInt32Array()
		for tz in range(tz0, tz1 + 1):
			var tile := _tile(ti, tx, tz, tc)
			col_cells.append(tile[0])
			col_pts.append(tile[1])
			cursor.append(0)
		for cx in range(maxi(min_cx, tx * tc), mini(max_cx, tx * tc + tc - 1) + 1):
			for j in range(col_cells.size()):
				var cells := col_cells[j]
				var pts := col_pts[j]
				@warning_ignore("integer_division")
				var n := cells.size() / 3
				var p := cursor[j]
				while p < n and cells[p * 3] < cx:
					p += 1
				while p < n and cells[p * 3] == cx:
					var cz := cells[p * 3 + 1]
					if cz >= min_cz and cz <= max_cz:
						out_cells.append(cx)
						out_cells.append(cz)
						out_cells.append(cells[p * 3 + 2])
						out_pts.append(pts[p * 3])
						out_pts.append(pts[p * 3 + 1])
						out_pts.append(pts[p * 3 + 2])
					p += 1
				cursor[j] = p
	return [out_cells, out_pts]


## Плитка из запаса; если её нет — считается здесь (вне замка) и кладётся. Два потока могут посчитать
## одну плитку одновременно — ответ одинаковый, в запасе остаётся первый.
func _tile(ti: int, tx: int, tz: int, tc: int) -> Array:
	var key := Vector3i(ti, tx, tz)
	_tiles_mutex.lock()
	var tile : Variant = _tiles.get(key)
	_tiles_mutex.unlock()
	if tile != null:
		return tile
	var built := _build_tile(ti, tx, tz, tc)
	_tiles_mutex.lock()
	if _tiles.has(key):
		built = _tiles[key]
	else:
		_tiles[key] = built
	_tiles_mutex.unlock()
	return built


## Проверки места для всех ячеек плитки (шаги 1–4 расстановки).
func _build_tile(ti: int, tx: int, tz: int, tc: int) -> Array:
	var item := items[ti]
	var type_seed := objects_seed + WorldHash.name_hash(item.name)
	var type_cell_size := item.spacing_radius * 2.0
	var max_offset := item.spacing_radius * 0.72
	var cluster := is_cluster(item)
	# Предел броска: выше него вес спавна не поднимется (≤ наибольшего множителя биома).
	var roll_limit := item.density_multiplier * _max_factor[ti]
	var weight_cache := {}
	var cells := PackedInt32Array()
	var pts := PackedFloat64Array()
	var water_cache := {}
	var side := tc * type_cell_size
	var pad := spread(item)
	if not _water_possible(item, tx * side - pad, tz * side - pad, (tx + 1) * side + pad, (tz + 1) * side + pad):
		return [cells, pts]
	for cx in range(tx * tc, tx * tc + tc):
		for cz in range(tz * tc, tz * tc + tc):
			var center_x := (float(cx) + 0.5) * type_cell_size
			var center_z := (float(cz) + 0.5) * type_cell_size

			# 1. Детерминированный хэш ячейки. Вес спавна не выше наибольшего множителя биома,
			# поэтому бросок выше предела отсекается сразу, без дорогого расчёта биомов (результат тот же).
			var h := WorldHash.cell_hash(cx, cz, type_seed)
			var spawn_roll := WorldHash.to_float(h, 0)
			if spawn_roll > roll_limit:
				continue
			if not _water_cell(item, center_x, center_z, water_cache):
				continue

			# 2. Маска спавна: биомы (и собственный шум объекта)
			var spawn_weight := spawn_weight_at(ti, Vector2(center_x, center_z), weight_cache)
			if spawn_weight <= 0.05:
				continue
			if spawn_roll > (spawn_weight * item.density_multiplier):
				continue

			# 3. Случайное смещение внутри ячейки (БЕЗ clampf — устраняет просеки)
			var offset_x_pos := (WorldHash.to_float(h, 1) * 2.0 - 1.0) * max_offset
			var offset_z_pos := (WorldHash.to_float(h, 2) * 2.0 - 1.0) * max_offset
			# Россыпь: сколько объектов в группе. Член 0 стоит в точке ячейки (одиночные — как раньше),
			# остальные — вокруг неё в радиусе группы; у каждого свои проверки.
			var members := 1
			if cluster:
				var span := item.cluster_count.y - item.cluster_count.x + 1
				members = clampi(item.cluster_count.x + int(WorldHash.to_float(h, 5) * float(span)), 1, item.cluster_count.y)
			for k in range(members):
				var world_x := center_x + offset_x_pos
				var world_z := center_z + offset_z_pos
				if k > 0:
					var ang := WorldHash.to_float(h, 8 + k * 4) * TAU
					var rad := item.cluster_radius * sqrt(WorldHash.to_float(h, 9 + k * 4))
					world_x += cos(ang) * rad
					world_z += sin(ang) * rad

				# 4. Вода, «голое», крутизна склона
				var pos2d := Vector2(world_x, world_z)
				var h_center := _carved(item, world_x, world_z, pos2d, sampler.height_m(pos2d))
				if is_nan(h_center) or not _terrain_ok(item, world_x, world_z, pos2d, h_center):
					continue
				cells.append(cx)
				cells.append(cz)
				cells.append(k)
				pts.append(world_x)
				pts.append(world_z)
				pts.append(h_center)
	return [cells, pts]


## Выбросить из запаса плитки дальше keep_m (м) от точки center (мировые координаты, м).
## Зовёт основной поток при смене центра загрузки. now — сразу всё; иначе только запоминается,
## а чистит prune_step() понемногу за кадр (лишняя плитка в запасе ничему не мешает).
func prune_tiles(center: Vector2, keep_m: float, now: bool = true) -> void:
	_prune_center = center
	_prune_keep_m = keep_m
	_prune_wanted = true
	if now:
		_prune_keys.clear()
		while _prune_wanted or not _prune_keys.is_empty():
			prune_step(1000000)


var _prune_center := Vector2.ZERO
var _prune_keep_m := 0.0
var _prune_wanted := false            # центр сменился — после текущего обхода нужен новый
var _prune_keys : Array = []          # ещё не проверенные ключи обхода
const PRUNE_PART := 32

## Часть чистки запаса: не дольше max_usec мкс (хотя бы PRUNE_PART плиток). Основной поток, каждый кадр.
func prune_step(max_usec: int) -> void:
	if _prune_keys.is_empty():
		if not _prune_wanted:
			return
		_prune_wanted = false
		_tiles_mutex.lock()
		_prune_keys = _tiles.keys()
		_tiles_mutex.unlock()
	var t0 := Time.get_ticks_usec()
	while not _prune_keys.is_empty():
		var far : Array[Vector3i] = []
		for i in mini(PRUNE_PART, _prune_keys.size()):
			var key : Vector3i = _prune_keys.pop_back()
			var side := _tile_cells(key.x) * items[key.x].spacing_radius * 2.0
			if _far_from(_prune_center, Vector2i(key.y, key.z), side, _prune_keep_m):
				far.append(key)
		if not far.is_empty():
			_tiles_mutex.lock()
			for key in far:
				_tiles.erase(key)
			_tiles_mutex.unlock()
		if Time.get_ticks_usec() - t0 >= max_usec:
			return


## Квадрат key со стороной side (м) дальше keep_m от точки center.
static func _far_from(center: Vector2, key: Vector2i, side: float, keep_m: float) -> bool:
	var rect := Rect2(Vector2(key) * side, Vector2(side, side))
	return center.clamp(rect.position, rect.end).distance_to(center) > keep_m


## Плиток в запасе (для замеров).
func tiles_count() -> int:
	_tiles_mutex.lock()
	var n := _tiles.size()
	_tiles_mutex.unlock()
	return n


## Объекты чанка c: {"objects": [{item, multimesh, transforms, trunks, trunk_heights, lying, lying_sizes}],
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
	var placed := PlacedGrid.new(chunk_world_min_x - _max_reach, chunk_world_min_z - _max_reach,
			chunk_world_max_x + _max_reach, chunk_world_max_z + _max_reach)
	# Препятствия для маски травы: Vector3(x, z, trunk_radius * scale).
	# Включают деревья из halo-зоны соседей, чьи стволы перекрывают край текущего чанка.
	var grass_obstacles: Array[Vector3] = []
	
	for ti in range(items.size()):
		var item : SpawnableItem = items[ti]
		# Сид типа — по имени, не по номеру в списке: новый объект не сдвигает расстановку старых.
		var type_seed := objects_seed + WorldHash.name_hash(item.name)
		var type_spacing := item.spacing_radius
		var type_trunk := item.trunk_radius
		var type_cell_size := type_spacing * 2.0
		
		# Охват за пределы границ чанка (см. _setup_near_rules).
		var max_reach := _reach[ti]
		var near_targets : Array = _near_targets[ti]
		var near_mask := _near_masks[ti]
		var near_r_sq := item.near_radius * item.near_radius
		var cluster := is_cluster(item)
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
		# Лежачие капсулы (брёвна): положение и поворот в чанке и размеры (радиус, полная длина).
		var lying_kind := item.collision_kind == SpawnableItem.CollisionKind.LYING_CAPSULE
		var lying: Array[Transform3D] = []
		var lying_sizes := PackedVector2Array()
		var mesh_aabb := item.mesh.get_aabb() if item.mesh != null else AABB()
		
		# Кандидаты, прошедшие проверки места (шаги 1–4), — из общего запаса плиток, в порядке обхода ячеек.
		var cand := _candidates(ti, min_cx, max_cx, min_cz, max_cz)
		var cand_cells : PackedInt32Array = cand[0]
		var cand_pts : PackedFloat64Array = cand[1]
		@warning_ignore("integer_division")
		for ci in range(cand_cells.size() / 3):
			var cx := cand_cells[ci * 3]
			var cz := cand_cells[ci * 3 + 1]
			var k := cand_cells[ci * 3 + 2]
			var h := WorldHash.cell_hash(cx, cz, type_seed)
			var group_id := Vector2i(cx, cz)
			var rot_i := 3
			var scale_i := 4
			if k > 0:
				rot_i = 10 + k * 4
				scale_i = 11 + k * 4
			var world_x := cand_pts[ci * 3]
			var world_z := cand_pts[ci * 3 + 1]
			var h_center := cand_pts[ci * 3 + 2]
			var pos2d := Vector2(world_x, world_z)

			var rot_y := WorldHash.to_float(h, rot_i) * TAU
			var scale_factor := lerpf(item.scale_min, item.scale_max, WorldHash.to_float(h, scale_i))
			var eff_spacing := type_spacing * scale_factor
			var eff_trunk := type_trunk * scale_factor

			# 5. «Только рядом с»: нужен хотя бы один сосед из списка в радиусе (соседи ставятся раньше).
			if not near_targets.is_empty():
				if not placed.has_near(near_mask, world_x, world_z, item.near_radius, near_r_sq):
					continue

			# 6. Проверка коллизий с разделением радиусов (крона vs ствол vs детали)
			if placed.collides(item, ti, cluster, group_id, world_x, world_z, eff_spacing):
				continue

			# Регистрируем успешного кандидата в общем пуле
			placed.add(world_x, world_z, eff_spacing, eff_trunk, item.is_obstacle, ti, group_id)

			# Добавляем в маску травы, если ствол касается территории чанка.
			# Лежачий объект (бревно) — цепочка кругов вдоль его оси (оси X модели), а не один круг в центре.
			if item.is_obstacle and lying_kind and item.mesh != null:
				var x0 := mesh_aabb.position.x * scale_factor + eff_trunk * 0.5
				var x1 := mesh_aabb.end.x * scale_factor - eff_trunk * 0.5
				var zc := mesh_aabb.get_center().z * scale_factor
				var steps := maxi(1, ceili((x1 - x0) / maxf(eff_trunk * 0.5, 0.05)))
				for si in range(steps + 1):
					var lx := lerpf(x0, x1, float(si) / float(steps)) if x1 > x0 else (x0 + x1) * 0.5
					var off := Vector3(lx, 0.0, zc).rotated(Vector3.UP, rot_y)
					var ox := world_x + off.x
					var oz := world_z + off.z
					if (ox >= chunk_world_min_x - eff_trunk and ox <= chunk_world_max_x + eff_trunk and
						oz >= chunk_world_min_z - eff_trunk and oz <= chunk_world_max_z + eff_trunk):
						grass_obstacles.append(Vector3(ox, oz, eff_trunk))
			elif item.is_obstacle:
				if (world_x >= chunk_world_min_x - eff_trunk and world_x <= chunk_world_max_x + eff_trunk and
					world_z >= chunk_world_min_z - eff_trunk and world_z <= chunk_world_max_z + eff_trunk):
					grass_obstacles.append(Vector3(world_x, world_z, eff_trunk))

			# 7. Строгое правило владения: в 3D-модель чанка объект попадает ТОЛЬКО если его центр внутри чанка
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
			if item.has_trunk_collision and lying_kind:
				# Капсула вдоль оси X модели, лежит на земле; центр — по середине модели.
				var cap_r := base_collision_radius * scale_factor
				var cap_len := maxf(mesh_aabb.size.x * scale_factor, cap_r * 2.0)
				var mid := Vector3(mesh_aabb.get_center().x, 0.0, mesh_aabb.get_center().z) * scale_factor
				var cap_basis := Basis(Vector3.UP, rot_y) * Basis(Vector3.BACK, PI * 0.5)
				var cap_pos := local_pos + mid.rotated(Vector3.UP, rot_y) + Vector3(0.0, cap_r, 0.0)
				lying.append(Transform3D(cap_basis, cap_pos))
				lying_sizes.append(Vector2(cap_r, cap_len))
			elif item.has_trunk_collision:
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
				"lying": lying,
				"lying_sizes": lying_sizes,
			})
	
	return {
		"objects": result,
		"grass_obstacles": grass_obstacles
	}
