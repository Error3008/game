extends RefCounted
## Дальние деревья-пластинки (этап 5.5 шаг 4Б): силуэты отдельных деревьев на 0,5–1,5 км.
## Строятся в рабочем потоке вместе с плиткой дальнего рельефа (far_terrain.gd, _build_tile) из уже
## посчитанных ею данных: высоты, полог (доля, высота, цвет), доля хвойных и высота деревьев в точках сетки.
## Места — центры крон рисунка полога (shaders/far_terrain.gdshader): та же сетка crown_cell_m, тот же
## хэш, дерево ставится только внутри рощи по тому же шуму grove — пластинки совпадают с рисунком.
## Порода каждой пластинки — по весам деревьев биомов в точке (TreeSet). Вид — два варианта (шейдер
## shaders/tree_card.gdshader, use_images): фигуры (ель — два яруса-треугольника, лиственное —
## шестиугольник) или картинка породы из атласа (tree_impostor_baker.gd, 8 ракурсов).
## Все формы лежат в одном меше, лишние сворачиваются в шейдере — на плитку один MultiMesh.
## Поворот к камере, рост у ближнего края и уменьшение у дальнего — в шейдере.

## Должны совпадать с uniform'ами far_terrain.gdshader (crown_cell_m, grove_m, tone_m, presence).
const CROWN_CELL_M := 8.0
const GROVE_M := 40.0
const TONE_M := 160.0
const PRESENCE := 0.9
## Какая доля высоты дерева спрятана под поверхностью полога (полог — масса леса, пластинка — верхушка).
const SINK := 0.25
## Не ставить у самого края рощи (там рисунок полога уже переходит в поляну).
const GROVE_MARGIN := 0.02

const MASK32 := 0xFFFFFFFF
## Пород в атласе не больше (код породы и признак прореживания — в альфе цвета экземпляра, по 1/32).
const MAX_SPECIES := 16
## Ячейка атласа в условных единицах: ширина 1, высота 2 (128 × 256 пикселей); модель вписана с запасом.
const FRAME_W := 1.0
const FRAME_H := 2.0
const FRAME_FIT := 0.96


## Породы деревьев всех биомов (собирается в основном потоке, потом только читается в потоках).
## Дерево — объект «виден издалека» выше 6 м; хвойное — имя содержит spruce или pine
## (временное правило, пока у объекта нет своего признака).
class TreeSet:
	var items : Array[SpawnableItem] = []
	var height := PackedFloat32Array()     # средняя высота породы, м
	var conifer := PackedInt32Array()      # 1 — хвойное
	var scale := PackedFloat32Array()      # масштаб модели в ячейке атласа (единиц на метр)
	## Ячейка атласа в долях высоты породы: x — ширина, y — высота, z — низ ячейки (от основания).
	var frame := PackedVector3Array()
	var biome_w := PackedFloat32Array()    # вес породы в биоме: [биом × пород + порода]
	var biome_count : int = 0

	func count() -> int:
		return items.size()

	func conifer_mask() -> int:
		var m := 0
		for i in range(items.size()):
			if conifer[i] == 1:
				m |= 1 << i
		return m


static func make_tree_set(biomes: Array[BiomeData]) -> TreeSet:
	var ts := TreeSet.new()
	for b: BiomeData in biomes:
		for it: SpawnableItem in b.objects:
			if it == null or not it.far_visible or it.mesh == null or ts.items.has(it):
				continue
			var aabb := it.mesh.get_aabb()
			if aabb.size.y < 6.0 or ts.items.size() >= MAX_SPECIES:
				continue
			ts.items.append(it)
			ts.height.append(aabb.size.y * 0.5 * (it.scale_min + it.scale_max))
			var n := it.name.to_lower()
			ts.conifer.append(1 if n.contains("spruce") or n.contains("pine") else 0)
			# Радиус модели от ствола (начало координат) — по углам границ, с запасом на повороты.
			var r := 0.0
			for cx: float in [aabb.position.x, aabb.end.x]:
				for cz: float in [aabb.position.z, aabb.end.z]:
					r = maxf(r, Vector2(cx, cz).length())
			var k := minf(FRAME_H * FRAME_FIT / aabb.size.y, FRAME_W * FRAME_FIT / (2.0 * maxf(r, 0.01)))
			ts.scale.append(k)
			var pad := FRAME_H * (1.0 - FRAME_FIT) * 0.5 / k     # запас снизу, м
			ts.frame.append(Vector3(FRAME_W / k, FRAME_H / k, aabb.position.y - pad) / aabb.size.y)
	var sc := ts.items.size()
	ts.biome_count = biomes.size()
	ts.biome_w.resize(biomes.size() * sc)
	ts.biome_w.fill(0.0)
	for bi in range(biomes.size()):
		var b := biomes[bi]
		for it: SpawnableItem in b.objects:
			var si := ts.items.find(it)
			if si < 0:
				continue
			ts.biome_w[bi * sc + si] += maxf(0.0, it.density_multiplier * float(b.object_multipliers.get(it, 1.0)))
	return ts


## Умножение по модулю 2^32 без переполнения 64-битного int.
static func _mul32(a: int, b: int) -> int:
	var lo := a * (b & 0xFFFF)
	var hi := ((a * (b >> 16)) & 0xFFFF) << 16
	return (lo + hi) & MASK32


## Тот же хэш, что hash2 в шейдере (32 бита).
static func hash2(cx: int, cy: int) -> int:
	var x := _mul32(cx & MASK32, 0x8da6b343) ^ _mul32(cy & MASK32, 0xd8163841)
	x ^= x >> 16
	x = _mul32(x, 0x7feb352d)
	x ^= x >> 15
	x = _mul32(x, 0x846ca68b)
	x ^= x >> 16
	return x


static func _hashf(cx: int, cy: int) -> float:
	return float(hash2(cx, cy) & 65535) / 65535.0


static func vnoise(p: Vector2) -> float:
	var fl := p.floor()
	var ix := int(fl.x)
	var iy := int(fl.y)
	var f := p - fl
	f = f * f * (Vector2(3.0, 3.0) - 2.0 * f)
	var a := _hashf(ix, iy)
	var b := _hashf(ix + 1, iy)
	var c := _hashf(ix, iy + 1)
	var d := _hashf(ix + 1, iy + 1)
	return lerpf(lerpf(a, b, f.x), lerpf(c, d, f.x), f.y)


static func grove(p: Vector2) -> float:
	return vnoise(p / GROVE_M) * 0.65 + vnoise(p / (GROVE_M * 0.4) + Vector2(17.3, 5.1)) * 0.35


## Пластинки плитки. origin — угол плитки в координатах генерации, cell — шаг сетки, n — вершин по
## стороне; массивы с каймой (сторона ext = n + 2), как в _build_tile: hx — земля, canopy_h — подъём
## полога, canopy_col — цвет полога и доля, sp_w — веса пород в точке ([точка × пород + порода]).
## Каждое второе дерево (шахматкой по сетке крон) — «прореживаемое»: вдали шейдер его убирает,
## а оставшиеся раздаёт; keep_thin = false — прореживаемые не строить (дальние плитки).
## Альфа цвета: (порода + 0,5 + 16 у прореживаемых) / 32.
## Возвращает MultiMesh (позиция в координатах плитки) или null, если деревьев нет.
static func build(origin: Vector2, cell: float, n: int, hx: PackedFloat32Array,
		canopy_h: PackedFloat32Array, canopy_col: PackedColorArray, sp_w: PackedFloat32Array,
		ts: TreeSet, card_mesh: Mesh, keep_thin: bool = true) -> MultiMesh:
	var ext := n + 2
	var sc := ts.count()
	var size_m := cell * (n - 1)
	var c0 := Vector2i((origin / CROWN_CELL_M).floor())
	var c1 := Vector2i(((origin + Vector2.ONE * size_m) / CROWN_CELL_M).floor())
	var buf := PackedFloat32Array()
	var count := 0
	for gx in range(c0.x, c1.x):
		for gz in range(c0.y, c1.y):
			var thin := ((gx + gz) & 1) == 1
			if thin and not keep_thin:
				continue
			# Как rnd4 в шейдере: x, y — центр кроны, z — размер, w — есть ли крона.
			var g := hash2(gx + 7919, gz + 104729)
			if float(g >> 16) / 65535.0 > PRESENCE:
				continue
			var h1 := hash2(gx, gz)
			var rx := float(h1 & 65535) / 65535.0
			var rz := float(h1 >> 16) / 65535.0
			var rr := float(g & 65535) / 65535.0
			var p := (Vector2(gx, gz) + Vector2(0.2 + 0.6 * rx, 0.2 + 0.6 * rz)) * CROWN_CELL_M
			var lp := (p - origin) / cell                # в клетках сетки плитки
			var xi := clampi(int(lp.x), 0, n - 2)
			var zi := clampi(int(lp.y), 0, n - 2)
			var fx := lp.x - xi
			var fz := lp.y - zi
			var k := (xi + 1) * ext + zi + 1
			var col := canopy_col[k]
			var a := col.a
			if a <= 0.01:
				continue
			if grove(p) < 1.0 - a + GROVE_MARGIN:
				continue
			# Порода: своим случайным числом по накопленным весам в точке.
			var w_sum := 0.0
			for si in range(sc):
				w_sum += sp_w[k * sc + si]
			if w_sum <= 0.0:
				continue
			var u := float(g >> 16) / 65535.0 / PRESENCE * w_sum
			var sp := sc - 1
			for si in range(sc):
				u -= sp_w[k * sc + si]
				if u < 0.0:
					sp = si
					break
			var th := ts.height[sp]
			# Высота поверхности полога — по тому же треугольнику, что в меше плитки.
			var y00 := hx[k] + canopy_h[k]
			var y10 := hx[k + ext] + canopy_h[k + ext]
			var y01 := hx[k + 1] + canopy_h[k + 1]
			var y11 := hx[k + ext + 1] + canopy_h[k + ext + 1]
			var y : float
			var ch : float                                 # высота полога в точке (шейдер опускает с ним)
			if fx + fz <= 1.0:
				y = y00 + fx * (y10 - y00) + fz * (y01 - y00)
				ch = canopy_h[k] + fx * (canopy_h[k + ext] - canopy_h[k]) + fz * (canopy_h[k + 1] - canopy_h[k])
			else:
				y = y11 + (1.0 - fx) * (y01 - y11) + (1.0 - fz) * (y10 - y11)
				var c11 := canopy_h[k + ext + 1]
				ch = c11 + (1.0 - fx) * (canopy_h[k + 1] - c11) + (1.0 - fz) * (canopy_h[k + ext] - c11)
			var scale := lerpf(0.8, 1.25, rr)            # больше крона в рисунке — выше дерево
			var h := th * scale
			y -= h * SINK
			var conifer := ts.conifer[sp] == 1
			var w := h * (0.42 if conifer else 0.6)        # ширина фигуры (у картинки — своя, из атласа)
			# Оттенок как у крон в рисунке: пятна пород + разброс кроны.
			var t := vnoise(p / TONE_M + Vector2(3.7, 11.2))
			var tint := 0.85 + 0.3 * rr
			var c := Color(col.r * lerpf(0.8, 1.2, t) * tint, col.g * lerpf(0.85, 1.15, t) * tint,
					col.b * lerpf(0.9, 1.1, t) * tint, (float(sp) + 0.5 + (16.0 if thin else 0.0)) / 32.0)
			var lx := p.x - origin.x
			var lz := p.y - origin.y
			# Преобразование: масштаб (ширина, высота, ширина) и случайный поворот вокруг вертикали.
			# Фигуры поворот не используют (всегда к камере); картинке он выбирает ракурс — иначе
			# смена ракурса шла бы полосой по всему лесу.
			var yaw := fposmod(rr * 7.31 + rx * 3.17 + rz * 5.03, 1.0) * TAU
			var cy := cos(yaw) * w
			var sy := sin(yaw) * w
			buf.append_array(PackedFloat32Array([cy, 0.0, sy, lx, 0.0, h, 0.0, y, -sy, 0.0, cy, lz,
					c.r, c.g, c.b, c.a, ch, 0.0, 0.0, 0.0]))
			count += 1
	if count == 0:
		return null
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true                      # x — высота полога в точке
	mm.instance_count = count
	mm.mesh = card_mesh
	mm.buffer = buf
	return mm


## Общий меш пластинки: 6 вершин ели (два яруса) + 6 вершин лиственного (шестиугольник) +
## 4 вершины прямоугольника для картинки. Координаты в долях: x — ширина (−0,5…0,5), y — высота (0…1).
## UV = те же координаты (шейдер строит из них вершину лицом к камере), UV2.x — форма:
## 1 — ель, 0 — лиственное, 2 — картинка.
static func make_card_mesh() -> ArrayMesh:
	var pts := PackedVector2Array([
		# ель: нижний ярус, верхний ярус
		Vector2(-0.5, 0.05), Vector2(0.5, 0.05), Vector2(0.0, 0.75),
		Vector2(-0.36, 0.45), Vector2(0.36, 0.45), Vector2(0.0, 1.0),
		# лиственное: шестиугольник, центр (0; 0,62), полуширина 0,5, полувысота 0,38
		Vector2(-0.5, 0.62), Vector2(-0.25, 0.24), Vector2(0.25, 0.24),
		Vector2(0.5, 0.62), Vector2(0.25, 1.0), Vector2(-0.25, 1.0),
		# картинка: низ-лево, низ-право, верх-право, верх-лево
		Vector2(-0.5, 0.0), Vector2(0.5, 0.0), Vector2(0.5, 1.0), Vector2(-0.5, 1.0)])
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uvs2 := PackedVector2Array()
	for i in range(pts.size()):
		verts.append(Vector3(pts[i].x, pts[i].y, 0.0))
		uvs.append(pts[i])
		uvs2.append(Vector2(1.0 if i < 6 else (0.0 if i < 12 else 2.0), 0.0))
	# По часовой стрелке со стороны камеры (x — вправо на экране): лицевая сторона, нормаль не переворачивается.
	var ind := PackedInt32Array([0, 2, 1, 3, 5, 4, 6, 8, 7, 6, 9, 8, 6, 10, 9, 6, 11, 10,
			12, 15, 14, 12, 14, 13])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uvs2
	arrays[Mesh.ARRAY_INDEX] = ind
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	# Меш крошечный, а шейдер раздвигает вершины на десятки метров: запас границ, чтобы не отсекался.
	mesh.custom_aabb = AABB(Vector3(-1.0, -1.0, -1.0), Vector3(2.0, 3.0, 2.0))
	return mesh
