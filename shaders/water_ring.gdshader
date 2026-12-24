shader_type spatial;
// Круги на воде у ног (7.5, scripts/fx/water_fx.gd): плоский квадрат на глади, на нём расходящийся гранёный обод.
// Обод с чётким краем, к концу тоньшеет, грани тают вразнобой. Рисуется поверх воды (render_priority):
// вода прозрачная и глубину не пишет. Тени не падают, как и на воду. Свет и туман — обычные.
// INSTANCE_CUSTOM: рождение (с, часы now), жизнь (с), радиус в конце (м), сила 0…1. Квадрат — от −1 до 1.
render_mode blend_mix, cull_disabled, depth_draw_never, shadows_disabled;

uniform float now = 0.0;
uniform vec3 color : source_color = vec3(0.66, 0.80, 0.80);
uniform float opacity = 0.5;
uniform float width_m = 0.12;      // толщина обода в начале при силе 1, м
uniform float start_m = 0.10;       // радиус в начале (нога), м
uniform float inner_share = 0.6;    // сила второго обода
uniform float sides = 11.0;         // граней у обода

varying vec3 ring;                  // возраст 0…1, радиус, полутолщина
varying vec2 pos;
varying flat float seed;
varying flat float power;           // сила 0…1

void vertex() {
	float t = (now - INSTANCE_CUSTOM.x) / max(INSTANCE_CUSTOM.y, 0.01);
	float live = step(0.0, t) * step(t, 1.0) * step(0.001, INSTANCE_CUSTOM.w);
	float r = mix(start_m, INSTANCE_CUSTOM.z, 1.0 - (1.0 - t) * (1.0 - t));   // быстро, потом медленнее
	float w = width_m * mix(0.45, 1.0, INSTANCE_CUSTOM.w) * (1.0 - 0.75 * t) * 0.5;
	ring = vec3(t, r, w);
	seed = fract(INSTANCE_CUSTOM.x * 7.31 + INSTANCE_CUSTOM.z * 3.7) * 6.2831853;
	power = INSTANCE_CUSTOM.w;
	VERTEX.xz *= (r + width_m) * 1.15 * live;    // отжившие — в точку
	pos = VERTEX.xz;
}

// Радиус k-й вершины обода в долях: многоугольник слегка сбит.
float corner(float k) {
	return 1.0 + (fract(sin(mod(k, sides) * 12.9898 + seed * 4.1) * 43758.5453) - 0.5) * 0.14;
}

// Доля обода радиуса r (полутолщина hw) в точке pos; грани сходятся в вершинах без разрывов.
float rim(float r, float hw, float px) {
	float step_a = 6.2831853 / sides;
	float k = floor((atan(pos.y, pos.x) + 3.1415927) / step_a);
	float a0 = k * step_a - 3.1415927;
	vec2 p0 = vec2(cos(a0), sin(a0)) * r * corner(k);
	vec2 p1 = vec2(cos(a0 + step_a), sin(a0 + step_a)) * r * corner(k + 1.0);
	vec2 e = normalize(p1 - p0);
	float d = abs(dot(pos - p0, vec2(e.y, -e.x)));
	float h = fract(sin(mod(k, sides) * 78.233 + seed * 2.7) * 24634.6345);
	hw *= 1.0 - smoothstep(0.35, 0.95, ring.x) * h;   // к концу грани тают вразнобой
	// Тоньше пикселя — бледнее, а не пунктиром.
	return clamp((hw - d) / px + 0.5, 0.0, 1.0) * clamp(2.0 * hw / px, 0.0, 1.0);
}

void fragment() {
	float px = max(length(vec2(length(dFdx(pos)), length(dFdy(pos)))), 1e-4);
	// Второй обод внутри, слабее и чуть позже — рябь, а не метка на земле.
	float inner = smoothstep(0.1, 0.3, ring.x) * inner_share;
	float cover = max(rim(ring.y, ring.z, px), rim(ring.y * 0.6, ring.z * 0.7, px) * inner);
	if (cover < 0.01) discard;
	ALBEDO = color;
	NORMAL = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	ROUGHNESS = 0.9;
	SPECULAR = 0.1;
	ALPHA = cover * opacity * power * (1.0 - smoothstep(0.15, 1.0, ring.x));
}
