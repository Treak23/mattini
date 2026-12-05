class_name HeliSpec
extends Resource
## Data-driven helicopter specification resource (SPEC §5 & §10).

@export var id: String = "h125"
@export var role_label: String = "Core All-Rounder"
@export var mass_empty_kg: float = 1175.0
@export var max_takeoff_weight_kg: float = 2250.0
@export var rotor_radius_m: float = 5.35
@export var blade_count: int = 3
@export var main_rotor_rpm: float = 386.0
@export var max_power_kw: float = 632.0
@export var service_ceiling_m: float = 7010.0
@export var sea_level_max_thrust_n: float = 29500.0
@export var sea_level_max_roc_mps: float = 9.6
@export var vy_speed_mps: float = 28.0
@export var vy_climb_bonus_mps: float = 1.4
@export var max_descent_rate_mps: float = 12.0
@export var cyclic_authority: float = 6800.0
@export var roll_authority: float = 5400.0
@export var yaw_authority: float = 6200.0
@export var sas_pitch_gain: float = 2800.0
@export var sas_roll_gain: float = 2400.0
@export var sas_yaw_gain: float = 3400.0
@export var sas_level_gain: float = 2200.0
@export var fuel_capacity_kg: float = 426.0
@export var fuel_burn_kg_per_min: float = 2.6
@export var vne_kmh: float = 287.0
@export var drag_area_front_m2: float = 0.78
@export var drag_area_side_m2: float = 5.2
@export var drag_area_vert_m2: float = 5.2
@export var skid_height_m: float = 0.0
@export var cockpit_seat_offset: Vector3 = Vector3(0.36, 1.56, -1.05)


func get_rotor_diameter_m() -> float:
	return rotor_radius_m * 2.0


func get_default_payload_mass_kg(fuel_fraction: float = 0.65) -> float:
	var pilot_kg := 85.0
	return mass_empty_kg + pilot_kg + fuel_capacity_kg * clampf(fuel_fraction, 0.0, 1.0)
