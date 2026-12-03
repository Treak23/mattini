class_name WindField
extends RefCounted
## Deterministic alpine wind field with ridge updrafts and leeward downdrafts (SPEC §5).

var base_wind_mps := Vector3(4.2, 0.0, -3.2)
var ridge_boost_altitude_m := 2400.0
var slope_sample_step_m := 12.0
var _terrain_sampler: Callable = Callable()


func set_terrain_sampler(sampler: Callable) -> void:
	_terrain_sampler = sampler


func sample_wind(world_pos: Vector3, time_s: float = 0.0) -> Vector3:
	var alt_factor := 1.0 + clampf((world_pos.y - 1600.0) / 2200.0, 0.0, 1.1)
	var wind := Vector3(base_wind_mps.x * alt_factor, 0.0, base_wind_mps.z * alt_factor)

	# High-altitude ridge crosswind strengthening above 2,400 m.
	if world_pos.y > ridge_boost_altitude_m:
		var ridge_t := clampf((world_pos.y - ridge_boost_altitude_m) / 1100.0, 0.0, 1.0)
		wind += Vector3(4.8 * ridge_t, 0.0, 2.2 * ridge_t)

	# Deterministic spatial gust wave (smooth, zero-mean).
	var gust_phase := world_pos.x * 0.011 + world_pos.z * 0.009 + time_s * 0.45
	wind.x += sin(gust_phase) * 0.9
	wind.z += cos(gust_phase * 0.83) * 0.8

	if _terrain_sampler.is_valid():
		var grad := _sample_terrain_gradient(world_pos.x, world_pos.z)
		var horiz := Vector2(wind.x, wind.z)
		var slope_dot := horiz.dot(grad)
		# Windward slope -> updraft (+y); leeward slope -> downdraft (-y) + curl.
		var vertical_deflection := clampf(slope_dot * 0.48, -6.5, 6.5)
		var agl := maxf(world_pos.y - _sample_height(world_pos.x, world_pos.z), 0.0)
		var decay := exp(-agl / 320.0)
		wind.y += vertical_deflection * decay
		if slope_dot < -0.5:
			var lee_turb := sin(world_pos.x * 0.04 + time_s * 1.9) * cos(world_pos.z * 0.04)
			wind.y += lee_turb * clampf((-slope_dot) * 0.2, 0.0, 2.0) * decay
	else:
		# Deterministic fallback ridge wave when no terrain sampler is attached.
		var ridge_wave := sin(world_pos.x * 0.008) * cos(world_pos.z * 0.008)
		wind.y += ridge_wave * 2.4 * clampf((world_pos.y - 1800.0) / 1500.0, 0.0, 1.0)

	return wind


func _sample_height(x: float, z: float) -> float:
	if _terrain_sampler.is_valid():
		return float(_terrain_sampler.call(x, z))
	return 1620.0


func _sample_terrain_gradient(x: float, z: float) -> Vector2:
	var d := slope_sample_step_m
	var hx1 := _sample_height(x + d, z)
	var hx0 := _sample_height(x - d, z)
	var hz1 := _sample_height(x, z + d)
	var hz0 := _sample_height(x, z - d)
	return Vector2((hx1 - hx0) / (2.0 * d), (hz1 - hz0) / (2.0 * d))
