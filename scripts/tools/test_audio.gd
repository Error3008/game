extends SceneTree
## Задача 2.6: SoundBank (синтез-заглушки) и CombatAudio (события боя -> звуки).


func _init() -> void:
	_run_tests()


func _run_tests() -> void:
	print("--- STARTING AUDIO TESTS ---")
	var scene: Node = (load("res://scenes/test_player.tscn") as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	var player: Player = scene.get_node("Player") as Player
	var dummy: Enemy = scene.get_node("ObstacleRooms/Room2_LeftWall/Dummy_LeftWall") as Enemy
	var audio: CombatAudio = player.get_node("CombatAudio") as CombatAudio
	assert(audio != null, "player creates audio")
	assert(not audio.enabled, "disabled in headless")

	print("\n[TEST 1] every sound is synthesized: non-empty, bounded, not silent")
	for id: StringName in SoundBank.IDS:
		var s: AudioStreamWAV = SoundBank.get_stream(id)
		assert(s != null and s.data.size() > 200, "%s has data" % id)
		var peak: int = 0
		for i in range(0, s.data.size(), 2):
			peak = maxi(peak, absi(s.data.decode_s16(i)))
		assert(peak > 8000 and peak <= 32767, "%s peak %d" % [id, peak])
		assert(SoundBank.get_stream(id) == s, "%s cached" % id)
	print(">> TEST 1 PASSED")

	print("\n[TEST 2] event -> sound mapping")
	player.restore_full()
	assert(CombatAudio.sound_for_hit({"final_damage": 10.0}, player) == SoundBank.HIT, "hit")
	assert(CombatAudio.sound_for_hit({"was_blocked": true, "final_damage": 1.0}, player) == SoundBank.BLOCK, "block")
	assert(CombatAudio.sound_for_hit({"was_parried": true}, player) == SoundBank.PARRY, "parry")
	assert(CombatAudio.sound_for_hit({"was_guard_broken": true, "was_blocked": true}, player) == SoundBank.GUARD_BREAK, "guard break")
	assert(CombatAudio.sound_for_hit({"dodged": true}, player) == &"", "dodge silent")
	assert(CombatAudio.sound_for_hit({"final_damage": 0.0}, player) == &"", "no damage silent")
	assert(CombatAudio.sound_for_action(&"dash") == SoundBank.DASH, "dash")
	assert(CombatAudio.sound_for_action(&"kick") == SoundBank.KICK, "kick")
	assert(CombatAudio.sound_for_action(&"block") == &"", "block start silent")
	print(">> TEST 2 PASSED")

	print("\n[TEST 3] play: pool, override, signals")
	audio.enabled = true
	var p: AudioStreamPlayer3D = audio.play(SoundBank.HIT, Vector3(1, 2, 3))
	assert(p != null and p.stream == SoundBank.get_stream(SoundBank.HIT), "default stream")
	var custom := AudioStreamWAV.new()
	audio.overrides[SoundBank.HIT] = custom
	assert(audio.stream_for(SoundBank.HIT) == custom, "override wins")
	audio.overrides.clear()
	var seen: Dictionary = {}
	for i in audio.pool_size + 2:
		seen[audio.play(SoundBank.BLOCK, Vector3.ZERO)] = true
	assert(seen.size() == audio.pool_size, "round-robin pool")
	var before: int = audio._next
	dummy.restore_full()
	dummy.take_hit(DamageInfo.make(10.0, Vector3.ZERO, player))
	assert(audio._next != before, "hit signal plays a sound")
	before = audio._next
	player.attack_phase_changed.emit(&"active")
	assert(audio._next != before, "swing plays on active phase")
	audio.enabled = false
	print(">> TEST 3 PASSED")

	print("\nALL AUDIO TESTS PASSED 100%!")
	quit()
