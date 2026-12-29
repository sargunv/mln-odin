package mln_plugins_gltf

import "base:intrinsics"
import "core:encoding/endian"
import "core:math"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// glTF material alpha modes encoded in `Decoded_Primitive.alpha_mode`.
@(private)
ALPHA_MODE_OPAQUE :: u8(0)
@(private)
ALPHA_MODE_MASK :: u8(1)
@(private)
ALPHA_MODE_BLEND :: u8(2)

// Sentinel `Decoded_Primitive.image_index` when a primitive has no base-color texture.
@(private)
NO_IMAGE :: max(u32)

// Sentinel `Decoded_Primitive.material_name_index` when a primitive's material is unnamed.
@(private)
NO_MATERIAL_NAME :: max(u32)

// What a texture's sampler does instead of filtering linearly and repeating.
@(private)
Sampler_Flag :: enum {
	Nearest,
	Clamp_U,
	Clamp_V,
}

@(private)
Sampler_Flags :: distinct bit_set[Sampler_Flag;u32]

// Resource buffer slot indices emitted by the layer plugin's `decode_resource`.
@(private)
BUFFER_PRIMITIVES :: 0
@(private)
BUFFER_VERTICES :: 1
@(private)
BUFFER_INDICES :: 2
@(private)
BUFFER_BOUNDS :: 3
@(private)
BUFFER_MATERIAL_NAMES :: 4

@(private = "file")
append_u32_le :: proc(out: ^[dynamic]u8, value: u32) {
	bytes_: [4]u8
	endian.unchecked_put_u32le(bytes_[:], value)
	append(out, ..bytes_[:])
}

@(private = "file")
append_i16_le :: proc(out: ^[dynamic]u8, value: i16) {
	bytes_: [2]u8
	endian.unchecked_put_u16le(bytes_[:], u16(value))
	append(out, ..bytes_[:])
}

// Local-space vertical and radial bounds of a decoded glTF model in meters
// (`+Y` up), used to fit conservative shadow-slab elevations once loaded.
@(private)
Model_Bounds :: struct {
	// Minimum local `Y` coordinate across all baked vertices.
	min_y:      f32,
	// Maximum local `Y` coordinate across all baked vertices.
	max_y:      f32,
	// Maximum Euclidean distance from the model origin across all baked
	// vertices (rotation-invariant vertical reach under arbitrary pitch/roll).
	max_radius: f32,
}
#assert(size_of(Model_Bounds) == 12)
#assert(!intrinsics.type_struct_has_implicit_padding(Model_Bounds))
#assert(offset_of(Model_Bounds, min_y) == 0)
#assert(offset_of(Model_Bounds, max_y) == 4)
#assert(offset_of(Model_Bounds, max_radius) == 8)

@(private, require_results)
model_bounds_from_vertices :: proc(vertices: []Model_Vertex) -> Model_Bounds {
	min_y := math.INF_F32
	max_y := math.NEG_INF_F32
	max_r2: f32
	for v in vertices {
		p := v.pos_u.xyz
		if support.is_finite(p) {
			min_y = support.min_num(min_y, p.y)
			max_y = support.max_num(max_y, p.y)
			max_r2 = support.max_num(max_r2, p.x * p.x + p.y * p.y + p.z * p.z)
		}
	}
	if !support.is_finite(min_y) || !support.is_finite(max_y) {
		return {}
	}
	return {min_y = min_y, max_y = max_y, max_radius = math.sqrt(max_r2)}
}

// Baked per-vertex attributes of a decoded glTF model in glTF local space
// (right-handed, `+Y` up, `+Z` forward, meters). The texture coordinate
// shares the position's and normal's attributes, which keeps the program
// within the host's attribute limit.
@(private)
Model_Vertex :: struct {
	// `xyz` = position, `w` = texture coordinate u.
	pos_u:    [4]f32,
	// `xyz` = normal, `w` = texture coordinate v.
	normal_v: [4]f32,
	// Linear RGBA8 vertex color (`[255, 255, 255, 255]` when `COLOR_0` is absent).
	color:    [4]u8,
}
#assert(size_of(Model_Vertex) == 36)
#assert(!intrinsics.type_struct_has_implicit_padding(Model_Vertex))
#assert(offset_of(Model_Vertex, pos_u) == 0)
#assert(offset_of(Model_Vertex, normal_v) == 16)
#assert(offset_of(Model_Vertex, color) == 32)

@(private)
model_vertex_make :: proc(pos: [3]f32, normal: [3]f32, uv: [2]f32, color: [4]u8) -> Model_Vertex {
	return {
		pos_u = {pos[0], pos[1], pos[2], uv[0]},
		normal_v = {normal[0], normal[1], normal[2], uv[1]},
		color = color,
	}
}

// One model placed in a tile, as its instance buffer holds it: the anchor and
// the projection's 2D ground frame there.
@(private)
Model_Instance :: struct {
	// Anchor position in tile units (`[0, 8192)`).
	anchor:       [2]i16,
	// The tile-unit vectors that a meter east (`xy`) and a meter north (`zw`)
	// span at the anchor.
	ground_frame: [4]f32,
}
#assert(size_of(Model_Instance) == 20)
#assert(!intrinsics.type_struct_has_implicit_padding(Model_Instance))
#assert(offset_of(Model_Instance, anchor) == 0)
#assert(offset_of(Model_Instance, ground_frame) == 4)

// Metadata for one draw-ready primitive slice inside a decoded model's shared
// vertex and index buffers.
@(private)
Decoded_Primitive :: struct {
	// Linear RGBA base color factor from `pbrMetallicRoughness.baseColorFactor`.
	base_color_factor:   [4]f32,
	// Linear RGB emissive factor from `material.emissiveFactor`.
	emissive_factor:     [3]f32,
	// Alpha test threshold for `ALPHA_MODE_MASK`.
	alpha_cutoff:        f32,
	// First vertex in `BUFFER_VERTICES` (used as the draw range's `base_vertex`).
	first_vertex:        u32,
	// Number of vertices belonging to this primitive chunk.
	vertex_count:        u32,
	// First index in `BUFFER_INDICES` (the draw range's `first_index`).
	first_index:         u32,
	// Number of triangle indices (the draw range's `index_count`).
	index_count:         u32,
	// Index into the loaded resource's images, or `NO_IMAGE` when untextured.
	image_index:         u32,
	sampler_flags:       Sampler_Flags,
	// `ALPHA_MODE_OPAQUE`, `ALPHA_MODE_MASK`, or `ALPHA_MODE_BLEND`.
	alpha_mode:          u8,
	// Non-zero when `material.doubleSided` is true.
	double_sided:        u8,
	// Non-zero when `KHR_materials_unlit` is present on the material.
	unlit:               u8,
	pad:                 u8,
	// Index into `BUFFER_MATERIAL_NAMES`, or `NO_MATERIAL_NAME` when unnamed.
	material_name_index: u32,
}
#assert(size_of(Decoded_Primitive) == 64)
#assert(!intrinsics.type_struct_has_implicit_padding(Decoded_Primitive))
#assert(offset_of(Decoded_Primitive, base_color_factor) == 0)
#assert(offset_of(Decoded_Primitive, emissive_factor) == 16)
#assert(offset_of(Decoded_Primitive, alpha_cutoff) == 28)
#assert(offset_of(Decoded_Primitive, first_vertex) == 32)
#assert(offset_of(Decoded_Primitive, vertex_count) == 36)
#assert(offset_of(Decoded_Primitive, first_index) == 40)
#assert(offset_of(Decoded_Primitive, index_count) == 44)
#assert(offset_of(Decoded_Primitive, image_index) == 48)
#assert(offset_of(Decoded_Primitive, sampler_flags) == 52)
#assert(offset_of(Decoded_Primitive, alpha_mode) == 56)
#assert(offset_of(Decoded_Primitive, double_sided) == 57)
#assert(offset_of(Decoded_Primitive, unlit) == 58)
#assert(offset_of(Decoded_Primitive, pad) == 59)
#assert(offset_of(Decoded_Primitive, material_name_index) == 60)

@(private, require_results)
decoded_primitive_sampler_state :: proc(self: ^Decoded_Primitive) -> mln_plugin.Sampler_State {
	return {
		filter = .Nearest if .Nearest in self.sampler_flags else .Linear,
		wrap_u = .Clamp if .Clamp_U in self.sampler_flags else .Repeat,
		wrap_v = .Clamp if .Clamp_V in self.sampler_flags else .Repeat,
		max_anisotropy = 1,
	}
}

@(private, require_results)
decoded_primitive_has_texture :: proc(self: ^Decoded_Primitive) -> bool {
	return self.image_index != NO_IMAGE
}

// One contiguous run of tile instances sharing a single draw resource index.
@(private)
Resource_Group :: struct {
	resource_idx:   u32,
	first_instance: u32,
	instance_count: u32,
}
#assert(size_of(Resource_Group) == 12)
#assert(!intrinsics.type_struct_has_implicit_padding(Resource_Group))
#assert(offset_of(Resource_Group, resource_idx) == 0)
#assert(offset_of(Resource_Group, first_instance) == 4)
#assert(offset_of(Resource_Group, instance_count) == 8)

// The bytes of one encoded `Resource_Group`.
@(private = "file")
RESOURCE_GROUP_BYTES :: 12

// The resource group in the `RESOURCE_GROUP_BYTES` bytes of `chunk`.
@(private = "file")
read_resource_group :: proc(chunk: []u8) -> Resource_Group {
	return {
		resource_idx = endian.unchecked_get_u32le(chunk[0:4]),
		first_instance = endian.unchecked_get_u32le(chunk[4:8]),
		instance_count = endian.unchecked_get_u32le(chunk[8:12]),
	}
}

// Encodes per-tile resource groups and instance anchors into a tile
// geometry's metadata. Returns memory from `allocator`.
@(private)
encode_tile_metadata :: proc(groups: []Resource_Group, anchors: [][2]i16, allocator := context.allocator) -> []u8 {
	group_bytes := len(groups) * size_of(Resource_Group)
	anchor_bytes := len(anchors) * size_of([2]i16)
	out := make([dynamic]u8, 0, 4 + group_bytes + anchor_bytes, allocator)
	append_u32_le(&out, u32(len(groups)))
	for g in groups {
		append_u32_le(&out, g.resource_idx)
		append_u32_le(&out, g.first_instance)
		append_u32_le(&out, g.instance_count)
	}
	for a in anchors {
		append_i16_le(&out, a.x)
		append_i16_le(&out, a.y)
	}
	return out[:]
}

// The iterator `decode_tile_groups` returns.
@(private)
Decode_Tile_Groups_Iter :: struct {
	// The encoded groups not yielded yet, 12 bytes each. Borrowed: valid
	// until the metadata it was made from is freed.
	groups: []u8,
}

// Iterates per-tile resource groups from a tile geometry's metadata without
// allocating. Yields nothing if `bytes_` is malformed or truncated. The
// result borrows `bytes_`.
@(private)
decode_tile_groups :: proc(bytes_: []u8) -> Decode_Tile_Groups_Iter {
	if len(bytes_) < 4 {
		return {}
	}
	header, rest := bytes_[:4], bytes_[4:]
	count := int(endian.unchecked_get_u32le(header))
	group_bytes, overflow := intrinsics.overflow_mul(count, RESOURCE_GROUP_BYTES)
	if overflow || group_bytes > len(rest) {
		return {}
	}
	return {groups = rest[:group_bytes]}
}

// The next resource group.
@(private)
decode_tile_groups_next :: proc(it: ^Decode_Tile_Groups_Iter) -> (group: Resource_Group, ok: bool) {
	if len(it.groups) < RESOURCE_GROUP_BYTES {
		return {}, false
	}
	group = read_resource_group(it.groups[:RESOURCE_GROUP_BYTES])
	it.groups = it.groups[RESOURCE_GROUP_BYTES:]
	return group, true
}

// Decodes `Model_Bounds` from worker buffer 3 safely.
@(private)
decode_bounds :: proc(bytes_: []u8) -> (bounds: Model_Bounds, ok: bool) {
	if len(bytes_) != size_of(Model_Bounds) {
		return {}, false
	}
	return intrinsics.unaligned_load((^Model_Bounds)(raw_data(bytes_))), true
}

// Decodes per-tile resource groups and instance anchors from a tile
// geometry's metadata.
//
// Returns empty arrays if `bytes_` is malformed or truncated. Returns memory
// from `allocator`.
@(private)
decode_tile_metadata :: proc(
	bytes_: []u8,
	allocator := context.allocator,
) -> (
	groups: [dynamic]Resource_Group,
	anchors: [dynamic][2]i16,
) {
	if len(bytes_) < 4 {
		return make([dynamic]Resource_Group, allocator), make([dynamic][2]i16, allocator)
	}
	header, rest := bytes_[:4], bytes_[4:]
	group_count := int(endian.unchecked_get_u32le(header))
	group_bytes, overflow := intrinsics.overflow_mul(group_count, RESOURCE_GROUP_BYTES)
	if overflow || group_bytes > len(rest) {
		return make([dynamic]Resource_Group, allocator), make([dynamic][2]i16, allocator)
	}
	group_slice, anchor_slice := rest[:group_bytes], rest[group_bytes:]
	groups = make([dynamic]Resource_Group, 0, group_count, allocator)
	for i in 0 ..< group_count {
		append(&groups, read_resource_group(group_slice[i * RESOURCE_GROUP_BYTES:][:RESOURCE_GROUP_BYTES]))
	}
	anchor_count := len(anchor_slice) / 4
	anchors = make([dynamic][2]i16, 0, anchor_count, allocator)
	for i in 0 ..< anchor_count {
		chunk := anchor_slice[i * 4:][:4]
		append(
			&anchors,
			[2]i16{i16(endian.unchecked_get_u16le(chunk[0:2])), i16(endian.unchecked_get_u16le(chunk[2:4]))},
		)
	}
	return groups, anchors
}

// Reads a slice of `Decoded_Primitive` entries from worker buffer 0 safely.
// Returns memory from `allocator`.
@(private)
decode_primitives :: proc(bytes_: []u8, allocator := context.allocator) -> [dynamic]Decoded_Primitive {
	STRIDE :: size_of(Decoded_Primitive)
	if len(bytes_) % STRIDE != 0 {
		return make([dynamic]Decoded_Primitive, allocator)
	}
	out := make([dynamic]Decoded_Primitive, 0, len(bytes_) / STRIDE, allocator)
	for i in 0 ..< len(bytes_) / STRIDE {
		chunk := bytes_[i * STRIDE:][:STRIDE]
		append(&out, intrinsics.unaligned_load((^Decoded_Primitive)(raw_data(chunk))))
	}
	return out
}

// Reads `u16` indices from worker buffer 2 safely. Returns memory from
// `allocator`.
@(private)
decode_indices :: proc(bytes_: []u8, allocator := context.allocator) -> []u16 {
	if len(bytes_) % 2 != 0 {
		return nil
	}
	out := make([dynamic]u16, 0, len(bytes_) / 2, allocator)
	for i in 0 ..< len(bytes_) / 2 {
		append(&out, endian.unchecked_get_u16le(bytes_[i * 2:][:2]))
	}
	return out[:]
}

// Encodes a model's deduplicated material name table into worker buffer 4.
// Returns memory from `allocator`.
@(private)
encode_material_names :: proc(names: []string, allocator := context.allocator) -> []u8 {
	total := 4
	for n in names {
		total += 4 + len(n)
	}
	out := make([dynamic]u8, 0, total, allocator)
	append_u32_le(&out, u32(len(names)))
	for name in names {
		append_u32_le(&out, u32(len(name)))
		append(&out, name)
	}
	return out[:]
}

// Decodes a model's material name table from worker buffer 4 safely.
// Returns an empty array if `bytes_` is malformed or truncated. Returns
// memory from `allocator`: the array and each name.
@(private)
decode_material_names :: proc(bytes_: []u8, allocator := context.allocator) -> [dynamic]string {
	// Frees the names read so far.
	malformed :: proc(out: ^[dynamic]string) -> [dynamic]string {
		for name in out {
			delete(name, out.allocator)
		}
		clear(out)
		return out^
	}

	if len(bytes_) < 4 {
		return make([dynamic]string, allocator)
	}
	header, rest := bytes_[:4], bytes_[4:]
	count := int(endian.unchecked_get_u32le(header))
	out := make([dynamic]string, 0, min(count, len(rest) / 4), allocator)
	for _ in 0 ..< count {
		if len(rest) < 4 {
			return malformed(&out)
		}
		len_bytes, after_len := rest[:4], rest[4:]
		len_ := int(endian.unchecked_get_u32le(len_bytes))
		if len_ > len(after_len) {
			return malformed(&out)
		}
		str_bytes, after_str := after_len[:len_], after_len[len_:]
		if _, valid := support.utf8_validate(str_bytes); !valid {
			return malformed(&out)
		}
		append(&out, strings.clone(string(str_bytes), allocator))
		rest = after_str
	}
	return out
}
