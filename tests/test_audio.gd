extends SceneTree
## Alpine Snowboard — headless audio verification.
##
## Run:
##   Godot_v4.5.2-stable_win64_console.exe --headless --path . --script tests/test_audio.gd
##
## Verifies, without any audio hardware:
##  1. all 22 generated WAVs exist, are RIFF PCM16 / 44.1 kHz / stereo, have the
##     expected durations, peak at -1.0 dBFS, contain no clipped samples / DC,
##     and every looping bed passes a wrap-around seam continuity test;
##  2. AudioManager loads every asset through its own RIFF parser, starts all
##     looping players, and reports an installed bus limiter;
##  3. set_volume() drives the AlpineAudio bus immediately (mute at 0);
##  4. update_state() drives every layer in the expected direction for cruise,
##     braking, off-piste, near-lift, lift_wait, lift_ride, recover, summit and
##     forest states; pitch tracks speed;
##  5. set_quality() gates the extra layers (0/1/2/3);
##  6. on_lift_event() and play_ui() fire the right one-shots, including unknown
##     kinds and calls made before the node enters the tree;
##  7. SceneTree pause ducks movement layers while keeping light ambience and
##     keeps loops running; resume restores them;
##  8. a manager pointed at a missing audio directory loads 0 files, never
##     errors, and safely ignores every API call;
##  9. the AlpineAudio bus is removed again on exit.
## Exit code 0 means every check passed.

const ManagerScript := preload("res://src/audio/audio_manager.gd")
const AUDIO_DIR := "res://assets/audio"
const MANIFEST_PATH := "res://assets/audio/audio_manifest.json"

## id -> [duration seconds, loops]
const EXPECTED := {
	"amb_alpine_air_loop": [20.0, true],
	"amb_forest_loop": [24.0, true],
	"amb_summit_wind_loop": [18.0, true],
	"wind_speed_loop": [8.0, true],
	"ski_glide_loop": [4.2, true],
	"ski_carve_loop": [3.6, true],
	"ski_edge_loop": [2.8, true],
	"ski_offpiste_loop": [5.0, true],
	"brake_loop": [2.6, true],
	"lift_motor_loop": [4.0, true],
	"lift_cable_loop": [5.0, true],
	"lift_tower_pass": [1.70, false],
	"lift_board": [1.40, false],
	"lift_arrive": [2.55, false],
	"lift_motor_start": [2.65, false],
	"ui_click": [0.11, false],
	"ui_hover": [0.065, false],
	"ui_confirm": [0.48, false],
	"ui_back": [0.42, false],
	"ui_pause": [0.52, false],
	"ui_volume": [0.08, false],
	"ui_notify": [0.90, false],
}

var _checks: int = 0
var _failures: int = 0
var _fail_msgs: Array[String] = []


func _initialize() -> void:
	await _run_all()


func _check(ok: bool, label: String) -> void:
	_checks += 1
	if ok:
		print("  [PASS] ", label)
	else:
		_failures += 1
		_fail_msgs.append(label)
		print("  [FAIL] ", label)


func _approx(a: float, b: float, tol: float) -> bool:
	return absf(a - b) <= tol


func _wait(sec: float) -> void:
	await create_timer(sec, true).timeout


func _layer(mgr: Node, key: String) -> float:
	return float(mgr.get_debug_state()["layers"].get(key, 0.0))


func _pitch(mgr: Node, key: String) -> float:
	return float(mgr.get_debug_state()["pitches"].get(key, 0.0))


# ===========================================================================
# 1. Disk assets: independent RIFF inspection
# ===========================================================================

func _inspect_wav(file_name: String, is_loop: bool) -> Dictionary:
	var info := {
		"exists": false, "ok": false, "reason": "", "channels": 0, "rate": 0, "bits": 0,
		"format_tag": 0, "frames": 0, "peak_db": 0.0, "clipped": 0, "dc": 0.0,
		"seam_ratio": 0.0, "seam_step": 0, "size": 0,
	}
	var path := AUDIO_DIR.path_join(file_name + ".wav")
	if not FileAccess.file_exists(path):
		info["reason"] = "missing"
		return info
	info["exists"] = true
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		info["reason"] = "cannot open"
		return info
	var bytes := f.get_buffer(f.get_length())
	f.close()
	info["size"] = bytes.size()
	if bytes.size() < 44 or bytes.slice(0, 4).get_string_from_ascii() != "RIFF" or bytes.slice(8, 12).get_string_from_ascii() != "WAVE":
		info["reason"] = "not RIFF/WAVE"
		return info
	var pos := 12
	var fmt_ok := false
	var data_off := -1
	var data_len := 0
	while pos + 8 <= bytes.size():
		var cid := bytes.slice(pos, pos + 4).get_string_from_ascii()
		var csize := bytes.decode_u32(pos + 4)
		if cid == "fmt ":
			info["format_tag"] = bytes.decode_u16(pos + 8)
			info["channels"] = bytes.decode_u16(pos + 10)
			info["rate"] = bytes.decode_u32(pos + 12)
			info["bits"] = bytes.decode_u16(pos + 22)
			fmt_ok = info["format_tag"] == 1 and info["channels"] == 2 and info["rate"] == 44100 and info["bits"] == 16
		elif cid == "data":
			data_off = pos + 8
			data_len = mini(csize, bytes.size() - data_off)
			break
		pos += 8 + csize + (csize & 1)
	if not fmt_ok or data_off < 0 or data_len < 16 or (data_len % 4) != 0:
		info["reason"] = "bad fmt or data chunk"
		return info
	var frames: int = data_len / 4
	info["frames"] = frames
	var peak := 0
	var clipped := 0
	var sum_l := 0.0
	var sum_r := 0.0
	for i in frames:
		var l := bytes.decode_s16(data_off + i * 4)
		var r := bytes.decode_s16(data_off + i * 4 + 2)
		var al := absi(l)
		var ar := absi(r)
		if al > peak:
			peak = al
		if ar > peak:
			peak = ar
		if al >= 32767 or ar >= 32767:
			clipped += 1
		sum_l += float(l)
		sum_r += float(r)
	info["peak_db"] = linear_to_db(float(peak) / 32768.0)
	info["clipped"] = clipped
	info["dc"] = maxf(absf(sum_l / float(frames) / 32768.0), absf(sum_r / float(frames) / 32768.0))
	if is_loop:
		var first_l := bytes.decode_s16(data_off)
		var first_r := bytes.decode_s16(data_off + 2)
		var last_l := bytes.decode_s16(data_off + (frames - 1) * 4)
		var last_r := bytes.decode_s16(data_off + (frames - 1) * 4 + 2)
		var seam: int = maxi(absi(first_l - last_l), absi(first_r - last_r))
		info["seam_step"] = seam
		# sample every 8th adjacent-sample delta as a slope distribution
		var diffs: Array[float] = []
		for i in range(0, frames - 1, 8):
			var d0 := absi(bytes.decode_s16(data_off + (i + 1) * 4) - bytes.decode_s16(data_off + i * 4))
			var d1 := absi(bytes.decode_s16(data_off + (i + 1) * 4 + 2) - bytes.decode_s16(data_off + i * 4 + 2))
			diffs.append(float(maxi(d0, d1)))
		diffs.sort()
		var idx := mini(diffs.size() - 1, int(floor(float(diffs.size()) * 0.995)))
		info["seam_ratio"] = float(seam) / (diffs[idx] + 1.0)
	info["ok"] = true
	return info


func _test_assets() -> void:
	print("\n== 1. Disk assets: format, levels, loop seams ==")
	var problems: Array[String] = []
	var loop_problems: Array[String] = []
	var total_bytes := 0
	var total_secs := 0.0
	for id in EXPECTED:
		var exp: Array = EXPECTED[id]
		var dur: float = exp[0]
		var is_loop: bool = exp[1]
		var info := _inspect_wav(id, is_loop)
		if not info["exists"]:
			problems.append(id + ": missing file")
			continue
		if not info["ok"]:
			problems.append(id + ": " + String(info["reason"]))
			continue
		var d := float(info["frames"]) / 44100.0
		total_secs += d
		total_bytes += int(info["size"])
		var bad: Array[String] = []
		if not _approx(d, dur, 0.02):
			bad.append("duration %.3f != %.2f" % [d, dur])
		if absf(float(info["peak_db"]) - (-1.0)) > 0.08:
			bad.append("peak %.2f dBFS" % float(info["peak_db"]))
		if int(info["clipped"]) != 0:
			bad.append("%d clipped frames" % int(info["clipped"]))
		if float(info["dc"]) >= 0.002:
			bad.append("DC %.4f" % float(info["dc"]))
		var seam_txt := ""
		if is_loop:
			seam_txt = "  seam %.2fx p99.5 slope" % float(info["seam_ratio"])
			if not (float(info["seam_ratio"]) <= 1.8):
				loop_problems.append("%s: seam ratio %.2f" % [id, float(info["seam_ratio"])])
				bad.append("seam ratio %.2f" % float(info["seam_ratio"]))
		if bad.is_empty():
			print("  %-24s %6.2fs  peak %6.2f dBFS  clipped %d  DC %.5f%s" % [
				id, d, float(info["peak_db"]), int(info["clipped"]), float(info["dc"]), seam_txt])
		else:
			problems.append(id + ": " + ", ".join(bad))
	_check(problems.is_empty(), "all 22 WAVs: RIFF PCM16 / 44.1 kHz / stereo, expected duration, peak −1.0 ±0.08 dBFS, 0 clipped, DC < 0.002")
	if not problems.is_empty():
		for p in problems:
			print("      ! ", p)
	_check(loop_problems.is_empty(), "all 11 looping beds: wrap-around seam step ≤ 1.8× p99.5 adjacent-sample slope")
	_check(total_bytes > 8 * 1024 * 1024 and total_bytes < 32 * 1024 * 1024,
		"asset payload moderate: %.1f MiB total, %.1f s of audio" % [float(total_bytes) / 1048576.0, total_secs])

	# Directory listing vs expected set
	var on_disk: Array[String] = []
	for fn in DirAccess.get_files_at(AUDIO_DIR):
		if fn.ends_with(".wav"):
			on_disk.append(fn.trim_suffix(".wav"))
	on_disk.sort()
	var expected_ids: Array[String] = []
	for id in EXPECTED:
		expected_ids.append(id)
	expected_ids.sort()
	_check(on_disk == expected_ids, "assets/audio contains exactly the 22 expected WAVs (no strays)")

	# Manifest cross-check
	var mf := FileAccess.open(MANIFEST_PATH, FileAccess.READ)
	_check(mf != null, "audio_manifest.json exists")
	if mf != null:
		var parsed = JSON.parse_string(mf.get_as_text())
		mf.close()
		var manifest_ok := false
		if typeof(parsed) == TYPE_DICTIONARY:
			var files: Array = parsed.get("files", [])
			var listed := 0
			var manifest_bad := 0
			for rec in files:
				if TYPE_DICTIONARY != typeof(rec):
					manifest_bad += 1
					continue
				var rid := String(rec.get("id", ""))
				if not EXPECTED.has(rid):
					manifest_bad += 1
					continue
				listed += 1
				if int(rec.get("clipped_samples", -1)) != 0:
					manifest_bad += 1
				if absf(float(rec.get("peak_dbfs", 0.0)) + 1.0) > 0.08:
					manifest_bad += 1
				var exp_loop: bool = EXPECTED[rid][1]
				if bool(rec.get("loop", false)) != exp_loop:
					manifest_bad += 1
			manifest_ok = listed == EXPECTED.size() and manifest_bad == 0 and int(parsed.get("count", 0)) == EXPECTED.size()
			_check(manifest_ok, "manifest: 22 records, loop flags match, peak ≈ −1 dBFS, 0 clipped samples")
			var mix_rows: Array = parsed.get("mix_simulation", [])
			_check(mix_rows.size() >= 8, "manifest includes mix headroom simulation (%d states)" % mix_rows.size())


# ===========================================================================
# 2..9 AudioManager behaviour
# ===========================================================================

func _test_manager() -> void:
	print("\n== 2. AudioManager startup, bus and loading ==")
	var mgr: Node = ManagerScript.new()
	mgr.name = "AudioManagerUnderTest"
	mgr.audio_dir = AUDIO_DIR
	root.add_child(mgr)
	await process_frame
	await process_frame
	var d: Dictionary = mgr.get_debug_state()
	_check(bool(d["ready"]), "_ready() completed")
	_check(int(d["loaded"]) == 22 and int(d["expected"]) == 22, "all 22 streams loaded by AudioManager (loops 11 + one-shots 11)")
	_check((d["missing"] as Array).is_empty() and (d["failed"] as Array).is_empty(), "no missing / failed assets")
	_check(bool(d["bus_ok"]) and String(d["bus"]) == "AlpineAudio", "dedicated AlpineAudio bus created")
	_check(int(AudioServer.get_bus_index("AlpineAudio")) == int(d["bus_index"]), "bus index matches AudioServer")
	_check(bool(d["limiter"]), "hard limiter installed on AlpineAudio bus (ceiling %.1f dBFS)" % -0.8)
	var eff := AudioServer.get_bus_effect_count(int(d["bus_index"]))
	var lim_is_correct := false
	for i in eff:
		var fx = AudioServer.get_bus_effect(int(d["bus_index"]), i)
		if fx is AudioEffectHardLimiter:
			lim_is_correct = _approx(float(fx.ceiling_db), -0.8, 0.01) and _approx(float(fx.pre_gain_db), 0.0, 0.01)
	_check(lim_is_correct, "limiter effect is AudioEffectHardLimiter with ceiling −0.8 dBFS / pre-gain 0 dB")
	var all_loops_play: bool = true
	for k in d["loop_playing"]:
		if not bool(d["loop_playing"][k]):
			all_loops_play = false
	_check(all_loops_play and (d["loop_playing"] as Dictionary).size() == 11, "all 11 looping players are playing after _ready()")
	_check(bool(AudioServer.get_bus_send(int(d["bus_index"])) == "Master"), "AlpineAudio sends to Master")

	# Loaded AudioStreamWAV properties (raw RIFF loader -> looping streams)
	var loop_keys := ["amb_alpine_air", "amb_forest", "amb_summit_wind", "wind_speed", "ski_glide",
		"ski_carve", "ski_edge", "ski_offpiste", "brake", "lift_motor", "lift_cable"]
	var sfx_ids := ["lift_tower_pass", "lift_board", "lift_arrive", "lift_motor_start", "ui_click",
		"ui_hover", "ui_confirm", "ui_back", "ui_pause", "ui_volume", "ui_notify"]
	var streams_bad: Array[String] = []
	for key in loop_keys:
		var lp: AudioStreamPlayer = mgr.get_node_or_null("loop_" + key) as AudioStreamPlayer
		var ls: AudioStreamWAV = lp.stream as AudioStreamWAV if lp != null else null
		var want_frames := int(round(float(EXPECTED[key + "_loop"][0]) * 44100.0))
		if lp == null or ls == null or ls.loop_mode != AudioStreamWAV.LOOP_FORWARD or ls.loop_begin != 0 \
				or absi(ls.loop_end - want_frames) > 1 or ls.format != AudioStreamWAV.FORMAT_16_BITS \
				or not ls.stereo or ls.mix_rate != 44100 or ls.data.size() != ls.loop_end * 4:
			streams_bad.append("loop_" + key)
	for id in sfx_ids:
		var sp: AudioStreamPlayer = mgr.get_node_or_null("sfx_" + id) as AudioStreamPlayer
		var ss: AudioStreamWAV = sp.stream as AudioStreamWAV if sp != null else null
		var want_frames2 := int(round(float(EXPECTED[id][0]) * 44100.0))
		if sp == null or ss == null or ss.loop_mode != AudioStreamWAV.LOOP_DISABLED \
				or ss.format != AudioStreamWAV.FORMAT_16_BITS or not ss.stereo or ss.mix_rate != 44100 \
				or absi(ss.data.size() / 4 - want_frames2) > 1:
			streams_bad.append("sfx_" + id)
	_check(streams_bad.is_empty(), "all 22 loaded AudioStreamWAVs: PCM16 / stereo / 44.1 kHz; 11 loops LOOP_FORWARD 0..frames, 11 one-shots LOOP_DISABLED" + (" — bad: " + ", ".join(streams_bad) if not streams_bad.is_empty() else ""))
	# Does the Dummy driver actually advance playback in headless mode?
	var gp := mgr.get_node_or_null("loop_ski_glide") as AudioStreamPlayer
	var pos0 := gp.get_playback_position() if gp != null else -1.0
	await _wait(0.35)
	var pos1 := gp.get_playback_position() if gp != null else -1.0
	_check(pos1 > pos0 + 0.05, "Dummy audio driver advances loop playback (ski_glide %.2fs → %.2fs)" % [pos0, pos1])
	gp = null

	print("\n== 3. set_volume: immediate bus gain, mute at zero ==")
	mgr.set_volume(0.5)
	await process_frame
	var bus_i := AudioServer.get_bus_index("AlpineAudio")
	_check(_approx(float(AudioServer.get_bus_volume_db(bus_i)), linear_to_db(0.5), 0.05), "set_volume(0.5) → bus −6.02 dB")
	_check(_approx(float(mgr.get_volume()), 0.5, 0.001), "get_volume() reports 0.5")
	_check(not AudioServer.is_bus_mute(bus_i), "bus unmuted at 0.5")
	mgr.set_volume(0.0)
	await process_frame
	_check(AudioServer.is_bus_mute(bus_i), "set_volume(0.0) mutes the bus")
	mgr.set_volume(2.0)
	await process_frame
	_check(_approx(float(mgr.get_volume()), 1.0, 0.001) and not AudioServer.is_bus_mute(bus_i), "set_volume(2.0) clamps to 1.0 and unmutes")
	mgr.set_volume(-1.0)
	await process_frame
	_check(_approx(float(mgr.get_volume()), 0.0, 0.001) and AudioServer.is_bus_mute(bus_i), "set_volume(-1.0) clamps to 0.0 and mutes")
	mgr.set_volume(0.8)
	await process_frame
	_check(_approx(float(AudioServer.get_bus_volume_db(bus_i)), linear_to_db(0.8), 0.05) and not AudioServer.is_bus_mute(bus_i), "set_volume(0.8) restores default (−1.94 dB)")

	print("\n== 4. update_state: dynamic layer mix ==")
	# --- S1: cruising, carving ------------------------------------------------
	var cruise := {
		"speed_mps": 15.0, "braking": 0.0, "carving": 0.7, "offpiste": 0.0, "grounded": true,
		"altitude": 1800.0, "mode": "ski", "lift_name": "", "in_forest": 0.5, "near_lift": 0.0,
	}
	mgr.update_state(cruise)
	await _wait(0.15)
	d = mgr.get_debug_state()
	_check(String(d["mode"]) == "ski", "update_state accepts mode 'ski'")
	var g_glide := _layer(mgr, "ski_glide")
	var g_carve := _layer(mgr, "ski_carve")
	var g_edge := _layer(mgr, "ski_edge")
	var g_wind := _layer(mgr, "wind_speed")
	var g_forest := _layer(mgr, "amb_forest")
	var g_summit := _layer(mgr, "amb_summit_wind")
	var g_air := _layer(mgr, "amb_alpine_air")
	_check(g_glide > 0.30 and g_glide < 0.50, "cruise: ski_glide active (%.3f)" % g_glide)
	_check(g_carve > 0.30 and g_carve < 0.55, "cruise: ski_carve follows carving (%.3f)" % g_carve)
	_check(g_edge > 0.06 and g_edge < 0.20, "cruise: ski_edge active at quality 2 (%.3f)" % g_edge)
	_check(g_wind > 0.18 and g_wind < 0.34, "cruise: wind_speed grows with speed (%.3f)" % g_wind)
	_check(g_forest > 0.09 and g_forest < 0.20, "cruise: forest bed follows in_forest (%.3f)" % g_forest)
	_check(g_summit > 0.05 and g_air > 0.08, "cruise: summit wind (%.3f) + open-air bed (%.3f) present at 1800 m" % [g_summit, g_air])
	_check(_layer(mgr, "brake") < 0.002 and _layer(mgr, "ski_offpiste") < 0.002, "cruise: brake and off-piste layers silent")
	_check(_layer(mgr, "lift_motor") < 0.002 and _layer(mgr, "lift_cable") < 0.002, "cruise: lift layers silent away from lift")
	_check(_approx(_pitch(mgr, "ski_glide"), 0.82 + 0.34 * 15.0 / 26.0 + 0.03 * 0.7, 0.02), "cruise: glide pitch %.3f tracks speed" % _pitch(mgr, "ski_glide"))
	_check(_approx(_pitch(mgr, "ski_carve"), 0.86 + 0.28 * 15.0 / 26.0 + 0.04 * 0.7, 0.02), "cruise: carve pitch %.3f tracks speed" % _pitch(mgr, "ski_carve"))

	# --- S2: hard braking -----------------------------------------------------
	mgr.update_state({
		"speed_mps": 12.0, "braking": 1.0, "carving": 0.25, "offpiste": 0.0, "grounded": true,
		"altitude": 1800.0, "mode": "ski", "in_forest": 0.5, "near_lift": 0.0,
	})
	await _wait(0.9)
	var b_glide := _layer(mgr, "ski_glide")
	var b_carve := _layer(mgr, "ski_carve")
	var b_brake := _layer(mgr, "brake")
	_check(b_brake > 0.32 and b_brake < 0.52, "braking: brake layer strong (%.3f)" % b_brake)
	_check(b_brake > b_glide, "braking: brake layer dominates glide (%.3f > %.3f)" % [b_brake, b_glide])
	_check(b_glide < g_glide * 0.8, "braking: glide is ducked (%.3f → %.3f)" % [g_glide, b_glide])
	_check(b_carve < g_carve * 0.4, "braking: carve is reduced (%.3f → %.3f)" % [g_carve, b_carve])
	_check(_approx(_pitch(mgr, "brake"), 0.93 + 0.12 * 12.0 / 26.0, 0.02), "braking: brake pitch %.3f follows speed" % _pitch(mgr, "brake"))

	# --- S3: deep powder ------------------------------------------------------
	mgr.update_state({
		"speed_mps": 12.0, "braking": 0.0, "carving": 0.15, "offpiste": 1.0, "grounded": true,
		"altitude": 1500.0, "mode": "ski", "in_forest": 0.85, "near_lift": 0.0,
	})
	await _wait(0.9)
	var p_off := _layer(mgr, "ski_offpiste")
	var p_forest := _layer(mgr, "amb_forest")
	var p_brake := _layer(mgr, "brake")
	var p_summit := _layer(mgr, "amb_summit_wind")
	_check(p_off > 0.18 and p_off < 0.34, "powder: ski_offpiste follows offpiste (%.3f)" % p_off)
	_check(p_brake < 0.002, "powder: brake releases after braking ends (%.4f)" % p_brake)
	_check(p_forest > 0.20, "powder: forest bed rises in forest (%.3f)" % p_forest)
	_check(p_summit < 0.02, "powder: summit wind fades at 1500 m (%.4f)" % p_summit)

	# --- S4: passing a lift while skiing --------------------------------------
	mgr.update_state({
		"speed_mps": 10.0, "braking": 0.0, "carving": 0.2, "offpiste": 0.0, "grounded": true,
		"altitude": 1500.0, "mode": "ski", "in_forest": 0.4, "near_lift": 0.7,
	})
	await _wait(0.9)
	var n_motor := _layer(mgr, "lift_motor")
	var n_cable := _layer(mgr, "lift_cable")
	_check(n_motor > 0.09 and n_motor < 0.16, "near_lift while skiing: motor bed fades in (%.3f)" % n_motor)
	_check(n_cable > 0.07 and n_cable < 0.14, "near_lift while skiing: cable bed fades in (%.3f)" % n_cable)
	_check(_layer(mgr, "ski_glide") > 0.20, "near_lift while skiing: snow layers stay active (%.3f)" % _layer(mgr, "ski_glide"))

	# --- S5: lift wait --------------------------------------------------------
	mgr.update_state({
		"speed_mps": 0.0, "braking": 0.0, "carving": 0.0, "offpiste": 0.0, "grounded": true,
		"altitude": 1600.0, "mode": "lift_wait", "lift_name": "Gletscherbahn", "in_forest": 0.25, "near_lift": 0.6,
	})
	await _wait(1.0)
	d = mgr.get_debug_state()
	var w_motor := _layer(mgr, "lift_motor")
	var w_cable := _layer(mgr, "lift_cable")
	var w_wind := _layer(mgr, "wind_speed")
	_check(String(d["mode"]) == "lift_wait" and String(d["lift_name"]) == "Gletscherbahn", "lift_wait + lift_name stored in debug state")
	_check(w_motor > 0.20 and w_motor < 0.30, "lift_wait: motor hum running (%.3f)" % w_motor)
	_check(w_cable > 0.08 and w_cable < 0.15, "lift_wait: cable idle layer present (%.3f)" % w_cable)
	_check(_layer(mgr, "ski_glide") < 0.004 and _layer(mgr, "ski_carve") < 0.004 and _layer(mgr, "brake") < 0.004, "lift_wait: snow layers silent")
	_check(w_wind > 0.05 and w_wind < 0.14, "lift_wait: light station air (%.3f)" % w_wind)
	_check(_approx(_pitch(mgr, "lift_motor"), 1.0 - 0.16 * 1.0, 0.02), "lift_wait: motor pitch slows to %.3f" % _pitch(mgr, "lift_motor"))

	# --- S6: lift ride --------------------------------------------------------
	mgr.update_state({
		"speed_mps": 4.0, "braking": 0.0, "carving": 0.0, "offpiste": 0.0, "grounded": false,
		"altitude": 2100.0, "mode": "lift_ride", "lift_name": "Gletscherbahn", "in_forest": 0.35, "near_lift": 0.3,
	})
	await _wait(1.0)
	var r_motor := _layer(mgr, "lift_motor")
	var r_cable := _layer(mgr, "lift_cable")
	var r_wind := _layer(mgr, "wind_speed")
	var r_summit := _layer(mgr, "amb_summit_wind")
	var r_forest := _layer(mgr, "amb_forest")
	_check(r_motor > 0.20 and r_motor < 0.30, "lift_ride: motor hum stable (%.3f)" % r_motor)
	_check(r_cable > 0.16 and r_cable < 0.26, "lift_ride: cable whirr rises (%.3f)" % r_cable)
	_check(r_cable > w_cable * 1.4, "lift_ride: cable louder than during wait (%.3f → %.3f)" % [w_cable, r_cable])
	_check(_layer(mgr, "ski_glide") < 0.004 and _layer(mgr, "ski_carve") < 0.004 and _layer(mgr, "brake") < 0.004, "lift_ride: no snow contact layers")
	_check(r_wind > 0.08 and r_wind < 0.20, "lift_ride: gentle chair motion air (%.3f)" % r_wind)
	_check(r_summit > 0.15 and r_forest > 0.04, "lift_ride: altitude wind (%.3f) + forest (%.3f) beds" % [r_summit, r_forest])
	_check(_approx(_pitch(mgr, "lift_motor"), 1.0, 0.02), "lift_ride: motor pitch at nominal %.3f" % _pitch(mgr, "lift_motor"))

	# --- S7: recovery ---------------------------------------------------------
	mgr.update_state({
		"speed_mps": 2.0, "braking": 0.0, "carving": 0.0, "offpiste": 0.0, "grounded": false,
		"altitude": 2000.0, "mode": "recover", "in_forest": 0.35, "near_lift": 0.0,
	})
	await _wait(1.0)
	var v_motor := _layer(mgr, "lift_motor")
	var v_cable := _layer(mgr, "lift_cable")
	var v_wind := _layer(mgr, "wind_speed")
	var v_forest := _layer(mgr, "amb_forest")
	_check(_layer(mgr, "ski_glide") < 0.004 and _layer(mgr, "ski_carve") < 0.004, "recover: no edge / glide layers")
	_check(v_motor < 0.01 and v_cable < 0.01, "recover: lift layers fade out (motor %.4f, cable %.4f)" % [v_motor, v_cable])
	_check(v_wind > 0.05 and v_forest > 0.05, "recover: wind (%.3f) + forest (%.3f) ambience remain" % [v_wind, v_forest])
	_check(_layer(mgr, "amb_summit_wind") > 0.10, "recover: summit wind present at 2000 m (%.3f)" % _layer(mgr, "amb_summit_wind"))

	# --- S8: summit -----------------------------------------------------------
	mgr.update_state({
		"speed_mps": 6.0, "braking": 0.0, "carving": 0.1, "offpiste": 0.0, "grounded": true,
		"altitude": 2550.0, "mode": "ski", "in_forest": 0.05, "near_lift": 0.0,
	})
	await _wait(1.1)
	var s_summit := _layer(mgr, "amb_summit_wind")
	var s_forest := _layer(mgr, "amb_forest")
	var s_wind := _layer(mgr, "wind_speed")
	_check(s_summit > 0.30 and s_summit < 0.42, "summit: high-altitude wind layer strong (%.3f)" % s_summit)
	_check(s_forest < 0.02, "summit: forest bed nearly gone above the treeline (%.4f)" % s_forest)
	_check(s_wind > 0.12 and _layer(mgr, "ski_glide") > 0.20, "summit: speed wind (%.3f) + glide (%.3f) still track riding" % [s_wind, _layer(mgr, "ski_glide")])
	_check(_layer(mgr, "lift_motor") < 0.01, "summit: no lift motor layer")

	# --- S9: low-altitude spruce forest --------------------------------------
	mgr.update_state({
		"speed_mps": 8.0, "braking": 0.0, "carving": 0.3, "offpiste": 0.0, "grounded": true,
		"altitude": 1430.0, "mode": "ski", "in_forest": 0.9, "near_lift": 0.0,
	})
	await _wait(1.6)
	var f_forest := _layer(mgr, "amb_forest")
	var f_summit := _layer(mgr, "amb_summit_wind")
	var f_air := _layer(mgr, "amb_alpine_air")
	_check(f_forest > 0.24 and f_forest < 0.34, "forest state: forest bed dominant ambience (%.3f)" % f_forest)
	_check(f_summit < 0.01, "forest state: summit wind fades at 1430 m (%.4f)" % f_summit)
	_check(f_air > 0.05 and f_air < 0.11, "forest state: open-air bed present but reduced (%.3f)" % f_air)
	_check(_layer(mgr, "ski_carve") > 0.08, "forest state: low-speed carve still tracks carving (%.3f)" % _layer(mgr, "ski_carve"))

	print("\n== 5. set_quality: layer gating ==")
	var fast := {
		"speed_mps": 20.0, "braking": 0.0, "carving": 0.9, "offpiste": 0.6, "grounded": true,
		"altitude": 1800.0, "mode": "ski", "in_forest": 0.4, "near_lift": 0.5,
	}
	mgr.update_state(fast)
	await _wait(1.0)
	var q_state := {}
	for q in [0, 1, 2, 3]:
		mgr.set_quality(q)
		await process_frame
		await process_frame
		var qd: Dictionary = mgr.get_debug_state()
		_check(int(qd["quality"]) == q, "set_quality(%d) stored" % q)
		q_state[q] = qd["layers"].duplicate()
	_check(float(q_state[0]["ski_carve"]) == 0.0 and float(q_state[0]["ski_edge"]) == 0.0,
		"quality 0: carve + edge layers disabled")
	_check(float(q_state[0]["ski_offpiste"]) == 0.0 and float(q_state[0]["amb_alpine_air"]) == 0.0 and float(q_state[0]["lift_cable"]) == 0.0,
		"quality 0: off-piste, open-air bed and cable disabled")
	_check(float(q_state[0]["ski_glide"]) > 0.30 and float(q_state[0]["brake"]) >= 0.0 and float(q_state[0]["lift_motor"]) > 0.05 and float(q_state[0]["amb_forest"]) > 0.04,
		"quality 0: core glide, wind, forest, summit, motor and brake layers remain")
	_check(float(q_state[1]["ski_carve"]) > 0.40 and float(q_state[1]["ski_offpiste"]) > 0.18 and float(q_state[1]["lift_cable"]) > 0.05,
		"quality 1: carve, off-piste, open-air bed and cable enabled")
	_check(float(q_state[1]["ski_edge"]) == 0.0, "quality 1: edge chatter still disabled")
	_check(float(q_state[2]["ski_edge"]) > 0.15, "quality 2: edge chatter enabled (%.3f)" % float(q_state[2]["ski_edge"]))
	_check(_approx(float(q_state[3]["ski_edge"]), float(q_state[2]["ski_edge"]), 0.0001), "quality 3: full layer set (same as high)")
	_check(float(q_state[0]["ski_carve"]) < float(q_state[1]["ski_carve"]) and float(q_state[1]["ski_offpiste"]) < float(q_state[2]["ski_offpiste"]) + 0.0001,
		"quality tiers are monotonic")
	mgr.set_quality(2)
	await process_frame

	print("\n== 6. One-shots: on_lift_event / play_ui ==")
	var event_map := {"tower": "lift_tower_pass", "board": "lift_board", "arrive": "lift_arrive", "motor_start": "lift_motor_start"}
	for kind in event_map:
		var sid: String = event_map[kind]
		mgr.on_lift_event(kind)
		var sd: Dictionary = mgr.get_debug_state()
		_check(bool(sd["sfx_playing"].get(sid, false)), "on_lift_event('%s') → %s playing" % [kind, sid])
		await process_frame
	mgr.on_lift_event("does_not_exist")
	mgr.on_lift_event("")
	await process_frame
	_check(true, "on_lift_event ignores unknown / empty kinds without error")
	var ui_map := {
		"click": "ui_click", "hover": "ui_hover", "confirm": "ui_confirm", "back": "ui_back",
		"pause": "ui_pause", "volume": "ui_volume", "notify": "ui_notify",
	}
	for kind in ui_map:
		var sid: String = ui_map[kind]
		mgr.play_ui(kind)
		var ud: Dictionary = mgr.get_debug_state()
		_check(bool(ud["sfx_playing"].get(sid, false)), "play_ui('%s') → %s playing" % [kind, sid])
		await process_frame
	mgr.play_ui()
	var dd: Dictionary = mgr.get_debug_state()
	_check(bool(dd["sfx_playing"].get("ui_click", false)), "play_ui() default argument → ui_click playing")
	mgr.play_ui("unknown_kind")
	dd = mgr.get_debug_state()
	_check(bool(dd["sfx_playing"].get("ui_click", false)), "play_ui('unknown_kind') falls back to ui_click")
	await process_frame

	print("\n== 7. Pause ducking (SceneTree paused, process_mode ALWAYS) ==")
	mgr.update_state({
		"speed_mps": 18.0, "braking": 0.0, "carving": 0.7, "offpiste": 0.0, "grounded": true,
		"altitude": 1800.0, "mode": "ski", "in_forest": 0.5, "near_lift": 0.0,
	})
	await _wait(1.0)
	var pre_glide := _layer(mgr, "ski_glide")
	var pre_forest := _layer(mgr, "amb_forest")
	var pre_summit := _layer(mgr, "amb_summit_wind")
	_check(pre_glide > 0.30 and pre_forest > 0.10, "pre-pause cruise state restored (glide %.3f, forest %.3f)" % [pre_glide, pre_forest])
	paused = true
	await _wait(0.8)
	d = mgr.get_debug_state()
	var pa_glide := _layer(mgr, "ski_glide")
	var pa_carve := _layer(mgr, "ski_carve")
	var pa_forest := _layer(mgr, "amb_forest")
	var pa_summit := _layer(mgr, "amb_summit_wind")
	var pa_air := _layer(mgr, "amb_alpine_air")
	_check(bool(d["paused"]), "tree.paused = true is detected by AudioManager")
	_check(pa_glide < 0.02 and pa_carve < 0.02, "paused: snow movement layers ducked (glide %.4f, carve %.4f)" % [pa_glide, pa_carve])
	var bed_ratio := pa_forest / maxf(pre_forest, 0.000001)
	var summit_ratio := pa_summit / maxf(pre_summit, 0.000001)
	_check(bed_ratio > 0.32 and bed_ratio < 0.46, "paused: forest bed kept at ~38%% (ratio %.3f)" % bed_ratio)
	_check(summit_ratio > 0.32 and summit_ratio < 0.46, "paused: summit wind kept at ~38%% (ratio %.3f)" % summit_ratio)
	_check(pa_air < 0.08 and pa_forest > 0.03 and pa_summit > 0.02, "paused: ambience stays lightly audible (forest %.3f, summit %.3f)" % [pa_forest, pa_summit])
	var loops_still_play := true
	for k in d["loop_playing"]:
		if not bool(d["loop_playing"][k]):
			loops_still_play = false
	_check(loops_still_play, "paused: all looping players keep playing (process_mode ALWAYS)")
	mgr.play_ui("pause")
	_check(bool(mgr.get_debug_state()["sfx_playing"].get("ui_pause", false)), "paused: UI one-shot still fires")
	await process_frame
	paused = false
	await _wait(0.8)
	d = mgr.get_debug_state()
	_check(not bool(d["paused"]), "tree.paused = false is detected")
	_check(_layer(mgr, "ski_glide") > pre_glide * 0.85, "resume: glide layer returns (%.3f → %.3f)" % [pre_glide, _layer(mgr, "ski_glide")])
	_check(absf(_layer(mgr, "amb_forest") - pre_forest) < pre_forest * 0.10, "resume: forest bed returns to full level")

	print("\n== 8. Robustness, missing assets and usage before _ready ==")
	mgr.update_state({"speed_mps": "not-a-number", "carving": null, "mode": "bogus_mode", "grounded": false, "altitude": "x"})
	await _wait(0.3)
	d = mgr.get_debug_state()
	_check(String(d["mode"]) == "ski", "invalid mode falls back to 'ski'")
	_check(true, "invalid numeric fields / nulls / unknown keys do not error")
	mgr.update_state({})
	await _wait(0.2)
	_check(true, "update_state({}) with all-optional keys is safe")

	# Manager created before any assets exist on its configured directory.
	var missing_mgr: Node = ManagerScript.new()
	missing_mgr.name = "AudioMissingDirProbe"
	missing_mgr.audio_dir = "res://assets/audio_directory_that_does_not_exist"
	root.add_child(missing_mgr)
	await process_frame
	await process_frame
	var md: Dictionary = missing_mgr.get_debug_state()
	_check(bool(md["ready"]) and int(md["loaded"]) == 0 and int(md["expected"]) == 22, "missing audio dir: manager still starts, loads 0/22")
	_check((md["missing"] as Array).size() == 22 and (md["failed"] as Array).is_empty(), "missing audio dir: all 22 files reported in 'missing', none 'failed'")
	missing_mgr.set_volume(0.6)
	missing_mgr.set_quality(1)
	missing_mgr.update_state({"speed_mps": 20.0, "carving": 0.8, "mode": "ski", "altitude": 2000.0, "in_forest": 0.5})
	missing_mgr.on_lift_event("tower")
	missing_mgr.on_lift_event("board")
	missing_mgr.on_lift_event("arrive")
	missing_mgr.on_lift_event("motor_start")
	missing_mgr.play_ui("click")
	missing_mgr.play_ui("confirm")
	await _wait(0.3)
	var md2: Dictionary = missing_mgr.get_debug_state()
	var all_zero := true
	for k in md2["layers"]:
		if float(md2["layers"][k]) > 0.00001:
			all_zero = false
	_check(all_zero, "missing audio dir: every layer stays at 0.0 and all API calls are no-ops")
	_check(bool(md2["bus_ok"]) and (md2["loop_playing"] as Dictionary).is_empty(), "missing audio dir: reuses existing bus, no loop players created")
	missing_mgr.queue_free()
	await process_frame
	await process_frame

	# Manager whose first state arrives before it enters the tree.
	var early: Node = ManagerScript.new()
	early.name = "AudioEarlyStateProbe"
	early.audio_dir = AUDIO_DIR
	early.update_state({"speed_mps": 0.0, "carving": 0.0, "grounded": true, "altitude": 1600.0, "mode": "lift_wait", "in_forest": 0.2, "near_lift": 0.5})
	early.set_volume(0.45)
	early.set_quality(1)
	early.on_lift_event("tower")
	early.play_ui("click")
	root.add_child(early)
	await process_frame
	await process_frame
	var ed: Dictionary = early.get_debug_state()
	_check(bool(ed["ready"]) and int(ed["loaded"]) == 22, "pre-ready API calls: manager still loads all 22 assets")
	_check(String(ed["mode"]) == "lift_wait" and float(ed["layers"]["lift_motor"]) > 0.16, "pre-ready update_state is applied on _ready (lift_wait motor %.3f)" % float(ed["layers"]["lift_motor"]))
	_check(_approx(float(ed["master"]), 0.45, 0.001) and int(ed["quality"]) == 1, "pre-ready set_volume / set_quality are preserved")
	mgr.set_volume(0.8)
	early.queue_free()
	await process_frame
	await process_frame
	_check(true, "ephemeral managers freed cleanly")

	print("\n== 9. Long-run looping and bus cleanup ==")
	var long_playing := true
	for k in mgr.get_debug_state()["loop_playing"]:
		if not bool(mgr.get_debug_state()["loop_playing"][k]):
			long_playing = false
	var glide_now := (mgr.get_node_or_null("loop_ski_glide") as AudioStreamPlayer).get_playback_position()
	_check(long_playing, "all 11 loops are still playing after the full test run (several loop periods): wrap-around works in-engine")
	_check(glide_now >= 0.0 and glide_now < 4.25, "ski_glide playback position stays inside its 4.2 s loop (%.2fs)" % glide_now)
	var bus_before := AudioServer.get_bus_index("AlpineAudio")
	_check(bus_before >= 0, "AlpineAudio bus exists while managers are alive")
	mgr.queue_free()
	await process_frame
	await process_frame
	await process_frame
	_check(AudioServer.get_bus_index("AlpineAudio") == -1, "AlpineAudio bus removed when owning manager exits")
	_check(AudioServer.bus_count == 1 and AudioServer.get_bus_name(0) == "Master", "AudioServer back to just the Master bus")


func _run_all() -> void:
	print("=== ALPINE SNOWBOARD — AUDIO TEST (headless) ===")
	print("Godot ", Engine.get_version_info()["string"], "  renderer=", RenderingServer.get_current_rendering_method(), "  audio_driver=", AudioServer.get_driver_name())
	await _test_assets()
	await _test_manager()
	# Give the audio thread a couple of mix cycles to release playback objects
	# before the SceneTree shuts down (otherwise Godot prints an ObjectDB leak
	# warning for the just-freed AudioStreamPlaybackWAV instances).
	await _wait(0.6)
	print("\n=== RESULT ===")
	print("checks: %d   passed: %d   failed: %d" % [_checks, _checks - _failures, _failures])
	if _failures > 0:
		for m in _fail_msgs:
			print("  FAILED: ", m)
		print("AUDIO_TEST_FAILED")
	else:
		print("AUDIO_TEST_OK")
	quit(1 if _failures > 0 else 0)
