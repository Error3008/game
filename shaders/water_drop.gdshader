shader_type spatial;
// Брызги у ног (7.5, scripts/fx/water_fx.gd): гранёная капля летит по баллистике от места шага и гаснет у глади.
// COLOR.xyz — начальная скорость, м/с; INSTANCE_CUSTOM: рождение (с, часы now), жизнь (с), размер (м).
render_mode blend_mix, cull_back, depth_draw_opaque, shadows_disabled;

uniform float now = 0.0;
uniform float gravity = 9.8;
uniform vec3 color : source_color = vec3(0.82, 0.91, 0.94);

void vertex() {
	float t = now - INSTANCE_CUSTOM.x;
	float u = t / max(INSTANCE_CUSTOM.y, 0.01);
	float live = step(0.0, u) * step(u, 1.0);
	VERTEX *= INSTANCE_CUSTOM.z * live * (1.0 - 0.5 * u);
	VERTEX += (COLOR.xyz * t - vec3(0.0, 0.5 * gravity * t * t, 0.0)) * live;
	COLOR = vec4(1.0);
}

void fragment() {
	// Грани читаются, но капля не темнеет с теневой стороны: наполовину нормаль вверх.
	vec3 up = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	NORMAL = normalize(normalize(cross(dFdy(VERTEX), dFdx(VERTEX))) * 0.5 + up);
	ALBEDO = color;
	ROUGHNESS = 0.4;
	SPECULAR = 0.4;
	ALPHA = 0.9;
}
