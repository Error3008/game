// Гладь рек и озёр — общая часть шейдеров ближней (fresh_water.gdshader, сетка по чанкам) и дальней
// (far_water.gdshader, этап 7.3 В2: сетка дальних колец) воды, чтобы цвет и рябь совпадали на стыке.
// Основа — ocean.gdshader (цвет и прозрачность по глубине из буфера глубины экрана, маска моря), но без волн:
// гладь ровная на уровне воды, рябь — только нормалью.
//  * Реки зеленоватые и прозрачнее моря, озёра темнее и синее, рябь на озере почти не видна.
//  * Рябь гранёная (7.3Е, в стиле моря и рельефа): по воде — сетка треугольников facet_m, каждый плоский
//    (одна нормаль на треугольник). Узлы покачиваются, а крупный шум их высот плывёт по течению (два слоя,
//    гаснущие по очереди, как карта течения). На реке грани острее, на озере спокойнее. Только нормалью.
//  * Цвет по глубине ступенями (color_bands полос с чётким краем), у берега светлая полоса с чётким краем.
//  * Край мягкий по толще воды.
// Течение flow: x, z — направление (единичное), z-я компонента вектора (flow.z) — уклон глади (падение на метр),
// w — вид (0 река, 1 пороги, 2 водопад, 3 устье, 4 озеро) + 8 · доля озера в 15-х. Номер вида между вершинами
// смешивать нельзя (между 3 и 0 прошёл бы через «водопад» — ложные белые линии), поэтому в vertex() он
// разбирается на две доли (fw_kind): look.x — струи пены, look.y — озеро; смешиваются они. foam — пена 0…1 (шаг Г1: водопады, пороги, пятно под ними).
// Пена (шаг Г2): на порогах и водопадах — быстрые белые полосы вдоль течения, на пятне у подножия — «кипящие»
// пятна с рваным краем; где пены много — вода светлая и непрозрачная. Вдали узора нет — просто светлее вода.

#include "res://shaders/earth.gdshaderinc"

// --- реки ---
uniform vec3 river_shallow : source_color = vec3(0.26, 0.46, 0.42);   // 7.3Е: было (0.32, 0.46, 0.36)
uniform vec3 river_deep : source_color = vec3(0.08, 0.24, 0.22);
uniform float river_clarity_m = 1.8;     // за сколько метров толщи вода становится непрозрачной
uniform float river_color_depth_m = 1.5; // за сколько метров цвет уходит от мелкого к глубокому
// --- озёра ---
uniform vec3 lake_shallow : source_color = vec3(0.16, 0.30, 0.34);
uniform vec3 lake_deep : source_color = vec3(0.05, 0.17, 0.24);
uniform float lake_clarity_m = 1.6;
uniform float lake_color_depth_m = 2.0;
// --- общее ---
uniform float shallow_alpha = 0.58;      // непрозрачность у самого берега (7.3Е: было 0.42 — мелкая река читалась как мокрый песок)
uniform float deep_alpha = 0.93;         // непрозрачность на глубине
uniform float edge_soft_m = 0.08;        // мягкий край у кромки (толща воды, м)
uniform vec3 bank_color : source_color = vec3(0.55, 0.66, 0.60);
uniform float bank_m = 0.12;             // светлая полоса у берега: мельче этого, м
uniform float bank_strength = 0.3;
uniform int color_bands = 4;             // полос цвета по глубине (0 — плавно, как раньше)
uniform float band_soft = 1.0;           // ширина края полосы и светлой полосы, пикселей
uniform float roughness = 0.3;           // 7.3Е: было 0.12 — блик как у пластика
uniform bool foam_debug = false;         // проверка: пена — красным
uniform float specular = 0.4;

// --- пена ---
uniform vec3 foam_color : source_color = vec3(0.90, 0.94, 0.95);
uniform float foam_alpha = 0.96;         // непрозрачность сплошной пены
uniform float foam_roughness = 0.8;
uniform float foam_specular = 0.15;
uniform float foam_streak_len_m = 3.0;   // полосы: длина вдоль течения, м
uniform float foam_streak_width_m = 0.3; // ширина поперёк, м
uniform float foam_speed_k = 1.5;        // полосы бегут быстрее ряби: · скорость течения
uniform float foam_speed_max = 4.0;      // м/с
uniform float foam_tile_m = 8.0;         // клетка, в которой узор повёрнут по течению, м
uniform float foam_boil_m = 2.5;         // размер «кипящих» пятен, м
uniform float foam_boil_rate = 0.35;     // скорость кипения, клеток в секунду
uniform float foam_edge = 0.9;           // насколько узор рвёт край пены
uniform float foam_streak_edge = 1.4;    // на порогах и водопадах узор рвёт пену сильнее — видны полосы
uniform float foam_streak_gain = 0.8;    // и сплошной пены там меньше
uniform float foam_edge_soft = 0.08;     // мягкость края полос
uniform float foam_boil_gain = 0.74;     // и в пятнах пены меньше сплошной: видна вода
uniform float foam_boil_soft = 0.16;     // мягкость края пятен
uniform vec2 streak_slope = vec2(0.25, 0.7); // водопад: струи — от первого уклона глади до второго набирают силу, положе — пятна
uniform float foam_near_m = 120.0;       // дальше узор пены гаснет…
uniform float foam_far_m = 250.0;        // …и дальше вода просто светлее
uniform float foam_far_strength = 0.55;  // насколько светлее вдали (при пене 1)

// --- рябь и течение ---
uniform float facet_m = 2.4;             // размер граней (сторона клетки сетки треугольников), м
uniform float river_facet = 0.6;         // высота горбов граней на реке, м (наклон грани ≈ высота / размер)
uniform float lake_facet = 0.35;        // на озере — спокойнее, но не зеркало
uniform float facet_wave_m = 7.0;        // размер крупного шума высот узлов (гребни, плывущие по течению), м
uniform float facet_bob_hz = 0.35;       // покачивание узлов, раз в секунду
uniform float facet_bob_share = 0.45;    // доля покачивания в высоте узла (остальное — крупный шум)
uniform float flow_base = 0.35;          // скорость течения на равнине, м/с
uniform float flow_per_slope = 5.0;      // прибавка: · √уклона, м/с
uniform float flow_max = 2.5;            // м/с
uniform float flow_period_s = 2.0;       // период смены слоёв ряби, с
uniform vec2 lake_drift = vec2(0.05, 0.03);  // медленный дрейф ряби на озере, м/с
uniform float ripple_far_m = 160.0;      // дальше грани гаснут (мельтешат), с половины этого

// Маска моря (как в ocean.gdshader): там, где гладь океана рисуется и вода на уровне моря, воду рисует океан.
uniform sampler2D sea_mask : hint_default_black, filter_linear, repeat_disable;
uniform float sea_mask_span_m = 64000.0;
uniform float sea_level = 0.0;
uniform float sea_clip_m = 0.05;

uniform sampler2D depth_tex : hint_depth_texture, filter_nearest, repeat_disable;

// Ближние чанки в сцене (far_ring.gd set_near_chunks): тексель (номер чанка − near_mask_origin) > 0.5 — чанк есть;
// near_mask_size 0 — маски нет. Там дно — рельеф чанка (настоящая высота), вне их — дальние кольца, а уровень 0
// колец опущен на bed_sink_m: глубину по буферу глубины там надо уменьшить на столько (иначе у края чанков
// вода темнее — луч уходит под край чанка на опущенную землю).
uniform sampler2D near_mask : filter_nearest, repeat_disable;
uniform ivec2 near_mask_origin = ivec2(0);
uniform int near_mask_size = 0;
uniform float chunk_m = 16.0;
uniform float bed_sink_m = 0.0;

// Ближний чанк в сцене в точке p (координаты генерации).
bool near_at(vec2 p) {
	ivec2 mc = ivec2(floor(p / chunk_m)) - near_mask_origin;
	return all(greaterThanEqual(mc, ivec2(0))) && all(lessThan(mc, ivec2(near_mask_size)))
			&& texelFetch(near_mask, mc, 0).r > 0.5;
}

// Воду здесь рисует океан (точка gen_xz в координатах генерации, уровень глади water_y).
bool fw_is_sea(vec2 gen_xz, float water_y) {
	return water_y <= sea_level + sea_clip_m && texture(sea_mask, gen_xz / sea_mask_span_m).r >= 0.5;
}

// Вид из вершины (вид + 8 · доля озера в 15-х) и уклон глади → доли: x — струи пены (пороги — всегда, водопад — где
// гладь крутая: ровная вода перед обрывом — без струй), y — озеро.
vec2 fw_kind(float w, float slope) {
	float kind = mod(w, 8.0);
	float streak = kind > 0.5 && kind < 1.5 ? 1.0
			: (kind > 1.5 && kind < 2.5 ? smoothstep(streak_slope.x, streak_slope.y, slope) : 0.0);
	return vec2(streak, clamp(floor(w / 8.0 + 0.01) / 15.0, 0.0, 1.0));
}

// Хэш узла по целым числам (как в ocean.gdshader: без потери точности на десятках километров).
float fw_hash2(vec2 c) {
	uvec2 q = uvec2(ivec2(c));
	uint h = (q.x * 1597334673u) ^ (q.y * 3812015801u);
	h = (h ^ (h >> 16u)) * 2246822519u;
	h ^= h >> 13u;
	return float(h) * (1.0 / 4294967295.0);
}

// Шум значений с производными: x — значение 0…1, yz — наклон по x и z (в долях на клетку шума).
vec3 fw_vnoise_d(vec2 p) {
	vec2 i = floor(p);
	vec2 f = p - i;
	vec2 u = f * f * (3.0 - 2.0 * f);
	vec2 du = 6.0 * f * (1.0 - f);
	float a = fw_hash2(i);
	float b = fw_hash2(i + vec2(1.0, 0.0));
	float c = fw_hash2(i + vec2(0.0, 1.0));
	float d = fw_hash2(i + vec2(1.0, 1.0));
	float k1 = b - a;
	float k2 = c - a;
	float k3 = a - b - c + d;
	return vec3(a + k1 * u.x + k2 * u.y + k3 * u.x * u.y,
			du.x * (k1 + k3 * u.y),
			du.y * (k2 + k3 * u.x));
}

// Высота узла c сетки граней (в долях, примерно −1…1): покачивание со своей фазой и частотой +
// крупный шум, сдвинутый по течению (два слоя off0/off1 с весами w0/w1).
float fw_node_h(vec2 c, vec2 off0, vec2 off1, float w0, float w1, float time) {
	float r = fw_hash2(c + vec2(101.0, 37.0));
	float r2 = fw_hash2(c + vec2(-53.0, 211.0));
	float bob = sin(6.2831853 * (time * facet_bob_hz * (0.7 + 0.6 * r) + r2));
	vec2 p = c * facet_m;
	float n0 = fw_vnoise_d((p - off0) / facet_wave_m).x;
	float n1 = fw_vnoise_d((p - off1) / facet_wave_m + vec2(7.7, 3.1)).x;
	float n = (n0 * w0 + n1 * w1 - 0.5) / max(sqrt(w0 * w0 + w1 * w1), 0.5);
	return bob * facet_bob_share + n * 2.0 * (1.0 - facet_bob_share);
}

// Наклон грани (dh/dx, dh/dz) в точке p, в долях на метр: клетка facet_m делится диагональю на два
// треугольника (направление диагонали — по хэшу клетки, чтобы сетка не была рядами), наклон
// постоянный на треугольник — грань плоская.
vec2 fw_facet_grad(vec2 p, vec2 off0, vec2 off1, float w0, float w1, float time) {
	vec2 q = p / facet_m;
	vec2 i = floor(q);
	vec2 f = q - i;
	// o — угол треугольника, где прямой угол; нужны он и два соседа по сторонам клетки (четвёртый узел не считаем).
	vec2 o;
	if (fw_hash2(i + vec2(13.0, -71.0)) < 0.5) {
		o = f.x > f.y ? vec2(1.0, 0.0) : vec2(0.0, 1.0);   // диагональ 00–11
	} else {
		o = f.x + f.y < 1.0 ? vec2(0.0) : vec2(1.0);       // диагональ 10–01
	}
	vec2 s = 1.0 - 2.0 * o;
	float h = fw_node_h(i + o, off0, off1, w0, w1, time);
	float hx = fw_node_h(i + vec2(1.0 - o.x, o.y), off0, off1, w0, w1, time);
	float hz = fw_node_h(i + vec2(o.x, 1.0 - o.y), off0, off1, w0, w1, time);
	vec2 g = (vec2(hx, hz) - h) * s;
	return g / facet_m;
}

// Полосы пены вдоль течения 0…1. Узор повёрнут по течению в каждой клетке foam_tile_m со своим началом
// координат (иначе вдали от начала мира малый поворот течения сильно сдвигает полосы), клетки смешаны
// по весам — без швов. tt — сдвиг слоя вдоль течения, м.
float fw_streak(vec2 p, vec2 fdir, float tt) {
	vec2 perp = vec2(-fdir.y, fdir.x);
	vec2 q = p / foam_tile_m - 0.5;
	vec2 i = floor(q);
	vec2 f = q - i;
	float sum = 0.0;
	float wsum = 0.0;
	float w2 = 0.0;
	for (int k = 0; k < 4; k++) {
		vec2 o = vec2(float(k & 1), float(k >> 1));
		vec2 c = i + o;
		vec2 lp = p - (c + 0.5) * foam_tile_m;
		vec2 r = vec2(fw_hash2(c), fw_hash2(c + vec2(31.0, 57.0))) * 97.0;
		vec2 sp = vec2((dot(lp, fdir) - tt) / foam_streak_len_m, dot(lp, perp) / foam_streak_width_m) + r;
		float n = fw_vnoise_d(sp).x * 0.65 + fw_vnoise_d(sp * vec2(2.1, 2.7) + vec2(5.3, 1.7)).x * 0.35;
		vec2 ww = mix(1.0 - f, f, o);
		float w = ww.x * ww.y;
		sum += (n - 0.5) * w;
		wsum += w;
		w2 += w * w;
	}
	// Смешение гасит размах — возвращаем его.
	return clamp(0.5 + sum / max(sqrt(w2), 0.3), 0.0, 1.0);
}

// «Кипящие» пятна 0…1: два шума, бегущие навстречу (рисунок всё время меняется), сдвиг p — дрейф по течению.
float fw_boil(vec2 p, float time) {
	vec2 q = p / foam_boil_m;
	float b = time * foam_boil_rate;
	return fw_vnoise_d(q + vec2(b, 0.37 * b)).x * 0.55
			+ fw_vnoise_d(q * 1.9 + vec2(-0.6 * b, -1.3 * b) + vec2(11.1, 4.3)).x * 0.45;
}

// Цвет, прозрачность и нормаль глади в точке экрана. vertex — точка глади в пространстве камеры (VERTEX),
// screen_uv — SCREEN_UV, матрицы — как в fragment(). surf_sink_m — насколько сама гладь опущена ниже настоящего
// уровня (дальняя вода уровня 0; ближняя — 0). Глубина и толща — как если бы и гладь, и дно были на настоящей высоте.
// Выход: albedo, alpha, normal (в пространстве камеры), foam_k — доля пены (для шероховатости и блеска).
void fw_shade(vec2 gen_xz, vec3 flow, vec2 look, float foam, vec3 vertex, vec2 screen_uv, mat4 inv_proj, mat4 inv_view, mat4 view,
		float time, float surf_sink_m, out vec3 albedo, out float alpha, out vec3 normal, out float foam_k) {
	float lake_k = look.y;

	// Дно за водой: точка из буфера глубины → мир.
	float d = texture(depth_tex, screen_uv).r;
	vec4 v = inv_proj * vec4(screen_uv * 2.0 - 1.0, d, 1.0);
	v.xyz /= v.w;
	vec3 floor_w = (inv_view * vec4(v.xyz, 1.0)).xyz;
	vec3 surf_w = (inv_view * vec4(vertex, 1.0)).xyz;
	floor_w.y += earth_drop(floor_w, inv_view[3].xyz);   // глубина — без изгиба земли
	surf_w.y += earth_drop(surf_w, inv_view[3].xyz);
	float depth_raw = max(surf_w.y - floor_w.y, 0.0);
	float thick = max(length(v.xyz - vertex), 0.0);       // толща по лучу взгляда — для прозрачности
	float lower = -surf_sink_m;                            // дно в буфере ниже настоящего относительно глади, м
	if (bed_sink_m > 0.0 && near_mask_size > 0 && !near_at(gen_xz + floor_w.xz - surf_w.xz)) {
		lower += bed_sink_m;
	}
	float depth_v = max(depth_raw - lower, 0.0);           // глубина по вертикали — для цвета
	if (lower != 0.0) {
		// Поправка толщи — только для ровной глади, на которую смотрят сверху. Фон не ниже глади (взгляд вверх: небо,
		// горы) и крутая струя — без неё: иначе толща обнулялась бы, и кромка водопада на фоне неба пропадала.
		vec3 tri = cross(dFdx(surf_w), dFdy(surf_w));
		float flat_k = smoothstep(0.9, 0.97, abs(tri.y) / max(length(tri), 1e-9));
		if (depth_raw <= 0.0) flat_k = 0.0;
		thick *= mix(1.0, clamp(depth_v / max(depth_raw, 1e-4), 0.0, 10.0), flat_k);
	}

	// Рябь по течению: два слоя со сдвигом на полпериода; каждый плывёт по течению и сбрасывается,
	// когда второй на пике — сброс не виден.
	vec2 fdir = flow.xy;
	float speed = clamp(flow_base + flow_per_slope * sqrt(max(flow.z, 0.0)), 0.0, flow_max);
	vec2 vel = mix(fdir * speed, lake_drift, lake_k);
	float t0 = fract(time / flow_period_s);
	float t1 = fract(time / flow_period_s + 0.5);
	float w0 = 1.0 - abs(1.0 - 2.0 * t0);
	float w1 = 1.0 - w0;
	float dist = length(vertex);

	// Пена: узор вблизи, вдали — ровная доля.
	float cover = 0.0;
	float shade = 1.0;
	if (foam > 0.002) {
		float far_k = smoothstep(foam_near_m, foam_far_m, dist);
		float near_cover = 0.0;
		if (far_k < 1.0) {
			float fs = min(speed * foam_speed_k, foam_speed_max);
			// Полосы — на порогах и водопадах, пятна — на остальной воде (подножие).
			float sk = clamp(look.x, 0.0, 1.0);
			float pat = 0.5;
			if (sk > 0.0) {
				float s0 = fw_streak(gen_xz, fdir, fs * t0 * flow_period_s);
				float s1 = fw_streak(gen_xz + vec2(3.7, 1.9), fdir, fs * t1 * flow_period_s);
				pat = mix(pat, (s0 * w0 + s1 * w1 - 0.5) / max(sqrt(w0 * w0 + w1 * w1), 0.5) + 0.5, sk);
			}
			if (sk < 1.0) {
				vec2 drift = fdir * speed * 0.4 * flow_period_s;
				float b0 = fw_boil(gen_xz - drift * t0, time);
				float b1 = fw_boil(gen_xz - drift * t1 + vec2(9.3, 2.1), time);
				float bp = (b0 * w0 + b1 * w1 - 0.5) / max(sqrt(w0 * w0 + w1 * w1), 0.5) + 0.5;
				pat = mix(bp, pat, sk);
			}
			pat = clamp(pat, 0.0, 1.0);
			float edge = mix(foam_edge, foam_streak_edge, sk);
			float gain = mix(foam_boil_gain, foam_streak_gain, sk);
			float soft = mix(foam_boil_soft, foam_edge_soft, sk);
			near_cover = smoothstep(0.5 - soft, 0.5 + soft, foam * gain + (pat - 0.5) * edge);
			shade = mix(0.72 + 0.4 * pat, 1.0, far_k);
		}
		cover = mix(near_cover, foam * foam_far_strength, far_k);
	}
	foam_k = cover;

	float strength = mix(river_facet, lake_facet, lake_k);
	strength *= 1.0 - smoothstep(ripple_far_m * 0.5, ripple_far_m, dist);
	strength *= 1.0 - 0.6 * cover;                 // пена глушит рябь
	strength *= smoothstep(0.0, 0.15, depth_v);   // у самой кромки гладь ровная
	vec2 grad = vec2(0.0);
	if (strength > 0.0) {
		// Шум высот узлов плывёт по течению (сдвиг ограничен периодом — грань остаётся плоской).
		grad = fw_facet_grad(gen_xz, vel * (t0 * flow_period_s), vel * (t1 * flow_period_s), w0, w1, time);
	}
	vec3 n_w = normalize(vec3(-grad.x * strength, 1.0, -grad.y * strength));
	normal = normalize((view * vec4(n_w, 0.0)).xyz);

	// Цвет по глубине: мелко — светлее, глубоко — темнее; у берега светлая полоса.
	vec3 shallow_c = mix(river_shallow, lake_shallow, lake_k);
	vec3 deep_c = mix(river_deep, lake_deep, lake_k);
	float color_m = mix(river_color_depth_m, lake_color_depth_m, lake_k);
	float clarity = mix(river_clarity_m, lake_clarity_m, lake_k);
	float ck = 1.0 - exp(-depth_v / color_m);
	if (color_bands > 1) {
		// Ступени: полоса b → доля b / (полос − 1), край полосы — band_soft пикселей.
		float nb = float(color_bands);
		float b = min(ck * nb, nb - 0.001);
		float aa = clamp(fwidth(b) * band_soft, 1e-3, 0.5);
		float fb = floor(b);
		ck = min(fb + smoothstep(1.0 - aa, 1.0, b - fb), nb - 1.0) / (nb - 1.0);
	}
	vec3 col = mix(shallow_c, deep_c, ck);
	// Светлая полоса у берега — с чётким краем на глубине bank_m.
	float baa = clamp(fwidth(depth_v) * band_soft, 0.003, bank_m * 0.5);
	float bank = 1.0 - smoothstep(bank_m - baa, bank_m + baa, depth_v);
	albedo = mix(col, bank_color, bank * bank_strength);

	float a = mix(shallow_alpha, deep_alpha, 1.0 - exp(-thick / clarity));
	a = max(a, bank * bank_strength * 0.6);
	// Пена поверх: светлая и почти непрозрачная.
	albedo = mix(albedo, min(foam_color * shade, vec3(1.0)), cover);
	a = mix(a, foam_alpha, cover);
	alpha = a * smoothstep(0.0, edge_soft_m, thick);
	if (foam_debug) {
		albedo = mix(albedo, vec3(1.0, 0.0, 0.0), foam);
		alpha = max(alpha, foam);
	}
}
