extends RefCounted
## Невидимый край у глубокой воды (шаг 7.1 Г): дальше, чем дно на depth_m ниже уровня моря, игрок и враги
## не заходят. По сетке высот чанка ищется линия «дно = уровень − depth_m» (квадраты по углам) и вдоль неё
## ставятся вертикальные полосы коллизии от дна до height_m над водой. Только там, где по маске моря
## (WorldWater.sea_mask) — море: сухие низины (будущие озёра) края не получают.
## Слой коллизии — свой (LAYER), не слой мира: по слою мира бьют лучи камеры и посадки на землю.
## Маска приходит позже первых чанков (вода считается несколько секунд) — до неё ready() = false.

const LAYER : int = 8   # слой 4 «невидимый край»; видят игрок и враги (WorldSpawner)

var enabled : bool = true   # без воды мира края нет
var water_level : float = 0.0
var depth_m : float = 1.2
var height_m : float = 3.0

var _mask : Image = null
var _step_m : float = 64.0
var _mutex := Mutex.new()


func set_mask(mask: Image, step_m: float) -> void:
	_mutex.lock()
	_mask = mask
	_step_m = step_m
	_mutex.unlock()


func ready() -> bool:
	_mutex.lock()
	var r := _mask != null
	_mutex.unlock()
	return r


## Нужен ли чанку край: есть ли точки глубже порога (без маски — дёшево, для отбора).
func may_need(heights: Array[float]) -> bool:
	if not enabled:
		return false
	var thr := water_level - depth_m
	for h in heights:
		if h < thr:
			return true
	return false


## Треугольники края для чанка c (в координатах чанка, как вершины его меша). heights — сетка
## (chunk_size+1)², индекс xi * grid_size + zi; origin — угол чанка в координатах генерации, м.
func faces(heights: Array[float], chunk_size: int, cell_size: float, origin: Vector2) -> PackedVector3Array:
	_mutex.lock()
	var mask := _mask
	var step := _step_m
	_mutex.unlock()
	if mask == null or not may_need(heights):
		return PackedVector3Array()
	var gs := chunk_size + 1
	var thr := water_level - depth_m
	# < 0 — глубокое море; суша, мель и не море — положительно
	var f := PackedFloat32Array()
	f.resize(gs * gs)
	for xi in gs:
		for zi in gs:
			var i := xi * gs + zi
			var s := heights[i] - thr
			if s < 0.0 and not _is_sea(mask, step, origin + Vector2(xi, zi) * cell_size):
				s = 0.05
			f[i] = s if s < 0.0 else maxf(s, 0.05)
	var ylo := PackedFloat32Array()
	ylo.resize(gs * gs)
	ylo.fill(thr - 0.5)
	var yhi := PackedFloat32Array()
	yhi.resize(gs * gs)
	yhi.fill(water_level + height_m)
	return contour(f, ylo, yhi, chunk_size, cell_size)


## Полосы вдоль линии f = 0 по сетке (chunk_size+1)² (индекс xi * gs + zi): f < 0 — внутри (глубоко).
## ylo, yhi — низ и верх полосы в каждой точке (на пересечении — по той же доле, что и положение; NAN у точки —
## берётся значение второго конца ребра). Общая часть края моря и края рек и озёр (fresh_water_mesh.gd).
static func contour(f: PackedFloat32Array, ylo: PackedFloat32Array, yhi: PackedFloat32Array,
		chunk_size: int, cell_size: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	var gs := chunk_size + 1
	for x in chunk_size:
		for z in chunk_size:
			var c4 := PackedInt32Array([x * gs + z, (x + 1) * gs + z, (x + 1) * gs + z + 1, x * gs + z + 1])
			var v0 := f[c4[0]]               # углы по кругу: (x,z) (x+1,z) (x+1,z+1) (x,z+1)
			var v1 := f[c4[1]]
			var v2 := f[c4[2]]
			var v3 := f[c4[3]]
			var in0 := v0 < 0.0
			var in1 := v1 < 0.0
			var in2 := v2 < 0.0
			var in3 := v3 < 0.0
			if in0 == in1 and in1 == in2 and in2 == in3:
				continue
			var p4 : Array[Vector2] = [Vector2(x, z) * cell_size, Vector2(x + 1, z) * cell_size,
					Vector2(x + 1, z + 1) * cell_size, Vector2(x, z + 1) * cell_size]
			var v4 : Array[float] = [v0, v1, v2, v3]
			# точки пересечения на рёбрах 0-1, 1-2, 2-3, 3-0: x, низ, z, верх (x = INF — пересечения нет)
			var e : Array[Vector4] = []
			for k in 4:
				var k1 := (k + 1) % 4
				if (v4[k] < 0.0) == (v4[k1] < 0.0):
					e.append(Vector4(INF, 0.0, 0.0, 0.0))
					continue
				var t := v4[k] / (v4[k] - v4[k1])
				var p := p4[k].lerp(p4[k1], t)
				e.append(Vector4(p.x, _mix(ylo[c4[k]], ylo[c4[k1]], t), p.y, _mix(yhi[c4[k]], yhi[c4[k1]], t)))
			var pts : Array[Vector4] = []
			for k in 4:
				if e[k].x != INF:
					pts.append(e[k])
			if pts.size() == 2:
				_quad(out, pts[0], pts[1])
			elif pts.size() == 4:
				# седло: по центру клетки решаем, какие углы соединены
				var in_c := (v0 + v1 + v2 + v3) * 0.25 < 0.0
				if in_c == in0:
					_quad(out, e[0], e[1])
					_quad(out, e[2], e[3])
				else:
					_quad(out, e[3], e[0])
					_quad(out, e[1], e[2])
	return out


static func _mix(a: float, b: float, t: float) -> float:
	if is_nan(a):
		return b
	if is_nan(b):
		return a
	return lerpf(a, b, t)


## Тело коллизии края (дочернее к узлу чанка); null — если треугольников нет.
static func make_body(tris: PackedVector3Array) -> StaticBody3D:
	if tris.is_empty():
		return null
	var shape := ConcavePolygonShape3D.new()
	shape.backface_collision = true
	shape.set_faces(tris)
	var body := StaticBody3D.new()
	body.name = "DeepWaterEdge"
	body.collision_layer = LAYER
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	cs.shape = shape
	body.add_child(cs)
	return body


## Полоса между точками a и b (x, низ, z, верх).
static func _quad(out: PackedVector3Array, a: Vector4, b: Vector4) -> void:
	var a0 := Vector3(a.x, a.y, a.z)
	var b0 := Vector3(b.x, b.y, b.z)
	var a1 := Vector3(a.x, a.w, a.z)
	var b1 := Vector3(b.x, b.w, b.z)
	out.append_array([a0, b0, b1, a0, b1, a1])


## Море ли в точке p (координаты генерации, м): маска с линейной выборкой, как в ocean.gdshader.
func _is_sea(mask: Image, step: float, p: Vector2) -> bool:
	var w := mask.get_width()
	var u := p / step - Vector2(0.5, 0.5)
	var x0 := clampi(floori(u.x), 0, w - 1)
	var z0 := clampi(floori(u.y), 0, w - 1)
	var x1 := clampi(x0 + 1, 0, w - 1)
	var z1 := clampi(z0 + 1, 0, w - 1)
	var fx := clampf(u.x - floorf(u.x), 0.0, 1.0)
	var fz := clampf(u.y - floorf(u.y), 0.0, 1.0)
	var a := lerpf(mask.get_pixel(x0, z0).r, mask.get_pixel(x1, z0).r, fx)
	var b := lerpf(mask.get_pixel(x0, z1).r, mask.get_pixel(x1, z1).r, fx)
	return lerpf(a, b, fz) >= 0.5
