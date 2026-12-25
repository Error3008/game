shader_type canvas_item;
// Реки на карте мира: полоски из world_map_image.gd. Толщина считается здесь, поэтому сетка одна на все масштабы.
// UV.x — направление отрезка, рад; UV.y — ширина реки, м; COLOR.r — сторона, COLOR.g — конец, COLOR.b — наименьшая толщина / 8 точек.

uniform float px_per_m = 0.016;
uniform vec4 river_color : source_color = vec4(0.25, 0.50, 0.70, 1.0);
varying float across;   // от оси реки, точек
varying float half_px;

void vertex() {
	vec2 dir = vec2(cos(UV.x), sin(UV.x));
	float side = COLOR.r * 2.0 - 1.0;
	half_px = max(UV.y * px_per_m, COLOR.b * 8.0) * 0.5;
	across = side * (half_px + 1.0);   // точка запаса на мягкий край
	VERTEX += (vec2(-dir.y, dir.x) * across + dir * (COLOR.g * 2.0 - 1.0) * half_px * 0.5) / px_per_m;
}

void fragment() {
	COLOR = vec4(river_color.rgb, river_color.a * clamp(half_px + 0.5 - abs(across), 0.0, 1.0));
}
