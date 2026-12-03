class_name AirZermattMain
extends Node3D
## Main entry scene wiring ProvingGround, Airbus H125, CameraRig, CockpitInstruments & Audio.

signal world_switch_requested

const PROVING_GROUND_SCENE := preload("res://scenes/proving_ground.tscn")
const H125_SCENE := preload("res://scenes/helicopters/h125.tscn")

var world_config: AzWorldConfig
var brand: BrandCatalog
var proving_ground: ProvingGroundBuilder
var heli: HeliBody
var camera_rig: CameraRig
var instruments: CockpitInstruments
var kneeboard: KneeboardTablet
var audio_synth: HeliAudioSynth
var winch_controller: WinchController
var active_world_name: String = "proving_ground"


func _ready() -> void:
	brand = BrandCatalog.load_default()
	world_config = AzWorldConfig.load_default()

	proving_ground = get_node_or_null("ProvingGround") as ProvingGroundBuilder
	if proving_ground == null:
		proving_ground = PROVING_GROUND_SCENE.instantiate() as ProvingGroundBuilder
		proving_ground.name = "ProvingGround"
		add_child(proving_ground)

	heli = get_node_or_null("AirbusH125") as HeliBody
	if heli == null:
		heli = H125_SCENE.instantiate() as HeliBody
		heli.name = "AirbusH125"
		add_child(heli)

	var pads := proving_ground.get_pads()
	var valley_xf: Transform3D = pads.get(
		"valley_heliport", Transform3D(Basis.IDENTITY, Vector3(0.0, 1620.12, 0.0))
	)
	heli.set_spawn_pad(valley_xf)
	heli.global_transform = valley_xf
	heli.set_wind_field(proving_ground.wind_field)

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
	kneeboard.landmarks = proving_ground.get_landmarks()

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
	winch_controller.setup(
		heli,
		camera_rig,
		kneeboard,
		proving_ground.wind_field,
		func(pos: Vector3) -> float: return ProvingGroundBuilder.sample_height_at(pos.x, pos.z)
	)

	heli.sas_changed.connect(_on_sas_changed)
	heli.heli_reset.connect(_on_heli_reset)

	var reg := brand.get_registration(heli.spec.id)
	kneeboard.show_radio_callout(
		"%s Dispatch: %s cleared at %s (1,620 m)."
		% [brand.company_name, reg, brand.home_base_name],
		5.0
	)


func _process(_delta: float) -> void:
	if instruments != null and heli != null:
		instruments.update_telemetry(heli.get_telemetry())


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("world_switch"):
		world_switch_requested.emit()
		if kneeboard != null:
			kneeboard.show_radio_callout("World switch ready (Proving Ground active).", 3.0)
	elif event.is_action_pressed("pause"):
		get_tree().paused = not get_tree().paused


func _on_sas_changed(enabled: bool) -> void:
	if kneeboard != null:
		var msg := "SAS Assisted Mode ON" if enabled else "SAS OFF — Pro Mode"
		kneeboard.show_radio_callout(msg, 2.5)


func _on_heli_reset() -> void:
	if camera_rig != null:
		camera_rig.recenter_look()
	if kneeboard != null:
		kneeboard.show_radio_callout("Aircraft reset to active helipad.", 2.5)
