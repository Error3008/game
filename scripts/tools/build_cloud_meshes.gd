extends SceneTree
## Сборка форм облаков (этап 11): строит код, без моделей. Запуск из корня проекта:
##   python3 scripts/tools/run_headless.py res://scripts/tools/build_cloud_meshes.gd
## Облако — несколько гранёных шаров внахлёст: низ приплюснут, верх бугристый. Грани, спрятанные внутри
## соседних шаров, выброшены. Размер: по X ±1, низ около 0, верх до ~0.8. Меши — `meshes/cloud_<n>.res`, без материала;
## `cloud_<n>_far.res` — те же облака грубее, для дали.

const SHAPES := 6
const FLAT_BOTTOM := 0.32  ## во сколько раз сжато всё, что ниже нуля
const BUMP := 0.07         ## неровность шара, доля радиуса

class Ball:
	var c: Vector3
	var r: float


func _init() -> void:
	for i in SHAPES:
		_save(_build(i, 0), "res://meshes/cloud_%d.res" % (i + 1))
		_save(_build(i, 1), "res://meshes/cloud_%d_far.res" % (i + 1))
	quit()


func _save(mesh: ArrayMesh, path: String) -> void:
	var err: int = ResourceSaver.save(mesh, path, ResourceSaver.FLAG_COMPRESS)
	var box: AABB = mesh.get_aabb()
	print("%s: %d граней, размер %.2f × %.2f × %.2f, ошибка %d" % [path,
			mesh.surface_get_array_len(0) / 3, box.size.x, box.size.y, box.size.z, err])


func _balls(index: int, rng: RandomNumberGenerator) -> Array[Ball]:
	var out: Array[Ball] = []
	var side: int = 4 + index % 3      # шары нижнего ряда
	var peak: float = rng.randf_range(-0.25, 0.25)
	for i in side:
		var b := Ball.new()
		var x: float = lerpf(-0.68, 0.68, float(i) / (side - 1))
		var near_peak: float = 1.0 - minf(absf(x - peak), 1.0)
		b.r = lerpf(0.24, 0.44, near_peak) * rng.randf_range(0.9, 1.12)
		b.c = Vector3(x, b.r * 0.35, rng.randf_range(-0.2, 0.2))
		out.append(b)
	for i in 2 + index % 2:            # макушки
		var b := Ball.new()
		b.r = rng.randf_range(0.22, 0.32)
		b.c = Vector3(peak + rng.randf_range(-0.3, 0.3), rng.randf_range(0.36, 0.5), rng.randf_range(-0.12, 0.12))
		out.append(b)
	for i in 2:                        # выступы вперёд и назад, чтобы облако не было плоским
		var b := Ball.new()
		b.r = rng.randf_range(0.24, 0.33)
		b.c = Vector3(rng.randf_range(-0.4, 0.4), b.r * 0.3, (0.36 if i == 0 else -0.36))
		out.append(b)
	return out


## [param coarser] — на сколько ступеней грубее шары.
func _build(index: int, coarser: int) -> ArrayMesh:
	var rng := RandomNumberGenerator.new()
	rng.seed = 4100 + index
	var balls := _balls(index, rng)
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	for bi in balls.size():
		var b: Ball = balls[bi]
		var turn := Basis(Vector3(rng.randf() - 0.5, rng.randf() - 0.5, rng.randf() - 0.5).normalized(), rng.randf() * TAU)
		for tri: PackedVector3Array in _icosphere((2 if b.r > 0.26 else 1) - coarser):
			var p: Array[Vector3] = []
			var hidden := true
			for d: Vector3 in tri:
				var dir: Vector3 = turn * d
				var bump: float = sin(dir.x * 7.0 + bi * 3.1) * sin(dir.y * 6.0 + bi) * sin(dir.z * 8.0 + bi * 1.7)
				var v: Vector3 = b.c + dir * b.r * (1.0 + BUMP * 2.0 * bump)
				p.append(v)
				hidden = hidden and _inside(v, balls, bi)
			if hidden:
				continue
			for k in 3:
				if p[k].y < 0.0:
					p[k].y *= FLAT_BOTTOM
			var n: Vector3 = (p[2] - p[0]).cross(p[1] - p[0]).normalized()
			if n == Vector3.ZERO:
				continue
			for v: Vector3 in p:
				verts.append(v)
				normals.append(n)
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _inside(v: Vector3, balls: Array[Ball], own: int) -> bool:
	for i in balls.size():
		if i != own and v.distance_to(balls[i].c) < balls[i].r * (1.0 - BUMP * 1.5):
			return true
	return false


## Гранёный шар радиуса 1: двадцатигранник, каждая грань разбита на 4 [param splits] раз. Обход — по часовой (лицо наружу).
func _icosphere(splits: int) -> Array[PackedVector3Array]:
	var g: float = (1.0 + sqrt(5.0)) / 2.0
	var v: Array[Vector3] = [Vector3(-1, g, 0), Vector3(1, g, 0), Vector3(-1, -g, 0), Vector3(1, -g, 0),
			Vector3(0, -1, g), Vector3(0, 1, g), Vector3(0, -1, -g), Vector3(0, 1, -g),
			Vector3(g, 0, -1), Vector3(g, 0, 1), Vector3(-g, 0, -1), Vector3(-g, 0, 1)]
	var idx: PackedInt32Array = [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11, 1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
			3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9, 4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
	var tris: Array[PackedVector3Array] = []
	for i in range(0, idx.size(), 3):
		tris.append(PackedVector3Array([v[idx[i]].normalized(), v[idx[i + 2]].normalized(), v[idx[i + 1]].normalized()]))
	for s in splits:
		var next: Array[PackedVector3Array] = []
		for t: PackedVector3Array in tris:
			var a: Vector3 = (t[0] + t[1]).normalized()
			var b: Vector3 = (t[1] + t[2]).normalized()
			var c: Vector3 = (t[2] + t[0]).normalized()
			next.append(PackedVector3Array([t[0], a, c]))
			next.append(PackedVector3Array([a, t[1], b]))
			next.append(PackedVector3Array([c, b, t[2]]))
			next.append(PackedVector3Array([a, b, c]))
		tris = next
	return tris
