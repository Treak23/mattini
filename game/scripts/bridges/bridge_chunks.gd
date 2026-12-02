class_name BridgeChunks
extends RefCounted
## The manifest's bridges block and its chunk files, checked (FB-004, 1.0.0; CLAUDE.md Hard
## Rules 2 and 4).
##
## Uses the same `mesh-f32-u32-le` binary chunk format as BuildingChunks: vertices as local x, y,
## z little-endian float32, then triangles as three little-endian uint32 indices into the chunk's
## vertices, counter-clockwise seen from outside. Never converts coordinates; verifies the
## WorldConfig against the manifest's own world block and checks every chunk's size, SHA-256,
## and index bounds. An area with zero bridges may carry `chunks: []`.

const FORMAT := "mesh-f32-u32-le"
const BRIDGES_COMMAND := "python -m mattini bridges"
const DOWNLOAD_COMMAND := "python -m mattini download tlm"
const VERTEX_BYTES := 12
const TRIANGLE_BYTES := 12
const MAX_COUNT := 2147483647
const CHUNK_KEYS := ["bridges", "file", "sha256", "tile", "triangles", "vertices"]

var area: String
var dataset: String
var edition: String
var attribution: String
## One Dictionary per chunk, in the block's order: {"tile": String, "bridges": int,
## "positions": PackedVector3Array, "indices": PackedInt32Array}.
var chunks: Array = []


## Reads the bridges block of the manifest at [param path] and its chunk files, checked against
## [param world]. Returns null and calls push_error naming the path on every problem.
static func from_manifest(path: String, world: WorldConfig) -> BridgeChunks:
	var result := BridgeChunks.new()
	var problem := result._read(path, world)
	if not problem.is_empty():
		push_error("BridgeChunks: %s: %s" % [path, problem])
		return null
	return result


func _read(path: String, world: WorldConfig) -> String:
	if world == null:
		return "no WorldConfig was given (read it with WorldConfig.from_manifest first)"
	var manifest: Variant = TerrainGrid._load_manifest(path)
	if typeof(manifest) == TYPE_STRING:
		return manifest
	var problem := _check_built(manifest)
	if problem.is_empty():
		problem = _check_world(world, path, manifest.get("world"))
	if problem.is_empty():
		problem = _read_block(manifest["bridges"])
	if problem.is_empty():
		problem = _read_chunks(path.get_base_dir(), manifest["bridges"]["chunks"])
	return problem


static func _check_built(manifest: Dictionary) -> String:
	var block: Variant = manifest.get("bridges")
	if block == null:
		return "no bridges have been built: run %s, then %s" % [DOWNLOAD_COMMAND, BRIDGES_COMMAND]
	if typeof(block) != TYPE_DICTIONARY:
		return "bridges must be an object or null, found %s" % [block]
	if (
		typeof(block.get("world_sha256")) != TYPE_STRING
		or ManifestValue.differs(block["world_sha256"], manifest.get("world_sha256"))
	):
		return (
			(
				"the bridges were built for another world config (bridges.world_sha256 %s,"
				% [block.get("world_sha256")]
			)
			+ " the manifest's %s): run %s" % [manifest.get("world_sha256"), BRIDGES_COMMAND]
		)
	return ""


static func _check_world(world: WorldConfig, path: String, block: Variant) -> String:
	if typeof(block) != TYPE_DICTIONARY or typeof(block.get("origin_lv95")) != TYPE_DICTIONARY:
		return "the manifest has no world block with an origin"
	var origin: Dictionary = block["origin_lv95"]
	if (
		ManifestValue.differs(origin.get("e"), world.origin_e)
		or ManifestValue.differs(origin.get("n"), world.origin_n)
	):
		return "the WorldConfig given was not read from this manifest (its origin differs)"
	if ManifestValue.differs(block.get("height_offset_m"), world.height_offset):
		return "the WorldConfig given was not read from this manifest (its height offset differs)"
	var own := WorldConfig.from_manifest(path)
	if own == null:
		return "the manifest's world block is refused (WorldConfig's error above says why)"
	var e := world.origin_e
	var n := world.origin_n
	var h := world.height_offset
	for step: Vector3 in [Vector3(1, 0, 0), Vector3(0, 1, 0), Vector3(0, 0, 1)]:
		var given := world.to_local(e + step.x, n + step.y, h + step.z) - world.to_local(e, n, h)
		var its := own.to_local(e + step.x, n + step.y, h + step.z) - own.to_local(e, n, h)
		if given != its:
			return "the WorldConfig given was not read from this manifest (its axes differ)"
	return ""


func _read_block(block: Dictionary) -> String:
	if ManifestValue.differs(block.get("format"), FORMAT):
		return "bridges.format must be %s, found %s" % [FORMAT, block.get("format")]
	if not _is_text(block.get("area")):
		return "bridges.area must be a name, found %s" % [block.get("area")]
	var source_problem := _check_source(block.get("source"))
	if not source_problem.is_empty():
		return source_problem
	var entries: Variant = block.get("chunks")
	if typeof(entries) != TYPE_ARRAY:
		return "bridges.chunks must be a list of chunks, found %s" % [entries]
	var source: Dictionary = block["source"]
	area = block["area"]
	dataset = source["dataset"]
	edition = source["edition"]
	attribution = source["attribution"]
	return ""


static func _check_source(source: Variant) -> String:
	if typeof(source) != TYPE_DICTIONARY:
		return "bridges.source must be an object, found %s" % [source]
	for key in ["attribution", "dataset", "edition"]:
		if not _is_text(source.get(key)):
			return "bridges.source.%s must be text, found %s" % [key, source.get(key)]
	if ManifestValue.differs(source.get("dataset"), "swisstlm3d"):
		return "bridges.source.dataset must be swisstlm3d, found %s" % [source.get("dataset")]
	return ""


func _read_chunks(folder: String, entries: Array) -> String:
	var tiles := {}
	for i in entries.size():
		var problem := _check_entry(entries[i], i)
		if not problem.is_empty():
			return problem
		var tile: String = entries[i]["tile"]
		if tiles.has(tile):
			return "bridges.chunks[%d]: the tile %s has a chunk already" % [i, tile]
		tiles[tile] = true
	for entry: Dictionary in entries:
		var problem := _read_chunk(folder, entry)
		if not problem.is_empty():
			return problem
	return ""


static func _check_entry(entry: Variant, i: int) -> String:
	var where := "bridges.chunks[%d]" % i
	if typeof(entry) != TYPE_DICTIONARY:
		return "%s must be an object, found %s" % [where, entry]
	var keys: Array = entry.keys()
	keys.sort()
	if keys != CHUNK_KEYS:
		return "%s must have exactly the keys %s, found %s" % [where, CHUNK_KEYS, keys]
	var tile: Variant = entry["tile"]
	if not _is_tile(tile):
		return "%s.tile must be a tile id like 2600-1200, found %s" % [where, tile]
	where = "chunk %s" % tile
	for key in ["bridges", "vertices", "triangles"]:
		if not _is_count(entry[key]):
			return (
				"%s: %s must be a whole number from 1 to %d, found %s"
				% [where, key, MAX_COUNT, entry[key]]
			)
	if not TerrainGrid._is_plain_relative_path(entry["file"]):
		return (
			"%s: file must be a plain relative path inside the manifest's folder, found %s"
			% [where, entry["file"]]
		)
	var sha256: Variant = entry["sha256"]
	if not ManifestValue.is_sha256_hex(sha256):
		return "%s: sha256 must be 64 hex digits, found %s" % [where, sha256]
	return ""


func _read_chunk(folder: String, entry: Dictionary) -> String:
	var tile: String = entry["tile"]
	var vertices := int(entry["vertices"])
	var triangles := int(entry["triangles"])
	var chunk_path := folder.path_join(entry["file"])
	var rebuild := ReleaseBuild.file_hint(BRIDGES_COMMAND)
	if not FileAccess.file_exists(chunk_path):
		return "chunk %s: the file %s is missing%s" % [tile, chunk_path, rebuild]
	var expected_size := VERTEX_BYTES * vertices + TRIANGLE_BYTES * triangles
	var data := FileAccess.get_file_as_bytes(chunk_path)
	if data.size() != expected_size:
		return (
			"chunk %s: the file %s holds %d bytes, not %d (%d vertices, %d triangles)%s"
			% [tile, chunk_path, data.size(), expected_size, vertices, triangles, rebuild]
		)
	var found := FileAccess.get_sha256(chunk_path)
	if found != entry["sha256"].to_lower():
		return (
			"chunk %s: the file %s has SHA-256 %s, not the block's %s%s"
			% [tile, chunk_path, found, entry["sha256"], rebuild]
		)
	var split := VERTEX_BYTES * vertices
	var positions := data.slice(0, split).to_vector3_array()
	for v in positions.size():
		var p := positions[v]
		if not (is_finite(p.x) and is_finite(p.y) and is_finite(p.z)):
			return "chunk %s: vertex %d is not finite (%s)%s" % [tile, v, p, rebuild]
	var indices := data.slice(split).to_int32_array()
	for k in indices.size():
		var index := indices[k]
		if index < 0 or index >= vertices:
			return (
				"chunk %s: triangle %d index %d is out of range 0..%d%s"
				% [tile, k / 3, index, vertices - 1, rebuild]
			)
	(
		chunks
		. append(
			{
				"tile": tile,
				"bridges": int(entry["bridges"]),
				"positions": positions,
				"indices": indices,
			}
		)
	)
	return ""


static func _is_text(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and not value.strip_edges().is_empty()


static func _is_count(value: Variant) -> bool:
	if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
		return false
	var number := float(value)
	return is_finite(number) and floor(number) == number and number >= 1.0 and number <= MAX_COUNT


static func _is_tile(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var parts: PackedStringArray = value.split("-")
	if parts.size() != 2 or parts[0].is_empty() or parts[1].is_empty():
		return false
	for part in parts:
		for ch in part:
			if ch < "0" or ch > "9":
				return false
	return true
