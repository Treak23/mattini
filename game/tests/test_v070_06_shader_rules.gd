extends GutTest
## Static and uniform-list rules for surroundings shaders (brief v0.7.0-06, V070-06-S3):
## verifies Shader.get_shader_uniform_list() types and comment-stripped GLSL tokens.

const SHADER_PATH := "res://shaders/surroundings.gdshader"
const SKIRT_SHADER_PATH := "res://shaders/surroundings_skirt.gdshader"


func _shader_info(path: String) -> Dictionary:
	var uniforms := {}
	for info: Dictionary in (load(path) as Shader).get_shader_uniform_list():
		uniforms[info.get("name")] = int(info.get("type", -1))
	var lines := PackedStringArray()
	for raw in FileAccess.get_file_as_string(path).split("\n"):
		var code := raw.get_slice("//", 0).strip_edges()
		if not code.is_empty():
			lines.append(code)
	return {"u": uniforms, "code": "\n".join(lines)}


func test_surroundings_shaders_declarations_and_code_rules() -> void:
	var surf := _shader_info(SHADER_PATH)
	for u in ["albedo_texture", "capture_shadow", "rock_albedo", "rock_normal", "rock_roughness"]:
		assert_eq(surf["u"].get(u, -1), TYPE_OBJECT)
	assert_eq(surf["u"].get("capture_shadow_rect", -1), TYPE_VECTOR4)
	assert_eq(surf["u"].get("shadow_lift", -1), TYPE_FLOAT)
	assert_eq(surf["u"].get("rock_scale_m", -1), TYPE_FLOAT)

	var skirt := _shader_info(SKIRT_SHADER_PATH)
	for u in ["albedo_texture", "capture_shadow"]:
		assert_eq(skirt["u"].get(u, -1), TYPE_OBJECT)
	assert_eq(skirt["u"].get("capture_shadow_rect", -1), TYPE_VECTOR4)
	assert_eq(skirt["u"].get("shadow_lift", -1), TYPE_FLOAT)

	for s: String in [
		"render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;",
		"uniform sampler2D albedo_texture : source_color,",
		"uniform sampler2D capture_shadow : hint_default_black,",
		"uniform sampler2D rock_albedo : source_color,",
		"uniform sampler2D rock_normal : hint_normal,",
		"uniform sampler2D rock_roughness : hint_roughness_r,",
		"const float BASE_ROUGHNESS = 0.95;",
		"v_vertex = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;",
		"w_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);",
		"vec2 muv = (v_vertex.xz - capture_shadow_rect.xy) / max(capture_shadow_rect.zw, vec2(1e-6));",
		"albedo = min(albedo * (1.0 + (shadow_lift - 1.0) * m), vec3(1.0));",
		"float snow = smoothstep(0.35, 0.55, luminance(albedo));",
		"float w_rock = (1.0 - snow) * smoothstep(radians(35.0), radians(55.0), slope);",
		"rock_triplanar(v_vertex, n, dpdx, dpdy, relative, rough, rock_bump);",
		"NORMAL = normalize((VIEW_MATRIX * vec4(normalize(n + bump), 0.0)).xyz);",
		"ROUGHNESS = roughness;",
	]:
		assert_true(surf["code"].contains(s), s)

	for s: String in [
		"render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_schlick_ggx;",
		"uniform sampler2D albedo_texture : source_color,",
		"uniform sampler2D capture_shadow : hint_default_black,",
		"const float BASE_ROUGHNESS = 0.95;",
		"vec3 cam_pos = (INV_VIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;",
		"vec3 world_bias = (to_vert / dist) * clamp(dist * 1e-4, 0.005, 0.5);",
		"VERTEX += (inverse(MODEL_MATRIX) * vec4(world_bias, 0.0)).xyz;",
		"vec2 muv = (v_vertex.xz - capture_shadow_rect.xy) / max(capture_shadow_rect.zw, vec2(1e-6));",
		"albedo = min(albedo * (1.0 + (shadow_lift - 1.0) * m), vec3(1.0));",
		"ROUGHNESS = BASE_ROUGHNESS;",
	]:
		assert_true(skirt["code"].contains(s), s)
