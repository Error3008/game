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
uniform sampler2D c_tex : filter_nearest;   // rgb — цвет крон (sRGB)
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
uniform int outer_tex_size = 1;
uniform float outer_cell_m = 32.0;

uniform vec3 hole_center = vec3(0.0);   // позиция игрока, мировые координаты
uniform float hole_radius = 0.0;        // м; 0 — без дырки
uniform float sink_m = 0.0;             // насколько опустить плитку, м
uniform float canopy_fade_start = 0.0;  // м от игрока: ближе полога нет
uniform float canopy_fade_end = 0.0;    // м: дальше полог целиком; оба 0 — везде целиком
uniform vec3 world_offset = vec3(0.0);  // позиция узла мира: мировые − это = координаты генерации
uniform float crown_cell_m = 8.0;       // шаг сетки крон, м
uniform float crown_normal = 0.8;       // насколько купол кроны меняет нормаль (0 — плоско)
uniform float grove_m = 40.0;           // размер рощ и полян, м
uniform float grove_relief_m = 12.0;    // «высота» рощи для света и тени, м
uniform float tone_m = 160.0;           // размер пятен пород (оттенок), м

varying vec3 world_pos;
varying vec3 ground;   // цвет земли (sRGB)
varying vec4 canopy;   // цвет крон (sRGB) и доля покрытия × видимость полога

uint hash2(ivec2 c) {
	uint x = uint(c.x) * 0x8da6b343u ^ uint(c.y) * 0xd8163841u;
	x ^= x >> 16u; x *= 0x7feb352du;
	x ^= x >> 15u; x *= 0x846ca68bu;
	x ^= x >> 16u;
	return x;
}

// Четыре случайных числа 0..1 на клетку.
vec4 rnd4(ivec2 c) {
	uint h = hash2(c);
	uint g = hash2(c + ivec2(7919, 104729));
	return vec4(float(h & 65535u), float(h >> 16u), float(g & 65535u), float(g >> 16u)) / 65535.0;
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

float top(ivec2 gc) {
	vec4 v = texelFetch(h_tex, tx(gc), 0);
	return v.r + v.g;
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
	float dx = (top(gc + ivec2(1, 0)) - top(gc - ivec2(1, 0))) / (2.0 * cell_m);
	float dz = (top(gc + ivec2(0, 1)) - top(gc - ivec2(0, 1))) / (2.0 * cell_m);
	vec3 n = normalize(vec3(-dx, 1.0, -dz));
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float fade = 1.0;
	if (canopy_fade_end > 0.0) {
		fade = smoothstep(canopy_fade_start, canopy_fade_end, distance(wp.xz, hole_center.xz));
	}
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
			float t00 = h00.r + h00.g;
			float t10 = h10.r + h10.g;
			float t01 = h01.r + h01.g;
			float t11 = h11.r + h11.g;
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
		}
	}
	NORMAL = n;
	VERTEX.y = y;
	ground = gv.rgb;
	canopy = vec4(cv.rgb, gv.a * fade);
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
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
	float a = canopy.a;
	vec3 c = ground;
	if (a > 0.01) {
		vec2 p = world_pos.xz - world_offset.xz;
		vec2 fw = fwidth(p);
		float px = max(fw.x, fw.y);   // метров в пикселе

		// Пятна пород.
		float t = mix(0.5, vnoise(p / tone_m + vec2(3.7, 11.2)), keep(px, tone_m));
		vec3 can = canopy.rgb * mix(vec3(0.8, 0.85, 0.9), vec3(1.2, 1.15, 1.1), t);

		// Рощи и поляны: доля рощ = a.
		float k_grove = keep(px, grove_m);
		float thr = 1.0 - a;
		float m = grove(p);
		float forest = mix(a, smoothstep(thr - 0.06, thr + 0.06, m), k_grove);
		// Поляна у края рощи — в тени.
		vec3 gap = ground * mix(1.0, 0.65, smoothstep(thr - 0.25, thr, m) * k_grove);
		vec3 can_lit = can * 0.9;
		if (k_grove > 0.0) {
			// Рельеф рощ: высота = доля леса × рисунок; нормаль — разностями по 1/6 рощи.
			float e = grove_m / 6.0;
			float h0 = smoothstep(thr - 0.06, thr + 0.06, m) * (0.5 + m);
			float h1 = smoothstep(thr - 0.06, thr + 0.06, grove(p + vec2(e, 0.0))) * (0.5 + grove(p + vec2(e, 0.0)));
			float h2 = smoothstep(thr - 0.06, thr + 0.06, grove(p + vec2(0.0, e))) * (0.5 + grove(p + vec2(0.0, e)));
			vec2 grad = vec2(h1 - h0, h2 - h0) / e * grove_relief_m;
			vec3 n_world = normalize(vec3(-grad.x, 1.0, -grad.y));
			vec3 n_view = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
			NORMAL = normalize(mix(NORMAL, n_view, k_grove));
		}
		c = mix(gap, can_lit, forest);

		// Отдельные кроны внутри рощ.
		float k_crown = keep(px, crown_cell_m) * step(0.01, forest);
		if (k_crown > 0.0) {
			vec2 g = p / crown_cell_m;
			ivec2 gi = ivec2(floor(g));
			vec2 gf = g - floor(g);
			float best = 0.0;       // высота купола в этой точке (0 — просвет)
			vec2 dv = vec2(0.0);    // смещение от центра кроны в долях радиуса
			float tint = 0.5;
			float presence = 0.9;
			for (int y = -1; y <= 1; y++) {
				for (int x = -1; x <= 1; x++) {
					ivec2 o = ivec2(x, y);
					vec4 r = rnd4(gi + o);
					if (r.w > presence) {
						continue;
					}
					vec2 ctr = vec2(o) + 0.2 + 0.6 * r.xy;
					float rad = 0.5 + 0.3 * r.z;
					vec2 d = (gf - ctr) / rad;
					float d2 = dot(d, d);
					if (d2 < 1.0) {
						float h = sqrt(1.0 - d2) * rad;   // купол; больше крона — выше
						if (h > best) {
							best = h;
							dv = d;
							tint = r.z;
						}
					}
				}
			}
			vec3 pat;
			if (best > 0.0) {
				float hn = sqrt(max(0.0, 1.0 - dot(dv, dv)));
				pat = can * (0.85 + 0.3 * tint) * mix(0.75, 1.05, hn);
				vec3 n_world = normalize(vec3(dv.x, hn + 0.3, dv.y));
				vec3 n_view = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
				NORMAL = normalize(mix(NORMAL, n_view, crown_normal * k_crown * forest));
			} else {
				pat = can * 0.45;   // тень под кронами
			}
			c = mix(c, mix(gap, pat, forest), k_crown);
		}
	}
	ALBEDO = to_linear(c);
}
