shader_type spatial;
// Дальние кольца (этап 6.2, шаг 4): одна сетка на уровень, данные — в текстурах, которые заполняет
// видеокарта (gpu_terrain.gd, вход «сетка»; far_ring.gd). Вершина берёт высоту, цвет и полог
// из текстуры по глобальному номеру клетки (по кругу, mod tex_size; номер — из мировой позиции вершины
// минус world_offset, так что кусков сетки может быть сколько угодно); нормаль — по соседям (земля + полог),
// как была у старой дали (плитки, удалены на шаге 7; отсюда же взята фрагментная часть).
// Стыки уровней без юбок: у края своего квадрата (ring_cells, полоса morph_band клеток) вершина плавно
// переходит к поверхности уровня покрупнее (o*_tex): на самом краю — ровно его высота (край квадрата лежит
// на линиях его сетки), так что щели нет. Внутри hole_rect (мировые xz: min.x, min.z, max.x, max.z) —
// уровень помельче, там не рисуем.

uniform sampler2D h_tex : filter_nearest;   // r — высота земли, g — высота полога, b — мелкий рельеф
uniform sampler2D g_tex : filter_nearest;   // rgb — цвет издали (sRGB), a — доля полога
uniform sampler2D c_tex : filter_nearest;   // rgb — цвет крон (sRGB), a — скала у водопада
uniform sampler2D e_tex : filter_nearest;   // граница в пикселе: r — температура без высоты, g — крутизна, °
uniform int tex_size = 1;
uniform float cell_m = 8.0;
uniform float micro_k = 0.0;                // 1 — добавить мелкий рельеф (уровень 0)
uniform vec4 hole_rect = vec4(0.0);         // мировые xz; пусто (min = max) — без вырезки
// Вершины строго внутри этого прямоугольника (глобальные номера клеток: x0, z0, x1, z1) стягиваются
// на его ближний край — на настоящую вершину края, так что треугольники внутри вырождаются и не рисуются.
uniform ivec4 collapse_cells = ivec4(0);
// Переход к уровню покрупнее: свой квадрат (номера клеток), ширина полосы (клеток; 0 — без перехода).
uniform ivec4 ring_cells = ivec4(0);
uniform int morph_band = 0;
uniform sampler2D oh_tex : filter_nearest;
uniform sampler2D og_tex : filter_nearest;
uniform sampler2D oc_tex : filter_nearest;
uniform sampler2D oe_tex : filter_nearest;
uniform int outer_tex_size = 1;
uniform float outer_cell_m = 32.0;

uniform vec3 hole_center = vec3(0.0);   // позиция игрока, мировые координаты
uniform float hole_radius = 0.0;        // м; 0 — без дырки
uniform vec2 rim_m = vec2(0.0);          // край видимого мира (earth.gdshaderinc, earth_rim); 0 — не этот уровень
uniform float sink_m = 0.0;             // насколько опустить плитку, м
uniform float canopy_fade_start = 0.0;  // м от игрока: ближе полога нет
uniform float canopy_fade_end = 0.0;    // м: дальше полог целиком; оба 0 — везде целиком
// Цвет леса (полога) на земле — только дальше пластинок деревьев: от tint_from до tint_full (м от игрока)
// он плавно появляется, ближе — земля своего цвета (там лес — пластинки). Оба 0 — красить везде.
uniform float tint_from = 0.0;
uniform float tint_full = 0.0;
// Линии рек (7.3Е): русло уже клетки сетка не держит (выходит пила ям), поэтому оно там не прорезано, а вода рисуется
// на земле. В узле — вектор до ближайшего места реки: вдоль прямого русла он линеен, и после интерполяции его длина —
// точное расстояние до реки, так что край ровный и на клетке 32 м. river_line_on: 0 — нет, 1 — везде,
// 0.5 — только в полосе перехода к уровню покрупнее (уровень 0: там его русло поднимается к непрорезанной земле).
uniform sampler2D r_tex : filter_nearest;   // xy — вектор до реки, м; z — полуширина глади, м (< 0 — рек рядом нет); w — пена
uniform float river_line_on = 0.0;
uniform vec3 river_line_color : source_color = vec3(0.20, 0.38, 0.36);
uniform vec3 river_foam_color : source_color = vec3(0.90, 0.94, 0.95);
uniform float river_line_roughness = 0.3;
uniform float river_line_specular = 0.4;
uniform vec3 world_offset = vec3(0.0);  // позиция узла мира: мировые − это = координаты генерации
uniform float grove_m = 40.0;           // размер рощ и полян, м
uniform float grove_relief_m = 12.0;    // «высота» рощи для света и тени, м
uniform float tone_m = 160.0;           // размер пятен пород (оттенок), м

// Граница в пикселе (снег, скалы, песок) и мокрая полоса у воды: g_tex.rgb — цвет без этих слоёв, слои кладёт pixel_edge_layers —
// тем же кодом, что у ближних чанков. Параметры слоёв задаёт far_ring.gd.
#include "res://shaders/pixel_edge.gdshaderinc"
#include "res://shaders/cloud_shade.gdshaderinc"
#include "res://shaders/earth.gdshaderinc"

// Дно под глубоким морем (этап 12, шаг 5.2): сквозь воду его почти не видно, поэтому шум границ слоёв там гаснет
// от plain_from_m до plain_to_m глубины и дальше не считается. Только где море есть (sea_mask, как в ocean.gdshader).
uniform sampler2D sea_mask : hint_default_black, filter_linear, repeat_disable;
uniform float sea_mask_span_m = 64000.0;
uniform float plain_from_m = 8.0;
uniform float plain_to_m = 12.0;

varying vec3 world_pos;
varying vec3 v_gen;    // координаты генерации: x, высота земли (без полога), z
varying vec2 v_edge;   // температура без высоты, крутизна °
varying float v_rock;  // скала у водопада (c_tex.a)
varying vec3 ground;   // цвет земли (sRGB)
varying vec4 v_river;  // r_tex
varying vec2 v_rk;     // расстояние узлов до реки, м; видимость линии
varying vec4 canopy;   // цвет крон (sRGB) и доля покрытия × видимость полога

uint hash2(ivec2 c) {
	uint x = uint(c.x) * 0x8da6b343u ^ uint(c.y) * 0xd8163841u;
	x ^= x >> 16u; x *= 0x7feb352du;
	x ^= x >> 15u; x *= 0x846ca68bu;
	x ^= x >> 16u;
	return x;
}

vec3 to_linear(vec3 c) {
	return mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}

ivec2 tx(ivec2 gc) {
	return ((gc % tex_size) + tex_size) % tex_size;
}

ivec2 otx(ivec2 gc) {
	return ((gc % outer_tex_size) + outer_tex_size) % outer_tex_size;
}

float top(ivec2 gc, float fade) {
	vec4 v = texelFetch(h_tex, tx(gc), 0);
	return v.r + v.g * fade;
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
	vec4 hv = texelFetch(h_tex, tx(gc), 0);
	vec4 gv = texelFetch(g_tex, tx(gc), 0);
	vec4 cv = texelFetch(c_tex, tx(gc), 0);
	vec4 ev = texelFetch(e_tex, tx(gc), 0);
	float hg = hv.r;
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float fade = 1.0;
	if (canopy_fade_end > 0.0) {
		fade = smoothstep(canopy_fade_start, canopy_fade_end, distance(wp.xz, hole_center.xz));
	}
	float dx = (top(gc + ivec2(1, 0), fade) - top(gc - ivec2(1, 0), fade)) / (2.0 * cell_m);
	float dz = (top(gc + ivec2(0, 1), fade) - top(gc - ivec2(0, 1), fade)) / (2.0 * cell_m);
	vec3 n = normalize(vec3(-dx, 1.0, -dz));
	float y = hv.r + hv.g * fade + hv.b * micro_k - sink_m;
	if (morph_band > 0) {
		ivec4 r = ring_cells;
		int d = min(min(gc.x - r.x, r.z - gc.x), min(gc.y - r.y, r.w - gc.y));
		float k = clamp(1.0 - float(d) / float(morph_band), 0.0, 1.0);
		if (k > 0.0) {
			// Поверхность уровня покрупнее в этой точке (на линиях его сетки — ровно как у его треугольников).
			vec2 po = vec2(gc) * (cell_m / outer_cell_m);
			vec2 fl = floor(po);
			ivec2 o = ivec2(fl);
			vec2 f = po - fl;
			vec4 h00 = texelFetch(oh_tex, otx(o), 0);
			vec4 h10 = texelFetch(oh_tex, otx(o + ivec2(1, 0)), 0);
			vec4 h01 = texelFetch(oh_tex, otx(o + ivec2(0, 1)), 0);
			vec4 h11 = texelFetch(oh_tex, otx(o + ivec2(1, 1)), 0);
			vec4 hb = mix(mix(h00, h10, f.x), mix(h01, h11, f.x), f.y);
			float t00 = h00.r + h00.g * fade;
			float t10 = h10.r + h10.g * fade;
			float t01 = h01.r + h01.g * fade;
			float t11 = h11.r + h11.g * fade;
			float odx = mix(t10 - t00, t11 - t01, f.y) / outer_cell_m;
			float odz = mix(t01 - t00, t11 - t10, f.x) / outer_cell_m;
			y = mix(y, hb.r + hb.g * fade, k);
			n = normalize(mix(n, normalize(vec3(-odx, 1.0, -odz)), k));
			vec4 g00 = texelFetch(og_tex, otx(o), 0);
			vec4 g10 = texelFetch(og_tex, otx(o + ivec2(1, 0)), 0);
			vec4 g01 = texelFetch(og_tex, otx(o + ivec2(0, 1)), 0);
			vec4 g11 = texelFetch(og_tex, otx(o + ivec2(1, 1)), 0);
			gv = mix(gv, mix(mix(g00, g10, f.x), mix(g01, g11, f.x), f.y), k);
			vec4 c00 = texelFetch(oc_tex, otx(o), 0);
			vec4 c10 = texelFetch(oc_tex, otx(o + ivec2(1, 0)), 0);
			vec4 c01 = texelFetch(oc_tex, otx(o + ivec2(0, 1)), 0);
			vec4 c11 = texelFetch(oc_tex, otx(o + ivec2(1, 1)), 0);
			cv = mix(cv, mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y), k);
			vec4 e00 = texelFetch(oe_tex, otx(o), 0);
			vec4 e10 = texelFetch(oe_tex, otx(o + ivec2(1, 0)), 0);
			vec4 e01 = texelFetch(oe_tex, otx(o + ivec2(0, 1)), 0);
			vec4 e11 = texelFetch(oe_tex, otx(o + ivec2(1, 1)), 0);
			ev = mix(ev, mix(mix(e00, e10, f.x), mix(e01, e11, f.x), f.y), k);
			hg = mix(hg, hb.r, k);
		}
	}
	v_river = texelFetch(r_tex, tx(gc), 0);
	v_river.z = max(v_river.z, -100.0);   // «реки нет» — умеренным числом: у края треугольника сглаживание продолжает значения за него
	v_rk = vec2(length(v_river.xy), river_line_on > 0.75 ? 1.0 : 0.0);
	if (river_line_on > 0.25 && river_line_on < 0.75 && morph_band > 0) {
		ivec4 rc = ring_cells;
		int rd = min(min(gc.x - rc.x, rc.z - gc.x), min(gc.y - rc.y, rc.w - gc.y));
		v_rk.y = smoothstep(0.0, 0.4, 1.0 - float(rd) / float(morph_band));
	}
	NORMAL = n;
	VERTEX.y = earth_rim(y, distance(wp.xz, hole_center.xz), rim_m, 1.0);
	ground = gv.rgb;
	v_rock = cv.a;
	canopy = vec4(cv.rgb, gv.a * (tint_full > 0.0 ? 1.0 : fade));   // с пластинками цвет ведёт tint_*
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_gen = vec3(world_pos.x - world_offset.x, hg, world_pos.z - world_offset.z);
	v_edge = ev.rg;
	v_cloud_sun = cloud_sun_diff(world_pos, CAMERA_POSITION_WORLD);
	VERTEX.y -= earth_drop(world_pos, CAMERA_POSITION_WORLD);   // world_pos — без изгиба
}

float hashf(ivec2 c) {
	return float(hash2(c) & 65535u) / 65535.0;
}

// Плавный шум 0..1 (значения в узлах сетки, сглаженная интерполяция).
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

// Рисунок рощ 0..1.
float grove(vec2 p) {
	return vnoise(p / grove_m) * 0.65 + vnoise(p / (grove_m * 0.4) + vec2(17.3, 5.1)) * 0.35;
}

// Сколько от слоя видно: 1 — его клетка много больше пикселя, 0 — меньше пикселя.
float keep(float px, float size) {
	return 1.0 - smoothstep(size * 0.12, size * 0.45, px);
}

void fragment() {
	if (hole_radius > 0.0 && distance(world_pos.xz, hole_center.xz) < hole_radius) {
		discard;
	}
	if (all(greaterThanEqual(world_pos.xz, hole_rect.xy)) && all(lessThan(world_pos.xz, hole_rect.zw))) {
		discard;
	}
	float noise_k = 1.0;
	float under = px_water - v_gen.y;   // глубина дна под уровнем моря, м
	if (under > plain_from_m) {
		noise_k = 1.0 - smoothstep(plain_from_m, plain_to_m, under) * smoothstep(0.5, 0.75, textureLod(sea_mask, v_gen.xz / sea_mask_span_m, 0.0).r);
	}
	vec4 px = pixel_edge_layers_k(v_gen, world_pos, v_edge.y, v_edge.x, noise_k);
	vec3 gr = px.rgb + ground * px.a;
	// Производные внутри pe_* считаются в условии, поэтому условие — по всему квадрату точек (fwidth).
	float full = noise_k > 0.0 || v_rock > 0.0 ? 1.0 : 0.0;
	full += fwidthFine(full);
	full += fwidthFine(full);
	if (full > 0.0) {
		gr = mix(gr, rock_color, pe_rock(v_rock, v_gen, world_pos)) * pe_wet(v_gen, world_pos, v_edge.y);
	} else {
		gr *= wet_dark;   // так глубоко pe_wet — ровно это число
	}
	float a = canopy.a * px.a;
	if (tint_full > 0.0) {
		a *= smoothstep(tint_from, tint_full, distance(world_pos.xz, hole_center.xz));
	}
	vec3 c = gr;
	if (a > 0.01) {
		vec2 p = world_pos.xz - world_offset.xz;
		vec2 fw = fwidth(p);
		float px = max(fw.x, fw.y);   // метров в пикселе

		// Пятна пород.
		float k_tone = keep(px, tone_m);
		float t = k_tone > 0.0 ? mix(0.5, vnoise(p / tone_m + vec2(3.7, 11.2)), k_tone) : 0.5;
		vec3 can = canopy.rgb * mix(vec3(0.8, 0.85, 0.9), vec3(1.2, 1.15, 1.1), t);

		// Рощи и поляны: доля рощ = a.
		float k_grove = keep(px, grove_m);
		float thr = 1.0 - a;
		float forest = a;   // рощи мельче точки экрана — ровная доля, рисунок не считается
		vec3 gap = gr;
		vec3 can_lit = can * 0.9;
		if (k_grove > 0.0) {
			float m = grove(p);
			float wood = smoothstep(thr - 0.06, thr + 0.06, m);
			forest = mix(a, wood, k_grove);
			// Поляна у края рощи — в тени.
			gap *= mix(1.0, 0.65, smoothstep(thr - 0.25, thr, m) * k_grove);
			// Рельеф рощ: высота = доля леса × рисунок; нормаль — разностями по 1/6 рощи.
			float e = grove_m / 6.0;
			float m1 = grove(p + vec2(e, 0.0));
			float m2 = grove(p + vec2(0.0, e));
			float h0 = wood * (0.5 + m);
			float h1 = smoothstep(thr - 0.06, thr + 0.06, m1) * (0.5 + m1);
			float h2 = smoothstep(thr - 0.06, thr + 0.06, m2) * (0.5 + m2);
			vec2 grad = vec2(h1 - h0, h2 - h0) / e * grove_relief_m;
			vec3 n_world = normalize(vec3(-grad.x, 1.0, -grad.y));
			vec3 n_view = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
			NORMAL = normalize(mix(NORMAL, n_view, k_grove));
		}
		c = mix(gap, can_lit, forest);
	}
	c = to_linear(c);
	float line = 0.0;
	float d = length(v_river.xy);
	// v_rk.x — среднее расстояние узлов: между двумя соседними реками векторы гасят друг друга, а оно — нет. У одной
	// реки оно больше расстояния пикселя не более чем на половину диагонали клетки (0.71).
	if (v_rk.y > 0.0 && v_river.z > 0.0 && v_rk.x < v_river.z + cell_m * 0.75) {
		vec2 pg = world_pos.xz - world_offset.xz;
		vec2 dir = d > 1e-4 ? v_river.xy / d : vec2(1.0, 0.0);
		float ppx = max(length(vec2(dot(dir, dFdx(pg)), dot(dir, dFdy(pg)))), 1e-3);   // метров в пикселе поперёк реки
		float hw = max(v_river.z, 0.5 * ppx);
		line = clamp((hw - d) / ppx + 0.5, 0.0, 1.0) * min(v_river.z / hw, 1.0) * v_rk.y;
		c = mix(c, mix(river_line_color, river_foam_color, v_river.w * 0.55), line);
		// Гладь лежит ровно, а не по склону: иначе на неровностях земли — пятна блика.
		NORMAL = normalize(mix(NORMAL, normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz), line));
	}
	ALBEDO = c;
	ROUGHNESS = mix(1.0, river_line_roughness, line);
	SPECULAR = mix(0.5, river_line_specular, line);
	EMISSION = cloud_sun_fix(ALBEDO, NORMAL, VIEW_MATRIX);
}
