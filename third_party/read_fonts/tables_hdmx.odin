package mln_third_party_read_fonts

// The [Horizontal Device Metrics](https://learn.microsoft.com/en-us/typography/opentype/spec/hdmx) table.
//
// The table itself is in generated_hdmx.odin.

import "core:slice"

// Returns for the device record that exactly matches the given
// size (as ppem).
hdmx_record_for_size :: proc(self: ^Hdmx, size: u8) -> (record: Device_Record, ok: bool) {
	records := hdmx_records(self)
	// Need a custom binary search because we're working with
	// Computed_Array
	lo := 0
	hi := records.len
	for lo < hi {
		mid := (lo + hi) / 2
		found, err := computed_array_get(&records, mid)
		if err != nil {
			return {}, false
		}
		switch slice.cmp(found.pixel_size, size) {
		case .Less:
			lo = mid + 1
		case .Greater:
			hi = mid
		case .Equal:
			return found, true
		}
	}
	return {}, false
}

// A device record of the hdmx table: the advance widths of every glyph at
// one pixel size.
Device_Record :: struct {
	// Pixel size for following widths (as ppem).
	pixel_size: u8,
	// Maximum width.
	max_width:  u8,
	// Array of glyphs (numGlyphs is from the 'maxp' table).
	widths:     []u8, // Borrowed: valid until the font data is freed.
}

device_record_equal :: proc(a, b: Device_Record) -> bool {
	return a.pixel_size == b.pixel_size && a.max_width == b.max_width && slice.equal(a.widths, b.widths)
}

// Compares the fields in the order of their declaration, and the widths
// lexicographically.
device_record_cmp :: proc(a, b: Device_Record) -> slice.Ordering {
	if o := slice.cmp(a.pixel_size, b.pixel_size); o != .Equal {
		return o
	}
	if o := slice.cmp(a.max_width, b.max_width); o != .Equal {
		return o
	}
	for i in 0 ..< min(len(a.widths), len(b.widths)) {
		if o := slice.cmp(a.widths[i], b.widths[i]); o != .Equal {
			return o
		}
	}
	return slice.cmp(len(a.widths), len(b.widths))
}

// impl(FontReadAt)
device_record_read_at :: proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: Device_Record_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Device_Record {
	return impl_font_read_at(Device_Record, data, offset, args)
}

// What it takes to read a `Device_Record`.
Device_Record_Args :: struct {
	num_glyphs:         u32,
	size_device_record: u32,
}

// impl(ComputeSize)
device_record_compute_size :: proc(
	$T: typeid,
	args: Device_Record_Args,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Device_Record {
	// Record size is explicitly defined in the parent hdmx table
	return int(args.size_device_record), nil
}

// impl(FontRead)
device_record_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Device_Record_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Device_Record {
	cursor := font_data_cursor(data)
	pixel_size := cursor_read(&cursor, u8) or_return
	max_width := cursor_read(&cursor, u8) or_return
	widths := cursor_read_array(&cursor, u8, int(args.num_glyphs)) or_return
	return Device_Record{pixel_size = pixel_size, max_width = max_width, widths = widths}, nil
}
