class_name MunicipalityHelpers
extends RefCounted
## Pure helpers supporting tiled municipality manifests in main.gd while keeping main.gd compact.


## Parses the JSON manifest at [param path], returning an empty Dictionary on failure.
static func manifest_dict(path: String) -> Dictionary:
	var json := JSON.new()
	if (
		json.parse(FileAccess.get_file_as_string(path)) != OK
		or typeof(json.data) != TYPE_DICTIONARY
	):
		return {}
	return json.data


## True when [param path]'s manifest explicitly sets `"alpine": null`.
static func manifest_alpine_is_null(path: String) -> bool:
	var data := manifest_dict(path)
	return data.has("alpine") and data["alpine"] == null


## Formats one startup log line for a tiled or dual-tier block matching tools/export.sh step 6.
static func tiled_line(
	v: String,
	kind: String,
	area: String,
	valley_count: int,
	valley_step: float,
	outer_count: int,
	outer_step: float,
	fmt_number: Callable
) -> String:
	if valley_count > 0 and outer_count > 0:
		return (
			"mattini %s: %s %s loaded, %d tiles (%d valley at %s m, %d outer at %s m)"
			% [
				v,
				kind,
				area,
				valley_count + outer_count,
				valley_count,
				fmt_number.call(valley_step),
				outer_count,
				fmt_number.call(outer_step),
			]
		)
	var total := valley_count + outer_count
	var step := valley_step if valley_count > 0 else outer_step
	return (
		"mattini %s: %s %s loaded, %d tiles at %s m" % [v, kind, area, total, fmt_number.call(step)]
	)


## Picks the local (x, z) starting point for a tiled TerrainGrid: prefers areas.village centre
## when finite ground exists there, else valley_grid centre, else grid centre.
static func tiled_start_xz(
	grid: TerrainGrid, world: WorldConfig, manifest_path: String, ground_height: Callable
) -> Vector2:
	var x := grid.x_min + (grid.columns - 1) * grid.spacing_m / 2.0
	var z := grid.z_min + (grid.rows - 1) * grid.spacing_m / 2.0
	if world != null:
		var manifest := manifest_dict(manifest_path)
		var world_block: Variant = manifest.get("world")
		var areas: Variant = (
			world_block.get("areas") if typeof(world_block) == TYPE_DICTIONARY else null
		)
		if typeof(areas) == TYPE_DICTIONARY and typeof(areas.get("village")) == TYPE_DICTIONARY:
			var vbox: Dictionary = areas["village"]
			var ce := (float(vbox.get("e_min", 0.0)) + float(vbox.get("e_max", 0.0))) * 0.5
			var cn := (float(vbox.get("n_min", 0.0)) + float(vbox.get("n_max", 0.0))) * 0.5
			var v_local := world.to_local(ce, cn, world.height_offset)
			if is_finite(ground_height.call(v_local.x, v_local.z)):
				return Vector2(v_local.x, v_local.z)
	if grid.valley_grid != null:
		var vx := (
			grid.valley_grid.x_min
			+ (grid.valley_grid.columns - 1) * grid.valley_grid.spacing_m / 2.0
		)
		var vz := (
			grid.valley_grid.z_min + (grid.valley_grid.rows - 1) * grid.valley_grid.spacing_m / 2.0
		)
		if is_finite(ground_height.call(vx, vz)):
			return Vector2(vx, vz)
	return Vector2(x, z)


## Returns the Copernicus Sentinel-2 credit line for [param far], or "" when absent.
static func sentinel_credit_line(far: SurroundingsGrid) -> String:
	if far.sentinel_attribution.is_empty():
		return ""
	var s2_dataset: String = (
		far.sentinel_dataset
		if not far.sentinel_dataset.is_empty()
		else SurroundingsGrid.SENTINEL_DATASET
	)
	if not far.sentinel_edition.is_empty():
		return "%s %s, %s" % [s2_dataset, far.sentinel_edition, far.sentinel_attribution]
	return far.sentinel_attribution


## Prints all loaded subsystem startup lines in the deterministic order expected by export.sh.
static func print_startup_lines(
	v: String,
	grid: TerrainGrid,
	buildings: BuildingChunks,
	bridges: BridgeChunks,
	photo: PhotoGrid,
	surfaces: SurfaceGrid,
	roofs: BuildingRoofs,
	shadows: CaptureShadowGrid,
	far: SurroundingsGrid,
	alpine: AlpineGrid,
	fmt_number: Callable
) -> void:
	if grid != null:
		if grid.is_tiled():
			var vc := grid.valley_grid.tiles.size() if grid.valley_grid != null else 0
			var vs := grid.valley_grid.spacing_m if grid.valley_grid != null else 0.0
			print(
				tiled_line(
					v, "terrain", grid.area, vc, vs, grid.tiles.size(), grid.spacing_m, fmt_number
				)
			)
		else:
			print(
				(
					"mattini %s: terrain %s loaded, %d x %d vertices at %s m"
					% [v, grid.area, grid.columns, grid.rows, fmt_number.call(grid.spacing_m)]
				)
			)
	if buildings != null:
		var count := 0
		var triangles := 0
		for chunk: Dictionary in buildings.chunks:
			count += chunk["buildings"]
			triangles += chunk["indices"].size() / 3
		print(
			(
				"mattini %s: buildings %s loaded, %d buildings in %d chunks, %d triangles"
				% [v, buildings.area, count, buildings.chunks.size(), triangles]
			)
		)
	if bridges != null:
		var count := 0
		var triangles := 0
		for chunk: Dictionary in bridges.chunks:
			count += chunk["bridges"]
			triangles += chunk["indices"].size() / 3
		print(
			(
				"mattini %s: bridges %s loaded, %d bridges in %d chunks, %d triangles"
				% [v, bridges.area, count, bridges.chunks.size(), triangles]
			)
		)
	if photo != null:
		if photo.is_tiled:
			print(
				tiled_line(
					v,
					"photo",
					photo.area,
					photo.valley_tile_count,
					photo.valley_cell_m,
					photo.outer_tile_count,
					photo.outer_cell_m,
					fmt_number
				)
			)
		else:
			print(
				(
					"mattini %s: photo %s loaded, %d x %d texels at %s m"
					% [v, photo.area, photo.columns, photo.rows, fmt_number.call(photo.cell_m)]
				)
			)
	if surfaces != null:
		if surfaces.is_tiled:
			print(
				tiled_line(
					v,
					"surfaces",
					surfaces.area,
					surfaces.valley_tile_count,
					surfaces.valley_cell_m,
					surfaces.outer_tile_count,
					surfaces.outer_cell_m,
					fmt_number
				)
			)
		else:
			print(
				(
					"mattini %s: surfaces %s loaded, %d x %d cells at %s m"
					% [
						v,
						surfaces.area,
						surfaces.columns,
						surfaces.rows,
						fmt_number.call(surfaces.cell_m),
					]
				)
			)
	if roofs != null:
		var count := 0
		var coloured := 0
		for chunk: Dictionary in roofs.chunks:
			for building: Dictionary in chunk["buildings"]:
				count += 1
				if building["roof"] != null:
					coloured += 1
		print(
			(
				"mattini %s: roofs %s loaded, %d of %d buildings coloured"
				% [v, roofs.area, coloured, count]
			)
		)
	if shadows != null:
		if shadows.is_tiled:
			print(
				tiled_line(
					v,
					"shadows",
					shadows.area,
					shadows.valley_tile_count,
					shadows.valley_cell_m,
					shadows.outer_tile_count,
					shadows.outer_cell_m,
					fmt_number
				)
			)
		else:
			print(
				(
					"mattini %s: shadows %s loaded, %d x %d cells at %s m"
					% [
						v,
						shadows.area,
						shadows.columns,
						shadows.rows,
						fmt_number.call(shadows.cell_m)
					]
				)
			)
	for entry: Array in [["surroundings", far], ["alpine", alpine]]:
		var ring: Variant = entry[1]
		if ring != null:
			var heights := [ring.area, ring.columns, ring.rows, fmt_number.call(ring.spacing_m)]
			var colour := [
				ring.colour_columns, ring.colour_rows, fmt_number.call(ring.colour_cell_m)
			]
			print(
				(
					"mattini %s: %s %s loaded, %d x %d vertices at %s m, colour %d x %d at %s m"
					% ([v, entry[0]] + heights + colour)
				)
			)
