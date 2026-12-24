extends SceneTree
## Задача 2.6: SoundBank (синтез-заглушки) и CombatAudio (события боя -> звуки).


func _init() -> void:
	_run_tests()


func _run_tests() -> void:
	print("--- STARTING AUDIO TESTS ---")
	var scene: Node = (load("res://scenes/tests/combat_fixture.tscn") as PackedScene).instantiate()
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
	print(">> TEST 3 PASSED")

	print("\n[TEST 4] swing sound is timed to the end of windup, only if the attack continues")
	var light_delay: float = audio.swing_delay(player, SoundBank.SWING_LIGHT)
	var windup: float = player.attack_component.weapon_data.windup_time
	var len_s: float = SoundBank.get_stream(SoundBank.SWING_LIGHT).get_length()
	assert(absf(light_delay - maxf(windup - len_s * audio.swing_peak, 0.0)) < 0.001, "delay = windup - lead: %f" % light_delay)
	assert(light_delay < windup, "starts before the windup ends")
	player.attack_component.phase = MeleeAttackComponent.PHASE_WINDUP
	before = audio._next
	player.action_started.emit(&"attack_heavy", null)
	await create_timer(1.2).timeout
	assert(audio._next != before, "heavy swing played after delay")
	player.attack_component.phase = MeleeAttackComponent.PHASE_IDLE
	before = audio._next
	player.action_started.emit(&"attack_light", null)
	await create_timer(1.0).timeout
	assert(audio._next == before, "cancelled attack: no swing sound")
	print(">> TEST 4 PASSED")

	print("\n[TEST 5] water step: quieter when shallow, duller when deep, louder on run, own pool, override")
	var shallow: Dictionary = audio.water_step_layers(0.1, 1.6)
	var knee: Dictionary = audio.water_step_layers(0.5, 1.6)
	var deep: Dictionary = audio.water_step_layers(1.15, 1.0)
	assert(shallow.size() == 1 and shallow.has(SoundBank.WATER_STEP), "shallow: splash only")
	assert(knee.size() == 2 and float(knee[SoundBank.WATER_STEP]) > float(shallow[SoundBank.WATER_STEP]), "knee: both layers, louder")
	assert(deep.size() == 1 and deep.has(SoundBank.WATER_STEP_DEEP), "deep: dull only")
	assert(float(audio.water_step_layers(0.1, 4.0)[SoundBank.WATER_STEP]) > float(shallow[SoundBank.WATER_STEP]), "run is louder")
	assert(SoundBank.get_stream(SoundBank.WATER_STEP, 1).data != SoundBank.get_stream(SoundBank.WATER_STEP).data, "variants differ")
	before = audio._next
	for actor: CombatCharacter3D in [player, dummy]:
		var step_before: int = audio._next_step
		actor.wading.depth_m = 0.1
		actor.wading.stepped.emit(Vector3(1, 0, 2), 1.6)
		assert(audio._next_step == (step_before + 1) % audio.step_pool_size, "step plays for %s" % actor.name)
		assert(audio._step_players[step_before].global_position.is_equal_approx(Vector3(1, 0, 2)), "at the leg")
	assert(audio._next == before, "steps do not take combat players")
	audio.overrides[SoundBank.WATER_STEP] = custom
	var slot: int = audio._next_step
	player.wading.stepped.emit(Vector3.ZERO, 1.6)
	assert(audio._step_players[slot].stream == custom, "step override wins")
	audio.overrides.clear()
	audio.enabled = false
	print(">> TEST 5 PASSED")

	print("\nALL AUDIO TESTS PASSED 100%!")
	quit()
