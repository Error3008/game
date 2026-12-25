shader_type spatial;
// Дальняя гладь рек и озёр (этап 7.3, шаг В2): та же сетка, что у дальних колец (far_ring.gdshader, куски одного
// меша на уровень), но вершина стоит на уровне воды из текстуры w_tex (gpu_terrain.gd, вход «сетка»:
// r — уровень или NO_WATER, g, b — течение x, z, a — вид + 8 · доля озера в 15-х + 128 · пена в сотых + уклон в дробной части). Цвет, прозрачность и рябь — общие
// с ближней водой (fresh_water.gdshaderinc).
//  * Узел без уровня (рядом нет ни реки, ни озера) опускается под землю, а пиксели, где доля таких узлов
//    больше половины, отбрасываются. Где уровень ниже земли (берег, юбка у обрыва) — гладь уходит под рельеф,
//    линия берега — по пересечению, как у ближней воды.
//  * Вырезки — как у колец: дырка-круг под ближними чанками (уровень 0), квадрат уровня помельче (hole_rect,
//    collapse_cells), стык с уровнем покрупнее — переход к его уровню воды (если он там есть).
//  * Где ближние чанки в сцене (near_mask — по клетке на чанк), не рисуем: там своя гладь у каждого чанка,
//    и дальняя не видна под ней вторым слоем.
//  * Уровень 0 опущен на sink_m, как рельеф (берег совпадает с опущенной землёй), но не везде: у ближних чанков
//    (ближе sink_from м от игрока) гладь на настоящем уровне, вровень с ближней — иначе сквозь край ближней воды
//    видна опущенная дальняя (тёмная полоса по краю чанков); к sink_to опускание набирается. К краю своего
//    квадрата (полоса перехода) опускание снова сходит на нет — стык с уровнем 1 (он не опущен) без щели.
//  * Где воду рисует океан (маска моря), не рисуем. Тени на воду не падают.
render_mode blend_mix, cull_back, depth_draw_opaque, specular_schlick_ggx, shadows_disabled;

#include "res://shaders/fresh_water.gdshaderinc"
#include "res://shaders/earth.gdshaderinc"
#include "res://shaders/cloud_shade.gdshaderinc"
#include "res://shaders/mist.gdshaderinc"

const float NO_WATER_BELOW = -9000.0;   // уровень ниже этого — «воды нет» (NO_WATER = −10000)
const float DRY_SINK_M = 2.0;           // узел без уровня — на столько под землю, м
const float NEAR_OVERLAP_M = 0.15;      // дальняя гладь заходит под край ближних чанков на столько (без щели), м

uniform sampler2D h_tex : filter_nearest;   // r — высота земли
uniform sampler2D w_tex : filter_nearest;   // гладь: уровень, течение x, z, вид + уклон
uniform int tex_size = 1;
uniform float micro_k = 0.0;            // 1 — в высоте земли учесть мелкий рельеф (h_tex.b), как у земли уровня 0
uniform float cell_m = 8.0;
uniform vec4 hole_rect = vec4(0.0);
uniform ivec4 collapse_cells = ivec4(0);
uniform ivec4 ring_cells = ivec4(0);
uniform int morph_band = 0;
uniform sampler2D ow_tex : filter_nearest;
uniform int outer_tex_size = 1;
uniform float outer_cell_m = 32.0;
uniform vec3 hole_center = vec3(0.0);
uniform float hole_radius = 0.0;
uniform bool flat_shore = false;        // крупная клетка: сухой узел у воды берёт уровень соседа, гладь не лезет на склон
uniform vec2 rim_m = vec2(0.0);         // край видимого мира, как у земли (earth_rim)
uniform float sink_m = 0.0;
uniform float sink_from = 0.0;          // м от игрока: ближе — без опускания
uniform float sink_to = 0.0;            // м: дальше — опущено на sink_m
uniform vec3 world_offset = vec3(0.0);

varying vec3 world_pos;
varying vec2 gen_xz;
varying float water_y;   // уровень воды (без опускания) — для маски моря
varying float has;       // 1 — у узла есть уровень
varying vec3 flow;       // x, z — течение, z — уклон
varying vec2 look;       // доли: струи, озеро
varying float surf_sink; // насколько опущена гладь, м
varying float foam;      // пена 0…1 (шаг Г1)
varying float land_y;    // настоящая высота земли (без опускания; в полосе перехода — «очень низко»)

ivec2 tx(ivec2 gc) {
	return ((gc % tex_size) + tex_size) % tex_size;
}

ivec2 otx(ivec2 gc) {
	return ((gc % outer_tex_size) + outer_tex_size) % outer_tex_size;
}

void vertex() {
	vec3 wp0 = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	ivec2 gc = ivec2(round((wp0.xz - world_offset.xz) / cell_m));
	ivec2 g0 = gc;
	ivec4 cc = collapse_cells;
	if (gc.x > cc.x && gc.x < cc.z && gc.y > cc.y && gc.y < cc.w) {
		int dl = gc.x - cc.x;
		int dr = cc.z - gc.x;
		int dt = gc.y - cc.y;
		int db = cc.w - gc.y;
		int m = min(min(dl, dr), min(dt, db));
		if (m == dl) gc.x = cc.x; else if (m == dr) gc.x = cc.z; else if (m == dt) gc.y = cc.y; else gc.y = cc.w;
		VERTEX.xz += vec2(gc - g0) * cell_m;
	}
	vec4 wv = texelFetch(w_tex, tx(gc), 0);
	vec4 hv = texelFetch(h_tex, tx(gc), 0);
	float hg = hv.r;
	bool ok = wv.r > NO_WATER_BELOW;
	if (flat_shore && !ok) {
		// Гладь ровно уходит под землю, берег — по пересечению; без этого у крутого берега она поднималась зубцами.
		vec4 best = vec4(hg);
		for (int i = 0; i < 9; i++) {
			vec4 nb = texelFetch(w_tex, tx(gc + ivec2(i % 3 - 1, i / 3 - 1)), 0);
			if (nb.r > NO_WATER_BELOW && nb.r < best.r) {
				best = nb;
				ok = true;
			}
		}
		if (ok) wv = best;
	}
	float lev = ok ? wv.r : hg - DRY_SINK_M;
	float k = 0.0;
	if (morph_band > 0) {
		ivec4 r = ring_cells;
		int d = min(min(gc.x - r.x, r.z - gc.x), min(gc.y - r.y, r.w - gc.y));
		k = clamp(1.0 - float(d) / float(morph_band), 0.0, 1.0);
		if (ok && k > 0.0) {
			// Уровень воды у уровня покрупнее (если у всех четырёх его узлов он есть).
			vec2 po = vec2(gc) * (cell_m / outer_cell_m);
			vec2 fl = floor(po);
			ivec2 o = ivec2(fl);
			vec2 f = po - fl;
			float w00 = texelFetch(ow_tex, otx(o), 0).r;
			float w10 = texelFetch(ow_tex, otx(o + ivec2(1, 0)), 0).r;
			float w01 = texelFetch(ow_tex, otx(o + ivec2(0, 1)), 0).r;
			float w11 = texelFetch(ow_tex, otx(o + ivec2(1, 1)), 0).r;
			if (min(min(w00, w10), min(w01, w11)) > NO_WATER_BELOW) {
				lev = mix(lev, mix(mix(w00, w10, f.x), mix(w01, w11, f.x), f.y), k);
			}
		}
	}
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float sk = sink_m * (1.0 - k);
	if (sink_to > 0.0) {
		sk *= smoothstep(sink_from, sink_to, distance(wp.xz, hole_center.xz));
	}
	VERTEX.y = earth_rim(lev - sk, distance(wp.xz, hole_center.xz), rim_m, ok ? 0.5 : -1.0);
	surf_sink = sk;
	NORMAL = vec3(0.0, 1.0, 0.0);
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	gen_xz = world_pos.xz - world_offset.xz;
	v_cloud_sun = cloud_sun_diff(world_pos, CAMERA_POSITION_WORLD);
	VERTEX.y -= earth_drop(world_pos, CAMERA_POSITION_WORLD);   // world_pos — без изгиба
	water_y = lev;
	land_y = k > 0.0 ? -1e5 : hg + hv.b * micro_k;
	has = ok ? 1.0 : 0.0;
	float ip = floor(wv.a);
	flow = vec3(wv.g, wv.b, wv.a - ip);
	look = fw_kind(mod(ip, 128.0), flow.z);
	foam = floor(ip / 128.0 + 0.001) * 0.01;
}

void fragment() {
	float has_d = fwidth(has);   // > 0 — в треугольнике есть узел без уровня (само has у края сглаживание продолжает за 1)
	if (has < 0.5) discard;
	// Край сетки воды: гладь там наклонная (к узлу без уровня), а земля уровня 0 опущена, и вода проступала полосками
	// на траве. Сравниваем с настоящей высотой земли.
	if (has_d > 1e-4 && water_y < land_y) discard;
	if (hole_radius > 0.0 && distance(world_pos.xz, hole_center.xz) < hole_radius) discard;
	if (all(greaterThanEqual(world_pos.xz, hole_rect.xy)) && all(lessThan(world_pos.xz, hole_rect.zw))) discard;
	if (near_mask_size > 0 && near_at(gen_xz + vec2(NEAR_OVERLAP_M)) && near_at(gen_xz - vec2(NEAR_OVERLAP_M))
			&& near_at(gen_xz + vec2(NEAR_OVERLAP_M, -NEAR_OVERLAP_M)) && near_at(gen_xz + vec2(-NEAR_OVERLAP_M, NEAR_OVERLAP_M))) {
		discard;
	}
	if (gen_xz != clamp(gen_xz, vec2(0.0), vec2(sea_mask_span_m))) discard;   // за краем мира озёр нет: там тянулась бы последняя клетка
	if (fw_is_sea(gen_xz, water_y)) discard;
	vec3 col;
	vec3 n;
	float a;
	float fk;
	fw_shade(gen_xz, flow, look, foam, VERTEX, SCREEN_UV, INV_PROJECTION_MATRIX, INV_VIEW_MATRIX, VIEW_MATRIX, TIME, surf_sink,
			col, a, n, fk);
	ALBEDO = col;
	NORMAL = n;
	ROUGHNESS = mix(roughness, foam_roughness, fk);
	SPECULAR = mix(specular, foam_specular, fk);
	ALPHA = a;
	EMISSION = cloud_sun_fix(col, n, VIEW_MATRIX);
	vec3 seen_pos = (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;   // с изгибом земли
	float mist = mist_cover(CAMERA_POSITION_WORLD, seen_pos, FRAGCOORD.xy);
	if (mist > 0.0) {
		ALBEDO *= 1.0 - mist;
		SPECULAR *= 1.0 - mist;
		EMISSION = EMISSION * (1.0 - mist) + mist_tone(CAMERA_POSITION_WORLD, seen_pos) * mist;
		ALPHA = mix(ALPHA, 1.0, mist);
	}
}
