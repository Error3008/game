extends RefCounted
## Дальний вид (этап 6.2): кольца на видеокарте — по одной сетке на уровень — и деревья-пластинки на них.
## До шага 7 даль была плитками на процессоре (far_terrain.gd, удалён).
## Уровни: 0 — клетка 2 м, ±512 м; 1 — 8 м, ±2048 м; 2 — 32 м, ±10240 м; 3 — 128 м, ±32768 м (этап 12, шаг 3).
## Край уровня 3 лежит за горизонтом самого высокого пика (≈30 км при радиусе земли 300 км).
## Высота, полог, цвета уровня и гладь рек и озёр — в пяти текстурах (по кругу: узел сетки с глобальным номером клетки gc
## лежит в текселе gc mod tex_size), их заполняет видеокарта (gpu_terrain.gd, вход «сетка») на главном
## устройстве отрисовки; при сдвиге считаются только новые узлы (полоса на краю), остальные остаются.
## Сетка уровня — куски одного меша, сдвигаются вместе с центром; вершина читает свой узел из текстуры
## (shaders/far_ring.gdshader).
## Центр уровня — по сетке клетки уровня покрупнее (0 — по 8 м, 1 — по 32 м, 2 и 3 — по 128 м): край квадрата лежит на
## линиях сетки уровня покрупнее, у края высота плавно переходит к его поверхности — стык без щели и без юбок.
## Уровень покрупнее внутри квадрата помельче не рисуется (вершины стянуты, пиксели отброшены), кроме
## полосы в полклетки у края — она закрывает щели в пиксель на стыке.
## Уровень 0 под ближними чанками: дырка-круг hole_radius (шейдер) и опускание на sink_m в полосе перекрытия.
## Гладь рек и озёр вдали (этап 7.3 В2): та же сетка с материалом shaders/far_water.gdshader (вершина — на уровне
## воды из пятой текстуры), вырезки — те же. Рисуется не вся: кусок разбит на WATER_SUB² частей (MultiMesh на кусок),
## в нём только части, где вода может быть (set_fresh, этап 12, шаг 5).
## Пластинки деревьев (far_ring_trees.gd) ставит видеокарта по тем же текстурам; их материал, меш
## и атлас картинок пород (tree_impostor_baker.gd) — здесь.
## Большой расчёт (старт, телепорт) — порциями по budget узлов за кадр; пока хоть один уровень
## не досчитан — кольца не рисуются.

const GpuTerrain := preload("res://scripts/world/gpu_terrain.gd")
const SHADER := preload("res://shaders/far_ring.gdshader")
const WATER_SHADER := preload("res://shaders/far_water.gdshader")
const FarRingTrees := preload("res://scripts/world/far_ring_trees.gd")
const TREE_SHADER := preload("res://shaders/tree_card.gdshader")
const FarTrees := preload("res://scripts/world/far_trees.gd")
const TreeBaker := preload("res://scripts/world/tree_impostor_baker.gd")

const CELLS : Array[float] = [2.0, 8.0, 32.0, 128.0]
const SIDE : Array[int] = [512, 512, 640, 512]   # клеток по стороне
const BLOCKS : Array[int] = [8, 8, 10, 8]        # кусков по стороне
const WATER_SUB : Array[int] = [2, 4, 4, 4]      # частей глади по стороне куска
const SNAP_M : Array[float] = [8.0, 32.0, 128.0, 128.0]  # центр — по этой сетке, м
const JUMP_STEPS := 2.0   # игрок дальше стольких шагов от центра уровня — телепорт: сдвигаются все сразу
const MORPH : Array[int] = [16, 16, 16, 0]       # полоса перехода к уровню покрупнее, клеток
## Уровней, на которых стоят пластинки деревьев (far_ring_trees.gd): дальше trees_far_m их нет.
const TREE_LEVELS := 3
## Рамка куска по высоте, м: рельеф и спуск круглой земли (earth.gdshaderinc) — в углу уровня 3 (46 км) 3500 м.
const BOX_FROM_M := -6000.0
const BOX_TO_M := 6000.0
## У края последнего уровня суша ложится к горизонту (earth.gdshaderinc, earth_rim): от и до, м от игрока.
const RIM_M := Vector2(27000.0, 31500.0)
## Маска ближних чанков для дальней глади: клеток по стороне (больше круга загрузки с запасом выгрузки).
const NEAR_MASK := 32

var world : Node3D
var sampler : TerrainSampler
var hole_radius : float = 0.0
var sink_m : float = 1.0
## Дальняя гладь уровня 0: ближе water_sink_from_m (м от игрока; ближние чанки с запасом выгрузки) — на настоящем
## уровне, вровень с ближней; опускание на sink_m набирается к water_sink_from_m + WATER_SINK_RAMP_M.
var water_sink_from_m : float = 0.0
const WATER_SINK_RAMP_M := 100.0
var canopy_fade_start : float = 0.0
var canopy_fade_end : float = 0.0
var budget : int = 16384                         # узлов на расчёт за кадр
## Дальние деревья-пластинки: вырастают от trees_near_m − trees_overlap_m − 30 до trees_near_m − trees_overlap_m,
## уменьшаются от trees_far_m − trees_fade_m до trees_far_m (м от камеры). Прореживание: дальше trees_thin_m
## каждое второе дерево (шахматкой) уходит за trees_thin_fade_m, оставшиеся раздаются (шейдер).
var trees_enabled : bool = true
var trees_near_m : float = 380.0
## Насколько ближе trees_near_m пластинки уже видны (заходят под гаснущий средний пояс, без пустой полосы).
var trees_overlap_m : float = 30.0
var trees_far_m : float = 3000.0
var trees_fade_m : float = 300.0
var trees_thin_m : float = 2000.0
var trees_thin_fade_m : float = 200.0
## Пластинки-картинки пород (атлас снимается при запуске); false или пока атлас не готов — фигуры.
var trees_images : bool = true


## Один уровень: сетка, текстуры, что посчитано.
class Level:
	var index : int
	var cell : float
	var cells : int
	var blocks : int
	var tex_size : int
	var material : ShaderMaterial
	var water_material : ShaderMaterial   # гладь рек и озёр (far_water.gdshader, этап 7.3 В2)
	var node : Node3D
	var parts : Array[MeshInstance3D] = []
	var water_parts : Array[MultiMeshInstance3D] = []
	var water_bits := PackedInt32Array()   # по куску: какие части глади показаны
	var wet_bits := PackedInt32Array()     # по куску: в каких вода может быть (при углу сетки wet_origin)
	var wet_origin := Vector2i(1 << 30, 0)
	var tex_rids : Array[RID] = []
	var textures : Array[Texture2DRD] = []
	var has_center : bool = false
	var center := Vector2.INF
	var origin := Vector2i.ZERO        # глобальный номер клетки угла сетки
	var collapse := Rect2i()
	var parts_origin := Vector2i(1 << 30, 0)   # при каких угле и вырезке обновлены куски
	var parts_collapse := Rect2i()
	# Расчёт: нужный прямоугольник узлов (с каймой 1); посчитано — known и строки target до row.
	var target := Rect2i()
	var known := Rect2i()
	var row : int = 0

	func done() -> bool:
		return target.has_area() and row >= target.size.y

	## Квадрат уровня в номерах клеток уровня (без каймы).
	func square() -> Rect2i:
		return Rect2i(origin, Vector2i(cells, cells))

	## Узлы, посчитанные к этому моменту, — прямоугольник (наибольший из двух известных).
	func valid_rect() -> Rect2i:
		var rows := Rect2i(target.position, Vector2i(target.size.x, row))
		return rows if rows.get_area() >= known.get_area() else known


var _levels : Array[Level] = []
var _gt : GpuTerrain = null
var _gpu_ok : bool = false            # шейдер и текстуры созданы (в потоке отрисовки)
var _error : String = ""
var _bound : bool = false             # текстуры отданы материалам
var _root : Node3D = null             # контейнер (не MeshInstance3D — загрузчик чанков его не трогает)
var _shown : bool = true
var _visible : bool = false
var _dispatched : int = 0             # узлов отправлено на расчёт (замер)
var _setup_ms : float = 0.0
var _fill_t0 : int = 0                # начало большого расчёта, мкс
var _fill_frames : int = 0
var _cards : FarRingTrees = null      # пластинки деревьев на видеокарте
var _species_w := PackedFloat32Array()
var _species : int = 0
var _trees : FarTrees.TreeSet = null
var _tree_material : ShaderMaterial = null
var _card_mesh : Mesh = null
var _baker : RefCounted = null          # съёмка атласа картинок пород (tree_impostor_baker.gd)
var _atlas_set : bool = false           # атлас отдан материалу
var _carve_bytes := PackedByteArray()   # прорез русел для видеокарты (river_carve.gd gpu_bytes)
var _water_bytes := PackedByteArray()   # вода рек (river_water.gd gpu_bytes)
var _lake_bytes := PackedByteArray()    # озёра (lake_map.gd gpu_bytes)
var _sea_tex : ImageTexture = null      # маска моря для глади (там воду рисует океан)
var _fresh := PackedInt32Array()        # где может быть река или озеро: world_water.gd fresh_sum
var _fresh_n : int = 0                  # клеток по стороне мира и клетка, м
var _fresh_m : float = 64.0
var _near_img : Image = null            # ближние чанки в сцене (там гладь своя): по байту на чанк
var _near_tex : ImageTexture = null
var _near_version : int = -1
var _near_at := Vector2i(1 << 30, 0)   # угол маски (номер чанка)
var _near_chunk_m : float = 16.0


## Материалы, меши, затем шейдер и текстуры — в потоке отрисовки.
func setup() -> void:
	_root = Node3D.new()
	_root.name = "FarRingRoot"
	world.add_child(_root)
	for i in CELLS.size():
		var lv := Level.new()
		lv.index = i
		lv.cell = CELLS[i]
		lv.cells = SIDE[i]
		lv.blocks = BLOCKS[i]
		lv.tex_size = lv.cells + 3
		var m := ShaderMaterial.new()
		m.shader = SHADER
		m.set_shader_parameter("tex_size", lv.tex_size)
		m.set_shader_parameter("cell_m", lv.cell)
		m.set_shader_parameter("sink_m", sink_m if i == 0 else 0.0)
		m.set_shader_parameter("hole_radius", hole_radius if i == 0 else 0.0)
		m.set_shader_parameter("micro_k", 1.0 if i == 0 else 0.0)
		m.set_shader_parameter("morph_band", MORPH[i])
		var px := sampler.pixel_edge_params()   # граница в пикселе (снег, скалы) — как у ближних чанков
		for key: String in px:
			m.set_shader_parameter(key, px[key])
		if i + 1 < CELLS.size():
			m.set_shader_parameter("outer_tex_size", SIDE[i + 1] + 3)
			m.set_shader_parameter("outer_cell_m", CELLS[i + 1])
		m.set_shader_parameter("rim_m", RIM_M if i == CELLS.size() - 1 else Vector2.ZERO)
		lv.material = m
		var wm := ShaderMaterial.new()
		wm.shader = WATER_SHADER
		wm.set_shader_parameter("tex_size", lv.tex_size)
		wm.set_shader_parameter("cell_m", lv.cell)
		wm.set_shader_parameter("micro_k", 1.0 if i == 0 else 0.0)
		wm.set_shader_parameter("sink_m", sink_m if i == 0 else 0.0)
		wm.set_shader_parameter("bed_sink_m", sink_m if i == 0 else 0.0)   # земля под ним опущена так же
		wm.set_shader_parameter("sink_from", water_sink_from_m if i == 0 else 0.0)
		wm.set_shader_parameter("sink_to", water_sink_from_m + WATER_SINK_RAMP_M if i == 0 else 0.0)
		wm.set_shader_parameter("hole_radius", hole_radius if i == 0 else 0.0)
		wm.set_shader_parameter("morph_band", MORPH[i])
		if i + 1 < CELLS.size():
			wm.set_shader_parameter("outer_tex_size", SIDE[i + 1] + 3)
			wm.set_shader_parameter("outer_cell_m", CELLS[i + 1])
		wm.set_shader_parameter("flat_shore", CELLS[i] >= 32.0)
		wm.set_shader_parameter("rim_m", RIM_M if i == CELLS.size() - 1 else Vector2.ZERO)
		lv.water_material = wm
		# Сетка — blocks × blocks одинаковых кусков (один меш): невидимые камере отсекаются, а куски
		# целиком под уровнем помельче прячутся (_update_parts).
		@warning_ignore("integer_division")
		var bc := lv.cells / lv.blocks
		var side := bc * lv.cell
		var plane := PlaneMesh.new()
		plane.size = Vector2(side, side)
		plane.subdivide_width = bc - 1
		plane.subdivide_depth = bc - 1
		plane.center_offset = Vector3(side * 0.5, 0.0, side * 0.5)   # вершины от 0 до side
		plane.custom_aabb = AABB(Vector3(0.0, BOX_FROM_M, 0.0), Vector3(side, BOX_TO_M - BOX_FROM_M, side))
		var sub := side / WATER_SUB[i]
		var water_plane := PlaneMesh.new()
		water_plane.size = Vector2(sub, sub)
		@warning_ignore("integer_division")
		water_plane.subdivide_width = bc / WATER_SUB[i] - 1
		water_plane.subdivide_depth = water_plane.subdivide_width
		water_plane.center_offset = Vector3(sub * 0.5, 0.0, sub * 0.5)
		lv.node = Node3D.new()
		lv.node.name = "FarRing%d" % i
		lv.node.visible = false
		for bz in lv.blocks:
			for bx in lv.blocks:
				var b := MeshInstance3D.new()
				b.mesh = plane
				b.material_override = m
				b.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				b.position = Vector3(bx * side, 0.0, bz * side)
				lv.node.add_child(b)
				lv.parts.append(b)
				var mm := MultiMesh.new()
				mm.transform_format = MultiMesh.TRANSFORM_3D
				mm.mesh = water_plane
				mm.custom_aabb = plane.custom_aabb
				mm.instance_count = WATER_SUB[i] * WATER_SUB[i]
				mm.visible_instance_count = 0
				var w := MultiMeshInstance3D.new()
				w.multimesh = mm
				w.visible = false
				w.material_override = wm
				w.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				w.position = b.position
				lv.node.add_child(w)
				lv.water_parts.append(w)
				lv.water_bits.append(0)
				lv.wet_bits.append(0)
		_root.add_child(lv.node)
		_levels.append(lv)
	if trees_enabled:
		_setup_trees()
	RenderingServer.call_on_render_thread(_rt_setup)


## Породы, материал и меш пластинок, запуск съёмки атласа (съёмка даёт рывок — пусть он придётся
## на ожидание ближнего круга: мир зовёт setup() сразу при старте). Без пород — без пластинок.
func _setup_trees() -> void:
	_trees = FarTrees.make_tree_set(sampler.biomes)
	var sc := _trees.count()
	if sc == 0:
		return
	_species_w = _trees.biome_w
	_species = sc
	_tree_material = ShaderMaterial.new()
	_tree_material.shader = TREE_SHADER
	_tree_material.set_shader_parameter("sink", FarTrees.SINK)
	var frames := PackedVector3Array()
	frames.resize(FarTrees.MAX_SPECIES)
	for i in range(mini(sc, FarTrees.MAX_SPECIES)):
		frames[i] = _trees.frame[i]
	_tree_material.set_shader_parameter("species_count", sc)
	_tree_material.set_shader_parameter("conifer_mask", _trees.conifer_mask())
	_tree_material.set_shader_parameter("sp_frame", frames)
	_card_mesh = FarTrees.make_card_mesh()
	_cards = FarRingTrees.new()
	_cards.world = world
	_cards.material = _tree_material
	_cards.mesh = _card_mesh
	_cards.setup(_trees)
	if DisplayServer.get_name() != "headless":
		_baker = TreeBaker.new()
		_baker.call("start", world, _trees.items, _trees.scale)


func _rt_setup() -> void:
	var t0 := Time.get_ticks_usec()
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		_error = "нет устройства отрисовки"
		return
	_gt = GpuTerrain.new()
	var err := _gt.setup(sampler, rd, GpuTerrain.Mode.GRID, _species_w, _species)
	if err != "":
		_error = err
		return
	_gt.set_carve(_carve_bytes)
	_gt.set_water(_water_bytes, _lake_bytes)
	# e — граница в пикселе (температура, крутизна); w — гладь рек и озёр (этап 7.3 В)
	var formats : Array[int] = [RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT,
			RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM, RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM,
			RenderingDevice.DATA_FORMAT_R32G32_SFLOAT, RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT,
			RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT]
	for lv in _levels:
		for f in formats:
			var tf := RDTextureFormat.new()
			tf.format = f as RenderingDevice.DataFormat
			tf.width = lv.tex_size
			tf.height = lv.tex_size
			tf.usage_bits = RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
			lv.tex_rids.append(rd.texture_create(tf, RDTextureView.new(), []))
	_setup_ms = (Time.get_ticks_usec() - t0) / 1000.0
	_gpu_ok = true


## Прорез русел (river_carve.gd; null — без прореза) и вода рек и озёр (river_water.gd, lake_map.gd; null — без воды):
## буферы видеокарте (в потоке отрисовки, по порядку с расчётами) и всё посчитанное — заново.
func set_carve(rc: RefCounted, rw: RefCounted = null, lm: RefCounted = null) -> void:
	_carve_bytes = rc.call("gpu_bytes") if rc != null else PackedByteArray()
	_water_bytes = rw.call("gpu_bytes") if rw != null else PackedByteArray()
	_lake_bytes = lm.call("gpu_bytes") if lm != null else PackedByteArray()
	RenderingServer.call_on_render_thread(_rt_set_carve)
	for lv in _levels:
		lv.known = Rect2i()
		lv.row = 0


## Маска моря (world_water.gd sea_mask; шаг сетки, м) и уровень моря: там воду рисует океан, а не гладь.
func set_sea(mask: Image, step: float, sea_level: float) -> void:
	_sea_tex = ImageTexture.create_from_image(mask) if mask != null else null
	for lv in _levels:
		var wm := lv.water_material
		wm.set_shader_parameter("sea_mask", _sea_tex)
		wm.set_shader_parameter("sea_mask_span_m", step * mask.get_width() if mask != null else 64000.0)
		wm.set_shader_parameter("sea_level", sea_level)
		lv.material.set_shader_parameter("sea_mask", _sea_tex)
		lv.material.set_shader_parameter("sea_mask_span_m", step * mask.get_width() if mask != null else 64000.0)


## Где может быть гладь рек и озёр (world_water.gd fresh_sum, n × n клеток по step м): остальные части глади не рисуются.
func set_fresh(sum: PackedInt32Array, n: int, step: float) -> void:
	_fresh = sum
	_fresh_n = n
	_fresh_m = step
	for lv in _levels:
		lv.wet_origin = Vector2i(1 << 30, 0)
		if lv.has_center:
			_update_parts(lv)


## Ближние чанки в сцене (номера чанков; chunk_m — сторона чанка, м; version — меняется при каждом изменении
## набора): там дальняя гладь не рисуется. Маска — NEAR_MASK² вокруг center; чанки вне неё не учитываются.
func set_near_chunks(chunks: Array, center: Vector2i, chunk_m: float, version: int) -> void:
	var origin := _near_origin(center)
	_near_version = version
	_near_at = origin
	if _near_img == null:
		_near_img = Image.create_empty(NEAR_MASK, NEAR_MASK, false, Image.FORMAT_R8)
	_near_img.fill(Color(0, 0, 0))
	for c: Vector2i in chunks:
		var m := c - origin
		if m.x >= 0 and m.y >= 0 and m.x < NEAR_MASK and m.y < NEAR_MASK:
			_near_img.set_pixel(m.x, m.y, Color(1, 0, 0))
	if _near_tex == null:
		_near_tex = ImageTexture.create_from_image(_near_img)
	else:
		_near_tex.update(_near_img)
	_near_chunk_m = chunk_m
	for lv in _levels:
		apply_near_mask(lv.water_material)


## Маска ближних чанков — в материал глади (дальней или ближней: fresh_water.gdshaderinc).
func apply_near_mask(wm: ShaderMaterial) -> void:
	if _near_tex == null:
		return
	wm.set_shader_parameter("near_mask", _near_tex)
	wm.set_shader_parameter("near_mask_origin", _near_at)
	wm.set_shader_parameter("near_mask_size", NEAR_MASK)
	wm.set_shader_parameter("chunk_m", _near_chunk_m)


## Нужно ли заново собрать маску ближних чанков (набор изменился или сдвинулся центр).
func near_mask_stale(center: Vector2i, version: int) -> bool:
	return _levels.size() > 0 and (version != _near_version or _near_origin(center) != _near_at)


func _near_origin(center: Vector2i) -> Vector2i:
	@warning_ignore("integer_division")
	return center - Vector2i.ONE * (NEAR_MASK / 2)


func _rt_set_carve() -> void:
	if _gt != null and _gpu_ok:
		_gt.set_carve(_carve_bytes)
		_gt.set_water(_water_bytes, _lake_bytes)


## Позиция игрока: локальные координаты мира (центры сеток) и мировые (дырка, исчезание полога).
func set_center(local_xz: Vector2, player_global: Vector3) -> void:
	if _levels.is_empty():
		return
	var wo := world.global_position
	for lv in _levels:
		var m := lv.material
		m.set_shader_parameter("hole_center", player_global)
		m.set_shader_parameter("world_offset", wo)
		lv.water_material.set_shader_parameter("hole_center", player_global)
		lv.water_material.set_shader_parameter("world_offset", wo)
		m.set_shader_parameter("canopy_fade_start", canopy_fade_start)
		m.set_shader_parameter("canopy_fade_end", canopy_fade_end)
		# Где стоят пластинки деревьев, лес на земле не красим (цвет полога возвращается за их дальним краем).
		m.set_shader_parameter("tint_from", trees_far_m - trees_fade_m if _tree_material != null else 0.0)
		m.set_shader_parameter("tint_full", trees_far_m if _tree_material != null else 0.0)
	_levels[0].material.set_shader_parameter("hole_radius", hole_radius)
	_levels[0].water_material.set_shader_parameter("hole_radius", hole_radius)
	if _tree_material != null:
		var tm := _tree_material
		tm.set_shader_parameter("near_start", trees_near_m - trees_overlap_m - 30.0)
		tm.set_shader_parameter("near_end", trees_near_m - trees_overlap_m)
		tm.set_shader_parameter("canopy_fade_start", canopy_fade_start)
		tm.set_shader_parameter("canopy_fade_end", canopy_fade_end)
		tm.set_shader_parameter("hole_center", player_global)
		tm.set_shader_parameter("far_start", trees_far_m - trees_fade_m)
		tm.set_shader_parameter("far_end", trees_far_m)
		tm.set_shader_parameter("thin_start", trees_thin_m)
		tm.set_shader_parameter("thin_end", trees_thin_m + trees_thin_fade_m)
		tm.set_shader_parameter("use_images", trees_images and _atlas_set)
	# На ходу сдвигается не больше одного уровня за кадр — самый отставший (в долях своего шага): уровни и так
	# стоят не ровно друг под другом, лишние кадры на старом месте не видны. Старт и телепорт — все сразу.
	var all := false
	var worst := -1
	var worst_k := 0.0
	for i in _levels.size():
		var lv := _levels[i]
		if not lv.has_center:
			all = true
			break
		if (local_xz / SNAP_M[i]).round() * SNAP_M[i] == lv.center:
			continue
		var d := (local_xz - lv.center).abs()
		var k := maxf(d.x, d.y) / SNAP_M[i]
		if k > JUMP_STEPS:
			all = true
			break
		if k > worst_k:
			worst_k = k
			worst = i
	for i in _levels.size():
		if not all and i != worst:
			continue
		var lv := _levels[i]
		var c := (local_xz / SNAP_M[i]).round() * SNAP_M[i]
		if lv.has_center and c == lv.center:
			continue
		lv.has_center = true
		lv.center = c
		var half := lv.cells * lv.cell * 0.5
		lv.origin = Vector2i(((c - Vector2(half, half)) / lv.cell).round())
		lv.node.position = Vector3(lv.origin.x * lv.cell, 0.0, lv.origin.y * lv.cell)
		var r := lv.square()
		lv.material.set_shader_parameter("ring_cells", Vector4i(r.position.x, r.position.y, r.end.x, r.end.y))
		lv.water_material.set_shader_parameter("ring_cells", Vector4i(r.position.x, r.position.y, r.end.x, r.end.y))
		_retarget(lv, Rect2i(lv.origin - Vector2i.ONE, Vector2i.ONE * lv.tex_size))
	_update_holes(wo)


## Квадрат помельче → вырезка в уровне покрупнее (номера его клеток и мировые xz — каждый кадр:
## при переносе нуля сцены мировые меняются без сдвига колец).
func _update_holes(wo: Vector3) -> void:
	for i in range(1, _levels.size()):
		var lv := _levels[i]
		var inner := _levels[i - 1]
		var k := int(round(lv.cell / inner.cell))
		var sq := inner.square()
		@warning_ignore("integer_division")
		var lo := sq.position / k        # край помельче — на линиях сетки покрупнее (делится нацело)
		@warning_ignore("integer_division")
		var hi := sq.end / k
		# Покрупнее заходит под край помельче на полклетки (там поверхности почти совпадают — переход),
		# иначе на стыке точно впритык видны щели в пиксель. Вершины стянуты на клетку глубже.
		var col := Rect2i(lo + Vector2i.ONE, hi - lo - Vector2i(2, 2))
		if col != lv.collapse:
			lv.collapse = col
			var cc := Vector4i(col.position.x, col.position.y, col.end.x, col.end.y)
			lv.material.set_shader_parameter("collapse_cells", cc)
			lv.water_material.set_shader_parameter("collapse_cells", cc)
		var a := (Vector2(lo) + Vector2(0.5, 0.5)) * lv.cell
		var b := (Vector2(hi) - Vector2(0.5, 0.5)) * lv.cell
		var hr := Vector4(a.x + wo.x, a.y + wo.z, b.x + wo.x, b.y + wo.z)
		lv.material.set_shader_parameter("hole_rect", hr)
		lv.water_material.set_shader_parameter("hole_rect", hr)
	# Куски зависят только от места уровня и его вырезки — остальные уровни не трогаем.
	for lv in _levels:
		if lv.parts_origin != lv.origin or lv.parts_collapse != lv.collapse:
			_update_parts(lv)


## Новый нужный прямоугольник узлов: посчитанное внутри него остаётся, остальное — по строкам в process().
func _retarget(lv: Level, want: Rect2i) -> void:
	var have := lv.valid_rect() if lv.target.has_area() else Rect2i()
	lv.known = have.intersection(want) if have.has_area() else Rect2i()
	lv.target = want
	lv.row = 0


## Куски, все вершины которых строго внутри collapse (стянуты, не видны), — не рисовать; гладь — и там, где воды нет.
func _update_parts(lv: Level) -> void:
	lv.parts_origin = lv.origin
	lv.parts_collapse = lv.collapse
	@warning_ignore("integer_division")
	var bc := lv.cells / lv.blocks
	if lv.wet_origin != lv.origin:
		lv.wet_origin = lv.origin
		for i in lv.parts.size():
			@warning_ignore("integer_division")
			lv.wet_bits[i] = _wet_bits(lv, lv.origin + Vector2i(i % lv.blocks, i / lv.blocks) * bc, bc)
	for i in lv.parts.size():
		@warning_ignore("integer_division")
		var lo := lv.origin + Vector2i(i % lv.blocks, i / lv.blocks) * bc
		var inside := _collapsed(lv, lo, bc)
		lv.parts[i].visible = not inside
		var bits := 0 if inside else lv.wet_bits[i]
		if bits != 0 and lv.collapse.intersects(Rect2i(lo, Vector2i(bc, bc))):
			var k := WATER_SUB[lv.index]
			@warning_ignore("integer_division")
			var sc := bc / k
			for s in k * k:
				@warning_ignore("integer_division")
				if (bits >> s) & 1 == 1 and _collapsed(lv, lo + Vector2i(s % k, s / k) * sc, sc):
					bits &= ~(1 << s)
		_update_water(lv, i, bits)


func _collapsed(lv: Level, lo: Vector2i, size: int) -> bool:
	var c := lv.collapse
	return lo.x > c.position.x and lo.y > c.position.y and lo.x + size < c.end.x and lo.y + size < c.end.y


## Части глади куска (угол — клетка lo, сторона bc клеток), где вода может быть, — по биту на часть. Сперва четверти.
func _wet_bits(lv: Level, lo: Vector2i, bc: int) -> int:
	if not _is_wet(lv, lo, bc):
		return 0
	var k := WATER_SUB[lv.index]
	@warning_ignore("integer_division")
	var sc := bc / k
	@warning_ignore("integer_division")
	var half := k / 2
	var bits := 0
	for q in 4:
		@warning_ignore("integer_division")
		var from := Vector2i(q % 2, q / 2) * half
		if not _is_wet(lv, lo + from * sc, half * sc):
			continue
		for s in half * half:
			@warning_ignore("integer_division")
			var at := from + Vector2i(s % half, s / half)
			if half == 1 or _is_wet(lv, lo + at * sc, sc):
				bits |= 1 << (at.y * k + at.x)
	return bits


## Есть ли «мокрые» клетки в квадрате (разность сумм по углам). Запас в клетку — сухой узел берёт уровень соседа
## (flat_shore в far_water.gdshader). Зовётся сотни раз на сдвиг кольца — поэтому без лишних вызовов.
func _is_wet(lv: Level, lo: Vector2i, size: int) -> bool:
	if _fresh.is_empty():
		return false
	var k := lv.cell / _fresh_m
	var x0 := maxi(floori((lo.x - 1) * k), 0)
	var y0 := maxi(floori((lo.y - 1) * k), 0)
	var x1 := mini(floori((lo.x + size + 1) * k) + 1, _fresh_n)
	var y1 := mini(floori((lo.y + size + 1) * k) + 1, _fresh_n)
	if x0 >= x1 or y0 >= y1:
		return false
	var w := _fresh_n + 1
	return _fresh[y1 * w + x1] - _fresh[y0 * w + x1] - _fresh[y1 * w + x0] + _fresh[y0 * w + x0] > 0


func _update_water(lv: Level, i: int, bits: int) -> void:
	if bits == lv.water_bits[i]:
		return
	lv.water_bits[i] = bits
	var part := lv.water_parts[i]
	part.visible = bits != 0
	if bits == 0:
		return
	var k := WATER_SUB[lv.index]
	@warning_ignore("integer_division")
	var sub := lv.cells / lv.blocks * lv.cell / k
	var at := 0
	for s in k * k:
		if (bits >> s) & 1 == 1:
			@warning_ignore("integer_division")
			part.multimesh.set_instance_transform(at, Transform3D(Basis.IDENTITY, Vector3(s % k, 0.0, s / k) * sub))
			at += 1
	part.multimesh.visible_instance_count = at


## Каждый кадр: отдать текстуры материалам (один раз), посчитать до budget узлов, показать или спрятать.
func process() -> void:
	if _baker != null and not _atlas_set:
		_baker.call("process")
		if bool(_baker.call("is_done")):
			_tree_material.set_shader_parameter("atlas_albedo", _baker.get("albedo"))
			_tree_material.set_shader_parameter("atlas_normal", _baker.get("normal"))
			_atlas_set = true
	if _error != "":
		push_error("Дальнее кольцо: " + _error)
		_error = ""
		return
	if not _gpu_ok:
		return
	if not _bound:
		_bind()
	var left := budget
	for lv in _levels:
		if not lv.target.has_area() or lv.done():
			continue
		if _fill_t0 == 0 and _remaining(lv) > budget:
			_fill_t0 = Time.get_ticks_usec()
			_fill_frames = 0
		left = _fill(lv, left)
	var all_done := true
	for lv in _levels:
		all_done = all_done and lv.done()
	if _fill_t0 != 0:
		_fill_frames += 1
		if all_done:
			print("Дальнее кольцо: большой расчёт за %d кадров, %.0f мс" % [_fill_frames,
					(Time.get_ticks_usec() - _fill_t0) / 1000.0])
			_fill_t0 = 0
	_set_visible(all_done and _shown)
	if _cards != null:
		_cards.near_start = trees_near_m - trees_overlap_m - 30.0
		_cards.far_end = trees_far_m
		_cards.thin_end = trees_thin_m + trees_thin_fade_m
		var info : Array = []
		for lv in _levels:
			info.append([lv.origin, lv.cells, lv.tex_size, lv.cell])
		_cards.update(_visible, info)


## Узлов осталось посчитать (оценка по строкам).
func _remaining(lv: Level) -> int:
	var n := 0
	for y in range(lv.row, lv.target.size.y):
		n += _row_work(lv, y)
	return n


func _row_work(lv: Level, y: int) -> int:
	var gy := lv.target.position.y + y
	if gy >= lv.known.position.y and gy < lv.known.end.y:
		return lv.target.size.x - lv.known.size.x
	return lv.target.size.x


## Строки уровня, пока хватает бюджета (хотя бы одна строка); вернуть остаток бюджета.
func _fill(lv: Level, left: int) -> int:
	if left <= 0:
		return 0
	var from := lv.row
	var work := 0
	while lv.row < lv.target.size.y:
		var w := _row_work(lv, lv.row)
		if work > 0 and work + w > left:
			break
		work += w
		lv.row += 1
	if work == 0:
		return left
	var band := Rect2i(lv.target.position + Vector2i(0, from), Vector2i(lv.target.size.x, lv.row - from))
	var skip := lv.known.intersection(band) if lv.known.has_area() else Rect2i()
	_dispatched += work
	RenderingServer.call_on_render_thread(_gt.grid_dispatch.bind(lv.tex_rids[0], lv.tex_rids[1],
			lv.tex_rids[2], lv.tex_rids[3], lv.tex_rids[4], lv.tex_rids[5], lv.tex_size, lv.cell, band.position, band.size, skip,
			lv.index > 0))
	return left - work


func _bind() -> void:
	var names : Array[String] = ["h_tex", "g_tex", "c_tex", "e_tex"]
	var outer_names : Array[String] = ["oh_tex", "og_tex", "oc_tex", "oe_tex"]
	for i in _levels.size():
		var lv := _levels[i]
		for t in names.size():
			var tex := Texture2DRD.new()
			tex.texture_rd_rid = lv.tex_rids[t]
			lv.textures.append(tex)
			lv.material.set_shader_parameter(names[t], tex)
			if i > 0:
				_levels[i - 1].material.set_shader_parameter(outer_names[t], tex)
		var wt := Texture2DRD.new()   # гладь (пятая текстура)
		wt.texture_rd_rid = lv.tex_rids[4]
		lv.textures.append(wt)
		var rt := Texture2DRD.new()   # линии рек (шестая текстура)
		rt.texture_rd_rid = lv.tex_rids[5]
		lv.textures.append(rt)
		lv.material.set_shader_parameter("r_tex", rt)
		lv.material.set_shader_parameter("river_line_on", 1.0 if i > 0 else 0.5)
		lv.water_material.set_shader_parameter("h_tex", lv.textures[0])
		lv.water_material.set_shader_parameter("w_tex", wt)
		if i > 0:
			_levels[i - 1].water_material.set_shader_parameter("ow_tex", wt)
	if _cards != null:
		_cards.bind(_levels.slice(0, TREE_LEVELS).map(func(l: Level) -> Array: return l.tex_rids.slice(0, 3)))   # пластинкам — h, g, c
	_bound = true
	print("Дальнее кольцо: шейдер %.0f мс, уровни %s" % [_setup_ms, ", ".join(_levels.map(
			func(l: Level) -> String: return "%d×%d по %.0f м" % [l.cells, l.cells, l.cell]))])


func _set_visible(on: bool) -> void:
	if on == _visible:
		return
	_visible = on
	for lv in _levels:
		lv.node.visible = on


func set_shown(on: bool) -> void:
	_shown = on
	if not on:
		_set_visible(false)


## Высоты ближнего уровня для воды (ocean_surface.gd): [текстура, tex_size, клетка м]; пусто — ещё не готово.
func near_heights() -> Array:
	if not _bound or _levels.is_empty() or _levels[0].textures.is_empty():
		return []
	var lv := _levels[0]
	return [lv.textures[0], lv.tex_size, lv.cell]


## Половина стороны самого дальнего уровня, м, с запасом на разницу его центра и игрока: до сюда — море.
static func reach_m() -> float:
	return SIDE[-1] * CELLS[-1] * 0.5 - SNAP_M[-1] * 0.5 - 8.0


func is_ready() -> bool:
	if not _bound or _levels.is_empty():
		return false
	for lv in _levels:
		if not lv.done():
			return false
	return true


func dispatched() -> int:
	return _dispatched


## Замер: пластинок в прошлом кадре (−1 — их нет). Ждёт видеокарту — только для проб.
func card_count() -> int:
	return _cards.last_count() if _cards != null else -1


## Отладка/замер: отсекать пластинки по взгляду камеры.
func set_cards_frustum_cull(on: bool) -> void:
	if _cards != null:
		_cards.frustum_cull = on


## Убрать узлы и всё на видеокарте (перед новой генерацией и при выходе).
func free_all() -> void:
	if _baker != null:
		_baker.call("wait")
		var vp : Object = _baker.get("_vp")   # съёмка не дошла до конца — убрать её окно
		if vp != null and is_instance_valid(vp):
			(vp as Node).queue_free()
		_baker = null
	if _cards != null:
		_cards.free_all()
		_cards = null
	if _root != null and is_instance_valid(_root):
		_root.queue_free()
	_root = null
	var rids : Array[RID] = []
	for lv in _levels:
		for t in lv.textures:
			t.texture_rd_rid = RID()
		rids.append_array(lv.tex_rids)
	_levels.clear()
	var gt := _gt
	_gt = null
	_gpu_ok = false
	_bound = false
	_visible = false
	RenderingServer.call_on_render_thread(func() -> void:
		var rd := RenderingServer.get_rendering_device()
		for r: RID in rids:
			if r.is_valid():
				rd.free_rid(r)
		if gt != null:
			gt.free_gpu())
