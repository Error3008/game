shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;

#include "res://shaders/weather_wind.gdshaderinc"

uniform sampler2D albedo_texture : source_color, filter_nearest; 

// --- Настройки ветра ---
// Прибавка в самую сильную бурю: размах качания и наклон по ветру, доли обычного размаха.
uniform float storm_sway = 0.7;
uniform float storm_lean = 0.8;
uniform float wind_strength = 0.005;
uniform float wind_speed = 1.5;
uniform vec2 wind_direction = vec2(1.0, 0.5);
uniform float stiffness = 1.2; 
// Висячие пряди ивы (отметка в UV2 и альфе цвета, build_world_meshes.gd): частота относительно ветра,
// запаздывание волны на метр длины (рад), во сколько раз усилить размах, записанный в модели.
uniform float strand_speed = 1.3;
uniform float strand_lag = 0.45;
uniform float strand_swing = 1.0;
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
    
    // Прядь: UV2 = (насколько ниже корня, м; размах, м), у остального UV2 = 0. Вместе с кроной она ходит
    // так же, как её корень (высота корня, а не своя), а своё качание добавляется ниже.
    float drop = UV2.x;
    float height_factor = max(0.0, VERTEX.y + drop);
    float wind_time = (TIME + weather_wind.z) * wind_speed;
    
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
    float gale = weather_wind.w;
    // Наклон — в сторону ветра мира: направление переводим в оси модели (у каждого дерева свой поворот).
    vec2 lean = (vec4(weather_wind.x, 0.0, weather_wind.y, 0.0) * MODEL_MATRIX).xz / length(MODEL_MATRIX[0].xyz);
    VERTEX.xz += (wind_dir_norm * wind_wave * (1.0 + storm_sway * gale) + lean * storm_lean) * sway;

    if (drop > 0.0) {
        // Маятник: волна идёт от корня к концу с запаздыванием, у каждой пряди свой сдвиг по времени.
        float t = dot(MODEL_MATRIX[3].xz + scene_to_start, wind_direction) * 0.5 + wind_time * strand_speed
                + COLOR.a * 6.2832 - drop * strand_lag;
        float along = sin(t) * 0.8 + sin(t * 2.3 + COLOR.a * 17.0) * 0.2;
        float across = 0.35 * sin(t * 0.77 + COLOR.a * 11.0);
        vec2 off = (wind_dir_norm * along + vec2(-wind_dir_norm.y, wind_dir_norm.x) * across) * UV2.y * strand_swing * (1.0 + storm_sway * gale);
        VERTEX.xz += off;
        VERTEX.y += dot(off, off) / (2.0 * drop);  // конец чуть приподнимается: длина пряди та же
    }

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