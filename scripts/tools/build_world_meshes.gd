extends SceneTree
## Сборка мешей окружения (этап 5) из `models/*.glb` в `meshes/<имя>.res` с общими материалами.
## Запуск (из корня проекта, после того как редактор импортировал .glb):
##   python3 scripts/tools/run_headless.py res://scripts/tools/build_world_meshes.gd
## Только одна группа (остальные файлы не трогаются): … build_world_meshes.gd -- reed
## Что делает:
## 1. Палитры: у моделей одной группы палитры одинаковые (копии могли дополняться между экспортами) —
##    берётся одна общая (первая, в которой цвета всех используемых моделями пикселей совпадают
##    с их собственными копиями), исходный PNG читается без сжатия и встраивается в материал.
## 2. Материалы `materials/world/M_<группа>.tres`: фильтр «ближайший» без мип-уровней (палитра не
##    размывается вдали); «ветер» — шейдер деревьев tree.gdshader (двусторонний), иначе StandardMaterial3D.
## 3. Меши `meshes/<модель>.res` с общим материалом. Трава — без материала (красит шейдер травы),
##    нормали вверх.
## 4. Упрощённые копии для среднего пояса `meshes/<модель>_far.res` (берёт mid_objects.gd):
##    FAR_HAND — готовые простые модели владельца `models/<модель>_lod1.glb`;
##    FAR_AUTO — встроенное упрощение Godot (ImporterMesh.generate_lods), самый грубый уровень,
##    где треугольников не меньше FAR_AUTO_MIN от исходного (грубее форма портится).
## 5. Маска ствола для ветра (tree.gdshader): вершинам с клетками коры палитры (группа, "trunk") —
##    цвет вершины красный (ствол почти не качается), кроне — белый, как у старых tree_1..3; у места,
##    где крона сидит на стволе, — переход (1, w, w), w растёт с расстоянием до ствола (TRUNK_BLEND_M),
##    чтобы крона там двигалась вместе со стволом и не отрывалась от него.
## 6. Висячие пряди ивы (группа, "strands" — модели): отметка для ветра-маятника (tree.gdshader), см. _mark_strands.
## Печатает размеры: высоту, радиус кроны и радиус основания (у земли) — для настроек SpawnableItem.

const TREE_SHADER := preload("res://shaders/tree.gdshader")
const OUT_MESH_DIR := "res://meshes/"
const OUT_MAT_DIR := "res://materials/world/"

## Группа: модели, палитра (имя PNG без модели), ветер, двусторонность (для StandardMaterial3D).
## Любое число из WIND можно задать группе своё (тростник: корень стоит, гнётся верх).
const GROUPS : Array[Dictionary] = [
	{"mat": "boulder", "palette": "boulder_palette", "wind": false, "two_sided": true,
		"models": ["boulder_1", "boulder_2", "boulder_big"]},
	{"mat": "bush", "palette": "bush_palette", "wind": true, "two_sided": true, "trunk": [3],
		"models": ["bush_1", "bush_pine", "bush_dry", "spruce_1", "spruce_2"]},
	{"mat": "tree", "palette": "tree_palette", "wind": true, "two_sided": true, "trunk": [0, 1, 5, 6, 9, 10, 12],
		"strands": ["willow_1", "willow_2"],
		"models": ["pine_1", "birch_1", "spruce_dead", "willow_1", "willow_2"]},
	{"mat": "wood", "palette": "wood_palette", "wind": false, "two_sided": true,
		"models": ["log_1", "stump_1", "branches_1"]},
	{"mat": "flower", "palette": "flower_palette", "wind": true, "two_sided": true,
		"models": ["flowers_1", "flowers_2", "flowers_3"]},
	{"mat": "misc", "palette": "misc_palette", "wind": false, "two_sided": false,
		"models": ["mushroom_1", "cactus_1"]},
	{"mat": "fern", "palette": "misc_palette", "wind": true, "two_sided": true,
		"models": ["fern_1"]},
	{"mat": "reed", "palette": "reed_palette", "wind": true, "two_sided": true, "stiffness": 1.2,
		"models": ["reed_1", "reed_2"]},
]
## Трава: без материала.
const GRASS_MODELS : Array[String] = ["grass_2", "grass_tall"]
## Упрощённые копии для среднего пояса (см. п. 4 выше).
const FAR_HAND : Array[String] = ["spruce_1", "spruce_2", "pine_1", "willow_1"]
const FAR_AUTO : Array[String] = ["tree_1", "tree_2", "tree_3", "birch_1", "spruce_dead", "boulder_big"]
const FAR_AUTO_MIN := 0.3
## Клетки коры в палитрах (поле "trunk" группы): деревья — 0, 1 сосна, 5, 6 берёза (кора и полоски),
## 9, 10 сухая ель, 12 ива; кусты — 3 (стволы елей и куста).
## Расстояние от ствола, на котором крона качается уже в полную силу: м, но не больше доли высоты
## модели (у куста в метр переход на весь куст его бы почти остановил).
const TRUNK_BLEND_M := 1.5
const TRUNK_BLEND_K := 0.35
## Размах конца пряди, м: STRAND_SWING_K · длина^STRAND_SWING_P (ива 3,5–5 м — 27–35 см, малая 0,8 м — ~11 см).
const STRAND_SWING_K := 0.13
const STRAND_SWING_P := 0.6
## Ветер для новых моделей (как у tree_shader_material.tres, кроме текстуры).
const WIND := {"wind_strength": 0.05, "wind_speed": 1.5, "wind_direction": Vector2(1, 0.5),
		"stiffness": 0.5, "trunk_flexibility": 0.2}

var _errors := 0


func _initialize() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_MAT_DIR))
	var only := OS.get_cmdline_user_args()
	for g: Dictionary in GROUPS:
		if only.is_empty() or only.has(g["mat"]):
			_build_group(g)
	if not only.is_empty():
		for g: Dictionary in GROUPS:
			for m: String in g["models"]:
				if only.has(g["mat"]) and FAR_HAND.has(m):
					_build_far_hand(m)
				elif only.has(g["mat"]) and FAR_AUTO.has(m):
					_build_far_auto(m)
		print("ИТОГ: ошибок %d (только %s)" % [_errors, ", ".join(only)])
		quit(1 if _errors > 0 else 0)
		return
	for m: String in GRASS_MODELS:
		var mesh := _source_mesh(m)
		if mesh == null:
			continue
		_save_mesh(_grass_mesh(mesh), m)
	print("упрощённые копии для среднего пояса:")
	for m: String in FAR_HAND:
		_build_far_hand(m)
	for m: String in FAR_AUTO:
		_build_far_auto(m)
	print("ИТОГ: ошибок %d" % _errors)
	quit(1 if _errors > 0 else 0)


func _build_group(g: Dictionary) -> void:
	var models : Array = g["models"]
	var meshes := {}
	var own := {}
	for m: String in models:
		var mesh := _source_mesh(m)
		var img := _load_png("res://models/%s_%s.png" % [m, g["palette"]])
		if mesh == null or img == null:
			return
		meshes[m] = mesh
		own[m] = img
	# Общая палитра: первая копия, которая для всех моделей даёт те же цвета в их пикселях.
	var chosen : Image = null
	var chosen_from := ""
	for cand: String in models:
		var ok := true
		for m: String in models:
			if not _same_used_pixels(meshes[m], own[m], own[cand]):
				ok = false
				break
		if ok:
			chosen = own[cand]
			chosen_from = cand
			break
	if chosen == null:
		push_error("группа %s: нет общей палитры — копии расходятся в используемых пикселях" % g["mat"])
		_errors += 1
		return
	var tex := ImageTexture.create_from_image(chosen)
	var mat_path := OUT_MAT_DIR + "M_%s.tres" % g["mat"]
	var mat : Material
	if g["wind"]:
		var sm := ShaderMaterial.new()
		sm.shader = TREE_SHADER
		sm.set_shader_parameter("albedo_texture", tex)
		for k: String in WIND:
			sm.set_shader_parameter(k, g.get(k, WIND[k]))
		mat = sm
	else:
		var st := StandardMaterial3D.new()
		st.albedo_texture = tex
		st.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
		st.roughness = 1.0
		st.cull_mode = BaseMaterial3D.CULL_DISABLED if g["two_sided"] else BaseMaterial3D.CULL_BACK
		mat = st
	var err := ResourceSaver.save(mat, mat_path, ResourceSaver.FLAG_CHANGE_PATH)
	if err != OK:
		push_error("не сохранить %s: %d" % [mat_path, err])
		_errors += 1
		return
	print("материал %s: палитра %d×%d из %s, %s" % [mat_path, chosen.get_width(), chosen.get_height(),
			chosen_from, "ветер" if g["wind"] else ("двусторонний" if g["two_sided"] else "односторонний")])
	for m: String in models:
		var mesh : ArrayMesh = meshes[m]
		if g.has("trunk"):
			mesh = _with_trunk_mask(mesh, g["trunk"], chosen.get_width(), (g.get("strands", []) as Array).has(m))
		for s in range(mesh.get_surface_count()):
			mesh.surface_set_material(s, mat)
		_save_mesh(mesh, m)


## Готовая простая модель `<m>_lod1.glb` с материалом полной модели.
func _build_far_hand(m: String) -> void:
	var full := load(OUT_MESH_DIR + m + ".res") as ArrayMesh
	var mesh := _source_mesh(m + "_lod1")
	if full == null or mesh == null:
		return
	for g: Dictionary in GROUPS:
		if g.has("trunk") and (g["models"] as Array).has(m):
			var pal := _load_png("res://models/%s_lod1_%s.png" % [m, g["palette"]])
			if pal == null:
				return
			mesh = _with_trunk_mask(mesh, g["trunk"], pal.get_width())
	for s in range(mesh.get_surface_count()):
		mesh.surface_set_material(s, full.surface_get_material(0))
	_save_mesh(mesh, m + "_far")


## Встроенное упрощение Godot: самый грубый уровень, где треугольников не меньше FAR_AUTO_MIN.
func _build_far_auto(m: String) -> void:
	var full := load(OUT_MESH_DIR + m + ".res") as ArrayMesh
	if full == null or full.get_surface_count() != 1:
		push_error("упрощение %s: нет меша или поверхностей не 1" % m)
		_errors += 1
		return
	var arrs := full.surface_get_arrays(0)
	var n0 := (arrs[Mesh.ARRAY_INDEX] as PackedInt32Array).size()
	var im := ImporterMesh.new()
	im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arrs)
	im.generate_lods(180.0, 60.0, [])
	var best := PackedInt32Array()
	for l in range(im.get_surface_lod_count(0)):
		var ind := im.get_surface_lod_indices(0, l)
		if ind.size() >= n0 * FAR_AUTO_MIN:
			best = ind
	if best.is_empty():
		push_error("упрощение %s: Godot не дал подходящего уровня" % m)
		_errors += 1
		return
	var a2 := im.get_surface_arrays(0)
	a2[Mesh.ARRAY_INDEX] = best
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a2)
	mesh.surface_set_material(0, full.surface_get_material(0))
	_save_mesh(mesh, m + "_far")


## Трава: без материала (красит шейдер травы) и с нормалями строго вверх — пучок освещается как земля
## под ним (как старая grass.res); с настоящими нормалями плоские травинки сбоку выходят тёмными.
func _grass_mesh(src: ArrayMesh) -> ArrayMesh:
	var out := ArrayMesh.new()
	for s in range(src.get_surface_count()):
		var arrs := src.surface_get_arrays(s)
		var normals := PackedVector3Array()
		normals.resize((arrs[Mesh.ARRAY_VERTEX] as PackedVector3Array).size())
		normals.fill(Vector3.UP)
		arrs[Mesh.ARRAY_NORMAL] = normals
		arrs[Mesh.ARRAY_TANGENT] = null
		out.add_surface_from_arrays(src.surface_get_primitive_type(s), arrs)
	return out


## Копия меша с маской ствола в цвете вершин: красный — вершина на клетке коры палитры (по UV.x),
## крона — (1, w, w), w = плавно от 0 у ствола до 1 на TRUNK_BLEND_M (не больше TRUNK_BLEND_K высоты)
## от ближайшей вершины ствола.
## Уровни упрощения (LOD) пересчитываются заново, как при импорте .glb.
## strands — ещё и отметить висячие пряди (_mark_strands).
func _with_trunk_mask(src: ArrayMesh, cells: Array, palette_w: int, strands: bool = false) -> ArrayMesh:
	var trunk_pts := PackedVector3Array()
	for s in range(src.get_surface_count()):
		var a := src.surface_get_arrays(s)
		var uv_s : PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
		var v_s : PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		for i in uv_s.size():
			if cells.has(clampi(int(uv_s[i].x * palette_w), 0, palette_w - 1)):
				trunk_pts.append(v_s[i])
	var blend := minf(TRUNK_BLEND_M, TRUNK_BLEND_K * src.get_aabb().size.y)
	var im := ImporterMesh.new()
	var trunk := 0
	var blended := 0
	var total := 0
	for s in range(src.get_surface_count()):
		var arrs := src.surface_get_arrays(s)
		var uvs : PackedVector2Array = arrs[Mesh.ARRAY_TEX_UV]
		var verts : PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
		var cols := PackedColorArray()
		cols.resize(uvs.size())
		for i in uvs.size():
			if cells.has(clampi(int(uvs[i].x * palette_w), 0, palette_w - 1)):
				cols[i] = Color(1, 0, 0)
				trunk += 1
				continue
			var d := INF
			for p in trunk_pts:
				d = minf(d, verts[i].distance_to(p))
			var w := smoothstep(0.0, blend, d)
			cols[i] = Color(1, w, w)
			blended += 1 if w < 0.999 else 0
		total += uvs.size()
		if strands:
			_mark_strands(arrs, cols)
		arrs[Mesh.ARRAY_COLOR] = cols
		im.add_surface(src.surface_get_primitive_type(s), arrs, [], {}, src.surface_get_material(s),
				src.surface_get_name(s))
	im.generate_lods(60.0, 25.0, [])
	print("  маска ствола: ствол %d, переход %d из %d вершин" % [trunk, blended, total])
	return im.get_mesh()


## Висячие пряди: конец — вершина кроны ниже всех своих соседей, которых ровно три (у низа купола их больше);
## середина — эти три соседа; корень — вершины купола над серединой (сами не отмечаются, прядь на них висит).
## Пишет UV2 = (насколько вершина ниже корня, м; размах, м) и сдвиг качания пряди в альфу цвета (0…1).
## Размах растёт от корня к концу; у остальных вершин UV2 = 0 — ветер обычный.
func _mark_strands(arrs: Array, cols: PackedColorArray) -> void:
	var verts : PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
	var idx : PackedInt32Array = arrs[Mesh.ARRAY_INDEX]
	# Вершины грани не общие (жёсткие нормали) — соседи ищутся по месту вершины.
	var near := {}
	for t in range(0, idx.size(), 3):
		for a in 3:
			if cols[idx[t + a]].g == 0.0:
				continue
			var ka := verts[idx[t + a]].snappedf(0.001)
			var set_a : Dictionary = near.get_or_add(ka, {})
			for b in 3:
				if b != a:
					set_a[verts[idx[t + b]].snappedf(0.001)] = true
	var mark := {}
	var count := 0
	var longest := 0.0
	for tip: Vector3 in near:
		var mids : Array = (near[tip] as Dictionary).keys()
		if mids.size() != 3 or mids.any(func(m: Vector3) -> bool: return m.y <= tip.y + 0.05):
			continue
		var root_y := 0.0
		var roots := 0
		for m: Vector3 in mids:
			for r: Vector3 in near[m]:
				if r != tip and not mids.has(r):
					root_y += r.y
					roots += 1
		if roots == 0:
			continue
		root_y /= roots
		var length := root_y - tip.y
		var swing := STRAND_SWING_K * pow(length, STRAND_SWING_P)
		var shift := fposmod(count * 0.618034, 1.0)
		for v: Vector3 in mids + [tip]:
			var drop := maxf(root_y - v.y, 0.01)
			mark[v] = Vector3(drop, swing * pow(drop / length, 1.3), shift)
		count += 1
		longest = maxf(longest, length)
	var uv2 := PackedVector2Array()
	uv2.resize(verts.size())
	for i in verts.size():
		var k := verts[i].snappedf(0.001)
		if mark.has(k) and cols[i].g > 0.0:
			var e : Vector3 = mark[k]
			uv2[i] = Vector2(e.x, e.y)
			cols[i].a = e.z
	arrs[Mesh.ARRAY_TEX_UV2] = uv2
	print("  прядей %d, самая длинная %.2f м" % [count, longest])


## Меш из импортированной модели (копия, чтобы не трогать кэш импорта).
func _source_mesh(model: String) -> ArrayMesh:
	var path := "res://models/%s.glb" % model
	var ps := load(path) as PackedScene
	if ps == null:
		push_error("нет модели %s (импортирована ли редактором?)" % path)
		_errors += 1
		return null
	var root := ps.instantiate()
	var found : Array[MeshInstance3D] = []
	_find_meshes(root, found)
	var result : ArrayMesh = null
	if found.size() != 1:
		push_error("%s: мешей %d, ожидался 1" % [path, found.size()])
		_errors += 1
	else:
		var mi := found[0]
		# Сдвиг/поворот/масштаб узлов от корня до меша в .res не попадёт — модель должна быть «применена».
		var t := Transform3D.IDENTITY
		var n : Node = mi
		while n != root:
			t = (n as Node3D).transform * t if n is Node3D else t
			n = n.get_parent()
		if not t.is_equal_approx(Transform3D.IDENTITY):
			print("  ВНИМАНИЕ %s: у узлов меша есть сдвиг/поворот/масштаб %s — в .res он не попадёт" % [model, t])
		result = (mi.mesh as ArrayMesh).duplicate(true) as ArrayMesh
	root.free()
	return result


func _find_meshes(n: Node, out: Array[MeshInstance3D]) -> void:
	if n is MeshInstance3D:
		out.append(n)
	for c in n.get_children():
		_find_meshes(c, out)


## Исходный PNG без сжатия импорта.
func _load_png(res_path: String) -> Image:
	var img := Image.load_from_file(ProjectSettings.globalize_path(res_path))
	if img == null:
		push_error("нет палитры %s" % res_path)
		_errors += 1
	return img


## Цвета в пикселях, куда смотрят UV меша, в палитре a и b совпадают.
func _same_used_pixels(mesh: ArrayMesh, a: Image, b: Image) -> bool:
	if a.get_size() != b.get_size():
		return false
	for s in range(mesh.get_surface_count()):
		var uvs : PackedVector2Array = mesh.surface_get_arrays(s)[Mesh.ARRAY_TEX_UV]
		for uv in uvs:
			var px := clampi(int(uv.x * a.get_width()), 0, a.get_width() - 1)
			var py := clampi(int(uv.y * a.get_height()), 0, a.get_height() - 1)
			if not a.get_pixel(px, py).is_equal_approx(b.get_pixel(px, py)):
				return false
	return true


func _save_mesh(mesh: ArrayMesh, model: String) -> void:
	var path := OUT_MESH_DIR + model + ".res"
	var err := ResourceSaver.save(mesh, path)
	if err != OK:
		push_error("не сохранить %s: %d" % [path, err])
		_errors += 1
		return
	# Размеры для настроек объекта: высота, радиус кроны, радиус у земли (вершины ниже 0,3 м).
	var crown := 0.0
	var base := 0.0
	var top := -INF
	var tris := 0
	for s in range(mesh.get_surface_count()):
		var arrs := mesh.surface_get_arrays(s)
		var verts : PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
		var idx : PackedInt32Array = arrs[Mesh.ARRAY_INDEX]
		tris += (idx.size() if idx.size() > 0 else verts.size()) / 3
		for v in verts:
			var r := Vector2(v.x, v.z).length()
			crown = maxf(crown, r)
			top = maxf(top, v.y)
			if v.y < 0.3:
				base = maxf(base, r)
	print("  %-12s треуг. %4d  высота %5.2f  радиус кроны %5.2f  у земли %5.2f" % [model, tris, top, crown, base])
