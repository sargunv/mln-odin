package mln_third_party_read_fonts

// OpenType font variations common tables.
//
// Everything here borrows the font's bytes and allocates nothing.
//
// The deltas of a tuple variation are of a type `T`, a glyph's or a CVT
// entry's, which has a member in each of the proc groups
// `tuple_delta_is_point($T) -> bool` and `tuple_delta_make($T, position: u16,
// x, y: i32) -> T`, marked `impl(TupleDelta)`. `Tuple_Variation_Data(T)`,
// `Tuple_Variation(T)`, their iterators and `Tuple_Delta_Iter(T)` have `T` as a
// parameter only to select those procs.
//
// What accumulates the deltas of a glyph is in tables_variations_2.odin.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

NO_VARIATION_INDEX :: u32(0xFFFFFFFF)

// Outer and inner indices for reading from an `Item_Variation_Store`.
Delta_Set_Index :: struct {
	// Outer delta set index.
	outer: u16,
	// Inner delta set index.
	inner: u16,
}

DELTA_SET_INDEX_NO_VARIATION_INDEX :: Delta_Set_Index {
	outer = u16(NO_VARIATION_INDEX >> 16),
	inner = u16(NO_VARIATION_INDEX & 0xFFFF),
}

// A packed `tupleIndex` field: the high 4 bits are flags, the low 12 bits an
// index into the shared tuple records.
Tuple_Index :: distinct u16

// Flag indicating that this tuple variation header includes an embedded
// peak tuple record, immediately after the tupleIndex field.
//
// If set, the low 12 bits of the tupleIndex value are ignored.
//
// Note that this must always be set within the 'cvar' table.
TUPLE_INDEX_EMBEDDED_PEAK_TUPLE :: u16(0x8000)

// Flag indicating that this tuple variation table applies to an
// intermediate region within the variation space.
//
// If set, the header includes the two intermediate-region, start and end
// tuple records, immediately after the peak tuple record (if present).
TUPLE_INDEX_INTERMEDIATE_REGION :: u16(0x4000)
// Flag indicating that the serialized data for this tuple variation table
// includes packed “point” number data.
//
// If set, this tuple variation table uses that number data; if clear,
// this tuple variation table uses shared number data found at the start
// of the serialized data for this glyph variation data or 'cvar' table.
TUPLE_INDEX_PRIVATE_POINT_NUMBERS :: u16(0x2000)
//0x1000	Reserved	Reserved for future use — set to 0.
//
// Mask for the low 12 bits to give the shared tuple records index.
TUPLE_INDEX_TUPLE_INDEX_MASK :: u16(0x0FFF)

@(private)
tuple_index_tuple_len :: #force_inline proc "contextless" (self: Tuple_Index, axis_count: u16, flag: int) -> int {
	if flag == 0 {
		return int(tuple_index_embedded_peak_tuple(self)) * int(axis_count)
	}
	return int(tuple_index_intermediate_region(self)) * int(axis_count)
}

// `true` if the header includes an embedded peak tuple.
tuple_index_embedded_peak_tuple :: #force_inline proc "contextless" (self: Tuple_Index) -> bool {
	return (u16(self) & TUPLE_INDEX_EMBEDDED_PEAK_TUPLE) != 0
}

// `true` if the header includes the two intermediate region tuple records.
tuple_index_intermediate_region :: #force_inline proc "contextless" (self: Tuple_Index) -> bool {
	return (u16(self) & TUPLE_INDEX_INTERMEDIATE_REGION) != 0
}

// `true` if the data for this table includes packed point number data.
tuple_index_private_point_numbers :: #force_inline proc "contextless" (self: Tuple_Index) -> bool {
	return (u16(self) & TUPLE_INDEX_PRIVATE_POINT_NUMBERS) != 0
}

// The shared tuple records index. `ok` is false when the header embeds its peak.
tuple_index_tuple_records_index :: #force_inline proc "contextless" (self: Tuple_Index) -> (index: u16, ok: bool) {
	if tuple_index_embedded_peak_tuple(self) {
		return
	}
	return u16(self) & TUPLE_INDEX_TUPLE_INDEX_MASK, true
}

// Reads the field from its big-endian bytes.
tuple_index_from_raw :: #force_inline proc "contextless" (raw: [2]u8) -> Tuple_Index {
	return Tuple_Index(u16(raw[0]) << 8 | u16(raw[1]))
}

// The 'tupleVariationCount' field of the [Tuple Variation Store Header][header]
//
// The high 4 bits are flags, and the low 12 bits are the number of tuple
// variation tables for this glyph. The count can be any number between 1 and 4095.
//
// [header]: https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#tuple-variation-store-header
Tuple_Variation_Count :: distinct u16

// Flag indicating that some or all tuple variation tables reference a
// shared set of “point” numbers.
//
// These shared numbers are represented as packed point number data at the
// start of the serialized data.
TUPLE_VARIATION_COUNT_SHARED_POINT_NUMBERS :: u16(0x8000)

// Mask for the low 12 bits to give the shared tuple records index.
TUPLE_VARIATION_COUNT_COUNT_MASK :: u16(0x0FFF)

// `true` if any tables reference a shared set of point numbers
tuple_variation_count_shared_point_numbers :: #force_inline proc "contextless" (self: Tuple_Variation_Count) -> bool {
	return (u16(self) & TUPLE_VARIATION_COUNT_SHARED_POINT_NUMBERS) != 0
}

tuple_variation_count_count :: #force_inline proc "contextless" (self: Tuple_Variation_Count) -> u16 {
	return u16(self) & TUPLE_VARIATION_COUNT_COUNT_MASK
}

// Reads the field from its big-endian bytes.
tuple_variation_count_from_raw :: #force_inline proc "contextless" (raw: [2]u8) -> Tuple_Variation_Count {
	return Tuple_Variation_Count(u16(raw[0]) << 8 | u16(raw[1]))
}

// Reads the tuple at `range` of the header's data; `ok` is false when the
// record runs past the data.
@(private = "file")
tuple_variation_header_tuple_at :: proc(self: ^Tuple_Variation_Header, range: Range(int)) -> (tuple: Tuple, ok: bool) {
	values, err := font_data_read_array(
		tuple_variation_header_offset_data(self),
		font_types.Big_Endian(font_types.F2_Dot14),
		range,
	)
	if err != nil {
		return {}, false
	}
	return {values = values}, true
}

// Peak tuple record for this tuple variation table — optional, determined by
// flags in the tupleIndex value.  Note that this must always be included in the
// 'cvar' table.
//
// `ok` is false also for a record that runs past the data.
tuple_variation_header_peak_tuple :: #force_inline proc(self: ^Tuple_Variation_Header) -> (Tuple, bool) {
	if !tuple_index_embedded_peak_tuple(tuple_variation_header_tuple_index(self)) {
		return {}, false
	}
	return tuple_variation_header_tuple_at(self, tuple_variation_header_peak_tuple_byte_range(self))
}

// Intermediate start tuple record for this tuple variation table — optional,
// determined by flags in the tupleIndex value.
//
// `ok` is false also for a record that runs past the data.
tuple_variation_header_intermediate_start_tuple :: #force_inline proc(self: ^Tuple_Variation_Header) -> (Tuple, bool) {
	if !tuple_index_intermediate_region(tuple_variation_header_tuple_index(self)) {
		return {}, false
	}
	return tuple_variation_header_tuple_at(self, tuple_variation_header_intermediate_start_tuple_byte_range(self))
}

// Intermediate end tuple record for this tuple variation table — optional,
// determined by flags in the tupleIndex value.
//
// `ok` is false also for a record that runs past the data.
tuple_variation_header_intermediate_end_tuple :: #force_inline proc(self: ^Tuple_Variation_Header) -> (Tuple, bool) {
	if !tuple_index_intermediate_region(tuple_variation_header_tuple_index(self)) {
		return {}, false
	}
	return tuple_variation_header_tuple_at(self, tuple_variation_header_intermediate_end_tuple_byte_range(self))
}

// The two ends of an intermediate region.
Tuple_Variation_Header_Intermediate_Tuples :: struct {
	start: Tuple,
	end:   Tuple,
}

// Intermediate tuple records for this tuple variation table — optional,
// determined by flags in the tupleIndex value.
//
// nil also for a record that runs past the data.
tuple_variation_header_intermediate_tuples :: #force_inline proc(
	self: ^Tuple_Variation_Header,
) -> Maybe(Tuple_Variation_Header_Intermediate_Tuples) {
	if !tuple_index_intermediate_region(tuple_variation_header_tuple_index(self)) {
		return nil
	}
	start, start_ok := tuple_variation_header_tuple_at(
		self,
		tuple_variation_header_intermediate_start_tuple_byte_range(self),
	)
	end, end_ok := tuple_variation_header_tuple_at(
		self,
		tuple_variation_header_intermediate_end_tuple_byte_range(self),
	)
	if !start_ok || !end_ok {
		return nil
	}
	return Tuple_Variation_Header_Intermediate_Tuples{start, end}
}

// Compute the actual length of this table in bytes
@(private)
tuple_variation_header_byte_len :: #force_inline proc(self: ^Tuple_Variation_Header, axis_count: u16) -> int {
	FIXED_LEN :: size_of(u16) + size_of(Tuple_Index)
	tuple_byte_len := size_of(font_types.F2_Dot14) * int(axis_count)
	index := tuple_variation_header_tuple_index(self)
	peak_len := tuple_byte_len if tuple_index_embedded_peak_tuple(index) else 0
	intermediate_len := tuple_byte_len * 2 if tuple_index_intermediate_region(index) else 0
	return FIXED_LEN + peak_len + intermediate_len
}

tuple_len :: proc(self: ^Tuple) -> int {
	return len(self.values)
}

// The value at `idx`, or `ok = false` past the end.
tuple_get :: #force_inline proc(self: ^Tuple, idx: int) -> (value: font_types.F2_Dot14, ok: bool) {
	if idx < 0 || idx >= len(self.values) {
		return
	}
	return font_types.big_endian_get(self.values[idx]), true
}

// [Packed "Point" Numbers](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#packed-point-numbers)
Packed_Point_Numbers :: struct {
	data: Font_Data,
}

// read point numbers off the front of this data, returning the remaining data
packed_point_numbers_split_off_front :: proc(data: Font_Data) -> (this: Packed_Point_Numbers, remainder: Font_Data) {
	this = {data}
	return this, font_data_split_off(data, packed_point_numbers_total_len(&this)) or_else {}
}

// The number of points in this set
packed_point_numbers_count :: proc(self: ^Packed_Point_Numbers) -> u16 {
	count, _ := packed_point_numbers_count_and_count_bytes(self)
	return count
}

// compute the count, and the number of bytes used to store it
@(private = "file")
packed_point_numbers_count_and_count_bytes :: proc(self: ^Packed_Point_Numbers) -> (count: u16, n_bytes: int) {
	switch first := font_data_read_at(self.data, u8, 0) or_else 0; first {
	case 0:
		return 0, 1
	case 1 ..= 127:
		return u16(first), 1
	case:
		// "If the high bit of the first byte is set, then a second byte is used.
		// The count is read from interpreting the two bytes as a big-endian
		// uint16 value with the high-order bit masked out."
		word_count := (font_data_read_at(self.data, u16, 0) or_else 0) & 0x7FFF
		// a weird case where I'm following fonttools: if the 'use words' bit
		// is set, but the total count is still 0, treat it like 0 first byte
		if word_count == 0 {
			return 0, 2
		}
		return word_count, 2
	}
}

// the number of bytes to encode the packed point numbers
@(private)
packed_point_numbers_total_len :: proc(self: ^Packed_Point_Numbers) -> int {
	n_points, n_bytes := packed_point_numbers_count_and_count_bytes(self)
	if n_points == 0 {
		return n_bytes
	}
	cursor := font_data_cursor(self.data)
	cursor_advance_by(&cursor, n_bytes)

	n_seen: u16
	for n_seen < n_points {
		count, two_bytes := read_control_byte(&cursor) or_break
		word_size := 1 + int(two_bytes)
		run_size := word_size * int(count)
		n_bytes += run_size + 1 // plus the control byte;
		cursor_advance_by(&cursor, run_size)
		n_seen += u16(count)
	}

	return n_bytes
}

// Iterate over the packed points
packed_point_numbers_iter :: proc(self: ^Packed_Point_Numbers) -> Packed_Point_Numbers_Iter {
	count, n_bytes := packed_point_numbers_count_and_count_bytes(self)
	cursor := font_data_cursor(self.data)
	cursor_advance_by(&cursor, n_bytes)
	return {count = count, current_run = {cursor = cursor}}
}

// An iterator over the packed point numbers data.
Packed_Point_Numbers_Iter :: struct {
	count:       u16,
	seen:        u16,
	last_val:    u16,
	current_run: Point_Run_Iter,
}

// Implements the logic for iterating over the individual runs
@(private)
Point_Run_Iter :: struct {
	remaining: u8,
	two_bytes: bool,
	cursor:    Cursor,
}

@(private = "file")
point_run_iter_next :: proc(it: ^Point_Run_Iter) -> (value: u16, ok: bool) {
	// if no items remain in this run, start the next one.
	for it.remaining == 0 {
		it.remaining, it.two_bytes = read_control_byte(&it.cursor) or_return
	}

	it.remaining -= 1
	if it.two_bytes {
		v, err := cursor_read(&it.cursor, u16)
		return v, err == nil
	}
	v, err := cursor_read(&it.cursor, u8)
	return u16(v), err == nil
}

// returns the count and the 'uses_two_bytes' flag from the control byte
@(private = "file")
read_control_byte :: proc(cursor: ^Cursor) -> (count: u8, two_bytes: bool, ok: bool) {
	control, err := cursor_read(cursor, u8)
	if err != nil {
		return
	}
	two_bytes = (control & 0x80) != 0
	count = (control & 0x7F) + 1
	return count, two_bytes, true
}

packed_point_numbers_iter_next :: proc(it: ^Packed_Point_Numbers_Iter) -> (point: u16, ok: bool) {
	// if our count is zero, we keep incrementing forever
	if it.count == 0 {
		result := it.last_val
		next, overflow := intrinsics.overflow_add(it.last_val, 1)
		if overflow {
			return
		}
		it.last_val = next
		return result, true
	}

	if it.count == it.seen {
		return
	}
	it.seen += 1
	delta := point_run_iter_next(&it.current_run) or_return
	next, overflow := intrinsics.overflow_add(it.last_val, delta)
	if overflow {
		return
	}
	it.last_val = next
	return it.last_val, true
}

// [Packed Deltas](https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats#packed-deltas)
Packed_Deltas :: struct {
	data:  Font_Data,
	// How many values we expect
	count: Maybe(int),
}

// NOTE: this is unbounded, and assumes all of data is deltas.
// Hidden: used by tests in write-fonts.
packed_deltas_consume_all :: proc(data: Font_Data) -> Packed_Deltas {
	return {data = data}
}

packed_deltas_count_or_compute :: proc(self: ^Packed_Deltas) -> int {
	if count, ok := self.count.?; ok {
		return count
	}
	return count_all_deltas(self.data)
}

packed_deltas_iter :: proc(self: ^Packed_Deltas) -> Delta_Run_Iter {
	return {limit = self.count, value_type = .I8, cursor = font_data_cursor(self.data)}
}

packed_deltas_fetcher :: proc(self: ^Packed_Deltas) -> Packed_Delta_Fetcher {
	return packed_delta_fetcher_make(self.data.bytes, self.count)
}

@(private)
packed_deltas_x_deltas :: proc(self: ^Packed_Deltas) -> Delta_Run_Iter {
	count := packed_deltas_count_or_compute(self) / 2
	return {limit = count, value_type = .I8, cursor = font_data_cursor(self.data)}
}

@(private)
packed_deltas_y_deltas :: proc(self: ^Packed_Deltas) -> Delta_Run_Iter {
	count := packed_deltas_count_or_compute(self)
	it := Delta_Run_Iter {
		limit      = count,
		value_type = .I8,
		cursor     = font_data_cursor(self.data),
	}
	return delta_run_iter_skip_fast(it, count / 2)
}

// Flag indicating that this run contains no data,
// and that the deltas for this run are all zero.
@(private)
DELTAS_ARE_ZERO :: u8(0x80)
// Flag indicating the data type for delta values in the run.
@(private)
DELTAS_ARE_WORDS :: u8(0x40)
// Mask for the low 6 bits to provide the number of delta values in the run, minus one.
@(private)
DELTA_RUN_COUNT_MASK :: u8(0x3F)

// The type of values for a given delta run (influences the number of bytes per delta)
//
// The variants are intentionally set to the byte size of the type to allow usage
// as a multiplier when computing offsets.
Delta_Run_Type :: enum u8 {
	Zero = 0,
	I8   = 1,
	I16  = 2,
	I32  = 4,
}

// The run type for a given control byte
delta_run_type_make :: proc "contextless" (control: u8) -> Delta_Run_Type {
	// if the top two bits of the control byte (DELTAS_ARE_ZERO and DELTAS_ARE_WORDS) are both set,
	// then the following values are 32-bit.
	// <https://github.com/harfbuzz/boring-expansion-spec/blob/main/VARC.md#tuplevalues>
	are_zero := (control & DELTAS_ARE_ZERO) != 0
	are_words := (control & DELTAS_ARE_WORDS) != 0
	switch {
	case !are_zero && !are_words:
		return .I8
	case !are_zero && are_words:
		return .I16
	case are_zero && !are_words:
		return .Zero
	case:
		return .I32
	}
}

// Implements the logic for iterating over the individual runs
Delta_Run_Iter :: struct {
	limit:            Maybe(int), // when nil, consume all available data
	remaining_in_run: u8,
	value_type:       Delta_Run_Type,
	cursor:           Cursor,
}

// A decoding helper that adds packed deltas directly to an output slice.
Packed_Delta_Fetcher :: struct {
	data:            []u8, // Borrowed: valid until the font data is freed.
	pos:             int,
	end:             int,
	run_count:       int,
	value_type:      Delta_Run_Type,
	remaining_total: Maybe(int),
}

@(private = "file")
packed_delta_fetcher_make :: proc(data: []u8, count: Maybe(int)) -> Packed_Delta_Fetcher {
	return {data = data, end = len(data), value_type = .I8, remaining_total = count}
}

@(private = "file")
packed_delta_fetcher_ensure_run :: #force_inline proc(self: ^Packed_Delta_Fetcher) -> Read_Error {
	if self.run_count > 0 {
		return nil
	}
	if self.pos >= self.end {
		return Read_Error_Out_Of_Bounds{}
	}
	control := self.data[self.pos]
	self.pos += 1
	self.run_count = int(control & DELTA_RUN_COUNT_MASK) + 1
	self.value_type = delta_run_type_make(control)
	width := int(self.value_type)
	needed := self.run_count * width
	if self.pos + needed > self.end {
		return Read_Error_Out_Of_Bounds{}
	}
	return nil
}

packed_delta_fetcher_skip :: proc(self: ^Packed_Delta_Fetcher, n: int) -> Read_Error {
	n := n
	if remaining_total, ok := self.remaining_total.?; ok {
		if n > remaining_total {
			return Read_Error_Out_Of_Bounds{}
		}
		self.remaining_total = remaining_total - n
	}
	for n > 0 {
		packed_delta_fetcher_ensure_run(self) or_return
		take := min(n, self.run_count)
		width := int(self.value_type)
		self.pos += take * width
		self.run_count -= take
		n -= take
	}
	return nil
}

packed_delta_fetcher_add_to_f32_scaled :: proc(self: ^Packed_Delta_Fetcher, out: []f32, scale: f32) -> Read_Error {
	return packed_delta_fetcher_add_to_scaled(self, out, scale, proc(delta: i32) -> f32 {return f32(delta)})
}

// Adds packed deltas without losing precision from 32-bit integer values.
packed_delta_fetcher_add_to_f64_scaled :: proc(self: ^Packed_Delta_Fetcher, out: []f64, scale: f64) -> Read_Error {
	return packed_delta_fetcher_add_to_scaled(self, out, scale, proc(delta: i32) -> f64 {return f64(delta)})
}

@(private = "file")
packed_delta_fetcher_add_to_scaled :: proc(
	self: ^Packed_Delta_Fetcher,
	out: []$T,
	scale: T,
	convert: proc(delta: i32) -> T,
) -> Read_Error {
	remaining := len(out)
	if remaining_total, ok := self.remaining_total.?; ok {
		if remaining > remaining_total {
			return Read_Error_Out_Of_Bounds{}
		}
		self.remaining_total = remaining_total - remaining
	}
	idx := 0
	for remaining > 0 {
		packed_delta_fetcher_ensure_run(self) or_return
		take := min(remaining, self.run_count)
		switch self.value_type {
		case .Zero:
			// nothing to add
			idx += take
		case .I8:
			bytes := self.data[self.pos:self.pos + take]
			for b in bytes {
				out[idx] += convert(i32(i8(b))) * scale
				idx += 1
			}
			self.pos += take
		case .I16:
			bytes := self.data[self.pos:self.pos + take * 2]
			for i := 0; i + 2 <= len(bytes); i += 2 {
				delta := i32(i16(u16(bytes[i]) << 8 | u16(bytes[i + 1])))
				out[idx] += convert(delta) * scale
				idx += 1
			}
			self.pos += take * 2
		case .I32:
			bytes := self.data[self.pos:self.pos + take * 4]
			for i := 0; i + 4 <= len(bytes); i += 4 {
				delta := i32(
					u32(bytes[i]) << 24 | u32(bytes[i + 1]) << 16 | u32(bytes[i + 2]) << 8 | u32(bytes[i + 3]),
				)
				out[idx] += convert(delta) * scale
				idx += 1
			}
			self.pos += take * 4
		}
		self.run_count -= take
		remaining -= take
	}
	return nil
}

// Counts the number of deltas available in the given data, avoiding
// excessive reads.
@(private = "file")
count_all_deltas :: proc(data: Font_Data) -> int {
	count := 0
	offset := 0
	for {
		control := font_data_read_at(data, u8, offset) or_break
		run_count := int(control & DELTA_RUN_COUNT_MASK) + 1
		count += run_count
		offset += run_count * int(delta_run_type_make(control)) + 1
	}
	return count
}

// The cursor just past the deltas this iterator covers: its limit, or all
// of its data when it has none. Takes ownership of `self` (a copy).
@(private)
delta_run_iter_end :: proc(self: Delta_Run_Iter) -> Cursor {
	self := self
	if limit, ok := self.limit.?; ok {
		return delta_run_iter_skip_fast(self, limit).cursor
	}
	// No limit: jump over runs without decoding values.
	cursor_advance_by(&self.cursor, int(self.remaining_in_run) * int(self.value_type))
	for delta_run_iter_read_next_control(&self) {
		cursor_advance_by(&self.cursor, int(self.remaining_in_run) * int(self.value_type))
	}
	return self.cursor
}

// Skips `n` deltas without reading the actual delta values.
delta_run_iter_skip_fast :: #force_inline proc(self: Delta_Run_Iter, n: int) -> Delta_Run_Iter {
	self := self
	wanted := n
	for wanted > int(self.remaining_in_run) {
		// Consume the rest of this run and move to the next.
		cursor_advance_by(&self.cursor, int(self.remaining_in_run) * int(self.value_type))
		wanted -= int(self.remaining_in_run)
		if !delta_run_iter_read_next_control(&self) {
			self.limit = 0
			return self
		}
	}
	self.remaining_in_run -= u8(wanted)
	cursor_advance_by(&self.cursor, wanted * int(self.value_type))
	if limit, ok := self.limit.?; ok {
		self.limit = usize_saturating_sub(limit, n)
	}
	return self
}

// Returns false at the end of the data.
@(private = "file")
delta_run_iter_read_next_control :: #force_inline proc(self: ^Delta_Run_Iter) -> bool {
	self.remaining_in_run = 0
	control, err := cursor_read(&self.cursor, u8)
	if err != nil {
		return false
	}
	self.value_type = delta_run_type_make(control)
	self.remaining_in_run = (control & DELTA_RUN_COUNT_MASK) + 1
	return true
}

delta_run_iter_next :: #force_inline proc(it: ^Delta_Run_Iter) -> (delta: i32, ok: bool) {
	if limit, has_limit := it.limit.?; has_limit {
		if limit == 0 {
			return
		}
		it.limit = limit - 1
	}
	if it.remaining_in_run == 0 && !delta_run_iter_read_next_control(it) {
		return
	}
	it.remaining_in_run -= 1
	switch it.value_type {
	case .Zero:
		return 0, true
	case .I8:
		v, err := cursor_read(&it.cursor, i8)
		return i32(v), err == nil
	case .I16:
		v, err := cursor_read(&it.cursor, i16)
		return i32(v), err == nil
	case .I32:
		v, err := cursor_read(&it.cursor, i32)
		return v, err == nil
	}
	return
}

// A helper type for iterating over `Tuple_Variation_Header`s.
Tuple_Variation_Header_Iter :: struct {
	data:       Font_Data,
	n_headers:  int,
	current:    int,
	axis_count: u16,
}

tuple_variation_header_iter_next :: #force_inline proc(
	it: ^Tuple_Variation_Header_Iter,
) -> (
	header: Tuple_Variation_Header,
	err: Read_Error,
	ok: bool,
) {
	if it.current == it.n_headers {
		return
	}
	it.current += 1
	next, next_err := tuple_variation_header_read(it.data, it.axis_count)

	next_len := 0
	if next_err == nil {
		next_len = tuple_variation_header_byte_len(&next, it.axis_count)
	}
	it.data = font_data_split_off(it.data, next_len) or_return
	return next, next_err, true
}

// The tuple variation data of a glyph (gvar) or of the control value table
// (cvar). `T` is its `TupleDelta` type.
Tuple_Variation_Data :: struct($T: typeid) {
	axis_count:           u16,
	shared_tuples:        Maybe(Computed_Array(Tuple, u16)),
	shared_point_numbers: Maybe(Packed_Point_Numbers),
	tuple_count:          Tuple_Variation_Count,
	// the data for all the tuple variation headers
	header_data:          Font_Data,
	// the data for all the tuple bodies
	serialized_data:      Font_Data,
}

tuple_variation_data_tuples :: proc(self: ^Tuple_Variation_Data($T)) -> Tuple_Variation_Iter(T) {
	return {
		parent = self^,
		header_iter = {
			data = self.header_data,
			n_headers = tuple_variation_data_tuple_count(self),
			axis_count = self.axis_count,
		},
		serialized_data = self.serialized_data,
	}
}

// Returns an iterator over all of the pairs of (variation tuple, scalar)
// for this glyph that are active for the given set of normalized
// coordinates.
//
// `coords` is borrowed by the iterator.
tuple_variation_data_active_tuples_at :: proc(
	self: ^Tuple_Variation_Data($T),
	coords: []font_types.F2_Dot14,
) -> Active_Tuple_Variation_Iter(T) {
	return tuple_variation_data_active_tuples_at_with_scalars(self, coords, nil)
}

// Returns an iterator over the tuples that apply at `coords`, reusing
// `scalars`.
//
// `scalars` holds one entry per shared tuple, from
// `gvar_compute_scalars`. A tuple that names a shared peak and no
// range of its own has the same scalar everywhere, so it is read from
// there. A tuple with its own range, or one `scalars` does not reach, is
// computed here.
//
// `coords` and `scalars` are borrowed by the iterator.
tuple_variation_data_active_tuples_at_with_scalars :: proc(
	self: ^Tuple_Variation_Data($T),
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> Active_Tuple_Variation_Iter(T) {
	return {
		coords = coords,
		scalars = scalars,
		parent = self^,
		header_iter = {
			data = self.header_data,
			n_headers = tuple_variation_data_tuple_count(self),
			axis_count = self.axis_count,
		},
		serialized_data = self.serialized_data,
	}
}

@(private)
tuple_variation_data_tuple_count :: proc(self: ^Tuple_Variation_Data($T)) -> int {
	return int(tuple_variation_count_count(self.tuple_count))
}

// An iterator over the `Tuple_Variation`s for a specific glyph.
Tuple_Variation_Iter :: struct($T: typeid) {
	current:         int,
	parent:          Tuple_Variation_Data(T),
	header_iter:     Tuple_Variation_Header_Iter,
	serialized_data: Font_Data,
}

tuple_variation_iter_next :: #force_inline proc(
	it: ^Tuple_Variation_Iter($T),
) -> (
	variation: Tuple_Variation(T),
	ok: bool,
) {
	if tuple_variation_data_tuple_count(&it.parent) == it.current {
		return
	}
	it.current += 1

	// FIXME: is it okay to discard an error here?
	header, err := tuple_variation_header_iter_next(&it.header_iter) or_return
	if err != nil {
		return
	}
	data_len := int(tuple_variation_header_variation_data_size(&header))
	var_data := font_data_take_up_to(&it.serialized_data, data_len) or_return

	return {
			axis_count = it.parent.axis_count,
			header = header,
			shared_tuples = it.parent.shared_tuples,
			serialized_data = var_data,
			shared_point_numbers = it.parent.shared_point_numbers,
		},
		true
}

// An iterator over the active `Tuple_Variation`s for a specific glyph
// for a given set of coordinates.
Active_Tuple_Variation_Iter :: struct($T: typeid) {
	coords:          []font_types.F2_Dot14, // Borrowed: valid until the iterator is done.
	scalars:         []font_types.Fixed, // Borrowed: valid until the iterator is done.
	parent:          Tuple_Variation_Data(T),
	header_iter:     Tuple_Variation_Header_Iter,
	serialized_data: Font_Data,
	data_offset:     int,
}

active_tuple_variation_iter_next :: #force_inline proc(
	it: ^Active_Tuple_Variation_Iter($T),
) -> (
	variation: Tuple_Variation(T),
	scalar: font_types.Fixed,
	ok: bool,
) {
	for {
		header, err := tuple_variation_header_iter_next(&it.header_iter) or_return
		if err != nil {
			return
		}
		data_len := int(tuple_variation_header_variation_data_size(&header))
		data_start := it.data_offset
		data_end := data_start + data_len // a u16 past an in-bounds offset: cannot overflow
		it.data_offset = data_end
		if s, applies := compute_scalar(
			&header,
			int(it.parent.axis_count),
			&it.parent.shared_tuples,
			it.coords,
			it.scalars,
		); applies {
			var_data := font_data_slice(it.serialized_data, Range(int){data_start, data_end}) or_return
			return {
					axis_count = it.parent.axis_count,
					header = header,
					shared_tuples = it.parent.shared_tuples,
					serialized_data = var_data,
					shared_point_numbers = it.parent.shared_point_numbers,
				},
				s,
				true
		}
	}
}

// Marks a shared tuple scalar that was never computed.
//
// A glyph names shared tuples by index and need not name them all, so a
// slice of scalars can carry gaps. Variation store regions are dense and
// need no such mark.
//
// No computed scalar can equal this: a scalar is a product of ratios, each
// held between zero and one.
NOT_COMPUTED :: font_types.FIXED_MAX

// A single set of tuple variation data
Tuple_Variation :: struct($T: typeid) {
	axis_count:           u16,
	header:               Tuple_Variation_Header,
	shared_tuples:        Maybe(Computed_Array(Tuple, u16)),
	serialized_data:      Font_Data,
	shared_point_numbers: Maybe(Packed_Point_Numbers),
}

// Returns true if this tuple provides deltas for all points in a glyph.
tuple_variation_has_deltas_for_all_points :: proc(self: ^Tuple_Variation($T)) -> bool {
	if tuple_index_private_point_numbers(tuple_variation_header_tuple_index(&self.header)) {
		numbers := Packed_Point_Numbers {
			data = self.serialized_data,
		}
		return packed_point_numbers_count(&numbers) == 0
	}
	shared := (&self.shared_point_numbers.?) or_return
	return packed_point_numbers_count(shared) == 0
}

tuple_variation_point_numbers :: proc(self: ^Tuple_Variation($T)) -> Packed_Point_Numbers_Iter {
	point_numbers, _ := tuple_variation_point_numbers_and_packed_deltas(self)
	return packed_point_numbers_iter(&point_numbers)
}

// Returns the 'peak' tuple for this variation
tuple_variation_peak :: proc(self: ^Tuple_Variation($T)) -> Tuple {
	if idx, has_idx := tuple_index_tuple_records_index(tuple_variation_header_tuple_index(&self.header)); has_idx {
		if shared, has_shared := &self.shared_tuples.?; has_shared {
			if tuple, err := computed_array_get(shared, int(idx)); err == nil {
				return tuple
			}
		}
	}
	return tuple_variation_header_peak_tuple(&self.header) or_else {}
}

tuple_variation_intermediate_start :: proc(self: ^Tuple_Variation($T)) -> (Tuple, bool) {
	return tuple_variation_header_intermediate_start_tuple(&self.header)
}

tuple_variation_intermediate_end :: proc(self: ^Tuple_Variation($T)) -> (Tuple, bool) {
	return tuple_variation_header_intermediate_end_tuple(&self.header)
}

// Compute the fixed point scalar for this tuple at the given location in
// variation space.
//
// The `coords` slice must be of lesser or equal length to the number of
// axes. If it is less, missing (trailing) axes will be assumed to have
// zero values.
//
// Returns `ok = false` if this tuple is not applicable at the provided
// coordinates (e.g. if the resulting scalar is zero).
tuple_variation_compute_scalar :: proc(
	self: ^Tuple_Variation($T),
	coords: []font_types.F2_Dot14,
) -> (
	scalar: font_types.Fixed,
	ok: bool,
) {
	return compute_scalar(&self.header, int(self.axis_count), &self.shared_tuples, coords, nil)
}

// Compute the floating point scalar for this tuple at the given location
// in variation space.
//
// The `coords` slice must be of lesser or equal length to the number of
// axes. If it is less, missing (trailing) axes will be assumed to have
// zero values.
//
// Returns `ok = false` if this tuple is not applicable at the provided
// coordinates (e.g. if the resulting scalar is zero).
tuple_variation_compute_scalar_f32 :: proc(
	self: ^Tuple_Variation($T),
	coords: []font_types.F2_Dot14,
) -> (
	scalar: f32,
	ok: bool,
) {
	scalar = 1.0
	peak := tuple_variation_peak(self)
	inter_start, has_start := tuple_variation_header_intermediate_start_tuple(&self.header)
	inter_end, has_end := tuple_variation_header_intermediate_end_tuple(&self.header)
	if tuple_len(&peak) != int(self.axis_count) {
		return 0, false
	}
	for i in 0 ..< int(self.axis_count) {
		coord := i32(i16(coords[i])) if i < len(coords) else 0
		peak_value := i32(i16(tuple_get(&peak, i) or_else 0))
		if peak_value == 0 || peak_value == coord {
			continue
		}
		if coord == 0 {
			return 0, false
		}
		if has_start && has_end {
			start := i32(i16(tuple_get(&inter_start, i) or_else 0))
			end := i32(i16(tuple_get(&inter_end, i) or_else 0))
			if start > peak_value || peak_value > end || (start < 0 && end > 0 && peak_value != 0) {
				continue
			}
			if coord < start || coord > end {
				return 0, false
			}
			if coord < peak_value {
				if peak_value != start {
					scalar *= f32(coord - start) / f32(peak_value - start)
				}
			} else if peak_value != end {
				scalar *= f32(end - coord) / f32(end - peak_value)
			}
		} else {
			if coord < min(peak_value, 0) || coord > max(peak_value, 0) {
				return 0, false
			}
			scalar *= f32(coord) / f32(peak_value)
		}
	}
	return scalar, true
}

// Iterate over the deltas for this tuple.
//
// This does not account for scaling. Returns only explicitly encoded
// deltas, e.g. an omission by IUP will not be present.
tuple_variation_deltas :: proc(self: ^Tuple_Variation($T)) -> Tuple_Delta_Iter(T) {
	point_numbers, packed_deltas := tuple_variation_point_numbers_and_packed_deltas(self)
	count := int(packed_point_numbers_count(&point_numbers))
	deltas: Packed_Deltas
	if count == 0 {
		deltas = packed_deltas_consume_all(packed_deltas)
	} else {
		deltas = Packed_Deltas {
			data  = packed_deltas,
			count = count * 2 if tuple_delta_is_point(T) else count,
		}
	}
	return tuple_delta_iter_make(T, &point_numbers, deltas)
}

@(private)
tuple_variation_point_numbers_and_packed_deltas :: proc(
	self: ^Tuple_Variation($T),
) -> (
	point_numbers: Packed_Point_Numbers,
	packed_deltas: Font_Data,
) {
	if tuple_index_private_point_numbers(tuple_variation_header_tuple_index(&self.header)) {
		return packed_point_numbers_split_off_front(self.serialized_data)
	}
	return self.shared_point_numbers.? or_else {}, self.serialized_data
}

// This is basically a manually applied loop unswitching optimization
// for reading deltas. It reads each typed run into a slice for processing
// instead of handling each delta individually with all the necessary
// branching that implies.
//
// `f` gets each delta that is not zero, and `data`.
@(private)
read_dense_deltas :: proc(
	cursor: ^Cursor,
	deltas: []$T,
	f: proc(delta: ^T, new_delta: i32, data: $D),
	data: D,
) -> Read_Error {
	count := len(deltas)
	cur := 0
	for cur < count {
		control := cursor_read(cursor, u8) or_return
		value_type := delta_run_type_make(control)
		run_count := int((control & DELTA_RUN_COUNT_MASK) + 1)
		if cur + run_count > len(deltas) {
			return Read_Error_Out_Of_Bounds{}
		}
		dest := deltas[cur:cur + run_count]
		switch value_type {
		case .Zero:
		case .I8:
			packed_deltas := cursor_read_array(cursor, i8, run_count) or_return
			for i in 0 ..< min(len(dest), len(packed_deltas)) {
				f(&dest[i], i32(packed_deltas[i]), data)
			}
		case .I16:
			packed_deltas := cursor_read_array(cursor, font_types.Big_Endian(i16), run_count) or_return
			for i in 0 ..< min(len(dest), len(packed_deltas)) {
				f(&dest[i], i32(font_types.big_endian_get(packed_deltas[i])), data)
			}
		case .I32:
			packed_deltas := cursor_read_array(cursor, font_types.Big_Endian(i32), run_count) or_return
			for i in 0 ..< min(len(dest), len(packed_deltas)) {
				f(&dest[i], font_types.big_endian_get(packed_deltas[i]), data)
			}
		}
		cur += run_count
	}
	return nil
}

// See `read_dense_deltas`'s docs.
//
// `f` gets the index of each point, its delta and `data`.
@(private)
read_sparse_deltas :: proc(
	cursor: ^Cursor,
	point_numbers: ^Packed_Point_Numbers,
	count: int,
	f: proc(ix: int, new_delta: i32, data: $D),
	data: D,
) -> Read_Error {
	cur := 0
	points_iter := packed_point_numbers_iter(point_numbers)
	for cur < count {
		control := cursor_read(cursor, u8) or_return
		value_type := delta_run_type_make(control)
		run_count := int((control & DELTA_RUN_COUNT_MASK) + 1)
		switch value_type {
		case .Zero:
			for _ in 0 ..< run_count {
				point_ix := require_in_bounds(packed_point_numbers_iter_next(&points_iter)) or_return
				f(int(point_ix), 0, data)
			}
		case .I8:
			packed_deltas := cursor_read_array(cursor, i8, run_count) or_return
			for new_delta in packed_deltas {
				point_ix := packed_point_numbers_iter_next(&points_iter) or_break
				f(int(point_ix), i32(new_delta), data)
			}
		case .I16:
			packed_deltas := cursor_read_array(cursor, font_types.Big_Endian(i16), run_count) or_return
			for new_delta in packed_deltas {
				point_ix := packed_point_numbers_iter_next(&points_iter) or_break
				f(int(point_ix), i32(font_types.big_endian_get(new_delta)), data)
			}
		case .I32:
			packed_deltas := cursor_read_array(cursor, font_types.Big_Endian(i32), run_count) or_return
			for new_delta in packed_deltas {
				point_ix := packed_point_numbers_iter_next(&points_iter) or_break
				f(int(point_ix), font_types.big_endian_get(new_delta), data)
			}
		}
		cur += run_count
	}
	return nil
}

// Compute the fixed point scalar for this tuple at the given location in
// variation space.
//
// The `coords` slice must be of lesser or equal length to the number of
// axes. If it is less, missing (trailing) axes will be assumed to have
// zero values.
//
// Returns `ok = false` if this tuple is not applicable at the provided
// coordinates (e.g. if the resulting scalar is zero).
@(private = "file")
compute_scalar :: #force_inline proc(
	header: ^Tuple_Variation_Header,
	axis_count: int,
	shared_tuples: ^Maybe(Computed_Array(Tuple, u16)),
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	scalar: font_types.Fixed,
	ok: bool,
) {
	tuple_idx := tuple_variation_header_tuple_index(header)
	intermediate := tuple_variation_header_intermediate_tuples(header)
	peak: Tuple
	if shared_index, has_shared_index := tuple_index_tuple_records_index(tuple_idx); has_shared_index {
		// A shared peak with no range of its own has the same scalar
		// wherever it is named, so a cached value applies.
		if intermediate == nil && int(shared_index) < len(scalars) && scalars[shared_index] != NOT_COMPUTED {
			cached := scalars[shared_index]
			return cached, cached != font_types.FIXED_ZERO
		}
		shared := (&shared_tuples.?) or_return
		tuple, err := computed_array_get(shared, int(shared_index))
		if err != nil {
			return
		}
		peak = tuple
	} else {
		peak = tuple_variation_header_peak_tuple(header) or_return
	}
	if tuple_len(&peak) != axis_count {
		return
	}
	return scalar_for(&peak, intermediate, coords)
}

// Computes the scalar for a peak at `coords`, interpolating over the tuple's
// range if it states one.
//
// `ok = false` where the tuple does not apply, which a scalar of zero also
// expresses.
@(private)
scalar_for :: proc(
	peak: ^Tuple,
	intermediate: Maybe(Tuple_Variation_Header_Intermediate_Tuples),
	coords: []font_types.F2_Dot14,
) -> (
	scalar: font_types.Fixed,
	ok: bool,
) {
	intermediate := intermediate
	scalar = font_types.FIXED_ONE
	for raw_peak, i in peak.values {
		if font_types.big_endian_get(raw_peak) == font_types.F2_DOT14_ZERO {
			continue
		}
		coord := coords[i] if i < len(coords) else font_types.F2_DOT14_ZERO
		if coord == font_types.F2_DOT14_ZERO {
			return 0, false
		}
		peak_value := font_types.big_endian_get(raw_peak)
		if peak_value == coord {
			continue
		}
		if inter, has_inter := &intermediate.?; has_inter {
			start := tuple_get(&inter.start, i) or_else font_types.F2_DOT14_ZERO
			end := tuple_get(&inter.end, i) or_else font_types.F2_DOT14_ZERO
			// A region that does not enclose its own peak, or that straddles
			// the default, is invalid and contributes a factor of one. This
			// mirrors the OpenType algorithm and the sibling scalar
			// computations (`tuple_variation_compute_scalar_f32`,
			// `variation_region_compute_scalar`); without it a malformed
			// region interpolates where it should be skipped.
			if start > peak_value ||
			   peak_value > end ||
			   (start < font_types.F2_DOT14_ZERO && end > font_types.F2_DOT14_ZERO) {
				continue
			}
			if coord <= start || coord >= end {
				return 0, false
			}
			coord_fixed := font_types.f2_dot14_to_fixed(coord)
			peak_fixed := font_types.f2_dot14_to_fixed(peak_value)
			if coord_fixed < peak_fixed {
				start_fixed := font_types.f2_dot14_to_fixed(start)
				scalar = font_types.fixed_mul_div(scalar, coord_fixed - start_fixed, peak_fixed - start_fixed)
			} else {
				end_fixed := font_types.f2_dot14_to_fixed(end)
				scalar = font_types.fixed_mul_div(scalar, end_fixed - coord_fixed, end_fixed - peak_fixed)
			}
		} else {
			if coord < min(peak_value, font_types.F2_DOT14_ZERO) || coord > max(peak_value, font_types.F2_DOT14_ZERO) {
				return 0, false
			}
			coord_fixed := font_types.f2_dot14_to_fixed(coord)
			peak_fixed := font_types.f2_dot14_to_fixed(peak_value)
			scalar = font_types.fixed_mul_div(scalar, coord_fixed, peak_fixed)
		}
	}
	return scalar, scalar != font_types.FIXED_ZERO
}

@(private)
Tuple_Delta_Values :: union #no_nil {
	// Point deltas have separate runs for x and y coordinates.
	Tuple_Delta_Values_Points,
	Delta_Run_Iter,
}

@(private)
Tuple_Delta_Values_Points :: struct {
	x: Delta_Run_Iter,
	y: Delta_Run_Iter,
}

// An iterator over the deltas for a glyph.
Tuple_Delta_Iter :: struct($T: typeid) {
	cur:        int,
	// if nil all points get deltas, if set specifies subset of points that do
	points:     Maybe(Packed_Point_Numbers_Iter),
	next_point: int,
	values:     Tuple_Delta_Values,
}

@(private = "file")
tuple_delta_iter_make :: proc(
	$T: typeid,
	points: ^Packed_Point_Numbers,
	deltas: Packed_Deltas,
) -> Tuple_Delta_Iter(T) {
	deltas := deltas
	points_iter := packed_point_numbers_iter(points)
	next_point, has_next := packed_point_numbers_iter_next(&points_iter)
	values: Tuple_Delta_Values
	if tuple_delta_is_point(T) {
		values = Tuple_Delta_Values_Points{packed_deltas_x_deltas(&deltas), packed_deltas_y_deltas(&deltas)}
	} else {
		values = packed_deltas_iter(&deltas)
	}
	return {points = points_iter if has_next else nil, next_point = int(next_point), values = values}
}

tuple_delta_iter_next :: proc(it: ^Tuple_Delta_Iter($T)) -> (delta: T, ok: bool) {
	for {
		// without points, every point has a delta: just take the next one
		position := it.cur
		if points, has_points := &it.points.?; has_points {
			// if we have points then result is sparse; only some points have deltas
			if it.cur > it.next_point {
				it.next_point = int(packed_point_numbers_iter_next(points) or_return)
			}
			position = it.next_point
		}
		if position != it.cur {
			it.cur += 1
			continue
		}
		dx, dy: i32
		switch &values in it.values {
		case Tuple_Delta_Values_Points:
			dx = delta_run_iter_next(&values.x) or_return
			dy = delta_run_iter_next(&values.y) or_return
		case Delta_Run_Iter:
			dx = delta_run_iter_next(&values) or_return
		}
		it.cur += 1
		return tuple_delta_make(T, u16(position), dx, dy), true
	}
}

entry_format_entry_size :: proc "contextless" (self: Entry_Format) -> u8 {
	return ((u8(self) & u8(ENTRY_FORMAT_MAP_ENTRY_SIZE_MASK)) >> 4) + 1
}

entry_format_bit_count :: proc "contextless" (self: Entry_Format) -> u8 {
	return (u8(self) & u8(ENTRY_FORMAT_INNER_INDEX_BIT_COUNT_MASK)) + 1
}

// The size of the mapping data of a map of `map_count` entries, for the
// generated tables.
@(private)
entry_format_map_size :: proc "contextless" (self: Entry_Format, map_count: $C) -> int where C == u16 || C == u32 {
	return int(entry_format_entry_size(self)) * int(u32(map_count))
}

// Returns the delta set index for the specified value.
delta_set_index_map_get :: proc(self: ^Delta_Set_Index_Map, index: u32) -> (entry: Delta_Set_Index, err: Read_Error) {
	entry_format: Entry_Format
	map_count: u32
	data_bytes: []u8
	switch &table in self {
	case Delta_Set_Index_Map_Format0:
		entry_format, map_count, data_bytes =
			delta_set_index_map_format0_entry_format(&table),
			u32(delta_set_index_map_format0_map_count(&table)),
			delta_set_index_map_format0_map_data(&table)
	case Delta_Set_Index_Map_Format1:
		entry_format, map_count, data_bytes =
			delta_set_index_map_format1_entry_format(&table),
			delta_set_index_map_format1_map_count(&table),
			delta_set_index_map_format1_map_data(&table)
	}
	if map_count == 0 {
		return {outer = u16(index >> 16), inner = u16(index)}, nil
	}
	entry_size := entry_format_entry_size(entry_format)
	data := Font_Data{data_bytes}
	// "if an index into the mapping array is used that is greater than or equal to
	// mapCount, then the last logical entry of the mapping array is used."
	// https://learn.microsoft.com/en-us/typography/opentype/spec/otvarcommonformats
	// #associating-target-items-to-variation-data
	clamped_index := min(index, map_count - 1)
	offset := int(clamped_index) * int(entry_size)
	value: u32
	switch entry_size {
	case 1:
		value = u32(font_data_read_at(data, u8, offset) or_return)
	case 2:
		value = u32(font_data_read_at(data, u16, offset) or_return)
	case 3:
		value = font_types.uint24_to_u32(font_data_read_at(data, font_types.Uint24, offset) or_return)
	case 4:
		value = font_data_read_at(data, u32, offset) or_return
	case:
		return {}, Read_Error_Malformed_Data("invalid entry size in DeltaSetIndexMap")
	}
	bit_count := entry_format_bit_count(entry_format)
	return {outer = u16(value >> bit_count), inner = u16(value & ((1 << bit_count) - 1))}, nil
}

// Computes the delta value for the specified index and set of
// normalized variation coordinates.
//
// Each region's scalar is computed in 16.16 and multiplied by its raw
// delta, and the products are summed exactly -- 48.16 holds the largest
// possible sum with room to spare. Use `font_types.f48_dot16_to_i32` for
// the classic integer delta, or apply the value unrounded to targets that
// take fractional deltas.
item_variation_store_compute_delta :: proc(
	self: ^Item_Variation_Store,
	index: Delta_Set_Index,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return item_variation_store_compute_delta_with_scalars(self, index, coords, nil)
}

// Computes the delta for `index` at `coords`, reusing `scalars`.
//
// `scalars` holds one entry per variation region, from
// `item_variation_store_compute_scalars`. It may be empty or cover
// only some of them; the rest are computed here.
item_variation_store_compute_delta_with_scalars :: proc(
	self: ^Item_Variation_Store,
	index: Delta_Set_Index,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	if len(coords) == 0 || index == DELTA_SET_INDEX_NO_VARIATION_INDEX {
		return font_types.F48_DOT16_ZERO, true
	}
	all_data := item_variation_store_item_variation_data(self)
	data, data_err, has_data := array_of_nullable_offsets_get(&all_data, int(index.outer))
	if !has_data {
		return font_types.F48_DOT16_ZERO, true
	}
	if data_err != nil {
		return
	}
	region_indices := item_variation_data_region_indexes(&data)
	// Read only when a scalar has to be computed. A run that finds all
	// of them in `scalars` never touches the region list.
	regions: Computed_Array(Variation_Region, u16)
	have_regions := false
	// Compute deltas with 64-bit precision.
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/7ab541a2/src/truetype/ttgxvar.c#L1094>
	accum := font_types.F48_DOT16_ZERO
	// The deltas and the region indices are parallel arrays sized by the
	// same header field, so they are walked together.
	deltas := item_variation_data_delta_set(&data, index.inner)
	for raw_region_index in region_indices {
		region_delta := item_deltas_next(&deltas) or_break
		region_index := int(font_types.big_endian_get(raw_region_index))
		scalar: font_types.Fixed
		if region_index < len(scalars) {
			scalar = scalars[region_index]
		} else {
			if !have_regions {
				list, list_err := item_variation_store_variation_region_list(self)
				if list_err != nil {
					return
				}
				regions = variation_region_list_variation_regions(&list)
				have_regions = true
			}
			region, region_err := computed_array_get(&regions, region_index)
			if region_err != nil {
				return
			}
			// A zero delta cannot contribute at any location. Still
			// resolve its region so malformed indices fail as before.
			if region_delta == 0 {
				continue
			}
			scalar = variation_region_compute_scalar(&region, coords)
		}
		// The sum cannot overflow, even for hostile data: a scalar is a
		// product of ratios that the range guards keep at most one, so
		// each term is under 2^47, and at most 2^16 - 1 regions bounds
		// the total below 2^63.
		accum += font_types.fixed_mul_i32(scalar, region_delta)
	}
	return accum, true
}

// Computes the scalar for each variation region at `coords`, in store
// order, and returns how many were written.
//
// A region that does not apply at `coords` is written as zero, which is
// the value it contributes.
//
// `out` may be shorter than the store has regions, and an unreadable
// store writes nothing.
// `item_variation_store_compute_delta_with_scalars` computes whatever is
// missing.
//
// Pass back only the entries this wrote. Regions are dense, so the
// length of the slice is what identifies them.
item_variation_store_compute_scalars :: proc(
	self: ^Item_Variation_Store,
	coords: []font_types.F2_Dot14,
	out: []font_types.Fixed,
) -> int {
	list, list_err := item_variation_store_variation_region_list(self)
	if list_err != nil {
		return 0
	}
	regions := variation_region_list_variation_regions(&list)
	count := min(len(out), regions.len)
	for &value, i in out[:count] {
		// An unreadable region ends the run. Entries already written
		// stay valid; the caller computes the rest.
		region, err := computed_array_get(&regions, i)
		if err != nil {
			return i
		}
		value = variation_region_compute_scalar(&region, coords)
	}
	return count
}

// Computes a scalar value for this region and the specified
// normalized variation coordinates.
variation_region_compute_scalar :: proc(self: ^Variation_Region, coords: []font_types.F2_Dot14) -> font_types.Fixed {
	ZERO :: font_types.FIXED_ZERO
	scalar := font_types.FIXED_ONE
	it := variation_region_active_region_axes(self)
	for {
		i, peak, axis_coords := variation_region_active_region_axes_iter_next(&it) or_break
		// A coordinate pinned to the peak contributes a factor of one,
		// whatever the rest of the axis says: if the axis is invalid or
		// the peak sits at an edge, the outcome is `continue` on every
		// path below. Checking it first, in raw 2.14, skips the start
		// and end reads and their conversions for the common case of an
		// instance sitting on a region's corner.
		raw_coord := coords[i] if i < len(coords) else font_types.F2_DOT14_ZERO
		if raw_coord == peak {
			continue
		}
		peak_fixed := font_types.f2_dot14_to_fixed(peak)
		start := font_types.f2_dot14_to_fixed(font_types.big_endian_get(axis_coords.start_coord))
		end := font_types.f2_dot14_to_fixed(font_types.big_endian_get(axis_coords.end_coord))
		if start > peak_fixed || peak_fixed > end || start < ZERO && end > ZERO {
			continue
		}
		coord := font_types.f2_dot14_to_fixed(raw_coord)
		if coord < start || coord > end {
			return ZERO
		}
		if coord < peak_fixed {
			scalar = font_types.fixed_mul_div(scalar, coord - start, peak_fixed - start)
		} else {
			scalar = font_types.fixed_mul_div(scalar, end - coord, end - peak_fixed)
		}
	}
	return scalar
}

// Each axis whose peak is not zero, with its index and peak.
@(private = "file")
Variation_Region_Active_Region_Axes_Iter :: struct {
	region_axes: []Region_Axis_Coordinates, // Borrowed: valid until the font data is freed.
	index:       int,
}

@(private = "file")
variation_region_active_region_axes :: proc(self: ^Variation_Region) -> Variation_Region_Active_Region_Axes_Iter {
	return {region_axes = self.region_axes}
}

@(private = "file")
variation_region_active_region_axes_iter_next :: proc(
	it: ^Variation_Region_Active_Region_Axes_Iter,
) -> (
	i: int,
	peak: font_types.F2_Dot14,
	axis_coords: ^Region_Axis_Coordinates,
	ok: bool,
) {
	for it.index < len(it.region_axes) {
		i = it.index
		axis_coords = &it.region_axes[i]
		it.index += 1
		peak = region_axis_coordinates_peak_coord(axis_coords^)
		if peak != font_types.F2_DOT14_ZERO {
			return i, peak, axis_coords, true
		}
	}
	return 0, 0, nil, false
}

// Returns an iterator over the per-region delta values for the specified
// inner index.
item_variation_data_delta_set :: proc(self: ^Item_Variation_Data, inner_index: u16) -> Item_Deltas {
	word_delta_count := item_variation_data_word_delta_count(self)
	region_count := item_variation_data_region_index_count(self)
	bytes_per_row := item_variation_data_delta_row_len(word_delta_count, region_count)
	long_words := word_delta_count & 0x8000 != 0
	masked_word_delta_count := word_delta_count & 0x7FFF

	offset := bytes_per_row * int(inner_index)
	delta_sets := item_variation_data_delta_sets(self)
	return {
		bytes = delta_sets[offset:] if offset <= len(delta_sets) else nil,
		word_delta_count = masked_word_delta_count,
		long_words = long_words,
		len = region_count,
	}
}

item_variation_data_get_delta_row_len :: proc(self: ^Item_Variation_Data) -> int {
	word_delta_count := item_variation_data_word_delta_count(self)
	region_count := item_variation_data_region_index_count(self)
	return item_variation_data_delta_row_len(word_delta_count, region_count)
}

// the length of one delta set
item_variation_data_delta_row_len :: proc "contextless" (word_delta_count: u16, region_index_count: u16) -> int {
	region_count := int(region_index_count)
	long_words := word_delta_count & 0x8000 != 0
	word_size, small_size := 2, 1
	if long_words {
		word_size, small_size = 4, 2
	}
	long_delta_count := int(word_delta_count & 0x7FFF)
	short_delta_count := usize_saturating_sub(region_count, long_delta_count)
	return long_delta_count * word_size + short_delta_count * small_size
}

// called from generated code: compute the length in bytes of the delta_sets data
item_variation_data_delta_sets_len :: proc "contextless" (
	item_count: u16,
	word_delta_count: u16,
	region_index_count: u16,
) -> int {
	return item_variation_data_delta_row_len(word_delta_count, region_index_count) * int(item_count)
}

// The cursor of `item_variation_data_delta_set`. A copy goes on by itself.
Item_Deltas :: struct {
	bytes:            []u8, // Borrowed: valid until the font data is freed.
	word_delta_count: u16,
	long_words:       bool,
	len:              u16,
	pos:              u16,
}

item_deltas_next :: proc(it: ^Item_Deltas) -> (delta: i32, ok: bool) {
	if it.pos >= it.len {
		return
	}
	pos := it.pos
	it.pos += 1
	byte :: proc(it: ^Item_Deltas) -> (b: u8, ok: bool) {
		if len(it.bytes) == 0 {
			return
		}
		b = it.bytes[0]
		it.bytes = it.bytes[1:]
		return b, true
	}
	is_short := pos >= it.word_delta_count
	switch {
	case is_short == it.long_words:
		b0 := byte(it) or_return
		b1 := byte(it) or_return
		return i32(i16(u16(b0) << 8 | u16(b1))), true
	case is_short && !it.long_words:
		b0 := byte(it) or_return
		return i32(i8(b0)), true
	case:
		b0 := byte(it) or_return
		b1 := byte(it) or_return
		b2 := byte(it) or_return
		b3 := byte(it) or_return
		return i32(u32(b0) << 24 | u32(b1) << 16 | u32(b2) << 8 | u32(b3)), true
	}
}

// The delta for a glyph's advance, reusing `scalars`.
//
// Keeps every bit the variation store computed. Rounding it to a whole design
// unit is left to a caller, and implementations differ on how.
//
// `dsim` and `ivs` are nil where the font has none that can be read. Without a
// map, the glyph id selects the delta.
@(private)
advance_delta_with_scalars :: proc(
	dsim: Maybe(Delta_Set_Index_Map),
	ivs: Maybe(Item_Variation_Store),
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	dsim, ivs := dsim, ivs
	if len(coords) == 0 {
		return font_types.F48_DOT16_ZERO, true
	}
	gid := u32(glyph_id)
	ix: Delta_Set_Index
	if map_, has_map := &dsim.?; has_map {
		err: Read_Error
		ix, err = delta_set_index_map_get(map_, gid)
		if err != nil {
			return
		}
	} else if gid > u32(max(u16)) {
		// Implicit mappings use outer index zero; an oversized glyph ID
		// cannot address an inner row and must not wrap to a different glyph.
		return font_types.F48_DOT16_ZERO, true
	} else {
		ix.inner = u16(gid)
	}
	store := (&ivs.?) or_return
	return item_variation_store_compute_delta_with_scalars(store, ix, coords, scalars)
}

// The delta for an item, reusing `scalars`.
//
// As `advance_delta_with_scalars`, but for mappings that require an index
// map instead of falling back to the glyph id.
@(private)
item_delta_with_scalars :: proc(
	dsim: Maybe(Delta_Set_Index_Map),
	ivs: Maybe(Item_Variation_Store),
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	dsim, ivs := dsim, ivs
	if len(coords) == 0 {
		return font_types.F48_DOT16_ZERO, true
	}
	map_ := (&dsim.?) or_return
	ix, err := delta_set_index_map_get(map_, u32(glyph_id))
	if err != nil {
		return
	}
	store := (&ivs.?) or_return
	return item_variation_store_compute_delta_with_scalars(store, ix, coords, scalars)
}
