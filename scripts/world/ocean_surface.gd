extends RefCounted
## Гладь океана (этап 7.1). Шейдер — shaders/ocean.gdshader.
## * Ближняя сетка (шаг А): клетка cell_m, сторона size_m, ходит за игроком шагом клетки
##   (волны считаются в координатах мира — при сдвиге сетки не «плывут»).
## * Дальняя гладь (шаг Б): плоское кольцо вокруг ближней сетки до края дальнего кольца (far_m).
##   Волны гаснут раньше края ближней сетки (шейдер), так что дальше вода плоская и мелкие клетки не нужны.
##   Стык без щелей: внутренний край дальнего кольца — те же точки, что край ближней сетки
##   (одна и та же формула координат), дальше точки реже; треугольники сшивают два края разной густоты.

const SHADER := preload("res://shaders/ocean.gdshader")

## Сторона ближней сетки, м, и шаг клетки, м (грань волны — две треугольные грани на клетку).
var size_m : float = 512.0
var cell_m : float = 2.0
## Половина стороны всей воды, м: чуть меньше дальнего кольца (far_ring.gd, reach_m) — задаёт мир.
var far_m : float = 10240.0 - 48.0
var water_level : float = 0.0

## Отрезок дальней глади, м: прогиб между его концами при радиусе земли 300 км — 0,1 м; дальше FAR_WIDE_FROM_M
## отрезок вдвое длиннее (0,4 м).
const FAR_STEP_M := 512.0
const FAR_WIDE_FROM_M := 10240.0

var world : Node3D = null
var material : ShaderMaterial = null
var _root : Node3D = null   # свой узел: очистка чанков удаляет сетки прямо в узле мира
var _mi : MeshInstance3D = null
var _far : MeshInstance3D = null


func setup() -> void:
	material = ShaderMaterial.new()
	material.shader = SHADER
	_root = Node3D.new()
	_root.name = "OceanRoot"
	world.add_child(_root)
	_mi = _make_instance("OceanSurface", _near_mesh())
	_far = _make_instance("OceanFar", _far_mesh())


func _make_instance(nm: String, mesh: ArrayMesh) -> MeshInstance3D:
	mesh.surface_set_material(0, material)
	var mi := MeshInstance3D.new()
	mi.name = nm
	mi.mesh = mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Вершины поднимаются волнами — запас по высоте, чтобы сетку не отсекало у края кадра.
	mi.extra_cull_margin = 4.0
	_root.add_child(mi)
	mi.position = Vector3(0.0, water_level, 0.0)
	return mi


func _commit(verts: PackedVector3Array, idx: PackedInt32Array) -> ArrayMesh:
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
	return m


## Точка края квадрата с половиной h, n отрезков на сторону; k — номер по обходу (0 … 4n).
## Обход общий для ближней и дальней сетки — точки совпадают.
func _edge_point(h: float, n: int, k: int) -> Vector3:
	@warning_ignore("integer_division")
	var s := k / n
	var t := -h + 2.0 * h * float(k % n) / float(n)
	match s % 4:
		0: return Vector3(t, 0.0, h)     # нижняя сторона, x растёт
		1: return Vector3(h, 0.0, -t)    # правая, z убывает
		2: return Vector3(-t, 0.0, -h)   # верхняя, x убывает
		_: return Vector3(-h, 0.0, t)    # левая, z растёт


func _near_mesh() -> ArrayMesh:
	var n := int(round(size_m / cell_m))
	var h := size_m * 0.5
	var verts := PackedVector3Array()
	verts.resize((n + 1) * (n + 1))
	for z in n + 1:
		for x in n + 1:
			verts[z * (n + 1) + x] = Vector3(-h + 2.0 * h * float(x) / float(n), 0.0, -h + 2.0 * h * float(z) / float(n))
	var idx := PackedInt32Array()
	idx.resize(n * n * 6)
	var w := 0
	for z in n:
		for x in n:
			var a := z * (n + 1) + x
			var b := a + 1
			var c := a + n + 1
			var d := c + 1
			# Лицом вверх (cull_back): обход по часовой при взгляде сверху в правой системе Godot.
			idx[w] = a; idx[w + 1] = b; idx[w + 2] = c
			idx[w + 3] = b; idx[w + 4] = d; idx[w + 5] = c
			w += 6
	return _commit(verts, idx)


## Плоское кольцо: от края ближней сетки (n отрезков на сторону) через промежуточные квадраты
## к краю всей воды. Каждая полоса — сшивка двух замкнутых краёв разной густоты.
func _far_mesh() -> ArrayMesh:
	var n0 := int(round(size_m / cell_m))
	var rings : Array = [[size_m * 0.5, n0], [512.0, 32], [1024.0, 32]]
	# Дальше отрезки не длиннее FAR_STEP_M: край треугольника прямой, а земля и берег гнутся (earth.gdshaderinc).
	var h := 1024.0
	while h < far_m:
		var step := FAR_STEP_M if h < FAR_WIDE_FROM_M else FAR_STEP_M * 2.0
		h = far_m if h + step * 1.5 > far_m else h + step
		rings.append([h, ceili(2.0 * h / step)])
	var verts := PackedVector3Array()
	var idx := PackedInt32Array()
	for r in rings.size() - 1:
		var hi : float = rings[r][0]
		var ni : int = rings[r][1]
		var ho : float = rings[r + 1][0]
		var no : int = rings[r + 1][1]
		var base_i := verts.size()
		for k in 4 * ni:
			verts.append(_edge_point(hi, ni, k))
		var base_o := verts.size()
		for k in 4 * no:
			verts.append(_edge_point(ho, no, k))
		# Сшивка: идём по обоим краям по доле обхода, каждый раз шагаем по тому, чей следующий шаг ближе.
		var i := 0
		var o := 0
		var ci := 4 * ni
		var co := 4 * no
		while i < ci or o < co:
			var a := base_i + i % ci
			var b := base_o + o % co
			var step_inner := o >= co or (i < ci and float(i + 1) / float(ci) <= float(o + 1) / float(co))
			if step_inner:
				var a2 := base_i + (i + 1) % ci
				idx.append_array([a, a2, b])
				i += 1
			else:
				var b2 := base_o + (o + 1) % co
				idx.append_array([a, b2, b])
				o += 1
	return _commit(verts, idx)


var _heights_bound : bool = false

## Высоты дна для затухания волн на мели: текстура высот уровня дальнего кольца (той же клетки, что сетка).
func bind_heights(tex: Texture2D, tex_size: int, cell: float) -> void:
	if material == null or _heights_bound:
		return
	material.set_shader_parameter("h_tex", tex)
	material.set_shader_parameter("tex_size", tex_size)
	material.set_shader_parameter("cell_m", cell)
	_heights_bound = true


## Маска моря (world_water.gd): где 0 — глади нет (сухие низины ниже уровня моря). step — клетка маски, м.
func bind_sea_mask(mask: Image, step: float) -> void:
	if material == null or mask == null:
		return
	material.set_shader_parameter("sea_mask", ImageTexture.create_from_image(mask))
	material.set_shader_parameter("sea_mask_span_m", step * mask.get_width())


func has_heights() -> bool:
	return _heights_bound


## local_xz — позиция игрока в координатах мира (узла world).
func set_center(local_xz: Vector2) -> void:
	if _mi == null:
		return
	var c := (local_xz / cell_m).round() * cell_m
	_mi.position = Vector3(c.x, water_level, c.y)
	_far.position = _mi.position
	material.set_shader_parameter("world_offset", world.global_position)


func free_all() -> void:
	if _root != null:
		_root.queue_free()
		_root = null
		_mi = null
		_far = null
	material = null
