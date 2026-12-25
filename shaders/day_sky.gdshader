shader_type sky;
// Небо: переход «верх — горизонт», закат со стороны солнца (sky_color.gdshaderinc), диск солнца.
// Звёзды, галактика и луна — отдельный слой night_sky.gdshader: там время идёт каждый кадр,
// а здесь TIME использовать нельзя — свет от неба пересчитывался бы каждый кадр.
// Все значения выставляет time_of_day_manager.gd.

#include "res://shaders/sky_color.gdshaderinc"

uniform vec3 disc_color : source_color = vec3(1.0, 0.97, 0.88);
uniform float sun_radius_deg = 1.5;

void sky() {
	vec3 d = EYEDIR;
	vec3 col = sky_base(d);
	if (!AT_CUBEMAP_PASS) {
		float ang = acos(clamp(dot(d, sun_dir), -1.0, 1.0));
		float r = radians(sun_radius_deg);
		float haze = smoothstep(-0.03, 0.0, d.y);  // тонет в дымке у края земли
		col += sun_color * haze * 0.45 * exp(-max(ang - r, 0.0) * 28.0);
		float disc = 1.0 - smoothstep(r * 0.94, r * 1.03, ang);
		col = mix(col, disc_color, disc * haze);
		col = sky_covered(col, d);
		// шум в пол-ступени яркости, чтобы плавный переход не шёл полосами
		float n = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715)))) - 0.5;
		col += n * 2.2 / 255.0 * pow(max(col, vec3(0.0)), vec3(0.55));
	} else {
		col = sky_covered(col, d);
	}
	COLOR = col;
}
