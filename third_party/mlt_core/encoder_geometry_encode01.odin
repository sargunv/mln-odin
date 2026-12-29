package mln_third_party_mlt_core

// Geometry section writer for tag `0x01` (v1) layers.
//
// Scratch arrays (the type and length streams, normalized offsets) come from
// the encoder's allocator and are freed before `geometry_values_write_to`
// returns.

import "base:runtime"
import "core:slice"

// Write the geometry column to `enc`.
//
// Takes ownership of `self`, which it frees.
geometry_values_write_to :: proc(self: Geometry_Values, enc: ^Encoder, codecs: ^Codecs) -> (err: Mlt_Error) {
	allocator := enc.allocator

	// Flatten every Maybe([dynamic]) -> [dynamic]  (empty == not present).
	// vertices: nil means no coordinate data (e.g. empty layer).
	vector_types := self.vector_types
	geom_offsets := self.geometry_offsets.? or_else {}
	part_offsets := self.part_offsets.? or_else {}
	ring_offsets := self.ring_offsets.? or_else {}
	index_buffer := self.index_buffer.? or_else {}
	triangle_offsets := self.triangle_offsets.? or_else {}
	vertices := self.vertices.? or_else {}
	// Every array this proc still holds is freed on return; the ones it hands
	// on are zeroed first.
	defer {
		delete(vector_types)
		delete(geom_offsets)
		delete(part_offsets)
		delete(ring_offsets)
		delete(index_buffer)
		delete(triangle_offsets)
		delete(vertices)
	}

	// An empty index buffer means no polygon tessellated into a triangle, so
	// both streams are dropped. The triangle counts alone say nothing a reader
	// could use.
	if len(index_buffer) == 0 {
		delete(triangle_offsets)
		triangle_offsets = {}
		delete(index_buffer)
		index_buffer = {}
	}

	seed_curve_caches(enc, vertices[:])

	meta := make([dynamic]u32, 0, len(vector_types), allocator)
	defer delete(meta)
	for t in vector_types {
		append(&meta, u32(t))
	}

	if len(geom_offsets) == 0 &&
	   len(ring_offsets) != 0 &&
	   len(part_offsets) != 0 &&
	   len(part_offsets) != len(vector_types) + 1 {
		// Normalize part_offsets when there are no geometry offsets but ring offsets exist.
		normalized := normalize_part_offsets_for_rings(vector_types[:], part_offsets[:], ring_offsets[:], allocator)
		delete(part_offsets)
		part_offsets = normalized
	}

	// Write column type to meta; reserve exactly 1 byte for stream count
	// (geometry never exceeds ~8 streams, always fits in a single varint byte).
	encoder_write_column_type(enc, .Geometry) or_return
	stream_count_pos := len(enc.data)
	append(&enc.data, 0) // placeholder - patched below
	n: u8 = 0

	// Meta stream - always written, even for a zero-feature layer.
	ctx := stream_ctx_geom(Length_Type.Var_Binary, "meta")
	codecs_write_int_stream(codecs, meta[:], &ctx, enc) or_return
	n += 1

	// Topology: compute each length stream and write it immediately.
	seen: Levels
	defer levels_destroy(&seen)
	if len(geom_offsets) != 0 {
		if len(geom_offsets) != len(vector_types) + 1 {
			normalized := normalize_geometry_offsets(vector_types[:], geom_offsets[:], allocator)
			delete(geom_offsets)
			geom_offsets = normalized
		}
		data := encode_root_length_stream(vector_types[:], geom_offsets[:], .Polygon, allocator)
		ctx = stream_ctx_geom(Length_Type.Geometries, "geometries")
		n += write_length(data, ctx, enc, codecs, &seen.geometries) or_return

		// part_offsets is intentionally kept sparse here (polygon-only cumulative
		// ring counts). encode_level1/2_length_stream navigate it with a running
		// part_idx counter that advances only for Polygon/LineString types, which
		// matches the sparse layout. Densifying via normalize_part_offsets_for_rings
		// would insert Point slots and corrupt the counter arithmetic.
		if len(part_offsets) != 0 {
			if len(ring_offsets) == 0 {
				// geom -> parts only (no rings).
				data = encode_level1_without_ring_buffer_length_stream(
					vector_types[:],
					geom_offsets[:],
					part_offsets[:],
					allocator,
				)
				ctx = stream_ctx_geom(Length_Type.Parts, "no_rings")
				n += write_length(data, ctx, enc, codecs, &seen.parts) or_return
			} else {
				// Full topology: geom -> parts -> rings.
				// LineStrings contribute to rings here, not to parts.
				data = encode_level1_length_stream(vector_types[:], geom_offsets[:], part_offsets[:], false, allocator)
				ctx = stream_ctx_geom(Length_Type.Parts, "rings")
				n += write_length(data, ctx, enc, codecs, &seen.parts) or_return

				data = encode_level2_length_stream(
					vector_types[:],
					geom_offsets[:],
					part_offsets[:],
					ring_offsets[:],
					allocator,
				)
				ctx = stream_ctx_geom(Length_Type.Rings, "rings2")
				n += write_length(data, ctx, enc, codecs, &seen.rings) or_return
			}
		}
	} else if len(part_offsets) != 0 {
		if len(ring_offsets) == 0 {
			data := encode_root_length_stream(vector_types[:], part_offsets[:], .Point, allocator)
			ctx = stream_ctx_geom(Length_Type.Parts, "no_rings")
			n += write_length(data, ctx, enc, codecs, &seen.parts) or_return
		} else {
			// No Multi* types; parts -> rings (Polygon / mixed Point+Polygon).
			// Java writes an empty GEOMETRIES stream here for tessellated polygons; only do
			// so when explicitly forced (e.g. to preserve byte-for-byte Java compatibility).
			ctx = stream_ctx_geom(Length_Type.Geometries, "geometries")
			n += write_length(make([dynamic]u32, allocator), ctx, enc, codecs, &seen.geometries) or_return

			data := encode_root_length_stream(vector_types[:], part_offsets[:], .Line_String, allocator)
			ctx = stream_ctx_geom(Length_Type.Parts, "parts")
			n += write_length(data, ctx, enc, codecs, &seen.parts) or_return

			// part_offs is a dense N+1 array (one slot per geometry incl. Points);
			// ring_offs stores vertex offsets per slot.  The dense-aware helper skips
			// Point slots by index rather than a running counter.
			has_line_string := slice.any_of_proc(vector_types[:], geometry_type_is_linestring)
			data = encode_ring_lengths_for_mixed(
				vector_types[:],
				part_offsets[:],
				ring_offsets[:],
				has_line_string,
				allocator,
			)
			ctx = stream_ctx_geom(Length_Type.Rings, "parts_ring")
			n += write_length(data, ctx, enc, codecs, &seen.rings) or_return
		}
	}

	// `vector_types`, `seen`, `triangle_offsets` and `index_buffer` move into
	// `feature_relative_triangles`.
	moved_types, moved_seen, moved_offsets, moved_indices := vector_types, seen, triangle_offsets, index_buffer
	vector_types, seen, triangle_offsets, index_buffer = {}, {}, {}, {}
	triangles, feature_indices := feature_relative_triangles(
		moved_types,
		moved_seen,
		moved_offsets,
		moved_indices,
		allocator,
	) or_return
	defer delete(triangles)
	defer delete(feature_indices)
	ctx = stream_ctx_geom(Length_Type.Triangles, "triangles")
	n += write_geo_u32_stream(triangles[:], ctx, enc, codecs) or_return
	ctx = stream_ctx_geom(Offset_Type.Index, "triangles_indexes")
	n += write_geo_u32_stream(feature_indices[:], ctx, enc, codecs) or_return

	// Tessellated layers keep their vertices plain. The TS and C++ decoders
	// index the triangles straight into the vertex buffer.
	tessellated := len(feature_indices) != 0
	if forced, ok := encoder_override_vertex_buffer_type(enc); ok {
		switch forced if !tessellated else .Plain {
		case .Plain:
			n += encode_vec2_vertex_stream(vertices[:], enc, codecs) or_return
		case .Morton:
			n += encode_morton_vertex_streams(vertices[:], enc, codecs) or_return
		case .Hilbert:
			n += encode_hilbert_vertex_streams(vertices[:], enc, codecs) or_return
		}
	} else if !tessellated && dict_may_be_beneficial(vertices[:], enc) {
		// Morton fits (the gate above ensures it), so race all three.
		Race :: struct {
			vertices:          []i32,
			codecs:            ^Codecs,
			winner_size:       int,
			winner_stream_cnt: u8,
		}
		race := Race{vertices[:], codecs, max(int), 0}
		{
			alt := encoder_try_alternatives(enc)
			alt_session_with(&alt, proc(e: ^Encoder, r: ^Race) -> Mlt_Error {
					ds := len(e.data)
					ms := len(e.meta)
					r.winner_stream_cnt = encode_vec2_vertex_stream(r.vertices, e, r.codecs) or_return
					r.winner_size = (len(e.data) - ds) + (len(e.meta) - ms)
					return nil
				}, &race) or_return
			alt_session_with(&alt, proc(e: ^Encoder, r: ^Race) -> Mlt_Error {
					ds := len(e.data)
					ms := len(e.meta)
					cnt := encode_hilbert_vertex_streams(r.vertices, e, r.codecs) or_return
					size := (len(e.data) - ds) + (len(e.meta) - ms)
					if size < r.winner_size {
						r.winner_stream_cnt = cnt
						r.winner_size = size
					}
					return nil
				}, &race) or_return
			alt_session_with(&alt, proc(e: ^Encoder, r: ^Race) -> Mlt_Error {
					ds := len(e.data)
					ms := len(e.meta)
					cnt := encode_morton_vertex_streams(r.vertices, e, r.codecs) or_return
					size := (len(e.data) - ds) + (len(e.meta) - ms)
					if size < r.winner_size {
						r.winner_stream_cnt = cnt
					}
					return nil
				}, &race) or_return
			// The session ends with this block.
		}
		n += race.winner_stream_cnt
	} else {
		n += encode_vec2_vertex_stream(vertices[:], enc, codecs) or_return
	}

	// Patch the reserved stream-count byte.
	assert(n <= 127, "geometry stream count must fit in one byte")
	enc.data[stream_count_pos] = n
	return nil
}

// Write a length stream, recording it in `seen` if it reached the tile.
//
// Takes ownership of `data`.
@(private = "file")
write_length :: proc(
	data: [dynamic]u32,
	ctx: Stream_Ctx,
	enc: ^Encoder,
	codecs: ^Codecs,
	seen: ^Maybe([dynamic]u32),
) -> (
	n: u8,
	err: Mlt_Error,
) {
	n, err = write_geo_u32_stream(data[:], ctx, enc, codecs)
	if err != nil || n == 0 {
		delete(data)
		return n, err
	}
	delete(seen.? or_else {})
	seen^ = data
	return n, nil
}

// The triangle counts and per-feature indices v1 stores for the layer-wide ones.
//
// Takes ownership of `vector_types`, `seen`, `triangle_offsets` and
// `index_buffer`, which it frees. Returns memory from `allocator`.
@(private = "file")
feature_relative_triangles :: proc(
	vector_types: [dynamic]Geometry_Type,
	seen: Levels,
	triangle_offsets: [dynamic]u32,
	index_buffer: [dynamic]u32,
	allocator: runtime.Allocator,
) -> (
	triangles: [dynamic]u32,
	indices: [dynamic]u32,
	err: Mlt_Error,
) {
	dense := Geometry_Values {
		vector_types     = vector_types,
		index_buffer     = index_buffer,
		triangle_offsets = triangle_offsets,
		layout           = .Tessellated,
	}
	defer geometry_values_destroy(&dense)
	if len(index_buffer) == 0 {
		seen := seen
		levels_destroy(&seen)
		return make([dynamic]u32, allocator), make([dynamic]u32, allocator), nil
	}
	counts := make([dynamic]u32, 0, max(len(triangle_offsets) - 1, 0), allocator)
	defer if err != nil {
		delete(counts)
	}
	for i in 1 ..< len(triangle_offsets) {
		append(&counts, triangle_offsets[i] - triangle_offsets[i - 1])
	}
	dec := decoder_default(allocator)
	defer decoder_destroy(&dec)
	offsets := decode_topology(vector_types[:], seen, &dec, allocator) or_return
	dense.geometry_offsets = offsets.geometries
	dense.part_offsets = offsets.parts
	dense.ring_offsets = offsets.rings
	geometry_values_rebase_indices_to_feature(&dense) or_return
	indices = dense.index_buffer.? or_else {}
	dense.index_buffer = nil
	return counts, indices, nil
}
