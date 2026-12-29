package mln_third_party_mlt_core

import "base:runtime"

import fsst "mln:third_party/fsst"

// Stateful encoder that accumulates encoded layer bytes.
//
// Logical temporary buffers live in `Codecs` and are passed alongside
// the encoder while a stream is being transformed and serialized. Physical
// encoders live here with their own scratch buffers, then copy complete
// payloads into `data`.
//
// # Buffer layout
//
// The MLT layer wire format is:
//
// ```text
// [varint(body_len + 1)] [tag = 1]
// [name: string] [extent: varint] [column_count: varint]   <- hdr
// [col_type₁] [col_type₂] … [col_typeN]                    <- meta
// [col₁ stream data] [col₂ stream data] … [colN stream data] <- data
// ```
//
// The three sections are accumulated into separate buffers so they can be
// combined at the end *without* any in-place insertion or extra copies:
//
// * `hdr` - layer header (name, extent, `column_count`).
// * `meta` - column-type bytes (one byte + optional name per column).
// * `data` - encoded stream data; also the target of every byte
//   writer given `&encoder.data`.
//
// # Sort-strategy trialing
//
// Create one `Encoder` per sort-strategy trial, encode the layer into it,
// and keep the one whose `encoder_total_len` is smallest:
//
// ```odin
// codecs := codecs_default()
// best: Maybe(Encoder)
// for strategy in strategies {
// 	enc := encoder_make(cfg)
// 	layer_write_to(&layer, &enc, &codecs) or_return
// 	if b, ok := &best.?; !ok || encoder_total_len(&enc) < encoder_total_len(b) {
// 		best = enc
// 	}
// }
// return encoder_into_layer_bytes(best.?)
// ```
//
// # Stream-level encoding alternatives
//
// Use `encoder_try_alternatives` to open a competition,
// then submit each candidate via `alt_session_with`. The session ends with
// the scope that opened it, which finalises the competition automatically:
//
// ```odin
// alt := encoder_try_alternatives(enc)
// alt_session_with(&alt, &data, write_stream_as_varint) or_return
// alt_session_with(&alt, &data, write_stream_as_fastpfor) or_return
// // the scope ends -> keeps whichever was shorter
// ```
//
// Free with `encoder_destroy`.
Encoder :: struct {
	// Encoding configuration: controls which optimization strategies are tried
	// (sort orders, compression algorithms, etc.).
	//
	// Set once by `encoder_make`; propagated
	// automatically to all sub-encoders so individual encode procs do not
	// need a separate `cfg` argument.
	cfg:           Encoder_Config,

	// When set, property / ID / geometry encoders use `Explicit_Encoder`
	// callbacks instead of trying candidate encodings. When nil, the
	// automatic optimization path runs.
	explicit:      Maybe(Explicit_Encoder), // Owned.

	// Layer header bytes: `name`, `extent`, `column_count`.
	//
	// This section comes first in the wire format and is never subject to alternatives.
	hdr:           [dynamic]u8, // Owned.

	// Column-type metadata bytes.
	//
	// Each column contributes one type byte (plus a name string for property
	// columns).  Written by the `write_columns_meta_to` procs, which write
	// directly to `enc.meta`.  This section comes second in the wire format
	// and is never subject to alternatives (column types are fixed).
	meta:          [dynamic]u8, // Owned.

	// Encoded stream data.
	//
	// All stream counts, per-stream encoding-metadata bytes, and encoded
	// data bytes land here (`&encoder.data`).
	// This section comes last in the wire format and is where stream-level
	// alternatives compete.
	data:          [dynamic]u8, // Owned.

	// Morton parameters for this layer's vertex set; nil if the extent
	// exceeds 16 bits per axis (Morton encoding is unusable in that case).
	// Pre-populated by `staged_layer_encode_into`.
	morton_cache:  Maybe(Morton),

	// Hilbert curve parameters for this layer's vertex set. Pre-populated by
	// `staged_layer_encode_into`.
	hilbert_cache: Maybe(Curve_Params),

	// Cached FSST compressor per string column, keyed by column name.
	// nil means training found FSST not viable for that column.
	// Trained on deduplicated values on the first sort trial, reused on subsequent trials.
	//
	// Lookups only, never iterated but to free it. The keys are owned: clone
	// a name with the encoder's `allocator` before inserting it, and destroy
	// a compressor it replaces.
	fsst_cache:    map[string]Maybe(fsst.Compressor), // Owned.

	// -----------------------------------------------------------------------
	// Alternatives state - a stack that supports nested competitions.
	//
	// Invariant between candidates at any level:
	//   len(data) == level.data_start + (level.best_data.? or_else 0)
	//   len(meta) == level.meta_start + (level.best_meta.? or_else 0)
	//
	// Empty stack <-> no competition in progress.
	// -----------------------------------------------------------------------

	// Stack of active encoding competitions, innermost last.
	//
	// Empty while no `encoder_try_alternatives` session
	// is in progress.
	alt_stack:     [dynamic]Alt_Level, // Owned.
	allocator:     runtime.Allocator,
}

// Free with `encoder_destroy`.
@(require_results)
encoder_make :: #force_inline proc(cfg: Encoder_Config, allocator := context.allocator) -> Encoder {
	return {
		cfg = cfg,
		hdr = make([dynamic]u8, allocator),
		meta = make([dynamic]u8, allocator),
		data = make([dynamic]u8, allocator),
		fsst_cache = make(map[string]Maybe(fsst.Compressor), allocator),
		alt_stack = make([dynamic]Alt_Level, allocator),
		allocator = allocator,
	}
}

// An encoder on the v1 wire whose `explicit` callbacks pick every stream encoding.
//
// Takes ownership of `explicit`. Free with `encoder_destroy`.
@(require_results)
encoder_explicit :: #force_inline proc(explicit: Explicit_Encoder, allocator := context.allocator) -> Encoder {
	cfg := encoder_config_from_profile(Profile_Native(.Cellular4_G))
	return encoder_with_explicit(cfg, explicit, allocator)
}

// Like `encoder_make` but with the explicit encoder set for deterministic encoding
// (tests, synthetics). Use with `staged_layer_encode_explicit`.
//
// Takes ownership of `explicit`. Free with `encoder_destroy`.
@(require_results)
encoder_with_explicit :: #force_inline proc(
	cfg: Encoder_Config,
	explicit: Explicit_Encoder,
	allocator := context.allocator,
) -> Encoder {
	enc := encoder_make(cfg, allocator)
	enc.explicit = explicit
	return enc
}

// Ensure this encoder is in the good state, and moves results to a new instance.
// This allows current instance to be reused for other experiment, avoiding repeat of some operations.
//
// A competition that is still open is finalised first. The result allocates
// from `self`'s allocator; free it with `encoder_destroy`.
@(private, require_results)
encoder_preserve_results :: proc(self: ^Encoder) -> Encoder {
	for len(self.alt_stack) != 0 {
		encoder_alt_pop(self)
	}
	// Keep the config: the archived result still needs it to frame the
	// layer with the right tag in `encoder_into_layer_bytes`.
	results := encoder_make(self.cfg, self.allocator)
	results.hdr, self.hdr = self.hdr, results.hdr
	results.meta, self.meta = self.meta, results.meta
	results.data, self.data = self.data, results.data
	return results
}

@(private)
encoder_write_column_type :: #force_inline proc(self: ^Encoder, column_type: Column_Type) -> Mlt_Error {
	column_type_write_to(column_type, &self.meta)
	return nil
}

@(private)
encoder_write_column_name :: #force_inline proc(self: ^Encoder, name: string) -> Mlt_Error {
	return dynamic_write_string(&self.meta, name)
}

@(private)
encoder_write_column_header :: #force_inline proc(
	self: ^Encoder,
	column_type: Column_Type,
	name: string,
) -> Mlt_Error {
	encoder_write_column_type(self, column_type) or_return
	return encoder_write_column_name(self, name)
}

// Write the v1 layer header (`name`, `extent`, `column_count`) to `hdr`.
//
// Must be called exactly once per layer, after all column meta and data.
encoder_write_header01 :: proc(self: ^Encoder, name: string, extent: u32, column_count: int) -> Mlt_Error {
	if len(name) == 0 {
		return Mlt_Error_Missing_Layer_Name{}
	}
	assert(len(self.alt_stack) == 0, "write_header called with an open alternatives session")
	name_len := try_from_int(u32(len(name)), len(name) <= int(max(u32))) or_return
	column_count := try_from_int(u32(column_count), column_count >= 0 && column_count <= int(max(u32))) or_return
	dynamic_write_varint(&self.hdr, name_len)
	append(&self.hdr, name)
	dynamic_write_varint(&self.hdr, extent)
	dynamic_write_varint(&self.hdr, column_count)
	return nil
}

// When `explicit` is set, returns the callback-chosen `Int_Encoder`.
// `ok` is false to run automatic candidate selection for that stream.
@(private)
encoder_override_int_enc :: #force_inline proc(self: ^Encoder, ctx: ^Stream_Ctx) -> (encoder: Int_Encoder, ok: bool) {
	e := (&self.explicit.?) or_return
	return e.get_int_encoder.call(e.get_int_encoder.env, ctx), true
}

// When `explicit` is set, returns the callback-chosen `Str_Encoding`.
// `ok` is false to run automatic string / shared-dict corpus selection.
@(private)
encoder_override_str_enc :: #force_inline proc(self: ^Encoder, name: string) -> (encoding: Str_Encoding, ok: bool) {
	e := (&self.explicit.?) or_return
	return e.get_str_encoding.call(e.get_str_encoding.env, name), true
}

// Pinned vertex layout when an explicit encoder is active.
@(private)
encoder_override_vertex_buffer_type :: #force_inline proc(self: ^Encoder) -> (Vertex_Buffer_Type, bool) {
	if e, ok := &self.explicit.?; ok {
		return e.vertex_buffer_type, true
	}
	return {}, false
}

// Whether to force writing a geometry stream even when its data is empty.
//
// Delegates to `Explicit_Encoder.force_stream`; returns `false` when no explicit
// encoder is active (the default "skip empty streams" behavior).
@(private)
encoder_force_stream :: #force_inline proc(self: ^Encoder, ctx: ^Stream_Ctx) -> bool {
	e := (&self.explicit.?) or_return
	return e.force_stream.call(e.force_stream.env, ctx)
}

// Total encoded bytes across all three sections (`hdr + meta + data`).
@(require_results)
encoder_total_len :: #force_inline proc(self: ^Encoder) -> int {
	return len(self.hdr) + len(self.meta) + len(self.data)
}

// Empty the output buffers so this encoder can be reused for the next sort trial.
// Keeps allocated capacity and the seeded curve/FSST caches.
// Used when a trial loses; `encoder_preserve_results` handles the winning case instead.
@(private)
encoder_clear_results :: proc(self: ^Encoder) {
	assert(len(self.alt_stack) == 0, "Alternatives stack is not empty")
	clear(&self.hdr)
	clear(&self.meta)
	clear(&self.data)
}

// Concatenate `hdr + meta + data` into a single buffer **without** a
// tag/size prefix.
//
// Use this when the caller expects raw layer body bytes (without the size/tag framing)
// rather than a complete framed wire record - see `encoder_into_layer_bytes` for the framed form.
//
// Takes ownership of `self`. Returns memory from its allocator; free it with
// `delete`.
@(require_results)
encoder_into_raw_bytes :: proc(self: Encoder) -> [dynamic]u8 {
	self := self
	defer encoder_destroy(&self)
	if len(self.hdr) == 0 && len(self.meta) == 0 {
		out := self.data
		self.data = nil
		return out
	}
	out := make([dynamic]u8, 0, len(self.hdr) + len(self.meta) + len(self.data), self.allocator)
	append(&out, ..self.hdr[:])
	append(&out, ..self.meta[:])
	append(&out, ..self.data[:])
	return out
}

// Assemble the complete layer record.
//
// Takes ownership of `self`. Returns memory from its allocator; free it with
// `delete`.
encoder_into_layer_bytes :: proc(self: Encoder) -> (bytes_: [dynamic]u8, err: Mlt_Error) {
	// v1 is the only format this build writes, and `0x01` is its layer tag.
	return encoder_into_layer_bytes_with_tag(self, 1)
}

// Assemble a complete layer record for the given `tag`:
// `[varint(body_len + 1)][tag][hdr][meta][data]`.
//
// Takes ownership of `self`.
@(private = "file")
encoder_into_layer_bytes_with_tag :: proc(self: Encoder, tag: u8) -> (bytes_: [dynamic]u8, err: Mlt_Error) {
	self := self
	defer encoder_destroy(&self)
	assert(len(self.alt_stack) == 0, "into_layer_bytes_with_tag called with an open alternatives session")
	body_len := len(self.hdr) + len(self.meta) + len(self.data)
	// +1 for the tag byte
	size := try_from_int(u32(body_len + 1), body_len + 1 <= int(max(u32))) or_return
	out := make([dynamic]u8, 0, 5 + 1 + body_len, self.allocator)
	dynamic_write_varint(&out, size)
	append(&out, tag)
	append(&out, ..self.hdr[:])
	append(&out, ..self.meta[:])
	append(&out, ..self.data[:])
	return out, nil
}

// Begin a new encoding competition.
//
// Returns an `Alt_Session`. Submit each candidate via
// `alt_session_with`; the session ends with the scope of this call
// (`alt_session_destroy`), which finalises the competition and retains the
// shortest candidate automatically.
//
// Nesting is supported: calling `encoder_try_alternatives` inside a
// `alt_session_with` candidate opens an inner competition on the same stack,
// resolved before the outer candidate is committed.
//
// # Example
//
// ```odin
// alt := encoder_try_alternatives(enc)
// for &cand in candidates {
// 	alt_session_with(&alt, &cand, write_candidate) or_return
// }
// // the scope ends -> finalises the competition
// ```
@(deferred_out = alt_session_destroy)
encoder_try_alternatives :: proc(self: ^Encoder) -> Alt_Session {
	append(&self.alt_stack, Alt_Level{data_start = len(self.data), meta_start = len(self.meta)})
	return {enc = self}
}

// Commit the current candidate at the innermost competition level.
//
// Compares bytes written since the last commit against the running best
// by **total** (`data + meta`) size; keeps the shorter one.
//
// Called internally by `alt_session_with` on success.
@(private = "file")
encoder_alt_commit :: proc(self: ^Encoder) {
	assert(len(self.alt_stack) != 0, "alt_commit called outside an active AltSession")
	level := &self.alt_stack[len(self.alt_stack) - 1]
	encoder_close_candidate(&self.data, &self.meta, level)
}

// Finalize the innermost competition and pop it from the stack.
//
// Any bytes written since the last `encoder_alt_commit` are evaluated as a
// final candidate; if no pending bytes exist and a best is already
// recorded this is a cheap stack-pop.
@(private = "file")
encoder_alt_pop :: proc(self: ^Encoder) {
	assert(len(self.alt_stack) != 0, "alt_pop called outside an active AltSession")
	level := &self.alt_stack[len(self.alt_stack) - 1]
	data_pending := len(self.data) - (level.data_start + (level.best_data.? or_else 0))
	meta_pending := len(self.meta) - (level.meta_start + (level.best_meta.? or_else 0))
	if data_pending > 0 || meta_pending > 0 || level.best_data == nil {
		encoder_close_candidate(&self.data, &self.meta, level)
	}
	pop(&self.alt_stack)
}

// Shared compare-and-keep logic used by both `encoder_alt_commit` and `encoder_alt_pop`.
//
// Compares the bytes written since the last committed candidate against
// the current best by **total** (`data + meta`) size.
// Keeps the shorter one; ties preserve the existing best.
@(private = "file")
encoder_close_candidate :: proc(data: ^[dynamic]u8, meta: ^[dynamic]u8, level: ^Alt_Level) {
	best_data_end := level.data_start + (level.best_data.? or_else 0)
	best_meta_end := level.meta_start + (level.best_meta.? or_else 0)
	cand_data := len(data) - best_data_end
	cand_meta := len(meta) - best_meta_end
	cand_total := cand_data + cand_meta
	best_total := (level.best_data.? or_else 0) + (level.best_meta.? or_else 0)
	has_best := level.best_data != nil
	if !has_best || cand_total < best_total {
		// New best: shift data candidate bytes to data_start.
		if has_best {
			copy(data[level.data_start:], data[best_data_end:best_data_end + cand_data])
			copy(meta[level.meta_start:], meta[best_meta_end:best_meta_end + cand_meta])
		}
		truncate(data, level.data_start + cand_data)
		truncate(meta, level.meta_start + cand_meta)
		level.best_data = cand_data
		level.best_meta = cand_meta
	} else {
		// Not an improvement: discard.
		truncate(data, best_data_end)
		truncate(meta, best_meta_end)
	}
}

// Shortens `v` to `n` bytes, and leaves a shorter one as it is.
@(private = "file")
truncate :: #force_inline proc(v: ^[dynamic]u8, n: int) {
	if n < len(v) {
		resize(v, n)
	}
}

encoder_destroy :: proc(self: ^Encoder) {
	if e, ok := &self.explicit.?; ok {
		explicit_encoder_destroy(e)
	}
	delete(self.hdr)
	delete(self.meta)
	delete(self.data)
	for key, &value in self.fsst_cache {
		delete(key, self.allocator)
		if c, ok := &value.?; ok {
			fsst.compressor_destroy(c)
		}
	}
	delete(self.fsst_cache)
	delete(self.alt_stack)
	self^ = {}
}

// State for one level of an encoding competition.
//
// Tracks the starting position in both the `data` and `meta` buffers, and
// the byte count of the best candidate committed so far.
//
// Candidates are compared by **total** bytes (`data + meta`); the shorter one
// wins, with ties resolved in favor of the earlier candidate.
@(private)
Alt_Level :: struct {
	data_start: int,
	meta_start: int,
	// Byte count appended to `data` by the current best candidate.
	best_data:  Maybe(int),
	// Byte count appended to `meta` by the current best candidate.
	best_meta:  Maybe(int),
}

// The session of a stream-encoding competition opened by `encoder_try_alternatives`.
//
// Submit each candidate via `alt_session_with`; on success the candidate is
// committed (compared against the running best and kept if shorter); on an
// error the partial write is rolled back and the error propagates. The
// session ends with the scope of the `encoder_try_alternatives` call, which
// finalises the competition automatically, so the `Encoder` is always left in
// a consistent state even when an error exits the loop early.
//
// Nesting is allowed: calling `encoder_try_alternatives` inside a
// `alt_session_with` candidate opens an inner competition that is fully
// resolved before the outer candidate is committed.
Alt_Session :: struct {
	enc: ^Encoder, // Borrowed: valid until the session ends.
}

// Encode one candidate: `f(enc)` or `f(enc, data)`.
//
// - **nil** - commits the candidate; replaces the running best if shorter.
// - **an error** - truncates the partial write back to the pre-call checkpoint
//   and returns the error.  The session's end still finalises the
//   competition cleanly using whichever candidates succeeded so far.
alt_session_with :: proc {
	alt_session_with_plain,
	alt_session_with_data,
}

@(private)
alt_session_with_plain :: proc(self: ^Alt_Session, f: proc(enc: ^Encoder) -> Mlt_Error) -> Mlt_Error {
	return alt_session_with_data(self, proc(enc: ^Encoder, f: proc(enc: ^Encoder) -> Mlt_Error) -> Mlt_Error {
			return f(enc)
		}, f)
}

@(private)
alt_session_with_data :: proc(
	self: ^Alt_Session,
	f: proc(enc: ^Encoder, data: $D) -> Mlt_Error,
	data: D,
) -> Mlt_Error {
	data_cp := len(self.enc.data)
	meta_cp := len(self.enc.meta)
	if e := f(self.enc, data); e != nil {
		truncate(&self.enc.data, data_cp)
		truncate(&self.enc.meta, meta_cp)
		return e
	}
	encoder_alt_commit(self.enc)
	return nil
}

// Finalises the competition. Runs when the scope of the
// `encoder_try_alternatives` call that returned `self` ends.
alt_session_destroy :: proc(self: Alt_Session) {
	encoder_alt_pop(self.enc)
}
