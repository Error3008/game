extends RefCounted
## Дальние деревья-пластинки на видеокарте (этап 6.2, шаг 6) поверх дальних колец (far_ring.gd).
## Каждый кадр вычислительный шейдер проходит клетки сетки крон (8 м) в квадрате вокруг точки дальности
## и ставит пластинки: место кроны — хэш клетки, роща — по шуму grove (тот же, что рисует рощи на кольцах,
## shaders/far_ring.gdshader), доля и цвет полога, порода, высота по поверхности полога. Данные берёт из текстур колец (уровень
## помельче, в квадрат которого попала точка). Лишнее отбрасывает (дальность, прореживание, вне взгляда
## камеры) и пишет экземпляры подряд в MultiMesh на видеокарте; их число — сразу в буфер команды
## отрисовки (непрямая отрисовка), процессор его не читает.
## Порода выбирается из двух главных в узле (gpu_terrain.gd, img_h.a); высота — по сетке кольца,
## без полосы перехода к уровню покрупнее.
## Вид и исчезание по дальности — материал пластинок (shaders/tree_card.gdshader, задаёт far_ring.gd).

const FarTrees := preload("res://scripts/world/far_trees.gd")

const CAPACITY := 262144           # экземпляров не больше (по 80 байт: 20 МБ видеопамяти)
const STRIDE := 20                 # чисел на экземпляр: преобразование 12, цвет 4, своё 4
const INFO_FLOATS := 124

var world : Node3D
var material : ShaderMaterial      # материал пластинок (far_ring.gd)
var mesh : Mesh                    # меш пластинки (FarTrees.make_card_mesh)
var near_start : float = 320.0
var far_end : float = 3000.0
var thin_end : float = 2200.0
var frustum_cull : bool = true

var _mm : RID
var _inst : RID
var _shader : RID
var _pipeline : RID
var _info : RID
var _counter : RID
var _uset : RID
var _ready : bool = false
var _error : String = ""
var _visible : bool = false
var _species := PackedFloat32Array()   # высота и хвойность пород (по 4 числа)
var _last_count : int = -1


## Создать MultiMesh и экземпляр в сцене; шейдер — в потоке отрисовки, когда текстуры колец готовы
## (bind). trees — породы (FarTrees.TreeSet).
func setup(trees: RefCounted) -> void:
	var ts := trees as FarTrees.TreeSet
	_species.resize(64)
	_species.fill(0.0)
	for i in mini(ts.count(), 16):
		_species[i * 4] = ts.height[i]
		_species[i * 4 + 1] = float(ts.conifer[i])
	_mm = RenderingServer.multimesh_create()
	RenderingServer.multimesh_allocate_data(_mm, CAPACITY, RenderingServer.MULTIMESH_TRANSFORM_3D, true, true, true)
	RenderingServer.multimesh_set_mesh(_mm, mesh.get_rid())
	RenderingServer.multimesh_set_custom_aabb(_mm, AABB(Vector3(-1.0e5, -1.0e4, -1.0e5), Vector3(2.0e5, 3.0e4, 2.0e5)))
	_inst = RenderingServer.instance_create2(_mm, world.get_world_3d().scenario)
	RenderingServer.instance_geometry_set_material_override(_inst, material.get_rid())
	RenderingServer.instance_geometry_set_cast_shadows_setting(_inst, RenderingServer.SHADOW_CASTING_SETTING_OFF)
	RenderingServer.instance_set_visible(_inst, false)


## Текстуры колец ([уровень][h, g, c]) — шейдер и набор входов (в потоке отрисовки).
func bind(tex_rids: Array) -> void:
	var flat : Array[RID] = []
	for lv : Array in tex_rids:
		for r : RID in lv:
			flat.append(r)
	RenderingServer.call_on_render_thread(_rt_bind.bind(flat))


func _rt_bind(flat: Array[RID]) -> void:
	var rd := RenderingServer.get_rendering_device()
	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = SOURCE % [CAPACITY, STRIDE, FarTrees.CROWN_CELL_M, FarTrees.GROVE_M, FarTrees.TONE_M,
			FarTrees.PRESENCE, FarTrees.SINK, FarTrees.GROVE_MARGIN]
	var spirv := rd.shader_compile_spirv_from_source(src)
	if spirv.compile_error_compute != "":
		_error = "шейдер пластинок не собрался: " + spirv.compile_error_compute
		return
	_shader = rd.shader_create_from_spirv(spirv)
	_pipeline = rd.compute_pipeline_create(_shader)
	var zero := PackedByteArray()
	zero.resize(INFO_FLOATS * 4)
	_info = rd.storage_buffer_create(zero.size(), zero)
	zero.resize(16)
	_counter = rd.storage_buffer_create(16, zero)
	var uniforms : Array[RDUniform] = []
	var ids : Array = [_info]
	ids.append_array(flat)
	ids.append(RenderingServer.multimesh_get_buffer_rd_rid(_mm))
	ids.append(RenderingServer.multimesh_get_command_buffer_rd_rid(_mm))
	ids.append(_counter)
	for b in ids.size():
		var u := RDUniform.new()
		var is_img := b >= 1 and b <= flat.size()
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE if is_img else RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u.binding = b
		u.add_id(ids[b])
		uniforms.append(u)
	_uset = rd.uniform_set_create(uniforms, _shader, 0)
	_ready = true


## Каждый кадр, когда кольца готовы и видны: levels — [origin, cells, tex_size, cell] по уровням.
## on = false — спрятать.
func update(on: bool, levels: Array) -> void:
	if _error != "":
		push_error("Дальние пластинки: " + _error)
		_error = ""
	var cam := world.get_viewport().get_camera_3d() if world.is_inside_tree() else null
	on = on and _ready and cam != null
	if on != _visible:
		_visible = on
		RenderingServer.instance_set_visible(_inst, on)
	if not on:
		return
	var wo := world.global_position
	RenderingServer.instance_set_transform(_inst, world.global_transform)
	var eye : Vector3 = world.call("lod_point", cam.global_position) - wo
	var f := PackedFloat32Array()
	f.resize(INFO_FLOATS)
	var b := f.to_byte_array()
	for i in 3:
		var l : Array = levels[i]
		var o : Vector2i = l[0]
		b.encode_s32(i * 32, o.x)
		b.encode_s32(i * 32 + 4, o.y)
		b.encode_s32(i * 32 + 8, int(l[1]))
		b.encode_s32(i * 32 + 12, int(l[2]))
		b.encode_float(i * 32 + 16, float(l[3]))
	b.encode_float(96, eye.x)
	b.encode_float(100, eye.y)
	b.encode_float(104, eye.z)
	b.encode_float(108, 1.0 if frustum_cull else 0.0)
	var planes := cam.get_frustum()
	for i in 6:
		var p : Plane = planes[i] if i < planes.size() else Plane(Vector3.UP, 1.0e9)
		b.encode_float(112 + i * 16, p.normal.x)
		b.encode_float(116 + i * 16, p.normal.y)
		b.encode_float(120 + i * 16, p.normal.z)
		b.encode_float(124 + i * 16, p.d - p.normal.dot(wo))
	b.encode_float(208, near_start)
	b.encode_float(212, far_end)
	b.encode_float(216, thin_end)
	b.encode_float(220, float(world.call("earth_curve")))
	var cell := FarTrees.CROWN_CELL_M
	var from := Vector2i(((Vector2(eye.x, eye.z) - Vector2.ONE * far_end) / cell).floor())
	var size := ceili(2.0 * far_end / cell) + 2
	b.encode_s32(224, from.x)
	b.encode_s32(228, from.y)
	b.encode_s32(232, size)
	b.encode_s32(236, size)
	for i in 64:
		b.encode_float(240 + i * 4, _species[i])
	RenderingServer.call_on_render_thread(_rt_run.bind(b, size))


func _rt_run(info: PackedByteArray, size: int) -> void:
	var rd := RenderingServer.get_rendering_device()
	if rd == null or not _uset.is_valid():
		return
	rd.buffer_update(_info, 0, info.size(), info)
	for mode in 2:
		var pc := PackedInt32Array([mode, 0, 0, 0]).to_byte_array()
		var cl := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(cl, _pipeline)
		rd.compute_list_bind_uniform_set(cl, _uset, 0)
		rd.compute_list_set_push_constant(cl, pc, pc.size())
		var groups := ceili(size / 8.0) if mode == 0 else 1
		rd.compute_list_dispatch(cl, groups, groups, 1)
		rd.compute_list_end()


## Замер: число пластинок прошлого расчёта (читает с видеокарты — ждёт её; только для проб).
func last_count() -> int:
	_last_count = -1
	RenderingServer.call_on_render_thread(func() -> void:
		var rd := RenderingServer.get_rendering_device()
		if _counter.is_valid():
			_last_count = rd.buffer_get_data(_counter, 4, 4).decode_u32(0))
	RenderingServer.force_sync()
	return _last_count


func free_all() -> void:
	if _inst.is_valid():
		RenderingServer.free_rid(_inst)
	_inst = RID()
	var rids : Array[RID] = [_uset, _counter, _info, _pipeline, _shader]
	_uset = RID()
	_ready = false
	RenderingServer.call_on_render_thread(func() -> void:
		var rd := RenderingServer.get_rendering_device()
		for i in rids.size():
			var r := rids[i]
			if r.is_valid() and (i > 0 or rd.uniform_set_is_valid(r)):
				rd.free_rid(r))
	if _mm.is_valid():
		RenderingServer.free_rid(_mm)
	_mm = RID()


## Шейдер: режим 0 — по нити на клетку сетки крон, режим 1 — одна нить: число в команду отрисовки.
## Рощи (hash2, vnoise, grove) — как рисунок рощ в shaders/far_ring.gdshader: правишь там — правь здесь.
const SOURCE := """#version 450
layout(local_size_x = 8, local_size_y = 8) in;
#define CAP %d
#define STRIDE %d
const float EARTH_FLAT_M = 200.0;   // = EARTH_FLAT_M в shaders/earth.gdshaderinc
const float CROWN = %.1f;
const float GROVE_M = %.1f;
const float TONE_M = %.1f;
const float PRESENCE = %.3f;
const float SINK = %.3f;
const float GROVE_MARGIN = %.3f;

struct Lv { ivec4 o; vec4 c; };   // o: начало (номер клетки), клеток по стороне, размер текстуры; c.x — клетка, м
layout(set = 0, binding = 0, std430) readonly buffer Info {
	Lv lv[3];
	vec4 eye;          // xyz — точка дальности (локальные координаты мира), w — отсекать по взгляду
	vec4 planes[6];    // плоскости взгляда камеры (наружу), локальные
	vec4 dist;         // near_start, far_end, thin_end, изгиб земли (earth.gdshaderinc, earth_curve)
	ivec4 grid;        // начало и размер квадрата клеток крон
	vec4 sp[16];       // x — высота породы, м; y — хвойное
};
layout(set = 0, binding = 1, rgba32f) uniform readonly image2D h0;
layout(set = 0, binding = 2, rgba8) uniform readonly image2D g0;
layout(set = 0, binding = 3, rgba8) uniform readonly image2D c0;
layout(set = 0, binding = 4, rgba32f) uniform readonly image2D h1;
layout(set = 0, binding = 5, rgba8) uniform readonly image2D g1;
layout(set = 0, binding = 6, rgba8) uniform readonly image2D c1;
layout(set = 0, binding = 7, rgba32f) uniform readonly image2D h2;
layout(set = 0, binding = 8, rgba8) uniform readonly image2D g2;
layout(set = 0, binding = 9, rgba8) uniform readonly image2D c2;
layout(set = 0, binding = 10, std430) writeonly buffer Out { float M[]; };
layout(set = 0, binding = 11, std430) buffer Cmd { uint C[]; };
layout(set = 0, binding = 12, std430) buffer Cnt { uint N[]; };
layout(push_constant, std430) uniform PC { int mode; int p1; int p2; int p3; } pc;

uint hash2(ivec2 c) {
	uint x = uint(c.x) * 0x8da6b343u ^ uint(c.y) * 0xd8163841u;
	x ^= x >> 16u; x *= 0x7feb352du;
	x ^= x >> 15u; x *= 0x846ca68bu;
	x ^= x >> 16u;
	return x;
}

float hashf(ivec2 c) { return float(hash2(c) & 65535u) / 65535.0; }

float vnoise(vec2 p) {
	vec2 fl = floor(p);
	ivec2 i = ivec2(fl);
	vec2 f = p - fl;
	f = f * f * (3.0 - 2.0 * f);
	float a = hashf(i);
	float b = hashf(i + ivec2(1, 0));
	float c = hashf(i + ivec2(0, 1));
	float d = hashf(i + ivec2(1, 1));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float grove(vec2 p) {
	return vnoise(p / GROVE_M) * 0.65 + vnoise(p / (GROVE_M * 0.4) + vec2(17.3, 5.1)) * 0.35;
}

vec4 H(int l, ivec2 t) { return l == 0 ? imageLoad(h0, t) : l == 1 ? imageLoad(h1, t) : imageLoad(h2, t); }
vec4 G(int l, ivec2 t) { return l == 0 ? imageLoad(g0, t) : l == 1 ? imageLoad(g1, t) : imageLoad(g2, t); }
vec4 Cc(int l, ivec2 t) { return l == 0 ? imageLoad(c0, t) : l == 1 ? imageLoad(c1, t) : imageLoad(c2, t); }

ivec2 tx(int l, ivec2 gc) { int T = lv[l].o.w; return ((gc %% T) + T) %% T; }

void main() {
	if (pc.mode == 1) {
		uint n = N[0];
		C[1] = min(n, uint(CAP));
		N[1] = n;
		N[0] = 0u;
		return;
	}
	ivec2 g = ivec2(gl_GlobalInvocationID.xy);
	if (g.x >= grid.z || g.y >= grid.w) return;
	ivec2 cc = grid.xy + g;
	bool thin = ((cc.x + cc.y) & 1) == 1;
	uint gh = hash2(cc + ivec2(7919, 104729));
	float pres = float(gh >> 16u) / 65535.0;
	if (pres > PRESENCE) return;
	uint h1v = hash2(cc);
	float rx = float(h1v & 65535u) / 65535.0;
	float rz = float(h1v >> 16u) / 65535.0;
	float rr = float(gh & 65535u) / 65535.0;
	vec2 p = (vec2(cc) + vec2(0.2 + 0.6 * rx, 0.2 + 0.6 * rz)) * CROWN;
	float d = length(p - eye.xz);
	if (d < dist.x || d > dist.y || (thin && d > dist.z)) return;
	// Уровень помельче, в квадрат которого попала точка.
	int l = -1;
	vec2 lp;
	ivec2 n0;
	for (int i = 0; i < 3; i++) {
		lp = p / lv[i].c.x;
		n0 = ivec2(floor(lp));
		ivec2 o = lv[i].o.xy;
		if (n0.x >= o.x && n0.y >= o.y && n0.x < o.x + lv[i].o.z && n0.y < o.y + lv[i].o.z) { l = i; break; }
	}
	if (l < 0) return;
	float fx = lp.x - float(n0.x);
	float fz = lp.y - float(n0.y);
	ivec2 t00 = tx(l, n0);
	vec4 gg = G(l, t00);
	float a = gg.a;
	if (a <= 0.01) return;
	if (grove(p) < 1.0 - a + GROVE_MARGIN) return;
	vec4 h00 = H(l, t00);
	if (h00.a < 0.0) return;
	int code = int(h00.a + 0.5);
	float share = float(code >> 8) / 1023.0;
	int spc = (pres / PRESENCE) < share ? (code & 15) : ((code >> 4) & 15);
	vec4 h10 = H(l, tx(l, n0 + ivec2(1, 0)));
	vec4 h01 = H(l, tx(l, n0 + ivec2(0, 1)));
	vec4 h11 = H(l, tx(l, n0 + ivec2(1, 1)));
	float y00 = h00.r + h00.g;
	float y10 = h10.r + h10.g;
	float y01 = h01.r + h01.g;
	float y11 = h11.r + h11.g;
	float y;
	float ch;
	if (fx + fz <= 1.0) {
		y = y00 + fx * (y10 - y00) + fz * (y01 - y00);
		ch = h00.g + fx * (h10.g - h00.g) + fz * (h01.g - h00.g);
	} else {
		y = y11 + (1.0 - fx) * (y01 - y11) + (1.0 - fz) * (y10 - y11);
		ch = h11.g + (1.0 - fx) * (h01.g - h11.g) + (1.0 - fz) * (h10.g - h11.g);
	}
	float sc = mix(0.8, 1.25, rr);
	float hh = sp[spc].x * sc;
	y -= hh * SINK;
	if (eye.w > 0.5) {
		float bend = max(d - EARTH_FLAT_M, 0.0);   // рисуется ниже (earth_drop)
		vec3 c = vec3(p.x, y + hh * 0.5 - bend * bend * dist.w, p.y);
		float r = hh * 1.2;
		for (int i = 0; i < 6; i++) {
			if (dot(planes[i].xyz, c) - planes[i].w > r) return;
		}
	}
	bool conifer = sp[spc].y > 0.5;
	float w = hh * (conifer ? 0.42 : 0.6);
	vec3 col = Cc(l, t00).rgb;
	float tn = vnoise(p / TONE_M + vec2(3.7, 11.2));
	float tint = 0.85 + 0.3 * rr;
	vec4 cl = vec4(col.r * mix(0.8, 1.2, tn) * tint, col.g * mix(0.85, 1.15, tn) * tint,
			col.b * mix(0.9, 1.1, tn) * tint, (float(spc) + 0.5 + (thin ? 16.0 : 0.0)) / 32.0);
	float yaw = fract(rr * 7.31 + rx * 3.17 + rz * 5.03) * 6.28318530718;
	float cy = cos(yaw) * w;
	float sy = sin(yaw) * w;
	uint idx = atomicAdd(N[0], 1u);
	if (idx >= uint(CAP)) return;
	int o = int(idx) * STRIDE;
	M[o + 0] = cy;  M[o + 1] = 0.0; M[o + 2] = sy;  M[o + 3] = p.x;
	M[o + 4] = 0.0; M[o + 5] = hh;  M[o + 6] = 0.0; M[o + 7] = y;
	M[o + 8] = -sy; M[o + 9] = 0.0; M[o + 10] = cy; M[o + 11] = p.y;
	M[o + 12] = cl.r; M[o + 13] = cl.g; M[o + 14] = cl.b; M[o + 15] = cl.a;
	M[o + 16] = ch; M[o + 17] = 0.0; M[o + 18] = 0.0; M[o + 19] = 0.0;
}
"""
