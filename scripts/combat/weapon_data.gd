class_name WeaponData
extends Resource

@export_group("Weapon Identity")
@export var weapon_name: String = "Greatsword"

@export_group("Damage & Force")
@export var damage: float = 35.0
## Откуда брать урон: своё число damage или доля оружия владельца (решение 2026-12-10, ROADMAP 4.6).
## Приёмы берут урон от меча того, кто бьёт: у врага (20/8) они слабее, чем у игрока (35/14).
enum DamageBase { OWN, OWNER_HEAVY, OWNER_LIGHT }
@export var damage_base: DamageBase = DamageBase.OWN
## Множитель урона тяжёлой/лёгкой владельца (только при damage_base ≠ OWN).
@export var damage_scale: float = 1.0
@export var knockback_force: float = 4.0

@export_group("Timing & Animation")
@export var action_anim_name: StringName = &"heavy_attack"
@export var windup_time: float = 0.54
@export var active_end_time: float = 0.71
@export var total_duration: float = 1.40
@export var lunge_speed: float = 2.2
## Множитель скорости удара (поверх билда); у ударов цепочки растёт от удара к удару.
@export var speed_scale: float = 1.0
## Досягаемость: с какой дистанции (центр-центр на старте замаха, стоя на месте) удар достаёт стоящую цель.
## Учитывает дугу клинка и выпад; только для чтения ИИ («долетит ли»), на сам удар не влияет.
## Значения по замеру 2026-12-08 (шаг 0.1 м): тяжёлая/Напролом 2.4, лёгкая 2.2, выпад 2.8, Серия 2–3 1.7.
@export var reach: float = 2.45

@export_group("AI Reading")
## Когда клинок реально касается цели (только для чтения ИИ: окно парирования, время уклона).
## Доля активной фазы = impact_frac_near + impact_frac_per_m × (дистанция − impact_near_dist),
## в пределах impact_frac_min–impact_frac_max. Дефолт — замер рубящих ударов (тяжёлая/Напролом/лёгкая/Серия).
## Колющий выпад втыкается сразу (вблизи контакт в начале активной фазы) — у него своя кривая, замер 2026-12-08.
@export var impact_frac_near: float = 0.55
@export var impact_frac_per_m: float = 0.18
@export var impact_near_dist: float = 0.8
@export var impact_frac_min: float = 0.45
@export var impact_frac_max: float = 0.9

@export_group("Stamina")
@export var stamina_cost: float = 20.0
## Сколько стамины у защитника отнимает блок этого удара (до скидок билда). 35 = базовая цена блока.
## Скидка брони пропорциональна: цена = stat(defense.block_stamina_cost) × block_stamina_damage / 35.
@export var block_stamina_damage: float = 35.0

@export_group("Attack Flags")
## Тип урона удара (броня режет только физический).
@export var damage_type: DamageInfo.DamageType = DamageInfo.DamageType.PHYSICAL
## Проходит сквозь блок и парирование (красный телеграф: только уходить).
@export var unblockable: bool = false
## Парировать нельзя, только блокировать.
@export var unparryable: bool = false
## Защита от прерывания с начала замаха до конца активной фазы: чужое попадание не вызывает hit-react,
## нокбэк ×0.3. Парирование всё равно сбивает.
@export var hyper_armor: bool = false
## Вклад в шкалу слома цели при чистом попадании (этап 5): тяжёлая 20, Напролом 30, лёгкие 5 (2026-12-14).
@export var break_damage: float = 0.0
## Доля break_damage при попадании в блок (Напролом 0.5). 0 — заблокированный удар шкалу не трогает.
@export var break_block_share: float = 0.0
## Вклад в шкалу слома защитника, когда удар принят в блок (решение 2026-12-14: лёгкие 5, тяжёлые 10).
## Берётся больший из этого числа и break_damage × break_block_share.
@export var block_break_damage: float = 0.0
## Ловушка (Финт, 4.7): чистое попадание по цели в штрафе парирования — оглушение на столько секунд
## вместо вздрагивания. 0 — обычный удар.
@export var penalty_stagger: float = 0.0
## Метка телеграфа для FX и ИИ (этап 2): &"" = обычный удар.
@export var telegraph: StringName = &""
## Длина красной линии на земле (м) от центра актора; 0 = стандартная `TelegraphComponent.line_length`.
## Ставится по фактической дальности удара, чтобы линия не врала.
@export var telegraph_length: float = 0.0
