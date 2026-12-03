class_name InfrastructureChunks
extends RefCounted
## The manifest's infrastructure block and its chunk files, checked (1.1.0; CLAUDE.md Hard
## Rules 2 and 4).
##
## Uses the `mesh-rgba-f32-u32-le` binary chunk format: V vertices of 16 bytes (<3f4B: local
## x, y, z little-endian float32, then uint8 r, g, b sRGB colour and uint8 a material kind),
## followed by T triangles of 12 bytes (<3I: three little-endian uint32 vertex indices,
## counter-clockwise seen from outside). Never converts coordinates; verifies the WorldConfig
## against the manifest's own world block, checks every chunk's byte size, SHA-256, vertex
## finiteness, and index bounds, and parses `landmarks` for LandmarkLabels.

const FORMAT := "mesh-rgba-f32-u32-le"
const INFRASTRUCTURE_COMMAND := "python -m mattini infrastructure"
const DOWNLOAD_COMMAND := "python -m mattini download tlm"
const VERTEX_BYTES := 16
const TRIANGLE_BYTES := 12
const MAX_COUNT := 2147483647
const CHUNK_KEYS := ["file", "sha256", "tile", "triangles", "vertices"]
const LANDMARK_KEYS := ["elevation_m", "kind", "local", "name"]
const LANDMARK_KINDS := ["peak", "pass", "hut", "station", "heliport"]

var area: String
var dataset: String
var edition: String
var attribution: String
var counts: Dictionary = {}
## One Dictionary per chunk, in the block's order: {"tile": String,
## "positions": PackedVector3Array, "colors": PackedColorArray, "kinds": PackedByteArray,
## "indices": PackedInt32Array}.
var chunks: Array = []
## Landmark POIs from the manifest: [{"elevation_m": int, "kind": String, "local": Vector3,
## "name": String}].
var landmarks: Array = []


## Reads the infrastructure block of the manifest at [param path] and its chunk files, checked
## against [param world]. Returns null and calls push_error naming the path on every problem.
static func from_manifest(path: String, world: WorldConfig) -> InfrastructureChunks:
	var result := InfrastructureChunks.new()
	var problem := result._read(path, world)
	if not problem.is_empty():
		push_error("InfrastructureChunks: %s: %s" % [path, problem])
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
		problem = BridgeChunks._check_world(world, path, manifest.get("world"))
	if problem.is_empty():
		problem = _read_block(manifest["infrastructure"])
	if problem.is_empty():
		problem = _read_chunks(path.get_base_dir(), manifest["infrastructure"]["chunks"])
	return problem


static func _check_built(manifest: Dictionary) -> String:
	var block: Variant = manifest.get("infrastructure")
	if block == null:
		return (
			"no infrastructure has been built: run %s, then %s"
			% [DOWNLOAD_COMMAND, INFRASTRUCTURE_COMMAND]
		)
	if typeof(block) != TYPE_DICTIONARY:
		return "infrastructure must be an object or null, found %s" % [block]
	if (
		typeof(block.get("world_sha256")) != TYPE_STRING
		or ManifestValue.differs(block["world_sha256"], manifest.get("world_sha256"))
	):
		return (
			(
				"the infrastructure was built for another world config"
				+ " (infrastructure.world_sha256 %s," % [block.get("world_sha256")]
			)
			+ (
				" the manifest's %s): run %s"
				% [manifest.get("world_sha256"), INFRASTRUCTURE_COMMAND]
			)
		)
	return ""


func _read_block(block: Dictionary) -> String:
	var problem := ""
	if ManifestValue.differs(block.get("format"), FORMAT):
		problem = "infrastructure.format must be %s, found %s" % [FORMAT, block.get("format")]
	elif not _is_text(block.get("area")):
		problem = "infrastructure.area must be a name, found %s" % [block.get("area")]
	else:
		problem = _check_source(block.get("source"))
	if not problem.is_empty():
		return problem
	var entries: Variant = block.get("chunks")
	if typeof(entries) != TYPE_ARRAY:
		return "infrastructure.chunks must be a list of chunks, found %s" % [entries]
	var lm_problem := _parse_landmarks(block.get("landmarks"))
	if not lm_problem.is_empty():
		return lm_problem
	if block.has("counts"):
		if typeof(block["counts"]) != TYPE_DICTIONARY:
			return "infrastructure.counts must be an object, found %s" % [block["counts"]]
		counts = block["counts"].duplicate()
	var source: Dictionary = block["source"]
	area = block["area"]
	dataset = source["dataset"]
	edition = source["edition"]
	attribution = source["attribution"]
	return ""


static func _check_source(source: Variant) -> String:
	if typeof(source) != TYPE_DICTIONARY:
		return "infrastructure.source must be an object, found %s" % [source]
	for key in ["attribution", "dataset", "edition"]:
		if not _is_text(source.get(key)):
			return "infrastructure.source.%s must be text, found %s" % [key, source.get(key)]
	if ManifestValue.differs(source.get("dataset"), "swisstlm3d"):
		return (
			"infrastructure.source.dataset must be swisstlm3d, found %s" % [source.get("dataset")]
		)
	return ""


func _parse_landmarks(entries: Variant) -> String:
	if typeof(entries) != TYPE_ARRAY:
		return "infrastructure.landmarks must be a list, found %s" % [entries]
	landmarks.clear()
	for i in entries.size():
		var parsed: Variant = _parse_landmark(entries[i], i)
		if typeof(parsed) == TYPE_STRING:
			return parsed
		landmarks.append(parsed)
	return ""


static func _parse_landmark(item: Variant, i: int) -> Variant:
	var where := "infrastructure.landmarks[%d]" % i
	if typeof(item) != TYPE_DICTIONARY:
		return "%s must be an object, found %s" % [where, item]
	var keys: Array = item.keys()
	keys.sort()
	if keys != LANDMARK_KEYS:
		return "%s must have exactly the keys %s, found %s" % [where, LANDMARK_KEYS, keys]
	if not _is_text(item["name"]):
		return "%s.name must be text, found %s" % [where, item["name"]]
	var kind: Variant = item["kind"]
	if typeof(kind) != TYPE_STRING or not (kind in LANDMARK_KINDS):
		return "%s.kind must be one of %s, found %s" % [where, LANDMARK_KINDS, kind]
	if not _is_whole_number(item["elevation_m"]):
		return "%s.elevation_m must be an integer, found %s" % [where, item["elevation_m"]]
	var loc: Variant = item["local"]
	if typeof(loc) != TYPE_ARRAY or loc.size() != 3:
		return "%s.local must be [x, y, z], found %s" % [where, loc]
	for axis in 3:
		if not _is_finite_number(loc[axis]):
			return "%s.local[%d] must be a finite number, found %s" % [where, axis, loc[axis]]
	return {
		"elevation_m": int(item["elevation_m"]),
		"kind": String(kind),
		"local": Vector3(float(loc[0]), float(loc[1]), float(loc[2])),
		"name": String(item["name"]),
	}


func _read_chunks(folder: String, entries: Array) -> String:
	var tiles := {}
	for i in entries.size():
		var problem := _check_entry(entries[i], i)
		if not problem.is_empty():
			return problem
		var tile: String = entries[i]["tile"]
		if tiles.has(tile):
			return "infrastructure.chunks[%d]: the tile %s has a chunk already" % [i, tile]
		tiles[tile] = true
	for entry: Dictionary in entries:
		var problem := _read_chunk(folder, entry)
		if not problem.is_empty():
			return problem
	return ""


static func _check_entry(entry: Variant, i: int) -> String:
	var where := "infrastructure.chunks[%d]" % i
	if typeof(entry) != TYPE_DICTIONARY:
		return "%s must be an object, found %s" % [where, entry]
	var keys: Array = entry.keys()
	keys.sort()
	if keys != CHUNK_KEYS:
		return "%s must have exactly the keys %s, found %s" % [where, CHUNK_KEYS, keys]
	var tile: Variant = entry["tile"]
	if not BridgeChunks._is_tile(tile):
		return "%s.tile must be a tile id like 2600-1200, found %s" % [where, tile]
	where = "chunk %s" % tile
	for key in ["vertices", "triangles"]:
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
	var rebuild := ReleaseBuild.file_hint(INFRASTRUCTURE_COMMAND)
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
	var positions := PackedVector3Array()
	positions.resize(vertices)
	var colors := PackedColorArray()
	colors.resize(vertices)
	var kinds := PackedByteArray()
	kinds.resize(vertices)
	for v in vertices:
		var at := VERTEX_BYTES * v
		var x := data.decode_float(at)
		var y := data.decode_float(at + 4)
		var z := data.decode_float(at + 8)
		if not (is_finite(x) and is_finite(y) and is_finite(z)):
			return (
				"chunk %s: vertex %d is not finite ((%s, %s, %s))%s" % [tile, v, x, y, z, rebuild]
			)
		positions[v] = Vector3(x, y, z)
		colors[v] = Color(
			data[at + 12] / 255.0,
			data[at + 13] / 255.0,
			data[at + 14] / 255.0,
			1.0,
		)
		kinds[v] = data[at + 15]
	var split := VERTEX_BYTES * vertices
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
				"positions": positions,
				"colors": colors,
				"kinds": kinds,
				"indices": indices,
			}
		)
	)
	return ""


static func _is_text(value: Variant) -> bool:
	return typeof(value) == TYPE_STRING and not value.strip_edges().is_empty()


static func _is_finite_number(value: Variant) -> bool:
	if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
		return false
	return is_finite(float(value))


static func _is_whole_number(value: Variant) -> bool:
	if not _is_finite_number(value):
		return false
	var number := float(value)
	return floor(number) == number


static func _is_count(value: Variant) -> bool:
	if not _is_whole_number(value):
		return false
	var number := float(value)
	return number >= 1.0 and number <= MAX_COUNT
