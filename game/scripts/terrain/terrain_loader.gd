class_name TerrainLoader
extends RefCounted
## Builds Terrain3D terrain node(s) from a TerrainGrid (single, tiled, or dual-tier), every
## height on its own vertex (docs/SPEC.md §8, the terrain grid; brain.md H11 for each measured
## trap it steps around).
##
## Terrain3D's vertices sit at whole multiples of its vertex spacing, in regions 1024 m wide
## here. import_images puts an image's first pixel at the corner of the region that holds
## the position it is given, so the loader imports each occupied 1024 x 1024 m region
## individually (2048x2048 px at 0.5 m; 512x512 px at 2.0 m), skipping empty regions and
## never allocating a monolithic image across all regions (which would exceed Godot's
## Image::MAX_PIXELS = 268,435,456). Heights outside the grid or at NaN samples are 0.0,
## never NaN (Terrain3D turns NaN into 0 m, not a hole); the control map's hole bit is what
## hides them. Nothing is drawn outside the occupied regions (world background none) and
## there is no collision in M1.
##
## Given a PhotoGrid the terrain wears the aerial photo (terrain_photo.gdshader); without one
## it keeps M2's clay look. Given a SurfaceGrid and/or CaptureShadowGrid as well, the photo
## shader receives classes, flow, and capture-shadow lift uniforms.

const TERRAIN_NAME := "Terrain"
const VALLEY_TERRAIN_NAME := "TerrainValley"
const TIERED_NAME := "TerrainTiered"
const REGION_WIDTH_M := 1024.0
const MESH_LODS := 10
const MESH_SIZE := 64
## 10 clipmap LODs of size 64 reach 32,768 m at 0.5 m spacing (131,072 m at 2.0 m).
const VISIBILITY_END_M := 32768.0
## Overlap collar inside the valley perimeter where outer 2.0 m stays un-punched so clipmap
## LODs >= 4 m never open tears at stepped valley/outer boundaries.
const TERRAIN_OVERLAP_COLLAR_M := 128.0
## Vertical drop applied to strictly interior collar vertices so 0.5 m valley always renders
## above the un-punched outer collar without z-fighting while 0 m seam vertices stay exact.
const TERRAIN_OVERLAP_OFFSET_M := 2.0
const MAX_SINGLE_IMAGE_PIXELS := 16777216
const MAX_STRIP_PIXELS := 134217728
const CLAY_SHADER := "res://shaders/terrain_clay.gdshader"
const PHOTO_SHADER := "res://shaders/terrain_photo.gdshader"
const TEXTURES_DIR := "res://textures"
## The photo shader's CC0 texture uniforms and the Poly Haven files they take (each named in
## res://textures/LICENSE.txt, imported with mipmaps).
const SURFACE_TEXTURES := {
	"rock_albedo": "rock_face_03_diff_2k.jpg",
	"rock_normal": "rock_face_03_nor_gl_2k.jpg",
	"rock_roughness": "rock_face_03_rough_2k.jpg",
	"road_albedo": "worn_asphalt_diff_1k.jpg",
	"road_normal": "worn_asphalt_nor_gl_1k.jpg",
	"path_albedo": "rocky_trail_diff_1k.jpg",
	"path_normal": "rocky_trail_nor_gl_1k.jpg",
}
## The water's two generated normal maps: uniform and noise seed.
const WATER_NORMALS := {"water_normal_a": 1, "water_normal_b": 2}
const WATER_NORMAL_SIZE := 256
const WATER_BUMP_STRENGTH := 6.0
## The flow when a SurfaceGrid has no flow texture: one RGB8 texel, which the shader decodes as
## (rg · 255 − 128) / 127 · b = no drift.
const NO_FLOW := [128, 128, 0]


## Adds a Terrain3D node named "Terrain" to [param parent] (in the tree, with a camera in
## its viewport) and returns it with the grid's heights loaded. The parent must be in the
## tree: Terrain3D builds its material and data only on entering it. With [param photo] the
## terrain shows that photo, otherwise the clay look; with [param surfaces] too, the classes
## are drawn on the photo. With [param shadows] (and a photo) the photo is lifted inside the
## capture-shadow mask; without one the shader's mask is one texel of 0, no lift.
static func create(
	grid: TerrainGrid,
	parent: Node,
	photo: PhotoGrid = null,
	surfaces: SurfaceGrid = null,
	shadows: CaptureShadowGrid = null
) -> Terrain3D:
	return _create_tier(grid, parent, TERRAIN_NAME, photo, surfaces, shadows, null)


## Builds single- or dual-tier terrain under a new "TerrainTiered" Node3D added to
## [param parent]. When [param grid] carries a finer [member TerrainGrid.valley_grid] (or
## [param valley_override] is provided), creates "Terrain" (outer, keeping a 128 m overlap
## collar inside the valley perimeter lowered by 2 m and punching deeper interior vertices as
## holes to prevent both z-fighting and clipmap LOD tears) and "TerrainValley" (0.5 m valley).
static func create_tiered(
	grid: TerrainGrid,
	parent: Node,
	photo: PhotoGrid = null,
	surfaces: SurfaceGrid = null,
	shadows: CaptureShadowGrid = null,
	valley_override: TerrainGrid = null
) -> Node3D:
	var container := Node3D.new()
	container.name = TIERED_NAME
	parent.add_child(container)
	var valley: TerrainGrid = valley_override if valley_override != null else grid.valley_grid
	if valley != null:
		if grid != valley:
			_create_tier(grid, container, TERRAIN_NAME, photo, surfaces, shadows, valley)
		_create_tier(valley, container, VALLEY_TERRAIN_NAME, photo, surfaces, shadows, null)
	else:
		_create_tier(grid, container, TERRAIN_NAME, photo, surfaces, shadows, null)
	return container


## Local terrain height at ([param x], [param z]) from a Terrain3D node or a "TerrainTiered"
## parent holding "TerrainValley" and "Terrain", preferring finite valley 0.5 m over outer
## 2.0 m and returning NAN outside valid non-hole cells.
static func height_at(terrain_or_root: Node, x: float, z: float) -> float:
	if terrain_or_root == null:
		return NAN
	if terrain_or_root is Terrain3D:
		return _terrain3d_height_at(terrain_or_root as Terrain3D, x, z)
	var valley_node := terrain_or_root.get_node_or_null(VALLEY_TERRAIN_NAME)
	if valley_node is Terrain3D:
		var vh := _terrain3d_height_at(valley_node as Terrain3D, x, z)
		if is_finite(vh):
			return vh
	var outer_node := terrain_or_root.get_node_or_null(TERRAIN_NAME)
	if outer_node is Terrain3D:
		return _terrain3d_height_at(outer_node as Terrain3D, x, z)
	return NAN


static func _terrain3d_height_at(terrain: Terrain3D, x: float, z: float) -> float:
	var s := terrain.vertex_spacing
	if s <= 0.0:
		return NAN
	var u := x / s
	var v := z / s
	var cx := floori(u)
	var cz := floori(v)
	var fx := u - float(cx)
	var fz := v - float(cz)
	var eps := 1e-5
	var x_indices := [cx] if fx < eps else ([cx + 1] if fx > 1.0 - eps else [cx, cx + 1])
	var z_indices := [cz] if fz < eps else ([cz + 1] if fz > 1.0 - eps else [cz, cz + 1])
	for iz: int in z_indices:
		for ix: int in x_indices:
			var p := Vector3(float(ix) * s, 0.0, float(iz) * s)
			if not terrain.data.has_regionp(p) or terrain.data.get_control_hole(p):
				return NAN
	var h := terrain.data.get_height(Vector3(x, 0.0, z))
	return h if is_finite(h) else NAN


static func _create_tier(
	grid: TerrainGrid,
	parent: Node,
	node_name: String,
	photo: PhotoGrid,
	surfaces: SurfaceGrid,
	shadows: CaptureShadowGrid,
	mask_grid: TerrainGrid
) -> Terrain3D:
	var terrain := Terrain3D.new()
	terrain.name = node_name
	# Before entering the tree: made in code, it prints ERROR lines on entering unless
	# free_editor_textures is off; vertex_spacing is honoured here (region_size and
	# collision_mode are not, so they come after).
	terrain.free_editor_textures = false
	terrain.vertex_spacing = grid.spacing_m
	terrain.mesh_lods = MESH_LODS
	terrain.mesh_size = MESH_SIZE
	parent.add_child(terrain)
	terrain.collision_mode = Terrain3DCollision.DISABLED
	var region_vertices := int(REGION_WIDTH_M / grid.spacing_m)
	terrain.change_region_size(region_vertices)
	# The material exists only once the node is in the tree.
	var material := terrain.material
	material.world_background = Terrain3DMaterial.NONE
	material.show_checkered = false
	# The shader first: Terrain3D drops a parameter set before the shader declares it (H25).
	material.shader_override = load(CLAY_SHADER if photo == null else PHOTO_SHADER)
	material.shader_override_enabled = true
	material.set_shader_param("height_offset_m", grid.height_offset_m)
	material.set_shader_param("grid_rect", _grid_rect(grid))
	if photo != null:
		if photo.is_tiled:
			_apply_shader_params(material, photo.shader_params())
		else:
			material.set_shader_param("photo", photo.texture)
			material.set_shader_param("photo_rect", photo.rect())
		_set_capture_shadow(material, shadows)
		if surfaces != null:
			_set_surfaces(material, surfaces)
	_import(terrain, grid, region_vertices, mask_grid)
	return terrain


static func _apply_shader_params(material: Terrain3DMaterial, params: Dictionary) -> void:
	for param_name: String in params:
		material.set_shader_param(param_name, params[param_name])


## Local (x_min, z_min, width_m, depth_m) rectangle of [param grid]'s valid vertices.
static func _grid_rect(grid: TerrainGrid) -> Vector4:
	return Vector4(
		grid.x_min,
		grid.z_min,
		(grid.columns - 1) * grid.spacing_m,
		(grid.rows - 1) * grid.spacing_m
	)


## Hands the photo shader the capture-shadow mask and its own rectangle, or with no mask one
## 1 × 1 L8 texel of 0 (no lift; every sampler the shader declares is set) and the rectangle
## (0, 0, 1, 1).
static func _set_capture_shadow(material: Terrain3DMaterial, shadows: CaptureShadowGrid) -> void:
	if shadows != null and shadows.is_tiled:
		_apply_shader_params(material, shadows.shader_params())
		return
	if shadows != null:
		material.set_shader_param("capture_shadow", shadows.texture)
		material.set_shader_param("capture_shadow_rect", shadows.rect())
		return
	var image := Image.create_from_data(1, 1, false, Image.FORMAT_L8, PackedByteArray([0]))
	material.set_shader_param("capture_shadow", ImageTexture.create_from_image(image))
	material.set_shader_param("capture_shadow_rect", Vector4(0.0, 0.0, 1.0, 1.0))


## Hands the photo shader the classes, their own rectangle (not the photo's), the flow (placed by
## the same rectangle), the CC0 textures and the water's generated normal maps.
## Every sampler the shader declares is set: an unset one draws Godot's default texture,
## silently.
static func _set_surfaces(material: Terrain3DMaterial, surfaces: SurfaceGrid) -> void:
	if surfaces.is_tiled:
		_apply_shader_params(material, surfaces.shader_params())
	else:
		material.set_shader_param("surfaces", surfaces.texture)
		material.set_shader_param("surfaces_rect", surfaces.rect())
		var flow: ImageTexture = surfaces.flow_texture
		material.set_shader_param("water_flow", flow if flow != null else _no_flow())
	for uniform: String in SURFACE_TEXTURES:
		material.set_shader_param(uniform, load(TEXTURES_DIR.path_join(SURFACE_TEXTURES[uniform])))
	for uniform: String in WATER_NORMALS:
		material.set_shader_param(uniform, _water_normal(WATER_NORMALS[uniform]))


## A 1 × 1 RGB8 texture of NO_FLOW: the flow where there is none.
static func _no_flow() -> ImageTexture:
	var image := Image.create_from_data(1, 1, false, Image.FORMAT_RGB8, PackedByteArray(NO_FLOW))
	return ImageTexture.create_from_image(image)


## A seamless 256 × 256 normal map of smooth simplex noise (3 octaves), made in memory: the
## water's ripples need no file.
static func _water_normal(noise_seed: int) -> NoiseTexture2D:
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.seed = noise_seed
	noise.fractal_octaves = 3
	var texture := NoiseTexture2D.new()
	texture.noise = noise
	texture.width = WATER_NORMAL_SIZE
	texture.height = WATER_NORMAL_SIZE
	texture.seamless = true
	texture.as_normal_map = true
	texture.bump_strength = WATER_BUMP_STRENGTH
	return texture


## Imports the grid per occupied 1024 x 1024 m region, skipping empty regions and never
## allocating an image across the full bounding box (avoids Godot Image::MAX_PIXELS).
static func _import(
	terrain: Terrain3D, grid: TerrainGrid, region_vertices: int, mask_grid: TerrainGrid = null
) -> void:
	var hole := Color(Terrain3DUtil.as_float(Terrain3DUtil.enc_hole(true)), 0.0, 0.0, 1.0)
	if grid.is_tiled():
		_import_tiled(terrain, grid, region_vertices, hole, mask_grid)
	else:
		_import_monolithic(terrain, grid, region_vertices, hole, mask_grid)


static func _import_monolithic(
	terrain: Terrain3D, grid: TerrainGrid, region_vertices: int, hole: Color, mask_grid: TerrainGrid
) -> void:
	var s := grid.spacing_m
	var x_max := grid.x_min + (grid.columns - 1) * s
	var z_max := grid.z_min + (grid.rows - 1) * s
	var first := Vector2i(floori(grid.x_min / REGION_WIDTH_M), floori(grid.z_min / REGION_WIDTH_M))
	var last := Vector2i(floori(x_max / REGION_WIDTH_M), floori(z_max / REGION_WIDTH_M))
	var check_nan := grid.has_holes
	if not check_nan and grid.heights.size() <= MAX_SINGLE_IMAGE_PIXELS:
		check_nan = TerrainGrid._scan_has_nan(grid.heights)
	var whole_img: Image = null
	var height_bytes: PackedByteArray
	if grid.columns * grid.rows <= MAX_SINGLE_IMAGE_PIXELS:
		whole_img = Image.create_from_data(
			grid.columns, grid.rows, false, Image.FORMAT_RF, grid.heights.to_byte_array()
		)
	else:
		height_bytes = grid.heights.to_byte_array()

	for rz in range(first.y, last.y + 1):
		var region_z0 := rz * REGION_WIDTH_M
		var gz0 := roundi((grid.z_min - region_z0) / s)
		var dst_r0 := maxi(0, gz0)
		var dst_r1 := mini(region_vertices, gz0 + grid.rows)
		if dst_r0 >= dst_r1:
			continue
		var copy_h := dst_r1 - dst_r0
		var src_r0 := dst_r0 - gz0
		var strip_img := _monolithic_strip(whole_img, height_bytes, grid.columns, src_r0, copy_h)
		for rx in range(first.x, last.x + 1):
			var region_x0 := rx * REGION_WIDTH_M
			var gx0 := roundi((grid.x_min - region_x0) / s)
			var dst_c0 := maxi(0, gx0)
			var dst_c1 := mini(region_vertices, gx0 + grid.columns)
			if dst_c0 >= dst_c1:
				continue
			var copy_w := dst_c1 - dst_c0
			var src_c0 := dst_c0 - gx0
			var region_height := Image.create_empty(
				region_vertices, region_vertices, false, Image.FORMAT_RF
			)
			var region_control := Image.create_empty(
				region_vertices, region_vertices, false, Image.FORMAT_RF
			)
			region_control.fill(hole)
			if strip_img != null:
				var strip_r := src_r0 if whole_img != null else 0
				region_height.blit_rect(
					strip_img, Rect2i(src_c0, strip_r, copy_w, copy_h), Vector2i(dst_c0, dst_r0)
				)
			else:
				var sub := _slice_sub_image(
					height_bytes, grid.columns, src_c0, src_r0, copy_w, copy_h
				)
				region_height.blit_rect(sub, Rect2i(0, 0, copy_w, copy_h), Vector2i(dst_c0, dst_r0))
			region_control.fill_rect(
				Rect2i(dst_c0, dst_r0, copy_w, copy_h), Color(0.0, 0.0, 0.0, 1.0)
			)
			var any_valid := true
			if check_nan:
				any_valid = _apply_nan_holes(
					region_height,
					region_control,
					grid.heights,
					grid.columns,
					src_c0,
					src_r0,
					dst_c0,
					dst_r0,
					copy_w,
					copy_h,
					hole
				)
			if mask_grid != null:
				any_valid = _punch_mask_holes(
					region_height,
					region_control,
					region_x0,
					region_z0,
					s,
					region_vertices,
					mask_grid,
					hole,
					any_valid
				)
			if any_valid:
				terrain.data.import_images(
					[region_height, region_control, null],
					Vector3(region_x0, 0.0, region_z0),
					0.0,
					1.0
				)


static func _monolithic_strip(
	whole_img: Image, height_bytes: PackedByteArray, cols: int, src_r0: int, copy_h: int
) -> Image:
	if whole_img != null:
		return whole_img
	if cols * copy_h <= MAX_STRIP_PIXELS:
		var start_byte := src_r0 * cols * 4
		var end_byte := (src_r0 + copy_h) * cols * 4
		return Image.create_from_data(
			cols, copy_h, false, Image.FORMAT_RF, height_bytes.slice(start_byte, end_byte)
		)
	return null


static func _slice_sub_image(
	height_bytes: PackedByteArray, cols: int, src_c0: int, src_r0: int, copy_w: int, copy_h: int
) -> Image:
	var sub_bytes := PackedByteArray()
	sub_bytes.resize(copy_w * copy_h * 4)
	var row_bytes := copy_w * 4
	for r in copy_h:
		var src_off := ((src_r0 + r) * cols + src_c0) * 4
		var row_slice := height_bytes.slice(src_off, src_off + row_bytes)
		var dst_off := r * row_bytes
		for b in row_bytes:
			sub_bytes[dst_off + b] = row_slice[b]
	return Image.create_from_data(copy_w, copy_h, false, Image.FORMAT_RF, sub_bytes)


static func _import_tiled(
	terrain: Terrain3D, grid: TerrainGrid, region_vertices: int, hole: Color, mask_grid: TerrainGrid
) -> void:
	var s := grid.spacing_m
	var regions := {}
	for tile: TerrainGrid.TerrainTile in grid.tiles:
		var tx_max := tile.x_min + (tile.columns - 1) * s
		var tz_max := tile.z_min + (tile.rows - 1) * s
		var t_first := Vector2i(
			floori(tile.x_min / REGION_WIDTH_M), floori(tile.z_min / REGION_WIDTH_M)
		)
		var t_last := Vector2i(floori(tx_max / REGION_WIDTH_M), floori(tz_max / REGION_WIDTH_M))
		for rz in range(t_first.y, t_last.y + 1):
			for rx in range(t_first.x, t_last.x + 1):
				var key := Vector2i(rx, rz)
				if not regions.has(key):
					regions[key] = []
				(regions[key] as Array).append(tile)

	if mask_grid != null:
		if mask_grid.is_tiled():
			for mtile: TerrainGrid.TerrainTile in mask_grid.tiles:
				_add_mask_regions(
					regions,
					mtile.x_min,
					mtile.z_min,
					mtile.x_min + (mtile.columns - 1) * mtile.spacing_m,
					mtile.z_min + (mtile.rows - 1) * mtile.spacing_m
				)
		else:
			_add_mask_regions(
				regions,
				mask_grid.x_min,
				mask_grid.z_min,
				mask_grid.x_min + (mask_grid.columns - 1) * mask_grid.spacing_m,
				mask_grid.z_min + (mask_grid.rows - 1) * mask_grid.spacing_m
			)

	var keys := regions.keys()
	keys.sort_custom(
		func(a: Vector2i, b: Vector2i) -> bool: return a.y < b.y or (a.y == b.y and a.x < b.x)
	)
	var tile_images := {}
	var default_color := Image.create_empty(
		region_vertices, region_vertices, false, Image.FORMAT_RGBA8
	)
	default_color.fill(Color(1.0, 1.0, 1.0, 1.0))
	var added := 0
	for key: Vector2i in keys:
		var region_x0 := key.x * REGION_WIDTH_M
		var region_z0 := key.y * REGION_WIDTH_M
		var region_height := Image.create_empty(
			region_vertices, region_vertices, false, Image.FORMAT_RF
		)
		var region_control := Image.create_empty(
			region_vertices, region_vertices, false, Image.FORMAT_RF
		)
		region_control.fill(hole)
		var any_valid := false
		for tile: TerrainGrid.TerrainTile in regions[key]:
			var tile_valid := _blit_tile_into_region(
				tile,
				tile_images,
				region_height,
				region_control,
				region_x0,
				region_z0,
				region_vertices,
				hole
			)
			if tile_valid:
				any_valid = true
		if mask_grid != null:
			any_valid = _punch_mask_holes(
				region_height,
				region_control,
				region_x0,
				region_z0,
				s,
				region_vertices,
				mask_grid,
				hole,
				any_valid
			)
		if any_valid:
			# Batch region registration before a single update_maps(): per-region import_images()
			# reallocates Texture2DArray layers O(N^2) times in one frame, exhausting GPU VRAM.
			var region := Terrain3DRegion.new()
			region.set_region_size(region_vertices)
			region.set_vertex_spacing(s)
			region.set_location(key)
			region.set_height_map(region_height)
			region.set_control_map(region_control)
			region.set_color_map(default_color)
			region.sanitize_maps()
			region.set_modified(true)
			terrain.data.add_region(region, false)
			added += 1
	tile_images.clear()
	if added > 0:
		terrain.data.update_maps(Terrain3DRegion.TYPE_MAX, true, false)
		terrain.data.calc_height_range(true)


static func _blit_tile_into_region(
	tile: TerrainGrid.TerrainTile,
	tile_images: Dictionary,
	region_height: Image,
	region_control: Image,
	region_x0: float,
	region_z0: float,
	region_vertices: int,
	hole: Color
) -> bool:
	var s := tile.spacing_m
	var gx0 := roundi((tile.x_min - region_x0) / s)
	var gz0 := roundi((tile.z_min - region_z0) / s)
	var dst_c0 := maxi(0, gx0)
	var dst_c1 := mini(region_vertices, gx0 + tile.columns)
	var dst_r0 := maxi(0, gz0)
	var dst_r1 := mini(region_vertices, gz0 + tile.rows)
	if dst_c0 >= dst_c1 or dst_r0 >= dst_r1:
		return false
	var copy_w := dst_c1 - dst_c0
	var copy_h := dst_r1 - dst_r0
	var src_c0 := dst_c0 - gx0
	var src_r0 := dst_r0 - gz0
	var tile_img: Image = tile_images.get(tile)
	if tile_img == null:
		tile_img = Image.create_from_data(
			tile.columns, tile.rows, false, Image.FORMAT_RF, tile.heights.to_byte_array()
		)
		tile_images[tile] = tile_img
	region_height.blit_rect(
		tile_img, Rect2i(src_c0, src_r0, copy_w, copy_h), Vector2i(dst_c0, dst_r0)
	)
	region_control.fill_rect(Rect2i(dst_c0, dst_r0, copy_w, copy_h), Color(0.0, 0.0, 0.0, 1.0))
	if not tile.has_holes:
		return true
	return _apply_nan_holes(
		region_height,
		region_control,
		tile.heights,
		tile.columns,
		src_c0,
		src_r0,
		dst_c0,
		dst_r0,
		copy_w,
		copy_h,
		hole
	)


static func _apply_nan_holes(
	region_height: Image,
	region_control: Image,
	data: PackedFloat32Array,
	src_cols: int,
	src_c0: int,
	src_r0: int,
	dst_c0: int,
	dst_r0: int,
	copy_w: int,
	copy_h: int,
	hole: Color
) -> bool:
	var valid_count := 0
	for r in copy_h:
		var src_row := (src_r0 + r) * src_cols + src_c0
		for c in copy_w:
			var h := data[src_row + c]
			if is_finite(h):
				valid_count += 1
			else:
				region_height.set_pixel(dst_c0 + c, dst_r0 + r, Color(0.0, 0.0, 0.0, 1.0))
				region_control.set_pixel(dst_c0 + c, dst_r0 + r, hole)
	return valid_count > 0


static func _add_mask_regions(
	regions: Dictionary, x0: float, z0: float, x1: float, z1: float
) -> void:
	var r_first := Vector2i(floori(x0 / REGION_WIDTH_M), floori(z0 / REGION_WIDTH_M))
	var r_last := Vector2i(floori(x1 / REGION_WIDTH_M), floori(z1 / REGION_WIDTH_M))
	for rz in range(r_first.y, r_last.y + 1):
		for rx in range(r_first.x, r_last.x + 1):
			var key := Vector2i(rx, rz)
			if not regions.has(key):
				regions[key] = []


static func _punch_mask_holes(
	region_height: Image,
	region_control: Image,
	region_x0: float,
	region_z0: float,
	s: float,
	region_vertices: int,
	mask_grid: TerrainGrid,
	hole: Color,
	had_outer_valid: bool = true
) -> bool:
	var mask_x_max := mask_grid.x_min + (mask_grid.columns - 1) * mask_grid.spacing_m
	var mask_z_max := mask_grid.z_min + (mask_grid.rows - 1) * mask_grid.spacing_m
	var reg_x_max := region_x0 + (region_vertices - 1) * s
	var reg_z_max := region_z0 + (region_vertices - 1) * s
	var tol := mask_grid.spacing_m * TerrainGrid.LINE_TOLERANCE
	if (
		reg_x_max < mask_grid.x_min - tol
		or region_x0 > mask_x_max + tol
		or reg_z_max < mask_grid.z_min - tol
		or region_z0 > mask_z_max + tol
	):
		return had_outer_valid
	var overlapping_tiles: Array[TerrainGrid.TerrainTile] = []
	if mask_grid.is_tiled():
		overlapping_tiles = _overlapping_mask_tiles(
			mask_grid, region_x0, region_z0, reg_x_max, reg_z_max, tol
		)
		if overlapping_tiles.is_empty():
			return had_outer_valid

	var pad := floori(TERRAIN_OVERLAP_COLLAR_M / s)
	var grid_w := region_vertices + 2 * pad
	var grid_h := region_vertices + 2 * pad
	var pad_x0 := region_x0 - float(pad) * s
	var pad_z0 := region_z0 - float(pad) * s
	var is_int := _build_mask_interior_grid(mask_grid, pad_x0, pad_z0, s, grid_w, grid_h)
	var near_boundary := _compute_near_boundary(is_int, grid_w, grid_h, region_vertices, pad)

	var solid := Color(0.0, 0.0, 0.0, 1.0)
	var any_valid := false
	for r in region_vertices:
		var vz := region_z0 + float(r) * s
		var row_off := r * region_vertices
		var pad_row_off := (r + pad) * grid_w + pad
		for c in region_vertices:
			var was_solid := region_control.get_pixel(c, r).r == 0.0
			if is_int[pad_row_off + c] == 0:
				if was_solid:
					any_valid = true
				else:
					var mh := _sample_mask_height(
						mask_grid, overlapping_tiles, region_x0 + float(c) * s, vz
					)
					if is_finite(mh):
						region_height.set_pixel(c, r, Color(mh, 0.0, 0.0, 1.0))
						region_control.set_pixel(c, r, solid)
						any_valid = true
			elif near_boundary[row_off + c] != 0:
				if was_solid:
					var h := region_height.get_pixel(c, r).r - TERRAIN_OVERLAP_OFFSET_M
					region_height.set_pixel(c, r, Color(h, 0.0, 0.0, 1.0))
					any_valid = true
				else:
					var mh := _sample_mask_height(
						mask_grid, overlapping_tiles, region_x0 + float(c) * s, vz
					)
					if is_finite(mh):
						region_height.set_pixel(
							c, r, Color(mh - TERRAIN_OVERLAP_OFFSET_M, 0.0, 0.0, 1.0)
						)
						region_control.set_pixel(c, r, solid)
						any_valid = true
			elif was_solid:
				region_height.set_pixel(c, r, Color(0.0, 0.0, 0.0, 1.0))
				region_control.set_pixel(c, r, hole)
	return any_valid


static func _overlapping_mask_tiles(
	mask_grid: TerrainGrid, x0: float, z0: float, x1: float, z1: float, tol: float
) -> Array[TerrainGrid.TerrainTile]:
	var result: Array[TerrainGrid.TerrainTile] = []
	for tile: TerrainGrid.TerrainTile in mask_grid.tiles:
		var tx1 := tile.x_min + (tile.columns - 1) * tile.spacing_m
		var tz1 := tile.z_min + (tile.rows - 1) * tile.spacing_m
		if (
			x1 >= tile.x_min - tol
			and x0 <= tx1 + tol
			and z1 >= tile.z_min - tol
			and z0 <= tz1 + tol
		):
			result.append(tile)
	return result


static func _sample_mask_height(
	mask_grid: TerrainGrid, overlapping_tiles: Array[TerrainGrid.TerrainTile], vx: float, vz: float
) -> float:
	if not mask_grid.is_tiled():
		return mask_grid.height_at(vx, vz)
	for tile: TerrainGrid.TerrainTile in overlapping_tiles:
		if tile.covers_point(vx, vz):
			var h := tile.height_at(vx, vz)
			if is_finite(h):
				return h
	return NAN


static func _build_mask_interior_grid(
	mask_grid: TerrainGrid, pad_x0: float, pad_z0: float, s: float, grid_w: int, grid_h: int
) -> PackedByteArray:
	var grid := PackedByteArray()
	grid.resize(grid_w * grid_h)
	grid.fill(0)
	if mask_grid.has_holes:
		var mask_x_max := mask_grid.x_min + (mask_grid.columns - 1) * mask_grid.spacing_m
		var mask_z_max := mask_grid.z_min + (mask_grid.rows - 1) * mask_grid.spacing_m
		var c0 := maxi(0, floori((mask_grid.x_min - pad_x0) / s) + 1)
		var c1 := mini(grid_w - 1, ceili((mask_x_max - pad_x0) / s) - 1)
		var r0 := maxi(0, floori((mask_grid.z_min - pad_z0) / s) + 1)
		var r1 := mini(grid_h - 1, ceili((mask_z_max - pad_z0) / s) - 1)
		for gr in range(r0, r1 + 1):
			var vz := pad_z0 + float(gr) * s
			var row_off := gr * grid_w
			for gc in range(c0, c1 + 1):
				var vx := pad_x0 + float(gc) * s
				if mask_grid.is_interior(vx, vz):
					grid[row_off + gc] = 1
		return grid

	var eps := mask_grid.spacing_m * 0.5
	var tol := mask_grid.spacing_m * TerrainGrid.LINE_TOLERANCE
	var pad_x_max := pad_x0 + float(grid_w - 1) * s
	var pad_z_max := pad_z0 + float(grid_h - 1) * s
	var rects: Array = []
	if mask_grid.is_tiled():
		for tile: TerrainGrid.TerrainTile in mask_grid.tiles:
			var tx1 := tile.x_min + (tile.columns - 1) * tile.spacing_m
			var tz1 := tile.z_min + (tile.rows - 1) * tile.spacing_m
			if (
				tx1 + eps + tol >= pad_x0
				and tile.x_min - eps - tol <= pad_x_max
				and tz1 + eps + tol >= pad_z0
				and tile.z_min - eps - tol <= pad_z_max
			):
				rects.append([tile.x_min, tx1, tile.z_min, tz1])
	else:
		(
			rects
			. append(
				[
					mask_grid.x_min,
					mask_grid.x_min + (mask_grid.columns - 1) * mask_grid.spacing_m,
					mask_grid.z_min,
					mask_grid.z_min + (mask_grid.rows - 1) * mask_grid.spacing_m,
				]
			)
		)
	for box: Array in rects:
		_mark_rect_quadrants(
			grid, grid_w, grid_h, pad_x0, pad_z0, s, box[0], box[1], box[2], box[3], eps, tol
		)
	for idx in grid.size():
		grid[idx] = 1 if grid[idx] == 15 else 0
	return grid


static func _mark_rect_quadrants(
	quad_mask: PackedByteArray,
	grid_w: int,
	grid_h: int,
	pad_x0: float,
	pad_z0: float,
	s: float,
	tx0: float,
	tx1: float,
	tz0: float,
	tz1: float,
	eps: float,
	tol: float
) -> void:
	var c_neg_0 := maxi(0, ceili((tx0 - tol + eps - pad_x0) / s))
	var c_neg_1 := mini(grid_w - 1, floori((tx1 + tol + eps - pad_x0) / s))
	var c_pos_0 := maxi(0, ceili((tx0 - tol - eps - pad_x0) / s))
	var c_pos_1 := mini(grid_w - 1, floori((tx1 + tol - eps - pad_x0) / s))
	var r_neg_0 := maxi(0, ceili((tz0 - tol + eps - pad_z0) / s))
	var r_neg_1 := mini(grid_h - 1, floori((tz1 + tol + eps - pad_z0) / s))
	var r_pos_0 := maxi(0, ceili((tz0 - tol - eps - pad_z0) / s))
	var r_pos_1 := mini(grid_h - 1, floori((tz1 + tol - eps - pad_z0) / s))
	var has_c_neg := c_neg_0 <= c_neg_1
	var has_c_pos := c_pos_0 <= c_pos_1
	var has_r_neg := r_neg_0 <= r_neg_1
	var has_r_pos := r_pos_0 <= r_pos_1
	if (not has_c_neg and not has_c_pos) or (not has_r_neg and not has_r_pos):
		return
	var c_all_0 := (
		mini(c_neg_0, c_pos_0) if (has_c_neg and has_c_pos) else (c_neg_0 if has_c_neg else c_pos_0)
	)
	var c_all_1 := (
		maxi(c_neg_1, c_pos_1) if (has_c_neg and has_c_pos) else (c_neg_1 if has_c_neg else c_pos_1)
	)
	var c_both_0 := maxi(c_neg_0, c_pos_0) if (has_c_neg and has_c_pos) else c_all_0
	var c_both_1 := mini(c_neg_1, c_pos_1) if (has_c_neg and has_c_pos) else c_all_0 - 1
	var r_all_0 := (
		mini(r_neg_0, r_pos_0) if (has_r_neg and has_r_pos) else (r_neg_0 if has_r_neg else r_pos_0)
	)
	var r_all_1 := (
		maxi(r_neg_1, r_pos_1) if (has_r_neg and has_r_pos) else (r_neg_1 if has_r_neg else r_pos_1)
	)
	for gr in range(r_all_0, r_all_1 + 1):
		var in_r_neg := has_r_neg and gr >= r_neg_0 and gr <= r_neg_1
		var in_r_pos := has_r_pos and gr >= r_pos_0 and gr <= r_pos_1
		if not in_r_neg and not in_r_pos:
			continue
		var r_mask := (3 if in_r_neg else 0) | (12 if in_r_pos else 0)
		var row_off := gr * grid_w
		for gc in range(c_all_0, c_both_0):
			var c_mask := (
				(5 if (has_c_neg and gc >= c_neg_0 and gc <= c_neg_1) else 0)
				| (10 if (has_c_pos and gc >= c_pos_0 and gc <= c_pos_1) else 0)
			)
			quad_mask[row_off + gc] |= (r_mask & c_mask)
		if c_both_0 <= c_both_1:
			if r_mask == 15:
				for gc in range(c_both_0, c_both_1 + 1):
					quad_mask[row_off + gc] = 15
			else:
				for gc in range(c_both_0, c_both_1 + 1):
					quad_mask[row_off + gc] |= r_mask
		for gc in range(maxi(c_both_0, c_both_1 + 1), c_all_1 + 1):
			var c_mask := (
				(5 if (has_c_neg and gc >= c_neg_0 and gc <= c_neg_1) else 0)
				| (10 if (has_c_pos and gc >= c_pos_0 and gc <= c_pos_1) else 0)
			)
			quad_mask[row_off + gc] |= (r_mask & c_mask)


static func _compute_near_boundary(
	is_int: PackedByteArray, grid_w: int, grid_h: int, region_vertices: int, pad: int
) -> PackedByteArray:
	var win := 2 * pad + 1
	var row_has_zero := PackedByteArray()
	row_has_zero.resize(grid_h * region_vertices)
	for gr in grid_h:
		var row_off := gr * grid_w
		var out_off := gr * region_vertices
		var zero_count := 0
		for k in win:
			if is_int[row_off + k] == 0:
				zero_count += 1
		row_has_zero[out_off] = 1 if zero_count > 0 else 0
		for c in range(1, region_vertices):
			if is_int[row_off + c - 1] == 0:
				zero_count -= 1
			if is_int[row_off + c + win - 1] == 0:
				zero_count += 1
			row_has_zero[out_off + c] = 1 if zero_count > 0 else 0

	var near_boundary := PackedByteArray()
	near_boundary.resize(region_vertices * region_vertices)
	var col_sums := PackedInt32Array()
	col_sums.resize(region_vertices)
	col_sums.fill(0)
	for k in win:
		var k_off := k * region_vertices
		for c in region_vertices:
			col_sums[c] += row_has_zero[k_off + c]
	for c in region_vertices:
		near_boundary[c] = 1 if col_sums[c] > 0 else 0
	for r in range(1, region_vertices):
		var rem_off := (r - 1) * region_vertices
		var add_off := (r + win - 1) * region_vertices
		var dst_off := r * region_vertices
		for c in region_vertices:
			col_sums[c] += row_has_zero[add_off + c] - row_has_zero[rem_off + c]
			near_boundary[dst_off + c] = 1 if col_sums[c] > 0 else 0
	return near_boundary
