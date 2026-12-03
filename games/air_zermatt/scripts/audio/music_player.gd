class_name MusicPlayer
extends Node
## Background music scanner/player (.mp3, .ogg, .wav) & AudioServer Music/SFX persistence.

signal track_changed(track_path: String)
signal settings_applied(music_on: bool, music_vol: float, sfx_on: bool, sfx_vol: float)

const MUSIC_DIR := "res://assets/audio/music"
const DEFAULT_SETTINGS_PATH := "user://audio_settings.cfg"
const SETTINGS_SECTION := "audio"
const DEFAULT_MUSIC_ENABLED := true
const DEFAULT_MUSIC_VOLUME := 0.70
const DEFAULT_SFX_ENABLED := true
const DEFAULT_SFX_VOLUME := 0.85
const SUPPORTED_EXTENSIONS := [".mp3", ".ogg", ".wav"]

@export var music_directory: String = MUSIC_DIR
@export var settings_path: String = DEFAULT_SETTINGS_PATH
@export var auto_start: bool = true

var music_enabled: bool = DEFAULT_MUSIC_ENABLED
var music_volume: float = DEFAULT_MUSIC_VOLUME
var sfx_enabled: bool = DEFAULT_SFX_ENABLED
var sfx_volume: float = DEFAULT_SFX_VOLUME

var _player: AudioStreamPlayer
var _tracks: Array[String] = []
var _current_index: int = -1


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	HeliAudioSynth.ensure_audio_buses()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	HeliAudioSynth.ensure_audio_buses()
	_ensure_player()
	load_audio_settings()
	_apply_buses()
	refresh_playlist()
	if auto_start and music_enabled and not _tracks.is_empty():
		play_track(0)


func refresh_playlist() -> Array[String]:
	_tracks = scan_music_tracks(music_directory)
	if _current_index >= _tracks.size():
		_current_index = -1
	return _tracks.duplicate()


func get_tracks() -> Array[String]:
	return _tracks.duplicate()


func get_current_track_path() -> String:
	if _current_index >= 0 and _current_index < _tracks.size():
		return _tracks[_current_index]
	return ""


func get_player() -> AudioStreamPlayer:
	return _player


func play_track(index: int = 0) -> bool:
	if _tracks.is_empty():
		return false
	_ensure_player()
	var count := _tracks.size()
	var start_idx := posmod(index, count)
	var single_track := count == 1
	for offset in count:
		var idx := (start_idx + offset) % count
		var path := _tracks[idx]
		var stream := _load_audio_stream(path)
		if stream == null:
			continue
		_configure_stream_loop(stream, single_track)
		_current_index = idx
		_player.stream = stream
		_player.bus = HeliAudioSynth.BUS_MUSIC
		_player.stream_paused = not music_enabled
		if DisplayServer.get_name() != "headless" and music_enabled:
			_player.play()
		track_changed.emit(path)
		return true
	return false


func next_track() -> bool:
	if _tracks.is_empty():
		return false
	var next_idx := 0 if _current_index < 0 else (_current_index + 1) % _tracks.size()
	return play_track(next_idx)


func apply_audio_settings(
	music_on: bool,
	music_vol: float,
	sfx_on: bool,
	sfx_vol: float,
) -> void:
	music_enabled = music_on
	music_volume = clampf(music_vol, 0.0, 1.0)
	sfx_enabled = sfx_on
	sfx_volume = clampf(sfx_vol, 0.0, 1.0)
	_apply_buses()
	if _player != null:
		_player.stream_paused = not music_enabled
		if (
			music_enabled
			and not _tracks.is_empty()
			and not _player.playing
			and DisplayServer.get_name() != "headless"
		):
			if _player.stream != null:
				_player.play()
			else:
				play_track(0)
	save_audio_settings()
	settings_applied.emit(music_enabled, music_volume, sfx_enabled, sfx_volume)


func set_music_enabled(enabled: bool) -> void:
	apply_audio_settings(enabled, music_volume, sfx_enabled, sfx_volume)


func set_music_volume(linear: float) -> void:
	apply_audio_settings(music_enabled, linear, sfx_enabled, sfx_volume)


func set_sfx_enabled(enabled: bool) -> void:
	apply_audio_settings(music_enabled, music_volume, enabled, sfx_volume)


func set_sfx_volume(linear: float) -> void:
	apply_audio_settings(music_enabled, music_volume, sfx_enabled, linear)


func get_settings() -> Dictionary:
	return {
		"music_enabled": music_enabled,
		"music_volume": music_volume,
		"sfx_enabled": sfx_enabled,
		"sfx_volume": sfx_volume,
	}


func load_audio_settings() -> void:
	var cfg := ConfigFile.new()
	var err := cfg.load(settings_path)
	if err != OK:
		music_enabled = DEFAULT_MUSIC_ENABLED
		music_volume = DEFAULT_MUSIC_VOLUME
		sfx_enabled = DEFAULT_SFX_ENABLED
		sfx_volume = DEFAULT_SFX_VOLUME
		return
	music_enabled = bool(cfg.get_value(SETTINGS_SECTION, "music_enabled", DEFAULT_MUSIC_ENABLED))
	music_volume = clampf(
		float(cfg.get_value(SETTINGS_SECTION, "music_volume", DEFAULT_MUSIC_VOLUME)),
		0.0,
		1.0,
	)
	sfx_enabled = bool(cfg.get_value(SETTINGS_SECTION, "sfx_enabled", DEFAULT_SFX_ENABLED))
	sfx_volume = clampf(
		float(cfg.get_value(SETTINGS_SECTION, "sfx_volume", DEFAULT_SFX_VOLUME)),
		0.0,
		1.0,
	)


func save_audio_settings() -> Error:
	var cfg := ConfigFile.new()
	cfg.set_value(SETTINGS_SECTION, "music_enabled", music_enabled)
	cfg.set_value(SETTINGS_SECTION, "music_volume", music_volume)
	cfg.set_value(SETTINGS_SECTION, "sfx_enabled", sfx_enabled)
	cfg.set_value(SETTINGS_SECTION, "sfx_volume", sfx_volume)
	return cfg.save(settings_path)


static func scan_music_tracks(dir_path: String = MUSIC_DIR) -> Array[String]:
	var found: Dictionary = {}
	_collect_tracks_from_dir(dir_path, found)
	if dir_path == MUSIC_DIR and not OS.has_feature("editor"):
		var exe_music_dir := OS.get_executable_path().get_base_dir().path_join("music")
		if DirAccess.dir_exists_absolute(exe_music_dir):
			_collect_tracks_from_dir(exe_music_dir, found)
	var out: Array[String] = []
	for key in found.keys():
		out.append(str(key))
	out.sort()
	return out


static func _collect_tracks_from_dir(dir_path: String, found: Dictionary) -> void:
	var files := DirAccess.get_files_at(dir_path)
	if files.is_empty():
		return
	var base := dir_path.trim_suffix("/")
	for raw_name in files:
		var name_str := str(raw_name)
		if name_str.ends_with(".import"):
			name_str = name_str.substr(0, name_str.length() - 7)
		var lower := name_str.to_lower()
		var supported := false
		for ext in SUPPORTED_EXTENSIONS:
			if lower.ends_with(ext):
				supported = true
				break
		if supported:
			var full_path := "%s/%s" % [base, name_str]
			found[full_path] = true


func _ensure_player() -> void:
	if _player != null:
		return
	_player = AudioStreamPlayer.new()
	_player.name = "MusicStreamPlayer"
	_player.bus = HeliAudioSynth.BUS_MUSIC
	_player.process_mode = Node.PROCESS_MODE_ALWAYS
	_player.finished.connect(_on_track_finished)
	add_child(_player)


func _on_track_finished() -> void:
	if not music_enabled or _tracks.is_empty():
		return
	if _tracks.size() == 1:
		if DisplayServer.get_name() != "headless" and _player != null:
			_player.play()
	else:
		next_track()


func _apply_buses() -> void:
	HeliAudioSynth.ensure_audio_buses()
	var music_idx := AudioServer.get_bus_index(HeliAudioSynth.BUS_MUSIC)
	if music_idx != -1:
		AudioServer.set_bus_mute(music_idx, not music_enabled or music_volume <= 0.0001)
		AudioServer.set_bus_volume_db(music_idx, linear_to_db(maxf(music_volume, 0.0001)))
	var sfx_idx := AudioServer.get_bus_index(HeliAudioSynth.BUS_SFX)
	if sfx_idx != -1:
		AudioServer.set_bus_mute(sfx_idx, not sfx_enabled or sfx_volume <= 0.0001)
		AudioServer.set_bus_volume_db(sfx_idx, linear_to_db(maxf(sfx_volume, 0.0001)))


func _load_audio_stream(path: String) -> AudioStream:
	return load_audio_stream_any(path)


## Loads imported audio resources OR raw unimported .mp3/.ogg/.wav files from disk.
static func load_audio_stream_any(path: String) -> AudioStream:
	if ResourceLoader.exists(path):
		var res := ResourceLoader.load(path) as AudioStream
		if res != null:
			return res
	if not FileAccess.file_exists(path):
		return null
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return null
	var lower := path.to_lower()
	if lower.ends_with(".mp3"):
		if _has_mp3_header(bytes):
			return AudioStreamMP3.load_from_buffer(bytes)
	elif lower.ends_with(".ogg"):
		if bytes.size() >= 14 and bytes.slice(0, 4).get_string_from_ascii() == "OggS":
			return AudioStreamOggVorbis.load_from_buffer(bytes)
	elif lower.ends_with(".wav"):
		if bytes.size() >= 44 and bytes.slice(0, 4).get_string_from_ascii() == "RIFF":
			return AudioStreamWAV.load_from_buffer(bytes)
	return null


static func _has_mp3_header(bytes: PackedByteArray) -> bool:
	if bytes.size() < 16:
		return false
	if bytes.slice(0, 3).get_string_from_ascii() == "ID3":
		return true
	return bytes[0] == 0xFF and (bytes[1] & 0xE0) == 0xE0


static func _configure_stream_loop(stream: AudioStream, should_loop: bool) -> void:
	if stream is AudioStreamWAV:
		var wav := stream as AudioStreamWAV
		wav.loop_mode = (
			AudioStreamWAV.LOOP_FORWARD if should_loop else AudioStreamWAV.LOOP_DISABLED
		)
	elif "loop" in stream:
		stream.set("loop", should_loop)
