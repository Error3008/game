extends RefCounted
## Съёмка атласа картинок пород для дальних пластинок (этап 5.5 шаг 4В, far_trees.gd, tree_card.gdshader).
## При запуске мира: скрытый SubViewport со своим миром, в нём все породы × 8 ракурсов сеткой
## (строка — порода, столбец — ракурс через 45°), ортографическая камера на весь атлас.
## Два снимка: цвет (только рассеянный белый свет — почти чистый цвет модели) и нормали
## (подмена материала: нормаль в осях камеры, x — вправо, y — вверх, z — к камере).
## Снимается за несколько кадров в основном потоке, потом узлы убираются. Прозрачный фон каждой
## ячейки заливается средним цветом (и нормалью) её дерева и строятся мипы — в рабочем потоке:
## иначе вдали (мелкие мипы) дерево смешивается с чёрным фоном и темнеет.
## Ячейка 128 × 256 пикселей; модель вписана с масштабом из TreeSet.scale (far_trees.gd).

const ANGLES := 8
const CELL_PX := Vector2i(128, 256)
const FarTrees := preload("res://scripts/world/far_trees.gd")
const NORMAL_SHADER_CODE := """
shader_type spatial;
render_mode unshaded, cull_disabled;
vec3 to_linear(vec3 c) {
	return mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}
void fragment() {
	vec3 n = normalize(FRONT_FACING ? NORMAL : -NORMAL);
	ALBEDO = to_linear(n * 0.5 + 0.5);   // на выходе (sRGB) — ровно n * 0,5 + 0,5
}
"""

var albedo : ImageTexture = null
var normal : ImageTexture = null

var _vp : SubViewport = null
var _instances : Array[MeshInstance3D] = []
var _phase : int = 0
var _wait : int = 0
var _albedo_img : Image = null
var _normal_img : Image = null
var _rows : int = 0
var _task : int = -1
var _prepare_ms : float = 0.0


func is_done() -> bool:
	return _phase >= 3


## parent — любой узел в дереве сцены; items и scale — породы и их масштаб в ячейке.
func start(parent: Node, items: Array[SpawnableItem], scale: PackedFloat32Array) -> void:
	var rows := items.size()
	_rows = rows
	_vp = SubViewport.new()
	_vp.size = Vector2i(CELL_PX.x * ANGLES, CELL_PX.y * rows)
	_vp.own_world_3d = true
	_vp.transparent_bg = true
	_vp.msaa_3d = Viewport.MSAA_4X
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.0, 0.0, 0.0, 0.0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.WHITE
	env.ambient_light_energy = 1.0
	env.reflected_light_source = Environment.REFLECTION_SOURCE_DISABLED
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var we := WorldEnvironment.new()
	we.environment = env
	_vp.add_child(we)
	var fw := FarTrees.FRAME_W
	var fh := FarTrees.FRAME_H
	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_ORTHOGONAL
	cam.keep_aspect = Camera3D.KEEP_HEIGHT
	cam.size = fh * rows
	cam.near = 0.1
	cam.far = 200.0
	cam.position = Vector3(fw * ANGLES * 0.5, -fh * rows * 0.5, 100.0)
	_vp.add_child(cam)
	for i in range(rows):
		var it := items[i]
		var k := scale[i]
		var aabb := it.mesh.get_aabb()
		var pad := fh * (1.0 - FarTrees.FRAME_FIT) * 0.5
		for a in range(ANGLES):
			var mi := MeshInstance3D.new()
			mi.mesh = it.mesh
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			# Строка i сверху вниз; низ модели — на pad выше низа ячейки, ствол — по центру ячейки.
			mi.position = Vector3(fw * (a + 0.5), -fh * (i + 1) + pad - aabb.position.y * k, 0.0)
			mi.rotation.y = TAU * float(a) / float(ANGLES)
			mi.scale = Vector3.ONE * k
			_vp.add_child(mi)
			_instances.append(mi)
	parent.add_child(_vp)
	_phase = 0
	_wait = 0


## Каждый кадр; true — атлас только что готов (albedo, normal заполнены).
func process() -> bool:
	if _phase >= 3 or (_vp == null and _phase < 2):
		return false
	_wait += 1
	if _wait < 4:
		return false
	_wait = 0
	if _phase == 0:
		_albedo_img = _vp.get_texture().get_image()
		var mat := ShaderMaterial.new()
		var sh := Shader.new()
		sh.code = NORMAL_SHADER_CODE
		mat.shader = sh
		for mi in _instances:
			mi.material_override = mat
		_phase = 1
		return false
	if _phase == 1:
		_normal_img = _vp.get_texture().get_image()
		_vp.queue_free()
		_vp = null
		_instances.clear()
		_task = WorkerThreadPool.add_task(_prepare, false, "tree atlas")
		_phase = 2
		return false
	if _phase == 2:
		if not WorkerThreadPool.is_task_completed(_task):
			return false
		_finish()
		return true
	return false


## Дождаться потока (перед очисткой мира и при выходе); атлас при этом готов.
func wait() -> void:
	if _phase == 2:
		_finish()


func _finish() -> void:
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	albedo = ImageTexture.create_from_image(_albedo_img)
	normal = ImageTexture.create_from_image(_normal_img)
	_albedo_img = null
	_normal_img = null
	_phase = 3
	print("Атлас пород: %d × %d, подготовка в потоке %.0f мс" % [_rows, ANGLES, _prepare_ms])


## Рабочий поток: заливка фона ячеек и мипы для обоих снимков.
func _prepare() -> void:
	var t0 := Time.get_ticks_usec()
	for img: Image in [_albedo_img, _normal_img]:
		if img.get_format() != Image.FORMAT_RGBA8:
			img.convert(Image.FORMAT_RGBA8)
	var a_data := _albedo_img.get_data()
	var n_data := _normal_img.get_data()
	var width := _albedo_img.get_width()
	for row in range(_rows):
		for col in range(ANGLES):
			_fill_cell(a_data, n_data, width, col * CELL_PX.x, row * CELL_PX.y)
	_albedo_img.set_data(_albedo_img.get_width(), _albedo_img.get_height(), false, Image.FORMAT_RGBA8, a_data)
	_normal_img.set_data(_normal_img.get_width(), _normal_img.get_height(), false, Image.FORMAT_RGBA8, n_data)
	_albedo_img.generate_mipmaps()
	_normal_img.generate_mipmaps()
	_prepare_ms = (Time.get_ticks_usec() - t0) / 1000.0


## Средний цвет и нормаль непрозрачных пикселей ячейки — в прозрачные (альфа остаётся 0).
## Альфа берётся из снимка цвета, у нормалей — та же.
static func _fill_cell(a: PackedByteArray, n: PackedByteArray, width: int, x0: int, y0: int) -> void:
	var sum := PackedInt64Array([0, 0, 0, 0, 0, 0])
	var cnt := 0
	for y in range(y0, y0 + CELL_PX.y):
		var i := (y * width + x0) * 4
		for x in range(CELL_PX.x):
			if a[i + 3] >= 128:
				sum[0] += a[i]
				sum[1] += a[i + 1]
				sum[2] += a[i + 2]
				sum[3] += n[i]
				sum[4] += n[i + 1]
				sum[5] += n[i + 2]
				cnt += 1
			i += 4
	if cnt == 0:
		return
	var f := PackedByteArray()
	for c in range(6):
		@warning_ignore("integer_division")
		f.append(int(sum[c] / cnt))
	for y in range(y0, y0 + CELL_PX.y):
		var i := (y * width + x0) * 4
		for x in range(CELL_PX.x):
			var al := a[i + 3]
			if al < 128:
				# Полупрозрачный край — смешать с заливкой по его альфе (иначе тёмная кайма от сглаживания).
				var k := float(al) / 128.0
				for c in range(3):
					a[i + c] = int(lerpf(f[c], a[i + c], k))
					n[i + c] = int(lerpf(f[c + 3], n[i + c], k))
			i += 4
