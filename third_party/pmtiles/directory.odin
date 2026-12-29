package mln_third_party_pmtiles

import "base:intrinsics"

import "core:fmt"
import "core:io"
import "core:slice"
import "core:strings"
import "mln:support"

// A directory of tile entries in a `PMTiles` file.
Directory :: struct {
	entries: [dynamic]Dir_Entry, // Owned.
}

// A parsed directory with several owners. Retain it with `support.arc_clone`,
// release it with `support.arc_release`. Crosses threads: nobody changes the
// directory while it is shared.
Shared_Directory :: struct {
	using arc: support.Arc,
	directory: Directory, // Owned.
}

// Takes ownership of `directory`. Returns memory from `allocator` with one
// strong reference; release it with `support.arc_release`.
@(require_results)
shared_directory_create :: proc(directory: Directory, allocator := context.allocator) -> ^Shared_Directory {
	return support.arc_create(Shared_Directory{directory = directory}, proc(self: ^Shared_Directory) {
			directory_destroy(&self.directory)
		}, allocator)
}

// Frees the directory's entries.
directory_destroy :: proc(directory: ^Directory) {
	delete(directory.entries)
	directory^ = {}
}

// Writes a one-line summary of `directory`.
directory_debug_format :: proc(b: ^strings.Builder, directory: ^Directory) {
	fmt.sbprintf(b, "Directory [entries: %d]", len(directory.entries))
}

// Returns memory from `allocator`; free with `directory_destroy`.
@(private)
directory_with_capacity :: proc(capacity: int, allocator := context.allocator) -> Directory {
	return {entries = make([dynamic]Dir_Entry, 0, capacity, allocator)}
}

// Find the directory entry for a given tile ID, or nil.
@(require_results)
directory_find_tile_id :: proc(directory: ^Directory, tile_id: Tile_Id) -> ^Dir_Entry {
	idx, found := support.binary_search_by(
		directory.entries[:],
		u64(tile_id),
		proc(e: Dir_Entry, key: u64) -> slice.Ordering {return slice.Ordering(
				int(e.tile_id > key) - int(e.tile_id < key),
			)},
	)
	if found {
		return &directory.entries[idx]
	}
	// Adapted from JavaScript code at
	// https://github.com/protomaps/PMTiles/blob/9c7f298fb42290354b8ed0a9b2f50e5c0d270c40/js/index.ts#L210
	if idx > 0 {
		previous_tile := &directory.entries[idx - 1]
		if dir_entry_is_leaf(previous_tile) || (u64(tile_id) - previous_tile.tile_id) < u64(previous_tile.run_length) {
			return previous_tile
		}
	}
	return nil
}

// Get an estimated byte size of the directory object. Use this for cache eviction.
@(require_results)
directory_get_approx_byte_size :: proc(directory: ^Directory) -> int {
	return cap(directory.entries) * size_of(Dir_Entry)
}

// Read a varint, rejecting truncated, overlong, or out-of-range values.
@(private = "file")
read_varint :: proc($T: typeid, buf: ^[]u8) -> (value: T, err: Pmt_Error) {
	v: u64
	if len(buf) > 0 && buf[0] < 0x80 {
		// Most directory varints fit in a single byte
		v = u64(buf[0])
		buf^ = buf[1:]
	} else {
		decoded, length, ok := u64_decode_var(buf^)
		if !ok {
			return 0, Pmt_Error_Invalid_Entry{}
		}
		buf^ = buf[length:]
		v = decoded
	}
	if v > u64(max(T)) {
		return 0, Pmt_Error_Invalid_Entry{}
	}
	return T(v), nil
}

// The varint at the start of `src` and the number of bytes it took, or false if
// it doesn't end or takes more than 64 bits.
@(private = "file")
u64_decode_var :: proc(src: []u8) -> (value: u64, length: int, ok: bool) {
	for b, i in src {
		// The tenth byte holds the 64th bit alone.
		if i == 9 && b >= 2 {
			break
		}
		value |= u64(b & 0x7f) << (7 * uint(i))
		if b < 0x80 {
			return value, i + 1, true
		}
	}
	return 0, 0, false
}

// Parses a decompressed directory. Returns memory from `allocator`; free with
// `directory_destroy`.
directory_try_from_bytes :: proc(
	buffer: []u8,
	allocator := context.allocator,
) -> (
	directory: Directory,
	err: Pmt_Error,
) {
	buf := buffer
	n_entries := read_varint(int, &buf) or_return
	// Each entry needs at least one byte for each of its four fields
	if n_entries > len(buf) / 4 {
		return {}, Pmt_Error_Invalid_Entry{}
	}

	entries := make([dynamic]Dir_Entry, n_entries, allocator)
	defer if err != nil {
		delete(entries)
	}

	// Read tile IDs
	next_tile_id: u64 = 0
	for &entry in entries {
		delta := read_varint(u64, &buf) or_return
		sum, overflow := intrinsics.overflow_add(next_tile_id, delta)
		if overflow {
			return {}, Pmt_Error_Invalid_Entry{}
		}
		next_tile_id = sum
		entry.tile_id = next_tile_id
	}

	// Read Run Lengths
	for &entry in entries {
		entry.run_length = read_varint(u32, &buf) or_return
		if !dir_entry_is_leaf(&entry) {
			// Every tile id covered by the run must be a valid `TileId`
			last_tile_id, overflow := intrinsics.overflow_add(entry.tile_id, u64(entry.run_length - 1))
			if overflow || last_tile_id > MAX_TILE_ID {
				return {}, Pmt_Error_Invalid_Entry{}
			}
		}
	}

	// Read Lengths, which must not be 0
	for &entry in entries {
		entry.length = read_varint(u32, &buf) or_return
		if entry.length == 0 {
			return {}, Pmt_Error_Invalid_Entry{}
		}
	}

	// Read Offsets
	for &entry, i in entries {
		offset := read_varint(u64, &buf) or_return
		if offset != 0 {
			entry.offset = offset - 1
			continue
		}
		if i == 0 {
			return {}, Pmt_Error_Invalid_Entry{}
		}
		previous := entries[i - 1]
		sum, overflow := intrinsics.overflow_add(previous.offset, u64(previous.length))
		if overflow {
			return {}, Pmt_Error_Invalid_Entry{}
		}
		entry.offset = sum
	}

	return {entries = entries}, nil
}

// Writes the directory's varint encoding to `writer`.
// impl(WriteTo)
@(private)
directory_write_to :: proc(directory: ^Directory, writer: io.Writer) -> (err: io.Error) {
	// Write number of entries
	write_varint(writer, u64(len(directory.entries))) or_return

	// Write tile IDs
	last_tile_id: u64 = 0
	for entry in directory.entries {
		write_varint(writer, entry.tile_id - last_tile_id) or_return
		last_tile_id = entry.tile_id
	}

	// Write Run Lengths
	for entry in directory.entries {
		write_varint(writer, u64(entry.run_length)) or_return
	}

	// Write Lengths
	for entry in directory.entries {
		write_varint(writer, u64(entry.length)) or_return
	}

	// Write Offsets
	last_offset: u64 = 0
	last_length: u32 = 0
	for entry, i in directory.entries {
		// 0 is for an entry that begins where the one before it ends.
		follows := i > 0 && entry.offset == last_offset + u64(last_length)
		write_varint(writer, 0 if follows else entry.offset + 1) or_return
		last_offset = entry.offset
		last_length = entry.length
	}

	return nil
}

@(private = "file")
write_varint :: proc(writer: io.Writer, value: u64) -> io.Error {
	buf: [10]u8
	n := value
	i := 0
	for n >= 0x80 {
		buf[i] = 0b1000_0000 | u8(n & 0xff)
		i += 1
		n >>= 7
	}
	buf[i] = u8(n)
	return write_all(writer, buf[:i + 1])
}

// An entry in the `PMTiles` directory, representing a tile or a range of tiles.
Dir_Entry :: struct {
	tile_id:    u64,
	offset:     u64,
	length:     u32,
	run_length: u32,
}

// Check if the entry points to a leaf directory rather than to tile data
@(require_results)
dir_entry_is_leaf :: proc(entry: ^Dir_Entry) -> bool {
	return entry.run_length == 0
}
