package mln_plugins_gltf

// Parser and mesh baker of binary glTF 2.0 (`.glb`) files.
//
// Treats all input bytes as untrusted: every length, offset, index, node
// hierarchy edge, and allocation is bounds-checked and capped.

import "base:intrinsics"
import "base:runtime"
import "core:encoding/endian"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import glam "mln:third_party/glam"
import serde_json "mln:third_party/serde_json"

@(private)
GLB_MAGIC :: u32(0x4654_6C67) // "glTF"
@(private)
GLB_VERSION :: u32(2)
@(private)
CHUNK_JSON :: u32(0x4E4F_534A) // "JSON"
@(private)
CHUNK_BIN :: u32(0x004E_4942) // "BIN\0"

// Maximum total `.glb` payload accepted (64 MiB).
@(private)
MAX_GLB_BYTES :: 64 * 1024 * 1024
// Maximum JSON chunk length accepted (16 MiB).
@(private)
MAX_JSON_BYTES :: 16 * 1024 * 1024
// Maximum scene-graph nesting depth.
@(private)
MAX_NODE_DEPTH :: 128
// Maximum baked vertices per model.
@(private)
MAX_MODEL_VERTICES :: 200_000
// Maximum baked triangle indices per model (200k triangles).
@(private)
MAX_MODEL_INDICES :: 600_000
// Maximum primitives per model: of those its scene's nodes reach, whatever
// they yield, and of the draw primitives it emits (after `u16` splitting).
@(private)
MAX_MODEL_PRIMITIVES :: 256
// Maximum distinct embedded images decoded per model.
@(private)
MAX_MODEL_IMAGES :: 64
// Maximum vertices per primitive chunk so every `u16` index stays `< 0xFFFF`.
@(private)
MAX_CHUNK_VERTICES :: int(max(u16))

// Supported `extensionsRequired` entries.
@(private = "file")
SUPPORTED_EXTENSIONS :: []string{"KHR_mesh_quantization", "KHR_materials_unlit"}

// The object `value` is, or nil when it is nil or no object. The result borrows
// `value`.
@(private = "file")
value_as_object :: proc(value: ^serde_json.Value) -> ^serde_json.Object {
	if value == nil {
		return nil
	}
	object, _ := &value.(serde_json.Object)
	return object
}

// The elements of the array `value` is. The result borrows `value`.
@(private = "file")
value_as_array :: proc(value: ^serde_json.Value) -> (elements: []serde_json.Value, ok: bool) {
	if value == nil {
		return nil, false
	}
	array := value.(serde_json.Array) or_return
	return array[:], true
}

// nil when `index` is past the end. The result borrows `values`.
@(private = "file")
value_at :: proc(values: []serde_json.Value, index: int) -> ^serde_json.Value {
	return &values[index] if index < len(values) else nil
}

// nil when `obj` has no member `key` or it is no object. The results of the
// `member_*` procs borrow `obj`.
@(private = "file")
member_object :: proc(obj: ^serde_json.Object, key: string) -> ^serde_json.Object {
	return value_as_object(serde_json.object_member(obj, key))
}

@(private = "file")
member_array :: proc(obj: ^serde_json.Object, key: string) -> (elements: []serde_json.Value, ok: bool) {
	return value_as_array(serde_json.object_member(obj, key))
}

@(private = "file")
member_str :: proc(obj: ^serde_json.Object, key: string) -> (s: string, ok: bool) {
	return serde_json.value_as_str(serde_json.object_get(obj^, key) or_return)
}

@(private = "file")
member_u64 :: proc(obj: ^serde_json.Object, key: string) -> (u: u64, ok: bool) {
	return serde_json.value_as_u64(serde_json.object_get(obj^, key) or_return)
}

@(private = "file")
member_f64 :: proc(obj: ^serde_json.Object, key: string) -> (f: f64, ok: bool) {
	return serde_json.value_as_f64(serde_json.object_get(obj^, key) or_return)
}

@(private = "file")
member_bool :: proc(obj: ^serde_json.Object, key: string) -> (b: bool, ok: bool) {
	return serde_json.value_as_bool(serde_json.object_get(obj^, key) or_return)
}

// The bytes from `start` to `end`, if `bytes_` holds them. Borrows `bytes_`.
@(private = "file")
get_range :: proc(bytes_: []u8, start, end: int) -> (range: []u8, ok: bool) {
	if start > end || end > len(bytes_) {
		return nil, false
	}
	return bytes_[start:end], true
}

// Result of parsing and baking one `.glb` file on a worker. Free it with
// `decoded_model_destroy`.
@(private)
Decoded_Model :: struct {
	vertices:       [dynamic]Model_Vertex, // Owned.
	indices:        [dynamic]u16, // Owned.
	primitives:     [dynamic]Decoded_Primitive, // Owned.
	// Deduplicated encoded image slices (PNG/JPEG/WebP) referencing the BIN
	// chunk. The array is owned; its slices are borrowed: valid until the
	// bytes `parse_glb` read are freed.
	images:         [dynamic][]u8,
	// Deduplicated non-empty glTF material names indexed by
	// `Decoded_Primitive.material_name_index`.
	material_names: [dynamic]string, // Owned, with its strings.
	// The allocator of the arrays and the names.
	allocator:      runtime.Allocator,
}

@(private)
decoded_model_destroy :: proc(self: ^Decoded_Model) {
	delete(self.vertices)
	delete(self.indices)
	delete(self.primitives)
	delete(self.images)
	for name in self.material_names {
		delete(name, self.allocator)
	}
	delete(self.material_names)
	self^ = {}
}

// Parses a binary glTF 2.0 (`.glb`) buffer and bakes the default scene's node
// hierarchy into draw-ready geometry and embedded image slices.
//
// The model's images borrow `bytes_`; the rest is memory from `allocator`:
// free the model with `decoded_model_destroy`.
@(private)
parse_glb :: proc(bytes_: []u8, allocator := context.allocator) -> (model: Decoded_Model, err: mln_plugin.Error) {
	if len(bytes_) > MAX_GLB_BYTES {
		return {}, mln_plugin.error_invalid_argumentf("GLB payload (%d bytes) exceeds maximum (%d bytes)", len(bytes_), MAX_GLB_BYTES)
	}
	if len(bytes_) < 12 {
		return {}, mln_plugin.error_invalid_argument("GLB header truncated (fewer than 12 bytes)")
	}

	magic := read_u32_le(bytes_, 0) or_return
	if magic != GLB_MAGIC {
		return {}, mln_plugin.error_invalid_argument("invalid GLB magic (expected 'glTF')")
	}
	version := read_u32_le(bytes_, 4) or_return
	if version != GLB_VERSION {
		return {}, mln_plugin.error_invalid_argumentf("unsupported GLB version %d (expected 2)", version)
	}
	declared_len := int(read_u32_le(bytes_, 8) or_return)
	if declared_len < 12 || declared_len > len(bytes_) {
		return {}, mln_plugin.error_invalid_argumentf("invalid GLB declared length %d for %d byte input", declared_len, len(bytes_))
	}
	payload := bytes_[:declared_len]

	// Parse GLB chunks: chunk 0 must be JSON; optional BIN chunk follows;
	// unknown chunks are skipped per glTF 2.0 section 4.4.3.2.
	offset := 12
	json_chunk, bin_chunk: Maybe([]u8)
	chunk_index := 0

	for offset < len(payload) {
		header_end, header_overflow := intrinsics.overflow_add(offset, 8)
		if header_overflow {
			return {}, mln_plugin.error_invalid_argument("GLB chunk offset overflow")
		}
		if header_end > len(payload) {
			return {}, mln_plugin.error_invalid_argument("truncated GLB chunk header")
		}
		chunk_len := int(read_u32_le(payload, offset) or_return)
		chunk_type := read_u32_le(payload, offset + 4) or_return
		data_end, data_overflow := intrinsics.overflow_add(header_end, chunk_len)
		if data_overflow {
			return {}, mln_plugin.error_invalid_argument("GLB chunk length overflow")
		}
		if data_end > len(payload) {
			return {}, mln_plugin.error_invalid_argument("GLB chunk extends past end of file")
		}
		chunk_data := payload[header_end:data_end]
		if chunk_index == 0 {
			if chunk_type != CHUNK_JSON {
				return {}, mln_plugin.error_invalid_argument("first GLB chunk must be JSON")
			}
			if chunk_len > MAX_JSON_BYTES {
				return {}, mln_plugin.error_invalid_argument("GLB JSON chunk exceeds size limit")
			}
			json_chunk = chunk_data
		} else if chunk_type == CHUNK_BIN && bin_chunk == nil {
			bin_chunk = chunk_data
		}
		offset = data_end
		chunk_index += 1
	}

	json_bytes, has_json := json_chunk.?
	if !has_json {
		return {}, mln_plugin.error_invalid_argument("GLB missing JSON chunk")
	}
	if utf8_err, ok := support.utf8_validate(json_bytes); !ok {
		return {}, mln_plugin.error_invalid_argumentf("invalid glTF JSON chunk: %s", support.utf8_error_text(utf8_err))
	}
	doc, json_err := serde_json.from_str(string(json_bytes), allocator)
	defer serde_json.value_destroy(&doc, allocator)
	if json_err != nil {
		return {}, mln_plugin.error_invalid_argumentf("invalid glTF JSON chunk: %s", serde_json.error_text(json_err))
	}
	root := value_as_object(&doc)
	if root == nil {
		return {}, mln_plugin.error_invalid_argument("glTF JSON root must be an object")
	}

	validate_asset_and_extensions(root) or_return

	ctx := Gltf_Doc {
		root = root,
		bin  = bin_chunk.? or_else nil,
	}
	defer gltf_doc_destroy(&ctx)
	ctx.buffer_views = parse_buffer_views(root, ctx.bin, allocator) or_return
	ctx.accessors = parse_accessors(root, allocator) or_return
	if meshes, ok := member_array(root, "meshes"); ok {
		ctx.meshes = meshes
	}

	return gltf_doc_bake(&ctx, allocator)
}

@(private = "file")
validate_asset_and_extensions :: proc(root: ^serde_json.Object) -> (err: mln_plugin.Error) {
	asset := member_object(root, "asset")
	if asset == nil {
		return mln_plugin.error_invalid_argument("glTF missing 'asset' object")
	}
	version, has_version := member_str(asset, "version")
	if !has_version {
		return mln_plugin.error_invalid_argument("glTF missing 'asset.version' string")
	}
	if !strings.has_prefix(version, "2.") {
		return mln_plugin.error_invalid_argumentf("unsupported glTF asset version '%s' (expected 2.x)", version)
	}

	if required := serde_json.object_member(root, "extensionsRequired"); required != nil {
		arr, ok := value_as_array(required)
		if !ok {
			return mln_plugin.error_invalid_argument("glTF 'extensionsRequired' must be an array")
		}
		for item in arr {
			ext, is_str := serde_json.value_as_str(item)
			if !is_str {
				return mln_plugin.error_invalid_argument("glTF 'extensionsRequired' entry must be a string")
			}
			if !slice.contains(SUPPORTED_EXTENSIONS, ext) {
				return mln_plugin.error_invalid_argumentf("unsupported required glTF extension '%s'", ext)
			}
		}
	}
	return nil
}

@(private = "file")
Buffer_View :: struct {
	byte_offset: int,
	byte_length: int,
	byte_stride: Maybe(int),
}

// derive(Debug)
@(private)
Component_Type :: enum {
	I8,
	U8,
	I16,
	U16,
	U32,
	F32,
}

@(private = "file")
component_type_from_gltf :: proc(code: u64) -> (type: Component_Type, err: mln_plugin.Error) {
	switch code {
	case 5120:
		return .I8, nil
	case 5121:
		return .U8, nil
	case 5122:
		return .I16, nil
	case 5123:
		return .U16, nil
	case 5125:
		return .U32, nil
	case 5126:
		return .F32, nil
	}
	return {}, mln_plugin.error_invalid_argumentf("unsupported accessor componentType %d", code)
}

@(private = "file")
component_type_byte_size :: proc(self: Component_Type) -> int {
	switch self {
	case .I8, .U8:
		return 1
	case .I16, .U16:
		return 2
	case .U32, .F32:
		return 4
	}
	return 0
}

// Whether `self` can hold indices.
@(private = "file")
component_type_is_unsigned :: proc(self: Component_Type) -> bool {
	return self == .U8 || self == .U16 || self == .U32
}

// derive(Debug)
@(private)
Accessor_Type :: enum {
	Scalar,
	Vec2,
	Vec3,
	Vec4,
	Mat2,
	Mat3,
	Mat4,
}

@(private = "file")
accessor_type_from_gltf :: proc(s: string) -> (type: Accessor_Type, err: mln_plugin.Error) {
	switch s {
	case "SCALAR":
		return .Scalar, nil
	case "VEC2":
		return .Vec2, nil
	case "VEC3":
		return .Vec3, nil
	case "VEC4":
		return .Vec4, nil
	case "MAT2":
		return .Mat2, nil
	case "MAT3":
		return .Mat3, nil
	case "MAT4":
		return .Mat4, nil
	}
	return {}, mln_plugin.error_invalid_argumentf("unsupported accessor type '%s'", s)
}

@(private = "file")
accessor_type_components :: proc(self: Accessor_Type) -> int {
	switch self {
	case .Scalar:
		return 1
	case .Vec2:
		return 2
	case .Vec3:
		return 3
	case .Vec4, .Mat2:
		return 4
	case .Mat3:
		return 9
	case .Mat4:
		return 16
	}
	return 0
}

@(private = "file")
Sparse_Accessor :: struct {
	count:                  int,
	indices_view:           int,
	indices_byte_offset:    int,
	indices_component_type: Component_Type,
	values_view:            int,
	values_byte_offset:     int,
}

@(private = "file")
Accessor :: struct {
	buffer_view:    Maybe(int),
	byte_offset:    int,
	component_type: Component_Type,
	normalized:     bool,
	count:          int,
	ty:             Accessor_Type,
	sparse:         Maybe(Sparse_Accessor),
}

// The document's buffer views, checked against the lengths of their buffers.
// `bin` is the BIN chunk's data, nil when the file has none. Returns memory
// from `allocator`.
@(private = "file")
parse_buffer_views :: proc(
	root: ^serde_json.Object,
	bin: []u8,
	allocator := context.allocator,
) -> (
	views: [dynamic]Buffer_View,
	err: mln_plugin.Error,
) {
	bin_len := len(bin)

	// Check buffer 0 (the GLB BIN buffer) declared byteLength if present.
	buffer_lens := make([dynamic]Maybe(int), allocator)
	defer delete(buffer_lens)
	if bufs, ok := member_array(root, "buffers"); ok {
		for &b, idx in bufs {
			obj := value_as_object(&b)
			if obj == nil {
				return nil, mln_plugin.error_invalid_argument("glTF buffer entry must be an object")
			}
			byte_length := read_usize(obj, "byteLength") or_return
			_, has_uri := member_str(obj, "uri")
			if idx == 0 && !has_uri {
				if byte_length > bin_len {
					return nil, mln_plugin.error_invalid_argumentf(
						"glTF buffer[0].byteLength (%d) exceeds BIN chunk length (%d)",
						byte_length,
						bin_len,
					)
				}
				append(&buffer_lens, byte_length)
			} else {
				// External or secondary buffers are not embedded in GLB.
				append(&buffer_lens, nil)
			}
		}
	}

	views_val := serde_json.object_member(root, "bufferViews")
	if views_val == nil {
		return nil, nil
	}
	views_array, ok := value_as_array(views_val)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("glTF 'bufferViews' must be an array")
	}

	out := make([dynamic]Buffer_View, 0, len(views_array), allocator)
	defer if err != nil {
		delete(out)
	}
	for &v, idx in views_array {
		obj := value_as_object(&v)
		if obj == nil {
			return nil, mln_plugin.error_invalid_argumentf("bufferView[%d] must be an object", idx)
		}
		buffer_idx := read_usize(obj, "buffer") or_return
		buf_len, embedded := (buffer_lens[buffer_idx] if buffer_idx < len(buffer_lens) else nil).?
		if !embedded {
			return nil, mln_plugin.error_invalid_argumentf(
				"bufferView[%d] references unsupported or missing buffer[%d]",
				idx,
				buffer_idx,
			)
		}
		byte_offset, _ := read_optional_usize(obj, "byteOffset") or_return
		byte_length := read_usize(obj, "byteLength") or_return
		end, overflow := intrinsics.overflow_add(byte_offset, byte_length)
		if overflow {
			return nil, mln_plugin.error_invalid_argumentf("bufferView[%d] byte range overflow", idx)
		}
		if end > buf_len {
			return nil, mln_plugin.error_invalid_argumentf(
				"bufferView[%d] range %d..%d exceeds buffer length %d",
				idx,
				byte_offset,
				end,
				buf_len,
			)
		}
		stride, has_stride := read_optional_usize(obj, "byteStride") or_return
		if has_stride && (!(stride >= 4 && stride <= 252) || stride % 4 != 0) {
			return nil, mln_plugin.error_invalid_argumentf("bufferView[%d] invalid byteStride %d", idx, stride)
		}
		view := Buffer_View {
			byte_offset = byte_offset,
			byte_length = byte_length,
		}
		if has_stride {
			view.byte_stride = stride
		}
		append(&out, view)
	}
	return out, nil
}

// Returns memory from `allocator`.
@(private = "file")
parse_accessors :: proc(
	root: ^serde_json.Object,
	allocator := context.allocator,
) -> (
	accessors: [dynamic]Accessor,
	err: mln_plugin.Error,
) {
	acc_val := serde_json.object_member(root, "accessors")
	if acc_val == nil {
		return nil, nil
	}
	accs, ok := value_as_array(acc_val)
	if !ok {
		return nil, mln_plugin.error_invalid_argument("glTF 'accessors' must be an array")
	}

	out := make([dynamic]Accessor, 0, len(accs), allocator)
	defer if err != nil {
		delete(out)
	}
	for &a, idx in accs {
		obj := value_as_object(&a)
		if obj == nil {
			return nil, mln_plugin.error_invalid_argumentf("accessor[%d] must be an object", idx)
		}
		acc: Accessor
		buffer_view, has_view := read_optional_usize(obj, "bufferView") or_return
		if has_view {
			acc.buffer_view = buffer_view
		}
		acc.byte_offset, _ = read_optional_usize(obj, "byteOffset") or_return
		comp_code, has_component := member_u64(obj, "componentType")
		if !has_component {
			return nil, mln_plugin.error_invalid_argumentf("accessor[%d] missing componentType", idx)
		}
		acc.component_type = component_type_from_gltf(comp_code) or_return
		acc.normalized = member_bool(obj, "normalized") or_else false
		acc.count = read_usize(obj, "count") or_return
		ty_str, has_type := member_str(obj, "type")
		if !has_type {
			return nil, mln_plugin.error_invalid_argumentf("accessor[%d] missing type", idx)
		}
		acc.ty = accessor_type_from_gltf(ty_str) or_return

		if sparse_val := serde_json.object_member(obj, "sparse"); sparse_val != nil {
			s_obj := value_as_object(sparse_val)
			if s_obj == nil {
				return nil, mln_plugin.error_invalid_argumentf("accessor[%d].sparse must be an object", idx)
			}
			sparse: Sparse_Accessor
			sparse.count = read_usize(s_obj, "count") or_return
			// The integers themselves: `read_usize` reads any two past
			// `max(int)` alike.
			s_count, _ := member_u64(s_obj, "count")
			count, _ := member_u64(obj, "count")
			if s_count > count {
				return nil, mln_plugin.error_invalid_argumentf(
					"accessor[%d].sparse.count (%d) exceeds accessor count (%d)",
					idx,
					s_count,
					count,
				)
			}
			idx_obj := member_object(s_obj, "indices")
			if idx_obj == nil {
				return nil, mln_plugin.error_invalid_argumentf("accessor[%d].sparse missing indices", idx)
			}
			val_obj := member_object(s_obj, "values")
			if val_obj == nil {
				return nil, mln_plugin.error_invalid_argumentf("accessor[%d].sparse missing values", idx)
			}
			idx_comp, has_index_component := member_u64(idx_obj, "componentType")
			if !has_index_component {
				return nil, mln_plugin.error_invalid_argumentf(
					"accessor[%d].sparse.indices missing componentType",
					idx,
				)
			}
			sparse.indices_component_type = component_type_from_gltf(idx_comp) or_return
			if !component_type_is_unsigned(sparse.indices_component_type) {
				return nil, mln_plugin.error_invalid_argumentf(
					"accessor[%d].sparse.indices must be unsigned integer",
					idx,
				)
			}
			sparse.indices_view = read_usize(idx_obj, "bufferView") or_return
			sparse.indices_byte_offset, _ = read_optional_usize(idx_obj, "byteOffset") or_return
			sparse.values_view = read_usize(val_obj, "bufferView") or_return
			sparse.values_byte_offset, _ = read_optional_usize(val_obj, "byteOffset") or_return
			acc.sparse = sparse
		}

		append(&out, acc)
	}
	return out, nil
}

@(private = "file")
Gltf_Doc :: struct {
	root:         ^serde_json.Object, // Borrowed: valid until `parse_glb` frees the JSON document.
	bin:          []u8, // Borrowed: valid until the bytes `parse_glb` read are freed.
	buffer_views: [dynamic]Buffer_View, // Owned.
	accessors:    [dynamic]Accessor, // Owned.
	// The document's meshes, looked up once: each node that names a mesh asks
	// for them, and a `serde_json.Object` finds a member by comparing keys, not
	// by hashing, so a file of many nodes and root members would take minutes.
	// Borrowed as `root` is.
	meshes:       Maybe([]serde_json.Value),
}

@(private = "file")
gltf_doc_destroy :: proc(self: ^Gltf_Doc) {
	delete(self.buffer_views)
	delete(self.accessors)
	self^ = {}
}

@(private = "file")
Bake_State :: struct {
	vertices:          [dynamic]Model_Vertex, // Owned.
	indices:           [dynamic]u16, // Owned.
	primitives:        [dynamic]Decoded_Primitive, // Owned.
	// The primitives of the scene's meshes reached so far, whatever they
	// yielded.
	source_primitives: int,
	// The array is owned; its slices are borrowed: valid until the bytes
	// `parse_glb` read are freed.
	images:            [dynamic][]u8,
	image_map:         map[int]u32, // Owned.
	material_names:    [dynamic]string, // Owned, with its strings.
	// Owned. Its keys are borrowed: `material_names`' strings.
	material_name_map: map[string]u32,
	// The primitives of each mesh reached so far, for the reason that
	// `Gltf_Doc.meshes` is looked up once. Owned; its slices are borrowed:
	// valid until `parse_glb` frees the JSON document.
	mesh_primitives:   map[int][]serde_json.Value,
	// The allocator of everything the state owns.
	allocator:         runtime.Allocator,
}

@(private = "file")
bake_state_destroy :: proc(self: ^Bake_State) {
	delete(self.vertices)
	delete(self.indices)
	delete(self.primitives)
	delete(self.images)
	delete(self.image_map)
	// Before the names its keys borrow.
	delete(self.material_name_map)
	for name in self.material_names {
		delete(name, self.allocator)
	}
	delete(self.material_names)
	delete(self.mesh_primitives)
	self^ = {}
}

// The model's images borrow the document's BIN chunk; the rest is memory from
// `allocator`: free the model with `decoded_model_destroy`.
@(private = "file")
gltf_doc_bake :: proc(
	self: ^Gltf_Doc,
	allocator := context.allocator,
) -> (
	model: Decoded_Model,
	err: mln_plugin.Error,
) {
	scenes, has_scenes := member_array(self.root, "scenes")
	nodes, has_nodes := member_array(self.root, "nodes")

	if !has_nodes {
		return {}, mln_plugin.error_invalid_argument("glTF contains no nodes")
	}

	if !has_scenes || len(scenes) == 0 {
		return {}, mln_plugin.error_invalid_argument("glTF contains no scenes")
	}
	// 0 when the document names none.
	scene_idx, _ := read_optional_usize(self.root, "scene") or_return
	scene := value_as_object(value_at(scenes, scene_idx))
	if scene == nil {
		return {}, mln_plugin.error_invalid_argumentf("glTF scene index %d out of bounds", scene_idx)
	}
	scene_nodes, has_scene_nodes := member_array(scene, "nodes")
	if !has_scene_nodes {
		return {}, mln_plugin.error_invalid_argument("glTF default scene has no nodes")
	}
	root_node_indices := make([dynamic]int, 0, len(scene_nodes), allocator)
	defer delete(root_node_indices)
	for &n in scene_nodes {
		idx := value_to_usize(&n, "scene node index") or_return
		append(&root_node_indices, idx)
	}

	visited := make([]bool, len(nodes), allocator)
	defer delete(visited, allocator)
	state := Bake_State {
		vertices          = make([dynamic]Model_Vertex, allocator),
		indices           = make([dynamic]u16, allocator),
		primitives        = make([dynamic]Decoded_Primitive, allocator),
		images            = make([dynamic][]u8, allocator),
		image_map         = make(map[int]u32, allocator),
		material_names    = make([dynamic]string, allocator),
		material_name_map = make(map[string]u32, allocator),
		mesh_primitives   = make(map[int][]serde_json.Value, allocator),
		allocator         = allocator,
	}
	defer bake_state_destroy(&state)

	for root_idx in root_node_indices {
		gltf_doc_visit_node(self, nodes, root_idx, linalg.MATRIX4F32_IDENTITY, 0, visited, &state) or_return
	}

	if len(state.primitives) == 0 {
		return {}, mln_plugin.error_invalid_argument("glTF scene produced no renderable triangle primitives")
	}

	decoded := Decoded_Model {
		vertices       = state.vertices,
		indices        = state.indices,
		primitives     = state.primitives,
		images         = state.images,
		material_names = state.material_names,
		allocator      = allocator,
	}
	// Moved into the model.
	state.vertices = nil
	state.indices = nil
	state.primitives = nil
	state.images = nil
	state.material_names = nil
	return decoded, nil
}

@(private = "file")
gltf_doc_visit_node :: proc(
	self: ^Gltf_Doc,
	nodes: []serde_json.Value,
	node_idx: int,
	parent_world: matrix[4, 4]f32,
	depth: int,
	visited: []bool,
	state: ^Bake_State,
) -> (
	err: mln_plugin.Error,
) {
	if depth > MAX_NODE_DEPTH {
		return mln_plugin.error_invalid_argument("glTF node hierarchy exceeds maximum depth")
	}
	if node_idx >= len(visited) {
		return mln_plugin.error_invalid_argumentf("glTF node index %d out of bounds", node_idx)
	}
	if visited[node_idx] {
		return mln_plugin.error_invalid_argumentf(
			"glTF node %d referenced more than once (cycle or DAG reuse)",
			node_idx,
		)
	}
	visited[node_idx] = true

	node := value_as_object(value_at(nodes, node_idx))
	if node == nil {
		return mln_plugin.error_invalid_argumentf("glTF node[%d] must be an object", node_idx)
	}

	local := parse_node_transform(node) or_return
	world := glam.mat4_mul_mat4(parent_world, local)

	if mesh_idx, ok := read_optional_usize(node, "mesh") or_return; ok {
		gltf_doc_bake_mesh(self, mesh_idx, world, state) or_return
	}

	if children_val := serde_json.object_member(node, "children"); children_val != nil {
		children, ok := value_as_array(children_val)
		if !ok {
			return mln_plugin.error_invalid_argumentf("node[%d].children must be an array", node_idx)
		}
		for &child in children {
			child_idx := value_to_usize(&child, "child node index") or_return
			gltf_doc_visit_node(self, nodes, child_idx, world, depth + 1, visited, state) or_return
		}
	}

	return nil
}

@(private = "file")
gltf_doc_bake_mesh :: proc(
	self: ^Gltf_Doc,
	mesh_idx: int,
	world: matrix[4, 4]f32,
	state: ^Bake_State,
) -> (
	err: mln_plugin.Error,
) {
	meshes, ok := self.meshes.?
	if !ok {
		return mln_plugin.error_invalid_argument("glTF references a mesh but 'meshes' is missing")
	}
	primitives, reached := state.mesh_primitives[mesh_idx]
	if !reached {
		mesh := value_as_object(value_at(meshes, mesh_idx))
		if mesh == nil {
			return mln_plugin.error_invalid_argumentf("glTF mesh index %d out of bounds", mesh_idx)
		}
		has_primitives: bool
		primitives, has_primitives = member_array(mesh, "primitives")
		if !has_primitives {
			return mln_plugin.error_invalid_argumentf("glTF mesh[%d] missing primitives", mesh_idx)
		}
		state.mesh_primitives[mesh_idx] = primitives
	}

	for &prim_val in primitives {
		prim := value_as_object(&prim_val)
		if prim == nil {
			return mln_plugin.error_invalid_argument("glTF mesh primitive must be an object")
		}
		gltf_doc_bake_primitive(self, prim, world, state) or_return
	}
	return nil
}

@(private = "file")
gltf_doc_bake_primitive :: proc(
	self: ^Gltf_Doc,
	prim: ^serde_json.Object,
	world: matrix[4, 4]f32,
	state: ^Bake_State,
) -> (
	err: mln_plugin.Error,
) {
	// A primitive that yields nothing still costs reaching it, once for
	// each node that names its mesh, and reading its accessors if it is
	// of triangles: it counts toward the cap as one that draws does.
	state.source_primitives += 1
	check_caps(0, 0, state.source_primitives) or_return
	// Mode defaults to 4 (TRIANGLES). Non-triangle modes (POINTS/LINES) are skipped.
	mode := member_u64(prim, "mode") or_else 4
	if mode < 4 || mode > 6 {
		return nil
	}

	// What this proc frees again comes from the state's allocator too.
	allocator := state.allocator
	attrs := member_object(prim, "attributes")
	if attrs == nil {
		return mln_plugin.error_invalid_argument("glTF primitive missing 'attributes'")
	}
	pos_acc := read_usize(attrs, "POSITION") or_return
	positions := gltf_doc_read_vec3_accessor(self, pos_acc, allocator) or_return
	defer delete(positions)
	if len(positions) == 0 {
		return nil
	}
	for p in positions {
		if !glam.vec3_is_finite(p) {
			return mln_plugin.error_invalid_argument("glTF POSITION contains non-finite coordinate")
		}
	}
	src_vertex_count := len(positions)

	// Empty without a `NORMAL` accessor: there is at least one position, and
	// each of these has as many elements.
	normals: [dynamic][3]f32
	defer delete(normals)
	if norm_acc, ok := read_optional_usize(attrs, "NORMAL") or_return; ok {
		normals = gltf_doc_read_vec3_accessor(self, norm_acc, allocator) or_return
		if len(normals) != src_vertex_count {
			return mln_plugin.error_invalid_argument("glTF NORMAL count does not match POSITION count")
		}
	}

	texcoords: [dynamic][2]f32
	defer delete(texcoords)
	if uv_acc, ok := read_optional_usize(attrs, "TEXCOORD_0") or_return; ok {
		texcoords = gltf_doc_read_vec2_accessor(self, uv_acc, allocator) or_return
		if len(texcoords) != src_vertex_count {
			return mln_plugin.error_invalid_argument("glTF TEXCOORD_0 count does not match POSITION count")
		}
	}

	colors: [dynamic][4]u8
	defer delete(colors)
	if col_acc, ok := read_optional_usize(attrs, "COLOR_0") or_return; ok {
		colors = gltf_doc_read_color_accessor(self, col_acc, allocator) or_return
		if len(colors) != src_vertex_count {
			return mln_plugin.error_invalid_argument("glTF COLOR_0 count does not match POSITION count")
		}
	}

	raw_indices: [dynamic]u32
	defer delete(raw_indices)
	if idx_acc, ok := read_optional_usize(prim, "indices") or_return; ok {
		raw_indices = gltf_doc_read_index_accessor(self, idx_acc, allocator) or_return
		for i in raw_indices {
			if int(i) >= src_vertex_count {
				return mln_plugin.error_invalid_argumentf(
					"glTF primitive index %d out of bounds for %d vertices",
					i,
					src_vertex_count,
				)
			}
		}
	} else {
		if src_vertex_count > MAX_MODEL_INDICES {
			return mln_plugin.error_invalid_argument("glTF primitive exceeds maximum index count")
		}
		raw_indices = make([dynamic]u32, src_vertex_count, allocator)
		for &index, i in raw_indices {
			index = u32(i)
		}
	}

	triangles := assemble_triangles(mode, raw_indices[:], allocator) or_return
	defer delete(triangles)
	if len(triangles) == 0 {
		return nil
	}

	det := glam.mat4_determinant(world)
	flip_winding := det < 0.0
	if flip_winding {
		for &tri in triangles {
			tri[1], tri[2] = tri[2], tri[1]
		}
	}

	normal_mat := normal_matrix_from_mat4(world, det)
	mat_idx: Maybe(int)
	if index, ok := read_optional_usize(prim, "material") or_return; ok {
		mat_idx = index
	}
	material := gltf_doc_parse_material(self, mat_idx, state) or_return

	// The baked normal of a source normal; the up axis for one that has no
	// direction.
	baked_normal :: proc(normal_mat: matrix[3, 3]f32, raw_n: [3]f32) -> [3]f32 {
		if !glam.vec3_is_finite(raw_n) {
			return {0, 1, 0}
		}
		return glam.vec3_try_normalize(glam.mat3_mul_vec3(normal_mat, raw_n)) or_else {0, 1, 0}
	}
	uv_at :: proc(texcoords: [][2]f32, i: int) -> [2]f32 {
		if len(texcoords) == 0 || !glam.vec2_is_finite(texcoords[i]) {
			return {0.0, 0.0}
		}
		return texcoords[i]
	}
	color_at :: proc(colors: [][4]u8, i: int) -> [4]u8 {
		return colors[i] if len(colors) != 0 else {255, 255, 255, 255}
	}

	if len(normals) != 0 {
		if src_vertex_count <= MAX_CHUNK_VERTICES {
			// Fast path: preserve vertex sharing directly in one u16-indexed primitive.
			check_caps(
				intrinsics.saturating_add(len(state.vertices), src_vertex_count),
				intrinsics.saturating_add(len(state.indices), len(triangles) * 3),
				intrinsics.saturating_add(len(state.primitives), 1),
			) or_return
			first_vertex := u32(len(state.vertices))
			first_index := u32(len(state.indices))

			for raw_n, i in normals {
				pos := glam.mat4_transform_point3(world, positions[i])
				n := baked_normal(normal_mat, raw_n)
				append(&state.vertices, model_vertex_make(pos, n, uv_at(texcoords[:], i), color_at(colors[:], i)))
			}
			for tri in triangles {
				append(&state.indices, u16(tri[0]), u16(tri[1]), u16(tri[2]))
			}
			append(
				&state.primitives,
				parsed_material_to_primitive(
					&material,
					first_vertex,
					u32(src_vertex_count),
					first_index,
					u32(len(state.indices)) - first_index,
				),
			)
		} else {
			// Large mesh: split into <= 65,535-vertex u16 chunks while preserving sharing per chunk.
			remap := make(map[u32]u16, allocator)
			defer delete(remap)
			chunk_first_vertex := u32(len(state.vertices))
			chunk_first_index := u32(len(state.indices))
			chunk_vert_count := 0

			for tri in triangles {
				needed := int(tri[0] not_in remap) + int(tri[1] not_in remap) + int(tri[2] not_in remap)
				if chunk_vert_count + needed > MAX_CHUNK_VERTICES && chunk_vert_count > 0 {
					check_caps(len(state.vertices), len(state.indices), len(state.primitives) + 1) or_return
					append(
						&state.primitives,
						parsed_material_to_primitive(
							&material,
							chunk_first_vertex,
							u32(chunk_vert_count),
							chunk_first_index,
							u32(len(state.indices)) - chunk_first_index,
						),
					)
					clear(&remap)
					chunk_first_vertex = u32(len(state.vertices))
					chunk_first_index = u32(len(state.indices))
					chunk_vert_count = 0
				}
				check_caps(
					intrinsics.saturating_add(len(state.vertices), needed),
					intrinsics.saturating_add(len(state.indices), 3),
					intrinsics.saturating_add(len(state.primitives), 1),
				) or_return
				for idx in tri {
					local, existing := remap[idx]
					if !existing {
						local = u16(chunk_vert_count)
						remap[idx] = local
						chunk_vert_count += 1
						i := int(idx)
						pos := glam.mat4_transform_point3(world, positions[i])
						n := baked_normal(normal_mat, normals[i])
						append(
							&state.vertices,
							model_vertex_make(pos, n, uv_at(texcoords[:], i), color_at(colors[:], i)),
						)
					}
					append(&state.indices, local)
				}
			}
			if chunk_vert_count > 0 {
				check_caps(len(state.vertices), len(state.indices), len(state.primitives) + 1) or_return
				append(
					&state.primitives,
					parsed_material_to_primitive(
						&material,
						chunk_first_vertex,
						u32(chunk_vert_count),
						chunk_first_index,
						u32(len(state.indices)) - chunk_first_index,
					),
				)
			}
		}
	} else {
		// Flat-shaded path per glTF 2.0 section 3.7.2.1: compute face normals from baked CCW triangles.
		max_tris_per_chunk :: MAX_CHUNK_VERTICES / 3
		for chunk_start := 0; chunk_start < len(triangles); chunk_start += max_tris_per_chunk {
			tri_chunk := triangles[chunk_start:min(chunk_start + max_tris_per_chunk, len(triangles))]
			vcount := len(tri_chunk) * 3
			check_caps(
				intrinsics.saturating_add(len(state.vertices), vcount),
				intrinsics.saturating_add(len(state.indices), vcount),
				intrinsics.saturating_add(len(state.primitives), 1),
			) or_return
			first_vertex := u32(len(state.vertices))
			first_index := u32(len(state.indices))
			for tri, t_idx in tri_chunk {
				corners: [3][3]f32
				for i, corner in tri {
					corners[corner] = glam.mat4_transform_point3(world, positions[i])
				}
				pa, pb, pc := corners[0], corners[1], corners[2]
				face_n := glam.vec3_try_normalize(linalg.cross(pb - pa, pc - pa)) or_else {0, 1, 0}
				base := u16(t_idx * 3)
				for i, corner in tri {
					append(
						&state.vertices,
						model_vertex_make(
							corners[corner],
							face_n,
							uv_at(texcoords[:], int(i)),
							color_at(colors[:], int(i)),
						),
					)
					append(&state.indices, base + u16(corner))
				}
			}
			append(
				&state.primitives,
				parsed_material_to_primitive(&material, first_vertex, u32(vcount), first_index, u32(vcount)),
			)
		}
	}

	return nil
}

@(private = "file")
gltf_doc_parse_material :: proc(
	self: ^Gltf_Doc,
	mat_idx: Maybe(int),
	state: ^Bake_State,
) -> (
	material: Parsed_Material,
	err: mln_plugin.Error,
) {
	index, ok := mat_idx.?
	if !ok {
		return PARSED_MATERIAL_DEFAULT, nil
	}
	materials, has_materials := member_array(self.root, "materials")
	if !has_materials {
		return {}, mln_plugin.error_invalid_argument("glTF references a material but 'materials' is missing")
	}
	mat := value_as_object(value_at(materials, index))
	if mat == nil {
		return {}, mln_plugin.error_invalid_argumentf("glTF material index %d out of bounds", index)
	}

	parsed := PARSED_MATERIAL_DEFAULT

	if pbr := member_object(mat, "pbrMetallicRoughness"); pbr != nil {
		if factor := serde_json.object_member(pbr, "baseColorFactor"); factor != nil {
			arr := read_f32_array(4, factor, "baseColorFactor") or_return
			for v, i in arr {
				parsed.base_color_factor[i] = support.clamp_nan(v, 0.0, 1.0)
			}
		}
		if tex_info := member_object(pbr, "baseColorTexture"); tex_info != nil {
			tex_idx := read_usize(tex_info, "index") or_return
			parsed.image_index, parsed.sampler_flags = gltf_doc_resolve_texture(self, tex_idx, state) or_return
		}
	}

	if emissive := serde_json.object_member(mat, "emissiveFactor"); emissive != nil {
		arr := read_f32_array(3, emissive, "emissiveFactor") or_return
		for v, i in arr {
			parsed.emissive_factor[i] = support.clamp_nan(v, 0.0, 1.0)
		}
	}

	if mode, has_mode := member_str(mat, "alphaMode"); has_mode {
		switch mode {
		case "OPAQUE":
			parsed.alpha_mode = ALPHA_MODE_OPAQUE
		case "MASK":
			parsed.alpha_mode = ALPHA_MODE_MASK
		case "BLEND":
			parsed.alpha_mode = ALPHA_MODE_BLEND
		case:
			return {}, mln_plugin.error_invalid_argumentf("invalid glTF alphaMode '%s'", mode)
		}
	}

	if cutoff, has_cutoff := member_f64(mat, "alphaCutoff"); has_cutoff && support.is_finite(cutoff) {
		parsed.alpha_cutoff = support.clamp_nan(f32(cutoff), 0.0, 1.0)
	}

	parsed.double_sided = member_bool(mat, "doubleSided") or_else false
	exts := member_object(mat, "extensions")
	parsed.unlit = exts != nil && serde_json.object_contains_key(exts^, "KHR_materials_unlit")
	if name, has_name := member_str(mat, "name"); has_name && name != "" {
		idx, existing := state.material_name_map[name]
		if !existing {
			idx = u32(len(state.material_names))
			owned := strings.clone(name, state.allocator)
			append(&state.material_names, owned)
			state.material_name_map[owned] = idx
		}
		parsed.material_name_index = idx
	}

	return parsed, nil
}

@(private = "file")
gltf_doc_resolve_texture :: proc(
	self: ^Gltf_Doc,
	tex_idx: int,
	state: ^Bake_State,
) -> (
	img_slot: u32,
	sampler_flags: Sampler_Flags,
	err: mln_plugin.Error,
) {
	textures, has_textures := member_array(self.root, "textures")
	if !has_textures {
		return 0, {}, mln_plugin.error_invalid_argument("glTF references a texture but 'textures' is missing")
	}
	tex := value_as_object(value_at(textures, tex_idx))
	if tex == nil {
		return 0, {}, mln_plugin.error_invalid_argumentf("glTF texture index %d out of bounds", tex_idx)
	}

	src_idx, has_source := read_optional_usize(tex, "source") or_return
	if !has_source {
		return NO_IMAGE, {}, nil
	}

	existing: bool
	img_slot, existing = state.image_map[src_idx]
	if !existing {
		if len(state.images) >= MAX_MODEL_IMAGES {
			return 0, {}, mln_plugin.error_invalid_argumentf("glTF exceeds maximum embedded images (%d)", MAX_MODEL_IMAGES)
		}
		images, has_images := member_array(self.root, "images")
		if !has_images {
			return 0, {}, mln_plugin.error_invalid_argument("glTF references an image but 'images' is missing")
		}
		img := value_as_object(value_at(images, src_idx))
		if img == nil {
			return 0, {}, mln_plugin.error_invalid_argumentf("glTF image index %d out of bounds", src_idx)
		}
		view_idx, view_err := read_usize(img, "bufferView")
		if view_err != nil {
			return 0, {}, mln_plugin.error_invalid_argumentf("glTF image[%d] must reference an embedded bufferView in GLB", src_idx)
		}
		if view_idx >= len(self.buffer_views) {
			return 0, {}, mln_plugin.error_invalid_argumentf("glTF image[%d] invalid bufferView %d", src_idx, view_idx)
		}
		view := &self.buffer_views[view_idx]
		// The view lies in its buffer, so the sum does not overflow.
		img_bytes, in_bin := get_range(self.bin, view.byte_offset, view.byte_offset + view.byte_length)
		if !in_bin {
			return 0, {}, mln_plugin.error_invalid_argument("glTF image bufferView out of bounds")
		}
		img_slot = u32(len(state.images))
		append(&state.images, img_bytes)
		state.image_map[src_idx] = img_slot
	}

	if sampler_idx, ok := read_optional_usize(tex, "sampler") or_return; ok {
		samplers, _ := member_array(self.root, "samplers")
		if sampler := value_as_object(value_at(samplers, sampler_idx)); sampler != nil {
			mag, has_mag := member_u64(sampler, "magFilter")
			min_, has_min := member_u64(sampler, "minFilter")
			if (has_mag && mag == 9728) || (!has_mag && has_min && (min_ == 9728 || min_ == 9984 || min_ == 9986)) {
				sampler_flags += {.Nearest}
			}
			if (member_u64(sampler, "wrapS") or_else 0) == 33071 {
				sampler_flags += {.Clamp_U}
			}
			if (member_u64(sampler, "wrapT") or_else 0) == 33071 {
				sampler_flags += {.Clamp_V}
			}
		}
	}

	return img_slot, sampler_flags, nil
}

// The BIN bytes of `acc` from its first element, and the distance between its
// elements; none when it has no buffer view. The slice borrows the BIN chunk.
@(private = "file")
gltf_doc_accessor_slice :: proc(
	self: ^Gltf_Doc,
	acc: ^Accessor,
) -> (
	slice_: []u8,
	stride: int,
	ok: bool,
	err: mln_plugin.Error,
) {
	elem_size, size_overflow := intrinsics.overflow_mul(
		accessor_type_components(acc.ty),
		component_type_byte_size(acc.component_type),
	)
	if size_overflow {
		return nil, 0, false, mln_plugin.error_invalid_argument("accessor element size overflow")
	}
	view_idx, has_view := acc.buffer_view.?
	if !has_view {
		return nil, 0, false, nil
	}
	if view_idx >= len(self.buffer_views) {
		return nil, 0, false, mln_plugin.error_invalid_argumentf("accessor references invalid bufferView %d", view_idx)
	}
	view := &self.buffer_views[view_idx]
	stride = view.byte_stride.? or_else elem_size
	if stride < elem_size {
		return nil, 0, false, mln_plugin.error_invalid_argument(
			"bufferView byteStride smaller than accessor element size",
		)
	}
	if acc.count > 0 {
		span, span_overflow := intrinsics.overflow_mul(acc.count - 1, stride)
		last_elem_start, start_overflow := intrinsics.overflow_add(span, acc.byte_offset)
		if span_overflow || start_overflow {
			return nil, 0, false, mln_plugin.error_invalid_argument("accessor byte span overflow")
		}
		end, end_overflow := intrinsics.overflow_add(last_elem_start, elem_size)
		if end_overflow {
			return nil, 0, false, mln_plugin.error_invalid_argument("accessor byte end overflow")
		}
		if end > view.byte_length {
			return nil, 0, false, mln_plugin.error_invalid_argumentf(
				"accessor exceeds bufferView byteLength (%d > %d)",
				end,
				view.byte_length,
			)
		}
	}
	start, start_overflow := intrinsics.overflow_add(view.byte_offset, acc.byte_offset)
	if start_overflow {
		return nil, 0, false, mln_plugin.error_invalid_argument("accessor global offset overflow")
	}
	end, end_overflow := intrinsics.overflow_add(view.byte_offset, view.byte_length)
	if end_overflow {
		return nil, 0, false, mln_plugin.error_invalid_argument("bufferView end overflow")
	}
	in_bin: bool
	slice_, in_bin = get_range(self.bin, start, end)
	if !in_bin {
		return nil, 0, false, mln_plugin.error_invalid_argument("accessor slice out of BIN bounds")
	}
	return slice_, stride, true, nil
}

// Returns memory from `allocator`.
@(private = "file")
gltf_doc_read_accessor_floats :: proc(
	self: ^Gltf_Doc,
	acc_idx: int,
	expected_ty: Accessor_Type,
	allocator := context.allocator,
) -> (
	floats: [dynamic]f32,
	err: mln_plugin.Error,
) {
	if acc_idx >= len(self.accessors) {
		return nil, mln_plugin.error_invalid_argumentf("accessor index %d out of bounds", acc_idx)
	}
	acc := &self.accessors[acc_idx]
	if acc.ty != expected_ty {
		return nil, mln_plugin.error_invalid_argumentf(
			"accessor[%d] type %s does not match expected %s",
			acc_idx,
			accessor_type_debug_names[acc.ty],
			accessor_type_debug_names[expected_ty],
		)
	}
	if acc.count > MAX_MODEL_VERTICES {
		return nil, mln_plugin.error_invalid_argumentf(
			"accessor[%d] count (%d) exceeds limit (%d)",
			acc_idx,
			acc.count,
			MAX_MODEL_VERTICES,
		)
	}
	comps := accessor_type_components(acc.ty)
	total, overflow := intrinsics.overflow_mul(acc.count, comps)
	if overflow {
		return nil, mln_plugin.error_invalid_argument("accessor float count overflow")
	}
	out := make([dynamic]f32, total, allocator)
	defer if err != nil {
		delete(out)
	}

	if slice_, stride, ok := gltf_doc_accessor_slice(self, acc) or_return; ok {
		for i in 0 ..< acc.count {
			base := i * stride
			for c_ in 0 ..< comps {
				off := base + c_ * component_type_byte_size(acc.component_type)
				out[i * comps + c_] = read_component_f32(slice_, off, acc.component_type, acc.normalized) or_return
			}
		}
	}

	if sparse, ok := &acc.sparse.?; ok {
		gltf_doc_apply_sparse_floats(self, acc, sparse, out[:]) or_return
	}

	return out, nil
}

@(private = "file")
gltf_doc_apply_sparse_floats :: proc(
	self: ^Gltf_Doc,
	acc: ^Accessor,
	sparse: ^Sparse_Accessor,
	out: []f32,
) -> (
	err: mln_plugin.Error,
) {
	if sparse.count == 0 {
		return nil
	}
	comps := accessor_type_components(acc.ty)
	idx_stride := component_type_byte_size(sparse.indices_component_type)
	idx_slice := gltf_doc_sparse_view_slice(
		self,
		sparse.indices_view,
		sparse.indices_byte_offset,
		sparse.count,
		idx_stride,
	) or_return
	val_stride := comps * component_type_byte_size(acc.component_type)
	val_slice := gltf_doc_sparse_view_slice(
		self,
		sparse.values_view,
		sparse.values_byte_offset,
		sparse.count,
		val_stride,
	) or_return

	for s in 0 ..< sparse.count {
		target_idx := int(read_uint(idx_slice, s * idx_stride, sparse.indices_component_type) or_return)
		if target_idx >= acc.count {
			return mln_plugin.error_invalid_argument("sparse accessor index out of bounds")
		}
		val_base := s * val_stride
		for c_ in 0 ..< comps {
			off := val_base + c_ * component_type_byte_size(acc.component_type)
			out[target_idx * comps + c_] = read_component_f32(
				val_slice,
				off,
				acc.component_type,
				acc.normalized,
			) or_return
		}
	}
	return nil
}

// The slice borrows the BIN chunk.
@(private = "file")
gltf_doc_sparse_view_slice :: proc(
	self: ^Gltf_Doc,
	view_idx: int,
	byte_offset: int,
	count: int,
	elem_size: int,
) -> (
	slice_: []u8,
	err: mln_plugin.Error,
) {
	if view_idx >= len(self.buffer_views) {
		return nil, mln_plugin.error_invalid_argumentf("sparse bufferView %d out of bounds", view_idx)
	}
	view := &self.buffer_views[view_idx]
	if view.byte_stride != nil {
		return nil, mln_plugin.error_invalid_argument("sparse bufferView must not define byteStride")
	}
	bytes_, bytes_overflow := intrinsics.overflow_mul(count, elem_size)
	span, span_overflow := intrinsics.overflow_add(bytes_, byte_offset)
	if bytes_overflow || span_overflow {
		return nil, mln_plugin.error_invalid_argument("sparse byte span overflow")
	}
	if span > view.byte_length {
		return nil, mln_plugin.error_invalid_argument("sparse bufferView slice exceeds byteLength")
	}
	start, start_overflow := intrinsics.overflow_add(view.byte_offset, byte_offset)
	if start_overflow {
		return nil, mln_plugin.error_invalid_argument("sparse offset overflow")
	}
	end, end_overflow := intrinsics.overflow_add(view.byte_offset, span)
	if end_overflow {
		return nil, mln_plugin.error_invalid_argument("sparse end overflow")
	}
	in_bin: bool
	slice_, in_bin = get_range(self.bin, start, end)
	if !in_bin {
		return nil, mln_plugin.error_invalid_argument("sparse slice out of BIN bounds")
	}
	return slice_, nil
}

// Returns memory from `allocator`.
@(private = "file")
gltf_doc_read_vec3_accessor :: proc(
	self: ^Gltf_Doc,
	acc_idx: int,
	allocator := context.allocator,
) -> (
	vectors: [dynamic][3]f32,
	err: mln_plugin.Error,
) {
	floats := gltf_doc_read_accessor_floats(self, acc_idx, .Vec3, allocator) or_return
	defer delete(floats)
	out := make([dynamic][3]f32, len(floats) / 3, allocator)
	for &v, i in out {
		v = {floats[i * 3], floats[i * 3 + 1], floats[i * 3 + 2]}
	}
	return out, nil
}

// Returns memory from `allocator`.
@(private = "file")
gltf_doc_read_vec2_accessor :: proc(
	self: ^Gltf_Doc,
	acc_idx: int,
	allocator := context.allocator,
) -> (
	vectors: [dynamic][2]f32,
	err: mln_plugin.Error,
) {
	floats := gltf_doc_read_accessor_floats(self, acc_idx, .Vec2, allocator) or_return
	defer delete(floats)
	out := make([dynamic][2]f32, len(floats) / 2, allocator)
	for &v, i in out {
		v = {floats[i * 2], floats[i * 2 + 1]}
	}
	return out, nil
}

// Returns memory from `allocator`.
@(private = "file")
gltf_doc_read_color_accessor :: proc(
	self: ^Gltf_Doc,
	acc_idx: int,
	allocator := context.allocator,
) -> (
	colors: [dynamic][4]u8,
	err: mln_plugin.Error,
) {
	if acc_idx >= len(self.accessors) {
		return nil, mln_plugin.error_invalid_argumentf("accessor index %d out of bounds", acc_idx)
	}
	acc := &self.accessors[acc_idx]
	#partial switch acc.ty {
	case .Vec3:
		floats := gltf_doc_read_accessor_floats(self, acc_idx, .Vec3, allocator) or_return
		defer delete(floats)
		out := make([dynamic][4]u8, len(floats) / 3, allocator)
		for &color, i in out {
			c_ := floats[i * 3:][:3]
			color = {to_u8_color(c_[0]), to_u8_color(c_[1]), to_u8_color(c_[2]), 255}
		}
		return out, nil
	case .Vec4:
		floats := gltf_doc_read_accessor_floats(self, acc_idx, .Vec4, allocator) or_return
		defer delete(floats)
		out := make([dynamic][4]u8, len(floats) / 4, allocator)
		for &color, i in out {
			c_ := floats[i * 4:][:4]
			color = {to_u8_color(c_[0]), to_u8_color(c_[1]), to_u8_color(c_[2]), to_u8_color(c_[3])}
		}
		return out, nil
	case:
		return nil, mln_plugin.error_invalid_argumentf(
			"glTF COLOR_0 must be VEC3 or VEC4, got %s",
			accessor_type_debug_names[acc.ty],
		)
	}
}

// Returns memory from `allocator`.
@(private = "file")
gltf_doc_read_index_accessor :: proc(
	self: ^Gltf_Doc,
	acc_idx: int,
	allocator := context.allocator,
) -> (
	indices: [dynamic]u32,
	err: mln_plugin.Error,
) {
	if acc_idx >= len(self.accessors) {
		return nil, mln_plugin.error_invalid_argumentf("index accessor %d out of bounds", acc_idx)
	}
	acc := &self.accessors[acc_idx]
	if acc.ty != .Scalar {
		return nil, mln_plugin.error_invalid_argument("glTF index accessor must be SCALAR")
	}
	if !component_type_is_unsigned(acc.component_type) {
		return nil, mln_plugin.error_invalid_argument("glTF index accessor must be unsigned integer")
	}
	if acc.count > MAX_MODEL_INDICES {
		return nil, mln_plugin.error_invalid_argumentf(
			"index accessor count (%d) exceeds limit (%d)",
			acc.count,
			MAX_MODEL_INDICES,
		)
	}
	out := make([dynamic]u32, acc.count, allocator)
	defer if err != nil {
		delete(out)
	}
	if slice_, stride, ok := gltf_doc_accessor_slice(self, acc) or_return; ok {
		for &dst, i in out {
			dst = read_uint(slice_, i * stride, acc.component_type) or_return
		}
	}
	if sparse, ok := acc.sparse.?; ok && sparse.count > 0 {
		idx_stride := component_type_byte_size(sparse.indices_component_type)
		idx_slice := gltf_doc_sparse_view_slice(
			self,
			sparse.indices_view,
			sparse.indices_byte_offset,
			sparse.count,
			idx_stride,
		) or_return
		val_stride := component_type_byte_size(acc.component_type)
		val_slice := gltf_doc_sparse_view_slice(
			self,
			sparse.values_view,
			sparse.values_byte_offset,
			sparse.count,
			val_stride,
		) or_return
		for s in 0 ..< sparse.count {
			target := int(read_uint(idx_slice, s * idx_stride, sparse.indices_component_type) or_return)
			if target >= acc.count {
				return nil, mln_plugin.error_invalid_argument("sparse index accessor target out of bounds")
			}
			out[target] = read_uint(val_slice, s * val_stride, acc.component_type) or_return
		}
	}
	return out, nil
}

@(private = "file")
Parsed_Material :: struct {
	base_color_factor:   [4]f32,
	emissive_factor:     [3]f32,
	alpha_cutoff:        f32,
	alpha_mode:          u8,
	double_sided:        bool,
	unlit:               bool,
	image_index:         u32,
	sampler_flags:       Sampler_Flags,
	material_name_index: u32,
}

@(private = "file")
PARSED_MATERIAL_DEFAULT :: Parsed_Material {
	base_color_factor   = {1.0, 1.0, 1.0, 1.0},
	emissive_factor     = {0.0, 0.0, 0.0},
	alpha_cutoff        = 0.5,
	alpha_mode          = ALPHA_MODE_OPAQUE,
	image_index         = NO_IMAGE,
	material_name_index = NO_MATERIAL_NAME,
}

@(private = "file")
parsed_material_to_primitive :: proc(
	self: ^Parsed_Material,
	first_vertex: u32,
	vertex_count: u32,
	first_index: u32,
	index_count: u32,
) -> Decoded_Primitive {
	return {
		base_color_factor = self.base_color_factor,
		emissive_factor = self.emissive_factor,
		alpha_cutoff = self.alpha_cutoff,
		first_vertex = first_vertex,
		vertex_count = vertex_count,
		first_index = first_index,
		index_count = index_count,
		image_index = self.image_index,
		sampler_flags = self.sampler_flags,
		alpha_mode = self.alpha_mode,
		double_sided = 1 if self.double_sided else 0,
		unlit = 1 if self.unlit else 0,
		material_name_index = self.material_name_index,
	}
}

@(private = "file")
check_caps :: proc(vertices: int, indices: int, primitives: int) -> (err: mln_plugin.Error) {
	if vertices > MAX_MODEL_VERTICES {
		return mln_plugin.error_invalid_argumentf("glTF model exceeds maximum vertex count (%d)", MAX_MODEL_VERTICES)
	}
	if indices > MAX_MODEL_INDICES {
		return mln_plugin.error_invalid_argumentf("glTF model exceeds maximum index count (%d)", MAX_MODEL_INDICES)
	}
	if primitives > MAX_MODEL_PRIMITIVES {
		return mln_plugin.error_invalid_argumentf(
			"glTF model exceeds maximum primitive count (%d)",
			MAX_MODEL_PRIMITIVES,
		)
	}
	return nil
}

// Returns memory from `allocator`.
@(private = "file")
assemble_triangles :: proc(
	mode: u64,
	raw: []u32,
	allocator := context.allocator,
) -> (
	triangles: [dynamic][3]u32,
	err: mln_plugin.Error,
) {
	switch mode {
	case 4:
		tri_count := len(raw) / 3
		triangles = make([dynamic][3]u32, 0, tri_count, allocator)
		for i in 0 ..< tri_count {
			append(&triangles, [3]u32{raw[i * 3], raw[i * 3 + 1], raw[i * 3 + 2]})
		}
	case 5:
		if len(raw) < 3 {
			return nil, nil
		}
		tri_count := len(raw) - 2
		if support.saturating_mul(tri_count, 3) > MAX_MODEL_INDICES {
			return nil, mln_plugin.error_invalid_argument("glTF triangle strip exceeds maximum index count")
		}
		triangles = make([dynamic][3]u32, 0, tri_count, allocator)
		for i in 0 ..< tri_count {
			a, b, c_ := raw[i], raw[i + 1], raw[i + 2]
			if i % 2 != 0 {
				a, b = b, a
			}
			if a != b && b != c_ && a != c_ {
				append(&triangles, [3]u32{a, b, c_})
			}
		}
	case 6:
		if len(raw) < 3 {
			return nil, nil
		}
		tri_count := len(raw) - 2
		if support.saturating_mul(tri_count, 3) > MAX_MODEL_INDICES {
			return nil, mln_plugin.error_invalid_argument("glTF triangle fan exceeds maximum index count")
		}
		triangles = make([dynamic][3]u32, 0, tri_count, allocator)
		for i in 0 ..< tri_count {
			a, b, c_ := raw[0], raw[i + 1], raw[i + 2]
			if a != b && b != c_ && a != c_ {
				append(&triangles, [3]u32{a, b, c_})
			}
		}
	}
	return triangles, nil
}

// Computes the sign-preserving cofactor matrix of `world`'s upper-left 3x3
// block (`sign(det) * cofactor(A)`), matching `(A^-1)^T` up to a positive
// scalar without dividing by near-zero determinants.
@(private = "file")
normal_matrix_from_mat4 :: proc(world: matrix[4, 4]f32, det: f32) -> matrix[3, 3]f32 {
	upper := glam.mat3_from_mat4(world)
	c0 := upper[0]
	c1 := upper[1]
	c2 := upper[2]
	cof := glam.mat3_from_cols(linalg.cross(c1, c2), linalg.cross(c2, c0), linalg.cross(c0, c1))
	return glam.mat3_neg(cof) if det < 0.0 else cof
}

@(private = "file")
parse_node_transform :: proc(node: ^serde_json.Object) -> (transform: matrix[4, 4]f32, err: mln_plugin.Error) {
	if mat_val := serde_json.object_member(node, "matrix"); mat_val != nil {
		cols := read_f32_array(16, mat_val, "node.matrix") or_return
		return glam.mat4_from_cols_array(cols), nil
	}
	translation := [3]f32{}
	if t := serde_json.object_member(node, "translation"); t != nil {
		translation = read_f32_array(3, t, "node.translation") or_return
	}
	rotation := linalg.QUATERNIONF32_IDENTITY
	if r := serde_json.object_member(node, "rotation"); r != nil {
		q := read_f32_array(4, r, "node.rotation") or_return
		raw := glam.quat_from_xyzw(q[0], q[1], q[2], q[3])
		if glam.quat_length_squared(raw) > 0.0 {
			rotation = glam.quat_normalize(raw)
		}
	}
	scale := [3]f32{1, 1, 1}
	if s := serde_json.object_member(node, "scale"); s != nil {
		scale = read_f32_array(3, s, "node.scale") or_return
	}
	return glam.mat4_from_scale_rotation_translation(scale, rotation, translation), nil
}

@(private = "file")
to_u8_color :: proc(v: f32) -> u8 {
	if !support.is_finite(v) {
		return 255
	}
	return support.saturating_cast(u8, support.round(support.clamp_nan(v, 0.0, 1.0) * 255.0))
}

@(private = "file")
read_u32_le :: proc(bytes_: []u8, offset: int) -> (value: u32, err: mln_plugin.Error) {
	end, overflow := intrinsics.overflow_add(offset, 4)
	if overflow {
		return 0, mln_plugin.error_invalid_argument("offset overflow")
	}
	slice_, ok := get_range(bytes_, offset, end)
	if !ok {
		return 0, mln_plugin.error_invalid_argument("unexpected end of GLB data")
	}
	return endian.unchecked_get_u32le(slice_), nil
}

// The `N` bytes of `slice_` from `offset`, if it holds them.
@(private = "file")
bytes_at :: proc($N: int, slice_: []u8, offset: int) -> (bytes_: [N]u8, ok: bool) {
	if offset > len(slice_) || len(slice_) - offset < N {
		return {}, false
	}
	copy(bytes_[:], slice_[offset:][:N])
	return bytes_, true
}

@(private)
read_uint :: proc(slice_: []u8, offset: int, ty: Component_Type) -> (value: u32, err: mln_plugin.Error) {
	#partial switch ty {
	case .U8:
		if offset >= len(slice_) {
			return 0, mln_plugin.error_invalid_argument("unexpected end of u8 buffer")
		}
		return u32(slice_[offset]), nil
	case .U16:
		s, ok := bytes_at(2, slice_, offset)
		if !ok {
			return 0, mln_plugin.error_invalid_argument("unexpected end of u16 buffer")
		}
		return u32(endian.unchecked_get_u16le(s[:])), nil
	case .U32:
		return read_u32_le(slice_, offset)
	case:
		return 0, mln_plugin.error_invalid_argument("expected unsigned integer component type")
	}
}

@(private)
read_component_f32 :: proc(
	slice_: []u8,
	offset: int,
	ty: Component_Type,
	normalized: bool,
) -> (
	value: f32,
	err: mln_plugin.Error,
) {
	switch ty {
	case .I8:
		if offset >= len(slice_) {
			return 0, mln_plugin.error_invalid_argument("unexpected end of i8 buffer")
		}
		b := i8(slice_[offset])
		return support.max_num(f32(b) / 127.0, -1.0) if normalized else f32(b), nil
	case .U8:
		if offset >= len(slice_) {
			return 0, mln_plugin.error_invalid_argument("unexpected end of u8 buffer")
		}
		b := slice_[offset]
		return f32(b) / 255.0 if normalized else f32(b), nil
	case .I16:
		s, ok := bytes_at(2, slice_, offset)
		if !ok {
			return 0, mln_plugin.error_invalid_argument("unexpected end of i16 buffer")
		}
		v := i16(endian.unchecked_get_u16le(s[:]))
		return support.max_num(f32(v) / 32767.0, -1.0) if normalized else f32(v), nil
	case .U16:
		s, ok := bytes_at(2, slice_, offset)
		if !ok {
			return 0, mln_plugin.error_invalid_argument("unexpected end of u16 buffer")
		}
		v := endian.unchecked_get_u16le(s[:])
		return f32(v) / 65535.0 if normalized else f32(v), nil
	case .U32:
		return f32(read_u32_le(slice_, offset) or_return), nil
	case .F32:
		s, ok := bytes_at(4, slice_, offset)
		if !ok {
			return 0, mln_plugin.error_invalid_argument("unexpected end of f32 buffer")
		}
		return transmute(f32)endian.unchecked_get_u32le(s[:]), nil
	}
	return 0, nil
}

// The non-negative integer `val`; one past `max(int)` is `max(int)`, an index
// or length out of every bound. The file may still be valid: only what uses the
// value checks it.
@(private = "file")
value_to_usize :: proc(val: ^serde_json.Value, label: string) -> (value: int, err: mln_plugin.Error) {
	n, ok := serde_json.value_as_u64(val^)
	if !ok {
		return 0, mln_plugin.error_invalid_argumentf("glTF %s must be a non-negative integer", label)
	}
	return support.try_int_cast(int, n) or_else max(int), nil
}

@(private = "file")
read_usize :: proc(obj: ^serde_json.Object, key: string) -> (value: int, err: mln_plugin.Error) {
	val := serde_json.object_member(obj, key)
	if val == nil {
		return 0, mln_plugin.error_invalid_argumentf("glTF object missing '%s'", key)
	}
	return value_to_usize(val, key)
}

// `ok` is false when `obj` has no member `key` or it is null.
@(private = "file")
read_optional_usize :: proc(obj: ^serde_json.Object, key: string) -> (value: int, ok: bool, err: mln_plugin.Error) {
	val := serde_json.object_member(obj, key)
	if val == nil || val^ == nil {
		return 0, false, nil
	}
	value = value_to_usize(val, key) or_return
	return value, true, nil
}

@(private = "file")
read_f32_array :: proc($N: int, val: ^serde_json.Value, label: string) -> (out: [N]f32, err: mln_plugin.Error) {
	arr, ok := value_as_array(val)
	if !ok {
		return {}, mln_plugin.error_invalid_argumentf("glTF '%s' must be an array", label)
	}
	if len(arr) != N {
		return {}, mln_plugin.error_invalid_argumentf("glTF '%s' expected %d numbers, got %d", label, N, len(arr))
	}
	for elem, i in arr {
		f, is_number := serde_json.value_as_f64(elem)
		if !is_number {
			return {}, mln_plugin.error_invalid_argumentf("glTF '%s' entry must be a number", label)
		}
		if !support.is_finite(f) {
			return {}, mln_plugin.error_invalid_argumentf("glTF '%s' contains non-finite number", label)
		}
		out[i] = f32(f)
	}
	return out, nil
}
