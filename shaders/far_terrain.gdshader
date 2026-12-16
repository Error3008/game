shader_type spatial;
// Дальний рельеф (этап 3.2): цвет вершин как у ближних чанков (sRGB → линейный),
// дырка вокруг игрока — там ближние чанки с полной сеткой; чуть ниже настоящей земли,
// чтобы в полосе перекрытия ближний рельеф всегда был сверху.
// Полог леса (этап 5.5): вершина уже поднята на высоту крон (UV.x); цвет крон и доля — COLOR,
// цвет земли — UV2 (r, g) и UV.y (b).
// Вблизи (до canopy_fade_start) полог убирается: вершина опускается, цвет — земля.
// Рисунок леса (5.5 шаг 4А), по координатам генерации, три масштаба; каждый слой, мельче пикселя,
// плавно заменяется своим средним (без ряби):
//   tone_m  — пятна пород: темнее и холоднее ↔ светлее и желтее, средний цвет тот же;
//   grove_m — рощи и поляны: доля полога = доля рощ; у рощ свой рельеф (свет и тень от солнца),
//             на поляне у края леса тень;
//   crown_cell_m — отдельные кроны-купола (своя нормаль), между ними тень.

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

void vertex() {
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float fade = 1.0;
	if (canopy_fade_end > 0.0) {
		fade = smoothstep(canopy_fade_start, canopy_fade_end, distance(wp.xz, hole_center.xz));
	}
	VERTEX.y -= sink_m + UV.x * (1.0 - fade);
	ground = vec3(UV2, UV.y);
	canopy = vec4(COLOR.rgb, COLOR.a * fade);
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
