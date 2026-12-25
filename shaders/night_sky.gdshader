shader_type spatial;
// Ночной слой неба: звёзды, галактика, луна. Рисуется одним прямоугольником на весь экран на самой
// дальней глубине — всё, что ближе, его закрывает; днём узел скрыт и ничего не стоит.
// Значения выставляет time_of_day_manager.gd.
render_mode unshaded, blend_premul_alpha, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

uniform float night : hint_range(0.0, 1.0) = 1.0;        // проступание звёзд
uniform mat3 star_basis = mat3(1.0);                      // поворот звёздного неба: мир → звёзды
uniform vec3 moon_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 moon_color : source_color = vec3(0.93, 0.95, 1.0);
uniform vec3 moon_spot_color : source_color = vec3(0.70, 0.76, 0.90);
uniform float moon_radius_deg = 2.1;

#include "res://shaders/sky_veil.gdshaderinc"

group_uniforms stars;
uniform float star_brightness = 1.0;
uniform float twinkle : hint_range(0.0, 1.0) = 0.55;
group_uniforms galaxy;
uniform float galaxy_brightness = 1.0;
uniform vec3 galaxy_core = vec3(-0.76, 0.56, -0.33);      // куда смотрит ядро в полночь
uniform float galaxy_lean = 0.8;                          // наклон полосы: 0 — отвесно
uniform vec3 core_color : source_color = vec3(1.0, 0.74, 0.50);
uniform vec3 arm_color : source_color = vec3(0.45, 0.62, 1.0);
uniform vec3 cloud_pink : source_color = vec3(0.95, 0.36, 0.72);
uniform vec3 cloud_teal : source_color = vec3(0.22, 0.75, 0.88);

varying vec3 ray;

void vertex() {
	POSITION = vec4(VERTEX.xy, 0.0, 1.0);  // глубина 0 — самая даль
	ray = mat3(INV_VIEW_MATRIX) * vec3(VERTEX.x / PROJECTION_MATRIX[0][0], VERTEX.y / PROJECTION_MATRIX[1][1], -1.0);
}

float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

vec4 hash43(vec3 p) {
	vec4 q = fract(p.xyzx * vec4(0.1031, 0.1030, 0.0973, 0.1099));
	q += dot(q, q.wzxy + 33.33);
	return fract((q.xxyz + q.yzzw) * q.zywx);
}

float noise3(vec3 p) {
	vec3 i = floor(p);
	vec3 f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	i += 100.0;
	return mix(
		mix(mix(hash13(i), hash13(i + vec3(1, 0, 0)), f.x), mix(hash13(i + vec3(0, 1, 0)), hash13(i + vec3(1, 1, 0)), f.x), f.y),
		mix(mix(hash13(i + vec3(0, 0, 1)), hash13(i + vec3(1, 0, 1)), f.x), mix(hash13(i + vec3(0, 1, 1)), hash13(i + vec3(1, 1, 1)), f.x), f.y),
		f.z);
}

float fbm(vec3 p, int octaves) {
	float s = 0.0;
	float a = 0.5;
	for (int i = 0; i < octaves; i++) {
		s += a * noise3(p);
		p = p * 2.03 + vec3(17.1, 9.2, 5.7);
		a *= 0.5;
	}
	return s;
}

// Слой звёзд: грань куба делится на клетки, в клетке не больше одной звезды.
// chance — доля клеток со звездой, size — радиус (рад), px — размер точки экрана (рад).
vec3 star_layer(vec3 d, float cells, float chance, float size, float px, float seed, float flicker) {
	vec3 a = abs(d);
	float face;
	vec2 uv;
	if (a.x >= a.y && a.x >= a.z) { face = d.x > 0.0 ? 0.0 : 1.0; uv = d.yz / a.x; }
	else if (a.y >= a.z) { face = d.y > 0.0 ? 2.0 : 3.0; uv = d.xz / a.y; }
	else { face = d.z > 0.0 ? 4.0 : 5.0; uv = d.xy / a.z; }
	vec2 g = (atan(uv) * 4.0 / PI * 0.5 + 0.5) * cells;
	vec2 cell = min(floor(g), vec2(cells - 1.0));
	vec4 h = hash43(vec3(cell, face * 7.0 + seed));
	if (h.x > chance) { return vec3(0.0); }
	vec4 k = hash43(vec3(cell.yx + 13.0, face * 5.0 + seed + 3.0));
	vec2 s = tan(((cell + 0.2 + 0.6 * h.yz) / cells * 2.0 - 1.0) * PI * 0.25);
	vec3 sd;
	if (face < 1.5) { sd = vec3(face < 0.5 ? 1.0 : -1.0, s); }
	else if (face < 3.5) { sd = vec3(s.x, face < 2.5 ? 1.0 : -1.0, s.y); }
	else { sd = vec3(s, face < 4.5 ? 1.0 : -1.0); }
	float dist = length(d - normalize(sd));
	float lum = 0.18 + 0.82 * pow(h.w, 4.0);           // ярких мало, слабых много
	float r = size * (0.6 + 0.8 * lum);
	float draw_r = max(r, px * 0.75);                   // мельче точки экрана — тусклее, а не рябью
	float point = exp(-dist * dist / (draw_r * draw_r)) * min(1.0, r * r / (draw_r * draw_r) + 0.25);
	float blink = 1.0 - flicker * k.y * (0.5 + 0.5 * sin(TIME * (1.5 + 4.0 * k.z) + k.w * TAU));
	vec3 tint = k.x < 0.5 ? mix(vec3(0.55, 0.72, 1.0), vec3(1.0), k.x * 2.0) : mix(vec3(1.0), vec3(1.0, 0.68, 0.42), pow(k.x * 2.0 - 1.0, 2.0));
	return tint * lum * point * blink;
}

void fragment() {
	vec3 d = normalize(ray);
	float px = length(fwidth(d)) * 0.7;
	float clear = pow(1.0 - sky_veil(d).x, 2.0);        // сквозь пелену туч звёзды гаснут раньше неба
	float haze = smoothstep(-0.01, 0.30, d.y);          // у горизонта звёзды тонут в дымке
	float moon_ang = acos(clamp(dot(d, moon_dir), -1.0, 1.0));
	float mr = radians(moon_radius_deg);
	vec3 col = vec3(0.0);

	if (night * haze * clear > 0.002) {
		vec3 sd = star_basis * d;
		// координаты галактики: вдоль полосы и поперёк
		vec3 core = normalize(galaxy_core);
		vec3 rise = normalize(vec3(0.0, 1.0, 0.0) - core * core.y);
		vec3 along = normalize(rise + cross(core, rise) * galaxy_lean);
		vec3 across = cross(core, along);
		float lat = dot(sd, across);
		float to_core = 0.5 + 0.5 * dot(sd, core);      // 1 — ядро, 0 — напротив
		float width = mix(0.13, 0.27, pow(to_core, 4.0));
		float band = 0.0;
		vec3 glow = vec3(0.0);
		if (abs(lat) < width * 2.5) {
			float warp = fbm(sd * 3.0, 3) - 0.44;
			float l = lat + warp * 0.22;
			band = exp(-l * l / (width * width));
			if (band > 0.004) {  // дальше полосы не видно — шум не считаем
				float detail = fbm(sd * 7.0 + warp * 2.0, 4);
				float lumps = smoothstep(0.22, 0.75, detail);
				float bulge = exp(-pow(length(vec2(l * 1.5, acos(clamp(dot(sd, core), -1.0, 1.0)))) / 0.36, 2.0));
				// тёмные прожилки: вдоль середины полосы, рваные
				float vein = fbm(sd * vec3(5.0, 5.0, 5.0) + vec3(40.0) + warp * 3.0, 4);
				float ridge = 1.0 - smoothstep(0.0, 0.085, abs(vein - 0.47));
				float dark = ridge * exp(-pow(l / (width * 0.75), 2.0));
				float hue = noise3(sd * 4.5 + 80.0);
				float hue2 = noise3(sd * 3.7 + 130.0);
				glow = arm_color * band * (0.10 + 0.34 * lumps);
				glow += core_color * bulge * (0.35 + 0.55 * lumps);
				glow += cloud_pink * band * smoothstep(0.55, 0.85, hue) * lumps * 0.42;
				glow += cloud_teal * band * smoothstep(0.58, 0.88, hue2) * lumps * 0.30;
				glow *= 1.0 - 0.82 * dark;
				band *= 1.0 - 0.8 * dark;
			}
		}
		vec3 stars = star_layer(sd, 11.0, 0.55, 0.0024, px, 1.0, twinkle) * 1.7;
		stars += star_layer(sd, 34.0, 0.55, 0.0014, px, 11.0, twinkle * 0.7) * 1.1;
		stars += star_layer(sd, 90.0, 0.30 + 0.5 * band, 0.0010, px, 23.0, 0.0) * 0.8;
		if (band > 0.01) { stars += star_layer(sd, 190.0, 0.8 * band, 0.0008, px, 37.0, 0.0) * 0.7; }
		float moon_wash = smoothstep(mr, mr + 0.45, moon_ang);  // рядом с луной звёзды слабее
		col = (stars * star_brightness + glow * galaxy_brightness * 0.75 * night * night) * night * haze * clear * mix(0.15, 1.0, moon_wash);
	}

	// Луна
	float low = smoothstep(-0.03, 0.02, d.y) * smoothstep(-0.06, 0.0, moon_dir.y) * clear;
	float shine = 0.20 * exp(-max(moon_ang - mr, 0.0) * 16.0) + 0.06 * exp(-moon_ang * 4.0);
	col += vec3(0.55, 0.70, 1.0) * shine * low;
	float disc = (1.0 - smoothstep(mr - px, mr + px, moon_ang)) * low;
	if (disc > 0.0) {
		vec3 mx = normalize(cross(vec3(0.0, 0.0, 1.0), moon_dir));
		vec2 m = vec2(dot(d, mx), dot(d, cross(moon_dir, mx))) / sin(mr);
		float spots = smoothstep(0.50, 0.60, noise3(vec3(m * 1.9 + 7.3, 2.6)) * 0.75 + noise3(vec3(m * 5.0, 9.1)) * 0.25);
		vec3 face_col = mix(moon_color, moon_spot_color, spots) * (1.0 - 0.12 * dot(m, m));
		col = mix(col, face_col, disc);
	}
	ALBEDO = col;
	ALPHA = disc;
}
