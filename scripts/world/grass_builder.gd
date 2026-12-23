@tool
class_name GrassBuilder
extends RefCounted
## Трава чанка: текстура (высота, маска травы) и травинки (буфер MultiMesh).
## Готовится в основном потоке (setup — загрузка ресурсов), затем методы зовут из рабочих потоков.

const DEFAULT_MESH_PATH : String = "res://meshes/grass.res"
const DEFAULT_MATERIAL_PATH : String = "res://materials/grass_material.tres"

var chunk_size : int = 16
var cell_size : float = 1.0
var water_level : float = 0.0
## Трава не растёт, если земля выше глади рек и озёр меньше чем на столько, м (запас у кромки, шаг Б5).
const SHORE_M := 0.2
## Шаг сетки травинок (м)
var density_step : float = 0.5
## Максимальный уклон с травой (градусы)
var max_slope : float = 38.0
## Шаг пикселя текстуры травы (м)
var texture_step : float = 0.25
## Меш травинки и материал травы — после setup() не null (материал может быть null, если файла нет).
var mesh : Mesh
var material : ShaderMaterial


## Загрузка ресурсов в основном потоке (ResourceLoader из рабочих потоков не зовём).
func setup(source_mesh: Mesh, source_material: ShaderMaterial) -> void:
	mesh = source_mesh
	if mesh == null and ResourceLoader.exists(DEFAULT_MESH_PATH):
		mesh = load(DEFAULT_MESH_PATH)
	if mesh == null:
		var quad := QuadMesh.new()
		quad.size = Vector2(0.5, 0.6)
		mesh = quad
	material = source_material
	if material == null and ResourceLoader.exists(DEFAULT_MATERIAL_PATH):
		material = load(DEFAULT_MATERIAL_PATH)


## Текстура травы чанка c: R — высота, G — маска травы (вода, уклон, препятствия);
## и две текстуры цвета травы по сетке чанка (верхушка и корень, смешаны по биомам).
## heights_cache — финальные высоты (с мелким шумом), raw_h_cache — без мелкого шума (для уровня воды), м;
## top_cache / root_cache — цвета травы (ChunkBuilder.grid). Все кэши размером cache_gs², cache_gs = chunk_size + 1.
## Где травы в биоме нет (плотность 0), травинок нет совсем — см. blade_buffer.
## water_depth — уровень глади рек и озёр минус земля на точку той же сетки (FreshWaterMesh.build, "depth"),
## пусто — воды нет: травы нет там, где земля ниже глади или выше меньше чем на SHORE_M (шаг Б5).
func terrain_image(c : Vector2, local_obstacles : Array,
		heights_cache : Array[float], raw_h_cache : Array[float],
		top_cache : Array[Color], root_cache : Array[Color], cache_gs : int,
		water_depth : PackedFloat32Array = PackedFloat32Array()) -> Dictionary:
	var chunk_world_size := chunk_size * cell_size
	var chunk_world_min_x := c.x * chunk_world_size
	var chunk_world_min_z := c.y * chunk_world_size

	var step := maxf(0.05, texture_step)
	var tex_size := clampi(int(round(chunk_world_size / step)), 16, 256)
	# Картинка RGF собирается массивом: 2 float на точку (R — высота, G — маска), строка = py.
	var data := PackedFloat32Array()
	data.resize(tex_size * tex_size * 2)

	# Диапазон фактических высот рельефа чанка — нужен для плотного
	# custom_aabb травы (см. spawn_chunk)
	var min_h := INF
	var max_h := -INF

	# slope_step в локальных единицах чанка (0.5 м, как было раньше)
	var slope_step := 0.5

	# Клетка сетки и вес внутри неё для каждого столбца (строки — те же числа): в самой точке и на
	# ±slope_step (для уклона). Та же арифметика, что в _bilerp_cache, — результат совпадает до бита,
	# но клетка ищется 64 раза на чанк, а не на каждую выборку.
	var cell_c := PackedInt32Array()
	var t_c := PackedFloat64Array()
	var cell_p := PackedInt32Array()
	var t_p := PackedFloat64Array()
	var cell_m := PackedInt32Array()
	var t_m := PackedFloat64Array()
	cell_c.resize(tex_size)
	t_c.resize(tex_size)
	cell_p.resize(tex_size)
	t_p.resize(tex_size)
	cell_m.resize(tex_size)
	t_m.resize(tex_size)
	for i in range(tex_size):
		# Edge-aligned UV: первый пиксель строго на u=0.0, последний на u=1.0.
		# Устраняет half-texel смещение, из-за которого края чанка читали
		# шейдером смещённые высоты и маски.
		var local := float(i) / float(tex_size - 1) * chunk_world_size
		var f := local / cell_size
		var ci := clampi(floori(f), 0, cache_gs - 2)
		cell_c[i] = ci
		t_c[i] = clampf(f - float(ci), 0.0, 1.0)
		f = (local + slope_step) / cell_size
		ci = clampi(floori(f), 0, cache_gs - 2)
		cell_p[i] = ci
		t_p[i] = clampf(f - float(ci), 0.0, 1.0)
		f = (local - slope_step) / cell_size
		ci = clampi(floori(f), 0, cache_gs - 2)
		cell_m[i] = ci
		t_m[i] = clampf(f - float(ci), 0.0, 1.0)

	# 1. Заполняем рельеф и базовую маску уклона/воды.
	# Высоты — билинейная интерполяция кэша (как _bilerp_cache, расписана в цикле) — шумы здесь не вызываются.
	var lo := max_slope - 6.0
	var has_water := not water_depth.is_empty()
	for px in range(tex_size):
		var xi := cell_c[px] * cache_gs
		var tx := t_c[px]
		var xp := cell_p[px] * cache_gs
		var txp := t_p[px]
		var xm := cell_m[px] * cache_gs
		var txm := t_m[px]
		for py in range(tex_size):
			var zi := cell_c[py]
			var tz := t_c[py]
			# Финальная высота (с масштабом и микрорельефом)
			var world_y := lerpf(lerpf(heights_cache[xi + zi], heights_cache[xi + cache_gs + zi], tx),
					lerpf(heights_cache[xi + zi + 1], heights_cache[xi + cache_gs + zi + 1], tx), tz)
			# Высота без мелкого шума для проверки уровня воды
			var raw := lerpf(lerpf(raw_h_cache[xi + zi], raw_h_cache[xi + cache_gs + zi], tx),
					lerpf(raw_h_cache[xi + zi + 1], raw_h_cache[xi + cache_gs + zi + 1], tx), tz)

			if world_y < min_h:
				min_h = world_y
			if world_y > max_h:
				max_h = world_y

			var mask := 1.0
			var under_fresh := false
			if has_water:
				var d := lerpf(lerpf(water_depth[xi + zi], water_depth[xi + cache_gs + zi], tx),
						lerpf(water_depth[xi + zi + 1], water_depth[xi + cache_gs + zi + 1], tx), tz)
				under_fresh = d > -SHORE_M
			if raw <= water_level or under_fresh:
				mask = 0.0
			else:
				# Уклон через конечные разности (±slope_step по x и по z)
				var h_xp := lerpf(lerpf(heights_cache[xp + zi], heights_cache[xp + cache_gs + zi], txp),
						lerpf(heights_cache[xp + zi + 1], heights_cache[xp + cache_gs + zi + 1], txp), tz)
				var h_xm := lerpf(lerpf(heights_cache[xm + zi], heights_cache[xm + cache_gs + zi], txm),
						lerpf(heights_cache[xm + zi + 1], heights_cache[xm + cache_gs + zi + 1], txm), tz)
				var zp := cell_p[py]
				var tzp := t_p[py]
				var zm := cell_m[py]
				var tzm := t_m[py]
				var h_zp := lerpf(lerpf(heights_cache[xi + zp], heights_cache[xi + cache_gs + zp], tx),
						lerpf(heights_cache[xi + zp + 1], heights_cache[xi + cache_gs + zp + 1], tx), tzp)
				var h_zm := lerpf(lerpf(heights_cache[xi + zm], heights_cache[xi + cache_gs + zm], tx),
						lerpf(heights_cache[xi + zm + 1], heights_cache[xi + cache_gs + zm + 1], tx), tzm)
				var h_dx := (h_xp - h_xm) / (2.0 * slope_step)
				var h_dz := (h_zp - h_zm) / (2.0 * slope_step)
				var slope_deg := rad_to_deg(atan(sqrt(h_dx * h_dx + h_dz * h_dz)))
				mask = clampf(1.0 - smoothstep(lo, max_slope, slope_deg), 0.0, 1.0)

			var o := (py * tex_size + px) * 2
			data[o] = world_y
			data[o + 1] = mask

	# 2. Штампуем препятствия (деревья, валуны) в маску травы с плавным затуханием.
	# Координаты пикселей согласованы с edge-aligned UV (tex_size - 1), без half-texel сдвига.
	var tex_coord_scale := float(tex_size - 1) / chunk_world_size
	for obs in local_obstacles:
		var obs_x : float = obs.x
		var obs_z : float = obs.y
		var obs_radius : float = obs.z

		var center_px := (obs_x - chunk_world_min_x) * tex_coord_scale
		var center_py := (obs_z - chunk_world_min_z) * tex_coord_scale
		var r_px := obs_radius * tex_coord_scale

		var min_px := clampi(int(floor(center_px - r_px - 1.0)), 0, tex_size - 1)
		var max_px := clampi(int(ceil(center_px + r_px + 1.0)), 0, tex_size - 1)
		var min_py := clampi(int(floor(center_py - r_px - 1.0)), 0, tex_size - 1)
		var max_py := clampi(int(ceil(center_py + r_px + 1.0)), 0, tex_size - 1)

		var inner_r_px := r_px * 0.6

		for px in range(min_px, max_px + 1):
			for py in range(min_py, max_py + 1):
				var dx := float(px) - center_px
				var dy := float(py) - center_py
				var dist := sqrt(dx * dx + dy * dy)

				if dist < r_px:
					var fade := clampf((dist - inner_r_px) / maxf(0.001, r_px - inner_r_px), 0.0, 1.0)
					var o := (py * tex_size + px) * 2 + 1
					data[o] = data[o] * fade

	var img := Image.create_from_data(tex_size, tex_size, false, Image.FORMAT_RGF, data.to_byte_array())

	# 3. Цвета травы: пиксель = точка сетки (x, z); шейдер читает их с линейным сглаживанием.
	var top_img := Image.create(cache_gs, cache_gs, false, Image.FORMAT_RGB8)
	var root_img := Image.create(cache_gs, cache_gs, false, Image.FORMAT_RGB8)
	for xi in range(cache_gs):
		for zi in range(cache_gs):
			top_img.set_pixel(xi, zi, top_cache[xi * cache_gs + zi])
			root_img.set_pixel(xi, zi, root_cache[xi * cache_gs + zi])

	return {
		"image": img,
		"top_image": top_img,
		"root_image": root_img,
		"min_height": min_h if min_h != INF else 0.0,
		"max_height": max_h if max_h != -INF else 0.0,
	}


## MultiMesh травинок чанка (только с окном).
func build_multimesh(grass_seed: int, density_cache: Array[float], cache_gs: int) -> MultiMesh:
	var buf := _shuffled(blade_buffer(grass_seed, density_cache, cache_gs), grass_seed)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = floori(buf.size() / 12.0)
	mm.buffer = buf
	return mm


## Травинки в случайном (по сиду чанка) порядке: номер травинки в буфере — её «ранг» для густоты
## по расстоянию (шейдер травы прячет дальние по рангу, загрузчик отрезает хвост буфера целиком,
## и прореживание выходит равномерным по чанку). Эталон мира сверяет blade_buffer до перемешивания.
func _shuffled(buf: PackedFloat32Array, grass_seed: int) -> PackedFloat32Array:
	var n := floori(buf.size() / 12.0)
	var order := PackedInt32Array()
	order.resize(n)
	for i in n:
		order[i] = i
	var rng := RandomNumberGenerator.new()
	rng.seed = grass_seed
	for i in range(n - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t := order[i]
		order[i] = order[j]
		order[j] = t
	var out := PackedFloat32Array()
	out.resize(buf.size())
	for i in n:
		var src := order[i] * 12
		var dst := i * 12
		for k in 12:
			out[dst + k] = buf[src + k]
	return out


## Положения травинок чанка: 12 чисел на травинку (строки матрицы Transform3D), без MultiMesh —
## безопасно без окна и в потоках; этот же буфер сверяет тест детерминизма.
## density_cache — плотность травы 0…1 по сетке чанка (ChunkBuilder.grid): травинка остаётся,
## если её случайное число меньше плотности в её точке.
func blade_buffer(grass_seed: int, density_cache: Array[float], cache_gs: int) -> PackedFloat32Array:
	var chunk_world_size := chunk_size * cell_size
	var step := maxf(0.15, density_step)
	var steps_count := int(ceil(chunk_world_size / step))
	var count := steps_count * steps_count

	# PackedFloat32Array: 12 float на инстанс (матрица Transform3D = BASIS(9) + ORIGIN(3)).
	var buf := PackedFloat32Array()
	buf.resize(count * 12)

	var idx := 0
	for ix in range(steps_count):
		for iz in range(steps_count):
			var base_x := (float(ix) + 0.5) * step
			var base_z := (float(iz) + 0.5) * step

			# Сид зависит от координат чанка: распределение травы уникально
			var h := WorldHash.cell_hash(ix, iz, grass_seed)
			var jitter_x := (WorldHash.to_float(h, 0) * 2.0 - 1.0) * (step * 0.4)
			var jitter_z := (WorldHash.to_float(h, 1) * 2.0 - 1.0) * (step * 0.4)
			var rot_y := WorldHash.to_float(h, 2) * TAU
			var scale_rnd := lerpf(0.85, 1.2, WorldHash.to_float(h, 3))

			var x := clampf(base_x + jitter_x, 0.0, chunk_world_size)
			var z := clampf(base_z + jitter_z, 0.0, chunk_world_size)
			if WorldHash.to_float(h, 4) >= _bilerp_cache(density_cache, x, z, cache_gs):
				continue

			# Строим матрицу Transform3D вручную: поворот Y * масштаб XZ
			var cos_r := cos(rot_y)
			var sin_r := sin(rot_y)
			var base_offset := idx * 12

			# Строка 0: X-координаты базиса + Origin.x
			buf[base_offset + 0] = cos_r * scale_rnd  # X.x
			buf[base_offset + 1] = 0.0                # Y.x
			buf[base_offset + 2] = sin_r * scale_rnd  # Z.x
			buf[base_offset + 3] = x                  # Позиция X

			# Строка 1: Y-координаты базиса + Origin.y
			buf[base_offset + 4] = 0.0                # X.y
			buf[base_offset + 5] = 1.0                # Y.y
			buf[base_offset + 6] = 0.0                # Z.y
			buf[base_offset + 7] = 0.0                # Позиция Y (шейдер сам поднимет)

			# Строка 2: Z-координаты базиса + Origin.z
			buf[base_offset + 8] = -sin_r * scale_rnd # X.z
			buf[base_offset + 9] = 0.0                # Y.z
			buf[base_offset + 10] = cos_r * scale_rnd # Z.z
			buf[base_offset + 11] = z                 # Позиция Z

			idx += 1

	buf.resize(idx * 12)
	return buf


## Билинейная интерполяция значения из кэша высот чанка.
## local_x / local_z — координаты в локальном пространстве чанка (0 .. chunk_size * cell_size).
## gs — grid_size (chunk_size + 1).
func _bilerp_cache(cache: Array[float], local_x: float, local_z: float, gs: int) -> float:
	var fx := local_x / cell_size
	var fz := local_z / cell_size
	var xi := clampi(floori(fx), 0, gs - 2)
	var zi := clampi(floori(fz), 0, gs - 2)
	var tx := clampf(fx - float(xi), 0.0, 1.0)
	var tz := clampf(fz - float(zi), 0.0, 1.0)
	var h00 := cache[xi * gs + zi]
	var h10 := cache[(xi + 1) * gs + zi]
	var h01 := cache[xi * gs + (zi + 1)]
	var h11 := cache[(xi + 1) * gs + (zi + 1)]
	return lerpf(lerpf(h00, h10, tx), lerpf(h01, h11, tx), tz)
