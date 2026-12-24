@tool
class_name ChunkBuilder
extends RefCounted
## Рельеф чанка: сетка высот и цветов, меш и форма коллизии.
## Готовится в основном потоке (поля + sampler с запечёнными кривыми), затем grid()/build_mesh()
## зовут из рабочих потоков — только чтение.

const RiverCarve := preload("res://scripts/world/river_carve.gd")
const FreshWaterMesh := preload("res://scripts/world/fresh_water_mesh.gd")
const WaterNear := preload("res://scripts/world/water_near.gd")

var sampler : TerrainSampler
var chunk_size : int = 16
var cell_size : float = 1.0
## Прорез русел (river_carve.gd, этап 7.2): высоты чанка опускаются по руслам до сетки, меша и коллизии;
## в русле травы нет. Задаёт мир, когда вода готова (до загрузки чанков); null — без прореза.
var carve : RiverCarve = null
## Гладь рек и озёр чанка (этап 7.3 Б1): поля задаёт мир вместе с прорезом; без них гладь не строится.
var fresh_water := FreshWaterMesh.new()
## Сырость у рек и озёр для биомов (water_near.gd, этап 7.4): поля задаёт мир вместе с прорезом; без них — 0.
var water_near := WaterNear.new()


## Сетка высот и цветов чанка c: (chunk_size+1)² точек, индекс xi * grid_size + zi.
## heights — финальные (высота + мелкий шум), raw_h — без мелкого шума (для уровня воды и края глубины рек), м; colors — цвет вершин;
## far_colors — цвет издали (TerrainSampler.far_color_from_weights), к нему земля переходит там, где кончается трава;
## grass_density — плотность травы 0…1, grass_top / grass_root — цвета травы (верхушка, корень),
## всё смешано по весам биомов (TerrainSampler.grass_from_weights).
## Для меша (граница в пикселе, BiomeData.pixel_edge): under_colors / under_far — цвет и цвет издали без
## слоёв с такой границей (их рисует шейдер поверх), edge — на вершину 2 числа: температура без высоты
## (TerrainSampler.temperature_base) и крутизна, °.
## river_in — «внутри русла» на точку (RiverCarve.cut_grid, > 0 — в русле), пусто — рек в чанке нет;
## в русле травы нет, все цвета — с галькой дна (RiverCarve.bed_mix).
## Чистая функция от координат (и прореза); её же проверяет тест детерминизма.
func grid(c: Vector2) -> Dictionary:
	var chunk_world_size := chunk_size * cell_size
	var chunk_noise_x := chunk_world_size * c.x
	var chunk_noise_z := chunk_world_size * c.y
	var grid_size := chunk_size + 1
	var heights : Array[float] = []
	var raw_h   : Array[float] = []
	var colors  : Array[Color] = []
	var far_colors : Array[Color] = []
	var grass_density : Array[float] = []
	var grass_top     : Array[Color] = []
	var grass_root    : Array[Color] = []
	var under_colors  : Array[Color] = []
	var under_far     : Array[Color] = []
	var edge := PackedFloat32Array()
	heights.resize(grid_size * grid_size)
	raw_h.resize(grid_size * grid_size)
	colors.resize(grid_size * grid_size)
	far_colors.resize(grid_size * grid_size)
	grass_density.resize(grid_size * grid_size)
	grass_top.resize(grid_size * grid_size)
	grass_root.resize(grid_size * grid_size)
	under_colors.resize(grid_size * grid_size)
	under_far.resize(grid_size * grid_size)
	edge.resize(grid_size * grid_size * 2)
	# Высоты с каймой в одну клетку: крутизна для выбора биома — по соседним точкам,
	# без пересчёта высоты (как в TerrainSampler.slope_deg, шаг — клетка).
	const border := 1
	var ext := grid_size + 2 * border
	var hx := PackedFloat64Array()
	hx.resize(ext * ext)
	for xi in range(-border, grid_size + border):
		for zi in range(-border, grid_size + border):
			var pos := Vector2(chunk_noise_x + xi * cell_size, chunk_noise_z + zi * cell_size)
			hx[(xi + border) * ext + zi + border] = sampler.height_m(pos)
	# Прорез русел — до крутизны и биомов: борта и дно получают свою крутизну и высоту.
	var river_in := PackedFloat32Array()
	var rock := PackedFloat32Array()   # скала у водопадов (RiverCascade.rock), 0…1
	rock.resize(grid_size * grid_size)
	if carve != null:
		var hz := PackedFloat32Array()   # cut_grid ждёт точки по строкам z
		hz.resize(ext * ext)
		for xi in ext:
			for zi in ext:
				hz[zi * ext + xi] = hx[xi * ext + zi]
		var cg := carve.cut_grid(chunk_noise_x - border * cell_size, chunk_noise_z - border * cell_size,
				ext, cell_size, hz)
		if not cg.is_empty():
			var nn := ext * ext
			for xi in ext:
				for zi in ext:
					hx[xi * ext + zi] -= cg[zi * ext + xi]
			river_in.resize(grid_size * grid_size)
			for xi in grid_size:
				for zi in grid_size:
					river_in[xi * grid_size + zi] = cg[nn + (zi + border) * ext + xi + border]
					rock[xi * grid_size + zi] = cg[nn * 2 + (zi + border) * ext + xi + border]
	for xi in range(grid_size):
		for zi in range(grid_size):
			var pos := Vector2(chunk_noise_x + xi * cell_size, chunk_noise_z + zi * cell_size)
			var k := (xi + border) * ext + zi + border
			var h   := hx[k]
			raw_h[xi * grid_size + zi]   = h
			heights[xi * grid_size + zi] = h + sampler.micro_height(pos)
			var dx := (hx[k + ext] - hx[k - ext]) / (2.0 * cell_size)
			var dz := (hx[k + 1] - hx[k - 1]) / (2.0 * cell_size)
			var slope := rad_to_deg(atan(sqrt(dx * dx + dz * dz)))
			var wet := water_near.wetness(pos.x, pos.y, h)
			var w := sampler.biome_weights(pos, h, slope, wet)
			colors[xi * grid_size + zi]  = sampler.color_from_weights(w)
			far_colors[xi * grid_size + zi] = sampler.far_color_from_weights(w)
			var u := sampler.under_weights(w, pos, h, slope, wet)
			under_colors[xi * grid_size + zi] = sampler.color_from_weights(u)
			under_far[xi * grid_size + zi] = sampler.far_color_from_weights(u)
			edge[(xi * grid_size + zi) * 2]     = sampler.temperature_base(pos)
			edge[(xi * grid_size + zi) * 2 + 1] = slope
			var g := sampler.grass_from_weights(w)
			grass_density[xi * grid_size + zi] = g[0] * (1.0 - rock[xi * grid_size + zi])
			if not river_in.is_empty() and river_in[xi * grid_size + zi] > 0.0:
				var r_in := river_in[xi * grid_size + zi]
				grass_density[xi * grid_size + zi] = 0.0
				colors[xi * grid_size + zi] = RiverCarve.bed_mix(colors[xi * grid_size + zi], r_in)
				far_colors[xi * grid_size + zi] = RiverCarve.bed_mix(far_colors[xi * grid_size + zi], r_in)
				under_colors[xi * grid_size + zi] = RiverCarve.bed_mix(under_colors[xi * grid_size + zi], r_in)
				under_far[xi * grid_size + zi] = RiverCarve.bed_mix(under_far[xi * grid_size + zi], r_in)
			grass_top[xi * grid_size + zi]     = Color(g[1], g[2], g[3])
			grass_root[xi * grid_size + zi]    = Color(g[4], g[5], g[6])
	return {"heights": heights, "raw_h": raw_h, "colors": colors, "far_colors": far_colors,
			"grass_density": grass_density, "grass_top": grass_top, "grass_root": grass_root,
			"under_colors": under_colors, "under_far": under_far, "edge": edge, "river_in": river_in, "rock": rock}


## Гладь рек и озёр чанка c по сетке из grid(): {"mesh": ArrayMesh в координатах чанка или null (воды нет),
## "edge": треугольники края глубины рек и озёр, "depth": глубина на точку сетки для травы (пусто — воды нет)}.
## Цвета сетки под водой здесь же получают дно (RiverCarve.wet_mix) — звать один раз и до build_mesh.
func build_water(c: Vector2, chunk_grid: Dictionary) -> Dictionary:
	if not fresh_water.enabled():
		return {"mesh": null, "edge": PackedVector3Array(), "depth": PackedFloat32Array()}
	var heights : Array[float] = chunk_grid["heights"]
	var raw_h : Array[float] = chunk_grid["raw_h"]
	var water := fresh_water.build(heights, raw_h, chunk_size, cell_size, c * chunk_size * cell_size)
	var depth : PackedFloat32Array = water["depth"]
	if not depth.is_empty():
		var share : PackedFloat32Array = water["share"]
		for key: String in ["colors", "far_colors", "under_colors", "under_far"]:
			var cols : Array[Color] = chunk_grid[key]
			for i in depth.size():
				cols[i] = RiverCarve.wet_mix(cols[i], depth[i], share[i])
	return water


## Меш и коллизия по сетке из grid(): {"mesh": ArrayMesh, "collision": ConcavePolygonShape3D}.
## Индексированный меш: (chunk_size+1)² вершин, chunk_size²×6 индексов —
## прямая сборка PackedArrays + ArrayMesh.add_surface_from_arrays() вместо SurfaceTool.
func build_mesh(chunk_grid: Dictionary) -> Dictionary:
	var heights : Array[float] = chunk_grid["heights"]
	var colors  : Array[Color] = chunk_grid["under_colors"]
	var far_colors : Array[Color] = chunk_grid["under_far"]
	var edge : PackedFloat32Array = chunk_grid["edge"]
	var rock : PackedFloat32Array = chunk_grid["rock"]
	var grid_size := chunk_size + 1
	var vert_count  := grid_size * grid_size
	var index_count := chunk_size * chunk_size * 6

	var verts         := PackedVector3Array()
	var vertex_colors := PackedColorArray()
	# Цвет издали и скала у водопадов (a) — в CUSTOM0 (RGBA8: 4 байта на вершину), читает shaders/terrain_chunk.gdshader.
	# Цвета — без слоёв с границей в пикселе; для неё в CUSTOM1 (RG_FLOAT): температура без высоты, крутизна.
	var far_bytes     := PackedByteArray()
	var ind_arr       := PackedInt32Array()
	# Накопитель ненормированных нормалей — суммируем со всех треугольников
	var normals_accum : Array[Vector3] = []

	verts.resize(vert_count)
	vertex_colors.resize(vert_count)
	far_bytes.resize(vert_count * 4)
	ind_arr.resize(index_count)
	normals_accum.resize(vert_count)

	for i in range(vert_count):
		normals_accum[i] = Vector3.ZERO

	# Заполняем позиции и цвета вершин
	for xi in range(grid_size):
		for zi in range(grid_size):
			var i := xi * grid_size + zi
			verts[i]         = Vector3(xi * cell_size, heights[i], zi * cell_size)
			vertex_colors[i] = colors[i]
			var fc := far_colors[i]
			far_bytes[i * 4]     = fc.r8
			far_bytes[i * 4 + 1] = fc.g8
			far_bytes[i * 4 + 2] = fc.b8
			far_bytes[i * 4 + 3] = roundi(rock[i] * 255.0)

	# Строим индексы и накапливаем взвешенные нормали
	var ind_idx := 0
	for x in range(chunk_size):
		for z in range(chunk_size):
			var i00 := x       * grid_size + z
			var i01 := x       * grid_size + (z + 1)
			var i10 := (x + 1) * grid_size + z
			var i11 := (x + 1) * grid_size + (z + 1)

			var p00 := verts[i00]
			var p01 := verts[i01]
			var p10 := verts[i10]
			var p11 := verts[i11]

			# Треугольник 1: i00 → i10 → i01
			var n1 := (p01 - p00).cross(p10 - p00)
			normals_accum[i00] += n1
			normals_accum[i10] += n1
			normals_accum[i01] += n1
			ind_arr[ind_idx]     = i00
			ind_arr[ind_idx + 1] = i10
			ind_arr[ind_idx + 2] = i01

			# Треугольник 2: i10 → i11 → i01
			var n2 := (p01 - p10).cross(p11 - p10)
			normals_accum[i10] += n2
			normals_accum[i11] += n2
			normals_accum[i01] += n2
			ind_arr[ind_idx + 3] = i10
			ind_arr[ind_idx + 4] = i11
			ind_arr[ind_idx + 5] = i01

			ind_idx += 6

	# Нормализуем накопленные нормали
	var normals_packed := PackedVector3Array()
	normals_packed.resize(vert_count)
	for i in range(vert_count):
		normals_packed[i] = normals_accum[i].normalized()

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals_packed
	arrays[Mesh.ARRAY_COLOR]  = vertex_colors
	arrays[Mesh.ARRAY_CUSTOM0] = far_bytes
	arrays[Mesh.ARRAY_CUSTOM1] = edge
	arrays[Mesh.ARRAY_INDEX]  = ind_arr

	var chunk_mesh := ArrayMesh.new()
	chunk_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {},
			Mesh.ARRAY_CUSTOM_RGBA8_UNORM << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT
			| Mesh.ARRAY_CUSTOM_RG_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM1_SHIFT)

	# Форма физической коллизии чанка (строится в фоновом потоке)
	var col_faces := PackedVector3Array()
	col_faces.resize(index_count)
	for i in range(index_count):
		col_faces[i] = verts[ind_arr[i]]
	var chunk_col_shape := ConcavePolygonShape3D.new()
	chunk_col_shape.set_faces(col_faces)

	return {"mesh": chunk_mesh, "collision": chunk_col_shape}
