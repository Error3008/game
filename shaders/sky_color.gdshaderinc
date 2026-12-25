// Цвет неба без диска солнца: переход «верх — горизонт», закат, широкое сияние у солнца.
// Общий для самого неба (day_sky) и облаков (clouds): вдали облако растворяется ровно в этот цвет.
// Все значения выставляет time_of_day_manager.gd.

uniform vec3 top_color : source_color = vec3(0.17, 0.46, 0.88);
uniform vec3 horizon_color : source_color = vec3(0.66, 0.84, 0.98);
uniform float curve = 0.15;               // ширина светлой полосы у горизонта
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 sun_color : source_color = vec3(1.0, 0.95, 0.86);
uniform float dusk = 0.0;                 // 1 — солнце у горизонта, 0 — день или ночь
uniform vec3 dusk_near_color : source_color = vec3(1.0, 0.52, 0.2);   // у солнца
uniform vec3 dusk_far_color : source_color = vec3(0.62, 0.5, 0.78);   // напротив солнца

#include "res://shaders/sky_veil.gdshaderinc"

// d — единичное направление взгляда
vec3 sky_base(vec3 d) {
	float up = max(d.y, 0.0);
	float c = 1.0 - acos(clamp(up, 0.0, 1.0)) / (PI * 0.5);
	float t = clamp(1.0 - pow(1.0 - c, 1.0 / max(curve, 0.001)), 0.0, 1.0);

	// 1 — в сторону солнца, 0 — напротив; прямо над головой сторон нет
	float side = clamp(0.5 + 0.5 * dot(d.xz, normalize(sun_dir.xz + vec2(0.0001))) / max(length(d.xz), 0.15), 0.0, 1.0);  // без clamp степень от −0 даёт чёрный свет
	float low = exp(-up * 3.5);
	vec3 horizon = mix(horizon_color, dusk_far_color, dusk * 0.75 * pow(1.0 - side, 1.5));
	vec3 col = mix(horizon, top_color, t);
	float near = pow(side, 5.0) * low;
	col = mix(col, dusk_near_color, dusk * 0.6 * near);

	// широкое сияние попадает и в свет от неба, диск — нет
	float ang = acos(clamp(dot(d, sun_dir), -1.0, 1.0));
	col += sun_color * smoothstep(-0.25, 0.0, sun_dir.y) * mix(0.10, 0.28, dusk) * exp(-ang * mix(7.0, 5.0, dusk));
	return col;
}

// Небо col, закрытое пеленой туч: серая, цвет — от самого неба, поэтому ночью и на закате она своя.
vec3 sky_covered(vec3 col, vec3 d) {
	vec2 v = sky_veil(d);
	vec3 tone = mix(horizon_color, top_color, 0.4);
	vec3 grey = mix(vec3(dot(tone, vec3(0.2126, 0.7152, 0.0722))), tone, mix(0.62, 0.3, smoothstep(0.0, 0.5, d.y)));   // вдали синее: воздух
	float night = smoothstep(0.05, -0.15, sun_dir.y);   // ночная гроза темна, но не чёрная
	float side = clamp(0.5 + 0.5 * dot(d, sun_dir), 0.0, 1.0);
	grey = mix(grey, dusk_near_color, dusk * 0.35 * pow(side, 4.0) * (1.0 - v.y));   // закат просвечивает
	grey *= mix(1.15, mix(0.36, 0.72, night), smoothstep(0.0, 1.0, v.y)) * mix(1.0, 0.86, sqrt(clamp(d.y, 0.0, 1.0)));
	return mix(col, grey, v.x);
}
