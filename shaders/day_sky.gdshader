shader_type sky;
// Небо: переход «верх — горизонт», закат со стороны солнца, диск солнца.
// Звёзды, галактика и луна — отдельный слой night_sky.gdshader: там время идёт каждый кадр,
// а здесь TIME использовать нельзя — свет от неба пересчитывался бы каждый кадр.
// Все значения выставляет time_of_day_manager.gd.

uniform vec3 top_color : source_color = vec3(0.17, 0.46, 0.88);
uniform vec3 horizon_color : source_color = vec3(0.66, 0.84, 0.98);
uniform float curve = 0.15;               // ширина светлой полосы у горизонта
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 sun_color : source_color = vec3(1.0, 0.95, 0.86);
uniform vec3 disc_color : source_color = vec3(1.0, 0.97, 0.88);
uniform float dusk = 0.0;                 // 1 — солнце у горизонта, 0 — день или ночь
uniform vec3 dusk_near_color : source_color = vec3(1.0, 0.52, 0.2);   // у солнца
uniform vec3 dusk_far_color : source_color = vec3(0.62, 0.5, 0.78);   // напротив солнца
uniform float sun_radius_deg = 1.5;
uniform float cloud_cover : hint_range(0.0, 1.0) = 0.0;  // задел для погоды: пока только прячет диск и сияние

void sky() {
	vec3 d = EYEDIR;
	float up = max(d.y, 0.0);
	float c = 1.0 - acos(clamp(up, 0.0, 1.0)) / (PI * 0.5);
	float t = clamp(1.0 - pow(1.0 - c, 1.0 / max(curve, 0.001)), 0.0, 1.0);

	// 1 — в сторону солнца, 0 — напротив; прямо над головой сторон нет
	float side = clamp(0.5 + 0.5 * dot(d.xz, normalize(sun_dir.xz + vec2(0.0001))) / max(length(d.xz), 0.15), 0.0, 1.0);  // без clamp степень от −0 даёт чёрный свет
	float low = exp(-up * 3.5);
	vec3 horizon = mix(horizon_color, dusk_far_color, dusk * 0.75 * pow(1.0 - side, 1.5));
	vec3 col = mix(horizon, top_color, t);
	float clear = 1.0 - cloud_cover;
	float near = pow(side, 5.0) * low;
	col = mix(col, dusk_near_color, dusk * 0.6 * near * clear);

	float cos_s = clamp(dot(d, sun_dir), -1.0, 1.0);
	float ang = acos(cos_s);
	// широкое сияние попадает и в свет от неба, диск — нет
	col += sun_color * clear * smoothstep(-0.25, 0.0, sun_dir.y) * mix(0.10, 0.28, dusk) * exp(-ang * mix(7.0, 5.0, dusk));

	if (!AT_CUBEMAP_PASS) {
		float r = radians(sun_radius_deg);
		float haze = smoothstep(-0.03, 0.0, d.y);  // тонет в дымке у края земли
		col += sun_color * clear * haze * 0.45 * exp(-max(ang - r, 0.0) * 28.0);
		float disc = 1.0 - smoothstep(r * 0.94, r * 1.03, ang);
		col = mix(col, disc_color, disc * haze * clear);
		// шум в пол-ступени яркости, чтобы плавный переход не шёл полосами
		float n = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715)))) - 0.5;
		col += n * 2.2 / 255.0 * pow(max(col, vec3(0.0)), vec3(0.55));
	}
	COLOR = col;
}
