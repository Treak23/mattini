class_name SurroundingsLoader
extends RefCounted
## Builds the far terrain and alpine ring from a SurroundingsGrid or AlpineGrid (docs/SPEC.md §8;
## briefs v0.6.0-08, v0.7.0-06): a Node3D ("Surroundings" or "Alpine") with one MeshInstance3D
## per chunk of CHUNK_SQUARES × CHUNK_SQUARES (or ALPINE_CHUNK_SQUARES × ALPINE_CHUNK_SQUARES)
## grid squares and a double-sided skirt along the edge of the cut. Everything is built at load on
## the main thread, from index arrays.
##
## Vertex (c, r) stands at (x_min + c·s, height, z_min + r·s): x_min and z_min come from the
## WorldConfig (the grid read them through it, in 64 bits), c·s and r·s are added here in
## GDScript's 64-bit float and narrowed once more; y is the grid's local height. Only finite
## vertices are built, and a square with a NaN corner (the cut, where the near terrain is) has
## no triangle. Front faces are clockwise seen from above (brain.md H16): with a the north-west,
## b the north-east, c the south-west and d the south-east corner of a square, (a, b, c) and
## (b, d, c) (SurroundingsGrid.SQUARE_TRIANGLES, the one convention this mesh and
## SurroundingsGrid.height_at / AlpineGrid.height_at, the camera's floor over them, use). A
## vertex's normal is (−dh/dx, 1, −dh/dz) normalised, by central differences of the whole grid
## (one-sided where a neighbour lies outside the box or is NaN), so a vertex that two chunks
## share has one normal; its UV is (c / (columns − 1), r / (rows − 1)), so the box's edges are
## the colour texture's edges (u east, v south).
##
## The skirt is a vertical quad of two triangles hung SKIRT_DEPTH_M down from each grid edge
## between a drawn square and an undrawn one (plus the outer drawn perimeter when
## [param outer_perimeter] is true, as for the alpine ring): seen from inside the cut or across
## the outer ring boundary it covers the crack where one mesh lies above the other. Each quad
## has its own four vertices, normals horizontal across the segment facing outward from the drawn
## square, and the UVs of the grid vertex above them. It is drawn from both sides, with a
## material of its own.

const CHUNK_SQUARES := 80
const ALPINE_CHUNK_SQUARES := 160
const SKIRT_DEPTH_M := 100.0
const ROOT_NAME := "Surroundings"
const ALPINE_ROOT_NAME := "Alpine"
const SKIRT_NAME := "Skirt"
const SHADER_PATH := "res://shaders/surroundings.gdshader"
const SKIRT_SHADER_PATH := "res://shaders/surroundings_skirt.gdshader"
const SHADOW_LIFT := 3.0
const CUT_EDGE_TOLERANCE_M := 0.02
const ROCK_TEXTURES := {
	"rock_albedo": "res://textures/rock_face_03_diff_2k.jpg",
	"rock_normal": "res://textures/rock_face_03_nor_gl_2k.jpg",
	"rock_roughness": "res://textures/rock_face_03_rough_2k.jpg",
}


## Local height of [param grid] under local ([param x], [param z]), or NaN inside the cut or
## outside the grid.
static func height_at(grid: SurroundingsGrid, x: float, z: float) -> float:
	if grid == null:
		return NAN
	return grid.height_at(x, z)


## Builds the far terrain of [param grid] under a new "Surroundings" Node3D, adds it to
## [param parent] and returns it. With [param alpine] null, keeps 2-arg StandardMaterial3D
## shading unless [param grid] carries its own shadows_texture (municipality mode); when
## [param alpine] is given, cuts alpine's box out of a duplicate of grid's heights (leaving
## [param grid] untouched) and shades both chunks and skirt with the far shaders.
static func create(grid: SurroundingsGrid, parent: Node, alpine: AlpineGrid = null) -> Node3D:
	if alpine == null:
		var plain_ring := _Ring.from_grid(grid, grid.heights)
		if grid.shadows_texture != null:
			return _build_ring(
				plain_ring,
				parent,
				ROOT_NAME,
				CHUNK_SQUARES,
				_shader_material(
					grid.colour_texture, grid.shadows_texture, grid.shadows_rect(), false
				),
				_shader_material(
					grid.colour_texture, grid.shadows_texture, grid.shadows_rect(), true
				)
			)
		return _build_ring(
			plain_ring,
			parent,
			ROOT_NAME,
			CHUNK_SQUARES,
			_material(grid, BaseMaterial3D.CULL_BACK),
			_material(grid, BaseMaterial3D.CULL_DISABLED)
		)
	var cut_bounds := _alpine_bounds(alpine)
	var ring := _Ring.from_grid(grid, _cut_heights(grid, cut_bounds))
	return _build_ring(
		ring,
		parent,
		ROOT_NAME,
		CHUNK_SQUARES,
		_shader_material(grid.colour_texture, alpine.shadows_texture, alpine.shadows_rect(), false),
		_shader_material(grid.colour_texture, alpine.shadows_texture, alpine.shadows_rect(), true),
		cut_bounds
	)


## Builds the 10 m alpine ring of [param alpine] under a new "Alpine" Node3D, adds it to
## [param parent] and returns it, shaded with surroundings.gdshader and
## surroundings_skirt.gdshader, with both inner cut and outer perimeter skirts.
static func create_alpine(alpine: AlpineGrid, parent: Node) -> Node3D:
	var ring := _Ring.from_alpine(alpine)
	return _build_ring(
		ring,
		parent,
		ALPINE_ROOT_NAME,
		ALPINE_CHUNK_SQUARES,
		_shader_material(
			alpine.colour_texture, alpine.shadows_texture, alpine.shadows_rect(), false
		),
		_shader_material(
			alpine.colour_texture, alpine.shadows_texture, alpine.shadows_rect(), true
		),
		{},
		true
	)


static func _build_ring(
	ring: _Ring,
	parent: Node,
	root_name: String,
	chunk_squares: int,
	chunk_material: Material,
	skirt_material: Material,
	cut_bounds := {},
	outer_perimeter := false
) -> Node3D:
	var root := Node3D.new()
	root.name = root_name
	var drawn := _drawn_squares(ring, cut_bounds)
	var normals := _normals(ring)
	var square_columns := ring.columns - 1
	var square_rows := ring.rows - 1
	for j in ceili(float(square_rows) / chunk_squares):
		for i in ceili(float(square_columns) / chunk_squares):
			var mesh := _chunk_mesh(ring, drawn, normals, i, j, chunk_squares)
			if mesh == null:
				continue
			mesh.surface_set_material(0, chunk_material)
			var chunk := MeshInstance3D.new()
			chunk.name = "Chunk_%d_%d" % [i, j]
			chunk.mesh = mesh
			chunk.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			root.add_child(chunk)
	var skirt_mesh := _skirt_mesh(ring, drawn, outer_perimeter)
	if skirt_mesh != null:
		skirt_mesh.surface_set_material(0, skirt_material)
		var skirt := MeshInstance3D.new()
		skirt.name = SKIRT_NAME
		skirt.mesh = skirt_mesh
		skirt.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(skirt)
	parent.add_child(root)
	return root


static func _alpine_bounds(alpine: AlpineGrid) -> Dictionary:
	var width := (alpine.columns - 1) * alpine.spacing_m
	var depth := (alpine.rows - 1) * alpine.spacing_m
	return {
		"x_min": alpine.x_min,
		"x_max": alpine.x_min + width,
		"z_min": alpine.z_min,
		"z_max": alpine.z_min + depth,
	}


static func _cut_heights(grid: SurroundingsGrid, bounds: Dictionary) -> PackedFloat32Array:
	var cut := grid.heights.duplicate()
	var x_lo: float = bounds["x_min"] + CUT_EDGE_TOLERANCE_M
	var x_hi: float = bounds["x_max"] - CUT_EDGE_TOLERANCE_M
	var z_lo: float = bounds["z_min"] + CUT_EDGE_TOLERANCE_M
	var z_hi: float = bounds["z_max"] - CUT_EDGE_TOLERANCE_M
	var s := grid.spacing_m
	var columns := grid.columns
	var inside_columns := PackedByteArray()
	inside_columns.resize(columns)
	for c in columns:
		var x := grid.x_min + c * s
		inside_columns[c] = 1 if x > x_lo and x < x_hi else 0
	for r in grid.rows:
		var z := grid.z_min + r * s
		if not (z > z_lo and z < z_hi):
			continue
		var row_start := r * columns
		for c in columns:
			if inside_columns[c] == 1:
				cut[row_start + c] = NAN
	return cut


## One byte per square, row-major over (columns − 1) × (rows − 1): 1 where the square's four
## corners are finite (and its centre does not lie strictly inside [param cut_bounds] or a
## cut-out tile of [member _Ring.source_grid]), 0 otherwise.
static func _drawn_squares(ring: _Ring, cut_bounds := {}) -> PackedByteArray:
	var heights := ring.heights
	var columns := ring.columns
	var square_columns := columns - 1
	var has_cut := (
		not cut_bounds.is_empty()
		and float(cut_bounds["x_max"]) > float(cut_bounds["x_min"])
		and float(cut_bounds["z_max"]) > float(cut_bounds["z_min"])
	)
	var has_tile_cut := ring.source_grid != null and not ring.source_grid.cut_tiles.is_empty()
	var x_lo: float = cut_bounds.get("x_min", 0.0) + CUT_EDGE_TOLERANCE_M
	var x_hi: float = cut_bounds.get("x_max", 0.0) - CUT_EDGE_TOLERANCE_M
	var z_lo: float = cut_bounds.get("z_min", 0.0) + CUT_EDGE_TOLERANCE_M
	var z_hi: float = cut_bounds.get("z_max", 0.0) - CUT_EDGE_TOLERANCE_M
	var s := ring.spacing_m
	var drawn := PackedByteArray()
	drawn.resize(square_columns * (ring.rows - 1))
	for r in ring.rows - 1:
		var z_mid := ring.z_min + (r + 0.5) * s
		var row_in_cut := has_cut and z_mid > z_lo and z_mid < z_hi
		var north := r * columns
		var south := north + columns
		var row := r * square_columns
		for c in square_columns:
			if row_in_cut or has_tile_cut:
				var x_mid := ring.x_min + (c + 0.5) * s
				if row_in_cut and x_mid > x_lo and x_mid < x_hi:
					continue
				if has_tile_cut and ring.source_grid.is_local_in_cut_tiles(x_mid, z_mid):
					continue
			if (
				not is_nan(heights[north + c])
				and not is_nan(heights[north + c + 1])
				and not is_nan(heights[south + c])
				and not is_nan(heights[south + c + 1])
			):
				drawn[row + c] = 1
	return drawn


## The normal of every vertex of the whole grid, (0, 0, 0) at a NaN one: (−dh/dx, 1, −dh/dz)
## normalised, dh/dx along +x (east, column + 1) and dh/dz along +z (south, row + 1), by central
## differences, (h[c + 1] − h[c − 1]) / 2s, or one-sided, (h[c + 1] − h[c]) / s or
## (h[c] − h[c − 1]) / s, where the neighbour lies outside the box or is NaN.
static func _normals(ring: _Ring) -> PackedVector3Array:
	var heights := ring.heights
	var columns := ring.columns
	var rows := ring.rows
	var s := ring.spacing_m
	var normals := PackedVector3Array()
	normals.resize(columns * rows)
	for r in rows:
		for c in columns:
			var at := r * columns + c
			var h := heights[at]
			if is_nan(h):
				continue
			var west := heights[at - 1] if c > 0 else NAN
			var east := heights[at + 1] if c < columns - 1 else NAN
			var north := heights[at - columns] if r > 0 else NAN
			var south := heights[at + columns] if r < rows - 1 else NAN
			var slope_x := 0.0
			if not is_nan(west):
				slope_x = (east - west) / (2.0 * s) if not is_nan(east) else (h - west) / s
			elif not is_nan(east):
				slope_x = (east - h) / s
			var slope_z := 0.0
			if not is_nan(north):
				slope_z = (south - north) / (2.0 * s) if not is_nan(south) else (h - north) / s
			elif not is_nan(south):
				slope_z = (south - h) / s
			var inverse_length := 1.0 / sqrt(slope_x * slope_x + 1.0 + slope_z * slope_z)
			normals[at] = Vector3(
				-slope_x * inverse_length, inverse_length, -slope_z * inverse_length
			)
	return normals


## The one StandardMaterial3D a part of the far terrain draws with without alpine (design §3):
## the colour as the albedo texture (read as sRGB), mipmaps and anisotropy, rough, not metallic,
## no specular, opaque, lit per pixel, the scene's fog applied (it is the aerial perspective). Only
## [param cull_mode] differs between the chunks' and the skirt's.
static func _material(
	grid: SurroundingsGrid, cull_mode: BaseMaterial3D.CullMode
) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_texture = grid.colour_texture
	material.albedo_color = Color.WHITE
	material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	material.roughness = 1.0
	material.metallic = 0.0
	material.specular_mode = BaseMaterial3D.SPECULAR_DISABLED
	material.cull_mode = cull_mode
	material.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
	material.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	material.disable_fog = false
	return material


static func _shader_material(
	colour_texture: Texture2D, shadows_texture: Texture2D, shadows_rect: Vector4, is_skirt: bool
) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = load(SKIRT_SHADER_PATH if is_skirt else SHADER_PATH)
	material.set_shader_parameter("albedo_texture", colour_texture)
	if shadows_texture != null:
		material.set_shader_parameter("capture_shadow", shadows_texture)
		material.set_shader_parameter("capture_shadow_rect", shadows_rect)
	material.set_shader_parameter("shadow_lift", SHADOW_LIFT)
	if not is_skirt:
		for uniform: String in ROCK_TEXTURES:
			material.set_shader_parameter(uniform, load(ROCK_TEXTURES[uniform]))
	return material


## The mesh of chunk ([param i], [param j]): the squares of columns [N*i, N*i + N) and rows
## [N*j, N*j + N), the last ones shorter. Null where no square of it is drawn.
static func _chunk_mesh(
	ring: _Ring,
	drawn: PackedByteArray,
	normals: PackedVector3Array,
	i: int,
	j: int,
	chunk_squares: int
) -> ArrayMesh:
	var columns := ring.columns
	var square_columns := columns - 1
	var c0 := i * chunk_squares
	var r0 := j * chunk_squares
	var c1 := mini(c0 + chunk_squares, square_columns)
	var r1 := mini(r0 + chunk_squares, ring.rows - 1)
	var width := c1 - c0 + 1
	var used := PackedByteArray()
	used.resize(width * (r1 - r0 + 1))
	var squares := PackedInt32Array()
	squares.resize((c1 - c0) * (r1 - r0))
	var count := 0
	for r in range(r0, r1):
		var row := r * square_columns
		var lattice := (r - r0) * width - c0
		for c in range(c0, c1):
			if drawn[row + c] == 0:
				continue
			var at := lattice + c
			squares[count] = at
			count += 1
			used[at] = 1
			used[at + 1] = 1
			used[at + width] = 1
			used[at + width + 1] = 1
	if count == 0:
		return null
	var heights := ring.heights
	var x_min := ring.x_min
	var z_min := ring.z_min
	var s := ring.spacing_m
	var u_span := float(columns - 1)
	var v_span := float(ring.rows - 1)
	var slots := PackedInt32Array()
	slots.resize(used.size())
	var vertices := PackedVector3Array()
	var vertex_normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	vertices.resize(used.size())
	vertex_normals.resize(used.size())
	uvs.resize(used.size())
	var made := 0
	for r in range(r0, r1 + 1):
		var lattice := (r - r0) * width - c0
		for c in range(c0, c1 + 1):
			var at := lattice + c
			if used[at] == 0:
				continue
			var vertex := r * columns + c
			slots[at] = made
			vertices[made] = Vector3(x_min + c * s, heights[vertex], z_min + r * s)
			vertex_normals[made] = normals[vertex]
			uvs[made] = Vector2(c / u_span, r / v_span)
			made += 1
	vertices.resize(made)
	vertex_normals.resize(made)
	uvs.resize(made)
	var steps := _square_steps(width)
	var step_0 := steps[0]
	var step_1 := steps[1]
	var step_2 := steps[2]
	var step_3 := steps[3]
	var step_4 := steps[4]
	var step_5 := steps[5]
	var indices := PackedInt32Array()
	indices.resize(6 * count)
	var next := 0
	for k in count:
		var at := squares[k]
		indices[next] = slots[at + step_0]
		indices[next + 1] = slots[at + step_1]
		indices[next + 2] = slots[at + step_2]
		indices[next + 3] = slots[at + step_3]
		indices[next + 4] = slots[at + step_4]
		indices[next + 5] = slots[at + step_5]
		next += 6
	return _mesh(vertices, vertex_normals, uvs, indices)


## The corners of the two triangles of a square, in drawing order, as offsets in a lattice
## [param width] vertices wide from the square's north-west vertex: corner k of
## SurroundingsGrid.SQUARE_TRIANGLES is (k & 1) columns east and (k >> 1) rows south of it.
static func _square_steps(width: int) -> PackedInt32Array:
	var steps := PackedInt32Array()
	for triangle: Array in SurroundingsGrid.SQUARE_TRIANGLES:
		for corner: int in triangle:
			steps.append((corner & 1) + width * (corner >> 1))
	return steps


## An ArrayMesh of one triangle surface from the arrays given.
static func _mesh(
	vertices: PackedVector3Array,
	vertex_normals: PackedVector3Array,
	uvs: PackedVector2Array,
	indices: PackedInt32Array
) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = vertex_normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


## The skirt's mesh: for every grid edge between a drawn square and an undrawn one (and along
## the outer boundary of drawn squares when [param outer_perimeter] is true), a vertical quad down
## SKIRT_DEPTH_M from the edge's two vertices. Null where the grid has no such edge.
static func _skirt_mesh(ring: _Ring, drawn: PackedByteArray, outer_perimeter := false) -> ArrayMesh:
	var square_columns := ring.columns - 1
	var square_rows := ring.rows - 1
	var c_start := 0 if outer_perimeter else 1
	var c_stop := square_columns + 1 if outer_perimeter else square_columns
	var r_start := 0 if outer_perimeter else 1
	var r_stop := square_rows + 1 if outer_perimeter else square_rows
	var vertices := PackedVector3Array()
	var vertex_normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	for r in square_rows:
		for c in range(c_start, c_stop):
			var west := drawn[r * square_columns + c - 1] if c > 0 else 0
			var east := drawn[r * square_columns + c] if c < square_columns else 0
			if west == east:
				continue
			var toward := Vector3.RIGHT if east == 0 else Vector3.LEFT
			_add_quad(
				ring,
				[Vector2i(c, r), Vector2i(c, r + 1)],
				toward,
				east == 0,
				[vertices, vertex_normals, uvs, indices]
			)
	for r in range(r_start, r_stop):
		for c in square_columns:
			var north := drawn[(r - 1) * square_columns + c] if r > 0 else 0
			var south := drawn[r * square_columns + c] if r < square_rows else 0
			if north == south:
				continue
			var toward := Vector3.FORWARD if south == 1 else Vector3.BACK
			_add_quad(
				ring,
				[Vector2i(c, r), Vector2i(c + 1, r)],
				toward,
				south == 1,
				[vertices, vertex_normals, uvs, indices]
			)
	if vertices.is_empty():
		return null
	return _mesh(vertices, vertex_normals, uvs, indices)


## Appends the quad hung from the grid vertices [param ends] (two Vector2i, column and row) to
## [param arrays] (vertices, normals, uvs, indices): its own four vertices, top 0, top 1, bottom
## 0, bottom 1, every normal [param toward] (horizontal, facing the cut), and the front, the
## clockwise side, toward the cut: the winding (top 0, bottom 0, top 1), (top 1, bottom 0,
## bottom 1) when [param forward], the reverse otherwise.
static func _add_quad(
	ring: _Ring, ends: Array, toward: Vector3, forward: bool, arrays: Array
) -> void:
	var vertices: PackedVector3Array = arrays[0]
	var vertex_normals: PackedVector3Array = arrays[1]
	var uvs: PackedVector2Array = arrays[2]
	var indices: PackedInt32Array = arrays[3]
	var s := ring.spacing_m
	var u_span := float(ring.columns - 1)
	var v_span := float(ring.rows - 1)
	var first := vertices.size()
	var tops := []
	for end: Vector2i in ends:
		var h := ring.heights[end.y * ring.columns + end.x]
		tops.append(Vector3(ring.x_min + end.x * s, h, ring.z_min + end.y * s))
	var down := Vector3(0.0, -SKIRT_DEPTH_M, 0.0)
	for top: Vector3 in tops:
		vertices.append(top)
	for top: Vector3 in tops:
		vertices.append(top + down)
	for _copy in 2:
		for end: Vector2i in ends:
			uvs.append(Vector2(end.x / u_span, end.y / v_span))
			vertex_normals.append(toward)
	var order := [0, 2, 1, 1, 2, 3] if forward else [0, 1, 2, 1, 3, 2]
	for corner: int in order:
		indices.append(first + corner)


class _Ring:
	extends RefCounted

	var columns: int
	var rows: int
	var spacing_m: float
	var x_min: float
	var z_min: float
	var heights: PackedFloat32Array
	var source_grid: SurroundingsGrid

	static func from_grid(grid: SurroundingsGrid, grid_heights: PackedFloat32Array) -> _Ring:
		var ring := _Ring.new()
		ring.columns = grid.columns
		ring.rows = grid.rows
		ring.spacing_m = grid.spacing_m
		ring.x_min = grid.x_min
		ring.z_min = grid.z_min
		ring.heights = grid_heights
		ring.source_grid = grid
		return ring

	static func from_alpine(alpine: AlpineGrid) -> _Ring:
		var ring := _Ring.new()
		ring.columns = alpine.columns
		ring.rows = alpine.rows
		ring.spacing_m = alpine.spacing_m
		ring.x_min = alpine.x_min
		ring.z_min = alpine.z_min
		ring.heights = alpine.heights
		ring.source_grid = null
		return ring
