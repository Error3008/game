shader_type spatial;
// Дальний рельеф (этап 3.2): цвет вершин как у ближних чанков (sRGB → линейный),
// дырка вокруг игрока — там ближние чанки с полной сеткой; чуть ниже настоящей земли,
// чтобы в полосе перекрытия ближний рельеф всегда был сверху.

uniform vec3 hole_center = vec3(0.0);   // позиция игрока, мировые координаты
uniform float hole_radius = 0.0;        // м; 0 — без дырки
uniform float sink_m = 0.0;             // насколько опустить плитку, м

varying vec3 world_pos;

void vertex() {
	VERTEX.y -= sink_m;
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	if (hole_radius > 0.0 && distance(world_pos.xz, hole_center.xz) < hole_radius) {
		discard;
	}
	vec3 c = COLOR.rgb;
	ALBEDO = mix(pow((c + vec3(0.055)) * (1.0 / 1.055), vec3(2.4)), c * (1.0 / 12.92), lessThan(c, vec3(0.04045)));
}
