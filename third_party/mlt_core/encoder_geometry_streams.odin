package mln_third_party_mlt_core

// The builders of a layer's geometry streams.
//
// No iteration order of a map reaches the bytes: the dictionary's order is its
// sort, and of the set of vertices only the size is read.

import "base:runtime"
import "core:slice"

import "mln:support"

// Build a sorted unique Morton dictionary and per-vertex offset indices from a
// flat `[x0, y0, x1, y1, …]` vertex slice.
//
// Returns `(sorted_unique_codes, per_vertex_offsets)`, from `allocator`.
@(private)
build_morton_dict :: proc(
	vertices: []i32,
	meta: Morton,
	allocator: runtime.Allocator,
) -> (
	dict: [dynamic]u32,
	offsets: [dynamic]u32,
	err: Mlt_Error,
) {
	codes := make([dynamic]u32, 0, len(vertices) / 2, allocator)
	defer delete(codes)
	for i := 0; i + 1 < len(vertices); i += 2 {
		code := morton_encode_morton(meta, vertices[i], vertices[i + 1]) or_return
		append(&codes, code)
	}

	dict = slice.clone_to_dynamic(codes[:], allocator)
	support.sort_unstable(dict[:])
	resize(&dict, len(slice.unique(dict[:])))

	code_to_idx := make(map[u32]u32, len(dict), allocator)
	defer delete(code_to_idx)
	for c, i in dict {
		// `dict` holds deduped `u32` codes, so its length fits a `u32`.
		code_to_idx[c] = u32(i)
	}
	offsets = make([dynamic]u32, 0, len(codes), allocator)
	for code in codes {
		append(&offsets, code_to_idx[code])
	}

	return dict, offsets, nil
}

// Build a Hilbert-curve-sorted unique vertex dictionary into caller-provided
// scratch.
//
// On return, `dict_xy` holds the deduplicated `[x, y, …]` dictionary in
// Hilbert order and `offsets[i]` is the slot of input vertex `i`; `indexed`
// is left as opaque scratch.
//
// Dedup is keyed on the Hilbert curve index. Inside the `params.bits` grid
// the index <-> `(x, y)` mapping is bijective, so dedup-by-index is equivalent
// to dedup-by-coordinate without the cost of hashing pairs.
@(private = "file")
build_hilbert_dict :: proc(
	vertices: []i32,
	params: Curve_Params,
	offsets: ^[dynamic]u32,
	indexed: ^[dynamic]u64,
	dict_xy: ^[dynamic]i32,
) {
	clear(offsets)
	clear(indexed)
	clear(dict_xy)

	coord_count := len(vertices) / 2
	if coord_count == 0 {
		return
	}
	resize(offsets, coord_count)
	reserve(indexed, coord_count)
	reserve(dict_xy, coord_count * 2)

	for i in 0 ..< coord_count {
		k := hilbert_sort_key([2]i32{vertices[2 * i], vertices[2 * i + 1]}, params)
		// Key in the high 32 bits so a single u64 sort orders by Hilbert
		// index while preserving the original position for tie-breaking.
		packed := (u64(k) << 32) | u64(i)
		append(indexed, packed)
	}
	support.sort_unstable(indexed[:])

	last_key: Maybe(u32)
	slot: u32 = 0
	for packed in indexed {
		key := u32(packed >> 32)
		src_idx := int(u32(packed & 0xFFFF_FFFF))
		if lk, ok := last_key.?; !ok || lk != key {
			slot = u32(len(dict_xy) / 2)
			append(dict_xy, vertices[src_idx * 2], vertices[src_idx * 2 + 1])
			last_key = key
		}
		offsets[src_idx] = slot
	}
}

// Push consecutive offset-differences from `offsets` onto `lengths`.
//
// Expects a slice of `n + 1` elements and produces `n` lengths,
// one per consecutive pair: `offsets[i + 1] - offsets[i]`.
@(private = "file")
extend_offsets :: #force_inline proc(lengths: ^[dynamic]u32, offsets: []u32) -> int {
	for i in 1 ..< len(offsets) {
		append(lengths, offsets[i] - offsets[i - 1])
	}
	return len(offsets) - 1
}

// The triangle length of each polygon feature, from one triangle run per feature.
// Any other feature has an empty run and no length.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
polygon_triangle_lengths :: proc(
	vector_types: []Geometry_Type,
	triangle_offsets: []u32,
	allocator := context.allocator,
) -> [dynamic]u32 {
	lengths := make([dynamic]u32, allocator)
	for i in 0 ..< min(len(vector_types), len(triangle_offsets) - 1) {
		if geometry_type_is_polygon(vector_types[i]) {
			append(&lengths, triangle_offsets[i + 1] - triangle_offsets[i])
		}
	}
	return lengths
}

// Convert geometry offsets to length stream for encoding.
// This is the inverse of `decode_root_length_stream`.
//
// The offset array can be either:
// - Sparse: entries only for geometries that need them (types > `buffer_id`), N+1 entries for N matching geoms
// - Dense (normalized): N+1 entries for N geometry types, indexed by geometry position
//
// If dense `(len == len(geom_types) + 1)`, use geometry index directly.
// If sparse, use sequential indexing for matching geometry types.
//
// Returns memory from `allocator`.
@(private)
encode_root_length_stream :: proc(
	geom_types: []Geometry_Type,
	geom_offsets: []u32,
	buffer_id: Geometry_Type,
	allocator := context.allocator,
) -> [dynamic]u32 {
	out := make([dynamic]u32, allocator)
	if len(geom_offsets) == len(geom_types) + 1 {
		// Dense: zip by position, then filter out non-contributing types.
		for t, i in geom_types {
			if t > buffer_id {
				append(&out, geom_offsets[i + 1] - geom_offsets[i])
			}
		}
	} else {
		// Sparse: filter types first, then zip with consecutive offset pairs.
		w := 0
		for t in geom_types {
			if t <= buffer_id {
				continue
			}
			if w + 1 >= len(geom_offsets) {
				break
			}
			append(&out, geom_offsets[w + 1] - geom_offsets[w])
			w += 1
		}
	}
	return out
}

// Convert part offsets to length stream for level 1 encoding.
//
// Returns memory from `allocator`.
@(private)
encode_level1_length_stream :: proc(
	geom_types: []Geometry_Type,
	geom_offsets: []u32,
	part_offsets: []u32,
	is_line_string_present: bool,
	allocator := context.allocator,
) -> [dynamic]u32 {
	lengths := make([dynamic]u32, allocator)
	part_idx := 0

	for geom_type, i in geom_types {
		if geometry_type_is_polygon(geom_type) || (is_line_string_present && geometry_type_is_linestring(geom_type)) {
			n := int(geom_offsets[i + 1] - geom_offsets[i])
			part_idx += extend_offsets(&lengths, part_offsets[part_idx:part_idx + n + 1])
		}
		// Note: Point/MultiPoint don't have entries in the sparse part_offsets used
		// at this call site, so part_idx must not advance for non-length types here.
	}

	return lengths
}

// Compute ring vertex-count lengths for the no-geometry-offsets + has-ring-offsets case.
//
// In this branch `part_offsets` is a **dense** N+1 array (one slot per geometry,
// including Points) and `ring_offsets` holds the vertex offsets for every slot.
// Using the geometry index directly as the ring-slot index avoids the
// running-counter misalignment that `encode_level1_length_stream` would produce
// when non-length types (Points) occupy slots that a sparse counter skips.
//
// Returns memory from `allocator`.
@(private)
encode_ring_lengths_for_mixed :: proc(
	geom_types: []Geometry_Type,
	part_offsets: []u32,
	ring_offsets: []u32,
	has_line_string: bool,
	allocator := context.allocator,
) -> [dynamic]u32 {
	lengths := make([dynamic]u32, allocator)
	for geom_type, i in geom_types {
		if geometry_type_is_polygon(geom_type) || (has_line_string && geometry_type_is_linestring(geom_type)) {
			s := int(part_offsets[i])
			e := int(part_offsets[i + 1])
			extend_offsets(&lengths, ring_offsets[s:e + 1])
		}
	}
	return lengths
}

// Convert ring offsets to length stream for level 2 encoding.
// This is the inverse of `decode_level2_length_stream`.
//
// The `geom_offsets` array is expected to be an N+1 element array for N geometries.
// The `part_offsets` array tracks ring counts cumulatively.
//
// Returns memory from `allocator`.
@(private)
encode_level2_length_stream :: proc(
	geom_types: []Geometry_Type,
	geom_offsets: []u32,
	part_offsets: []u32,
	ring_offsets: []u32,
	allocator := context.allocator,
) -> [dynamic]u32 {
	lengths := make([dynamic]u32, allocator)
	part_idx := 0
	ring_idx := 0

	for geom_type, i in geom_types {
		count := int(geom_offsets[i + 1] - geom_offsets[i])

		// Only Polygon and MultiPolygon have ring data in level 2
		// LineStrings with Polygon present add their vertex counts directly to ring_offsets,
		// but they don't have parts (ring count per linestring is always 1 implicitly)
		if geometry_type_is_polygon(geom_type) {
			// Polygon/MultiPolygon: iterate through sub-polygons, each has parts (ring counts)
			for _ in 0 ..< count {
				n := int(part_offsets[part_idx + 1] - part_offsets[part_idx])
				ring_idx += extend_offsets(&lengths, ring_offsets[ring_idx:ring_idx + n + 1])
				part_idx += 1
			}
		} else if geometry_type_is_linestring(geom_type) {
			// LineStrings contribute to ring_offsets directly (vertex counts)
			ring_idx += extend_offsets(&lengths, ring_offsets[ring_idx:ring_idx + count + 1])
		}
		// Note: Point/MultiPoint don't contribute to ring_offsets
	}

	return lengths
}

// Convert part offsets without ring buffer to length stream.
//
// This path is reached only when `ring_offsets` is absent, which means no Polygon/MultiPolygon
// types are present (they always create `ring_offsets`).  Only LineString/MultiLineString
// contribute vertex-count lengths here; Point/MultiPoint use an implicit count of 1 in the
// decoder and produce no entry in this stream.
//
// Returns memory from `allocator`.
@(private)
encode_level1_without_ring_buffer_length_stream :: proc(
	geom_types: []Geometry_Type,
	geom_offsets: []u32,
	part_offsets: []u32,
	allocator := context.allocator,
) -> [dynamic]u32 {
	lengths := make([dynamic]u32, allocator)
	part_idx := 0

	for geom_type, i in geom_types {
		if geometry_type_is_linestring(geom_type) {
			n := int(geom_offsets[i + 1] - geom_offsets[i])
			part_idx += extend_offsets(&lengths, part_offsets[part_idx:part_idx + n + 1])
		}
		// Point/MultiPoint don't contribute to part_offsets; part_idx must not advance.
	}

	return lengths
}

// Normalize `geom_offsets` for mixed geometry types.
//
// Returns memory from `allocator`.
@(private)
normalize_geometry_offsets :: proc(
	vector_types: []Geometry_Type,
	geom_offsets: []u32,
	allocator := context.allocator,
) -> [dynamic]u32 {
	normalized := make([dynamic]u32, 0, len(vector_types) + 1, allocator)
	offset := u32(0)
	sparse_idx := 0 // Index into sparse geom_offsets

	for geom_type in vector_types {
		append(&normalized, offset)

		if geometry_type_is_multi(geom_type) {
			// Multi* types get their count from the sparse array
			if sparse_idx + 1 < len(geom_offsets) {
				start := geom_offsets[sparse_idx]
				end := geom_offsets[sparse_idx + 1]
				offset += end - start
				sparse_idx += 1
			}
		} else {
			// Non-Multi types have implicit count of 1
			offset += 1
		}
	}

	append(&normalized, offset)
	return normalized
}

// Normalize `part_offsets` for ring-based indexing (Polygon mixed with `Point`/`Line_String`).
//
// Called only when `geom_offsets` is absent (no Multi\* types) and `ring_offsets` is
// present.  In this context `part_offsets` is a compact polygon-only array; this function
// expands it to a dense per-geometry array so that `encode_ring_lengths_for_mixed` can index
// directly by geometry position.
//
// Each slot in the output holds the first index into `ring_offsets` for that geometry:
// - `Point`: no contribution - slot range is empty (`ring_idx` unchanged).
// - `Line_String`: contributes 1 slot (vertex count) - slot range is 1.
// - `Polygon`: contributes `ring_count` slots - slot range equals its ring count.
//
// Returns memory from `allocator`.
@(private)
normalize_part_offsets_for_rings :: proc(
	vector_types: []Geometry_Type,
	part_offsets: []u32,
	ring_offsets: []u32,
	allocator := context.allocator,
) -> [dynamic]u32 {
	normalized := make([dynamic]u32, 0, len(vector_types) + 1, allocator)
	ring_idx := u32(0)
	part_idx := 0

	for geom_type in vector_types {
		append(&normalized, ring_idx)

		if geom_type == .Point {
			// Point has no vertex-count slot in ring_offsets.
		} else if geometry_type_is_linestring(geom_type) {
			// Each LineString occupies exactly one slot in ring_offsets.
			ring_idx += 1
		} else if geometry_type_is_polygon(geom_type) && part_idx + 1 < len(part_offsets) {
			// Polygon occupies ring_count slots (one vertex-count per ring).
			ring_count := part_offsets[part_idx + 1] - part_offsets[part_idx]
			ring_idx += ring_count
			part_idx += 1
		}
		// No Multi* types can appear here (they always produce geom_offsets).
	}

	// ring_idx must equal len(ring_offsets) - 1 for well-formed data.
	assert(int(ring_idx) == max(len(ring_offsets) - 1, 0), "ring index mismatch after normalization")
	append(&normalized, ring_idx)
	return normalized
}

// Whether to race the dictionary vertex layouts against
// the plain vertex layout for this geometry column.
//
// Profiling showed unconditional racing is ~2× slower overall: most layers have
// high vertex uniqueness, where the dict layouts cannot win and the extra sort
// and map are wasted. Gate on Morton fitting in 16 bits per axis (required by
// the spec) and on the exact uniqueness ratio being below the threshold.
@(private)
dict_may_be_beneficial :: proc(vertices: []i32, enc: ^Encoder) -> bool {
	return enc.morton_cache != nil && mostly_repeated(vertices, enc.allocator)
}

// Whether fewer than 66% of the packed `vertices` are distinct.
//
// Counts exactly, and stops as soon as the distinct count reaches that share.
//
// A vertex's key is the bits of its `x`, with those of its `y` above them.
@(private = "file")
mostly_repeated :: proc(vertices: []i32, allocator: runtime.Allocator) -> bool {
	count := len(vertices) / 2
	// 66% of `count`, rounded up.
	limit := (count * 33 + 49) / 50
	if limit == 0 {
		return false
	}
	distinct_ := make(map[u64]struct{}, limit, allocator)
	defer delete(distinct_)
	for i := 0; i + 1 < len(vertices); i += 2 {
		vertex := u64(u32(vertices[i])) | (u64(u32(vertices[i + 1])) << 32)
		distinct_[vertex] = {}
		if len(distinct_) == limit {
			return false
		}
	}
	return true
}

// Derive the curve parameters from `vertices` unless they are already cached.
//
// `staged_layer_encode_into` seeds them from the whole layer; direct callers
// (tests, custom drivers) arrive with empty caches, and the dictionary
// builders rely on them unconditionally.
@(private)
seed_curve_caches :: proc(enc: ^Encoder, vertices: []i32) {
	if enc.hilbert_cache == nil {
		enc.hilbert_cache = curve_params_from_vertices(vertices)
	}
	if enc.morton_cache == nil {
		p := enc.hilbert_cache.? or_else {} // populated above
		if morton, err := morton_make(p.bits, p.shift); err == nil {
			enc.morton_cache = morton
		}
	}
}

// The layer's Morton parameters, or the error that kept them out of the cache.
@(private = "file")
get_morton :: proc(enc: ^Encoder) -> (morton: Morton, err: Mlt_Error) {
	if m, ok := enc.morton_cache.?; ok {
		return m, nil
	}
	p := get_hilbert_params(enc) or_return
	return morton_make(p.bits, p.shift)
}

// Pre-populated by `staged_layer_encode_into`.
//
// `seed_curve_caches` always fills it first; without it this returns
// `Mlt_Error_Bad_Encoder_Data_Combination`.
@(private = "file")
get_hilbert_params :: proc(enc: ^Encoder) -> (params: Curve_Params, err: Mlt_Error) {
	p, ok := enc.hilbert_cache.?
	if !ok {
		return {}, Mlt_Error_Bad_Encoder_Data_Combination{}
	}
	return p, nil
}

// Encode the plain v1 vertex layout: componentwise-delta over the raw
// `[x0, y0, x1, y1, …]` slice.
@(private)
encode_vec2_vertex_stream :: proc(vertices: []i32, enc: ^Encoder, codecs: ^Codecs) -> (n: u8, err: Mlt_Error) {
	delta := encode_componentwise_delta_vec2s(vertices, &codecs.logical.u32_tmp)
	ctx := stream_ctx_geom(Dictionary_Type.Vertex, "vertex")
	logical := Logical_Encoding(Vertex_Logical(Vertex_Logical_Componentwise_Delta{}))
	return write_geo_precomputed_stream(delta, ctx, logical, enc, &codecs.physical)
}

// Encode a Morton-keyed vertex dictionary: per-vertex offsets stream
// followed by a delta-encoded Morton-code dictionary.
@(private)
encode_morton_vertex_streams :: proc(vertices: []i32, enc: ^Encoder, codecs: ^Codecs) -> (n: u8, err: Mlt_Error) {
	morton := get_morton(enc) or_return
	dict, offsets := build_morton_dict(vertices, morton, enc.allocator) or_return
	defer delete(dict)
	defer delete(offsets)

	ctx := stream_ctx_geom(Offset_Type.Vertex, "vertex_offsets")
	n += write_geo_u32_stream(offsets[:], ctx, enc, codecs) or_return

	delta := encode_morton_deltas(dict[:], &codecs.logical.u32_tmp)
	ctx = stream_ctx_geom(Dictionary_Type.Morton, "vertex")
	logical := Logical_Encoding(Vertex_Logical(morton))
	n += write_geo_precomputed_stream(delta, ctx, logical, enc, &codecs.physical) or_return
	return n, nil
}

// Encode a Hilbert-keyed vertex dictionary: per-vertex offsets stream
// followed by a componentwise-delta-encoded `[x, y, …]` dictionary in
// Hilbert order.
@(private)
encode_hilbert_vertex_streams :: proc(vertices: []i32, enc: ^Encoder, codecs: ^Codecs) -> (n: u8, err: Mlt_Error) {
	params := get_hilbert_params(enc) or_return

	// Held here until the streams are written, so that nothing the writers do
	// with `codecs` reaches them.
	offsets := codecs.logical.hilbert_offsets
	codecs.logical.hilbert_offsets = make([dynamic]u32, codecs.logical.allocator)
	indexed := codecs.logical.hilbert_indexed
	codecs.logical.hilbert_indexed = make([dynamic]u64, codecs.logical.allocator)
	dict_xy := codecs.logical.hilbert_dict_xy
	codecs.logical.hilbert_dict_xy = make([dynamic]i32, codecs.logical.allocator)
	// Freed when a write fails; on success they go back to `codecs`.
	defer if err != nil {
		delete(offsets)
		delete(dict_xy)
	}

	build_hilbert_dict(vertices, params, &offsets, &indexed, &dict_xy)
	// Done with these - restore so the physical-encoding race below can use
	// them via the codec.
	delete(codecs.logical.hilbert_indexed)
	codecs.logical.hilbert_indexed = indexed

	ctx := stream_ctx_geom(Offset_Type.Vertex, "vertex_offsets")
	n += write_geo_u32_stream(offsets[:], ctx, enc, codecs) or_return

	// Reuse `offsets` as the delta output rather than allocating another array;
	// also keeps `codecs.logical.u32_tmp` free for the inner race.
	encode_componentwise_delta_vec2s(dict_xy[:], &offsets)
	ctx = stream_ctx_geom(Dictionary_Type.Vertex, "vertex")
	logical := Logical_Encoding(Vertex_Logical(Vertex_Logical_Componentwise_Delta{}))
	n += write_geo_precomputed_stream(offsets[:], ctx, logical, enc, &codecs.physical) or_return

	delete(codecs.logical.hilbert_offsets)
	codecs.logical.hilbert_offsets = offsets
	delete(codecs.logical.hilbert_dict_xy)
	codecs.logical.hilbert_dict_xy = dict_xy
	return n, nil
}

// Write a geometry `u32` stream: `encoder_override_int_enc` when explicit mode is active,
// otherwise try all pruned candidates and keep the shortest.
//
// Returns `1` if the stream was written, `0` if it was skipped.  Empty streams are skipped
// unless `encoder_force_stream` returns `true` for this stream's `Stream_Ctx`.
@(private)
write_geo_u32_stream :: proc(data: []u32, ctx: Stream_Ctx, enc: ^Encoder, codecs: ^Codecs) -> (n: u8, err: Mlt_Error) {
	ctx := ctx
	if len(data) == 0 && !encoder_force_stream(enc, &ctx) {
		return 0, nil
	}
	codecs_write_int_stream(codecs, data, &ctx, enc) or_return
	return 1, nil
}

// Like `write_geo_u32_stream` but for pre-logically-encoded data: competes
// only the physical encoders instead of applying a logical transform.
//
// Returns `1` if the stream was written, `0` if skipped (empty + no force).
@(private = "file")
write_geo_precomputed_stream :: proc(
	data: []u32,
	ctx: Stream_Ctx,
	logical: Logical_Encoding,
	enc: ^Encoder,
	physical: ^Physical_Codecs,
) -> (
	n: u8,
	err: Mlt_Error,
) {
	ctx := ctx
	if len(data) == 0 && !encoder_force_stream(enc, &ctx) {
		return 0, nil
	}
	if int_enc, ok := encoder_override_int_enc(enc, &ctx); ok {
		physical_codecs_write_encoded_as(physical, &ctx, enc, logical, data, int_enc.physical) or_return
	} else if len(data) == 0 {
		meta := stream_meta_new2(ctx.stream_type, logical, Physical_Encoding_None{}, 0) or_return
		write_stream_payload(enc, meta, false, nil) or_return
	} else {
		// What the candidates below read.
		Env :: struct {
			physical:    ^Physical_Codecs,
			data:        []u32,
			stream_type: Stream_Type,
			logical:     Logical_Encoding,
			kind:        Fast_PFor_Kind,
		}
		env := Env{physical, data, ctx.stream_type, logical, {}}
		alt := encoder_try_alternatives(enc)
		if fastpfor, allowed := encoder_config_fastpfor(enc.cfg).?; allowed {
			if kind, is_kind := fastpfor.(Fast_PFor_Kind); is_kind {
				env.kind = kind
				alt_session_with(&alt, proc(enc: ^Encoder, e: ^Env) -> Mlt_Error {
						vals := physical_codecs_fastpfor(e.physical, e.kind, e.data) or_return
						meta := stream_meta_new2(e.stream_type, e.logical, e.kind, len(e.data)) or_return
						return write_stream_payload(enc, meta, false, vals)
					}, &env) or_return
			}
		}
		alt_session_with(&alt, proc(enc: ^Encoder, e: ^Env) -> Mlt_Error {
				vals := physical_codecs_varint(e.physical, e.data)
				meta := stream_meta_new2(e.stream_type, e.logical, Physical_Encoding_Var_Int{}, len(e.data)) or_return
				return write_stream_payload(enc, meta, false, vals)
			}, &env) or_return
	}
	return 1, nil
}

// Borrowed: `buffer`'s values, valid until it is next written.
@(private = "file")
encode_morton_deltas :: proc(codes: []u32, buffer: ^[dynamic]u32) -> []u32 {
	clear(buffer)
	if len(codes) > 0 {
		reserve(buffer, len(codes))
		append(buffer, codes[0])
		for i in 1 ..< len(codes) {
			append(buffer, codes[i] - codes[i - 1])
		}
	}
	return buffer[:]
}
