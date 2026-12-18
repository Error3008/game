extends RefCounted
## Дальний вид (этап 6.2): кольца на видеокарте — по одной сетке на уровень — и деревья-пластинки на них.
## До шага 7 даль была плитками на процессоре (far_terrain.gd, удалён).
## Уровни: 0 — клетка 2 м, ±512 м; 1 — 8 м, ±2048 м; 2 — 32 м, ±10240 м.
## Высота, полог и цвета уровня — в трёх текстурах (по кругу: узел сетки с глобальным номером клетки gc
## лежит в текселе gc mod tex_size), их заполняет видеокарта (gpu_terrain.gd, вход «сетка») на главном
## устройстве отрисовки; при сдвиге считаются только новые узлы (полоса на краю), остальные остаются.
## Сетка уровня — куски одного меша, сдвигаются вместе с центром; вершина читает свой узел из текстуры
## (shaders/far_ring.gdshader).
## Центр уровня — по сетке клетки уровня покрупнее (0 — по 8 м, 1 и 2 — по 32 м): край квадрата лежит на
## линиях сетки уровня покрупнее, у края высота плавно переходит к его поверхности — стык без щели и без юбок.
## Уровень покрупнее внутри квадрата помельче не рисуется (вершины стянуты, пиксели отброшены), кроме
## полосы в полклетки у края — она закрывает щели в пиксель на стыке.
## Уровень 0 под ближними чанками: дырка-круг hole_radius (шейдер) и опускание на sink_m в полосе перекрытия.
## Пластинки деревьев (far_ring_trees.gd) ставит видеокарта по тем же текстурам; их материал, меш
## и атлас картинок пород (tree_impostor_baker.gd) — здесь.
## Большой расчёт (старт, телепорт) — порциями по budget узлов за кадр; пока хоть один уровень
## не досчитан — кольца не рисуются.

const GpuTerrain := preload("res://scripts/world/gpu_terrain.gd")
const SHADER := preload("res://shaders/far_ring.gdshader")
const FarRingTrees := preload("res://scripts/world/far_ring_trees.gd")
const TREE_SHADER := preload("res://shaders/tree_card.gdshader")
const FarTrees := preload("res://scripts/world/far_trees.gd")
const TreeBaker := preload("res://scripts/world/tree_impostor_baker.gd")

const CELLS : Array[float] = [2.0, 8.0, 32.0]
const SIDE : Array[int] = [512, 512, 640]        # клеток по стороне
const BLOCKS : Array[int] = [8, 8, 10]           # кусков по стороне
const SNAP_M : Array[float] = [8.0, 32.0, 32.0]  # центр — по этой сетке, м
const MORPH : Array[int] = [16, 16, 0]           # полоса перехода к уровню покрупнее, клеток

var world : Node3D
var sampler : TerrainSampler
var hole_radius : float = 0.0
var sink_m : float = 1.0
var canopy_fade_start : float = 0.0
var canopy_fade_end : float = 0.0
var budget : int = 16384                         # узлов на расчёт за кадр
## Дальние деревья-пластинки: вырастают от trees_near_m − trees_overlap_m − 30 до trees_near_m − trees_overlap_m,
## уменьшаются от trees_far_m − trees_fade_m до trees_far_m (м от камеры). Прореживание: дальше trees_thin_m
## каждое второе дерево (шахматкой) уходит за trees_thin_fade_m, оставшиеся раздаются (шейдер).
var trees_enabled : bool = true
var trees_near_m : float = 500.0
## Насколько ближе trees_near_m пластинки уже видны (заходят под гаснущий средний пояс, без пустой полосы).
var trees_overlap_m : float = 150.0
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
	var node : Node3D
	var parts : Array[MeshInstance3D] = []
	var tex_rids : Array[RID] = []
	var textures : Array[Texture2DRD] = []
	var has_center : bool = false
	var center := Vector2.INF
	var origin := Vector2i.ZERO        # глобальный номер клетки угла сетки
	var collapse := Rect2i()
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
		lv.material = m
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
		plane.custom_aabb = AABB(Vector3(0.0, -3000.0, 0.0), Vector3(side, 9000.0, side))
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
	var formats : Array[int] = [RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT,
			RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM, RenderingDevice.DATA_FORMAT_R8G8B8A8_UNORM,
			RenderingDevice.DATA_FORMAT_R32G32_SFLOAT]   # последняя — граница в пикселе (температура, крутизна)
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


## Прорез русел (river_carve.gd; null — без прореза): буфер видеокарте (в потоке отрисовки, по порядку
## с расчётами) и всё посчитанное — заново.
func set_carve(rc: RefCounted) -> void:
	_carve_bytes = rc.call("gpu_bytes") if rc != null else PackedByteArray()
	RenderingServer.call_on_render_thread(_rt_set_carve)
	for lv in _levels:
		lv.known = Rect2i()
		lv.row = 0


func _rt_set_carve() -> void:
	if _gt != null and _gpu_ok:
		_gt.set_carve(_carve_bytes)


## Позиция игрока: локальные координаты мира (центры сеток) и мировые (дырка, исчезание полога).
func set_center(local_xz: Vector2, player_global: Vector3) -> void:
	if _levels.is_empty():
		return
	var wo := world.global_position
	for lv in _levels:
		var m := lv.material
		m.set_shader_parameter("hole_center", player_global)
		m.set_shader_parameter("world_offset", wo)
		m.set_shader_parameter("canopy_fade_start", canopy_fade_start)
		m.set_shader_parameter("canopy_fade_end", canopy_fade_end)
		# Где стоят пластинки деревьев, лес на земле не красим (цвет полога возвращается за их дальним краем).
		m.set_shader_parameter("tint_from", trees_far_m - trees_fade_m if _tree_material != null else 0.0)
		m.set_shader_parameter("tint_full", trees_far_m if _tree_material != null else 0.0)
	_levels[0].material.set_shader_parameter("hole_radius", hole_radius)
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
	var moved := false
	for i in _levels.size():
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
		_retarget(lv, Rect2i(lv.origin - Vector2i.ONE, Vector2i.ONE * lv.tex_size))
		moved = true
	_update_holes(wo, moved)


## Квадрат помельче → вырезка в уровне покрупнее (номера его клеток и мировые xz — каждый кадр:
## при переносе нуля сцены мировые меняются без сдвига колец).
func _update_holes(wo: Vector3, moved: bool) -> void:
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
			lv.material.set_shader_parameter("collapse_cells", Vector4i(col.position.x, col.position.y,
					col.end.x, col.end.y))
		var a := (Vector2(lo) + Vector2(0.5, 0.5)) * lv.cell
		var b := (Vector2(hi) - Vector2(0.5, 0.5)) * lv.cell
		lv.material.set_shader_parameter("hole_rect", Vector4(a.x + wo.x, a.y + wo.z, b.x + wo.x, b.y + wo.z))
	if moved:
		for lv in _levels:
			_update_parts(lv)


## Новый нужный прямоугольник узлов: посчитанное внутри него остаётся, остальное — по строкам в process().
func _retarget(lv: Level, want: Rect2i) -> void:
	var have := lv.valid_rect() if lv.target.has_area() else Rect2i()
	lv.known = have.intersection(want) if have.has_area() else Rect2i()
	lv.target = want
	lv.row = 0


## Куски, все вершины которых строго внутри collapse (стянуты, не видны), — не рисовать.
func _update_parts(lv: Level) -> void:
	@warning_ignore("integer_division")
	var bc := lv.cells / lv.blocks
	for i in lv.parts.size():
		@warning_ignore("integer_division")
		var lo := lv.origin + Vector2i(i % lv.blocks, i / lv.blocks) * bc
		var hi := lo + Vector2i(bc, bc)
		var inside := lo.x > lv.collapse.position.x and lo.y > lv.collapse.position.y \
				and hi.x < lv.collapse.end.x and hi.y < lv.collapse.end.y
		lv.parts[i].visible = not inside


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
			lv.tex_rids[2], lv.tex_rids[3], lv.tex_size, lv.cell, band.position, band.size, skip))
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
	if _cards != null:
		_cards.bind(_levels.map(func(l: Level) -> Array: return l.tex_rids.slice(0, 3)))   # пластинкам — h, g, c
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
