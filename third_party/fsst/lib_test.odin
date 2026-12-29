#+test
#+private file
package mln_third_party_fsst

// The golden test compares training and compression with the oracle's in
// testdata/cases.tsv (testdata/README.md).

import "core:encoding/hex"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

symbols_bad := [?]u64 {
	24931,
	25698,
	25442,
	25699,
	25186,
	25444,
	24932,
	25188,
	25185,
	25441,
	25697,
	25700,
	24929,
	24930,
	25443,
	25187,
	6513249,
	6512995,
	6578786,
	6513761,
	6513507,
	6382434,
	6579042,
	6512994,
	6447460,
	6447969,
	6382178,
	6579041,
	6512993,
	6448226,
	6513250,
	6579297,
	6513506,
	6447459,
	6513764,
	6447458,
	6578529,
	6382180,
	6513762,
	6447714,
	6579299,
	6513508,
	6382436,
	6513763,
	6578532,
	6381924,
	6448228,
	6579300,
	6381921,
	6382690,
	6382179,
	6447713,
	6447972,
	6513505,
	6447457,
	6382692,
	6513252,
	6578785,
	6578787,
	6578531,
	6448225,
	6382177,
	6382433,
	6578530,
	6448227,
	6381922,
	6578788,
	6579044,
	6382691,
	6512996,
	6579043,
	6579298,
	6447970,
	6447716,
	6447971,
	6381923,
	6447715,
	97,
	98,
	100,
	99,
	97,
	98,
	99,
	100,
}

// The built table differs from the inserted symbols.
@(test)
port__lib__test__test_symbols_bad :: proc(t: ^testing.T) {
	testkit.begin(t)
	symbols := symbols_bad[:]
	lens := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 16 {
		append(&lens, 2)
	}
	for _ in 0 ..< 61 {
		append(&lens, 3)
	}
	for _ in 0 ..< 8 {
		append(&lens, 1)
	}

	builder := compressor_builder_make()
	for raw, i in symbols {
		if i >= len(lens) {
			break
		}
		symbol := symbol_from_slice(transmute([8]u8)u64le(raw))
		compressor_builder_insert(&builder, symbol, int(lens[i]))
	}
	compressor := compressor_builder_build(builder)
	defer compressor_destroy(&compressor)
	built_symbols := slice.reinterpret([]u64, compressor_symbol_table(&compressor)[0:int(compressor.n_symbols)])
	testing.expect(t, !slice.equal(built_symbols, symbols))
}

// The `Compressor` doc example.
@(test)
port__lib__compressor_doc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	compressor: Compressor
	{
		builder := compressor_builder_make()
		compressor_builder_insert(&builder, symbol_from_slice({'h', 'e', 'l', 'l', 'o', 0, 0, 0}), 5)
		compressor = compressor_builder_build(builder)
	}
	defer compressor_destroy(&compressor)

	compressed := compressor_compress(&compressor, transmute([]u8)string("hello"))
	defer delete(compressed)
	testing.expect(t, slice.equal(compressed[:], []u8{0}))
}

@(test)
port__lib__compressor__compress_into_doc_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := compressor_builder_make()
	testing.expect(
		t,
		compressor_builder_insert(&builder, symbol_from_slice({'a', 'a', 'a', 'a', 'a', 'a', 'a', 'a'}), 8),
	)

	compressor := compressor_builder_build(builder)
	defer compressor_destroy(&compressor)

	compressed_values := make([]u8, 1_024)
	defer delete(compressed_values)

	valid_length, ok := compressor_compress_into(&compressor, transmute([]u8)string("aaaaaaaa"), compressed_values)
	testing.expect(t, ok)

	testing.expect(t, slice.equal(compressed_values[:valid_length], []u8{0}))
}

// One case of testdata/cases.tsv.
Golden_Case :: struct {
	name:        string,
	values:      [dynamic][]u8,
	order:       [dynamic]int,
	symbols:     [dynamic]u64,
	symbol_lens: [dynamic]int,
	lengths:     []u8,
	compress:    [dynamic]Golden_Compress,
}

// A `compress` or `compress_into` row: the input, and the expected output as
// bytes or as its length and FNV-1a 64 hash.
Golden_Compress :: struct {
	exact:      bool, // a `compress_into` row with a buffer of `buffer_len` bytes
	source:     string,
	input:      []u8,
	buffer_len: int,
	output:     []u8,
	hashed:     bool,
	out_len:    int,
	out_hash:   u64,
}

fnv1a64 :: proc(bytes_: []u8) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

decode_hex :: proc(field: string) -> (bytes_: []u8, ok: bool) {
	if field == "" {
		return {}, true
	}
	decoded, decode_err := hex.decode(transmute([]u8)field, context.temp_allocator)
	return decoded, decode_err == nil
}

// The input a compress row names: `unique` (the values concatenated),
// `plain` (the values in `order`, concatenated), `value:<i>` or `hex:<bytes>`.
golden_input :: proc(c_: ^Golden_Case, source: string) -> (input: []u8, ok: bool) {
	switch {
	case source == "unique":
		all := make([dynamic]u8, context.temp_allocator)
		for v in c_.values {
			append(&all, ..v)
		}
		return all[:], true
	case source == "plain":
		all := make([dynamic]u8, context.temp_allocator)
		for i in c_.order {
			append(&all, ..c_.values[i])
		}
		return all[:], true
	case strings.has_prefix(source, "value:"):
		i := strconv.parse_int(source[len("value:"):], 10) or_return
		if i < 0 || i >= len(c_.values) {
			return nil, false
		}
		return c_.values[i], true
	case strings.has_prefix(source, "hex:"):
		return decode_hex(source[len("hex:"):])
	}
	return nil, false
}

parse_output :: proc(row: ^Golden_Compress, field: string) -> bool {
	if strings.has_prefix(field, "fnv1a64:") {
		parts := strings.split(field[len("fnv1a64:"):], ":", context.temp_allocator)
		if len(parts) != 2 {
			return false
		}
		row.hashed = true
		row.out_len = strconv.parse_int(parts[0], 10) or_return
		row.out_hash = strconv.parse_u64_of_base(parts[1], 16) or_return
		return true
	}
	row.output = decode_hex(field) or_return
	return true
}

// Parses testdata/cases.tsv into temp memory.
parse_cases :: proc(t: ^testing.T, text: string) -> (cases: []Golden_Case, ok: bool) {
	list := make([dynamic]Golden_Case, context.temp_allocator)
	current: ^Golden_Case
	for line, line_no in strings.split_lines(text, context.temp_allocator) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		bad := false
		switch fields[0] {
		case "case":
			append(
				&list,
				Golden_Case {
					name = fields[1],
					values = make([dynamic][]u8, context.temp_allocator),
					order = make([dynamic]int, context.temp_allocator),
					symbols = make([dynamic]u64, context.temp_allocator),
					symbol_lens = make([dynamic]int, context.temp_allocator),
					compress = make([dynamic]Golden_Compress, context.temp_allocator),
				},
			)
			current = &list[len(list) - 1]
		case "value":
			value, value_ok := decode_hex(fields[1])
			bad = !value_ok
			append(&current.values, value)
		case "order":
			for word in strings.split(fields[1], ",", context.temp_allocator) {
				i, i_ok := strconv.parse_int(word, 10)
				bad ||= !i_ok
				append(&current.order, i)
			}
		case "symbols":
			if fields[1] != "" {
				for word in strings.split(fields[1], ",", context.temp_allocator) {
					s, s_ok := strconv.parse_u64_of_base(word, 16)
					bad ||= !s_ok
					append(&current.symbols, s)
				}
			}
		case "symbol_lens":
			if fields[1] != "" {
				for word in strings.split(fields[1], ",", context.temp_allocator) {
					n, n_ok := strconv.parse_int(word, 10)
					bad ||= !n_ok
					append(&current.symbol_lens, n)
				}
			}
		case "lengths":
			lengths, lengths_ok := decode_hex(fields[1])
			bad = !lengths_ok
			current.lengths = lengths
		case "compress":
			row := Golden_Compress {
				source = fields[1],
			}
			input, input_ok := golden_input(current, row.source)
			row.input = input
			bad = !input_ok || !parse_output(&row, fields[2])
			append(&current.compress, row)
		case "compress_into":
			row := Golden_Compress {
				exact  = true,
				source = fields[1],
			}
			input, input_ok := golden_input(current, row.source)
			row.input = input
			buffer_len, len_ok := strconv.parse_int(fields[2], 10)
			row.buffer_len = buffer_len
			bad = !input_ok || !len_ok || !parse_output(&row, fields[3])
			append(&current.compress, row)
		case "end":
			current = nil
		case:
			bad = true
		}
		if bad {
			testing.expectf(t, false, "testdata/cases.tsv:%d: bad row %q", line_no + 1, line)
			return list[:], false
		}
	}
	return list[:], true
}

expect_output :: proc(t: ^testing.T, c_: ^Golden_Case, row: ^Golden_Compress, got: []u8) {
	if row.hashed {
		testing.expectf(
			t,
			len(got) == row.out_len && fnv1a64(got) == row.out_hash,
			"%s: %s %s: %d bytes hashing to %016x, want %d bytes hashing to %016x",
			c_.name,
			"compress_into" if row.exact else "compress",
			row.source,
			len(got),
			fnv1a64(got),
			row.out_len,
			row.out_hash,
		)
	} else {
		testing.expectf(
			t,
			slice.equal(got, row.output),
			"%s: %s %s: got %x, want %x",
			c_.name,
			"compress_into" if row.exact else "compress",
			row.source,
			got,
			row.output,
		)
	}
}

// Trains a compressor on every case's values as fsst-rs does and checks its
// symbol table, symbol lengths and every recorded compression, byte for byte.
@(test)
port__lib__training_and_compression_match_fsst :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/cases.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	cases, ok := parse_cases(t, string(data))
	if !ok {
		return
	}
	testing.expectf(t, len(cases) > 300, "only %d cases", len(cases))

	for &c in cases {
		compressor := compressor_train(c.values[:])
		defer compressor_destroy(&compressor)

		table := compressor_symbol_table(&compressor)
		testing.expectf(
			t,
			slice.equal(slice.reinterpret([]u64, table), c.symbols[:]),
			"%s: symbols %x, want %x",
			c.name,
			slice.reinterpret([]u64, table),
			c.symbols[:],
		)
		lens := make([dynamic]int, context.temp_allocator)
		for s in table {
			append(&lens, symbol_len(s))
		}
		testing.expectf(
			t,
			slice.equal(lens[:], c.symbol_lens[:]),
			"%s: symbol lengths %v, want %v",
			c.name,
			lens,
			c.symbol_lens,
		)
		testing.expectf(
			t,
			slice.equal(compressor_symbol_lengths(&compressor), c.lengths),
			"%s: lengths %x, want %x",
			c.name,
			compressor_symbol_lengths(&compressor),
			c.lengths,
		)

		for &row in c.compress {
			if row.exact {
				buffer := make([]u8, row.buffer_len, context.temp_allocator)
				n, into_ok := compressor_compress_into(&compressor, row.input, buffer)
				testing.expectf(t, into_ok, "%s: compress_into %s failed", c.name, row.source)
				expect_output(t, &c, &row, buffer[:n])
			} else {
				out := compressor_compress(&compressor, row.input)
				expect_output(t, &c, &row, out[:])
				delete(out)
			}
		}
		if testing.failed(t) {
			return
		}
	}
}
