extends RefCounted
## Дальние деревья-пластинки (этап 5.5 шаг 4Б; с этапа 6.2 — на видеокарте): силуэты отдельных деревьев
## на 0,35–3 км. Здесь — общее: породы (TreeSet), постоянные правил и меш пластинки. Места и вид каждой
## пластинки считает вычислительный шейдер (far_ring_trees.gd) по текстурам дальних колец (far_ring.gd):
## центры крон — по хэшу клеток сетки крон, дерево только внутри рощи по тому же шуму grove, что рисует
## рощи на кольцах (shaders/far_ring.gdshader); порода — по весам деревьев биомов в точке.
## Вид — два варианта (шейдер shaders/tree_card.gdshader, use_images): фигуры (ель — два яруса-треугольника,
## лиственное — шестиугольник) или картинка породы из атласа (tree_impostor_baker.gd, 8 ракурсов).
## Все формы лежат в одном меше, лишние сворачиваются в шейдере. Поворот к камере, рост у ближнего
## края и уменьшение у дальнего — в шейдере.

## GROVE_M и TONE_M должны совпадать с uniform'ами far_ring.gdshader (grove_m, tone_m).
const CROWN_CELL_M := 8.0
const GROVE_M := 40.0
const TONE_M := 160.0
const PRESENCE := 0.9
## Какая доля высоты дерева спрятана под поверхностью полога (полог — масса леса, пластинка — верхушка).
const SINK := 0.25
## Не ставить у самого края рощи (там рисунок полога уже переходит в поляну).
const GROVE_MARGIN := 0.02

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
