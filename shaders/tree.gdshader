shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;

uniform sampler2D albedo_texture : source_color, filter_nearest; 

// --- Настройки ветра ---
uniform float wind_strength = 0.005;
uniform float wind_speed = 1.5;
uniform vec2 wind_direction = vec2(1.0, 0.5);
uniform float stiffness = 1.2; 
uniform float trunk_flexibility : hint_range(0.0, 1.0) = 0.5; // Гибкость ствола (1.0 = как листва, 0.0 = бетон)

// Сдвиг сцены к координатам от старта (ставит ChunkStreamer на каждый узел объектов, обновляет при
// переносе начала координат): волна ветра считается от старта и при переносе не сдвигается.
instance uniform vec2 scene_to_start = vec2(0.0);

// Дальность по каждому объекту (ставит ChunkStreamer на узел объектов чанка):
// от near_fade.x до near_fade.y объект уменьшается до нуля (плавное появление), дальше near_fade.y
// не рисуется. near_fade.x == near_fade.y — резкая подмена дальней копией (средний пояс, tree_far.gdshader
// прячет копию ближе того же расстояния). Расстояние — от основной камеры, и в проходе теней тоже.
global uniform bool lod_override;
global uniform vec3 lod_center;
instance uniform vec2 near_fade = vec2(1.0e9, 1.0e9);

void vertex() {
    vec3 world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
    vec2 world_xz = world_pos.xz + scene_to_start;
    vec3 v_color = COLOR.rgb; 
    
    float height_factor = max(0.0, VERTEX.y);
    float wind_time = TIME * wind_speed;
    
    // Доля кроны по цвету вершины: белый — крона (1), красный — ствол (0). У новых моделей между ними
    // переход (1, w, w) у места, где крона сидит на стволе (build_world_meshes.gd), — крона не отрывается.
    // Без цвета вершин (белый по умолчанию) — вся модель как крона.
    float crown_w = min(v_color.g, v_color.b);
    
    // Базовая волна для всего дерева
    float wave_base = sin(dot(world_xz, wind_direction) + wind_time);
    
    // Мелкая рябь, применяемая только к кроне
    float wave_gusts = sin(dot(world_xz, wind_direction) * 2.5 + wind_time * 3.1) * 0.6;
    float leaf_flutter = wave_gusts * crown_w;
    
    float wind_wave = wave_base + leaf_flutter;
    
    // Изгиб на основе высоты от пивота
    float sway = pow(height_factor, stiffness) * wind_strength;
    
    // Ослабление амплитуды раскачивания для ствола
    sway *= mix(trunk_flexibility, 1.0, crown_w);
    
    vec2 wind_dir_norm = normalize(wind_direction);
    VERTEX.x += wind_dir_norm.x * wind_wave * sway;
    VERTEX.z += wind_dir_norm.y * wind_wave * sway;

    vec3 eye = lod_override ? lod_center : MAIN_CAM_INV_VIEW_MATRIX[3].xyz;
    float d = distance(MODEL_MATRIX[3].xyz, eye);
    if (d >= near_fade.y) {
        VERTEX = vec3(0.0);  // свёрнут в точку — пикселей нет
    } else if (near_fade.y > near_fade.x) {
        VERTEX *= 1.0 - smoothstep(near_fade.x, near_fade.y, d);
    }
}

void fragment() {
    vec4 tex_color = texture(albedo_texture, UV);
    ALBEDO = tex_color.rgb;
    
    // Коррекция нормалей для обратных сторон полигонов (при cull_disabled)
    if (!FRONT_FACING) {
        NORMAL = -NORMAL;
    }
}