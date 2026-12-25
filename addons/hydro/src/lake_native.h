// Озёра на C++: разлив одного озера плитками (перенос scripts/world/lake_spread.gd), расстояние до воды (lake_near.gd) и мелкий
// шум берегов. Порядок действий и сравнения — как в скриптах, ответ совпадает бит в бит; правила менять в обоих местах.
// Зачем здесь: на весь мир это ~15 с работы процессора в скрипте.
#pragma once

#include <godot_cpp/classes/fast_noise_lite.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>

#include <array>
#include <cstdint>
#include <unordered_map>
#include <vector>

namespace godot {

// Общее для всех озёр: номера, уровни, чьи квадраты, высоты плиток. Во время разлива только читается (кроме памяти врезов).
class LakeFieldNative : public RefCounted {
	GDCLASS(LakeFieldNative, RefCounted)

protected:
	static void _bind_methods();

public:
	int n = 0;
	PackedInt32Array id, own;
	PackedFloat32Array level;
	PackedByteArray full;
	Callable cut_at; // (x, y, высота без мелкого шума) -> Vector2, RiverCarve.cut_at; пустая — рек нет
	std::vector<int32_t> slot;
	std::vector<float> ground, micro;
	std::vector<uint8_t> near;
	std::vector<float> cuts; // врез в плитке, NAN — ещё не считали

	void setup(int p_n, const PackedInt32Array &p_own, const PackedByteArray &p_full, const Callable &p_cut_at);
	void set_lakes(const PackedInt32Array &p_id, const PackedFloat32Array &p_level);
	void forget_cuts();
	void add(const PackedInt32Array &p_quads, const PackedFloat32Array &p_ground, const PackedFloat32Array &p_micro, const PackedByteArray &p_near);

	static PackedFloat32Array noise_grid(const Ref<FastNoiseLite> &p_noise, const PackedInt32Array &p_quads, int p_n);
	static PackedFloat32Array sum(const PackedFloat32Array &p_a, const PackedFloat32Array &p_b);
	static Array near_quads(int p_n, const Dictionary &p_wet, const Dictionary &p_full, const PackedByteArray &p_flag, const PackedInt32Array &p_todo);
};

class LakeSpreadNative : public RefCounted {
	GDCLASS(LakeSpreadNative, RefCounted)

	typedef std::array<uint32_t, 8> Mask;

	Ref<LakeFieldNative> f;
	int li = -1;
	double lv = 0.0;
	PackedInt32Array box, quads;
	bool mask_later = false;
	bool leak = false;
	Dictionary wait, mask, wet_mask;

	int n = 0, x0 = 0, y0 = 0, w = 0;
	std::vector<uint8_t> st;
	std::vector<int32_t> water, edge;
	size_t next = 0;
	std::vector<Vector2i> exits;
	std::unordered_map<int64_t, bool> exits_has;
	std::unordered_map<int, Mask> masks;
	const int32_t *id = nullptr, *own = nullptr;
	const float *level = nullptr;
	const uint8_t *full = nullptr;

	void bind();
	void seeds();
	int bay(std::vector<Vector2i> &tiles);
	void shore(int ux, int uy);
	double cut(int64_t k, int tx, int ty, double g);
	bool wet(int q, int tx, int ty, bool channel);
	bool has(int q) const { return id[q] == li || id[q + 1] == li || id[q + n] == li || id[q + n + 1] == li; }
	double lowest(int q) const;
	bool in_lower(int q, int tx, int ty) const;
	int64_t tile(int q, int tx, int ty) const { return (int64_t)f->slot[q] * 256 + ((ty - 8) & 15) * 16 + ((tx - 8) & 15); }
	static Dictionary to_dict(const std::unordered_map<int, Mask> &m);

protected:
	static void _bind_methods();

public:
	void setup(const Ref<LakeFieldNative> &p_field, int p_li, double p_lv, const PackedInt32Array &p_box, const PackedInt32Array &p_quads);
	void run();
	void make_mask();
	bool is_dry() const { return water.empty(); }
	int get_li() const { return li; }
	bool get_leak() const { return leak; }
	Dictionary get_wait() const { return wait; }
	void set_wait(const Dictionary &v) { wait = v; }
	Dictionary get_mask() const { return mask; }
	Dictionary get_wet_mask() const { return wet_mask; }
	bool get_mask_later() const { return mask_later; }
	void set_mask_later(bool v) { mask_later = v; }
};

} // namespace godot
