#+test
#+private file
package mln_third_party_wuff

import "base:runtime"
import "core:compress/deflate"
import "core:crypto/sha2"
import "core:encoding/hex"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import brotli_decompressor "mln:third_party/brotli_decompressor"

// One line of woff.tsv.
Golden_Case :: struct {
	name:      string,
	source:    string,
	transform: string,
	decoder:   string,
	result:    string,
	out_len:   string,
	sha256:    string,
}

// The WOFF2 entry point a run decodes the corpus's `woff2` cases with.
Woff2_Entry :: enum {
	// `decompress_woff2_with_custom_brotli` with the built-in Brotli
	// decompressor: what `decompress_woff2` does.
	Custom_Brotli,
	// `decompress_woff2`.
	Built_In,
	// `decompress_woff2_with_custom_brotli` with the Brotli decoder that
	// systems without one use.
	Portable_Brotli,
}

// The zlib decompressor the corpus's WOFF1 cases are decoded with (the
// oracle's `inflate`): the whole zlib stream inflated, failing when it is
// invalid or fails its Adler-32 check. The oracle also fails a stream that
// does not end within `size` bytes; wuff rejects any output whose length is
// not `size`, so the two decide every case alike.
inflate_zlib :: proc(compressed_data: []u8, size: int, allocator: runtime.Allocator) -> (data: [dynamic]u8, ok: bool) {
	output := make([dynamic]u8, 0, size, allocator)
	if deflate.decompress_zlib(&output, compressed_data, allocator = allocator) != nil {
		delete(output)
		return nil, false
	}
	return output, true
}

// `decompress_brotli` with `brotli_decompress_stream_portable`.
decompress_brotli_portable :: proc(
	compressed_data: []u8,
	expected_size: int,
	allocator: runtime.Allocator,
) -> (
	output: [dynamic]u8,
	ok: bool,
) {
	output = make([dynamic]u8, expected_size, allocator)
	result, total_out := brotli_decompressor.brotli_decompress_stream_portable(compressed_data, output[:], allocator)
	if result != .Result_Success || total_out != expected_size {
		delete(output)
		return nil, false
	}
	return output, true
}

// The lines of the golden file `rel`, comments and blank lines left out, split
// at tabs. Returns temp memory.
read_tsv :: proc(t: ^testing.T, rel: string) -> (rows: [][]string, ok: bool) {
	path := testkit.package_file(rel)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read the golden file %s: %v", path, os.error_string(err))
		return nil, false
	}
	list := make([dynamic][]string, context.temp_allocator)
	for line in strings.split_lines(string(data), context.temp_allocator) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		append(&list, strings.split(line, "\t", context.temp_allocator))
	}
	return list[:], true
}

// The input a case's source names, before its transform: a repository file
// or a built input of inputs.tsv. Read once per source into `sources`; the
// bytes are freed with `delete` by `run_golden`.
source_bytes :: proc(
	t: ^testing.T,
	source: string,
	inputs: map[string]string,
	sources: ^map[string][]u8,
) -> (
	data: []u8,
	ok: bool,
) {
	if cached, found := sources[source]; found {
		return cached, true
	}
	if strings.has_prefix(source, "crate:") {
		parts := strings.split_n(source, ":", 3, context.temp_allocator)
		if !testing.expectf(t, len(parts) == 3, "bad source %q", source) {
			return nil, false
		}
		data = testkit.read_crate_file(t, parts[1], parts[2]) or_return
	} else if strings.has_prefix(source, "input:") {
		encoded, found := inputs[source[len("input:"):]]
		if !testing.expectf(t, found, "no built input %q in inputs.tsv", source) {
			return nil, false
		}
		decoded, decode_err := hex.decode(transmute([]u8)encoded)
		if !testing.expectf(t, decode_err == nil, "bad hex for %q", source) {
			return nil, false
		}
		data = decoded
	} else {
		testing.expectf(t, false, "bad source %q", source)
		return nil, false
	}
	sources[source] = data
	return data, true
}

// The oracle's `apply`: `base` changed as `transform` says. Returns memory
// from `context.allocator`; free it with `delete`.
apply :: proc(t: ^testing.T, base: []u8, transform: string) -> (data: []u8, ok: bool) {
	parts := strings.split(transform, ":", context.temp_allocator)
	switch parts[0] {
	case "none":
		return clone_bytes(base, 0), true
	case "truncate":
		n, n_ok := strconv.parse_int(parts[1])
		if !testing.expectf(t, n_ok && n <= len(base), "bad transform %q", transform) {
			return nil, false
		}
		return clone_bytes(base[:n], 0), true
	case "xor":
		index, index_ok := strconv.parse_int(parts[1])
		value, value_ok := strconv.parse_uint(parts[2])
		if !testing.expectf(
			t,
			index_ok && value_ok && index < len(base) && value <= 255,
			"bad transform %q",
			transform,
		) {
			return nil, false
		}
		data = clone_bytes(base, 0)
		data[index] ~= u8(value)
		return data, true
	case "pad":
		n, n_ok := strconv.parse_int(parts[1])
		if !testing.expectf(t, n_ok && n >= 0, "bad transform %q", transform) {
			return nil, false
		}
		return clone_bytes(base, n), true
	}
	testing.expectf(t, false, "bad transform %q", transform)
	return nil, false
}

// `base` followed by `pad` zero bytes, in memory from `context.allocator`.
clone_bytes :: proc(base: []u8, pad: int) -> []u8 {
	data := make([]u8, len(base) + pad)
	copy(data, base)
	return data
}

// Lowercase hex of the SHA-256 of `data`, in temp memory.
sha256_hex :: proc(data: []u8) -> string {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	return string(hex.encode(digest[:], context.temp_allocator))
}

// Decodes every case of woff.tsv whose decoder is `decoder` and compares
// each with the oracle's result.
run_golden :: proc(t: ^testing.T, decoder: string, woff2_entry: Woff2_Entry) {
	input_rows, inputs_ok := read_tsv(t, "testdata/inputs.tsv")
	if !inputs_ok {
		return
	}
	inputs := make(map[string]string, context.temp_allocator)
	for row in input_rows {
		if !testing.expectf(t, len(row) == 2, "bad inputs.tsv line for %q", row[0]) {
			return
		}
		inputs[row[0]] = row[1]
	}
	case_rows, cases_ok := read_tsv(t, "testdata/woff.tsv")
	if !cases_ok {
		return
	}

	sources := make(map[string][]u8)
	defer {
		for _, data in sources {
			delete(data)
		}
		delete(sources)
	}

	count := 0
	for row in case_rows {
		if !testing.expectf(t, len(row) == 7, "bad woff.tsv line for %q", row[0]) {
			return
		}
		c := Golden_Case{row[0], row[1], row[2], row[3], row[4], row[5], row[6]}
		if c.decoder != decoder {
			continue
		}
		count += 1

		base, base_ok := source_bytes(t, c.source, inputs, &sources)
		if !base_ok {
			return
		}
		input, input_ok := apply(t, base, c.transform)
		if !input_ok {
			return
		}
		defer delete(input)

		out: [dynamic]u8
		err: Wuff_Err
		switch decoder {
		case "woff1":
			out, err = decompress_woff1_with_custom_z(input, inflate_zlib)
		case "woff2":
			switch woff2_entry {
			case .Custom_Brotli:
				out, err = decompress_woff2_with_custom_brotli(input, decompress_brotli)
			case .Built_In:
				out, err = decompress_woff2(input)
			case .Portable_Brotli:
				out, err = decompress_woff2_with_custom_brotli(input, decompress_brotli_portable)
			}
		}
		defer delete(out)

		if c.result == "ok" {
			if !testing.expectf(t, err == nil, "%s: got %v, want ok", c.name, err) {
				continue
			}
			out_len, out_len_ok := strconv.parse_int(c.out_len)
			testing.expectf(t, out_len_ok, "%s: bad output length %q", c.name, c.out_len)
			testing.expectf(t, len(out) == out_len, "%s: output length %d, want %d", c.name, len(out), out_len)
			testing.expectf(t, sha256_hex(out[:]) == c.sha256, "%s: output SHA-256 differs", c.name)
		} else {
			testing.expectf(t, c.result == "GenericError", "%s: unknown result %q", c.name, c.result)
			testing.expectf(t, err == .Generic_Error, "%s: got ok, want %s", c.name, c.result)
			testing.expectf(t, out == nil, "%s: an error returned output", c.name)
		}
	}
	testing.expectf(t, count > 0, "woff.tsv has no %s case", decoder)
}

@(test)
port__decompress_woff1__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_golden(t, "woff1", .Custom_Brotli)
}

@(test)
port__decompress_woff2__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_golden(t, "woff2", .Custom_Brotli)
}

@(test)
port__brotli__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_golden(t, "woff2", .Built_In)
}

@(test)
port__brotli__portable_golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_golden(t, "woff2", .Portable_Brotli)
}
