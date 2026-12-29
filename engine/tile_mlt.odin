package mln_engine

@(require) import "base:intrinsics" // feature: mlt
@(require) import "base:runtime" // feature: mlt
@(require) import "core:fmt" // feature: mlt
@(require) import "core:math" // feature: mlt
@(require) import "core:slice" // feature: mlt
@(require) import "core:strings" // feature: mlt
@(require) import "core:sync" // feature: mlt
@(require) import mln_style "mln:style" // feature: mlt
@(require) import "mln:support" // feature: mlt
@(require) import mlt_core "mln:third_party/mlt_core" // feature: mlt
@(require) import mln_wire "mln:wire" // feature: mlt

// MapLibre Tiles are decoded by mlt_core. Layer headers are indexed
// on the first read so `mlt_tile_has_layer` and `mlt_tile_layer` only decode
// layers the style actually uses. Each decoded layer owns its geometry and
// compact property columns; string dictionaries and shared-dictionary corpora
// are preserved without copying strings per feature. A feature is an index into
// the columns, and reads its geometry (and lazily rebased triangles) from them
// when asked.
//
// A tile mlt_core can't decode is logged and reads as a tile without layers.
//
// tile_no_mlt.odin declares the public names under `when !FEATURE_MLT`.
//
// What a first use makes is a field with the `sync.Once` that guards the use;
// the field is read without the lock once that has run.

when FEATURE_MLT {
	// A single layer's framed byte range in an MLT tile and its lazily decoded
	// columns.
	@(private)
	Layer_Slot :: struct {
		name:         string, // Owned.
		// Framed byte range (`varint(size) + tag + body`) in `Mlt_Tile.bytes`.
		bytes:        support.Range(int),
		// Decoded on first `mlt_tile_layer` call, under `decoded_once`; nil if
		// decoding failed.
		decoded_once: sync.Once,
		decoded:      Maybe(Mlt_Layer), // Owned.
	}

	// Frees the name, which came from `allocator`, and the decoded layer, in
	// that order.
	@(private = "file")
	layer_slot_destroy :: proc(self: ^Layer_Slot, allocator: runtime.Allocator) {
		delete(self.name, allocator)
		if layer, ok := &self.decoded.?; ok {
			layer_destroy(layer)
		}
		self^ = {}
	}

	// MapLibre Tile data, counted: its references share the bytes and the decoded
	// layers. Lives only behind its refcount. Crosses threads: each `sync.Once`
	// sets what it guards for all of them.
	Mlt_Tile :: struct {
		using arc:          support.Arc,
		bytes:              ^mln_wire.Shared_Bytes, // Strong.
		promote_id:         ^mln_style.Shared_Promote_Id, // Strong. May be nil.
		// The tile's Tag01 layers, indexed from headers on first read, under
		// `slots_once`, without decompressing any layer streams. Their array
		// never changes once set, so a decoded layer keeps its address.
		slots_once:         sync.Once,
		slots:              [dynamic]Layer_Slot, // Owned.
		// What the slots and the layers decoded in them are from, whichever
		// thread makes them.
		contents_allocator: runtime.Allocator,
	}

	// Releases the bytes and the promoted id and frees the slots, in that
	// order.
	@(private = "file")
	mlt_tile_destroy :: proc(self: ^Mlt_Tile) {
		support.arc_release(self.bytes)
		support.arc_release(self.promote_id)
		support.destroy_list(&self.slots, layer_slot_destroy, self.contents_allocator)
	}

	// Tile data that decodes `bytes_`. Takes ownership of the reference `bytes_`.
	// Returns memory from `allocator`; free it with `support.arc_release`.
	@(require_results)
	mlt_tile_create :: proc(bytes_: ^mln_wire.Shared_Bytes, allocator := context.allocator) -> ^Mlt_Tile {
		return mlt_tile_with_promote_id(bytes_, nil, allocator)
	}

	// Tile data whose features take their ids from the properties that
	// `promote_id` names, or, for nil, keep the tile's own. Takes ownership of
	// the references `bytes_` and `promote_id`. Returns memory from
	// `allocator`; free it with `support.arc_release`.
	@(require_results)
	mlt_tile_with_promote_id :: proc(
		bytes_: ^mln_wire.Shared_Bytes,
		promote_id: ^mln_style.Shared_Promote_Id,
		allocator := context.allocator,
	) -> ^Mlt_Tile {
		return support.arc_create(
			Mlt_Tile {
				bytes = bytes_,
				promote_id = promote_id,
				slots = make([dynamic]Layer_Slot, allocator),
				contents_allocator = allocator,
			},
			mlt_tile_destroy,
			allocator,
		)
	}

	// The tile's layers; none for a tile whose headers are malformed, which is
	// logged on the first read. Borrowed: valid while the tile lives.
	@(private, require_results)
	mlt_tile_slots :: proc(self: ^Mlt_Tile) -> []Layer_Slot {
		sync.once_do(
			&self.slots_once,
			proc(env: rawptr) {
				data := (^Mlt_Tile)(env)
				slots, err := index_layers(data.bytes.bytes[:], data.contents_allocator)
				if e, failed := err.?; failed {
					// No layers, as `slots` was made.
					support.log_event(.Warn, LOG_TARGET_PARSE_TILE, "MLT parse failed", {"error", e})
					return
				}
				delete(data.slots)
				data.slots = slots
			},
			self,
		)
		return self.slots[:]
	}

	// Whether the tile has a layer named `name`, checked from headers without
	// decompressing layer streams.
	@(private, require_results)
	mlt_tile_has_layer :: proc(self: ^Mlt_Tile, name: string) -> bool {
		for &slot in mlt_tile_slots(self) {
			if slot.name == name {
				return true
			}
		}
		return false
	}

	// What `mlt_tile_layer`'s decoding captures.
	@(private = "file")
	Mlt_Tile_Layer_Env :: struct {
		data: ^Mlt_Tile, // Borrowed: valid for the call.
		slot: ^Layer_Slot, // Borrowed: valid for the call.
	}

	// The first layer named `name`, decoded on first access; not ok for none or
	// for one that can't be decoded, which is logged once. The layer borrows the
	// tile's data: valid while a clone of the tile lives.
	@(private)
	mlt_tile_layer :: proc(self: ^Mlt_Tile, name: string) -> (layer: ^Mlt_Layer, ok: bool) {
		found: ^Layer_Slot
		for &slot in mlt_tile_slots(self) {
			if slot.name == name {
				found = &slot
				break
			}
		}
		if found == nil {
			return {}, false
		}
		env := Mlt_Tile_Layer_Env{self, found}
		sync.once_do(&found.decoded_once, proc(env: rawptr) {
				env := (^Mlt_Tile_Layer_Env)(env)
				data, slot := env.data, env.slot
				layer, err := decode_layer(data.bytes.bytes[slot.bytes.start:slot.bytes.end], data.contents_allocator)
				if e, failed := err.?; failed {
					support.log_event(.Warn, LOG_TARGET_PARSE_TILE, "MLT parse failed", {"error", e})
					return
				}
				slot.decoded = layer
			}, &env)
		decoded := (&found.decoded.?) or_return
		return decoded, true
	}
}

when FEATURE_MLT && ODIN_TEST {
	// The names of the tile's layers, in tile order, duplicates included. Returns
	// memory from `allocator`, the names too.
	@(private, require_results)
	mlt_tile_layer_names :: proc(self: ^Mlt_Tile, allocator := context.allocator) -> []string {
		slots := mlt_tile_slots(self)
		names := make([dynamic]string, 0, len(slots), allocator)
		for &slot in slots {
			append(&names, strings.clone(slot.name, allocator))
		}
		return names[:]
	}
}

when FEATURE_MLT {
	// Reads an unsigned LEB128 varint (at most 5 bytes for `u32`) and how many
	// bytes it takes; not ok if it's cut short or past `max(u32)`.
	@(private)
	read_varint_u32 :: proc(bytes_: []u8) -> (value: u32, read: int, ok: bool) {
		result: u32
		shift: uint
		for byte_, i in bytes_[:min(len(bytes_), 5)] {
			// The fifth byte holds the top four bits.
			if i == 4 && byte_ & 0x7f > 0x0f {
				return 0, 0, false
			}
			result |= u32(byte_ & 0x7f) << shift
			if byte_ & 0x80 == 0 {
				return result, i + 1, true
			}
			shift += 7
		}
		return 0, 0, false
	}

	// Scans layer framing headers and records each Tag01 layer's name and byte
	// range without parsing column headers or decompressing any streams. Returns
	// memory from `allocator`, the names too; the error lives in temp memory.
	@(private = "file")
	index_layers :: proc(
		data: []u8,
		allocator := context.allocator,
	) -> (
		slots: [dynamic]Layer_Slot,
		err: Maybe(string),
	) {
		// Frees the slots for an error.
		fail :: proc(slots: ^[dynamic]Layer_Slot, message: string) -> ([dynamic]Layer_Slot, Maybe(string)) {
			support.destroy_all(slots[:], layer_slot_destroy, slots.allocator)
			delete(slots^)
			return nil, message
		}

		slots = make([dynamic]Layer_Slot, allocator)
		pos := 0
		for pos < len(data) {
			start := pos
			size, varint_len, sized := read_varint_u32(data[pos:])
			if !sized {
				return fail(&slots, "truncated or overlong MLT layer size")
			}
			if size == 0 {
				return fail(&slots, "zero MLT layer size")
			}
			// An `int` holds every sum of a place in the tile and a `u32`, so
			// none overflows.
			body_len := int(size - 1)
			tag_pos := pos + varint_len
			body_start := tag_pos + 1
			end := body_start + body_len
			if end > len(data) {
				return fail(&slots, "MLT layer size out of bounds")
			}
			tag := data[tag_pos]
			if tag >= 0x80 {
				return fail(&slots, "invalid MLT layer tag")
			}
			if tag == 1 {
				body := data[body_start:end]
				name_len, name_varint_len, name_sized := read_varint_u32(body)
				if !name_sized {
					return fail(&slots, "truncated or overlong MLT layer name length")
				}
				name_end := name_varint_len + int(name_len)
				if name_end > len(body) {
					return fail(&slots, "truncated MLT layer name")
				}
				name_bytes := body[name_varint_len:name_end]
				if utf8_err, valid := support.utf8_validate(name_bytes); !valid {
					b := strings.builder_make(context.temp_allocator)
					support.utf8_error_format(&b, utf8_err)
					return fail(&slots, strings.to_string(b))
				}
				if len(name_bytes) == 0 {
					return fail(&slots, "missing MLT layer name")
				}
				name := strings.clone(string(name_bytes), allocator)
				append(&slots, Layer_Slot{name = name, bytes = {start, end}})
			}
			pos = end
		}
		return slots, nil
	}

	@(private = "file", thread_local)
	mlt_decoder: struct {
		decoder:    mlt_core.Decoder, // Owned.
		// Whether this thread has made its decoder and registered its destructor.
		registered: bool,
	}

	// The calling thread's `mlt_core.Decoder`, whose scratch buffers are reused
	// across layer decodes while resetting the memory budget each call. It
	// lives on `support.process_allocator()`; the first use on a thread makes
	// it and registers its destructor (`support.thread_destructor_register`).
	@(private = "file")
	thread_decoder :: proc() -> ^mlt_core.Decoder {
		if !mlt_decoder.registered {
			mlt_decoder.registered = true
			mlt_decoder.decoder = mlt_core.decoder_default(support.process_allocator())
			support.thread_destructor_register({run = mlt_decoder_destroy})
		}
		return &mlt_decoder.decoder
	}

	// Frees the decoder of the thread that ends, and clears the registration.
	@(private = "file")
	mlt_decoder_destroy :: proc(data: rawptr) {
		mlt_core.decoder_destroy(&mlt_decoder.decoder)
		mlt_decoder.registered = false
	}

	// Decodes a single framed Tag01 layer slice. Returns memory from
	// `allocator`; free the layer with `layer_destroy`. The error lives in temp
	// memory.
	@(private = "file")
	decode_layer :: proc(bytes_: []u8, allocator := context.allocator) -> (layer: Mlt_Layer, err: Maybe(string)) {
		error :: proc(e: mlt_core.Mlt_Error) -> Maybe(string) {
			b := strings.builder_make(context.temp_allocator)
			mlt_core.mlt_error_format(&b, e)
			return strings.to_string(b)
		}

		parser := mlt_core.parser_default()
		layers, parse_err := mlt_core.parser_parse_layers(&parser, bytes_, allocator)
		if parse_err != nil {
			return {}, error(parse_err)
		}
		defer {
			support.destroy_list(&layers, mlt_core.layer_destroy)
		}
		last, popped := pop_safe(&layers)
		tag01, ok := last.(mlt_core.Layer01)
		if !popped || !ok {
			// The last layer, if there is one, has another tag.
			if popped {
				mlt_core.layer_destroy(&last)
			}
			return {}, "missing MLT layer"
		}
		// Nothing here decodes a layer within a decode, so the thread's one
		// decoder does.
		decoder := thread_decoder()
		mlt_core.decoder_reset_budget(decoder)
		parsed, decode_err := mlt_core.layer01_decode_all(tag01, decoder, allocator)
		if decode_err != nil {
			return {}, error(decode_err)
		}
		defer mlt_core.parsed_layer01_destroy(&parsed)
		return layer_make(&parsed, allocator), nil
	}

	// Compact per-feature storage for a scalar column: avoids `Maybe(T)` padding
	// and preserves native element widths (`i8`/`u8`/`i32`/`u32`/`f32`) instead
	// of widening to 16-byte `Maybe(i64/u64/f64)`.
	//
	// `T` is a plain scalar, so nothing takes a `destroy_t`. A column's
	// allocator is its owner's. Free it with `present_values_destroy`.
	@(private)
	Present_Values :: union($T: typeid) #no_nil {
		[]T, // Every feature's value. Owned.
		Present_Values_Optional(T),
	}

	@(private)
	Present_Values_Optional :: struct($T: typeid) {
		values:  []T, // Owned.
		// Bit `i` is set iff feature `i` has a value.
		present: []u64, // Owned.
	}

	// Frees the arrays, which came from `allocator`.
	@(private = "file")
	present_values_destroy :: proc(self: ^Present_Values($T), allocator: runtime.Allocator) {
		switch v in self {
		case []T:
			delete(v, allocator)
		case Present_Values_Optional(T):
			delete(v.values, allocator)
			delete(v.present, allocator)
		}
		self^ = {}
	}

	// The values of `feature_count` features: `dense` holds those of the features
	// that have one, `iter` (a cursor of its own, by value) gives every
	// feature's. Returns memory from `allocator`; free it with
	// `present_values_destroy`.
	@(private = "file", require_results)
	present_values_make :: proc(
		dense: []$T,
		feature_count: int,
		iter: mlt_core.Presence_Opt_Iter(T),
		allocator := context.allocator,
	) -> Present_Values(T) {
		if len(dense) == feature_count {
			return slice.clone(dense, allocator)
		}
		values := make([]T, feature_count, allocator)
		present := make([]u64, support.div_ceil(feature_count, 64), allocator)
		iter := iter
		i := 0
		for next in mlt_core.presence_opt_iter_next(&iter) {
			if value, ok := next.?; ok {
				values[i] = value
				present[i / 64] |= 1 << uint(i % 64)
			}
			i += 1
		}
		return Present_Values_Optional(T){values, present}
	}

	// `present_values_make` of a decoded column's values.
	@(private = "file", require_results)
	scalar_values :: proc(column: ^mlt_core.Present_Values($T), allocator: runtime.Allocator) -> Present_Values(T) {
		return present_values_make(
			column.values[:],
			mlt_core.present_values_feature_count(column),
			mlt_core.present_values_iter_optional(column),
			allocator,
		)
	}

	// Feature `i`'s value; not ok for none, also past the end.
	@(private = "file")
	present_values_get :: #force_inline proc(self: ^Present_Values($T), i: int) -> (value: T, ok: bool) {
		switch v in self {
		case []T:
			if i < 0 || i >= len(v) {
				return {}, false
			}
			return v[i], true
		case Present_Values_Optional(T):
			if i < 0 || i >= len(v.values) || (v.present[i / 64] >> uint(i % 64)) & 1 == 0 {
				return {}, false
			}
			return v.values[i], true
		}
		return {}, false
	}

	// Sentinel span start marking an absent string value.
	@(private = "file")
	ABSENT_SPAN :: max(u32)

	// A property column: each feature's value, none for an absent one. Its
	// allocator is its column's; free it with `values_destroy`.
	@(private)
	Values :: union #no_nil {
		// Booleans: 0 = absent, 1 = false, 2 = true. Owned.
		[]u8,
		Present_Values(i8),
		Present_Values(u8),
		Present_Values(i32),
		Present_Values(u32),
		Present_Values(i64),
		Present_Values(u64),
		Present_Values(f32),
		Present_Values(f64),
		Values_Str,
		Values_Dict,
	}

	// Strings back to back (possibly shared across shared-dictionary children),
	// and each feature's byte range (`{ABSENT_SPAN, 0}` for absent).
	@(private)
	Values_Str :: struct {
		data:        ^support.Shared_String, // Strong.
		spans:       [][2]u32, // Owned.
		// True when `spans` point into a deduplicated shared-dictionary corpus,
		// so `(start, end)` already acts as a direct value code.
		shared_dict: bool,
	}

	// Dictionary-coded string column: unique entries back to back, entry
	// spans, and each feature's dictionary index (`max(u32)` for absent).
	@(private)
	Values_Dict :: struct {
		data:    string, // Owned.
		entries: [][2]u32, // Owned.
		codes:   []u32, // Owned.
	}

	// Frees the variant's arrays, which came from `allocator`, or releases its
	// shared strings.
	@(private = "file")
	values_destroy :: proc(self: ^Values, allocator: runtime.Allocator) {
		switch &v in self {
		case []u8:
			delete(v, allocator)
		case Present_Values(i8):
			present_values_destroy(&v, allocator)
		case Present_Values(u8):
			present_values_destroy(&v, allocator)
		case Present_Values(i32):
			present_values_destroy(&v, allocator)
		case Present_Values(u32):
			present_values_destroy(&v, allocator)
		case Present_Values(i64):
			present_values_destroy(&v, allocator)
		case Present_Values(u64):
			present_values_destroy(&v, allocator)
		case Present_Values(f32):
			present_values_destroy(&v, allocator)
		case Present_Values(f64):
			present_values_destroy(&v, allocator)
		case Values_Str:
			support.arc_release(v.data)
			delete(v.spans, allocator)
		case Values_Dict:
			delete(v.data, allocator)
			delete(v.entries, allocator)
			delete(v.codes, allocator)
		}
		self^ = {}
	}

	// `present_values_make` of a boolean column. Returns memory from
	// `allocator`; free it with `values_destroy`.
	@(private = "file", require_results)
	values_from_bools :: proc(
		dense: []bool,
		feature_count: int,
		iter: mlt_core.Presence_Opt_Iter(bool),
		allocator := context.allocator,
	) -> Values {
		packed := make([]u8, feature_count, allocator)
		if len(dense) == feature_count {
			for b, i in dense {
				packed[i] = 2 if b else 1
			}
		} else {
			iter := iter
			i := 0
			for next in mlt_core.presence_opt_iter_next(&iter) {
				if value, ok := next.?; ok {
					packed[i] = 2 if value else 1
				}
				i += 1
			}
		}
		return packed
	}

	// Each feature's string of a column without a dictionary, copied. Returns
	// memory from `allocator`; free it with `values_destroy`.
	@(private = "file", require_results)
	values_plain_strings :: proc(strings_: ^mlt_core.Parsed_Strings, allocator := context.allocator) -> Values {
		data := strings.builder_make(allocator)
		defer strings.builder_destroy(&data)
		spans := make([][2]u32, mlt_core.parsed_strings_feature_count(strings_), allocator)
		for &span, i in spans {
			if s, ok := mlt_core.parsed_strings_get(strings_, u32(i)); ok {
				start := u32(strings.builder_len(data))
				strings.write_string(&data, s)
				span = {start, u32(strings.builder_len(data))}
			} else {
				span = {ABSENT_SPAN, 0}
			}
		}
		return Values_Str{data = support.shared_string_create(strings.to_string(data), allocator), spans = spans}
	}

	// The strings of a dictionary's entries (a cursor of its own, by value) and
	// each feature's code. Returns memory from `allocator`; free it with
	// `values_destroy`.
	@(private = "file", require_results)
	values_dict_strings :: proc(
		entries_iter: mlt_core.Parsed_Strings_Dictionary_Iter,
		codes: []u32,
		allocator := context.allocator,
	) -> Values {
		entries_iter := entries_iter
		data := strings.builder_make(allocator)
		defer strings.builder_destroy(&data)
		entries := make([][2]u32, mlt_core.parsed_strings_dictionary_len(&entries_iter), allocator)
		i := 0
		for entry in mlt_core.parsed_strings_dictionary_next(&entries_iter) {
			start := u32(strings.builder_len(data))
			strings.write_string(&data, entry)
			entries[i] = {start, u32(strings.builder_len(data))}
			i += 1
		}
		return Values_Dict {
			data = strings.clone(strings.to_string(data), allocator),
			entries = entries,
			codes = slice.clone(codes, allocator),
		}
	}

	// The value of feature `i`; not ok for an absent value, also past the
	// end of the column. Borrows the column.
	@(private = "file")
	values_get :: proc(self: ^Values, i: int) -> (value: mln_style.Value_Ref, ok: bool) {
		switch &v in self {
		case []u8:
			if i < 0 || i >= len(v) {
				return {}, false
			}
			switch v[i] {
			case 1:
				return false, true
			case 2:
				return true, true
			}
			return {}, false
		case Present_Values(i8):
			return i64(present_values_get(&v, i) or_return), true
		case Present_Values(u8):
			return u64(present_values_get(&v, i) or_return), true
		case Present_Values(i32):
			return i64(present_values_get(&v, i) or_return), true
		case Present_Values(u32):
			return u64(present_values_get(&v, i) or_return), true
		case Present_Values(i64):
			return present_values_get(&v, i)
		case Present_Values(u64):
			return present_values_get(&v, i)
		case Present_Values(f32):
			return f64(present_values_get(&v, i) or_return), true
		case Present_Values(f64):
			return present_values_get(&v, i)
		case Values_Str:
			if i < 0 || i >= len(v.spans) {
				return {}, false
			}
			span := v.spans[i]
			if span[0] == ABSENT_SPAN {
				return {}, false
			}
			// No tile makes a column with a span outside its strings.
			return support.shared_string_text(v.data)[span[0]:span[1]], true
		case Values_Dict:
			if i < 0 || i >= len(v.codes) {
				return {}, false
			}
			code := v.codes[i]
			if code == max(u32) || int(code) >= len(v.entries) {
				return {}, false
			}
			entry := v.entries[code]
			// No tile makes a column with an entry outside its strings.
			return v.data[entry[0]:entry[1]], true
		}
		return {}, false
	}

	// Free it with `column_destroy`. Crosses threads; move it only before it is
	// shared.
	@(private)
	Column :: struct {
		values:            Values, // Owned.
		// Each string's code for plain (non-dictionary) string columns, numbered
		// by first use on the first `column_codes`, under `string_codes_once`;
		// nil if the strings are too varied to be worth coding.
		string_codes_once: sync.Once,
		string_codes:      Maybe([]u32), // Owned.
		// What the values and the codes are from.
		allocator:         runtime.Allocator,
	}

	// Frees the values and the codes, in that order.
	@(private = "file")
	column_destroy :: proc(self: ^Column) {
		values_destroy(&self.values, self.allocator)
		if codes, ok := self.string_codes.?; ok {
			delete(codes, self.allocator)
		}
		self^ = {}
	}

	// Equal codes for equal values (`column_codes`).
	@(private = "file")
	Value_Codes :: struct {
		values:  ^Values, // Borrowed: valid while the column lives.
		strings: []u32, // Borrowed: valid while the column lives.
	}

	// The code of feature `i`'s value, not ok for an absent value.
	@(private = "file", require_results)
	value_codes_get :: proc(self: ^Value_Codes, i: int) -> (code: u64, ok: bool) {
		switch &v in self.values {
		case []u8:
			if i < 0 || i >= len(v) {
				return {}, false
			}
			switch v[i] {
			case 1:
				return 0, true
			case 2:
				return 1, true
			}
			return {}, false
		case Present_Values(i8):
			return u64(i64(present_values_get(&v, i) or_return)), true
		case Present_Values(u8):
			return u64(present_values_get(&v, i) or_return), true
		case Present_Values(i32):
			return u64(i64(present_values_get(&v, i) or_return)), true
		case Present_Values(u32):
			return u64(present_values_get(&v, i) or_return), true
		case Present_Values(i64):
			return u64(present_values_get(&v, i) or_return), true
		case Present_Values(u64):
			return present_values_get(&v, i)
		case Present_Values(f32):
			return transmute(u64)f64(present_values_get(&v, i) or_return), true
		case Present_Values(f64):
			return transmute(u64)(present_values_get(&v, i) or_return), true
		case Values_Str:
			if v.shared_dict {
				if i < 0 || i >= len(v.spans) || v.spans[i][0] == ABSENT_SPAN {
					return {}, false
				}
				return u64(v.spans[i][0]) << 32 | u64(v.spans[i][1]), true
			}
			if i < 0 || i >= len(self.strings) || self.strings[i] == max(u32) {
				return {}, false
			}
			return u64(self.strings[i]), true
		case Values_Dict:
			if i < 0 || i >= len(v.codes) || v.codes[i] == max(u32) {
				return {}, false
			}
			return u64(v.codes[i]), true
		}
		return {}, false
	}

	// Takes ownership of `values`, whose memory came from `allocator`. Free it
	// with `column_destroy`.
	@(private = "file", require_results)
	column_make :: proc(values: Values, allocator := context.allocator) -> Column {
		return {values = values, allocator = allocator}
	}

	// A code for each value, equal codes for equal values (equal values may
	// differ in code). Numbers, booleans, dictionary-coded strings, and
	// shared-dictionary strings yield codes directly; plain strings are
	// numbered on the first call. Not ok for a string column with more
	// distinct strings than about a quarter of its values. Borrows the column.
	@(private = "file", require_results)
	column_codes :: proc(self: ^Column) -> (codes: Value_Codes, ok: bool) {
		strings_: []u32
		#partial switch &v in self.values {
		case Values_Dict:
			if len(v.entries) > len(v.codes) / 4 + 8 {
				return {}, false
			}
		case Values_Str:
			if !v.shared_dict {
				sync.once_do(&self.string_codes_once, proc(env: rawptr) {
						column := (^Column)(env)
						if values, ok := &column.values.(Values_Str); ok {
							column.string_codes = number_strings(values, column.allocator)
						}
					}, self)
				strings_ = self.string_codes.? or_return
			}
		}
		return {values = &self.values, strings = strings_}, true
	}

	// The code of each string of a plain string column, numbered by first use,
	// `max(u32)` for an absent one; nil for strings too varied. Returns memory
	// from `allocator`.
	@(private = "file", require_results)
	number_strings :: proc(values: ^Values_Str, allocator: runtime.Allocator) -> Maybe([]u32) {
		data := support.shared_string_text(values.data)
		// Past about a quarter as many strings as values, the codes
		// would group little and cost about as much as reading
		// every value.
		limit := len(values.spans) / 4 + 8
		index := make(map[string]u32, allocator)
		defer delete(index)
		codes := make([]u32, len(values.spans), allocator)
		for span, i in values.spans {
			if span[0] == ABSENT_SPAN {
				codes[i] = max(u32)
				continue
			}
			text := data[span[0]:span[1]]
			code, numbered := index[text]
			if !numbered {
				code = u32(len(index))
				index[text] = code
			}
			if len(index) > limit {
				delete(codes, allocator)
				return nil
			}
			codes[i] = code
		}
		return codes
	}

	// The triangles of a layer's tessellated polygons. Free it with
	// `triangles_destroy`.
	@(private)
	Triangles :: struct {
		// Three indices per triangle, each into its feature's decoded vertices
		// (see `mln_style.tile_feature_geometry_collection_triangles`).
		indices:    ^support.Shared_Slice(u32), // Strong.
		// Each feature's range of `indices`; nil for a feature without
		// triangles.
		of_feature: [dynamic]Maybe(support.Range(int)), // Owned.
	}

	// Releases the indices and frees the ranges, in that order.
	@(private = "file")
	triangles_destroy :: proc(self: ^Triangles) {
		support.arc_release(self.indices)
		delete(self.of_feature)
		self^ = {}
	}

	// The lines or rings of a feature, as the vertices they take. Free it with
	// `parts_destroy`.
	@(private = "file")
	Parts :: union #no_nil {
		// A point, or the points of a multi-point, as one line. Owned.
		[dynamic]int,
		Parts_Lines,
		Parts_Rings,
	}

	@(private = "file")
	Parts_Lines :: distinct [dynamic]support.Range(int) // Owned.

	// Polygon rings, which decoding closes.
	@(private = "file")
	Parts_Rings :: distinct [dynamic]support.Range(int) // Owned.

	// Frees the list.
	@(private = "file")
	parts_destroy :: proc(self: ^Parts) {
		switch v in self {
		case [dynamic]int:
			delete(v)
		case Parts_Lines:
			delete(v)
		case Parts_Rings:
			delete(v)
		}
		self^ = {}
	}

	// A property column of an `Mlt_Layer` and its name.
	@(private)
	Layer_Column :: struct {
		name:   string, // Owned.
		column: Column, // Owned.
	}

	// A decoded layer of an `Mlt_Tile`, which owns it: what the tile's procs return
	// lives as long as the tile. Free one with `layer_destroy`. Crosses threads:
	// it is only read once shared, and each cache is filled once, under its
	// `sync.Once`. Move it only before it is shared.
	Mlt_Layer :: struct {
		name:           string, // Owned.
		extent:         u32,
		geometry:       mlt_core.Geometry_Values, // Owned.
		ids:            Maybe(Present_Values(u64)), // Owned.
		// The property columns in wire order; of two with the same name, the
		// first. Never grows once the layer is decoded.
		columns:        [dynamic]Layer_Column, // Owned.
		// By name: its place among `columns`, whose names the keys borrow.
		column_index:   map[string]int, // Owned.
		// Pre-tessellated polygon triangles, rebased lazily on first geometry
		// read, under `triangles_once`.
		triangles_once: sync.Once,
		triangles:      Maybe(Triangles), // Owned.
		// What all of these are from.
		allocator:      runtime.Allocator,
	}

	// Frees the fields in order.
	@(private = "file")
	layer_destroy :: proc(self: ^Mlt_Layer) {
		delete(self.name, self.allocator)
		mlt_core.geometry_values_destroy(&self.geometry)
		if ids, ok := &self.ids.?; ok {
			present_values_destroy(ids, self.allocator)
		}
		for &column in self.columns {
			delete(column.name, self.allocator)
			column_destroy(&column.column)
		}
		delete(self.columns)
		// Freeing the map doesn't read its keys, which the columns owned.
		delete(self.column_index)
		if triangles, ok := &self.triangles.?; ok {
			triangles_destroy(triangles)
		}
		self^ = {}
	}

	// Copies what it keeps of `parsed`. Returns memory from `allocator`; free it
	// with `layer_destroy`.
	@(private = "file", require_results)
	layer_make :: proc(parsed: ^mlt_core.Parsed_Layer01, allocator := context.allocator) -> Mlt_Layer {
		layer := Mlt_Layer {
			name         = strings.clone(parsed.name, allocator),
			extent       = u32(parsed.extent),
			geometry     = mlt_core.geometry_values_clone(&parsed.geometry, allocator),
			columns      = make([dynamic]Layer_Column, allocator),
			column_index = make(map[string]int, allocator),
			allocator    = allocator,
		}
		if id := mlt_core.parsed_layer01_id(parsed); id != nil {
			layer.ids = scalar_values(&id^, allocator)
		}
		// A scalar or string column has its own name, a shared dictionary one
		// of its prefix and the suffix for each child.
		for &column in parsed.properties {
			switch &s in column {
			case mlt_core.Parsed_Scalar(bool):
				values := values_from_bools(
					s.presence.values[:],
					mlt_core.present_values_feature_count(&s.presence),
					mlt_core.present_values_iter_optional(&s.presence),
					allocator,
				)
				layer_insert_column(&layer, strings.clone(s.name, allocator), values)
			case mlt_core.Parsed_Scalar(i8):
				layer_insert_column(&layer, strings.clone(s.name, allocator), scalar_values(&s.presence, allocator))
			case mlt_core.Parsed_Scalar(u8):
				layer_insert_column(&layer, strings.clone(s.name, allocator), scalar_values(&s.presence, allocator))
			case mlt_core.Parsed_Scalar(i32):
				layer_insert_column(&layer, strings.clone(s.name, allocator), scalar_values(&s.presence, allocator))
			case mlt_core.Parsed_Scalar(u32):
				layer_insert_column(&layer, strings.clone(s.name, allocator), scalar_values(&s.presence, allocator))
			case mlt_core.Parsed_Scalar(i64):
				layer_insert_column(&layer, strings.clone(s.name, allocator), scalar_values(&s.presence, allocator))
			case mlt_core.Parsed_Scalar(u64):
				layer_insert_column(&layer, strings.clone(s.name, allocator), scalar_values(&s.presence, allocator))
			case mlt_core.Parsed_Scalar(f32):
				layer_insert_column(&layer, strings.clone(s.name, allocator), scalar_values(&s.presence, allocator))
			case mlt_core.Parsed_Scalar(f64):
				layer_insert_column(&layer, strings.clone(s.name, allocator), scalar_values(&s.presence, allocator))
			case mlt_core.Parsed_Strings:
				values: Values
				if entries, codes, coded := mlt_core.parsed_strings_dictionary(&s); coded {
					values = values_dict_strings(entries, codes, allocator)
				} else {
					values = values_plain_strings(&s, allocator)
				}
				layer_insert_column(&layer, strings.clone(s.name, allocator), values)
			case mlt_core.Parsed_Shared_Dict:
				// Share one owned corpus across all child columns instead
				// of copying string bytes per feature per child column.
				raw_corpus := s.data
				corpus := support.shared_string_create(raw_corpus, allocator)
				defer support.arc_release(corpus)
				corpus_base := uintptr(raw_data(raw_corpus))
				for &item in s.items {
					spans := make([][2]u32, mlt_core.parsed_shared_dict_item_feature_count(&item), allocator)
					for &span, i in spans {
						if text, ok := mlt_core.parsed_shared_dict_item_get(&item, &s, i); ok {
							start := u32(uintptr(raw_data(text)) - corpus_base)
							span = {start, start + u32(len(text))}
						} else {
							span = {ABSENT_SPAN, 0}
						}
					}
					layer_insert_column(
						&layer,
						strings.concatenate({s.prefix, item.suffix}, allocator),
						Values_Str{data = support.arc_clone(corpus), spans = spans, shared_dict = true},
					)
				}
			}
		}
		return layer
	}

	// Takes ownership of `name` and `values`, both from the layer's allocator; it
	// frees them if the layer has a column named `name`.
	@(private = "file")
	layer_insert_column :: proc(self: ^Mlt_Layer, name: string, values: Values) {
		if name not_in self.column_index {
			self.column_index[name] = len(self.columns)
			append(&self.columns, Layer_Column{name, column_make(values, self.allocator)})
		} else {
			values := values
			delete(name, self.allocator)
			values_destroy(&values, self.allocator)
		}
	}

	// The column named `key`; nil for none. Borrowed: valid while the layer
	// lives.
	@(private, require_results)
	layer_column :: proc(self: ^Mlt_Layer, key: string) -> ^Column {
		if i, ok := self.column_index[key]; ok {
			return &self.columns[i].column
		}
		return nil
	}

	@(private = "file", require_results)
	layer_feature_type :: proc(self: ^Mlt_Layer, index: int) -> mln_style.Feature_Type {
		// `mlt_layer_feature` checked that `index` is in range.
		switch self.geometry.vector_types[index] {
		case .Point, .Multi_Point:
			return .Point
		case .Line_String, .Multi_Line_String:
			return .Line_String
		case .Polygon, .Multi_Polygon:
			return .Polygon
		}
		return {}
	}

	// The lines or rings of feature `index`. Returns memory from `allocator`;
	// free it with `parts_destroy`.
	@(private = "file")
	layer_parts :: proc(
		self: ^Mlt_Layer,
		index: int,
		allocator := context.allocator,
	) -> (
		parts: Parts,
		err: Tile_Error,
	) {
		offset :: proc(level: []u32, i: int, what: string) -> (value: int, err: Tile_Error) {
			if i >= len(level) {
				return 0, tile_error_geometryf("MLT %s out of range", what)
			}
			return int(level[i]), nil
		}
		span :: proc(level: []u32, i: int, what: string) -> (range: support.Range(int), err: Tile_Error) {
			range.start = offset(level, i, what) or_return
			range.end = offset(level, i + 1, what) or_return
			return range, nil
		}
		// The offsets of `level`; fails for a geometry without them.
		topology :: proc(
			level: Maybe([dynamic]u32),
			type: mlt_core.Geometry_Type,
		) -> (
			offsets: []u32,
			err: Tile_Error,
		) {
			values, ok := level.?
			if !ok {
				return nil, no_topology(type)
			}
			return values[:], nil
		}
		no_topology :: proc(type: mlt_core.Geometry_Type) -> Tile_Error {
			name := mlt_core.geometry_type_debug_names[type]
			return tile_error_geometryf("MLT %s geometry without topology", name)
		}
		// The geometry, else this feature's first part.
		first :: proc(geoms: Maybe([dynamic]u32), i: int) -> (index: int, err: Tile_Error) {
			if g, ok := geoms.?; ok {
				return offset(g[:], i, "geometry offset")
			}
			return i, nil
		}
		// A line: a range of rings, else of parts.
		line :: proc(rings: Maybe([dynamic]u32), part: int, p: []u32) -> (range: support.Range(int), err: Tile_Error) {
			if r, ok := rings.?; ok {
				return span(r[:], offset(p, part, "part offset") or_return, "ring offset")
			}
			return span(p, part, "part offset")
		}

		values := &self.geometry
		// `mlt_layer_feature` checked that `index` is in range.
		geometry_type := values.vector_types[index]
		// The fields rather than their accessors, whose nil is also a level
		// without offsets.
		geoms := values.geometry_offsets
		part_offsets := values.part_offsets
		rings := values.ring_offsets

		if part_offsets == nil && values.index_buffer != nil {
			// Tessellated without topology: only points can be read.
			if geometry_type != .Point {
				return {}, no_topology(geometry_type)
			}
			points := make([dynamic]int, 0, 1, allocator)
			append(&points, index)
			return points, nil
		}
		switch geometry_type {
		case .Point:
			i := first(geoms, index) or_return
			if p, ok := part_offsets.?; ok {
				i = offset(p[:], i, "part offset") or_return
			}
			if r, ok := rings.?; ok {
				i = offset(r[:], i, "ring offset") or_return
			}
			points := make([dynamic]int, 0, 1, allocator)
			append(&points, i)
			return points, nil
		case .Multi_Point:
			g := topology(geoms, geometry_type) or_return
			points := make([dynamic]int, allocator)
			defer if err != nil {
				delete(points)
			}
			range := span(g, index, "geometry offset") or_return
			for i in range.start ..< range.end {
				point := i
				if p, has_parts := part_offsets.?; has_parts {
					point = offset(p[:], i, "part offset") or_return
					if r, has_rings := rings.?; has_rings {
						point = offset(r[:], point, "ring offset") or_return
					}
				}
				append(&points, point)
			}
			return points, nil
		case .Line_String:
			i := first(geoms, index) or_return
			p := topology(part_offsets, geometry_type) or_return
			range := line(rings, i, p) or_return
			lines := make([dynamic]support.Range(int), 0, 1, allocator)
			append(&lines, range)
			return Parts_Lines(lines), nil
		case .Multi_Line_String:
			range := span(topology(geoms, geometry_type) or_return, index, "geometry offset") or_return
			// In a malformed tile, the range can be longer than the lines it
			// has.
			count := 0
			if p, ok := part_offsets.?; ok {
				count = min(support.range_len(range), len(p))
			}
			result := make([dynamic]support.Range(int), 0, count, allocator)
			defer if err != nil {
				delete(result)
			}
			for i in range.start ..< range.end {
				append(&result, line(rings, i, topology(part_offsets, geometry_type) or_return) or_return)
			}
			return Parts_Lines(result), nil
		case .Polygon:
			p := topology(part_offsets, geometry_type) or_return
			r := topology(rings, geometry_type) or_return
			result := make([dynamic]support.Range(int), allocator)
			defer if err != nil {
				delete(result)
			}
			range := span(p, first(geoms, index) or_return, "part offset") or_return
			for i in range.start ..< range.end {
				append(&result, span(r, i, "ring offset") or_return)
			}
			return Parts_Rings(result), nil
		case .Multi_Polygon:
			polygons := span(topology(geoms, geometry_type) or_return, index, "geometry offset") or_return
			result := make([dynamic]support.Range(int), allocator)
			defer if err != nil {
				delete(result)
			}
			for polygon in polygons.start ..< polygons.end {
				p := topology(part_offsets, geometry_type) or_return
				r := topology(rings, geometry_type) or_return
				range := span(p, polygon, "part offset") or_return
				for i in range.start ..< range.end {
					append(&result, span(r, i, "ring offset") or_return)
				}
			}
			return Parts_Rings(result), nil
		}
		return {}, nil
	}

	// The geometry of feature `index`, scaled to `mln_style.EXTENT`. Decoding
	// closes polygon rings, which the tile stores without their closing
	// vertex. Returns memory from `allocator`, but for the triangles, which it
	// shares with the layer; free it with
	// `mln_style.tile_feature_geometry_collection_destroy`.
	@(private = "file")
	layer_geometry :: proc(
		self: ^Mlt_Layer,
		index: int,
		allocator := context.allocator,
	) -> (
		geometry: mln_style.Tile_Feature_Geometry_Collection,
		err: Tile_Error,
	) {
		vertex :: proc(
			vertices: []i32,
			scale: f64,
			i: int,
		) -> (
			coordinate: mln_style.Geometry_Coordinate,
			err: Tile_Error,
		) {
			convert :: proc(v: i32, scale: f64) -> i16 {
				return support.saturating_cast(i16, math.round(f64(v) * scale))
			}
			// `i` comes from a `u32` of the tile, or counts from one.
			start := i * 2
			if start + 2 > len(vertices) {
				return {}, tile_error_geometry("MLT vertex out of range")
			}
			return {convert(vertices[start], scale), convert(vertices[start + 1], scale)}, nil
		}
		line :: proc(
			vertices: []i32,
			scale: f64,
			range: support.Range(int),
			close: bool,
			allocator: runtime.Allocator,
		) -> (
			coords: mln_style.Geometry_Coordinates,
			err: Tile_Error,
		) {
			// In a malformed tile, the range can be longer than the vertices it
			// has.
			count := min(support.range_len(range), len(vertices) / 2)
			result := make(mln_style.Geometry_Coordinates, 0, count + int(close), allocator)
			defer if err != nil {
				delete(result)
			}
			for i in range.start ..< range.end {
				append(&result, vertex(vertices, scale, i) or_return)
			}
			if close && len(result) > 0 {
				append(&result, result[0])
			}
			return result, nil
		}

		vertices := mlt_core.geometry_values_vertices(&self.geometry)
		scale := f64(mln_style.EXTENT) / f64(self.extent)
		parts := layer_parts(self, index, allocator) or_return
		defer parts_destroy(&parts)
		result := mln_style.tile_feature_geometry_collection_make(allocator)
		defer if err != nil {
			mln_style.tile_feature_geometry_collection_destroy(&result)
		}
		switch p in parts {
		case [dynamic]int:
			coords := make(mln_style.Geometry_Coordinates, 0, len(p), allocator)
			append(&result.rings, coords)
			for i in p {
				append(&result.rings[0], vertex(vertices, scale, i) or_return)
			}
		case Parts_Lines:
			reserve(&result.rings, len(p))
			for range in p {
				append(&result.rings, line(vertices, scale, range, false, allocator) or_return)
			}
		case Parts_Rings:
			reserve(&result.rings, len(p))
			for range in p {
				append(&result.rings, line(vertices, scale, range, true, allocator) or_return)
			}
		}
		if self.geometry.index_buffer != nil {
			sync.once_do(&self.triangles_once, proc(env: rawptr) {
					layer := (^Mlt_Layer)(env)
					layer.triangles = layer_triangles(layer, layer.allocator)
				}, self)
			if triangles, ok := self.triangles.?; ok && index < len(triangles.of_feature) {
				if range, has_triangles := triangles.of_feature[index].?; has_triangles {
					mln_style.tile_feature_geometry_collection_set_triangles(
						&result,
						support.arc_clone(triangles.indices),
						range,
					)
				}
			}
		}
		return result, nil
	}

	// The triangles of the tessellated polygons: each polygon and
	// multi-polygon takes the next count of triangles from the index
	// buffer. A feature whose triangles name a vertex it doesn't have, or
	// that the counts run out before, has none. nil for a layer without an index
	// buffer or counts. Returns memory from `allocator`; free it with
	// `triangles_destroy`.
	@(private = "file", require_results)
	layer_triangles :: proc(self: ^Mlt_Layer, allocator := context.allocator) -> Maybe(Triangles) {
		values := &self.geometry
		index_buffer, has_indices := values.index_buffer.?
		if !has_indices {
			return nil
		}
		triangle_offsets, has_counts := values.triangle_offsets.?
		if !has_counts {
			return nil
		}
		indices, counts := index_buffer[:], triangle_offsets[:]
		rebased := make([dynamic]u32, 0, len(indices), allocator)
		of_feature := make([dynamic]Maybe(support.Range(int)), mlt_layer_len(self), allocator)
		ring_lens := make([dynamic][2]u32, allocator)
		defer delete(ring_lens)
		ring_shifts := make([dynamic][2]u32, allocator)
		defer delete(ring_shifts)
		// The next of the runs `counts[run]..counts[run + 1]`.
		run := 0
		for t, index in values.vector_types {
			if t != .Polygon && t != .Multi_Polygon {
				continue
			}
			if run + 1 >= len(counts) {
				break
			}
			from, to := int(counts[run]) * 3, int(counts[run + 1]) * 3
			run += 1
			if from > to || to > len(indices) {
				break
			}
			corners := indices[from:to]
			if len(corners) == 0 {
				continue
			}
			parts, parts_err := layer_parts(self, index, allocator)
			defer parts_destroy(&parts)
			vertices_start, _, range_err := mlt_core.geometry_values_vertex_range(values, index)
			rings, are_rings := parts.(Parts_Rings)
			if parts_err != nil || !are_rings || range_err != nil {
				continue
			}
			clear(&ring_lens)
			for r in rings {
				stored := support.range_len(r)
				append(&ring_lens, [2]u32{u32(stored), u32(stored + int(!support.range_is_empty(r)))})
			}
			first := len(rebased)
			if rebase_triangles(corners, u32(vertices_start), ring_lens[:], &ring_shifts, &rebased) {
				of_feature[index] = support.Range(int){first, len(rebased)}
			}
		}
		return Triangles {
			indices = support.shared_slice_from_dynamic(rebased, allocator = allocator),
			of_feature = of_feature,
		}
	}

	// Groups by geometry type and by each key's value code
	// (`column_codes`): equal codes are equal values, and equal values
	// with distinct codes only split a group. A key without a column is
	// absent from every feature. Returns memory from `allocator`; free it with
	// `feature_groups_destroy`.
	@(private, require_results)
	mlt_layer_group_features :: proc(
		self: ^Mlt_Layer,
		keys: []string,
		allocator := context.allocator,
	) -> (
		groups: Feature_Groups,
		ok: bool,
	) {
		count := mlt_layer_len(self)
		// Grouping costs about as much as evaluating each feature once.
		limit := count / 4 + 8
		columns := make([dynamic]Value_Codes, 0, len(keys), allocator)
		defer delete(columns)
		for key in keys {
			column := layer_column(self, key)
			if column == nil {
				continue
			}
			append(&columns, column_codes(column) or_return)
		}
		// The group of each row of codes. A code is whether there is a value (1
		// or 0) and the value, so that a row of codes is all bytes that tell it
		// apart, and the map's keys, which it owns, are their copies.
		index := make(map[string]u32, allocator)
		defer {
			for row in index {
				delete(row, allocator)
			}
			delete(index)
		}
		codes := make([][2]u64, len(columns) + 1, allocator)
		defer delete(codes, allocator)
		row := string(slice.to_bytes(codes))
		of_feature := make([dynamic]u32, 0, count, allocator)
		defer delete(of_feature)
		first := make([dynamic]int, allocator)
		for i in 0 ..< count {
			codes[len(columns)] = {1, u64(layer_feature_type(self, i))}
			for &column, c in columns {
				code, present := value_codes_get(&column, i)
				codes[c] = {1, code} if present else {}
			}
			group, grouped := index[row]
			if !grouped {
				if len(first) == limit {
					delete(first)
					return {}, false
				}
				group = u32(len(first))
				index[strings.clone(row, allocator)] = group
				append(&first, i)
			}
			append(&of_feature, group)
		}
		return feature_groups_from_assignments(of_feature[:], first, allocator), true
	}

	// Borrowed: valid while the tile lives.
	@(private, require_results)
	mlt_layer_name :: proc(self: ^Mlt_Layer) -> string {
		return self.name
	}

	@(private, require_results)
	mlt_layer_extent :: proc(self: ^Mlt_Layer) -> u32 {
		return self.extent
	}

	@(private, require_results)
	mlt_layer_len :: proc(self: ^Mlt_Layer) -> int {
		return mlt_core.geometry_values_feature_count(&self.geometry)
	}

	// The feature at `index`; fails with `Tile_Error_Out_Of_Range` past the
	// end. The feature borrows the tile's data and owns nothing.
	@(private)
	mlt_layer_feature :: proc(self: ^Mlt_Layer, index: int) -> (feature: Mlt_Feature, err: Tile_Error) {
		if 0 <= index && index < mlt_layer_len(self) {
			return {layer = self, index = index}, nil
		}
		return {}, tile_error_out_of_range(index, mlt_layer_len(self))
	}

	// A feature of an `Mlt_Layer`. Owns nothing.
	Mlt_Feature :: struct {
		layer: ^Mlt_Layer, // Borrowed: valid while a clone of the tile lives.
		index: int,
	}

	@(private, require_results)
	mlt_feature_feature_type :: proc(self: ^Mlt_Feature) -> mln_style.Feature_Type {
		return layer_feature_type(self.layer, self.index)
	}

	// The feature's id: a `u64`, which owns nothing, or `Identifier_Null`.
	@(private, require_results)
	mlt_feature_id :: proc(self: ^Mlt_Feature) -> mln_style.Identifier {
		if ids, has_ids := &self.layer.ids.?; has_ids {
			if id, ok := present_values_get(ids, self.index); ok {
				return id
			}
		}
		return mln_style.Identifier_Null{}
	}

	// The value of the property `key`; not ok for none or an absent value.
	// Borrows the tile's data.
	@(private)
	mlt_feature_value_ref :: proc(self: ^Mlt_Feature, key: string) -> (value: mln_style.Value_Ref, ok: bool) {
		column := layer_column(self.layer, key)
		if column == nil {
			return {}, false
		}
		return values_get(&column.values, self.index)
	}

	// Every property; an absent value is a null. Returns memory from
	// `allocator`; free it with `mln_style.sorted_map_destroy`.
	@(private, require_results)
	mlt_feature_properties :: proc(self: ^Mlt_Feature, allocator := context.allocator) -> mln_style.Property_Map {
		properties := mln_style.value_object_make(allocator)
		for &column in self.layer.columns {
			value: mln_style.Feature_Value = mln_style.Feature_Value_Null{}
			if ref, ok := values_get(&column.column.values, self.index); ok {
				value = mln_style.feature_value_from_value_ref(ref, allocator)
			}
			// The names of a layer's columns are distinct: nothing is replaced.
			_, _ = mln_style.sorted_map_insert(&properties, strings.clone(column.name, allocator), value)
		}
		return properties
	}

	// `layer_geometry`. Free it with
	// `mln_style.tile_feature_geometry_collection_destroy`.
	@(private)
	mlt_feature_geometry :: proc(
		self: ^Mlt_Feature,
		allocator := context.allocator,
	) -> (
		geometry: mln_style.Tile_Feature_Geometry_Collection,
		err: Tile_Error,
	) {
		return layer_geometry(self.layer, self.index, allocator)
	}

	// Appends `corners`, the triangles of a feature as indices of the layer's
	// vertices, to `out` as indices of the feature's decoded vertices; returns
	// `false`, appending nothing, when a corner is not one of the feature's
	// vertices.
	//
	// `first_vertex` is the feature's first vertex in the layer, and `rings`
	// the stored and decoded vertex counts of its rings. A ring decodes one
	// vertex longer than it is stored when decoding closes it, which moves the
	// vertices of the rings after it up by one. `ring_shifts` is scratch space.
	@(private)
	rebase_triangles :: proc(
		corners: []u32,
		first_vertex: u32,
		rings: [][2]u32,
		ring_shifts: ^[dynamic][2]u32,
		out: ^[dynamic]u32,
	) -> bool {
		// The first stored vertex of each ring, and how far decoding moves it.
		clear(ring_shifts)
		stored, decoded: u32
		for ring in rings {
			stored_len, decoded_len := ring[0], ring[1]
			append(ring_shifts, [2]u32{stored, decoded - stored})
			// A malformed tile's offsets can make any counts.
			next_stored, stored_overflow := intrinsics.overflow_add(stored, stored_len)
			next_decoded, decoded_overflow := intrinsics.overflow_add(decoded, decoded_len)
			if stored_overflow || decoded_overflow || decoded_len < stored_len {
				return false
			}
			stored, decoded = next_stored, next_decoded
		}
		// Only a closing vertex before the last ring moves any corner.
		moved := len(ring_shifts) > 0 && ring_shifts[len(ring_shifts) - 1][1] > 0
		first := len(out)
		for corner in corners {
			i := corner - first_vertex
			if i >= stored {
				resize(out, first)
				return false
			}
			shift: u32
			if moved {
				shift = ring_shifts[starts_up_to(ring_shifts[:], i) - 1][1]
			}
			append(out, i + shift)
		}
		return true
	}

	// How many of the rings, in the order of their first vertices, start at or
	// before `i`.
	@(private = "file", require_results)
	starts_up_to :: proc(ring_shifts: [][2]u32, i: u32) -> int {
		low, high := 0, len(ring_shifts)
		for low < high {
			mid := low + (high - low) / 2
			if ring_shifts[mid][0] <= i {
				low = mid + 1
			} else {
				high = mid
			}
		}
		return low
	}
}
