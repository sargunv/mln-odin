#+test
#+private file
package mln_plugins_gltf

import "core:encoding/endian"
import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

append_u32_le :: proc(out: ^[dynamic]u8, value: u32) {
	bytes_: [4]u8
	endian.unchecked_put_u32le(bytes_[:], value)
	append(out, ..bytes_[:])
}

// Builds a minimal valid GLB v2 payload from a JSON object and BIN bytes.
// Returns memory from `context.allocator`.
pack_glb :: proc(json_: serde_json.Value, bin: []u8) -> []u8 {
	json_bytes := make([dynamic]u8, context.temp_allocator)
	append(&json_bytes, ..serde_json.to_bytes(json_, context.temp_allocator))
	for len(json_bytes) % 4 != 0 {
		append(&json_bytes, ' ')
	}
	bin_padded := make([dynamic]u8, context.temp_allocator)
	append(&bin_padded, ..bin)
	for len(bin_padded) % 4 != 0 {
		append(&bin_padded, 0)
	}
	has_bin := len(bin_padded) != 0
	total_len := 12 + 8 + len(json_bytes) + (has_bin ? 8 + len(bin_padded) : 0)
	out := make([dynamic]u8, 0, total_len)
	append_u32_le(&out, GLB_MAGIC)
	append_u32_le(&out, GLB_VERSION)
	append_u32_le(&out, u32(total_len))
	append_u32_le(&out, u32(len(json_bytes)))
	append_u32_le(&out, CHUNK_JSON)
	append(&out, ..json_bytes[:])
	if has_bin {
		append_u32_le(&out, u32(len(bin_padded)))
		append_u32_le(&out, CHUNK_BIN)
		append(&out, ..bin_padded[:])
	}
	return out[:]
}

// In temp memory.
error_text :: proc(err: mln_plugin.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&b, err)
	return strings.to_string(b)
}

// The model of `bytes_`. An error fails the test, and `ok` is false.
expect_model :: proc(
	t: ^testing.T,
	bytes_: []u8,
	message: string,
	loc := #caller_location,
) -> (
	model: Decoded_Model,
	ok: bool,
) {
	decoded, err := parse_glb(bytes_)
	if err != nil {
		testing.expectf(t, false, "%s: %s", message, error_text(err), loc = loc)
		return {}, false
	}
	return decoded, true
}

// Whether `parse_glb` fails on `bytes_`.
is_err :: proc(bytes_: []u8) -> bool {
	decoded, err := parse_glb(bytes_)
	defer decoded_model_destroy(&decoded)
	return err != nil
}

// Whether `parse_glb` fails on the file of `json_` and `bin`.
packed_is_err :: proc(json_: serde_json.Value, bin: []u8) -> bool {
	glb := pack_glb(json_, bin)
	defer delete(glb, context.allocator)
	return is_err(glb)
}

// Sets the member `key` of the object `value`. Takes ownership of `member`.
set_member :: proc(value: ^serde_json.Value, key: string, member: serde_json.Value) {
	object := &value.(serde_json.Object)
	old, replaced := serde_json.object_insert(object, strings.clone(key), member)
	if replaced {
		serde_json.value_destroy(&old)
	}
}

// A component read past the end of its slice, from any offset, is an
// error.
@(test)
glb__tests__a_component_past_the_end_of_its_slice_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := []u8{1, 0, 0, 0}
	uint_, uint_err := read_uint(bytes_, 0, .U16)
	testing.expect(t, uint_err == nil)
	testing.expect_value(t, uint_, 1)
	component, component_err := read_component_f32(bytes_, 0, .U16, false)
	testing.expect(t, component_err == nil)
	testing.expect_value(t, component, 1.0)
	for offset in ([]int{3, 4, max(int) - 1, max(int)}) {
		_, err := read_uint(bytes_, offset, .U16)
		testing.expectf(t, err != nil, "%d", offset)
		for ty in ([]Component_Type{.I16, .U16, .F32}) {
			_, err_ := read_component_f32(bytes_, offset, ty, false)
			testing.expectf(t, err_ != nil, "%s at %d", component_type_debug_names[ty], offset)
		}
	}
}

// Takes ownership of `material`.
single_triangle_glb :: proc(
	extra_root: serde_json.Value,
	node_transform: serde_json.Value,
	material: Maybe(serde_json.Value),
) -> []u8 {
	positions := [3][3]f32{{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}}
	indices := [3]u16{0, 1, 2}
	bin := make([dynamic]u8, context.temp_allocator)
	append(&bin, ..slice.to_bytes(positions[:]))
	idx_offset := len(bin)
	append(&bin, ..slice.to_bytes(indices[:]))

	node := serde_json.json_object({"mesh", u64(0)})
	if obj, ok := node_transform.(serde_json.Object); ok {
		for m in obj {
			set_member(&node, m.key, serde_json.value_clone(m.value))
		}
	}

	prim := serde_json.json_object({"attributes", serde_json.json_object({"POSITION", u64(0)})}, {"indices", u64(1)})
	if material != nil {
		set_member(&prim, "material", u64(0))
	}

	root := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(node)},
		{"meshes", serde_json.json_array(serde_json.json_object({"primitives", serde_json.json_array(prim)}))},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(len(bin))}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(36)}),
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(idx_offset)}, {"byteLength", u64(6)}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
				serde_json.json_object(
					{"bufferView", u64(1)},
					{"componentType", u64(5123)},
					{"count", u64(3)},
					{"type", "SCALAR"},
				),
			),
		},
	)
	defer serde_json.value_destroy(&root)
	if mat, ok := material.?; ok {
		set_member(&root, "materials", serde_json.json_array(mat))
	}
	if obj, ok := extra_root.(serde_json.Object); ok {
		for m in obj {
			set_member(&root, m.key, serde_json.value_clone(m.value))
		}
	}
	return pack_glb(root, bin[:])
}

@(test)
glb__tests__parses_indexed_triangle_and_generates_flat_normals :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `json!({})`: owns nothing.
	empty := serde_json.Object{}
	glb := single_triangle_glb(empty, empty, nil)
	defer delete(glb, context.allocator)
	decoded, ok := expect_model(t, glb, "valid GLB")
	defer decoded_model_destroy(&decoded)
	if !ok do return
	testing.expect_value(t, len(decoded.primitives), 1)
	testing.expect_value(t, len(decoded.vertices), 3)
	testing.expectf(t, slice.equal(decoded.indices[:], []u16{0, 1, 2}), "%v", decoded.indices)
	for &v in decoded.vertices {
		testkit.expect_abs_diff_eq(t, v.normal_v.xyz, [3]f32{0, 0, 1}, epsilon = 1e-5)
		testing.expect_value(t, v.color, [4]u8{255, 255, 255, 255})
	}
}

@(test)
glb__tests__applies_node_hierarchy_trs_and_negative_determinant_winding_fix :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Parent translates by (0, 2, 0), child mirrors X (scale [-1, 1, 1]).
	positions := [3][3]f32{{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}}
	normals := [3][3]f32{{0.0, 0.0, 1.0}, {0.0, 0.0, 1.0}, {0.0, 0.0, 1.0}}
	bin := make([dynamic]u8, context.temp_allocator)
	append(&bin, ..slice.to_bytes(positions[:]))
	append(&bin, ..slice.to_bytes(normals[:]))

	root := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{
			"nodes",
			serde_json.json_array(
				serde_json.json_object(
					{"translation", serde_json.json_array(f64(0.0), f64(2.0), f64(0.0))},
					{"children", serde_json.json_array(u64(1))},
				),
				serde_json.json_object(
					{"scale", serde_json.json_array(f64(-1.0), f64(1.0), f64(1.0))},
					{"mesh", u64(0)},
				),
			),
		},
		{
			"meshes",
			serde_json.json_array(
				serde_json.json_object(
					{
						"primitives",
						serde_json.json_array(
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)}, {"NORMAL", u64(1)})},
							),
						),
					},
				),
			),
		},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(len(bin))}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(36)}),
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(36)}, {"byteLength", u64(36)}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
				serde_json.json_object(
					{"bufferView", u64(1)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
			),
		},
	)
	defer serde_json.value_destroy(&root)
	bytes_ := pack_glb(root, bin[:])
	defer delete(bytes_, context.allocator)
	decoded, ok := expect_model(t, bytes_, "mirrored GLB")
	defer decoded_model_destroy(&decoded)
	if !ok do return
	// Negative determinant swaps indices 1 and 2 so CCW winding is preserved.
	testing.expectf(t, slice.equal(decoded.indices[:], []u16{0, 2, 1}), "%v", decoded.indices)
	testkit.expect_abs_diff_eq(t, decoded.vertices[1].pos_u.xyz, [3]f32{-1.0, 2.0, 0.0}, epsilon = 1e-5)
	// Normal pointing +Z remains +Z under X-reflection (not inverted to -Z!).
	testkit.expect_abs_diff_eq(t, decoded.vertices[0].normal_v.xyz, [3]f32{0, 0, 1}, epsilon = 1e-5)
}

@(test)
glb__tests__supports_khr_mesh_quantization_normalized_i16_positions :: proc(t: ^testing.T) {
	testkit.begin(t)
	positions := [3][3]i16{{0, 0, 0}, {32767, 0, 0}, {0, 32767, 0}}
	bin := slice.to_bytes(positions[:])
	root := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"extensionsUsed", serde_json.json_array("KHR_mesh_quantization")},
		{"extensionsRequired", serde_json.json_array("KHR_mesh_quantization")},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(serde_json.json_object({"mesh", u64(0)}))},
		{
			"meshes",
			serde_json.json_array(
				serde_json.json_object(
					{
						"primitives",
						serde_json.json_array(
							serde_json.json_object({"attributes", serde_json.json_object({"POSITION", u64(0)})}),
						),
					},
				),
			),
		},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(len(bin))}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(len(bin))}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5122)},
					{"normalized", true},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
			),
		},
	)
	defer serde_json.value_destroy(&root)
	bytes_ := pack_glb(root, bin)
	defer delete(bytes_, context.allocator)
	decoded, ok := expect_model(t, bytes_, "quantized GLB")
	defer decoded_model_destroy(&decoded)
	if !ok do return
	testkit.expect_abs_diff_eq(t, decoded.vertices[1].pos_u.xyz, [3]f32{1, 0, 0}, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, decoded.vertices[2].pos_u.xyz, [3]f32{0, 1, 0}, epsilon = 1e-4)
}

@(test)
glb__tests__parses_embedded_texture_and_deduplicates_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	positions := [3][3]f32{{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}}
	uvs := [3][2]f32{{0.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}}
	fake_png := [8]u8{0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A}
	bin := make([dynamic]u8, context.temp_allocator)
	append(&bin, ..slice.to_bytes(positions[:]))
	uv_off := len(bin)
	append(&bin, ..slice.to_bytes(uvs[:]))
	img_off := len(bin)
	append(&bin, ..fake_png[:])

	root := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(serde_json.json_object({"mesh", u64(0)}))},
		{
			"meshes",
			serde_json.json_array(
				serde_json.json_object(
					{
						"primitives",
						serde_json.json_array(
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)}, {"TEXCOORD_0", u64(1)})},
								{"material", u64(0)},
							),
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)}, {"TEXCOORD_0", u64(1)})},
								{"material", u64(1)},
							),
						),
					},
				),
			),
		},
		{
			"materials",
			serde_json.json_array(
				serde_json.json_object(
					{
						"pbrMetallicRoughness",
						serde_json.json_object(
							{"baseColorFactor", serde_json.json_array(f64(0.8), f64(0.6), f64(0.4), f64(1.0))},
							{"baseColorTexture", serde_json.json_object({"index", u64(0)})},
						),
					},
					{"doubleSided", true},
				),
				serde_json.json_object(
					{
						"pbrMetallicRoughness",
						serde_json.json_object({"baseColorTexture", serde_json.json_object({"index", u64(1)})}),
					},
					{"alphaMode", "MASK"},
					{"alphaCutoff", f64(0.25)},
				),
			),
		},
		{
			"textures",
			serde_json.json_array(
				serde_json.json_object({"source", u64(0)}, {"sampler", u64(0)}),
				serde_json.json_object({"source", u64(0)}),
			),
		},
		{
			"samplers",
			serde_json.json_array(
				serde_json.json_object({"magFilter", u64(9728)}, {"wrapS", u64(33071)}, {"wrapT", u64(10497)}),
			),
		},
		{"images", serde_json.json_array(serde_json.json_object({"bufferView", u64(2)}, {"mimeType", "image/png"}))},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(len(bin))}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(36)}),
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(uv_off)}, {"byteLength", u64(24)}),
				serde_json.json_object(
					{"buffer", u64(0)},
					{"byteOffset", u64(img_off)},
					{"byteLength", u64(len(fake_png))},
				),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
				serde_json.json_object(
					{"bufferView", u64(1)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC2"},
				),
			),
		},
	)
	defer serde_json.value_destroy(&root)

	bytes_ := pack_glb(root, bin[:])
	defer delete(bytes_, context.allocator)
	decoded, ok := expect_model(t, bytes_, "textured GLB")
	defer decoded_model_destroy(&decoded)
	if !ok do return
	testing.expectf(t, len(decoded.images) == 1, "shared image should be deduplicated: %d", len(decoded.images))
	testing.expectf(t, slice.equal(decoded.images[0], fake_png[:]), "%v", decoded.images[0])
	testing.expect_value(t, len(decoded.primitives), 2)
	testing.expect_value(t, decoded.primitives[0].image_index, 0)
	testing.expect_value(t, decoded.primitives[0].sampler_flags, Sampler_Flags{.Nearest, .Clamp_U})
	testing.expect_value(t, decoded.primitives[0].double_sided, 1)
	testing.expect_value(t, decoded.primitives[1].image_index, 0)
	testing.expect_value(t, decoded.primitives[1].alpha_mode, ALPHA_MODE_MASK)
	testkit.expect_abs_diff_eq(t, decoded.primitives[1].alpha_cutoff, 0.25)
}

@(test)
glb__tests__rejects_unsupported_required_extensions :: proc(t: ^testing.T) {
	testkit.begin(t)
	for ext in ([]string{"KHR_draco_mesh_compression", "EXT_meshopt_compression"}) {
		extra_root := serde_json.json_object({"extensionsRequired", serde_json.json_array(ext)})
		defer serde_json.value_destroy(&extra_root)
		glb := single_triangle_glb(extra_root, serde_json.Object{}, nil)
		defer delete(glb, context.allocator)
		decoded, err := parse_glb(glb)
		defer decoded_model_destroy(&decoded)
		if !testing.expect(t, err != nil) do return
		text := error_text(err)
		testing.expectf(t, strings.contains(text, ext), "error should name extension %s: %s", ext, text)
	}
}

@(test)
glb__tests__rejects_hostile_and_corrupt_inputs_without_panicking :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Truncated header / bad magic / bad version
	testing.expect(t, is_err({}))
	eleven_zeros: [11]u8
	testing.expect(t, is_err(eleven_zeros[:]))
	testing.expect(t, is_err({'N', 'O', 'P', 'E', 2, 0, 0, 0, 0x0c, 0, 0, 0}))
	testing.expect(t, is_err({'g', 'l', 'T', 'F', 1, 0, 0, 0, 0x0c, 0, 0, 0}))

	// Declared length past EOF
	testing.expect(t, is_err({'g', 'l', 'T', 'F', 2, 0, 0, 0, 0xff, 0, 0, 0}))

	// Cycle in node graph (0 -> 1 -> 0)
	cycle := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{
			"nodes",
			serde_json.json_array(
				serde_json.json_object({"children", serde_json.json_array(u64(1))}),
				serde_json.json_object({"children", serde_json.json_array(u64(0))}),
			),
		},
	)
	defer serde_json.value_destroy(&cycle)
	testing.expect(t, packed_is_err(cycle, nil))

	// Diamond DAG reuse (exponential blowup defense: node 1 referenced twice)
	dag := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{
			"nodes",
			serde_json.json_array(
				serde_json.json_object({"children", serde_json.json_array(u64(1), u64(1))}),
				serde_json.json_object(),
			),
		},
	)
	defer serde_json.value_destroy(&dag)
	testing.expect(t, packed_is_err(dag, nil))

	// Accessor out of bufferView bounds
	oob := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(serde_json.json_object({"mesh", u64(0)}))},
		{
			"meshes",
			serde_json.json_array(
				serde_json.json_object(
					{
						"primitives",
						serde_json.json_array(
							serde_json.json_object({"attributes", serde_json.json_object({"POSITION", u64(0)})}),
						),
					},
				),
			),
		},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(12)}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(12)}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
			),
		},
	)
	defer serde_json.value_destroy(&oob)
	twelve_zeros: [12]u8
	testing.expect(t, packed_is_err(oob, twelve_zeros[:]))

	// Index out of vertex bounds
	oob_idx := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(serde_json.json_object({"mesh", u64(0)}))},
		{
			"meshes",
			serde_json.json_array(
				serde_json.json_object(
					{
						"primitives",
						serde_json.json_array(
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)})},
								{"indices", u64(1)},
							),
						),
					},
				),
			),
		},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(42)}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(36)}),
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(36)}, {"byteLength", u64(6)}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
				serde_json.json_object(
					{"bufferView", u64(1)},
					{"componentType", u64(5123)},
					{"count", u64(3)},
					{"type", "SCALAR"},
				),
			),
		},
	)
	defer serde_json.value_destroy(&oob_idx)
	oob_bin := make([dynamic]u8, 36, context.temp_allocator)
	append(&oob_bin, ..slice.to_bytes([]u16{0, 1, 99}))
	testing.expect(t, packed_is_err(oob_idx, oob_bin[:]))
}

// One triangle after `count` primitives that draw `nothing`.
glb_after_primitives :: proc(nothing: serde_json.Value, count: int, bin: []u8) -> []u8 {
	primitives := make([dynamic]serde_json.Value, 0, count + 1, context.temp_allocator)
	for _ in 0 ..< count {
		append(&primitives, serde_json.value_clone(nothing))
	}
	append(&primitives, serde_json.json_object({"attributes", serde_json.json_object({"POSITION", u64(0)})}))
	gltf := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(serde_json.json_object({"mesh", u64(0)}))},
		{
			"meshes",
			serde_json.json_array(serde_json.json_object({"primitives", serde_json.json_array(..primitives[:])})),
		},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(len(bin))}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(len(bin))}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
				serde_json.json_object({"componentType", u64(5126)}, {"count", u64(2)}, {"type", "VEC3"}),
			),
		},
	)
	defer serde_json.value_destroy(&gltf)
	return pack_glb(gltf, bin)
}

// A primitive that yields no triangles costs reaching it, and reading
// its accessors, which cost a file no bytes without a `bufferView`: such
// primitives count toward the model's cap as the ones that draw do.
@(test)
glb__tests__primitives_that_draw_nothing_count_toward_the_primitive_cap :: proc(t: ^testing.T) {
	testkit.begin(t)
	positions := [3][3]f32{{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}}
	bin := slice.to_bytes(positions[:])
	triangles_of_two_points := serde_json.json_object({"attributes", serde_json.json_object({"POSITION", u64(1)})})
	defer serde_json.value_destroy(&triangles_of_two_points)
	points := serde_json.json_object({"mode", u64(0)}, {"attributes", serde_json.json_object({"POSITION", u64(1)})})
	defer serde_json.value_destroy(&points)
	for nothing in ([]serde_json.Value{triangles_of_two_points, points}) {
		text := serde_json.to_string(nothing, context.temp_allocator)
		fits := glb_after_primitives(nothing, MAX_MODEL_PRIMITIVES - 1, bin)
		defer delete(fits, context.allocator)
		decoded, err := parse_glb(fits)
		defer decoded_model_destroy(&decoded)
		testing.expectf(t, err == nil && len(decoded.primitives) == 1, "%s", text)
		exceeds := glb_after_primitives(nothing, MAX_MODEL_PRIMITIVES, bin)
		defer delete(exceeds, context.allocator)
		testing.expectf(t, is_err(exceeds), "%s", text)
	}
}

@(test)
glb__tests__splits_primitives_exceeding_u16_vertex_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 70,000 vertices (> 65,535) with u32 indices should cleanly split into 2 chunks.
	count := 66_000
	positions := make([][3]f32, count)
	defer delete(positions)
	normals := make([][3]f32, count)
	defer delete(normals)
	indices := make([]u32, count)
	defer delete(indices)
	for i in 0 ..< count {
		positions[i] = {f32(i), 0.0, 0.0}
		normals[i] = {0.0, 1.0, 0.0}
		indices[i] = u32(i)
	}
	bin: [dynamic]u8
	defer delete(bin)
	append(&bin, ..slice.to_bytes(positions))
	n_off := len(bin)
	append(&bin, ..slice.to_bytes(normals))
	i_off := len(bin)
	append(&bin, ..slice.to_bytes(indices))

	root := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(serde_json.json_object({"mesh", u64(0)}))},
		{
			"meshes",
			serde_json.json_array(
				serde_json.json_object(
					{
						"primitives",
						serde_json.json_array(
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)}, {"NORMAL", u64(1)})},
								{"indices", u64(2)},
							),
						),
					},
				),
			),
		},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(len(bin))}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(count * 12)}),
				serde_json.json_object(
					{"buffer", u64(0)},
					{"byteOffset", u64(n_off)},
					{"byteLength", u64(count * 12)},
				),
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(i_off)}, {"byteLength", u64(count * 4)}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(count)},
					{"type", "VEC3"},
				),
				serde_json.json_object(
					{"bufferView", u64(1)},
					{"componentType", u64(5126)},
					{"count", u64(count)},
					{"type", "VEC3"},
				),
				serde_json.json_object(
					{"bufferView", u64(2)},
					{"componentType", u64(5125)},
					{"count", u64(count)},
					{"type", "SCALAR"},
				),
			),
		},
	)
	defer serde_json.value_destroy(&root)
	bytes_ := pack_glb(root, bin[:])
	defer delete(bytes_, context.allocator)
	decoded, ok := expect_model(t, bytes_, "large u32-indexed GLB")
	defer decoded_model_destroy(&decoded)
	if !ok do return
	testing.expect_value(t, len(decoded.primitives), 2)
	for p in decoded.primitives {
		testing.expect(t, int(p.vertex_count) <= MAX_CHUNK_VERTICES)
	}
	testing.expect_value(t, len(decoded.indices), count)
}

@(test)
glb__tests__supports_triangle_strip_fan_and_sparse_accessors :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Quad as TRIANGLE_STRIP (mode 5) with sparse override moving vertex 3 up to Y=2.
	positions := [4][3]f32{{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 0.0, 1.0}, {1.0, 0.0, 1.0}}
	sparse_idx := [1]u16{3}
	sparse_val := [1][3]f32{{1.0, 2.0, 1.0}}
	bin := make([dynamic]u8, context.temp_allocator)
	append(&bin, ..slice.to_bytes(positions[:]))
	si_off := len(bin)
	append(&bin, ..slice.to_bytes(sparse_idx[:]))
	append(&bin, 0, 0) // pad to 4
	sv_off := len(bin)
	append(&bin, ..slice.to_bytes(sparse_val[:]))

	root := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"extensionsUsed", serde_json.json_array("KHR_materials_unlit")},
		{"extensionsRequired", serde_json.json_array("KHR_materials_unlit")},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(serde_json.json_object({"mesh", u64(0)}))},
		{
			"meshes",
			serde_json.json_array(
				serde_json.json_object(
					{
						"primitives",
						serde_json.json_array(
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)})},
								{"mode", u64(5)},
								{"material", u64(0)},
							),
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)})},
								{"mode", u64(6)},
								{"material", u64(0)},
							),
						),
					},
				),
			),
		},
		{
			"materials",
			serde_json.json_array(
				serde_json.json_object(
					{"extensions", serde_json.json_object({"KHR_materials_unlit", serde_json.json_object()})},
				),
			),
		},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(len(bin))}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(48)}),
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(si_off)}, {"byteLength", u64(2)}),
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(sv_off)}, {"byteLength", u64(12)}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(4)},
					{"type", "VEC3"},
					{
						"sparse",
						serde_json.json_object(
							{"count", u64(1)},
							{"indices", serde_json.json_object({"bufferView", u64(1)}, {"componentType", u64(5123)})},
							{"values", serde_json.json_object({"bufferView", u64(2)})},
						),
					},
				),
			),
		},
	)
	defer serde_json.value_destroy(&root)
	bytes_ := pack_glb(root, bin[:])
	defer delete(bytes_, context.allocator)
	decoded, ok := expect_model(t, bytes_, "strip + fan + sparse GLB")
	defer decoded_model_destroy(&decoded)
	if !ok do return
	testing.expect_value(t, len(decoded.primitives), 2)
	testing.expect_value(t, decoded.primitives[0].index_count, 6)
	testing.expect_value(t, decoded.primitives[1].index_count, 6)
	testing.expect_value(t, decoded.primitives[0].unlit, 1)
	raised := false
	for &v in decoded.vertices {
		raised ||= abs(v.pos_u.xyz[1] - 2.0) < 1e-5
	}
	testing.expect(t, raised)
}

@(test)
glb__tests__extracts_deduplicated_material_names_and_handles_unnamed :: proc(t: ^testing.T) {
	testkit.begin(t)
	positions := [3][3]f32{{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}, {0.0, 1.0, 0.0}}
	bin := slice.to_bytes(positions[:])
	root := serde_json.json_object(
		{"asset", serde_json.json_object({"version", "2.0"})},
		{"scene", u64(0)},
		{"scenes", serde_json.json_array(serde_json.json_object({"nodes", serde_json.json_array(u64(0))}))},
		{"nodes", serde_json.json_array(serde_json.json_object({"mesh", u64(0)}))},
		{
			"meshes",
			serde_json.json_array(
				serde_json.json_object(
					{
						"primitives",
						serde_json.json_array(
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)})},
								{"material", u64(0)},
							),
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)})},
								{"material", u64(1)},
							),
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)})},
								{"material", u64(2)},
							),
							serde_json.json_object(
								{"attributes", serde_json.json_object({"POSITION", u64(0)})},
								{"material", u64(3)},
							),
							serde_json.json_object({"attributes", serde_json.json_object({"POSITION", u64(0)})}),
						),
					},
				),
			),
		},
		{
			"materials",
			serde_json.json_array(
				serde_json.json_object({"name", "body"}),
				serde_json.json_object({"name", "glass"}),
				serde_json.json_object({"name", "body"}),
				serde_json.json_object({"name", ""}),
			),
		},
		{"buffers", serde_json.json_array(serde_json.json_object({"byteLength", u64(len(bin))}))},
		{
			"bufferViews",
			serde_json.json_array(
				serde_json.json_object({"buffer", u64(0)}, {"byteOffset", u64(0)}, {"byteLength", u64(len(bin))}),
			),
		},
		{
			"accessors",
			serde_json.json_array(
				serde_json.json_object(
					{"bufferView", u64(0)},
					{"componentType", u64(5126)},
					{"count", u64(3)},
					{"type", "VEC3"},
				),
			),
		},
	)
	defer serde_json.value_destroy(&root)
	bytes_ := pack_glb(root, bin)
	defer delete(bytes_, context.allocator)
	decoded, ok := expect_model(t, bytes_, "named materials GLB")
	defer decoded_model_destroy(&decoded)
	if !ok do return
	testing.expectf(t, slice.equal(decoded.material_names[:], []string{"body", "glass"}), "%v", decoded.material_names)
	testing.expect_value(t, decoded.primitives[0].material_name_index, 0)
	testing.expect_value(t, decoded.primitives[1].material_name_index, 1)
	testing.expect_value(t, decoded.primitives[2].material_name_index, 0)
	testing.expect_value(t, decoded.primitives[3].material_name_index, NO_MATERIAL_NAME)
	testing.expect_value(t, decoded.primitives[4].material_name_index, NO_MATERIAL_NAME)
}

// Integers that nothing uses: the length of a buffer no view names, and the
// index of a sampler that does not exist, which leaves the texture's sampler
// the default one.
@(test)
port__glb__an_unused_integer_past_max_int_is_accepted :: proc(t: ^testing.T) {
	testkit.begin(t)
	extra_root := serde_json.json_object(
		{
			"buffers",
			serde_json.json_array(
				serde_json.json_object({"byteLength", u64(42)}),
				serde_json.json_object({"byteLength", max(u64)}),
			),
		},
		{"textures", serde_json.json_array(serde_json.json_object({"source", u64(0)}, {"sampler", max(u64)}))},
		{"images", serde_json.json_array(serde_json.json_object({"bufferView", u64(1)}))},
	)
	defer serde_json.value_destroy(&extra_root)
	material := serde_json.json_object(
		{
			"pbrMetallicRoughness",
			serde_json.json_object({"baseColorTexture", serde_json.json_object({"index", u64(0)})}),
		},
	)
	glb := single_triangle_glb(extra_root, serde_json.Object{}, material)
	defer delete(glb, context.allocator)
	decoded, ok := expect_model(t, glb, "GLB with integers past max(int)")
	defer decoded_model_destroy(&decoded)
	if !ok do return
	testing.expect_value(t, len(decoded.primitives), 1)
	testing.expect_value(t, decoded.primitives[0].image_index, 0)
	testing.expect_value(t, decoded.primitives[0].sampler_flags, Sampler_Flags{})
}

// ---------------------------------------------------------------------------
// Golden tests: testdata/README.md
// ---------------------------------------------------------------------------

// At most this many mismatches are reported per test.
MAX_REPORTED :: 10

// The rows of `testdata/<name>`, each split at its tabs, in temp memory. Fails
// the test, and returns none, when it can't be read or a row has not `fields`
// fields.
golden_rows :: proc(t: ^testing.T, name: string, fields: int, loc := #caller_location) -> [][]string {
	path := testkit.package_file(fmt.tprintf("testdata/%s", name))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, err == nil, "%s: %v", path, err, loc = loc) {
		return nil
	}
	rows := make([dynamic][]string, context.temp_allocator)
	for line in strings.split(string(data), "\n", context.temp_allocator) {
		if line == "" || line[0] == '#' {
			continue
		}
		row := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(row) == fields, "%s: a row with %d fields", path, len(row), loc = loc) {
			return nil
		}
		append(&rows, row)
	}
	testing.expectf(t, len(rows) > 0, "%s: no rows", path, loc = loc)
	return rows[:]
}

golden_int :: proc(field: string) -> int {
	value, ok := strconv.parse_int(field, 10)
	assert(ok, "a golden field is not an integer")
	return value
}

// FNV-1a over the bytes of integers and floats, every NaN alike.
Fnv :: distinct u64

fnv_bytes :: proc(h: ^Fnv, bytes_: []u8) {
	for b in bytes_ {
		h^ = (h^ ~ Fnv(b)) * 0x100000001b3
	}
}

fnv_u32 :: proc(h: ^Fnv, value: u32) {
	bytes_: [4]u8
	endian.unchecked_put_u32le(bytes_[:], value)
	fnv_bytes(h, bytes_[:])
}

fnv_f32 :: proc(h: ^Fnv, value: f32) {
	fnv_u32(h, 0x7fc0_0000 if value != value else transmute(u32)value)
}

// What `parse_glb` makes of `bytes_`, as the oracle writes it: its error's
// text, or the lengths of the model's parts and a hash of them all, its
// bounds and its encoded names. In temp memory.
outcome :: proc(bytes_: []u8) -> string {
	model, err := parse_glb(bytes_)
	defer decoded_model_destroy(&model)
	if err != nil {
		text := error_text(err)
		for control in ([]string{"\n", "\t", "\r"}) {
			text, _ = strings.replace_all(text, control, " ", context.temp_allocator)
		}
		return strings.concatenate({"err ", text}, context.temp_allocator)
	}
	h := Fnv(0xcbf29ce484222325)
	for &v in model.vertices {
		for f in v.pos_u {
			fnv_f32(&h, f)
		}
		for f in v.normal_v {
			fnv_f32(&h, f)
		}
		fnv_bytes(&h, v.color[:])
	}
	fnv_bytes(&h, slice.to_bytes(model.indices[:]))
	fnv_bytes(&h, slice.to_bytes(model.primitives[:]))
	for &p in model.primitives {
		sampler := decoded_primitive_sampler_state(&p)
		fnv_bytes(
			&h,
			{
				u8(sampler.filter == .Nearest),
				u8(sampler.wrap_u == .Clamp),
				u8(sampler.wrap_v == .Clamp),
				sampler.max_anisotropy,
				u8(sampler.mipmapped),
				u8(decoded_primitive_has_texture(&p)),
			},
		)
	}
	for image in model.images {
		fnv_u32(&h, u32(len(image)))
		fnv_bytes(&h, image)
	}
	names := encode_material_names(model.material_names[:])
	defer delete(names, context.allocator)
	fnv_bytes(&h, names)
	bounds := model_bounds_from_vertices(model.vertices[:])
	fnv_f32(&h, bounds.min_y)
	fnv_f32(&h, bounds.max_y)
	fnv_f32(&h, bounds.max_radius)
	return fmt.tprintf(
		"ok %d %d %d %d %d %016x",
		len(model.vertices),
		len(model.indices),
		len(model.primitives),
		len(model.images),
		len(model.material_names),
		u64(h),
	)
}

// Counts the rows whose outcome differs and reports the first ones.
expect_outcome :: proc(t: ^testing.T, name: string, row: int, bytes_: []u8, expected: string, mismatches: ^int) {
	got := outcome(bytes_)
	if got == expected {
		return
	}
	mismatches^ += 1
	if mismatches^ <= MAX_REPORTED {
		testing.expectf(t, false, "%s, row %d: %s, but Rust: %s", name, row, got, expected)
	}
}

// `pack_glb` over JSON text; `bin` may be absent. Returns memory from
// `context.allocator`.
pack_text :: proc(text: string, bin: Maybe([]u8)) -> []u8 {
	padding := -len(text) & 3
	bin_, has_bin := bin.?
	total_len := 20 + len(text) + padding + (8 + len(bin_) if has_bin else 0)
	out := make([dynamic]u8, 0, total_len)
	append_u32_le(&out, GLB_MAGIC)
	append_u32_le(&out, GLB_VERSION)
	append_u32_le(&out, u32(total_len))
	append_u32_le(&out, u32(len(text) + padding))
	append_u32_le(&out, CHUNK_JSON)
	append(&out, text)
	for _ in 0 ..< padding {
		append(&out, ' ')
	}
	if has_bin {
		append_u32_le(&out, u32(len(bin_)))
		append_u32_le(&out, CHUNK_BIN)
		append(&out, ..bin_)
	}
	return out[:]
}

@(test)
port__glb__generated_models_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	mismatches := 0
	for row, i in golden_rows(t, "generated.txt", 3) {
		bin: Maybe([]u8)
		if row[1] != "-" {
			decoded, _ := hex.decode(transmute([]u8)row[1], context.temp_allocator)
			bin = decoded
		}
		glb := pack_text(row[0], bin)
		defer delete(glb, context.allocator)
		expect_outcome(t, "generated.txt", i, glb, row[2], &mismatches)
	}
	testing.expect_value(t, mismatches, 0)
}

// Every check of the parser from both sides, one document at a time.
@(test)
port__glb__cases_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	mismatches := 0
	bin: Maybe([]u8)
	for row, i in golden_rows(t, "cases.txt", 3) {
		switch row[1] {
		case "=":
		case "-":
			bin = nil
		case:
			decoded, _ := hex.decode(transmute([]u8)row[1], context.temp_allocator)
			bin = decoded
		}
		glb := pack_text(row[0], bin)
		defer delete(glb, context.allocator)
		expect_outcome(t, "cases.txt", i, glb, row[2], &mismatches)
	}
	testing.expect_value(t, mismatches, 0)
}

@(test)
port__glb__containers_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	mismatches := 0
	for row, i in golden_rows(t, "containers.txt", 2) {
		bytes_, _ := hex.decode(transmute([]u8)row[0], context.temp_allocator)
		expect_outcome(t, "containers.txt", i, bytes_, row[1], &mismatches)
	}
	testing.expect_value(t, mismatches, 0)
}

// Everything `parse_glb` keeps comes from the allocator it is given.
@(test)
port__glb__uses_the_allocator_it_is_given :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_, ok := testkit.read_crate_file(
		t,
		"crates/plugins/gltf",
		"render-tests/assets/models/named-box.glb",
		context.temp_allocator,
	)
	if !ok do return
	allocator := context.allocator
	// What stays allocated from the context's allocator, or is freed to it
	// without being its own.
	ambient: mem.Tracking_Allocator
	mem.tracking_allocator_init(&ambient, allocator, allocator)
	defer mem.tracking_allocator_destroy(&ambient)
	ambient.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
	context.allocator = mem.tracking_allocator(&ambient)
	decoded, err := parse_glb(bytes_, allocator)
	testing.expect(t, err == nil)
	testing.expect(t, len(decoded.material_names) > 0)
	testing.expect_value(t, len(ambient.allocation_map), 0)
	decoded_model_destroy(&decoded)
	_, truncated := parse_glb(bytes_[:len(bytes_) - 1], allocator)
	testing.expect(t, truncated != nil)
	testing.expect_value(t, len(ambient.allocation_map), 0)
	testing.expect_value(t, len(ambient.bad_free_array), 0)
}

// The caps on a file and on its JSON chunk, whose files are too large for a
// golden.
@(test)
port__glb__size_caps :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := make([]u8, MAX_GLB_BYTES + 1)
	defer delete(bytes_)
	testing.expect_value(
		t,
		outcome(bytes_),
		"err InvalidArgument: GLB payload (67108865 bytes) exceeds maximum (67108864 bytes)",
	)
	testing.expect_value(
		t,
		outcome(bytes_[:MAX_GLB_BYTES]),
		"err InvalidArgument: invalid GLB magic (expected 'glTF')",
	)
	// A JSON chunk of `length` spaces.
	json_outcome :: proc(bytes_: []u8, length: int) -> string {
		slice.fill(bytes_[20:][:length], ' ')
		for word, i in ([]u32{GLB_MAGIC, GLB_VERSION, u32(20 + length), u32(length), CHUNK_JSON}) {
			endian.unchecked_put_u32le(bytes_[i * 4:], word)
		}
		return outcome(bytes_)
	}
	testing.expect_value(
		t,
		json_outcome(bytes_[:MAX_GLB_BYTES], MAX_JSON_BYTES + 1),
		"err InvalidArgument: GLB JSON chunk exceeds size limit",
	)
	testing.expect_value(
		t,
		json_outcome(bytes_[:MAX_GLB_BYTES], MAX_JSON_BYTES),
		"err InvalidArgument: invalid glTF JSON chunk: EOF while parsing a value at line 1 column 16777216",
	)
}

@(test)
port__glb__damaged_assets_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	mismatches := 0
	for row, i in golden_rows(t, "assets.txt", 3) {
		rel := fmt.tprintf("render-tests/assets/models/%s.glb", row[0])
		bytes_, ok := testkit.read_crate_file(t, "crates/plugins/gltf", rel, context.temp_allocator)
		if !ok do return
		for edit in strings.fields(row[1], context.temp_allocator) {
			at, _, value := strings.partition(edit, "=")
			bytes_[golden_int(at)] = u8(golden_int(value))
		}
		expect_outcome(t, "assets.txt", i, bytes_, row[2], &mismatches)
	}
	testing.expect_value(t, mismatches, 0)
}

// The oracle's random numbers.
Lcg :: distinct u64

lcg_next :: proc(r: ^Lcg, m: int) -> int {
	r^ = r^ * 6364136223846793005 + 1442695040888963407
	return int((r^ >> 33) % Lcg(m))
}

// The oracle's mesh of `count` vertices and `triangles` random triangles.
// Returns memory from `context.allocator`.
large_glb :: proc(seed: int, count: int, triangles: int, normals: bool, spread: int) -> []u8 {
	r := Lcg(seed)
	bin: [dynamic]u8
	defer delete(bin)
	append_vector :: proc(bin: ^[dynamic]u8, vector: [3]f32) {
		vector := vector
		append(bin, ..mem.ptr_to_bytes(&vector))
	}
	for i in 0 ..< count {
		append_vector(&bin, {f32(i) * 0.25, f32(i % 7), f32(i % 1000) * -0.5})
	}
	n_off := len(bin)
	for i in 0 ..< count {
		append_vector(&bin, {f32(i % 3), f32(i % 5) - 2.0, f32(i % 11) - 5.0})
	}
	i_off := len(bin)
	for triangle in 0 ..< triangles {
		for _ in 0 ..< 3 {
			append_u32_le(&bin, u32((triangle * count / triangles + lcg_next(&r, spread)) % count))
		}
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"asset":{"version":"2.0"},"scenes":[{"nodes":[0]}],`)
	strings.write_string(
		&b,
		`"nodes":[{"mesh":0,"rotation":[0.1,0.2,0.3,0.4],"scale":[-1,2,3],"translation":[4,5,6]}],`,
	)
	strings.write_string(&b, `"meshes":[{"primitives":[{"attributes":{"POSITION":0`)
	strings.write_string(&b, `,"NORMAL":1` if normals else "")
	strings.write_string(&b, `},"indices":2}]}],"buffers":[{"byteLength":`)
	strings.write_int(&b, len(bin))
	strings.write_string(&b, `}],"bufferViews":[{"buffer":0,"byteLength":`)
	strings.write_int(&b, n_off)
	strings.write_string(&b, `},{"buffer":0,"byteOffset":`)
	strings.write_int(&b, n_off)
	strings.write_string(&b, `,"byteLength":`)
	strings.write_int(&b, i_off - n_off)
	strings.write_string(&b, `},{"buffer":0,"byteOffset":`)
	strings.write_int(&b, i_off)
	strings.write_string(&b, `,"byteLength":`)
	strings.write_int(&b, len(bin) - i_off)
	strings.write_string(&b, `}],"accessors":[{"bufferView":0,"componentType":5126,"type":"VEC3","count":`)
	strings.write_int(&b, count)
	strings.write_string(&b, `},{"bufferView":1,"componentType":5126,"type":"VEC3","count":`)
	strings.write_int(&b, count)
	strings.write_string(&b, `},{"bufferView":2,"componentType":5125,"type":"SCALAR","count":`)
	strings.write_int(&b, triangles * 3)
	strings.write_string(&b, `}]}`)
	return pack_text(strings.to_string(b), bin[:])
}

@(test)
port__glb__large_meshes_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	mismatches := 0
	for row, i in golden_rows(t, "large.txt", 6) {
		glb := large_glb(
			golden_int(row[0]),
			golden_int(row[1]),
			golden_int(row[2]),
			golden_int(row[3]) != 0,
			golden_int(row[4]),
		)
		defer delete(glb, context.allocator)
		expect_outcome(t, "large.txt", i, glb, row[5], &mismatches)
	}
	testing.expect_value(t, mismatches, 0)
}

// The decoders of wire.odin over whole, damaged and cut-off encodings.
@(test)
port__wire__decoders_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	write_group :: proc(b: ^strings.Builder, group: Resource_Group) {
		fmt.sbprintf(b, " %d,%d,%d", group.resource_idx, group.first_instance, group.instance_count)
	}
	for row in golden_rows(t, "wire.txt", 5) {
		bytes_, _ := hex.decode(transmute([]u8)row[0], context.temp_allocator)
		b := strings.builder_make(context.temp_allocator)
		groups, anchors := decode_tile_metadata(bytes_)
		defer delete(groups)
		defer delete(anchors)
		for group in groups {
			write_group(&b, group)
		}
		strings.write_byte(&b, '|')
		for a in anchors {
			fmt.sbprintf(&b, " %d,%d", a.x, a.y)
		}
		strings.write_byte(&b, '\t')
		it := decode_tile_groups(bytes_)
		for group in decode_tile_groups_next(&it) {
			write_group(&b, group)
		}
		strings.write_byte(&b, '\t')
		names := decode_material_names(bytes_)
		defer delete(names)
		for name in names {
			defer delete(name)
			encoded, _ := hex.encode(transmute([]u8)name, context.temp_allocator)
			fmt.sbprintf(&b, ` "%s"`, string(encoded))
		}
		strings.write_byte(&b, '\t')
		indices := decode_indices(bytes_)
		defer delete(indices, context.allocator)
		for index in indices {
			fmt.sbprintf(&b, " %d", index)
		}
		expected := strings.join(row[1:], "\t", context.temp_allocator)
		testing.expectf(
			t,
			strings.to_string(b) == expected,
			"%s: %s, but Rust: %s",
			row[0],
			strings.to_string(b),
			expected,
		)
	}
}
