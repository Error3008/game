extends RefCounted
## Формула мира на видеокарте (этап 6.2): та же логика, что в TerrainSampler (материк, горы, холмы,
## климат, слои биомов, цвет издали, полог), в вычислительном шейдере. Только для дальней земли «для глаз»:
## источник истины — процессор (TerrainSampler); совпадение — до сантиметров, не до бита.
## Шумы — официальная шейдерная версия FastNoiseLite (gpu_noise_glsl.gd), их настройки, числа рельефа
## и биомы берутся из TerrainSampler автоматически (setup). Шейдер собирается из текста во время запуска.
## Логика ниже (GLSL) переписана с terrain_sampler.gd и biome_data.gd вручную: правишь там — правь и здесь
## (сверку держит тест процессор ↔ видеокарта).

const NoiseGLSL := preload("res://scripts/world/gpu_noise_glsl.gd")
const RiverCarve := preload("res://scripts/world/river_carve.gd")

## Шумы TerrainSampler, которые нужны формуле (в шейдере — номер NZ_<имя без _noise>, есть ли — HAS_<имя>).
const NOISES : PackedStringArray = [
	"continent_noise", "continent_warp_noise", "mountain_mask_noise", "mountain_ridge_noise",
	"mountain_warp_noise", "hill_area_noise", "hill_noise", "spur_noise", "detail_noise",
	"temperature_noise", "humidity_noise", "forest_noise", "micro_noise",
]
## Числа TerrainSampler, которые нужны формуле (в шейдере — K_<имя>).
const CONSTS : PackedStringArray = [
	"water_level", "world_size", "continent_warp_m", "continent_land_bias", "continent_dome",
	"continent_edge_width_m", "continent_land_height_m", "continent_ocean_depth_m",
	"mountain_mask_threshold", "mountain_mask_margin", "mountain_inland_from", "mountain_inland_to",
	"mountain_warp_m", "mountain_base_m", "mountain_ridge_height_m", "mountain_sharpness",
	"hill_area_threshold", "hill_area_margin", "hill_height_m", "hill_plains_height_m",
	"spur_height_m", "detail_height_m", "hill_coast_from", "hill_coast_to",
	"temperature_lapse_per_km", "humidity_patch_mix", "far_grass_cover", "far_grass_tone",
]
const NOISE_STRIDE := 16
const BIOME_STRIDE := 36
const MAX_BIOMES := 32
## Выход режима «точки» (sample_points): номера полей в строке; за ними — веса биомов (biome_count).
## UNDER_* — цвет издали без слоёв с границей в пикселе (TerrainSampler.under_weights; его пишет режим GRID).
## CUT, INSIDE — прорез русла (river_carve.gd cut_at: врез, «внутри русла»; без прореза 0 и −1e30).
enum Out { CONTINENT_M, MOUNTAINS_M, HILLS_M, HEIGHT, TEMPERATURE, HUMIDITY, HILL_AREA, SLOPE, MICRO, BARE,
	GROUND_R, GROUND_G, GROUND_B, FAR_R, FAR_G, FAR_B, CANOPY_COVER, CANOPY_HEIGHT, CANOPY_R, CANOPY_G, CANOPY_B,
	LAND, UNDER_R, UNDER_G, UNDER_B, CUT, INSIDE, WEIGHTS }

## Сторож: отпечатки (md5 текста) файлов, с которых логика переписана в FORMULA, на момент последней сверки.
## Поменялся файл → перенести изменения логики сюда (если были), прогнать с окном
## scripts/tools/gpu_terrain_check.gd и записать новый отпечаток (его печатает check_sources).
const LOGIC_SOURCES := {
	"res://scripts/world/terrain_sampler.gd": "d8aacdd81edcf7351a046b15a1aa2dc1",
	"res://scripts/world/biome_data.gd": "1fcc055814549e8d9ba4139533578138",
	"res://scripts/world/river_carve.gd": "6fb2c7dc0b2be2754d9352f8849f091c",
}

## Вход шейдера: POINTS — sample_points (сверка), GRID — сетка в текстуры (дальние кольца, grid_dispatch),
## HEIGHTS — только высоты по сетке центров клеток (карта воды, height_grid).
enum Mode { POINTS, GRID, HEIGHTS }

var rd : RenderingDevice
var mode : int = Mode.POINTS
var biome_count : int = 0
var species_count : int = 0
var _shader : RID
var _pipeline : RID
var _params : RID
## Прорез русел (river_carve.gd gpu_bytes) — режимы POINTS и GRID; без рек — пустой (8 нулей).
var _carve : RID


## Собирает шейдер и данные из sampler (после prepare_generation). device — свой RenderingDevice
## (RenderingServer.create_local_rendering_device() или общий). Ответ — текст ошибки или "".
## species_w — веса пород деревьев в биомах ([биом × пород + порода], far_trees.gd TreeSet.biome_w):
## режим GRID пишет в img_h.a две главные породы узла (для пластинок на видеокарте, far_ring_trees.gd).
func setup(sampler: TerrainSampler, device: RenderingDevice, p_mode: int = Mode.POINTS,
		species_w := PackedFloat32Array(), species: int = 0) -> String:
	rd = device
	mode = p_mode
	if rd == null:
		return "нет RenderingDevice"
	var data := PackedByteArray()
	var noise_code := ""
	for i in NOISES.size():
		var name := NOISES[i]
		var n := sampler.get(name) as FastNoiseLite
		var short := name.trim_suffix("_noise")
		noise_code += "#define NZ_%s %d\n#define HAS_%s %s\n" % [short, i, short, "true" if n != null else "false"]
		var nb := PackedByteArray()
		nb.resize(NOISE_STRIDE * 4)
		if n != null:
			if n.domain_warp_enabled:
				return "у шума %s включено искажение (domain warp) — на видеокарте не поддержано" % name
			nb.encode_s32(0, n.seed)
			nb.encode_float(4, n.frequency)
			nb.encode_s32(8, n.noise_type)
			nb.encode_s32(12, n.fractal_type)
			nb.encode_s32(16, n.fractal_octaves)
			nb.encode_float(20, n.fractal_lacunarity)
			nb.encode_float(24, n.fractal_gain)
			nb.encode_float(28, n.fractal_weighted_strength)
			nb.encode_float(32, n.fractal_ping_pong_strength)
			nb.encode_float(36, n.offset.x)
			nb.encode_float(40, n.offset.y)
			nb.encode_s32(44, n.cellular_distance_function)
			nb.encode_s32(48, n.cellular_return_type)
			nb.encode_float(52, n.cellular_jitter)
		data.append_array(nb)
	var const_code := ""
	for name in CONSTS:
		const_code += "#define K_%s %s\n" % [name, _f(float(sampler.get(name)))]

	var biomes := sampler.biomes
	biome_count = biomes.size()
	if biome_count > MAX_BIOMES:
		return "биомов %d, на видеокарте не больше %d" % [biome_count, MAX_BIOMES]
	if sampler._water_index < 0:
		return "нет водного биома"
	var order := sampler._land_order
	const_code += "#define PX_COUNT %d\n" % sampler._pixel_count
	var head := PackedInt32Array([biome_count, sampler._water_index, order.size()])
	for i in MAX_BIOMES:
		head.append(order[i] if i < order.size() else 0)
	@warning_ignore("integer_division")
	var biome_head := data.size() / 4
	data.append_array(head.to_byte_array())
	@warning_ignore("integer_division")
	var biome_base := data.size() / 4
	for bd: BiomeData in biomes:
		var gc := bd.grass_color_root.lerp(bd.grass_color, sampler.far_grass_tone)
		var f := PackedFloat32Array([
			bd.height_range.x, bd.height_range.y, bd.height_blend,
			bd.slope_range.x, bd.slope_range.y, bd.slope_blend,
			bd.temperature_range.x, bd.temperature_range.y, bd.temperature_blend,
			bd.humidity_range.x, bd.humidity_range.y, bd.humidity_blend,
			bd.hilliness_range.x, bd.hilliness_range.y, bd.hilliness_blend,
			1.0 if bd.bare else 0.0,
			bd.ground_color.r, bd.ground_color.g, bd.ground_color.b,
			bd.canopy_cover, bd.canopy_cover * bd.canopy_height,
			bd.canopy_color.r, bd.canopy_color.g, bd.canopy_color.b,
			bd.grass_density, gc.r, gc.g, gc.b,
		])
		f.resize(BIOME_STRIDE)
		data.append_array(f.to_byte_array())
	species_count = species if species_w.size() == biome_count * species else 0
	@warning_ignore("integer_division")
	var sp_base := data.size() / 4
	if species_count > 0:
		data.append_array(species_w.to_byte_array())

	var src := RDShaderSource.new()
	src.language = RenderingDevice.SHADER_LANGUAGE_GLSL
	src.source_compute = _source(noise_code, const_code + "#define SP_COUNT %d\n#define SP_BASE %d\n" % [
			species_count, sp_base], biome_head, biome_base, mode)
	var spirv := rd.shader_compile_spirv_from_source(src)
	if spirv.compile_error_compute != "":
		return "шейдер не собрался: " + spirv.compile_error_compute
	_shader = rd.shader_create_from_spirv(spirv)
	_pipeline = rd.compute_pipeline_create(_shader)
	_params = rd.storage_buffer_create(data.size(), data)
	if mode != Mode.HEIGHTS:
		set_carve(PackedByteArray())
	return ""


## Прорез русел для режимов POINTS и GRID (river_carve.gd gpu_bytes; пусто — без прореза).
## Главное устройство — только из потока отрисовки (как grid_dispatch).
func set_carve(bytes: PackedByteArray) -> void:
	if bytes.size() < 32:
		bytes = PackedByteArray()
		bytes.resize(32)
	if _carve.is_valid():
		rd.free_rid(_carve)
	_carve = rd.storage_buffer_create(bytes.size(), bytes)


func stride() -> int:
	return Out.WEIGHTS + biome_count


## Всё по точкам (для сверки с процессором): строка на точку — поля Out, затем веса биомов.
## Крутизна — разностями ±slope_step м (как TerrainSampler.slope_deg при 1 м). given (по 2 числа на точку:
## высота, крутизна) — если задано, веса, цвет и полог считаются от них, а не от своих.
## carve — с прорезом русел (set_carve): высота и крутизна — прорезанные, CUT и INSIDE заполнены.
func sample_points(pts: PackedVector2Array, slope_step: float = 1.0,
		given: PackedFloat32Array = PackedFloat32Array(), carve: bool = false) -> PackedFloat32Array:
	var count := pts.size()
	var in_data := PackedFloat32Array()
	in_data.resize(count * 4)
	for i in count:
		in_data[i * 4] = pts[i].x
		in_data[i * 4 + 1] = pts[i].y
		if given.size() > 0:
			in_data[i * 4 + 2] = given[i * 2]
			in_data[i * 4 + 3] = given[i * 2 + 1]
	var in_bytes := in_data.to_byte_array()
	var in_buf := rd.storage_buffer_create(in_bytes.size(), in_bytes)
	var out_buf := rd.storage_buffer_create(count * stride() * 4)
	var pc := PackedByteArray()
	pc.resize(16)
	pc.encode_s32(0, count)
	pc.encode_s32(4, (1 if given.size() > 0 else 0) | (2 if carve else 0))
	pc.encode_float(8, slope_step)
	pc.encode_s32(12, 5)
	_run(in_buf, out_buf, pc, count)
	var out := rd.buffer_get_data(out_buf).to_float32_array()
	rd.free_rid(in_buf)
	rd.free_rid(out_buf)
	return out


func _run(in_buf: RID, out_buf: RID, pc: PackedByteArray, count: int) -> void:
	var uniforms : Array[RDUniform] = []
	var bufs : Array[RID] = [_params, in_buf, out_buf, _carve]
	for b in 4:
		var u := RDUniform.new()
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u.binding = b
		u.add_id(bufs[b])
		uniforms.append(u)
	var uset := rd.uniform_set_create(uniforms, _shader, 0)
	var cl := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(cl, _pipeline)
	rd.compute_list_bind_uniform_set(cl, uset, 0)
	rd.compute_list_set_push_constant(cl, pc, pc.size())
	rd.compute_list_dispatch(cl, ceili(count / 64.0), 1, 1)
	rd.compute_list_end()
	rd.submit()
	rd.sync()
	rd.free_rid(uset)


## Режим GRID: посчитать узлы сетки (глобальные номера клеток from … from+size, кроме skip — Rect2i уже
## посчитанных) в текстуры tex_h, tex_g, tex_c, tex_e (по кругу, размер tex). Только в списке вычислений
## устройства rd: на главном устройстве — из потока отрисовки (RenderingServer.call_on_render_thread),
## submit/sync там не нужны. На своём устройстве — submit() и sync() после.
func grid_dispatch(tex_h: RID, tex_g: RID, tex_c: RID, tex_e: RID, tex: int, cell: float, from: Vector2i,
		size: Vector2i, skip: Rect2i) -> void:
	if size.x <= 0 or size.y <= 0:
		return
	var uniforms : Array[RDUniform] = []
	var u0 := RDUniform.new()
	u0.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	u0.binding = 0
	u0.add_id(_params)
	uniforms.append(u0)
	var texs : Array[RID] = [tex_h, tex_g, tex_c, tex_e]
	for b in 4:
		var u := RDUniform.new()
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		u.binding = b + 1
		u.add_id(texs[b])
		uniforms.append(u)
	var uc := RDUniform.new()
	uc.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	uc.binding = 5
	uc.add_id(_carve)
	uniforms.append(uc)
	var uset := rd.uniform_set_create(uniforms, _shader, 0)
	var pc := PackedInt32Array([from.x, from.y, size.x, size.y,
			skip.position.x, skip.position.y, skip.end.x, skip.end.y, tex, 0, 5, 0]).to_byte_array()
	pc.encode_float(36, cell)
	var cl := rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(cl, _pipeline)
	rd.compute_list_bind_uniform_set(cl, uset, 0)
	rd.compute_list_set_push_constant(cl, pc, pc.size())
	rd.compute_list_dispatch(cl, ceili(size.x / 8.0), ceili(size.y / 8.0), 1)
	rd.compute_list_end()
	rd.free_rid(uset)


## Режим HEIGHTS: высоты (TerrainSampler.height_m) в центрах клеток сетки n × n с шагом step м,
## строки по y: [y · n + x] = высота в ((x + 0.5) · step, (y + 0.5) · step). Своё устройство (submit/sync здесь).
func height_grid(n: int, step: float) -> PackedFloat32Array:
	var dummy := rd.storage_buffer_create(16)
	var out := _heights_dispatch(n * n, dummy, n, step, 0, 0.0)
	rd.free_rid(dummy)
	return out


## Режим HEIGHTS: поперечные разрезы. sections — по 4 числа на разрез: центр x, y и направление x, y
## (единичное); в каждом k точек на расстояниях t0, t0 + step, … по направлению. Ответ — высоты, k на разрез.
func height_sections(sections: PackedFloat32Array, k: int, t0: float, step: float) -> PackedFloat32Array:
	@warning_ignore("integer_division")
	var count := sections.size() / 4
	if count == 0:
		return PackedFloat32Array()
	var in_bytes := sections.to_byte_array()
	var in_buf := rd.storage_buffer_create(in_bytes.size(), in_bytes)
	var out := _heights_dispatch(count * k, in_buf, count, step, k, t0)
	rd.free_rid(in_buf)
	return out


## Своё устройство (submit/sync здесь); порциями по ≤ 65535 групп.
func _heights_dispatch(total: int, in_buf: RID, n: int, step: float, k: int, t0: float) -> PackedFloat32Array:
	var out_buf := rd.storage_buffer_create(total * 4)
	var uniforms : Array[RDUniform] = []
	var bufs : Array[RID] = [_params, out_buf, in_buf]
	for b in 3:
		var u := RDUniform.new()
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u.binding = b
		u.add_id(bufs[b])
		uniforms.append(u)
	var uset := rd.uniform_set_create(uniforms, _shader, 0)
	const PART := 65535 * 64
	var base := 0
	while base < total:
		var pc := PackedByteArray()
		pc.resize(32)
		pc.encode_s32(0, n)
		pc.encode_float(4, step)
		pc.encode_s32(8, k)
		pc.encode_float(12, t0)
		pc.encode_s32(16, base)
		var cl := rd.compute_list_begin()
		rd.compute_list_bind_compute_pipeline(cl, _pipeline)
		rd.compute_list_bind_uniform_set(cl, uset, 0)
		rd.compute_list_set_push_constant(cl, pc, pc.size())
		rd.compute_list_dispatch(cl, ceili(mini(PART, total - base) / 64.0), 1, 1)
		rd.compute_list_end()
		rd.submit()
		rd.sync()
		base += PART
	rd.free_rid(uset)
	var out := rd.buffer_get_data(out_buf).to_float32_array()
	rd.free_rid(out_buf)
	return out


func free_gpu() -> void:
	if rd == null:
		return
	for r: RID in [_carve, _params, _pipeline, _shader]:
		if r.is_valid():
			rd.free_rid(r)
	_carve = RID()
	_params = RID()
	_pipeline = RID()
	_shader = RID()


## Сверка отпечатков LOGIC_SOURCES. Ответ — "" или текст: какие файлы изменились и их новые отпечатки.
static func check_sources() -> String:
	var msg := ""
	for path: String in LOGIC_SOURCES:
		var now := FileAccess.get_file_as_string(path).md5_text()
		if now != LOGIC_SOURCES[path]:
			msg += "%s изменился после последней сверки с видеокартой: перенеси изменения логики в gpu_terrain.gd " % path \
					+ "(если были), прогони с окном scripts/tools/gpu_terrain_check.gd и запиши в LOGIC_SOURCES отпечаток \"%s\"\n" % now
	return msg


## Число float точно, как в памяти (битами).
static func _f(v: float) -> String:
	var b := PackedFloat32Array([v]).to_byte_array()
	return "uintBitsToFloat(0x%08xu)" % b.decode_u32(0)


func _source(noise_code: String, const_code: String, biome_head: int, biome_base: int, m: int) -> String:
	var defs := "#version 450\n"
	defs += "layout(local_size_x = 8, local_size_y = 8) in;\n" if m == Mode.GRID else "layout(local_size_x = 64) in;\n"
	defs += "#define MAX_B %d\n#define NOISE_STRIDE %d\n#define BIOME_HEAD %d\n#define BIOME_BASE %d\n#define BIOME_STRIDE %d\n" % [
			MAX_BIOMES, NOISE_STRIDE, biome_head, biome_base, BIOME_STRIDE]
	for key: String in Out.keys():
		defs += "#define OUT_%s %d\n" % [key, Out[key]]
	var carve := CARVE_STUB if m == Mode.HEIGHTS else "#define CARVE_BINDING %d\n#define CARVE_CELL %s\n#define CARVE_BANK_K %s\n#define CARVE_F %d\n" % [
			3 if m == Mode.POINTS else 5, _f(RiverCarve.CELL_M), _f(RiverCarve.BANK_K), RiverCarve.F] + CARVE
	return defs + const_code + NoiseGLSL.SOURCE + noise_code + carve + FORMULA + (MAIN_POINTS if m == Mode.POINTS
			else MAIN_GRID if m == Mode.GRID else MAIN_HEIGHTS)


## Прорез русел — river_carve.gd (cut_at) для одной точки. Куски в клетке сетки поиска идут группами по
## цепочкам (RiverCarve._group_by_chain): ближайший кусок цепочки — за один проход, в конце группы — её врез.
const CARVE := """
layout(set = 0, binding = CARVE_BINDING, std430) readonly buffer Carve { uint C[]; };

float CF(int i) { return uintBitsToFloat(C[i]); }

// Врез и «внутри русла» (полуширина − расстояние; рек рядом нет — −1e30) в точке p при высоте рельефа h.
vec2 carve_at(vec2 p, float h) {
	int gn = int(C[1]);
	if (gn == 0) return vec2(0.0, -1e30);
	int gx = clamp(int(floor(p.x / CARVE_CELL)), 0, gn - 1);
	int gy = clamp(int(floor(p.y / CARVE_CELL)), 0, gn - 1);
	int g = gy * gn + gx;
	int a = int(C[int(C[2]) + g]);
	int b = int(C[int(C[2]) + g + 1]);
	int items = int(C[3]);
	int pbase = int(C[4]);
	int cbase = int(C[5]);
	float cut = 0.0;
	float inside = -1e30;
	int cur = -1;
	float bd = 1e30;
	int bo = 0;
	float bt = 0.0;
	for (int i = a; i <= b; i++) {
		int pi_ = 0;
		int ch = -2;
		if (i < b) {
			pi_ = int(C[items + i]);
			ch = int(C[cbase + pi_]);
		}
		if (ch != cur) {
			if (cur >= 0) {
				float hw = mix(CF(bo + 6), CF(bo + 7), bt);
				float dist = sqrt(bd);
				inside = max(inside, hw - dist);
				float side = max(0.0, dist - hw) * CARVE_BANK_K;
				float c = mix(CF(bo + 8), CF(bo + 9), bt) - side;
				if (c > cut) {
					float bed = mix(CF(bo + 4), CF(bo + 5), bt);
					c = min(c, h - (bed + side));
					cut = max(cut, c);
				}
			}
			cur = ch;
			bd = 1e30;
		}
		if (i == b) break;
		int o = pbase + pi_ * CARVE_F;
		// от начала куска: вычитание близких чисел точное (в мировых координатах ~40 км float теряет мм,
		// а на изгибе с крутым падением вреза это меняет выбор ближайшего куска)
		vec2 pa = vec2(CF(o), CF(o + 1));
		vec2 dv = vec2(CF(o + 2), CF(o + 3)) - pa;
		vec2 rel = p - pa;
		float ll = dot(dv, dv);
		float t = ll > 0.0 ? clamp(dot(rel, dv) / ll, 0.0, 1.0) : 0.0;
		vec2 e = dv * t - rel;
		float d2 = dot(e, e);
		if (d2 < bd) {
			bd = d2;
			bo = o;
			bt = t;
		}
	}
	return vec2(cut, inside);
}
"""

const CARVE_STUB := """
vec2 carve_at(vec2 p, float h) { return vec2(0.0, -1e30); }
"""

const FORMULA := """
layout(set = 0, binding = 0, std430) readonly buffer Params { uint D[]; };

float F(int i) { return uintBitsToFloat(D[i]); }

// Шум n в точке, как FastNoiseLite.get_noise_2d в Godot (сдвиг offset прибавляется к координате).
// Настройки — из буфера, поэтому код шума в шейдере один (вызов — только в eval_point).
float noise_at(int n, vec2 q) {
	int b = n * NOISE_STRIDE;
	fnl_state s = fnlCreateState(int(D[b]));
	s.frequency = F(b + 1);
	s.noise_type = int(D[b + 2]);
	s.fractal_type = int(D[b + 3]);
	s.octaves = int(D[b + 4]);
	s.lacunarity = F(b + 5);
	s.gain = F(b + 6);
	s.weighted_strength = F(b + 7);
	s.ping_pong_strength = F(b + 8);
	s.cellular_distance_func = int(D[b + 11]);
	s.cellular_return_type = int(D[b + 12]);
	s.cellular_jitter_mod = F(b + 13);
	return fnlGetNoise2D(s, q.x + F(b + 9), q.y + F(b + 10));
}

// smoothstep как в Godot: работает и при from >= to.
float gd_smoothstep(float from, float to, float s) {
	if (from == to) {
		return s <= from ? 0.0 : 1.0;
	}
	float t = clamp((s - from) / (to - from), 0.0, 1.0);
	return t * t * (3.0 - 2.0 * t);
}

struct Pt {
	float land;     // continent_land
	float mask;     // _mountain_mask_at
	float cm;       // _continent_m_at
	float mm;       // _mountains_m_at
	float hm;       // _hills_m_at
	float h;        // height_m
	float temp_n;   // шум температуры 0…1 (без поправки на высоту)
	float hum;      // humidity
	float hills;    // hill_area
	float micro;    // micro_height
};

float continent_m_at(float land) {
	if (land >= 0.0) {
		float t = min(land / 0.4, 1.0);
		return K_water_level + K_continent_land_height_m * t * (2.0 - t);
	}
	float d = min(-land / 0.3, 1.0);
	return K_water_level - K_continent_ocean_depth_m * d * (2.0 - d);
}

// terrain_sampler.gd: height_m и всё, что из шумов, для одной точки. Все шумы — в одном цикле
// (count из push constant, чтобы сборщик не размножал код шума: иначе сборка — десятки секунд).
// full = ещё климат и мелкий шум; иначе только высота. Пропуски — как в процессоре (горы вне маски и т. п.).
Pt eval_point(vec2 pos, bool full, int full_count) {
	Pt r;
	float v[16];
	vec2 pc_ = pos;          // точка материка после искривления
	vec2 pm = pos;           // точка хребтов после искривления
	float inland = 0.0;
	float coast = 0.0;
	r.land = 0.0;
	r.mask = 0.0;
	int count = full ? full_count : full_count - 4;
	for (int k = 0; k < count; k++) {
		int n = NZ_micro;
		vec2 q = pos;
		bool need = true;
		switch (k) {
			case 0: n = NZ_continent_warp; need = HAS_continent_warp; break;
			case 1: n = NZ_continent_warp; q = vec2(pos.x + 51713.0, pos.y - 23071.0); need = HAS_continent_warp; break;
			case 2: n = NZ_continent; q = pc_; break;
			case 3: n = NZ_mountain_mask; need = inland > 0.0; break;
			case 4: n = NZ_mountain_warp; need = r.mask > 0.0 && HAS_mountain_warp; break;
			case 5: n = NZ_mountain_warp; q = vec2(pos.x - 37117.0, pos.y + 61331.0); need = r.mask > 0.0 && HAS_mountain_warp; break;
			case 6: n = NZ_mountain_ridge; q = pm; need = r.mask > 0.0; break;
			case 7: n = NZ_hill; need = coast > 0.0; break;
			case 8: n = NZ_hill_area; need = coast > 0.0 || full; break;
			case 9: n = NZ_detail; need = coast > 0.0; break;
			case 10: n = NZ_spur; need = coast > 0.0 && r.mask > 0.0; break;
			case 11: n = NZ_temperature; break;
			case 12: n = NZ_humidity; break;
			case 13: n = NZ_forest; need = HAS_forest; break;
			default: n = NZ_micro; break;
		}
		v[k] = need ? noise_at(n, q) : 0.0;
		if (k == 1) {
			pc_ = pos + vec2(v[0], v[1]) * K_continent_warp_m;
		} else if (k == 2) {
			float half_w = K_world_size * 0.5;
			float rr = distance(pc_, vec2(half_w, half_w)) / half_w;
			float land = v[2] + K_continent_land_bias - K_continent_dome * rr * rr;
			float edge = gd_smoothstep(1.0 - K_continent_edge_width_m / half_w, 1.0, rr);
			r.land = mix(land, -0.5, edge);
			inland = gd_smoothstep(K_mountain_inland_from, K_mountain_inland_to, r.land);
			coast = gd_smoothstep(K_hill_coast_from, K_hill_coast_to, r.land);
		} else if (k == 3) {
			r.mask = inland > 0.0 ? inland * gd_smoothstep(K_mountain_mask_threshold - K_mountain_mask_margin,
					K_mountain_mask_threshold + K_mountain_mask_margin, v[3]) : 0.0;
		} else if (k == 5) {
			pm = pos + vec2(v[4], v[5]) * K_mountain_warp_m;
		}
	}
	r.cm = continent_m_at(r.land);
	r.mm = 0.0;
	if (r.mask > 0.0) {
		float ridge = clamp((v[6] + 1.0) * 0.5, 0.0, 1.0);
		r.mm = r.mask * (K_mountain_base_m + K_mountain_ridge_height_m * pow(ridge, K_mountain_sharpness));
	}
	r.hills = gd_smoothstep(K_hill_area_threshold - K_hill_area_margin, K_hill_area_threshold + K_hill_area_margin, v[8]);
	r.hm = 0.0;
	if (coast > 0.0) {
		float hill = clamp((v[7] + 1.0) * 0.5, 0.0, 1.0);
		float h = hill * mix(K_hill_plains_height_m, K_hill_height_m, r.hills);
		h += v[9] * K_detail_height_m;
		if (r.mask > 0.0) {
			float spur = clamp((v[10] + 1.0) * 0.5, 0.0, 1.0);
			h += r.mask * K_spur_height_m * spur * spur;
		}
		r.hm = coast * h;
	}
	r.h = r.cm + r.mm + r.hm;
	r.temp_n = 0.0;
	r.hum = 0.0;
	r.micro = 0.0;
	if (full) {
		r.temp_n = (v[11] + 1.0) * 0.5;
		r.hum = (v[12] + 1.0) * 0.5;
		if (HAS_forest) {
			r.hum = mix(r.hum, (v[13] + 1.0) * 0.5, K_humidity_patch_mix);
		}
		r.micro = v[14];
	}
	return r;
}

float temperature_at(float temp_n, float h) {
	return temp_n - max(h - K_water_level, 0.0) * 0.001 * K_temperature_lapse_per_km;
}

// --- biome_data.gd ---
float step_up(float v, float edge, float blend) {
	if (blend <= 0.0) return v >= edge ? 1.0 : 0.0;
	return gd_smoothstep(edge - blend, edge + blend, v);
}

float window(float v, int b) {
	return step_up(v, F(b), F(b + 2)) * (1.0 - step_up(v, F(b + 1), F(b + 2)));
}

float climate_window(int bi, float above, float slope, float temp, float hum, float hills) {
	int b = BIOME_BASE + bi * BIOME_STRIDE;
	float w = window(above, b);
	if (w <= 0.0) return 0.0;
	w *= window(slope, b + 3);
	if (w <= 0.0) return 0.0;
	w *= window(temp, b + 6);
	if (w <= 0.0) return 0.0;
	w *= window(hum, b + 9);
	if (w <= 0.0) return 0.0;
	return w * window(hills, b + 12);
}

// --- TerrainSampler.biome_weights ---
void layer_weights(Pt c, float h, float slope, int first, out float w[MAX_B]) {
	int nb = int(D[BIOME_HEAD]);
	for (int i = 0; i < MAX_B; i++) w[i] = 0.0;
	if (h <= K_water_level) {
		w[int(D[BIOME_HEAD + 1])] = 1.0;
		return;
	}
	float above = h - K_water_level;
	float temp = temperature_at(c.temp_n, h);
	float hum = c.hum;
	float hills = c.hills;
	float remaining = 1.0;
	int last = int(D[BIOME_HEAD + 2]) - 1;
	for (int k = first; k < last; k++) {
		int i = int(D[BIOME_HEAD + 3 + k]);
		float share = remaining * climate_window(i, above, slope, temp, hum, hills);
		w[i] = share;
		remaining -= share;
		if (remaining <= 0.0) return;
	}
	w[int(D[BIOME_HEAD + 3 + last])] = remaining;
}

void biome_weights(Pt c, float h, float slope, out float w[MAX_B]) {
	layer_weights(c, h, slope, 0, w);
}

// --- TerrainSampler.under_weights: веса без верхних PX_COUNT слоёв (граница в пикселе) ---
void under_weights(Pt c, float h, float slope, float w[MAX_B], out float u[MAX_B]) {
	for (int i = 0; i < MAX_B; i++) u[i] = w[i];
	if (PX_COUNT == 0 || h <= K_water_level) return;
	float rest = 1.0;
	for (int k = 0; k < PX_COUNT; k++) rest -= w[int(D[BIOME_HEAD + 3 + k])];
	if (rest < 0.01) {
		layer_weights(c, h, slope, PX_COUNT, u);
		return;
	}
	for (int k = 0; k < PX_COUNT; k++) u[int(D[BIOME_HEAD + 3 + k])] = 0.0;
	for (int i = 0; i < MAX_B; i++) u[i] /= rest;
}

// --- TerrainSampler.far_color_from_weights ---
vec3 far_color(float w[MAX_B]) {
	int nb = int(D[BIOME_HEAD]);
	vec3 ground = vec3(0.0);
	vec3 grass = vec3(0.0);
	float cover = 0.0;
	for (int bi = 0; bi < nb; bi++) {
		int b = BIOME_BASE + bi * BIOME_STRIDE;
		float wi = w[bi];
		if (wi > 0.0) ground += vec3(F(b + 16), F(b + 17), F(b + 18)) * wi;
		float k = wi * F(b + 24);
		if (k > 0.0) {
			cover += k;
			grass += vec3(F(b + 25), F(b + 26), F(b + 27)) * k;
		}
	}
	if (cover > 0.0) return mix(ground, grass / cover, clamp(cover * K_far_grass_cover, 0.0, 1.0));
	return ground;
}

// Всё для одной точки: высота, крутизна по ±step (точка и 4 соседа — один вызов eval_point в цикле,
// samples из push constant), веса биомов, цвет земли, голость, цвет издали (far_color_from_weights),
// полог (как было в старой дали). given — веса/цвет/полог от высоты hg и крутизны sg (сверка).
struct Full {
	Pt c;
	float h;
	float slope;
	vec3 ground;
	vec3 far_c;
	vec3 canopy;
	float c_sum;
	float h_sum;
	float bare;
	float hw;
	float cut;      // прорез русла в точке (river_carve.gd), м
	float inside;   // «внутри русла», м (> 0 — в русле)
};

Full full_eval(vec2 pos, float step, int samples, bool given, float hg, float sg, bool carve, out float w[MAX_B]) {
	int nb = int(D[BIOME_HEAD]);
	Full f;
	float hs[4];
	f.h = 0.0;
	f.cut = 0.0;
	f.inside = -1e30;
	for (int k = 0; k < samples; k++) {
		vec2 d = k == 1 ? vec2(step, 0.0) : k == 2 ? vec2(-step, 0.0)
				: k == 3 ? vec2(0.0, step) : k == 4 ? vec2(0.0, -step) : vec2(0.0);
		Pt s = eval_point(pos + d, k == 0, 15);
		float hk = s.h;
		vec2 cv = vec2(0.0, -1e30);
		if (carve) {
			cv = carve_at(pos + d, s.h);
			hk -= cv.x;
		}
		if (k == 0) {
			f.c = s;
			f.h = hk;
			f.cut = cv.x;
			f.inside = cv.y;
		} else {
			hs[k - 1] = hk;
		}
	}
	float sdx = (hs[0] - hs[1]) / (2.0 * step);
	float sdz = (hs[2] - hs[3]) / (2.0 * step);
	f.slope = degrees(atan(sqrt(sdx * sdx + sdz * sdz)));
	f.hw = given ? hg : f.h;
	float sw = given ? sg : f.slope;
	biome_weights(f.c, f.hw, sw, w);

	vec3 grass = vec3(0.0);
	float cover = 0.0;
	f.ground = vec3(0.0);
	f.canopy = vec3(0.0);
	f.bare = 0.0;
	f.c_sum = 0.0;
	f.h_sum = 0.0;
	for (int bi = 0; bi < nb; bi++) {
		int b = BIOME_BASE + bi * BIOME_STRIDE;
		float wi = w[bi];
		if (wi > 0.0) {
			f.ground += vec3(F(b + 16), F(b + 17), F(b + 18)) * wi;
		}
		f.bare += F(b + 15) > 0.5 ? wi : 0.0;
		float k = wi * F(b + 24);
		if (k > 0.0) {
			cover += k;
			grass += vec3(F(b + 25), F(b + 26), F(b + 27)) * k;
		}
		float wc = wi * F(b + 19);
		if (wc > 0.0) {
			f.c_sum += wc;
			f.h_sum += wi * F(b + 20);
			f.canopy += vec3(F(b + 21), F(b + 22), F(b + 23)) * wc;
		}
	}
	f.far_c = f.ground;
	if (cover > 0.0) {
		f.far_c = mix(f.ground, grass / cover, clamp(cover * K_far_grass_cover, 0.0, 1.0));
	}
	if (f.c_sum > 0.0) f.canopy /= f.c_sum;
	if (f.inside > 0.0) {   // в русле деревьев нет (как object_scatter.gd у ближних)
		f.c_sum = 0.0;
		f.h_sum = 0.0;
	}
	return f;
}
"""

## Вход «точки» (sample_points): строка на точку — поля Out, затем веса биомов.
const MAIN_POINTS := """
layout(set = 0, binding = 1, std430) readonly buffer Inp { vec4 I[]; };
layout(set = 0, binding = 2, std430) writeonly buffer Outp { float O[]; };
layout(push_constant, std430) uniform PC { int count; int flags; float slope_step; int samples; } pc;
// flags: 1 — высота и крутизна заданы (I.zw), 2 — с прорезом русел

void main() {
	int i = int(gl_GlobalInvocationID.x);
	if (i >= pc.count) return;
	int nb = int(D[BIOME_HEAD]);
	int o = i * (OUT_WEIGHTS + nb);
	float w[MAX_B];
	Full f = full_eval(I[i].xy, pc.slope_step, pc.samples, (pc.flags & 1) != 0, I[i].z, I[i].w, (pc.flags & 2) != 0, w);
	O[o + OUT_CONTINENT_M] = f.c.cm;
	O[o + OUT_MOUNTAINS_M] = f.c.mm;
	O[o + OUT_HILLS_M] = f.c.hm;
	O[o + OUT_HEIGHT] = f.h;
	O[o + OUT_TEMPERATURE] = temperature_at(f.c.temp_n, f.hw);
	O[o + OUT_HUMIDITY] = f.c.hum;
	O[o + OUT_HILL_AREA] = f.c.hills;
	O[o + OUT_SLOPE] = f.slope;
	O[o + OUT_MICRO] = f.c.micro;
	O[o + OUT_BARE] = f.bare;
	O[o + OUT_GROUND_R] = f.ground.r;
	O[o + OUT_GROUND_G] = f.ground.g;
	O[o + OUT_GROUND_B] = f.ground.b;
	O[o + OUT_FAR_R] = f.far_c.r;
	O[o + OUT_FAR_G] = f.far_c.g;
	O[o + OUT_FAR_B] = f.far_c.b;
	O[o + OUT_CANOPY_COVER] = min(f.c_sum, 1.0);
	O[o + OUT_CANOPY_HEIGHT] = f.h_sum;
	O[o + OUT_CANOPY_R] = f.canopy.r;
	O[o + OUT_CANOPY_G] = f.canopy.g;
	O[o + OUT_CANOPY_B] = f.canopy.b;
	O[o + OUT_LAND] = f.c.land;
	O[o + OUT_CUT] = f.cut;
	O[o + OUT_INSIDE] = f.inside;
	float u[MAX_B];
	under_weights(f.c, f.hw, (pc.flags & 1) != 0 ? I[i].w : f.slope, w, u);
	vec3 uf = far_color(u);
	O[o + OUT_UNDER_R] = uf.r;
	O[o + OUT_UNDER_G] = uf.g;
	O[o + OUT_UNDER_B] = uf.b;
	for (int bi = 0; bi < nb; bi++) O[o + OUT_WEIGHTS + bi] = w[bi];
}
"""

## Вход «сетка» (дальние кольца): узлы сетки клетки cell м в глобальных номерах клеток from … from+size,
## кроме прямоугольника skip (уже посчитаны); пишет в текстуры по кругу (номер mod tex):
## img_h — высота земли, высота полога; img_g — цвет издали (sRGB) без слоёв с границей в пикселе
## (TerrainSampler.under_weights; эти слои кладёт шейдер колец), доля полога; img_c — цвет крон (sRGB);
## img_e — для границы в пикселе: температура без высоты (r), крутизна, ° (g).
## Крутизна — разностями ±cell (как было в старой дали), мелкий рельеф — в img_h.b (для уровня 0).
## Высота и крутизна — с прорезом русел (set_carve), в русле полога нет.
## img_h.a — породы деревьев (если заданы и полог есть): s1 + 16·s2 + 256·round(доля s1 среди двух · 1023),
## s1, s2 — две породы с наибольшим весом (как веса пород в старой дали, но только две); −1 — пород нет.
const MAIN_GRID := """
layout(set = 0, binding = 1, rgba32f) uniform restrict writeonly image2D img_h;
layout(set = 0, binding = 2, rgba8) uniform restrict writeonly image2D img_g;
layout(set = 0, binding = 3, rgba8) uniform restrict writeonly image2D img_c;
layout(set = 0, binding = 4, rg32f) uniform restrict writeonly image2D img_e;
layout(push_constant, std430) uniform PC { ivec2 from; ivec2 size; ivec4 skip; int tex; float cell; int samples; int pad; } pc;

void main() {
	ivec2 g = ivec2(gl_GlobalInvocationID.xy);
	if (g.x >= pc.size.x || g.y >= pc.size.y) return;
	ivec2 gc = pc.from + g;
	if (gc.x >= pc.skip.x && gc.y >= pc.skip.y && gc.x < pc.skip.z && gc.y < pc.skip.w) return;
	float w[MAX_B];
	Full f = full_eval(vec2(gc) * pc.cell, pc.cell, pc.samples, false, 0.0, 0.0, true, w);
	ivec2 t = ((gc % pc.tex) + pc.tex) % pc.tex;
	float code = -1.0;
#if SP_COUNT > 0
	if (f.c_sum > 0.0) {
		int nb = int(D[BIOME_HEAD]);
		float sw[SP_COUNT];
		for (int s = 0; s < SP_COUNT; s++) sw[s] = 0.0;
		for (int bi = 0; bi < nb; bi++) {
			if (w[bi] <= 0.0) continue;
			for (int s = 0; s < SP_COUNT; s++) sw[s] += w[bi] * F(SP_BASE + bi * SP_COUNT + s);
		}
		int s1 = 0;
		for (int s = 1; s < SP_COUNT; s++) if (sw[s] > sw[s1]) s1 = s;
		int s2 = s1;
		float b2 = -1.0;
		for (int s = 0; s < SP_COUNT; s++) if (s != s1 && sw[s] > b2) { b2 = sw[s]; s2 = s; }
		if (sw[s1] > 0.0) {
			float p = sw[s1] / (sw[s1] + max(b2, 0.0));
			code = float(s1 + 16 * s2) + 256.0 * round(p * 1023.0);
		}
	}
#endif
	imageStore(img_h, t, vec4(f.h, f.h_sum, f.c.micro, code));
	float u[MAX_B];
	under_weights(f.c, f.h, f.slope, w, u);
	imageStore(img_g, t, vec4(far_color(u), min(f.c_sum, 1.0)));
	imageStore(img_c, t, vec4(f.canopy, 0.0));
	imageStore(img_e, t, vec4(f.c.temp_n, f.slope, 0.0, 0.0));
}
"""

## Вход «высоты»: k = 0 — сетка (height_grid), одна высота на центр клетки, строки по y;
## k > 0 — разрезы (height_sections): n разрезов по k точек, точка j разреза s — I[s].xy + (t0 + j·step)·I[s].zw.
const MAIN_HEIGHTS := """
layout(set = 0, binding = 1, std430) writeonly buffer Outp { float O[]; };
layout(set = 0, binding = 2, std430) readonly buffer Inp { vec4 I[]; };
layout(push_constant, std430) uniform PC { int n; float step; int k; float t0; int base; int pad0; int pad1; int pad2; } pc;

void main() {
	int i = int(gl_GlobalInvocationID.x) + pc.base;
	if (pc.k == 0) {
		if (i >= pc.n * pc.n) return;
		int y = i / pc.n;
		int x = i - y * pc.n;
		O[i] = eval_point(vec2(float(x) + 0.5, float(y) + 0.5) * pc.step, false, 15).h;
		return;
	}
	if (i >= pc.n * pc.k) return;
	int s = i / pc.k;
	int j = i - s * pc.k;
	vec4 c = I[s];
	O[i] = eval_point(c.xy + (pc.t0 + float(j) * pc.step) * c.zw, false, 15).h;
}
"""
