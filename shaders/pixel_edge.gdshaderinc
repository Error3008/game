// Граница в пикселе (BiomeData.pixel_edge, сейчас снег, скалы и песок) — общая часть шейдеров рельефа:
// ближних чанков (terrain_chunk.gdshader) и дальних колец (far_ring.gdshader), чтобы край совпадал.
// Цвет под этими слоями приходит из вершин (без них, TerrainSampler.under_weights), а сами слои кладутся
// здесь, в каждой точке экрана: по высоте точки, крутизне (плавно между узлами) и температуре (шум — между
// узлами, поправка на высоту — по высоте точки). Край узкий (edge_half_m в каждую сторону) с лёгким шумом;
// издали, где пиксель крупнее края, — сглаживание на пиксель. Условия и цвета слоёв — из ресурсов биомов
// (TerrainSampler.pixel_edge_params). Шум — в координатах генерации: не зависит от переноса нуля сцены.

// Слои: 0 — верхний (снег), 1 — под ним (скалы), 2 — ещё ниже (песок). Диапазоны (от, до, край ресурса): h — высота
// над водой, м; s — крутизна, °; t — температура. Край всегда узкий, а ширина края ресурса — насколько его
// сдвигает крупный шум: граница резкая, но гуляет языками (иначе снеговая линия — прямая одной высоты,
// а порог крутизны рисует линии уровня склона дугами).
uniform bool px0_on = false;
uniform vec3 px0_color = vec3(1.0);
uniform vec3 px0_h = vec3(-100000.0, 100000.0, 0.0);
uniform vec3 px0_s = vec3(-1.0, 91.0, 0.0);
uniform vec3 px0_t = vec3(-10.0, 10.0, 0.0);
uniform bool px1_on = false;
uniform vec3 px1_color = vec3(1.0);
uniform vec3 px1_h = vec3(-100000.0, 100000.0, 0.0);
uniform vec3 px1_s = vec3(-1.0, 91.0, 0.0);
uniform vec3 px1_t = vec3(-10.0, 10.0, 0.0);
uniform bool px2_on = false;
uniform vec3 px2_color = vec3(1.0);
uniform vec3 px2_h = vec3(-100000.0, 100000.0, 0.0);
uniform vec3 px2_s = vec3(-1.0, 91.0, 0.0);
uniform vec3 px2_t = vec3(-10.0, 10.0, 0.0);
uniform float px_water = 0.0;
uniform float px_lapse = 0.0005;          // падение температуры на метр над водой
uniform float edge_half_m = 0.15;         // полуширина края, м (весь край ~30 см)
uniform float edge_noise_m = 0.5;         // насколько шум сдвигает край, м
uniform float edge_noise_size_m = 3.0;    // размер пятен шума, м
uniform float edge_big_size_m = 40.0;     // размер пятен крупного шума (сдвиг на ширину края ресурса), м
// Мокрая полоса у воды (шаг 7.1 В): земля ниже wet_m над водой темнее — там, куда доходит набег
// (ocean.gdshader, swash_m). Край — с тем же шумом, что у слоёв.
uniform float wet_m = 0.2;                // до какой высоты над водой земля мокрая, м
uniform float wet_dark = 0.78;            // множитель цвета мокрой земли

// Хэш узла по целым числам — без потери точности на десятках километров (узел шума в соседних
// клетках должен давать одно и то же значение, иначе край идёт ступеньками).
float pe_hash(vec2 p) {
	uvec2 q = uvec2(ivec2(floor(p)));
	uint h = (q.x * 1597334673u) ^ (q.y * 3812015801u);
	h = (h ^ (h >> 16u)) * 2246822519u;
	h ^= h >> 13u;
	return float(h) * (1.0 / 4294967295.0);
}

float pe_vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(pe_hash(i), pe_hash(i + vec2(1.0, 0.0)), u.x),
			mix(pe_hash(i + vec2(0.0, 1.0)), pe_hash(i + vec2(1.0, 1.0)), u.x), u.y);
}

// Шум края −1…1, две октавы.
float pe_noise(vec2 p, float seed) {
	vec2 q = p / edge_noise_size_m + vec2(seed * 17.3, seed * 41.9);
	return (pe_vnoise(q) * 0.65 + pe_vnoise(q * 2.7 + 5.2) * 0.35) * 2.0 - 1.0;
}

// Узкая ступенька: 0 ниже края, 1 выше; ширина — edge_half_m (g — изменение величины на метр),
// но не уже пикселя (aa). n — сдвиг шумом, м. g — плавное (из узлов), а не по соседним пикселям:
// по пикселям оно постоянно внутри треугольника и скачет на рёбрах — край шёл бы гладко, а потом ступенькой.
float pe_step(float v, float edge, float g, float aa, float n) {
	float half_w = max(g * edge_half_m, aa);
	return smoothstep(edge - half_w, edge + half_w, v + n * g);
}

// r.z — ширина края ресурса: на столько (в единицах величины) край сдвигает крупный шум nb (−1…1).
float pe_window(float v, vec3 r, float g, float aa, float n, float nb) {
	float vs = v + nb * r.z;
	return pe_step(vs, r.x, g, aa, n) * (1.0 - pe_step(vs, r.y, g, aa, n));
}

float pe_layer(vec3 rh, vec3 rs, vec3 rt, vec3 v, vec3 g, vec3 aa, float n, float nb) {
	return pe_window(v.x, rh, g.x, aa.x, n, nb) * pe_window(v.y, rs, g.y, aa.y, n, nb)
			* pe_window(v.z, rt, g.z, aa.z, n, nb);
}

// Крупный шум −1…1, две октавы.
float pe_big(vec2 p, float seed) {
	vec2 q = p / edge_big_size_m + vec2(seed * 23.1, seed * 7.7);
	return (pe_vnoise(q) * 0.65 + pe_vnoise(q * 2.3 + 3.9) * 0.35) * 2.0 - 1.0;
}

// Доля шума с пятнами size, м, при пикселе m_px, м: пятна мельче пары пикселей рябят зерном — гасим.
float pe_noise_k(float size, float m_px) {
	return 1.0 - smoothstep(size * 0.25, size * 0.6, m_px);
}

// Плавное изменение высоты на метр — из крутизны в узлах (не скачет на рёбрах треугольников).
float pe_grad_h(float slope) {
	return tan(radians(clamp(slope, 0.5, 80.0)));
}

// Окно по одной величине, если шум сдвигает её не больше чем на s: 0 или 1 — ответ известен без шума, 0.5 — нет.
float pe_sure(float v, vec3 r, float g, float aa, float s) {
	float half_w = max(g * edge_half_m, aa);
	if (v + s <= r.x - half_w || v - s >= r.y + half_w) return 0.0;
	return v - s >= r.x + half_w && v + s <= r.y - half_w ? 1.0 : 0.5;
}

// Слой с шумом края (этап 12, шаг 5.3): kn, kb — размах мелкого и крупного шума. Шум считается, только если он
// может изменить ответ, то есть у самой границы слоя; на остальной земле слой — ровно 0 или 1.
float pe_layer_at(vec3 rh, vec3 rs, vec3 rt, vec3 v, vec3 g, vec3 aa, float kn, float kb, vec2 xz, float seed) {
	vec3 s = (g * kn + vec3(rh.z, rs.z, rt.z) * kb) * 1.001;
	float sure = min(min(pe_sure(v.x, rh, g.x, aa.x, s.x), pe_sure(v.y, rs, g.y, aa.y, s.y)), pe_sure(v.z, rt, g.z, aa.z, s.z));
	if (sure != 0.5) return sure;
	return pe_layer(rh, rs, rt, v, g, aa, kn > 0.0 ? pe_noise(xz, seed) * kn : 0.0, kb > 0.0 ? pe_big(xz, seed) * kb : 0.0);
}

const float PE_SLOPE_PER_M = 4.0;   // условное изменение крутизны на метр (°) — для шума и ширины края по крутизне

// Слои с границей в пикселе. gen — координаты генерации точки (x, высота земли, z), м (для шума и высоты);
// near — та же точка в малых числах (мировые или локальные координаты: из них — метров в пикселе, у gen
// до 64 км точности на это не хватает); slope — крутизна, °; temp_base — температура без высоты. Ответ: rgb — сумма цветов слоёв (sRGB) по их долям, a — сколько
// осталось нижним слоям (цвет из вершин × a). noise_k — доля шума края: 0 — ровный край, шум не считается
// (дно под глубоким морем в far_ring.gdshader).
vec4 pixel_edge_layers_k(vec3 gen, vec3 near, float slope, float temp_base, float noise_k) {
	if (!px0_on && !px1_on && !px2_on) return vec4(0.0, 0.0, 0.0, 1.0);
	float above = gen.y - px_water;
	float temp = temp_base - max(above, 0.0) * px_lapse;
	vec3 v = vec3(above, slope, temp);
	vec3 dx = dFdx(v);
	vec3 dy = dFdy(v);
	float gh = pe_grad_h(slope);
	vec3 g = vec3(gh, PE_SLOPE_PER_M, gh * px_lapse + 1e-6);   // изменение на метр (плавное)
	vec3 aa = (abs(dx) + abs(dy)) * 0.75;         // пиксель
	float m_px = length(fwidth(near));            // метров в пикселе
	float kn = pe_noise_k(edge_noise_size_m, m_px) * edge_noise_m * noise_k;
	float kb = pe_noise_k(edge_big_size_m, m_px) * noise_k;
	vec3 top = vec3(0.0);
	float rest = 1.0;
	if (px0_on) {
		float w = pe_layer_at(px0_h, px0_s, px0_t, v, g, aa, kn, kb, gen.xz, 0.0);
		top += px0_color * w;
		rest -= w;
	}
	if (px1_on) {
		float w = rest * pe_layer_at(px1_h, px1_s, px1_t, v, g, aa, kn, kb, gen.xz, 1.0);
		top += px1_color * w;
		rest -= w;
	}
	if (px2_on) {
		float w = rest * pe_layer_at(px2_h, px2_s, px2_t, v, g, aa, kn, kb, gen.xz, 2.0);
		top += px2_color * w;
		rest -= w;
	}
	return vec4(top, rest);
}

vec4 pixel_edge_layers(vec3 gen, vec3 near, float slope, float temp_base) {
	return pixel_edge_layers_k(gen, near, slope, temp_base, 1.0);
}

// Скала у водопадов (7.3Е, шаг 6): темнее и холоднее обычного камня гор, с плоскими гранями по треугольникам рельефа.
uniform vec3 rock_color = vec3(0.30, 0.32, 0.36);
uniform float rock_edge_noise = 0.45;     // насколько шум рвёт край (в метрах от края)

// Доля скалы 0…1 по rock из вершин (0,5 — край, river_cascade.gd rock).
float pe_rock(float rock, vec3 gen, vec3 near) {
	float k = pe_noise_k(edge_noise_size_m, length(fwidth(near))) * rock_edge_noise;
	float aa = max(fwidth(rock), 0.02);
	if (rock <= 0.0 || rock + k <= 0.5 - aa) return 0.0;   // шум до края не дотянется
	float n = k > 0.0 ? pe_noise(gen.xz, 4.0) * k : 0.0;
	return smoothstep(0.5 - aa, 0.5 + aa, rock + n);
}

// Производные экрана — вне условий: внутри ветки у края они неверны (тёмный пунктир).
// Нормаль грани: плоская на треугольник, в пространстве камеры (vertex — VERTEX в fragment()).
vec3 pe_facet(vec3 vertex) {
	vec3 n = normalize(cross(dFdx(vertex), dFdy(vertex)));
	return dot(n, vertex) > 0.0 ? -n : n;
}

// Мокрая земля у воды: множитель цвета (1 — сухо). gen, near, slope — как у pixel_edge_layers.
float pe_wet(vec3 gen, vec3 near, float slope) {
	if (wet_m <= 0.0) return 1.0;
	float above = gen.y - px_water;
	float g = pe_grad_h(slope);
	float aa = abs(dFdx(above)) + abs(dFdy(above));
	float kn = pe_noise_k(edge_noise_size_m, length(fwidth(near))) * edge_noise_m;
	float reach = max(g * edge_half_m, aa) + kn * g * 1.001;
	if (above >= wet_m + reach) return 1.0;                // выше полосы, куда шум сдвигает край
	if (above <= wet_m - reach) return wet_dark;
	float k = 1.0 - pe_step(above, wet_m, g, aa, kn > 0.0 ? pe_noise(gen.xz, 3.0) * kn : 0.0);
	return mix(1.0, wet_dark, k);
}
