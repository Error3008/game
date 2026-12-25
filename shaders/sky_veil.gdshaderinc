// Пелена туч по направлению взгляда: x — сколько неба закрыто, y — насколько темно.
// Картинку раз в секунду считает scripts/world/sky_veil.gd, выставляет time_of_day_manager.gd.
uniform sampler2D veil_tex : filter_linear, repeat_enable, hint_default_transparent;  // было xy, стало zw
uniform float veil_blend : hint_range(0.0, 1.0) = 1.0;

vec2 sky_veil(vec3 d) {
	vec2 size = vec2(textureSize(veil_tex, 0));
	float row = sqrt(clamp(d.y, 0.0, 1.0)) * (size.y - 1.0);
	float turn = atan(d.z, d.x + (abs(d.x) + abs(d.z) < 1e-5 ? 1.0 : 0.0)) / TAU;
	vec4 v = textureLod(veil_tex, vec2(turn + 0.5 / size.x, (row + 0.5) / size.y), 0.0);
	return clamp(mix(v.xy, v.zw, veil_blend), 0.0, 1.0);
}
