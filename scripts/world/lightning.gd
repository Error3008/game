extends Node3D
## Гроза (этап 11): молнии там, где на карте погоды гроза, вспышка и гром. Урона нет, в снегу молний нет.
## Молния — ломаная от тучи к земле, каждый раз новая. Вспышка — отдельный свет без теней и подсветка туч рядом;
## небо не пересчитывается. Гром приходит с задержкой по расстоянию (thunder_audio.gd).

const Weather := preload("res://scripts/weather.gd")
const WeatherMap := preload("res://scripts/world/weather_map.gd")
const Clouds := preload("res://scripts/world/clouds.gd")
const ThunderAudio := preload("res://scripts/fx/thunder_audio.gd")
const BOLT_SHADER := preload("res://shaders/lightning.gdshader")
const GLOW_SHADER := preload("res://shaders/lightning_glow.gdshader")

const TRIES := 6               ## мест на одну попытку: дальняя гроза тоже сверкает
const RISE_S := 0.045          ## молния доходит до земли, свет разгорается
const FADE_S := 0.10
const LIFE_S := 0.8
const ECHO := 0.5              ## второй, слабый всполох
const INTO_CLOUD_M := 90.0     ## верх спрятан в туче
const INTO_GROUND_M := 12.0    ## низ — в земле: дальний рельеф грубее настоящего
const FLASH_FAR_M := 2400.0    ## на таком расстоянии свет вспышки слабее в e раз

@export var weather: Weather
@export var clouds: Clouds
@export var pause_min_s: float = 5.0    ## между молниями в разгар грозы
@export var pause_max_s: float = 14.0
@export var near_m: float = 220.0       ## ближе к камере не бьёт
@export var far_m: float = 6500.0
@export var flash_energy: float = 1.5   ## свет от близкой молнии на земле
@export var cloud_flash: float = 0.9    ## подсветка туч вокруг молнии
@export var sky_flash: float = 0.45     ## зарево

var strikes: int = 0
var last_distance: float = 0.0

var _rng := RandomNumberGenerator.new()
var _left_s: float = 5.0
var _age: float = LIFE_S
var _echo_s: float = 0.2
var _foot := Vector3.ZERO      ## в координатах мира: перенос начала координат её не касается
var _height: float = 1.0
var _bolt := MeshInstance3D.new()
var _glow := MeshInstance3D.new()
var _light := DirectionalLight3D.new()
var _bolt_mat := ShaderMaterial.new()
var _glow_mat := ShaderMaterial.new()
var _audio := ThunderAudio.new()


func _ready() -> void:
	_rng.randomize()
	top_level = true
	_bolt_mat.shader = BOLT_SHADER
	_bolt_mat.render_priority = 2
	_glow_mat.shader = GLOW_SHADER
	_bolt.material_override = _bolt_mat
	_bolt.extra_cull_margin = 100.0
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	_glow.mesh = quad
	_glow.material_override = _glow_mat
	_glow.custom_aabb = AABB(Vector3.ONE * -4000.0, Vector3.ONE * 8000.0)
	for node: MeshInstance3D in [_bolt, _glow]:
		node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		node.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
		node.visible = false
		add_child(node)
	_light.shadow_enabled = false
	_light.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	_light.light_color = Color(0.78, 0.85, 1.0)
	_light.light_specular = 0.4
	_light.light_cull_mask = 0xFFFFF & ~Clouds.LAYER   # тучи светятся сами, вокруг молнии
	_light.visible = false
	add_child(_light)
	add_child(_audio)


func _exit_tree() -> void:
	if clouds != null and clouds.material != null:
		clouds.material.set_shader_parameter(&"flash", 0.0)


func _process(delta: float) -> void:
	_left_s -= delta
	if _left_s <= 0.0:
		_left_s = _rng.randf_range(pause_min_s, pause_max_s)
		_try_strike()
	if _age < LIFE_S:
		_age += delta
		_show()


## Ищет место: чем сильнее там гроза, тем вероятнее молния. Близкие места выпадают чаще далёких.
func _try_strike() -> void:
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null or weather.map.sampler == null or not clouds.is_shown():
		return
	var eye: Vector3 = weather.world.to_local(cam.global_position)
	for i in TRIES:
		var share: float = _rng.randf()
		var pos: Vector2 = Vector2(eye.x, eye.z) + Vector2.from_angle(_rng.randf() * TAU) * lerpf(near_m, far_m, share * sqrt(share))
		if _rng.randf() < weather.map.at(pos).storm:
			strike(pos)
			return


## Молния в точку мира (x, z).
func strike(pos: Vector2) -> void:
	var map: WeatherMap = weather.map
	_foot = Vector3(pos.x, maxf(map.sampler.height_m(pos), 0.0) - INTO_GROUND_M, pos.y)
	_height = maxf(clouds.belly(pos, map.fall_of(map.value_now(pos))) + INTO_CLOUD_M - _foot.y, 100.0)
	_bolt.mesh = build_mesh(_height, _rng)
	_echo_s = _rng.randf_range(0.17, 0.28)
	_age = 0.0
	strikes += 1
	var eye: Vector3 = get_viewport().get_camera_3d().global_position
	var foot: Vector3 = weather.world.to_global(_foot)
	# ближайшая к камере точка столба: оттуда первым приходит гром
	last_distance = eye.distance_to(Vector3(foot.x, clampf(eye.y, foot.y, foot.y + _height), foot.z))
	_audio.clap(last_distance, foot - eye)
	_show()


func _show() -> void:
	var now: float = brightness(_age, _echo_s)
	var lit: bool = _age < LIFE_S
	_bolt.visible = lit
	_glow.visible = lit
	_light.visible = lit
	clouds.material.set_shader_parameter(&"flash", now * cloud_flash if lit else 0.0)
	var cam: Camera3D = get_viewport().get_camera_3d()
	if not lit or cam == null:
		return
	var foot: Vector3 = weather.world.to_global(_foot)
	var top: Vector3 = foot + Vector3.UP * _height
	_bolt.global_position = foot
	_glow.global_position = top
	_bolt_mat.set_shader_parameter(&"power", now)
	_bolt_mat.set_shader_parameter(&"grown", _age / RISE_S)
	_glow_mat.set_shader_parameter(&"power", now * sky_flash * exp(-last_distance / 6000.0))
	_glow_mat.set_shader_parameter(&"radius_m", 900.0 + 0.3 * last_distance)
	clouds.material.set_shader_parameter(&"flash_at", top)
	# свет идёт от молнии, но не положе 35°: иначе дальняя вспышка освещает одни стволы
	var from: Vector3 = foot - cam.global_position
	from.y = 0.0
	from = from.normalized() + Vector3.UP * maxf(0.7, _height / maxf(from.length(), 1.0))
	_light.global_basis = Basis.looking_at(-from.normalized(), Vector3.RIGHT if absf(from.normalized().y) > 0.99 else Vector3.UP)
	_light.light_energy = flash_energy * now * exp(-last_distance / FLASH_FAR_M)


## Яркость вспышки 0…1: быстро, но без удара разгорается, гаснет, и ещё раз слабее.
static func brightness(age: float, echo_s: float) -> float:
	return clampf(_pulse(age) + ECHO * _pulse(age - echo_s), 0.0, 1.0) * smoothstep(LIFE_S, LIFE_S * 0.7, age)


static func _pulse(t: float) -> float:
	if t <= 0.0:
		return 0.0
	return smoothstep(0.0, RISE_S, t) * exp(-maxf(t - RISE_S, 0.0) / FADE_S)


## Ломаная от a к b: середина каждого отрезка сдвигается вбок, с каждым разом слабее.
static func crooked(a: Vector3, b: Vector3, times: int, bend: float, rng: RandomNumberGenerator) -> PackedVector3Array:
	var line: PackedVector3Array = [a, b]
	var shift: float = a.distance_to(b) * bend
	for i in times:
		var next: PackedVector3Array = [line[0]]
		for k in line.size() - 1:
			var side := Vector3(rng.randf_range(-1.0, 1.0), rng.randf_range(-0.35, 0.35), rng.randf_range(-1.0, 1.0))
			next.append(line[k].lerp(line[k + 1], rng.randf_range(0.35, 0.65)) + side * shift)
			next.append(line[k + 1])
		line = next
		shift *= 0.52
	return line


## Молния высотой height: низ в нуле, верх чуть в стороне. Ветви отходят вниз и вбок и сходят на нет.
static func build_mesh(height: float, rng: RandomNumberGenerator) -> ArrayMesh:
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	var verts := PackedVector3Array()
	var dirs := PackedVector3Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var index := PackedInt32Array()
	var add := func(line: PackedVector3Array, from: float, to: float, width: float, tip: float) -> void:
		var n: int = line.size()
		for i in n:
			var k: float = float(i) / (n - 1)
			var dir: Vector3 = (line[mini(i + 1, n - 1)] - line[maxi(i - 1, 0)]).normalized()
			for side: float in [-1.0, 1.0]:
				verts.append(line[i])
				dirs.append(dir)
				uv.append(Vector2(side, lerpf(from, to, k)))
				uv2.append(Vector2(lerpf(width, tip, k), 0.0))
			if i > 0:
				var v: int = verts.size() - 4
				index.append_array(PackedInt32Array([v, v + 1, v + 2, v + 2, v + 1, v + 3]))
	var top := Vector3(rng.randf_range(-0.16, 0.16), 1.0, rng.randf_range(-0.16, 0.16)) * height
	var trunk: PackedVector3Array = crooked(top, Vector3.ZERO, 5, 0.15, rng)
	add.call(trunk, 0.0, 1.0, 1.0, 0.75)
	for b in rng.randi_range(4, 7):
		var at: int = rng.randi_range(int(trunk.size() * 0.12), int(trunk.size() * 0.75))
		var share: float = float(at) / (trunk.size() - 1)
		var size: float = height * rng.randf_range(0.14, 0.34) * (1.0 - share * 0.5)
		var out: Vector2 = Vector2.from_angle(rng.randf() * TAU) * rng.randf_range(0.6, 1.1)
		var tip: Vector3 = trunk[at] + Vector3(out.x, -1.0, out.y).normalized() * size
		var branch: PackedVector3Array = crooked(trunk[at], tip, 3, 0.16, rng)
		add.call(branch, share, minf(share + 0.3, 1.0), 0.5, 0.0)
		if rng.randf() < 0.5:
			var twig_out: Vector2 = out.rotated(rng.randf_range(-1.2, 1.2))
			var twig_tip: Vector3 = branch[3] + Vector3(twig_out.x, -0.8, twig_out.y).normalized() * size * 0.45
			add.call(crooked(branch[3], twig_tip, 2, 0.12, rng), minf(share + 0.12, 1.0), minf(share + 0.3, 1.0), 0.3, 0.0)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = dirs
	arrays[Mesh.ARRAY_TEX_UV] = uv
	arrays[Mesh.ARRAY_TEX_UV2] = uv2
	arrays[Mesh.ARRAY_INDEX] = index
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
