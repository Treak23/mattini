class_name AirZermattMain
extends Node3D
## Main entry scene supporting Stylized Zermatt Valley (M3) and Proving Ground (M1-M2).

signal world_switch_requested(active_world: String)

const PROVING_GROUND_SCENE := preload("res://scenes/proving_ground.tscn")
const H125_SCENE := preload("res://scenes/helicopters/h125.tscn")
const WORLD_STYLIZED := "stylized_zermatt"
const WORLD_PROVING_GROUND := "proving_ground"

@export var manifest_path: String = "res://assets/generated/manifest.json"
@export var verify_manifest_hashes: bool = false

var world_config: AzWorldConfig
var brand: BrandCatalog
var proving_ground: ProvingGroundBuilder
var stylized_world: StylizedWorldLoader
var heli: HeliBody
var camera_rig: CameraRig
var instruments: CockpitInstruments
var kneeboard: KneeboardTablet
var audio_synth: HeliAudioSynth
var winch_controller: WinchController
var active_world_name: String = WORLD_PROVING_GROUND
var has_stylized_manifest: bool = false


func _ready() -> void:
	brand = BrandCatalog.load_default()
	world_config = AzWorldConfig.load_default()

	heli = get_node_or_null("AirbusH125") as HeliBody
	if heli == null:
		heli = H125_SCENE.instantiate() as HeliBody
		heli.name = "AirbusH125"
		add_child(heli)

	instruments = CockpitInstruments.new()
	instruments.name = "CockpitInstruments"
	instruments.setup_on_helicopter(heli)

	camera_rig = get_node_or_null("CameraRig") as CameraRig
	if camera_rig == null:
		camera_rig = CameraRig.new()
		camera_rig.name = "CameraRig"
		add_child(camera_rig)
	camera_rig.target_heli = heli

	kneeboard = get_node_or_null("KneeboardTablet") as KneeboardTablet
	if kneeboard == null:
		kneeboard = KneeboardTablet.new()
		kneeboard.name = "KneeboardTablet"
		kneeboard.brand = brand
		add_child(kneeboard)
	kneeboard.target_heli = heli
	if not kneeboard.world_switch_requested.is_connected(toggle_world):
		kneeboard.world_switch_requested.connect(toggle_world)

	audio_synth = get_node_or_null("HeliAudioSynth") as HeliAudioSynth
	if audio_synth == null:
		audio_synth = HeliAudioSynth.new()
		audio_synth.name = "HeliAudioSynth"
		add_child(audio_synth)
	audio_synth.target_heli = heli

	winch_controller = get_node_or_null("WinchController") as WinchController
	if winch_controller == null:
		winch_controller = WinchController.new()
		winch_controller.name = "WinchController"
		add_child(winch_controller)
	winch_controller.setup(heli, camera_rig, kneeboard, WindField.new(), Callable())

	heli.sas_changed.connect(_on_sas_changed)
	heli.heli_reset.connect(_on_heli_reset)

	has_stylized_manifest = _try_init_stylized_world()
	if has_stylized_manifest:
		switch_to_world(WORLD_STYLIZED)
	else:
		switch_to_world(WORLD_PROVING_GROUND)


func _exit_tree() -> void:
	if stylized_world != null and is_instance_valid(stylized_world):
		if stylized_world.get_parent() == null:
			stylized_world.free()
	if proving_ground != null and is_instance_valid(proving_ground):
		if proving_ground.get_parent() == null:
			proving_ground.free()


func _process(_delta: float) -> void:
	if instruments != null and heli != null:
		instruments.update_telemetry(heli.get_telemetry())


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("world_switch"):
		toggle_world()
	elif event.is_action_pressed("pause"):
		get_tree().paused = not get_tree().paused


func toggle_world() -> void:
	if active_world_name == WORLD_STYLIZED:
		switch_to_world(WORLD_PROVING_GROUND)
	elif has_stylized_manifest:
		switch_to_world(WORLD_STYLIZED)
	elif kneeboard != null:
		kneeboard.show_radio_callout(
			"Stylized Zermatt manifest not found; Proving Ground active.", 3.0
		)


func switch_to_world(target_world: String) -> bool:
	if target_world == WORLD_STYLIZED:
		if not has_stylized_manifest and not _try_init_stylized_world():
			return false
		has_stylized_manifest = true
		if proving_ground != null and proving_ground.get_parent() == self:
			remove_child(proving_ground)
		if stylized_world.get_parent() != self:
			add_child(stylized_world)
			move_child(stylized_world, 0)
		active_world_name = WORLD_STYLIZED
		stylized_world.focus_target = heli
		stylized_world.update_streaming(stylized_world.heliport_position)

		var pad_xf := Transform3D(
			Basis.IDENTITY, stylized_world.heliport_position + Vector3(0.0, 0.12, 0.0)
		)
		heli.set_wind_field(stylized_world.wind_field)
		heli.set_spawn_pad(pad_xf)
		heli.reset_to_pad()

		winch_controller.reset_active_job()
		winch_controller.wind_field = stylized_world.wind_field
		winch_controller.set_terrain_height_query(
			Callable(stylized_world, "sample_height_at_pos")
		)
		winch_controller.configure_from_landmarks(
			stylized_world.get_landmarks(), stylized_world.heliport_position
		)

		kneeboard.landmarks = _format_stylized_landmarks(stylized_world.get_landmarks())
		kneeboard.set_world_switch_state(WORLD_STYLIZED, has_stylized_manifest)
		var reg := brand.get_registration(heli.spec.id)
		kneeboard.show_radio_callout(
			"%s Dispatch: %s cleared at %s (1,620 m)."
			% [brand.company_name, reg, brand.home_base_name],
			5.0
		)
		world_switch_requested.emit(active_world_name)
		return true

	_ensure_proving_ground()
	if stylized_world != null and stylized_world.get_parent() == self:
		remove_child(stylized_world)
	if proving_ground.get_parent() != self:
		add_child(proving_ground)
		move_child(proving_ground, 0)
	active_world_name = WORLD_PROVING_GROUND

	var pads := proving_ground.get_pads()
	var valley_xf: Transform3D = pads.get(
		"valley_heliport", Transform3D(Basis.IDENTITY, Vector3(0.0, 1620.12, 0.0))
	)
	heli.set_wind_field(proving_ground.wind_field)
	heli.set_spawn_pad(valley_xf)
	heli.reset_to_pad()

	winch_controller.reset_active_job()
	winch_controller.wind_field = proving_ground.wind_field
	winch_controller.set_terrain_height_query(
		func(pos: Vector3) -> float: return ProvingGroundBuilder.sample_height_at(pos.x, pos.z)
	)
	winch_controller.mission_spawner.configure_proving_ground_defaults()

	kneeboard.landmarks = proving_ground.get_landmarks()
	kneeboard.set_world_switch_state(WORLD_PROVING_GROUND, has_stylized_manifest)
	var reg_pg := brand.get_registration(heli.spec.id)
	kneeboard.show_radio_callout(
		"%s Dispatch: %s cleared at Alpine Proving Ground (1,620 m)."
		% [brand.company_name, reg_pg],
		5.0
	)
	world_switch_requested.emit(active_world_name)
	return true


func _try_init_stylized_world() -> bool:
	if stylized_world != null and is_instance_valid(stylized_world):
		return true
	if manifest_path.is_empty() or not FileAccess.file_exists(manifest_path):
		return false
	var loader := StylizedWorldLoader.new()
	loader.name = "StylizedZermattWorld"
	if not loader.load_world(manifest_path, verify_manifest_hashes):
		loader.free()
		return false
	_attach_stylized_sky_and_sun(loader)
	stylized_world = loader
	return true


func _ensure_proving_ground() -> void:
	if proving_ground == null or not is_instance_valid(proving_ground):
		proving_ground = get_node_or_null("ProvingGround") as ProvingGroundBuilder
		if proving_ground == null:
			proving_ground = PROVING_GROUND_SCENE.instantiate() as ProvingGroundBuilder
			proving_ground.name = "ProvingGround"


func _attach_stylized_sky_and_sun(loader: StylizedWorldLoader) -> void:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.16, 0.40, 0.78)
	sky_mat.sky_horizon_color = Color(0.62, 0.76, 0.90)
	sky_mat.ground_bottom_color = Color(0.28, 0.30, 0.34)
	sky_mat.ground_horizon_color = Color(0.48, 0.52, 0.58)
	sky_mat.sun_angle_max = 1.2
	sky.sky_material = sky_mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 0.44
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.tonemap_exposure = 0.88
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	env.fog_density = 0.000035
	env.fog_light_color = Color(0.72, 0.82, 0.93)
	env.fog_sky_affect = 0.0

	var we := WorldEnvironment.new()
	we.name = "AlpineEnvironment"
	we.environment = env
	loader.add_child(we)

	var sun := DirectionalLight3D.new()
	sun.name = "AlpineSun"
	sun.light_color = Color(1.0, 0.97, 0.91)
	sun.light_energy = 1.28
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 4200.0
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.rotation = Vector3(deg_to_rad(-42.0), deg_to_rad(32.0), 0.0)
	loader.add_child(sun)


func _format_stylized_landmarks(raw_landmarks: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for lm in raw_landmarks:
		if not (lm is Dictionary):
			continue
		var kind := str(lm.get("kind", ""))
		if kind in ["heliport", "hut", "peak", "pass"]:
			var loc: Variant = lm.get("local", Vector3.ZERO)
			if loc is Vector3:
				out.append({
					"name": str(lm.get("name", "Site")),
					"pos": loc as Vector3,
					"alt_m": float(lm.get("elevation_m", (loc as Vector3).y)),
					"kind": kind,
				})
	return out


func _on_sas_changed(enabled: bool) -> void:
	if kneeboard != null:
		var msg := "SAS Assisted Mode ON" if enabled else "SAS OFF — Pro Mode"
		kneeboard.show_radio_callout(msg, 2.5)


func _on_heli_reset() -> void:
	if camera_rig != null:
		camera_rig.recenter_look()
	if kneeboard != null:
		kneeboard.show_radio_callout("Aircraft reset to active helipad.", 2.5)
