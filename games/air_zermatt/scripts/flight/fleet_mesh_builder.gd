class_name FleetMeshBuilder
extends RefCounted
## Flat-shaded M4 fleet aircraft mesh builder with standardized sockets (SPEC §3 & §10).
##
## Supports "lama", "h125", "h130", and "bell429". All brand strings, livery
## markings, and palette colors are read exclusively from BrandCatalog.

const SUPPORTED_AIRCRAFT := ["lama", "h125", "h130", "bell429"]

const SOCKET_LAYOUTS := {
	"lama": {
		"MainRotorSocket": Vector3(0.0, 2.52, 0.0),
		"TailRotorSocket": Vector3(-0.20, 1.38, 6.65),
		"BellyHookSocket": Vector3(0.0, 0.52, 0.0),
		"SideHoistSocket": Vector3(0.95, 1.38, -0.35),
		"CockpitInstrumentsSocket": Vector3(0.24, 1.14, -1.52),
		"BellyMirrorSocket": Vector3(0.50, 1.62, -1.42),
		"skid_x": 0.94, "skid_z_front": -1.95, "skid_z_rear": 1.35,
	},
	"h125": {
		"MainRotorSocket": Vector3(0.0, 2.55, 0.0),
		"TailRotorSocket": Vector3(-0.22, 1.38, 6.95),
		"BellyHookSocket": Vector3(0.0, 0.42, 0.0),
		"SideHoistSocket": Vector3(1.18, 1.50, -0.35),
		"CockpitInstrumentsSocket": Vector3(0.28, 1.20, -1.56),
		"BellyMirrorSocket": Vector3(0.58, 1.68, -1.48),
		"skid_x": 0.98, "skid_z_front": -2.05, "skid_z_rear": 1.42,
	},
	"h130": {
		"MainRotorSocket": Vector3(0.0, 2.60, 0.0),
		"TailRotorSocket": Vector3(0.0, 1.38, 6.48),
		"BellyHookSocket": Vector3(0.0, 0.42, 0.0),
		"SideHoistSocket": Vector3(1.22, 1.50, -0.35),
		"CockpitInstrumentsSocket": Vector3(-0.28, 1.22, -1.56),
		"BellyMirrorSocket": Vector3(-0.58, 1.68, -1.48),
		"skid_x": 1.08, "skid_z_front": -2.08, "skid_z_rear": 1.46,
	},
	"bell429": {
		"MainRotorSocket": Vector3(0.0, 2.74, 0.0),
		"TailRotorSocket": Vector3(-0.24, 1.62, 8.20),
		"BellyHookSocket": Vector3(0.0, 0.40, 0.0),
		"SideHoistSocket": Vector3(1.28, 1.56, -0.35),
		"CockpitInstrumentsSocket": Vector3(0.30, 1.28, -1.66),
		"BellyMirrorSocket": Vector3(0.62, 1.78, -1.56),
		"skid_x": 1.06, "skid_z_front": -2.25, "skid_z_rear": 1.65,
	},
}

const H130_SHELL := {
	"half_w": 1.02, "z_nose": -2.84, "z_aft": 1.76, "y_base": 0.68, "y_roof": 1.86,
	"door_z": -0.42, "door_len": 1.78, "roof_w": 0.88, "pillar_z": 0.26,
	"front_w": 0.68, "win_y0": 0.96, "win_y1": 1.74, "side_z0": -1.20, "side_z1": 0.26,
}

const BELL429_SHELL := {
	"half_w": 0.92, "z_nose": -3.02, "z_aft": 2.22, "y_base": 0.70, "y_roof": 1.94,
	"door_z": -0.35, "door_len": 2.05, "roof_w": 0.78, "pillar_z": 0.46,
	"front_w": 0.62, "win_y0": 1.00, "win_y1": 1.84, "side_z0": -1.22, "side_z1": 0.44,
}


static func resolve_aircraft_id(spec: HeliSpec) -> String:
	if spec == null or spec.id.is_empty():
		return "h125"
	var key := spec.id.strip_edges().to_lower()
	return key if key in SUPPORTED_AIRCRAFT else "h125"


static func load_spec_for_id(aircraft_id: String) -> HeliSpec:
	var key := aircraft_id.strip_edges().to_lower()
	var path := "res://data/helicopters/%s.tres" % key
	if ResourceLoader.exists(path):
		var loaded := ResourceLoader.load(path) as HeliSpec
		if loaded != null:
			return loaded
	var fb := "res://data/helicopters/h125.tres"
	if ResourceLoader.exists(fb):
		var h125_spec := ResourceLoader.load(fb) as HeliSpec
		if h125_spec != null:
			return h125_spec
	return HeliSpec.new()


static func get_socket_layout(aircraft_id: String, spec: HeliSpec = null) -> Dictionary:
	var key := aircraft_id.strip_edges().to_lower()
	if not SOCKET_LAYOUTS.has(key):
		key = "h125"
	var base: Dictionary = (SOCKET_LAYOUTS[key] as Dictionary).duplicate(true)
	var seat_src := spec if spec != null else load_spec_for_id(key)
	base["CockpitCameraSocket"] = seat_src.cockpit_seat_offset
	return base


static func ensure_standard_sockets(root: Node3D, spec: HeliSpec) -> void:
	var aircraft_id := resolve_aircraft_id(spec)
	var layout := get_socket_layout(aircraft_id, spec)
	for sock_name in [
		"MainRotorSocket", "TailRotorSocket", "BellyHookSocket", "SideHoistSocket",
		"CockpitCameraSocket", "CockpitInstrumentsSocket", "BellyMirrorSocket",
	]:
		var sock := H125MeshBuilder._ensure_pivot(root, sock_name, layout[sock_name] as Vector3)
		sock.position = layout[sock_name] as Vector3

	var skids_root := H125MeshBuilder._ensure_pivot(root, "SkidContactPoints", Vector3.ZERO)
	skids_root.position = Vector3.ZERO
	var sx: float = float(layout["skid_x"])
	var zf: float = float(layout["skid_z_front"])
	var zr: float = float(layout["skid_z_rear"])
	var pts := {
		"FrontLeft": Vector3(-sx, 0.0, zf), "FrontRight": Vector3(sx, 0.0, zf),
		"RearLeft": Vector3(-sx, 0.0, zr), "RearRight": Vector3(sx, 0.0, zr),
	}
	for pt_name in pts:
		var pt := H125MeshBuilder._ensure_pivot(skids_root, pt_name, pts[pt_name] as Vector3)
		pt.position = pts[pt_name] as Vector3


static func build_aircraft_visuals(
	root: Node3D, brand: BrandCatalog, spec: HeliSpec
) -> Dictionary:
	var use_brand := brand if brand != null else BrandCatalog.load_default()
	var use_spec := spec if spec != null else load_spec_for_id("h125")
	var aircraft_id := resolve_aircraft_id(use_spec)
	ensure_standard_sockets(root, use_spec)

	if aircraft_id == "h125":
		return H125MeshBuilder.build_h125_visuals(root, use_brand, use_spec)

	var main_socket := root.get_node("MainRotorSocket") as Node3D
	var tail_socket := root.get_node("TailRotorSocket") as Node3D

	var fuse_mesh: ArrayMesh
	var canopy_mesh: ArrayMesh
	var tail_mesh: ArrayMesh
	var tail_disc_mesh: ArrayMesh
	var swash_y := 2.38
	var light_pts := {}
	var decal_pts := {}
	var hoist_boom: Node3D = null

	match aircraft_id:
		"lama":
			fuse_mesh = _build_lama_fuselage_mesh(use_brand)
			canopy_mesh = _build_lama_canopy_mesh(use_brand)
			tail_mesh = H125MeshBuilder.build_tail_rotor_mesh(use_brand)
			tail_disc_mesh = H125MeshBuilder.build_tail_rotor_blur_disc_mesh(use_brand)
			swash_y = 2.34
			light_pts = {
				"spot": Vector3(0.0, 0.56, -1.78), "port": Vector3(-0.92, 1.36, 5.42),
				"stbd": Vector3(0.92, 1.36, 5.42), "tail": Vector3(0.0, 1.45, 6.66),
				"top": Vector3(0.0, 2.02, 6.45), "belly": Vector3(0.0, 0.54, 0.72),
			}
			decal_pts = {
				"company": Vector3(0.24, 1.34, 0.68), "reg": Vector3(0.24, 1.18, 0.68),
				"model": Vector3(0.56, 0.92, -0.58),
			}
		"h130":
			fuse_mesh = _build_h130_fuselage_mesh(use_brand)
			canopy_mesh = _build_monocoque_canopy(use_brand, H130_SHELL)
			tail_mesh = _build_fenestron_rotor_mesh(use_brand)
			tail_disc_mesh = _build_fenestron_blur_disc_mesh(use_brand)
			swash_y = 2.42
			light_pts = {
				"spot": Vector3(0.0, 0.44, -1.96), "port": Vector3(-1.14, 1.34, 5.15),
				"stbd": Vector3(1.14, 1.34, 5.15), "tail": Vector3(0.0, 1.38, 7.14),
				"top": Vector3(0.0, 2.74, 7.12), "belly": Vector3(0.0, 0.44, 0.95),
			}
			decal_pts = {
				"company": Vector3(0.36, 1.44, 2.65), "reg": Vector3(0.24, 1.38, 4.55),
				"model": Vector3(1.03, 1.02, -0.45),
			}
		"bell429":
			fuse_mesh = _build_bell429_fuselage_mesh(use_brand)
			canopy_mesh = _build_monocoque_canopy(use_brand, BELL429_SHELL)
			tail_mesh = _build_bell429_tail_rotor_mesh(use_brand)
			tail_disc_mesh = H125MeshBuilder.build_tail_rotor_blur_disc_mesh(use_brand)
			swash_y = 2.54
			hoist_boom = _build_retractable_hoist_boom(root, use_brand)
			light_pts = {
				"spot": Vector3(0.0, 0.44, -2.18), "port": Vector3(-1.24, 1.56, 5.65),
				"stbd": Vector3(1.24, 1.56, 5.65), "tail": Vector3(0.0, 1.54, 8.28),
				"top": Vector3(0.0, 2.94, 8.48), "belly": Vector3(0.0, 0.42, 1.10),
			}
			decal_pts = {
				"company": Vector3(0.38, 1.48, 3.10), "reg": Vector3(0.24, 1.44, 5.20),
				"model": Vector3(0.95, 1.06, -0.45),
			}

	var body_inst := H125MeshBuilder._ensure_mesh_instance(root, "FuselageMesh", fuse_mesh)
	body_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var canopy_inst := H125MeshBuilder._ensure_mesh_instance(root, "CanopyMesh", canopy_mesh)
	canopy_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var mr_mesh := H125MeshBuilder.build_main_rotor_mesh(use_brand, use_spec)
	var main_inst := H125MeshBuilder._ensure_mesh_instance(main_socket, "MainRotorBlades", mr_mesh)
	main_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var rdisc := H125MeshBuilder.build_rotor_disc_mesh(use_spec)
	var disc_inst := H125MeshBuilder._ensure_mesh_instance(main_socket, "MainRotorBlurDisc", rdisc)
	disc_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var tail_inst := H125MeshBuilder._ensure_mesh_instance(
		tail_socket, "TailRotorBlades", tail_mesh
	)
	tail_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var tail_disc_inst := H125MeshBuilder._ensure_mesh_instance(
		tail_socket, "TailRotorBlurDisc", tail_disc_mesh
	)
	tail_disc_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var visuals := {
		"fuselage": body_inst, "canopy": canopy_inst, "main_rotor": main_inst,
		"rotor_disc": disc_inst, "tail_rotor": tail_inst, "tail_rotor_disc": tail_disc_inst,
		"swashplate_upper": _build_swashplate_upper(root, use_brand, swash_y),
		"decals": _build_exterior_decals(root, use_brand, aircraft_id, decal_pts),
	}
	if hoist_boom != null:
		visuals["side_hoist_boom"] = hoist_boom
	visuals.merge(_build_cockpit_interior_and_controls(root, use_brand, use_spec, aircraft_id))
	visuals.merge(_build_exterior_lights(root, light_pts))
	return visuals


static func create_standalone_aircraft_node(
	aircraft_id: String, brand: BrandCatalog = null
) -> Node3D:
	var use_brand := brand if brand != null else BrandCatalog.load_default()
	var spec := load_spec_for_id(aircraft_id)
	var resolved_id := resolve_aircraft_id(spec)
	var node := Node3D.new()
	node.name = "FleetAircraft_%s" % resolved_id
	var visuals := build_aircraft_visuals(node, use_brand, spec)
	node.set_meta("aircraft_id", resolved_id)
	node.set_meta("spec", spec)
	node.set_meta("visuals", visuals)
	return node


static func _build_lama_fuselage_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	var red := brand.primary_red
	var white := brand.secondary_white
	var slate := brand.slate_dark
	var interior := Color(0.22, 0.24, 0.27, 1.0)
	var stainless := Color(0.74, 0.72, 0.68, 1.0)

	var tub_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 0.78, -2.02), 0.36, 0.08),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 0.74, -1.45), 0.62, 0.14),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 0.74, -0.35), 0.68, 0.14),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 0.86, 0.32), 0.60, 0.24),
	]
	var tub_cols := [
		[slate, red, red, red, red, red, red, slate],
		[interior, red, red, red, red, red, red, interior],
		[interior, red, white, red, red, white, red, interior],
	]
	H125MeshBuilder._add_lofted_rings(st, tub_rings, tub_cols, true, true)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 1.72, -0.95), Vector3(0.0, 1.74, 0.26),
		Vector2(0.86, 0.07), Vector2(0.98, 0.09), white
	)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_beam(st, Vector3(sx * 0.56, 0.84,
			-0.30), Vector3(sx * 0.48, 1.71, -0.22), 0.04, slate)
		H125MeshBuilder._add_beam(st, Vector3(sx * 0.58, 0.84,
			0.26), Vector3(sx * 0.48, 1.71, 0.24), 0.045, red)

	# Exposed fuel tank, open turbine deck, and rotor mast.
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.0, 1.18,
		0.28), Vector3(0.0, 1.24, 1.08), 0.30, 0.28, red)
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.0, 1.56,
		0.20), Vector3(0.0, 1.60, 1.12), 0.22, 0.20, white)
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.0, 1.62, 0.18),
		Vector3(0.0, 1.62, -0.02), 0.18, 0.14, slate)
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.0, 1.80,
		0.0), Vector3(0.0, 2.48, 0.0), 0.13, 0.09, slate)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_beam(st, Vector3(sx * 0.34, 1.38,
			0.30), Vector3(sx * 0.10, 2.26, 0.0), 0.032, slate)
		H125MeshBuilder._add_beam(st, Vector3(sx * 0.34, 1.38,
			-0.18), Vector3(sx * 0.10, 2.26, 0.0), 0.032, slate)

	# Open triangular lattice-truss tailboom.
	var boom_z := [1.05, 1.85, 2.65, 3.45, 4.25, 5.05, 5.85, 6.62]
	var boom_pts: Array[Array] = []
	for bi in boom_z.size():
		var t := float(bi) / float(boom_z.size() - 1)
		var w := lerpf(0.34, 0.10, t)
		var zp: float = boom_z[bi]
		boom_pts.append([
			Vector3(0.0, lerpf(1.48, 1.44, t), zp),
			Vector3(-w, lerpf(0.92, 1.24, t), zp),
			Vector3(w, lerpf(0.92, 1.24, t), zp),
		])
	for bi in boom_pts.size() - 1:
		var p0: Array = boom_pts[bi]
		var p1: Array = boom_pts[bi + 1]
		var sc := white if bi % 2 == 0 else red
		for ci in 3:
			H125MeshBuilder._add_beam(st, p0[ci] as Vector3, p1[ci] as Vector3, 0.032, sc)
			H125MeshBuilder._add_beam(st, p0[ci] as Vector3, p0[(ci + 1) % 3] as Vector3, 0.024, slate)
			H125MeshBuilder._add_beam(st, p0[ci] as Vector3, p1[(ci + 1) % 3] as Vector3, 0.020, sc)
	var last_b: Array = boom_pts[boom_pts.size() - 1]
	for ci in 3:
		H125MeshBuilder._add_beam(st, last_b[ci] as Vector3,
			last_b[(ci + 1) % 3] as Vector3, 0.024, slate)
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.0, 1.50, 1.05),
		Vector3(0.0, 1.45, 6.62), 0.036, 0.028, stainless)

	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 1.36, 5.18), Vector3(0.0, 1.36, 5.62),
		Vector2(1.86, 0.06), Vector2(1.74, 0.04), red
	)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_box(st, Vector3(sx * 0.90, 1.38, 5.40), Vector3(0.05, 0.24, 0.42), white)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 1.44, 6.45), Vector3(0.0, 1.98, 6.72),
		Vector2(0.08, 0.48), Vector2(0.06, 0.34), red
	)
	H125MeshBuilder._add_beam(st, Vector3(0.0, 1.24, 6.18), Vector3(0.0, 0.72, 6.56), 0.026, slate)

	# High-clearance arched skids.
	for sx in [-0.94, 0.94]:
		H125MeshBuilder._add_taper_tube_hex(st, Vector3(sx, 0.045, 1.38),
			Vector3(sx, 0.045, -1.98), 0.044, 0.044, slate)
		H125MeshBuilder._add_taper_tube_hex(st, Vector3(sx, 0.045, -1.96),
			Vector3(sx, 0.34, -2.32), 0.042, 0.032, slate)
		H125MeshBuilder._add_box(st, Vector3(sx, 0.025, 0.85), Vector3(0.34, 0.028, 0.76), slate)
	for cz in [-1.22, 0.30]:
		for s in [-1.0, 1.0]:
			var knee := Vector3(s * 0.80, 0.44, cz)
			H125MeshBuilder._add_taper_tube_hex(st, Vector3(s * 0.94, 0.05, cz), knee, 0.036, 0.034, slate)
			H125MeshBuilder._add_taper_tube_hex(st, knee, Vector3(s * 0.50, 0.68, cz), 0.034, 0.032, slate)

	var mesh := _commit_surface_mat(st, 0.46, 0.16)
	var st_ex := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_taper_tube_hex(st_ex, Vector3(0.0, 1.56, 1.12),
		Vector3(0.04, 1.62, 1.62), 0.145, 0.130, stainless)
	st_ex.generate_normals()
	st_ex.commit(mesh)
	mesh.surface_set_material(1, _make_vcol_mat(0.24, 0.88))
	return mesh


static func _build_lama_canopy_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	var glass := brand.canopy_tint
	var bubble_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.16, -2.26), 0.18, 0.18),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.20, -2.02), 0.46, 0.38),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.24, -1.56), 0.62, 0.48),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.24, -0.95), 0.64, 0.48),
	]
	var g_row := [glass, glass, glass, glass, glass, glass, glass, glass]
	H125MeshBuilder._add_lofted_rings(st, bubble_rings, [g_row, g_row, g_row], true, false)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_quad_outward(
			st, Vector3(sx * 0.64, 0.86, -0.95), Vector3(sx * 0.66, 0.86, -0.32),
			Vector3(sx * 0.54, 1.68, -0.32), Vector3(sx * 0.54, 1.68, -0.95),
			glass, Vector3(sx, 0.1, 0.0)
		)
	H125MeshBuilder._add_beam(st, Vector3(-0.56, 1.22, -1.86),
		Vector3(0.56, 1.22, -1.86), 0.022, brand.slate_dark)
	return _commit_surface_mat(st, 0.08, 0.10, true)


static func _build_h130_fuselage_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	var red := brand.primary_red
	var white := brand.secondary_white
	var slate := brand.slate_dark
	var stainless := Color(0.72, 0.70, 0.67, 1.0)
	_add_monocoque_cabin_shell(st, H130_SHELL, red, white, slate)

	var cowl_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.94, -0.68), 0.36, 0.12),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 2.02, -0.22), 0.54, 0.22),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 2.02, 0.54), 0.52, 0.22),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.94, 1.32), 0.36, 0.17),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.88, 1.70), 0.24, 0.13),
	]
	var w_row := [white, white, white, white, white, white, white, white]
	var cowl_cols := [
		[white, white, white, slate, slate, slate, white, white],
		w_row, w_row,
		[white, white, slate, slate, slate, slate, slate, white],
	]
	H125MeshBuilder._add_lofted_rings(st, cowl_rings, cowl_cols, false, false)
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.0, 2.10,
		0.0), Vector3(0.0, 2.54, 0.0), 0.19, 0.11, slate)

	var boom_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.32, 1.70), 0.45, 0.38),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.34, 3.40), 0.34, 0.30),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.36, 5.10), 0.24, 0.23),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.36, 5.88), 0.20, 0.20),
	]
	var boom_row := [white, white, red, red, red, red, red, white]
	H125MeshBuilder._add_lofted_rings(st, boom_rings, [boom_row, boom_row, boom_row], false, true)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 1.34, 4.92), Vector3(0.0, 1.34, 5.38),
		Vector2(2.26, 0.07), Vector2(2.04, 0.045), red
	)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_box(st, Vector3(sx * 1.11, 1.38, 5.15), Vector3(0.06, 0.24, 0.44), white)

	_build_fenestron_shroud(st, Vector3(0.0, 1.38, 6.48), 0.44, 0.64, 0.24, red, white, slate)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 1.98, 6.30), Vector3(0.0, 2.70, 7.12),
		Vector2(0.14, 0.72), Vector2(0.08, 0.44), white
	)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 0.86, 6.18), Vector3(0.0, 0.62, 6.62),
		Vector2(0.11, 0.54), Vector2(0.06, 0.28), red
	)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_star_motif(
			st, Vector3(sx * 0.072, 2.34, 6.72),
			Vector3(0.0, 0.0, -sx), Vector3(0.0, 1.0, 0.0), Vector3(sx, 0.0, 0.0), 0.22, red
		)
	_add_standard_skids(st, 1.08, -2.28, 1.60, slate, white)

	var mesh := _commit_surface_mat(st, 0.44, 0.14)
	var st_ex := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_taper_tube_hex(st_ex, Vector3(0.0, 1.88, 1.66),
		Vector3(0.06, 1.95, 2.08), 0.16, 0.14, stainless)
	st_ex.generate_normals()
	st_ex.commit(mesh)
	mesh.surface_set_material(1, _make_vcol_mat(0.24, 0.88))
	return mesh


static func _build_bell429_fuselage_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	var red := brand.primary_red
	var white := brand.secondary_white
	var slate := brand.slate_dark
	var stainless := Color(0.74, 0.72, 0.69, 1.0)
	_add_monocoque_cabin_shell(st, BELL429_SHELL, red, white, slate)

	var cowl_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 2.04, -0.78), 0.42, 0.14),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 2.14, -0.22), 0.64, 0.24),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 2.14, 0.72), 0.62, 0.24),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 2.02, 1.56), 0.46, 0.18),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.94, 1.98), 0.34, 0.14),
	]
	var w_row := [white, white, white, white, white, white, white, white]
	var cowl_cols := [
		[white, white, white, slate, slate, slate, white, white],
		w_row, w_row,
		[white, white, slate, slate, slate, slate, slate, white],
	]
	H125MeshBuilder._add_lofted_rings(st, cowl_rings, cowl_cols, false, false)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_taper_tube_hex(
			st, Vector3(sx * 0.34, 2.12, -0.66), Vector3(sx * 0.34, 2.12, -0.88),
			0.19, 0.16, slate
		)
		H125MeshBuilder._add_taper_box(
			st, Vector3(sx * 0.50, 2.10, -0.26), Vector3(sx * 0.52, 2.10, 0.66),
			Vector2(0.24, 0.24), Vector2(0.20, 0.20), white
		)
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.0, 2.24,
		0.0), Vector3(0.0, 2.68, 0.0), 0.21, 0.12, slate)

	var boom_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.38, 2.16), 0.40, 0.36),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.42, 4.10), 0.28, 0.28),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.48, 6.20), 0.18, 0.20),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, 1.54, 8.15), 0.12, 0.14),
	]
	var boom_row := [white, white, red, red, red, red, red, white]
	H125MeshBuilder._add_lofted_rings(st, boom_rings, [boom_row, boom_row, boom_row], false, true)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 1.48, 5.42), Vector3(0.0, 1.48, 5.92),
		Vector2(2.46, 0.08), Vector2(2.28, 0.05), red
	)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_taper_box(
			st, Vector3(sx * 1.22, 1.28, 5.56), Vector3(sx * 1.22, 1.88, 5.84),
			Vector2(0.07, 0.56), Vector2(0.06, 0.42), white
		)
		H125MeshBuilder._add_box(st, Vector3(sx * 1.24, 1.58, 5.70), Vector3(0.02, 0.28, 0.28), red)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 1.56, 7.65), Vector3(0.0, 2.86, 8.48),
		Vector2(0.14, 0.96), Vector2(0.09, 0.58), red
	)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 2.52, 8.28), Vector3(0.0, 2.90, 8.64),
		Vector2(0.10, 0.62), Vector2(0.08, 0.48), white
	)
	H125MeshBuilder._add_taper_box(
		st, Vector3(0.0, 1.30, 7.62), Vector3(0.0, 0.86, 8.06),
		Vector2(0.10, 0.62), Vector2(0.06, 0.32), red
	)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_star_motif(
			st, Vector3(sx * 0.075, 2.12, 8.02),
			Vector3(0.0, 0.0, -sx), Vector3(0.0, 1.0, 0.0), Vector3(sx, 0.0, 0.0), 0.26, white
		)
	_add_standard_skids(st, 1.06, -2.50, 1.82, slate, white)

	var mesh := _commit_surface_mat(st, 0.42, 0.16)
	var st_ex := H125MeshBuilder._begin_flat_st()
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_taper_tube_hex(
			st_ex, Vector3(sx * 0.24, 1.96, 1.88), Vector3(sx * 0.30, 2.02, 2.34),
			0.14, 0.12, stainless
		)
	st_ex.generate_normals()
	st_ex.commit(mesh)
	mesh.surface_set_material(1, _make_vcol_mat(0.24, 0.88))
	return mesh


static func _add_monocoque_cabin_shell(
	st: SurfaceTool, cfg: Dictionary, red: Color, white: Color, slate: Color
) -> void:
	var interior := Color(0.20, 0.22, 0.25, 1.0)
	var hw: float = float(cfg["half_w"])
	var zn: float = float(cfg["z_nose"])
	var za: float = float(cfg["z_aft"])
	var yb: float = float(cfg["y_base"])
	var yr: float = float(cfg["y_roof"])
	var rw: float = float(cfg["roof_w"])
	var dz: float = float(cfg["door_z"])
	var dl: float = float(cfg["door_len"])
	var pz: float = float(cfg["pillar_z"])

	var hull_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb + 0.12, zn), 0.16, 0.09),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb + 0.10, zn + 0.40), hw * 0.54, 0.18),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb + 0.06, -1.88), hw * 0.86, 0.23),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb, -1.08), hw, 0.23),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb, pz + 0.14), hw, 0.24),
	]
	var hull_cols := [
		[slate, red, red, red, red, red, red, slate],
		[slate, white, red, red, red, red, white, slate],
		[interior, red, red, red, red, red, red, interior],
		[interior, red, red, red, red, red, red, interior],
	]
	H125MeshBuilder._add_lofted_rings(st, hull_rings, hull_cols, true, true)
	H125MeshBuilder._add_star_motif(
		st, Vector3(0.0, yb + 0.13, zn - 0.02),
		Vector3(1.0, 0.0, 0.0), Vector3(0.0, 1.0, 0.0), Vector3(0.0, 0.0, -1.0), 0.11, white
	)

	var aft_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb + 0.52, pz + 0.08), hw, 0.65),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb + 0.58, lerpf(pz, za, 0.44)), hw * 0.86, 0.58),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb + 0.63, lerpf(pz, za, 0.76)), hw * 0.62, 0.48),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yb + 0.66, za), 0.42, 0.37),
	]
	var aft_row := [white, white, red, red, red, red, red, white]
	H125MeshBuilder._add_lofted_rings(st, aft_rings, [aft_row, aft_row, aft_row], true, false)

	var roof_rings := [
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yr - 0.06, -1.30), rw * 0.86, 0.08),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yr, -0.56), rw, 0.10),
		H125MeshBuilder._make_oct_ring(Vector3(0.0, yr, pz + 0.14), rw + 0.02, 0.10),
	]
	var roof_row := [white, white, white, white, interior, interior, white, white]
	H125MeshBuilder._add_lofted_rings(st, roof_rings, [roof_row, roof_row], true, true)

	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_box(st, Vector3(sx * (hw - 0.03),
			yb + 0.21, dz), Vector3(0.06, 0.44, dl), red)
		H125MeshBuilder._add_box(st, Vector3(sx * (hw - 0.02),
			yb + 0.39, dz), Vector3(0.055, 0.09, dl - 0.06), white)
		H125MeshBuilder._add_beam(
			st, Vector3(sx * (hw * 0.67), yb + 0.28, -1.90),
			Vector3(sx * (rw * 0.82), yr - 0.07, -1.30), 0.042, slate
		)
		H125MeshBuilder._add_beam(
			st, Vector3(sx * (hw * 0.95), yb + 0.28, pz),
			Vector3(sx * (rw * 0.98), yr - 0.04, pz), 0.052, slate
		)


static func _build_monocoque_canopy(brand: BrandCatalog, cfg: Dictionary) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	var glass := brand.canopy_tint
	var fw: float = float(cfg["front_w"])
	var hw: float = float(cfg["half_w"])
	var y0: float = float(cfg["win_y0"])
	var y1: float = float(cfg["win_y1"])
	var sz0: float = float(cfg["side_z0"])
	var sz1: float = float(cfg["side_z1"])

	H125MeshBuilder._add_quad_outward(
		st, Vector3(-fw, y0, -1.90), Vector3(fw, y0, -1.90),
		Vector3(fw + 0.04, y1, -1.30), Vector3(-(fw + 0.04), y1, -1.30),
		glass, Vector3(0.0, 0.45, -1.0)
	)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_quad_outward(
			st, Vector3(sx * fw, y0, -1.90), Vector3(sx * (hw * 0.88), y0, -1.58),
			Vector3(sx * (hw * 0.77), y1, -1.20), Vector3(sx * (fw + 0.04), y1, -1.30),
			glass, Vector3(sx * 0.65, 0.35, -0.75)
		)
		H125MeshBuilder._add_quad_outward(
			st, Vector3(sx * (hw * 0.88), y0 + 0.12, sz0),
			Vector3(sx * (hw * 0.96), y0 + 0.12, sz1),
			Vector3(sx * (hw * 0.86), y1, sz1),
			Vector3(sx * (hw * 0.77), y1, sz0),
			glass, Vector3(sx, 0.1, 0.0)
		)
	return _commit_surface_mat(st, 0.08, 0.10, true)


static func _build_bell429_tail_rotor_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_box(st, Vector3.ZERO, Vector3(0.14, 0.14, 0.14), brand.slate_dark)
	for i in 4:
		var angle := TAU * float(i) / 4.0
		var dir := Vector3(0.0, cos(angle), sin(angle))
		var perp := Vector3(0.0, -sin(angle), cos(angle))
		H125MeshBuilder._add_blade_segment(st, dir, perp, 0.08, 0.72,
			0.075, Vector3(0.022, 0.0, 0.0), brand.slate_dark)
		H125MeshBuilder._add_blade_segment(st, dir, perp, 0.72, 0.84,
			0.072, Vector3(0.020, 0.0, 0.0), brand.secondary_white)
		H125MeshBuilder._add_blade_segment(st, dir, perp, 0.84, 0.94,
			0.070, Vector3(0.018, 0.0, 0.0), brand.primary_red)
	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(1.0, 1.0, 1.0, 0.42)
	mat.roughness = 0.45
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func _build_fenestron_shroud(
	st: SurfaceTool, center: Vector3, r_in: float, r_out: float, width_x: float,
	red: Color, white: Color, slate: Color
) -> void:
	var segs := 12
	var hx := width_x * 0.5
	for i in segs:
		var a0 := TAU * float(i) / float(segs)
		var a1 := TAU * float(i + 1) / float(segs)
		var c0 := Vector3(0.0, cos(a0), sin(a0))
		var c1 := Vector3(0.0, cos(a1), sin(a1))
		var mid_dir := (c0 + c1) * 0.5
		var ring_col := white if (i < 4 or i > 9) else red
		H125MeshBuilder._add_quad_outward(
			st, center + Vector3(-hx, c0.y * r_out, c0.z * r_out),
			center + Vector3(hx, c0.y * r_out, c0.z * r_out),
			center + Vector3(hx, c1.y * r_out, c1.z * r_out),
			center + Vector3(-hx, c1.y * r_out, c1.z * r_out), ring_col, mid_dir
		)
		H125MeshBuilder._add_quad_outward(
			st, center + Vector3(-hx, c0.y * r_in, c0.z * r_in),
			center + Vector3(-hx, c1.y * r_in, c1.z * r_in),
			center + Vector3(hx, c1.y * r_in, c1.z * r_in),
			center + Vector3(hx, c0.y * r_in, c0.z * r_in), slate, -mid_dir
		)
		for sx in [-1.0, 1.0]:
			H125MeshBuilder._add_quad_outward(
				st, center + Vector3(sx * hx, c0.y * r_in, c0.z * r_in),
				center + Vector3(sx * hx, c0.y * r_out, c0.z * r_out),
				center + Vector3(sx * hx, c1.y * r_out, c1.z * r_out),
				center + Vector3(sx * hx, c1.y * r_in, c1.z * r_in),
				ring_col, Vector3(sx, 0.0, 0.0)
			)
	H125MeshBuilder._add_taper_tube_hex(
		st, center + Vector3(-hx * 0.9, 0.0, 0.0), center + Vector3(hx * 0.9, 0.0, 0.0),
		0.11, 0.11, slate
	)
	for si in 3:
		var ang := TAU * float(si) / 3.0 + 0.4
		H125MeshBuilder._add_beam(
			st, center + Vector3(hx * 0.45, 0.0, 0.0),
			center + Vector3(hx * 0.45, cos(ang) * r_in, sin(ang) * r_in), 0.025, slate
		)


static func _build_fenestron_rotor_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(-0.06, 0.0, 0.0),
		Vector3(0.06, 0.0, 0.0), 0.11, 0.11, brand.slate_dark)
	for i in 10:
		var angle := TAU * float(i) / 10.0 + sin(float(i) * 1.7) * 0.08
		var dir := Vector3(0.0, cos(angle), sin(angle))
		var perp := Vector3(0.0, -sin(angle), cos(angle))
		H125MeshBuilder._add_blade_segment(st, dir, perp, 0.11, 0.36,
			0.036, Vector3(0.018, 0.0, 0.0), brand.slate_dark)
		H125MeshBuilder._add_blade_segment(st, dir, perp, 0.36, 0.42,
			0.034, Vector3(0.016, 0.0, 0.0), brand.primary_red)
	return _commit_surface_mat(st, 0.42, 0.18)


static func _build_fenestron_blur_disc_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	var bands := [
		{"r0": 0.12, "r1": 0.35, "col": Color(0.68, 0.72, 0.78, 0.24)},
		{
			"r0": 0.35, "r1": 0.42,
			"col": Color(brand.primary_red.r, brand.primary_red.g, brand.primary_red.b, 0.38),
		},
	]
	for band in bands:
		var r0: float = band["r0"]
		var r1: float = band["r1"]
		var col: Color = band["col"]
		for i in 20:
			var a0 := TAU * float(i) / 20.0
			var a1 := TAU * float(i + 1) / 20.0
			H125MeshBuilder._add_quad_outward(
				st, Vector3(0.0, cos(a0) * r0, sin(a0) * r0),
				Vector3(0.0, cos(a0) * r1, sin(a0) * r1),
				Vector3(0.0, cos(a1) * r1, sin(a1) * r1),
				Vector3(0.0, cos(a1) * r0, sin(a1) * r0), col, Vector3.LEFT
			)
	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func _build_retractable_hoist_boom(root: Node3D, brand: BrandCatalog) -> Node3D:
	var boom := H125MeshBuilder._ensure_pivot(root, "SideHoistBoom", Vector3(0.84, 1.66, -0.35))
	var st := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_taper_tube_hex(st, Vector3.ZERO, Vector3(0.44,
		0.0, 0.0), 0.036, 0.030, brand.slate_dark)
	H125MeshBuilder._add_beam(st, Vector3(0.0, -0.28, 0.0),
		Vector3(0.36, -0.02, 0.0), 0.026, brand.slate_dark)
	H125MeshBuilder._add_box(st, Vector3(0.42, -0.04, 0.0),
		Vector3(0.22, 0.18, 0.26), brand.secondary_white)
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.44, -0.12, 0.0),
		Vector3(0.44, -0.20, 0.0), 0.038, 0.024, brand.primary_red)
	H125MeshBuilder._ensure_mesh_instance(boom, "SideHoistBoomMesh",
		H125MeshBuilder._commit_flat_mesh(st))
	return boom


static func _add_standard_skids(
	st: SurfaceTool, skid_x: float, z_front: float, z_rear: float, slate: Color, white: Color
) -> void:
	for sx in [-skid_x, skid_x]:
		H125MeshBuilder._add_taper_tube_hex(st, Vector3(sx, 0.048, z_rear),
			Vector3(sx, 0.048, z_front), 0.048, 0.048, slate)
		H125MeshBuilder._add_taper_tube_hex(
			st, Vector3(sx, 0.048, z_front + 0.02),
			Vector3(sx, 0.28, z_front - 0.34), 0.046, 0.036, slate
		)
		H125MeshBuilder._add_box(st, Vector3(sx, 0.025, z_rear - 0.55), Vector3(0.40, 0.032, 0.84), slate)
		H125MeshBuilder._add_box(st, Vector3(sx, 0.045, z_rear - 0.55), Vector3(0.34, 0.018, 0.10), white)
	for cz in [z_front * 0.52, z_rear * 0.55]:
		for s in [-1.0, 1.0]:
			var knee := Vector3(s * (skid_x * 0.88), 0.34, cz)
			H125MeshBuilder._add_taper_tube_hex(st, Vector3(s * skid_x, 0.06, cz), knee, 0.040, 0.038, slate)
			H125MeshBuilder._add_taper_tube_hex(st, knee, Vector3(s * (skid_x * 0.62),
				0.54, cz), 0.038, 0.036, slate)
		H125MeshBuilder._add_taper_tube_hex(
			st, Vector3(-skid_x * 0.62, 0.52, cz), Vector3(skid_x * 0.62, 0.52, cz),
			0.038, 0.038, slate
		)


static func _build_swashplate_upper(root: Node3D, brand: BrandCatalog, y_pos: float) -> Node3D:
	var swash := H125MeshBuilder._ensure_pivot(root, "SwashplateUpper", Vector3(0.0, y_pos, 0.0))
	swash.position = Vector3(0.0, y_pos, 0.0)
	var st := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_taper_tube_hex(st, Vector3(0.0, -0.02, 0.0), Vector3(0.0,
		0.03, 0.0), 0.24, 0.24, brand.secondary_white)
	H125MeshBuilder._ensure_mesh_instance(swash, "SwashplateMesh",
		H125MeshBuilder._commit_flat_mesh(st))
	return swash


static func _build_cockpit_interior_and_controls(
	root: Node3D, brand: BrandCatalog, spec: HeliSpec, aircraft_id: String
) -> Dictionary:
	var seat_x := spec.cockpit_seat_offset.x
	var floor_y := 0.72 if aircraft_id == "lama" else 0.58
	var int_mesh := _build_interior_static_mesh(brand, floor_y, seat_x)
	var interior_inst := H125MeshBuilder._ensure_mesh_instance(
		root, "CockpitInteriorMesh", int_mesh
	)
	interior_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var slate := brand.slate_dark
	var yellow := Color(0.95, 0.80, 0.12, 1.0)
	var col_side := -1.0 if seat_x >= 0.0 else 1.0

	var cyclic_pivot := H125MeshBuilder._ensure_pivot(
		root, "CyclicStickPivot", Vector3(seat_x, floor_y + 0.10, -1.38)
	)
	var st_cyc := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_taper_tube_hex(
		st_cyc, Vector3.ZERO, Vector3(0.0, 0.26, -0.06), 0.018, 0.016, slate
	)
	H125MeshBuilder._add_taper_tube_hex(
		st_cyc, Vector3(0.0, 0.26, -0.06), Vector3(0.0, 0.45, 0.02), 0.022, 0.026, slate
	)
	H125MeshBuilder._add_box(st_cyc, Vector3(0.0, 0.46, 0.02), Vector3(0.055, 0.045, 0.065), slate)
	H125MeshBuilder._add_box(
		st_cyc, Vector3(0.0, 0.485, 0.02), Vector3(0.020, 0.015, 0.020), brand.primary_red
	)
	H125MeshBuilder._ensure_mesh_instance(
		cyclic_pivot, "CyclicStickMesh", H125MeshBuilder._commit_flat_mesh(st_cyc)
	)

	var col_pivot := H125MeshBuilder._ensure_pivot(
		root, "CollectiveLeverPivot", Vector3(seat_x + col_side * 0.28, floor_y + 0.14, -1.04)
	)
	var st_col := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_taper_tube_hex(
		st_col, Vector3.ZERO, Vector3(0.0, 0.24, -0.32), 0.018, 0.018, slate
	)
	H125MeshBuilder._add_taper_tube_hex(
		st_col, Vector3(0.0, 0.24, -0.32), Vector3(0.0, 0.32, -0.44),
		0.028, 0.028, Color(0.18, 0.20, 0.24)
	)
	H125MeshBuilder._add_box(st_col, Vector3(0.0, 0.33, -0.47), Vector3(0.06, 0.04, 0.07), slate)
	H125MeshBuilder._ensure_mesh_instance(
		col_pivot, "CollectiveLeverMesh", H125MeshBuilder._commit_flat_mesh(st_col)
	)

	var pedal_l := H125MeshBuilder._ensure_pivot(
		root, "PedalLeftPivot", Vector3(seat_x - 0.12, floor_y + 0.08, -1.58)
	)
	var pedal_r := H125MeshBuilder._ensure_pivot(
		root, "PedalRightPivot", Vector3(seat_x + 0.12, floor_y + 0.08, -1.58)
	)
	for p_pivot in [pedal_l, pedal_r]:
		var st_p := H125MeshBuilder._begin_flat_st()
		H125MeshBuilder._add_box(st_p, Vector3(0.0, 0.04, 0.0), Vector3(0.09, 0.12, 0.025), slate)
		H125MeshBuilder._add_taper_tube_hex(
			st_p, Vector3(0.0, -0.04, 0.0), Vector3(0.0, 0.04, 0.0), 0.014, 0.014, slate
		)
		H125MeshBuilder._ensure_mesh_instance(
			p_pivot, "PedalMesh", H125MeshBuilder._commit_flat_mesh(st_p)
		)

	var brake_pivot := H125MeshBuilder._ensure_pivot(
		root, "RotorBrakePivot", Vector3(0.04, 1.66, -1.12)
	)
	var st_brk := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_taper_tube_hex(
		st_brk, Vector3.ZERO, Vector3(0.0, -0.08, -0.18), 0.015, 0.014, yellow
	)
	H125MeshBuilder._add_box(st_brk, Vector3(0.0, -0.09, -0.20), Vector3(0.04, 0.03, 0.05), yellow)
	H125MeshBuilder._ensure_mesh_instance(
		brake_pivot, "RotorBrakeMesh", H125MeshBuilder._commit_flat_mesh(st_brk)
	)
	return {
		"interior": interior_inst, "cyclic_pivot": cyclic_pivot, "collective_pivot": col_pivot,
		"pedal_left_pivot": pedal_l, "pedal_right_pivot": pedal_r,
		"rotor_brake_pivot": brake_pivot,
	}


static func _build_interior_static_mesh(
	brand: BrandCatalog, floor_y: float, seat_x: float
) -> ArrayMesh:
	var st := H125MeshBuilder._begin_flat_st()
	var interior := Color(0.20, 0.22, 0.25, 1.0)
	var seat_col := Color(0.16, 0.18, 0.21, 1.0)
	H125MeshBuilder._add_box(st, Vector3(0.0, floor_y, -0.85), Vector3(1.26, 0.06, 1.45), interior)
	H125MeshBuilder._add_box(st, Vector3(seat_x, floor_y + 0.22,
		-0.95), Vector3(0.42, 0.12, 0.42), seat_col)
	H125MeshBuilder._add_box(st, Vector3(seat_x, floor_y + 0.56,
		-0.76), Vector3(0.40, 0.58, 0.10), seat_col)
	H125MeshBuilder._add_box(st, Vector3(seat_x, floor_y + 0.90,
		-0.76), Vector3(0.22, 0.14, 0.09), seat_col)
	for sx in [-1.0, 1.0]:
		H125MeshBuilder._add_beam(
			st, Vector3(seat_x + sx * 0.10, floor_y + 0.80, -0.82),
			Vector3(seat_x + sx * 0.04, floor_y + 0.34, -0.84), 0.030, brand.primary_red
		)
	H125MeshBuilder._add_box(st, Vector3(seat_x, floor_y + 0.32,
		-0.85), Vector3(0.10, 0.07, 0.04), brand.secondary_white)
	H125MeshBuilder._add_taper_box(
		st, Vector3(seat_x * 0.65, floor_y + 0.02, -1.56),
		Vector3(seat_x * 0.65, floor_y + 0.60, -1.66),
		Vector2(0.34, 0.22), Vector2(0.42, 0.18), brand.slate_dark
	)
	return H125MeshBuilder._commit_flat_mesh(st)


static func _build_exterior_decals(
	root: Node3D, brand: BrandCatalog, aircraft_id: String, decal_pts: Dictionary
) -> Node3D:
	var decals := H125MeshBuilder._ensure_pivot(root, "ExteriorDecals", Vector3.ZERO)
	var company_lbl := brand.get_marking("company_upper", "")
	if company_lbl.is_empty():
		company_lbl = brand.company_name.to_upper()
	var reg_lbl := brand.get_registration(aircraft_id)
	var model_lbl := brand.get_aircraft_name(aircraft_id).to_upper()
	var comp_pos: Vector3 = decal_pts.get("company", Vector3(0.35, 1.44, 2.60))
	var reg_pos: Vector3 = decal_pts.get("reg", Vector3(0.22, 1.38, 4.75))
	var mod_pos: Vector3 = decal_pts.get("model", Vector3(0.85, 1.05, -0.45))

	for sx in [-1.0, 1.0]:
		var tag := "R" if sx > 0.0 else "L"
		var yaw := 90.0 if sx > 0.0 else -90.0
		H125MeshBuilder._ensure_decal_label(
			decals, "DecalCompany_%s" % tag, company_lbl,
			Vector3(sx * comp_pos.x, comp_pos.y, comp_pos.z),
			Vector3(0.0, yaw, 0.0), 52, brand.secondary_white
		)
		H125MeshBuilder._ensure_decal_label(
			decals, "DecalReg_%s" % tag, reg_lbl,
			Vector3(sx * reg_pos.x, reg_pos.y, reg_pos.z),
			Vector3(0.0, yaw, 0.0), 50, brand.secondary_white
		)
		H125MeshBuilder._ensure_decal_label(
			decals, "DecalModel_%s" % tag, model_lbl,
			Vector3(sx * mod_pos.x, mod_pos.y, mod_pos.z),
			Vector3(0.0, yaw, 0.0), 32, brand.slate_dark
		)
	return decals


static func _build_exterior_lights(root: Node3D, pts: Dictionary) -> Dictionary:
	var p_spot: Vector3 = pts.get("spot", Vector3(0.0, 0.44, -1.85))
	var p_port: Vector3 = pts.get("port", Vector3(-1.09, 1.38, 5.46))
	var p_stbd: Vector3 = pts.get("stbd", Vector3(1.09, 1.38, 5.46))
	var p_tail: Vector3 = pts.get("tail", Vector3(0.0, 1.38, 7.24))
	var p_top: Vector3 = pts.get("top", Vector3(0.0, 2.75, 7.82))
	var p_bel: Vector3 = pts.get("belly", Vector3(0.0, 0.44, 0.95))

	var spot := root.get_node_or_null("SearchlightSpot") as SpotLight3D
	if spot == null:
		spot = SpotLight3D.new()
		spot.name = "SearchlightSpot"
		spot.position = p_spot
		spot.rotation = Vector3(deg_to_rad(-58.0), 0.0, 0.0)
		spot.spot_range = 65.0
		spot.spot_angle = 26.0
		spot.spot_attenuation = 1.15
		spot.light_color = Color(0.95, 0.97, 1.0)
		spot.light_energy = 5.5
		spot.shadow_enabled = false
		spot.visible = false
		root.add_child(spot)

	var red_c := Color(1.0, 0.14, 0.12)
	var grn_c := Color(0.14, 0.98, 0.30)
	var tail_c := Color(0.96, 0.98, 1.0)
	var strb_c := Color(1.0, 0.20, 0.15)
	var b := H125MeshBuilder
	return {
		"searchlight_spot": spot,
		"searchlight_bulb": b._ensure_light_bulb(
			root, "SearchlightBulb", p_spot + Vector3(0.0, 0.01, 0.01),
			0.055, Color(0.95, 0.97, 1.0)
		),
		"nav_port": b._ensure_omni_light(root, "NavLightPort", p_port, red_c, 1.5, 0.03, 1.8),
		"nav_starboard": b._ensure_omni_light(
			root, "NavLightStarboard", p_stbd, grn_c, 1.5, 0.03, 1.8
		),
		"nav_port_bulb": b._ensure_light_bulb(root, "NavBulbPort", p_port, 0.026, red_c, true),
		"nav_starboard_bulb": b._ensure_light_bulb(
			root, "NavBulbStarboard", p_stbd, 0.026, grn_c, true
		),
		"nav_tail_bulb": b._ensure_light_bulb(root, "NavBulbTail", p_tail, 0.026, tail_c, true),
		"strobe_top": b._ensure_omni_light(root, "StrobeBeaconTop", p_top, strb_c, 14.0, 0.0),
		"strobe_top_bulb": b._ensure_light_bulb(root, "StrobeBulbTop", p_top, 0.042, strb_c, true),
		"strobe_belly": b._ensure_omni_light(root, "StrobeBeaconBelly", p_bel, strb_c, 12.0, 0.0),
		"strobe_belly_bulb": b._ensure_light_bulb(
			root, "StrobeBulbBelly", p_bel, 0.038, strb_c, true
		),
	}


static func _make_vcol_mat(
	roughness: float, metallic: float, is_glass: bool = false
) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = roughness
	mat.metallic = metallic
	if is_glass:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.cull_mode = BaseMaterial3D.CULL_BACK
	return mat


static func _commit_surface_mat(
	st: SurfaceTool, roughness: float, metallic: float, is_glass: bool = false
) -> ArrayMesh:
	st.generate_normals()
	var mesh := st.commit()
	mesh.surface_set_material(0, _make_vcol_mat(roughness, metallic, is_glass))
	return mesh
