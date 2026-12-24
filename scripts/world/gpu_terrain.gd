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
const RiverCascade := preload("res://scripts/world/river_cascade.gd")
const RiverNet := preload("res://scripts/world/river_net.gd")
const RiverWater := preload("res://scripts/world/river_water.gd")
const LakeMap := preload("res://scripts/world/lake_map.gd")
const FreshWaterMesh := preload("res://scripts/world/fresh_water_mesh.gd")
const ObjectScatter := preload("res://scripts/world/object_scatter.gd")
const WaterNear := preload("res://scripts/world/water_near.gd")
const LakeNear := preload("res://scripts/world/lake_near.gd")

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
## WET — сырость (water_near.gd wetness; без прореза 0).
## WATER_* — гладь рек и озёр (с прорезом; fresh_water_mesh.gd point_level): уровень (NO_WATER — нет), течение x, z,
## уклон, вид, пена (шаг Г1), доля озера; WATER_OBJ — уровень для правила «объекты не в воде» (object_scatter.gd _fresh_level; −1e30 — нет).
enum Out { CONTINENT_M, MOUNTAINS_M, HILLS_M, HEIGHT, TEMPERATURE, HUMIDITY, HILL_AREA, SLOPE, MICRO, BARE,
	GROUND_R, GROUND_G, GROUND_B, FAR_R, FAR_G, FAR_B, CANOPY_COVER, CANOPY_HEIGHT, CANOPY_R, CANOPY_G, CANOPY_B,
	LAND, UNDER_R, UNDER_G, UNDER_B, CUT, INSIDE, WATER_LEVEL, WATER_FX, WATER_FZ, WATER_SLOPE, WATER_KIND,
	WATER_FOAM, WATER_SHARE, WATER_OBJ, ROCK, WET, WEIGHTS }
## Уровень «воды нет» в выходе и в текстуре воды колец, м.
const NO_WATER := -10000.0
## Русло в дальней сетке: уже стольких клеток — не режется, шире FAR_CARVE_FULL — целиком (7.3Е).
const FAR_CARVE_FROM := 1.5
const FAR_CARVE_FULL := 2.0
## Ступени водопадов в дальней сетке — при клетке не крупнее, м (дальше — прежний ровный склон).
const CASC_FAR_CELL := 2.0

## Сторож: отпечатки (md5 текста) файлов, с которых логика переписана в FORMULA, на момент последней сверки.
## Поменялся файл → перенести изменения логики сюда (если были), прогнать с окном
## scripts/tools/gpu_terrain_check.gd и записать новый отпечаток (его печатает check_sources).
const LOGIC_SOURCES := {
	"res://scripts/world/terrain_sampler.gd": "7e340587e48d4e26baeacd4f53477158",
	"res://scripts/world/biome_data.gd": "924ffccb70e8680b5fa0710b1bb12b3d",
	"res://scripts/world/river_cascade.gd": "d2d7e36cc0249518302154d3195d009a",
	"res://scripts/world/river_carve.gd": "8ac8ef97c0f31a5134ee0d79383c6ff1",
	"res://scripts/world/river_water.gd": "ede23859d27d5d07d005416b51f47ffc",
	"res://scripts/world/lake_map.gd": "f58e032ff81b5950c9a8b1c6ee29dd24",
	"res://scripts/world/lake_spread.gd": "f1f5bbc8a3046320039213604b47a4ef",
	"res://scripts/world/water_near.gd": "bdbba98e62f0c923ba9b0d698e597ea0",
	"res://scripts/world/lake_near.gd": "da82b2d83ff59654899c89cbfd064aaa",
	"res://scripts/world/fresh_water_mesh.gd": "25337c3e1a14ccfa50471b80c4b3501c",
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
## Вода рек (river_water.gd gpu_bytes) и озёра (lake_map.gd gpu_bytes) — режимы POINTS и GRID (этап 7.3 В).
var _water : RID
var _lakes : RID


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
			bd.wetness_range.x, bd.wetness_range.y, bd.wetness_blend,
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
		set_water(PackedByteArray(), PackedByteArray())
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


## Вода рек и озёр для режимов POINTS и GRID (river_water.gd и lake_map.gd gpu_bytes; пусто — без воды).
## Главное устройство — только из потока отрисовки (как grid_dispatch).
func set_water(river: PackedByteArray, lakes: PackedByteArray) -> void:
	if river.size() < 32:
		river = PackedByteArray()
		river.resize(32)
	if lakes.size() < 16:
		lakes = PackedByteArray()
		lakes.resize(16)
	for r: RID in [_water, _lakes]:
		if r.is_valid():
			rd.free_rid(r)
	_water = rd.storage_buffer_create(river.size(), river)
	_lakes = rd.storage_buffer_create(lakes.size(), lakes)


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
	var bufs : Array[RID] = [_params, in_buf, out_buf, _carve, _water, _lakes]
	for b in 6:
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
## посчитанных) в текстуры tex_h, tex_g, tex_c, tex_e, tex_w (по кругу, размер tex). Только в списке вычислений
## устройства rd: на главном устройстве — из потока отрисовки (RenderingServer.call_on_render_thread),
## submit/sync там не нужны. На своём устройстве — submit() и sync() после.
func grid_dispatch(tex_h: RID, tex_g: RID, tex_c: RID, tex_e: RID, tex_w: RID, tex_r: RID, tex: int, cell: float,
		from: Vector2i, size: Vector2i, skip: Rect2i, river_lines: bool = false) -> void:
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
	var uw := RDUniform.new()
	uw.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	uw.binding = 6
	uw.add_id(tex_w)
	uniforms.append(uw)
	var ur := RDUniform.new()
	ur.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	ur.binding = 9
	ur.add_id(tex_r)
	uniforms.append(ur)
	var sbufs : Array[RID] = [_carve, _water, _lakes]
	var sbind : Array[int] = [5, 7, 8]
	for k in 3:
		var u := RDUniform.new()
		u.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
		u.binding = sbind[k]
		u.add_id(sbufs[k])
		uniforms.append(u)
	var uset := rd.uniform_set_create(uniforms, _shader, 0)
	var pc := PackedInt32Array([from.x, from.y, size.x, size.y,
			skip.position.x, skip.position.y, skip.end.x, skip.end.y, tex, 0, 5, 1 if river_lines else 0]).to_byte_array()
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
	for r: RID in [_carve, _water, _lakes, _params, _pipeline, _shader]:
		if r.is_valid():
			rd.free_rid(r)
	_carve = RID()
	_water = RID()
	_lakes = RID()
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


## Числа каскада (river_cascade.gd, river_water.gd _step) для шейдера.
func _cascade_defs() -> String:
	var v := {"CASC_FAR_CELL": CASC_FAR_CELL, "CASC_RUN": RiverCascade.FACE_RUN_M, "CASC_JET": RiverCascade.JET_M, "CASC_EDGE": RiverCascade.EDGE_M,
			"CASC_BOWL": RiverCascade.BOWL_M, "CASC_WADE": RiverCascade.WADE_M, "CASC_FILL": RiverCascade.FILL, "CASC_LOW": RiverCascade.LOW_M, "CASC_WIDEN": RiverCascade.WIDEN_M, "CASC_WALL_K": RiverCascade.WALL_K,
			"CASC_ROCK_OUT": RiverCascade.ROCK_OUT_M, "CASC_FOOT": RiverCascade.FOOT_M, "CASC_POOL_FOAM": RiverCascade.POOL_FOAM, "CASC_FACE_FOAM": RiverCascade.FACE_FOAM,
			"BED_D0": RiverNet.BED_DEPTH_M, "BED_D1": RiverNet.BED_DEPTH_K, "STEP_HW0": RiverWater.STEP_HW0,
			"STEP_HW1": RiverWater.STEP_HW1, "STEP_DRY": 1.0 - RiverWater.FILL, "KIND_TAIL": float(RiverWater.KIND_TAIL),
			"KIND_LAKE_LEVEL": RiverWater.KIND_LAKE_LEVEL}
	var out := "#define CASC_ROW %d\n" % RiverCascade.ROW
	for key: String in v:
		out += "#define %s %s\n" % [key, _f(v[key])]
	return out


func _source(noise_code: String, const_code: String, biome_head: int, biome_base: int, m: int) -> String:
	var defs := "#version 450\n"
	defs += "layout(local_size_x = 8, local_size_y = 8) in;\n" if m == Mode.GRID else "layout(local_size_x = 64) in;\n"
	defs += "#define MAX_B %d\n#define NOISE_STRIDE %d\n#define BIOME_HEAD %d\n#define BIOME_BASE %d\n#define BIOME_STRIDE %d\n" % [
			MAX_BIOMES, NOISE_STRIDE, biome_head, biome_base, BIOME_STRIDE]
	for key: String in Out.keys():
		defs += "#define OUT_%s %d\n" % [key, Out[key]]
	defs += "#define BED_COLOR vec3(%s, %s, %s)\n#define BED_BLEND_M %s\n" % [_f(RiverCarve.BED_COLOR.r),
			_f(RiverCarve.BED_COLOR.g), _f(RiverCarve.BED_COLOR.b), _f(RiverCarve.BED_BLEND_M)]
	defs += "#define BED_WET_FROM %s\n#define BED_WET_BLEND %s\n#define BED_DARK_FROM %s\n#define BED_DARK_TO %s\n#define BED_DARK_K %s\n" % [
			_f(RiverCarve.BED_WET_FROM_M), _f(RiverCarve.BED_WET_BLEND_M), _f(RiverCarve.BED_DARK_FROM_M),
			_f(RiverCarve.BED_DARK_TO_M), _f(RiverCarve.BED_DARK_K)]
	var carve := CARVE_STUB if m == Mode.HEIGHTS else "#define CARVE_BINDING %d\n#define CARVE_CELL %s\n#define CARVE_BANK_K %s\n#define CARVE_F %d\n#define CARVE_BLEND %s\n" % [
			3 if m == Mode.POINTS else 5, _f(RiverCarve.CELL_M), _f(RiverCarve.BANK_K), RiverCarve.F, _f(RiverCarve.BLEND_M)] + _cascade_defs() + CARVE_HEAD + CASCADE.replace("@F", "CF").replace("@N", "carve") + CARVE
	var water := WATER_STUB if m == Mode.HEIGHTS else "#define WATER_BINDING %d\n#define LAKES_BINDING %d\n" % [
			4 if m == Mode.POINTS else 7, 5 if m == Mode.POINTS else 8] + WATER.replace("@CASCADE", CASCADE.replace("@F", "WF").replace("@N", "water"))
	defs += "#define FAR_CARVE_FROM %s\n#define FAR_CARVE_FULL %s\n" % [_f(FAR_CARVE_FROM), _f(FAR_CARVE_FULL)]
	defs += "#define NO_WATER %s\n#define NO_LAKE %s\n#define RW_CELL %s\n#define RW_BLEND %s\n#define RW_MARGIN %s\n#define RW_F %d\n" % [
			_f(NO_WATER), _f(LakeMap.NO_LAKE), _f(RiverWater.CELL_M), _f(RiverWater.BLEND_M), _f(RiverWater.MARGIN_M), RiverWater.F]
	defs += "#define LAKE_TILE %s\n" % _f(LakeMap.TILE_M)
	defs += "#define NEAR_TILES %d\n#define NEAR_WORDS %d\n#define NEAR_SCALE %s\n" % [LakeMap.TILES, LakeNear.BYTES / 4, _f(LakeNear.SCALE)]
	defs += "#define WET_RIVER_MIN %s\n#define WET_RIVER_MAX %s\n#define WET_LAKE %s\n#define WET_LOW %s\n#define WET_HIGH %s\n#define WET_SEA_FADE %s\n" % [
			_f(WaterNear.RIVER_MIN_M), _f(WaterNear.RIVER_MAX_M), _f(WaterNear.LAKE_M), _f(WaterNear.LOW_M), _f(WaterNear.HIGH_M), _f(WaterNear.SEA_FADE_M)]
	defs += "#define LAKE_FADE %s\n#define FUNNEL_SLOPE %s\n#define FUNNEL_FULL %s\n#define FUNNEL_REACH %s\n#define SHARE_STEPS %s\n" % [_f(RiverWater.LAKE_FADE_M),
			_f(RiverWater.FUNNEL_SLOPE), _f(RiverWater.FUNNEL_FULL_M), _f(RiverWater.FUNNEL_REACH_M), _f(float(FreshWaterMesh.SHARE_STEPS))]
	defs += "#define KIND_OUTLET %s\n#define KIND_RAPIDS %s\n" % [_f(float(RiverWater.KIND_OUTLET)), _f(float(RiverWater.RiverNet.KIND_RAPIDS))]
	defs += "#define KIND_LAKE %s\n#define SKIRT_M %s\n#define SHORE_M %s\n#define LAKE_OVER_M %s\n" % [
			_f(float(FreshWaterMesh.KIND_LAKE)), _f(FreshWaterMesh.SKIRT_M), _f(ObjectScatter.SHORE_M),
			_f(FreshWaterMesh.LAKE_OVER_M)]
	return defs + const_code + NoiseGLSL.SOURCE + noise_code + carve + water + FORMULA + (MAIN_POINTS if m == Mode.POINTS
			else MAIN_GRID if m == Mode.GRID else MAIN_HEIGHTS)


## Ступени водопадов — river_cascade.gd at; своя копия для буфера прореза и буфера воды (@F — чтение числа,
## @N — имя). tb — где в буфере таблица. В дальней сетке ступени — только при клетке до CASC_FAR_CELL м.
const CASCADE := """
float cascade_lift_@N(int tb, int id, float lv) {
	return max(0.0, @F(tb + int(@F(tb + id * 2 - 2)) + int(@F(tb + id * 2 - 1)) * CASC_ROW + 1) - lv);
}
vec4 cascade_@N(int tb, int id, float z, float jet, float foam0) {
	int o = tb + int(@F(tb + id * 2 - 2));
	int n = int(@F(tb + id * 2 - 1));
	if (z >= @F(o) - CASC_EDGE || z <= @F(o + n * CASC_ROW) + CASC_EDGE) return vec4(0.0, 0.0, -1.0, 0.0);
	int i = 0;
	while (i < n - 1 && z <= @F(o + (i + 1) * CASC_ROW)) i++;
	float top = @F(o + i * CASC_ROW);
	float h = top - @F(o + (i + 1) * CASC_ROW);
	float k = CASC_RUN / @F(o + i * CASC_ROW + 1);
	float x = (top - z) * k;
	float pool = h * k - CASC_RUN;
	float s = clamp((x - jet) / CASC_RUN, 0.0, 1.0);
	float u = clamp((x - CASC_RUN) / pool, 0.0, 1.0);
	float off = @F(o + i * CASC_ROW + 2);
	float fall = h - off + @F(o + (i + 1) * CASC_ROW + 2);
	float face = mix(CASC_POOL_FOAM, CASC_FACE_FOAM, min(1.0, fall / CASC_LOW));
	float foam = face;
	if (x < jet) foam = mix(i == 0 ? foam0 : CASC_POOL_FOAM, face, x / jet);
	else if (s >= 1.0 && i == n - 1) foam = mix(face, foam0, clamp((x - jet - CASC_RUN) / (pool - jet), 0.0, 1.0));
	else if (s >= 1.0) foam = max(CASC_POOL_FOAM, face * pow(max(0.0, 1.0 - (x - jet - CASC_RUN) / min(CASC_FOOT, pool)), 1.5));
	return vec4(z - top + off + fall * s, 4.0 * u * (1.0 - u), foam, s < 1.0 ? fall / CASC_RUN : 0.0);
}
"""

const CARVE_HEAD := """
layout(set = 0, binding = CARVE_BINDING, std430) readonly buffer Carve { uint C[]; };

float CF(int i) { return uintBitsToFloat(C[i]); }
"""

## Прорез русел — river_carve.gd (cut_at) для одной точки. Куски в клетке сетки поиска идут группами по
## цепочкам (RiverCarve._group_by_chain): по группе — ближайший кусок, затем смесь кусков (этап 7.3 А).
const CARVE := """

// Дальняя сетка (MAIN_GRID, 7.3Е): far_cell > 0 — клетка, м. Узкое для клетки русло не режется (выходит пила ям),
// его рисует линия на земле (river_line); шире FAR_CARVE_FULL клетки — режется целиком.
float far_cell = 0.0;
float carve_rock = 0.0;  // скала у водопада (последний вызов carve_at)
float far_bed_k = 1.0;   // насколько русло в точке прорезано (для цвета дна)

float far_carve_k(float hw) {
	return far_cell > 0.0 ? smoothstep(FAR_CARVE_FROM, FAR_CARVE_FULL, 2.0 * hw / far_cell) : 1.0;
}

// Расстояние до куска o и доля на нём (от начала куска: вычитание близких чисел точное — в мировых
// координатах ~40 км float теряет мм, а на изгибе с крутым падением вреза это меняет выбор куска).
vec2 carve_piece(int o, vec2 p) {
	vec2 pa = vec2(CF(o), CF(o + 1));
	vec2 dv = vec2(CF(o + 2), CF(o + 3)) - pa;
	vec2 rel = p - pa;
	float ll = dot(dv, dv);
	float t = ll > 0.0 ? clamp(dot(rel, dv) / ll, 0.0, 1.0) : 0.0;
	vec2 e = dv * t - rel;
	return vec2(sqrt(dot(e, e)), t);
}

// Врез и «внутри русла» (полуширина − расстояние; рек рядом нет — −1e30) в точке p при высоте рельефа h.
// По цепочке (группа подряд): проход 1 — ближайший кусок, проход 2 — смесь кусков (RiverCarve._blend).
vec2 carve_at(vec2 p, float h) {
	carve_rock = 0.0;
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
	int i = a;
	while (i < b) {
		int ch = int(C[cbase + int(C[items + i])] & 0xffffu);
		int casc = 0;
		int j = i;
		float dmin = 1e30;
		while (j < b) {
			int pj = int(C[items + j]);
			if (int(C[cbase + pj] & 0xffffu) != ch) break;
			dmin = min(dmin, carve_piece(pbase + pj * CARVE_F, p).x);
			j++;
		}
		float ws = 0.0;
		float hw = 0.0;
		float cc = 0.0;
		float bed = 0.0;
		for (int q = i; q < j; q++) {
			int o = pbase + int(C[items + q]) * CARVE_F;
			vec2 dt = carve_piece(o, p);
			float gap = dt.x - dmin;
			if (gap >= CARVE_BLEND) continue;
			float w = 1.0 - gap / CARVE_BLEND;
			w *= w;
			ws += w;
			hw += w * mix(CF(o + 6), CF(o + 7), dt.y);
			cc += w * mix(CF(o + 8), CF(o + 9), dt.y);
			bed += w * mix(CF(o + 4), CF(o + 5), dt.y);
			casc = max(casc, int(C[cbase + int(C[items + q])] >> 16));
		}
		hw /= ws;
		cc /= ws;
		bed /= ws;
		float ck = far_carve_k(hw);
		float extra = 0.0;
		float wide = hw;
		if (casc > 0 && far_cell <= CASC_FAR_CELL) {   // _cut_from: ступени водопада
			float dep = BED_D0 + 2.0 * hw * BED_D1;
			vec4 st = cascade_carve(int(C[6]), casc, bed + dep, 0.0, 0.0);
			float bowl = clamp(CASC_WADE - CASC_FILL * dep
					- cascade_lift_carve(int(C[6]), casc, bed + CASC_FILL * dep - st.x), 0.0, CASC_BOWL);
			wide += CASC_WIDEN * st.y;
			if (st.z >= 0.0) {   // river_cascade.gd rock
				float deep = st.x + bowl * st.y;
				carve_rock = max(carve_rock, dmin < wide ? (st.w > 0.0 ? 1.0 : 0.0)
						: clamp(0.5 + deep / CASC_WALL_K + CASC_ROCK_OUT - (dmin - wide), 0.0, 1.0));
			}
			extra = max(0.0, st.x + bowl * st.y - max(0.0, dmin - wide) * CASC_WALL_K);
		}
		if (wide - dmin > inside) {
			inside = wide - dmin;
			far_bed_k = ck;
		}
		float side = max(0.0, dmin - hw) * CARVE_BANK_K;
		float c = cc - side + extra;
		if (c > cut) {
			c = min(c, h - (bed + side) + extra);
			cut = max(cut, c * ck);
		}
		i = j;
	}
	return vec2(cut, inside);
}
"""

const CARVE_STUB := """
#define CASC_FAR_CELL 0.0
float carve_rock = 0.0;
float far_cell = 0.0;
float far_bed_k = 1.0;
vec2 carve_at(vec2 p, float h) { return vec2(0.0, -1e30); }
"""

## Вода рек и озёр (этап 7.3 В) — river_water.gd water_at, lake_map.gd level_at,
## fresh_water_mesh.gd point_level и object_scatter.gd _fresh_level для одной точки.
## Куски одной цепочки в клетке сетки поиска идут подряд (RiverWater._group_by_chain).
const WATER := """
layout(set = 0, binding = WATER_BINDING, std430) readonly buffer RWater { uint W[]; };
layout(set = 0, binding = LAKES_BINDING, std430) readonly buffer Lakes { uint L[]; };

float WF(int i) { return uintBitsToFloat(W[i]); }
@CASCADE

vec2 water_piece(int o, vec2 p) {
	vec2 pa = vec2(WF(o), WF(o + 1));
	vec2 dv = vec2(WF(o + 2), WF(o + 3)) - pa;
	vec2 rel = p - pa;
	float ll = dot(dv, dv);
	float t = ll > 0.0 ? clamp(dot(rel, dv) / ll, 0.0, 1.0) : 0.0;
	vec2 e = dv * t - rel;
	return vec2(sqrt(dot(e, e)), t);
}

struct RW {
	bool found;
	float level;
	float inside;
	vec2 flow;
	float slope;
	float kind;
	float foam;
	float low;
	float share;
	float outlet;
	float w_in;   // для сырости (water_near.gd): «внутри глади» ближайшей реки, её уровень и полуширина —
	float w_lv;   // и там, где в дальней сетке русло не прорезано
	float w_hw;
};

// river_water.gd water_at
RW water_river(vec2 p) {
	RW r;
	r.found = false;
	r.level = 0.0;
	r.inside = -1e30;
	r.flow = vec2(0.0);
	r.slope = 0.0;
	r.kind = 0.0;
	r.foam = 0.0;
	r.low = 1e30;
	r.share = 0.0;
	r.outlet = 1e30;
	r.w_in = -1e30;
	r.w_lv = 0.0;
	r.w_hw = 0.0;
	if (W[0] == 0u) return r;
	int gn = int(W[1]);
	int gx = clamp(int(floor(p.x / RW_CELL)), 0, gn - 1);
	int gy = clamp(int(floor(p.y / RW_CELL)), 0, gn - 1);
	int g = gy * gn + gx;
	int a = int(W[int(W[2]) + g]);
	int b = int(W[int(W[2]) + g + 1]);
	if (a == b) return r;
	int items = int(W[3]);
	int pbase = int(W[4]);
	int cbase = int(W[5]);
	float best_in = -1e30;
	float b_lv = 0.0;
	vec2 b_fl = vec2(0.0);
	float b_sl = 0.0;
	float b_kind = 0.0;
	float b_fo = 0.0;
	float b_la = 0.0;
	float b_out = 1e30;
	float sw = 0.0;
	float lv = 0.0;
	vec2 fl = vec2(0.0);
	float sl = 0.0;
	float fo = 0.0;
	float la = 0.0;
	float low = 1e30;
	int i = a;
	while (i < b) {
		uint ch = W[cbase + int(W[items + i])] & 0xffffu;
		int casc = 0;
		int j = i;
		float dmin = 1e30;
		float outlet = 1e30;
		int nj = i;
		while (j < b) {
			int pj = int(W[items + j]);
			if ((W[cbase + pj] & 0xffffu) != ch) break;
			vec2 pd = water_piece(pbase + pj * RW_F, p);
			float d = pd.x;
			if (float(W[cbase + pj] >> 28) == KIND_OUTLET) {
				outlet = min(outlet, d - mix(WF(pbase + pj * RW_F + 6), WF(pbase + pj * RW_F + 7), pd.y));
			}
			if (d < dmin) {
				dmin = d;
				nj = j;
			}
			j++;
		}
		bool nc = ((W[cbase + int(W[items + nj])] >> 16) & 0xfffu) != 0u;
		float ws = 0.0;
		float wl = 0.0;
		float wh = 0.0;
		vec2 wf = vec2(0.0);
		float wsl = 0.0;
		float wfo = 0.0;
		float wla = 0.0;
		for (int q = i; q < j; q++) {
			int o = pbase + int(W[items + q]) * RW_F;
			vec2 dt = water_piece(o, p);
			float gap = dt.x - dmin;
			if (gap >= RW_BLEND) continue;
			if (nc && (W[cbase + int(W[items + q])] >> 28) >= KIND_LAKE_LEVEL) continue;
			float w = 1.0 - gap / RW_BLEND;
			w *= w;
			vec2 dv = vec2(WF(o + 2) - WF(o), WF(o + 3) - WF(o + 1));
			float len_m = length(dv);
			ws += w;
			wl += w * mix(WF(o + 4), WF(o + 5), dt.y);
			wh += w * mix(WF(o + 6), WF(o + 7), dt.y);
			wfo += w * mix(WF(o + 8), WF(o + 9), dt.y);
			wla += w * mix(WF(o + 10), WF(o + 11), dt.y);
			casc = max(casc, int((W[cbase + int(W[items + q])] >> 16) & 0xfffu));
			if (len_m > 0.0) {
				wf += w * dv / len_m;
				wsl += w * (WF(o + 4) - WF(o + 5)) / len_m;
			}
		}
		float ck = far_carve_k(wh / ws);
		bool pool = false;
		if (casc > 0 && far_cell <= CASC_FAR_CELL) {   // river_water.gd _step
			float dep = BED_D0 + (wh / ws - STEP_HW0) / STEP_HW1 * BED_D1;
			vec4 st = cascade_water(int(W[6]), casc, wl / ws + STEP_DRY * dep, CASC_JET, wfo / ws);
			if (st.z >= 0.0) {
				float up = cascade_lift_water(int(W[6]), casc, wl / ws - st.x);
				wl += (up - st.x) * ws;
				wh += (CASC_WIDEN * st.y + up / CARVE_BANK_K) * ws;
				wsl = st.w * ws;
				wfo = st.z * ws;
				pool = st.w <= 0.0;
			}
			if (wh / ws + (st.z >= 0.0 ? max(0.0, st.x) / CASC_WALL_K : 0.0) > dmin) low = min(low, wl / ws);
		}
		float ins = wh / ws - dmin;
		if (ins > r.w_in) {
			r.w_in = ins;
			r.w_lv = wl / ws;
			r.w_hw = wh / ws;
		}
		if (ck < 1.0) ins = -1e30;   // гладь — только в целиком прорезанном русле
		if (ins > best_in) {
			best_in = ins;
			b_lv = wl / ws;
			b_fl = wf / ws;
			b_sl = wsl / ws;
			b_kind = pool ? KIND_TAIL : float(W[cbase + int(W[items + nj])] >> 28);
			b_fo = wfo / ws;
			b_la = wla / ws;
			b_out = outlet;
		}
		if (ins > 0.0) {
			sw += ins;
			lv += ins * wl / ws;
			fl += ins * wf / ws;
			sl += ins * wsl / ws;
			fo += ins * wfo / ws;
			la += ins * wla / ws;
		}
		i = j;
	}
	if (best_in < -FUNNEL_REACH) return r;   // found — только ближе RW_MARGIN, остальное — для воронки и перехода к озеру
	if (sw <= 0.0) {
		sw = 1.0;
		lv = b_lv;
		fl = b_fl;
		sl = b_sl;
		fo = b_fo;
		la = b_la;
	}
	float fn = length(fl);
	r.found = best_in >= -RW_MARGIN;
	r.level = lv / sw;
	if (best_in > 0.0) r.w_lv = r.level;
	r.low = low;
	r.inside = best_in;
	r.flow = fn > 0.0 ? fl / fn : vec2(0.0);
	r.slope = sl / sw;
	r.kind = b_kind;
	r.foam = fo / sw;
	r.share = la / sw;
	r.outlet = b_out;
	return r;
}

// river_water.gd funnel
float lake_funnel(RW r, float level) {
	if (r.outlet > 1e29) return level;
	return min(level, r.level + FUNNEL_SLOPE * max(-r.inside, 0.0) + max(r.outlet - FUNNEL_FULL, 0.0));
}

// Линия реки для дальней сетки: вектор от p до ближайшего места реки (x, z), полуширина глади, пена.
// Рек ближе ~FAR_REACH_M нет — полуширина −1e4.
vec4 river_line(vec2 p) {
	vec4 r = vec4(0.0, 0.0, -1e4, 0.0);
	if (W[0] == 0u) return r;
	int gn = int(W[1]);
	int gx = clamp(int(floor(p.x / RW_CELL)), 0, gn - 1);
	int gy = clamp(int(floor(p.y / RW_CELL)), 0, gn - 1);
	int g = gy * gn + gx;
	int b = int(W[int(W[2]) + g + 1]);
	int items = int(W[3]);
	int pbase = int(W[4]);
	float best = 1e30;
	for (int i = int(W[int(W[2]) + g]); i < b; i++) {
		int o = pbase + int(W[items + i]) * RW_F;
		vec2 dt = water_piece(o, p);
		float hw = mix(WF(o + 6), WF(o + 7), dt.y);
		if (dt.x - hw < best) {
			best = dt.x - hw;
			vec2 pa = vec2(WF(o), WF(o + 1));
			r = vec4((vec2(WF(o + 2), WF(o + 3)) - pa) * dt.y - (p - pa), hw, mix(WF(o + 8), WF(o + 9), dt.y));
		}
	}
	return r;
}

// lake_map.gd level_at: выше из озёр, чья собственная доля в точке > 0; в клетке моря озера нет; в квадрате
// с маской (extend) — по плиткам TILE_M
float lake_level(vec2 p) {
	int n = int(L[0]);
	if (n == 0) return NO_LAKE;
	float step = uintBitsToFloat(L[1]);
	int mb = int(L[2]);
	int fb = int(L[3]);
	int x = clamp(int(floor(p.x / step)), 0, n - 1);
	int y = clamp(int(floor(p.y / step)), 0, n - 1);
	float lv = NO_LAKE;
	float fx = p.x / step - 0.5;
	float fy = p.y / step - 0.5;
	int x0 = int(floor(fx));
	int y0 = int(floor(fy));
	int q = clamp(y0, 0, n - 1) * n + clamp(x0, 0, n - 1);
	if (((L[fb + (q >> 2)] >> ((q & 3) * 8)) & 2u) != 0u) {
		int en = int(L[4]);
		int eb = int(L[5]);
		int e = 0;
		int hi = en - 1;
		while (e < hi) {
			int m = (e + hi) >> 1;
			if (int(L[eb + m]) < q) e = m + 1; else hi = m;
		}
		int b = (int(floor(p.y / LAKE_TILE - 8.0)) & 15) * 16 + (int(floor(p.x / LAKE_TILE - 8.0)) & 15);
		// два озера в одном квадрате — две записи подряд, действует более высокая
		for (; e < en && int(L[eb + e]) == q; e++)
			if (((L[eb + en * 2 + e * 8 + (b >> 5)] >> (b & 31)) & 1u) != 0u) lv = max(lv, uintBitsToFloat(L[eb + en + e]));
		return lv;
	}
	if (uintBitsToFloat(L[mb + y * n + x]) <= NO_LAKE) return lv;
	float tx = fx - float(x0);
	float ty = fy - float(y0);
	for (int k = 0; k < 4; k++) {
		int c = clamp(y0 + (k >> 1), 0, n - 1) * n + clamp(x0 + (k & 1), 0, n - 1);
		float w = ((k & 1) == 1 ? tx : 1.0 - tx) * ((k >> 1) == 1 ? ty : 1.0 - ty);
		if (w > 0.0 && ((L[fb + (c >> 2)] >> ((c & 3) * 8)) & 1u) != 0u) lv = max(lv, uintBitsToFloat(L[mb + c]));
	}
	return lv;
}

// water_near.gd share
float wet_share(float dist, float strip, float above) {
	return clamp(1.0 - dist / strip, 0.0, 1.0) * clamp((WET_HIGH - above) / (WET_HIGH - WET_LOW), 0.0, 1.0);
}

// lake_map.gd shore_at + озёрная часть water_near.gd wetness
float lake_wet(vec2 p, float h) {
	int n = int(L[0]);
	if (n == 0) return 0.0;
	float step = uintBitsToFloat(L[1]);
	float fx = p.x / step - 0.5;
	float fy = p.y / step - 0.5;
	int x0 = clamp(int(floor(fx)), 0, n - 1);
	int y0 = clamp(int(floor(fy)), 0, n - 1);
	int q = y0 * n + x0;
	uint fl = L[int(L[3]) + (q >> 2)] >> ((q & 3) * 8);
	float wet = 0.0;
	if ((fl & 8u) != 0u) wet = wet_share(0.0, WET_LAKE, h - uintBitsToFloat(L[int(L[2]) + q]));
	if ((fl & 4u) == 0u) return wet;
	float tx = clamp((fx - float(x0)) * float(NEAR_TILES), 0.0, float(NEAR_TILES));
	float ty = clamp((fy - float(y0)) * float(NEAR_TILES), 0.0, float(NEAR_TILES));
	int ix = min(int(tx), NEAR_TILES - 1);
	int iy = min(int(ty), NEAR_TILES - 1);
	tx -= float(ix);
	ty -= float(iy);
	int en = int(L[6]);
	int eb = int(L[7]);
	int e = 0;
	int hi = en - 1;
	while (e < hi) {
		int m = (e + hi) >> 1;
		if (int(L[eb + m]) < q) e = m + 1; else hi = m;
	}
	for (; e < en && int(L[eb + e]) == q; e++) {
		float d[4];
		for (int k = 0; k < 4; k++) {
			int b = (iy + (k >> 1)) * (NEAR_TILES + 1) + ix + (k & 1);
			d[k] = float((L[eb + en * 2 + e * NEAR_WORDS + (b >> 2)] >> ((b & 3) * 8)) & 255u);
		}
		float dist = mix(mix(d[0], d[1], tx), mix(d[2], d[3], tx), ty) / NEAR_SCALE;
		wet = max(wet, wet_share(dist, WET_LAKE, h - uintBitsToFloat(L[eb + en + e])));
	}
	return wet;
}

// water_near.gd wetness; r — water_river(p). В крупной дальней клетке узкая полоса реки шире и слабее:
// иначе она попадала бы в узлы через раз.
float wetness(vec2 p, float h, RW r) {
	float wet = 0.0;
	if (r.w_in > -1e29) {
		float strip = clamp(2.0 * r.w_hw, WET_RIVER_MIN, WET_RIVER_MAX);
		float wide = max(strip, far_cell);
		wet = wet_share(max(-r.w_in, 0.0), wide, h - r.w_lv) * strip / wide
				* clamp((r.w_lv - K_water_level) / WET_SEA_FADE, 0.0, 1.0);
	}
	return max(wet, lake_wet(p, h));
}

// Гладь в точке p при высоте земли g: fresh_water_mesh.gd point_level (x — уровень или NO_WATER, y, z — течение,
// w — уклон; kind — вид; foam — пена; share — доля озера) и уровень для правила объектов (object_scatter.gd _fresh_level, −1e30 — нет); r — water_river(p).
vec4 fresh_level(vec2 p, float g, RW r, out float kind, out float foam, out float share, out float obj) {
	bool has = r.found;
	float level = min(r.level, max(r.low, g + CASC_WADE));   // river_cascade.gd shallow
	bool wet = r.found && r.inside > 0.0 && level > g;
	vec2 fl = r.flow;
	float sl = r.slope;
	kind = r.kind;
	foam = r.foam;
	share = r.share;
	obj = r.found && r.inside > 0.0 ? r.level : -1e30;
	bool outlet = r.found && r.kind == KIND_OUTLET;
	if (outlet) kind = KIND_RAPIDS;
	float ll = lake_level(p);
	if (ll > NO_LAKE) {
		obj = max(obj, ll);
		float lf = lake_funnel(r, ll);
		bool lowered = lf < ll - LAKE_OVER_M;
		ll = lf;
		bool l_wet = ll > g;
		if (!(outlet && wet) && (!has || (l_wet && !(lowered && wet) && (!wet || ll > level + LAKE_OVER_M)))) {
			has = true;
			level = ll;
			wet = l_wet;
			float off = smoothstep(0.0, LAKE_FADE, -r.inside);
			bool riv = off < 1.0;
			fl = riv ? r.flow : vec2(0.0);
			sl = riv ? r.slope * (1.0 - off) : 0.0;
			kind = KIND_LAKE;
			foam = riv ? r.foam * (1.0 - off) : 0.0;
			share = riv ? mix(r.share, 1.0, off) : 1.0;
		}
	}
	if (!has) {
		kind = 0.0;
		foam = 0.0;
		share = 0.0;
		return vec4(NO_WATER, 0.0, 0.0, 0.0);
	}
	if (!wet && level > g) level = g - SKIRT_M;
	return vec4(level, fl, sl);
}
"""

const WATER_STUB := """
struct RW { float w_in; };
RW water_river(vec2 p) { RW r; r.w_in = -1e30; return r; }
float wetness(vec2 p, float h, RW r) { return 0.0; }
vec4 fresh_level(vec2 p, float g, RW r, out float kind, out float foam, out float share, out float obj) { kind = 0.0; foam = 0.0; share = 0.0; obj = -1e30; return vec4(NO_WATER, 0.0, 0.0, 0.0); }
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

float climate_window(int bi, float above, float slope, float temp, float hum, float hills, float wet) {
	int b = BIOME_BASE + bi * BIOME_STRIDE;
	float w = window(above, b);
	if (w <= 0.0) return 0.0;
	w *= window(slope, b + 3);
	if (w <= 0.0) return 0.0;
	w *= window(temp, b + 6);
	if (w <= 0.0) return 0.0;
	w *= window(hum, b + 9);
	if (w <= 0.0) return 0.0;
	w *= window(hills, b + 12);
	if (w <= 0.0) return 0.0;
	return w * window(wet, b + 28);
}

// --- TerrainSampler.biome_weights ---
void layer_weights(Pt c, float h, float slope, float wet, int first, out float w[MAX_B]) {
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
		float share = remaining * climate_window(i, above, slope, temp, hum, hills, wet);
		w[i] = share;
		remaining -= share;
		if (remaining <= 0.0) return;
	}
	w[int(D[BIOME_HEAD + 3 + last])] = remaining;
}

void biome_weights(Pt c, float h, float slope, float wet, out float w[MAX_B]) {
	layer_weights(c, h, slope, wet, 0, w);
}

// --- TerrainSampler.under_weights: веса без верхних PX_COUNT слоёв (граница в пикселе) ---
void under_weights(Pt c, float h, float slope, float wet, float w[MAX_B], out float u[MAX_B]) {
	for (int i = 0; i < MAX_B; i++) u[i] = w[i];
	if (PX_COUNT == 0 || h <= K_water_level) return;
	float rest = 1.0;
	for (int k = 0; k < PX_COUNT; k++) rest -= w[int(D[BIOME_HEAD + 3 + k])];
	if (rest < 0.01) {
		layer_weights(c, h, slope, wet, PX_COUNT, u);
		return;
	}
	for (int k = 0; k < PX_COUNT; k++) u[int(D[BIOME_HEAD + 3 + k])] = 0.0;
	for (int i = 0; i < MAX_B; i++) u[i] /= rest;
}

// --- RiverCarve.bed_mix: галька дна русла (inside — «внутри русла», м) ---
vec3 bed_mix(vec3 c, float inside) {
	if (inside <= 0.0) return c;
	return mix(c, BED_COLOR, min(inside / BED_BLEND_M, 1.0));
}

// --- RiverCarve.wet_mix: дно под водой (depth — глубина, м, lake — доля озера) ---
vec3 wet_mix(vec3 c, float depth, float lake) {
	if (depth <= BED_WET_FROM) return c;
	float dark = mix(1.0, BED_DARK_K, smoothstep(BED_DARK_FROM, BED_DARK_TO, depth));
	return mix(c, BED_COLOR, min((depth - BED_WET_FROM) / BED_WET_BLEND, 1.0) * lake) * dark;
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
	float rock;     // скала у водопада (river_cascade.gd rock), 0…1
	float bed_k;    // насколько русло прорезано (дальняя сетка; иначе 1)
	float depth;    // глубина рек и озёр, м (−1e30 — воды рядом нет)
	vec4 water;     // гладь (fresh_level): уровень или NO_WATER, течение x, z, уклон
	float w_kind;   // вид глади
	float w_foam;   // пена
	float w_share;  // доля озера
	float w_obj;    // уровень для правила объектов (−1e30 — нет)
	float wet;      // сырость (water_near.gd), 0…1
};

Full full_eval(vec2 pos, float step, int samples, bool given, float hg, float sg, bool carve, out float w[MAX_B]) {
	int nb = int(D[BIOME_HEAD]);
	Full f;
	float hs[4];
	float bed_k = 1.0;
	f.h = 0.0;
	f.cut = 0.0;
	f.inside = -1e30;
	f.rock = 0.0;
	for (int k = 0; k < samples; k++) {
		vec2 d = k == 1 ? vec2(step, 0.0) : k == 2 ? vec2(-step, 0.0)
				: k == 3 ? vec2(0.0, step) : k == 4 ? vec2(0.0, -step) : vec2(0.0);
		Pt s = eval_point(pos + d, k == 0, 15);
		float hk = s.h;
		vec2 cv = vec2(0.0, -1e30);
		if (carve) {
			cv = carve_at(pos + d, s.h);
			hk -= cv.x;
			if (k == 0) {
				bed_k = far_bed_k;
				f.rock = carve_rock;
			}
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
	RW rw;
	f.wet = 0.0;
	if (carve) {
		rw = water_river(pos);
		f.wet = wetness(pos, f.h, rw);
	}
	biome_weights(f.c, f.hw, sw, f.wet, w);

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
	if (f.inside > 0.0) {   // в русле деревьев нет (как object_scatter.gd у ближних), дно — галька
		f.c_sum = 0.0;
		f.h_sum = 0.0;
		f.ground = bed_mix(f.ground, f.inside * bed_k);
		f.far_c = bed_mix(f.far_c, f.inside * bed_k);
	}
	f.bed_k = bed_k;
	f.water = vec4(NO_WATER, 0.0, 0.0, 0.0);
	f.w_kind = 0.0;
	f.w_foam = 0.0;
	f.w_share = 0.0;
	f.w_obj = -1e30;
	f.depth = -1e30;
	if (carve) {
		f.water = fresh_level(pos, f.h, rw, f.w_kind, f.w_foam, f.w_share, f.w_obj);
		if (f.water.x > NO_WATER) {
			// мелкий рельеф рисуется только в мелкой дальней сетке (уровень 0)
			f.depth = f.water.x - f.h - (far_cell > 0.0 && far_cell <= CASC_FAR_CELL ? f.c.micro : 0.0);
			f.ground = wet_mix(f.ground, f.depth, f.w_share);
			f.far_c = wet_mix(f.far_c, f.depth, f.w_share);
		}
		if (f.w_obj > f.h - SHORE_M) {   // в воде деревьев нет (object_scatter.gd _terrain_ok, шаг Б5)
			f.c_sum = 0.0;
			f.h_sum = 0.0;
		}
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
	O[o + OUT_WATER_LEVEL] = f.water.x;
	O[o + OUT_WATER_FX] = f.water.y;
	O[o + OUT_WATER_FZ] = f.water.z;
	O[o + OUT_WATER_SLOPE] = f.water.w;
	O[o + OUT_WATER_KIND] = f.w_kind;
	O[o + OUT_WATER_FOAM] = f.w_foam;
	O[o + OUT_WATER_SHARE] = f.w_share;
	O[o + OUT_WATER_OBJ] = f.w_obj;
	O[o + OUT_ROCK] = f.rock;
	O[o + OUT_WET] = f.wet;
	float u[MAX_B];
	under_weights(f.c, f.hw, (pc.flags & 1) != 0 ? I[i].w : f.slope, f.wet, w, u);
	vec3 uf = wet_mix(bed_mix(far_color(u), f.inside), f.depth, f.w_share);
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
## Высота и крутизна — с прорезом русел (set_carve), в русле полога нет, цвет дна — галька (RiverCarve.bed_mix, wet_mix).
## img_w — гладь рек и озёр (set_water, fresh_water_mesh.gd point_level): уровень (NO_WATER — нет), течение x, z,
## в a — вид + 8 · доля озера в SHARE_STEPS-х + 128 · round(пена · 100) + min(уклон, 0.999) (целая часть: остаток от
## деления на 128 — вид и доля, частное — пена, сотые; дробная — уклон; far_water.gdshader); где вода (правило объектов), полога нет.
## img_h.a — породы деревьев (если заданы и полог есть): s1 + 16·s2 + 256·round(доля s1 среди двух · 1023),
## s1, s2 — две породы с наибольшим весом (как веса пород в старой дали, но только две); −1 — пород нет.
const MAIN_GRID := """
layout(set = 0, binding = 1, rgba32f) uniform restrict writeonly image2D img_h;
layout(set = 0, binding = 2, rgba8) uniform restrict writeonly image2D img_g;
layout(set = 0, binding = 3, rgba8) uniform restrict writeonly image2D img_c;
layout(set = 0, binding = 4, rg32f) uniform restrict writeonly image2D img_e;
layout(set = 0, binding = 6, rgba32f) uniform restrict writeonly image2D img_w;
layout(set = 0, binding = 9, rgba16f) uniform restrict writeonly image2D img_r;
layout(push_constant, std430) uniform PC { ivec2 from; ivec2 size; ivec4 skip; int tex; float cell; int samples; int river; } pc;

void main() {
	ivec2 g = ivec2(gl_GlobalInvocationID.xy);
	if (g.x >= pc.size.x || g.y >= pc.size.y) return;
	ivec2 gc = pc.from + g;
	if (gc.x >= pc.skip.x && gc.y >= pc.skip.y && gc.x < pc.skip.z && gc.y < pc.skip.w) return;
	float w[MAX_B];
	if (pc.river == 1) far_cell = pc.cell;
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
	under_weights(f.c, f.h, f.slope, f.wet, w, u);
	imageStore(img_g, t, vec4(wet_mix(bed_mix(far_color(u), f.inside * f.bed_k), f.depth, f.w_share), min(f.c_sum, 1.0)));
	imageStore(img_c, t, vec4(f.canopy, f.rock));
	imageStore(img_e, t, vec4(f.c.temp_n, f.slope, 0.0, 0.0));
	vec4 rl = river_line(vec2(gc) * pc.cell);
	if (rl.z > 0.0 && (f.h < K_water_level || (f.w_kind == KIND_LAKE && f.water.x > f.h))) rl.z = 0.0;   // под озером и морем линии нет
	imageStore(img_r, t, rl);
	imageStore(img_w, t, vec4(f.water.xyz,
			f.w_kind + 8.0 * round(clamp(f.w_share, 0.0, 1.0) * SHARE_STEPS) + 128.0 * round(clamp(f.w_foam, 0.0, 1.0) * 100.0) + clamp(f.water.w, 0.0, 0.999)));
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
