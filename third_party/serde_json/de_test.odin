#+test
#+private file
package mln_third_party_serde_json

// Tests of the reader against the goldens of testdata/README.md, which
// serde_json and serde_json_borrow wrote.

import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// The goldens' file `name`, or nil after failing the test.
read_golden :: proc(t: ^testing.T, name: string) -> []u8 {
	path := testkit.package_file(strings.concatenate({"testdata/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	return data
}

unhex :: proc(s: string) -> []u8 {
	bytes, _ := hex.decode(transmute([]u8)s, context.temp_allocator)
	return bytes
}

fnv :: proc(bytes_: []u8) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

error_text :: proc(err: Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, err)
	return strings.to_string(b)
}

category_names := [Category]string {
	.Io     = "io",
	.Syntax = "syntax",
	.Data   = "data",
	.Eof    = "eof",
}

// At most this many mismatches are logged per test.
MAX_REPORTED :: 20

// Every generated edge case reads as serde_json reads it into a `Value`
// (compact and pretty output, or the error's category and text) and as
// serde_json_borrow reads it into its tree (compact output or the error).
@(test)
port__de__cases_read_as_serde_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t, "cases.tsv")
	defer delete(data)
	text := string(data)
	cases, failed := 0, 0
	for line in strings.split_lines_iterator(&text) {
		if line == "" {
			continue
		}
		f := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(f) == 7, "malformed golden line: %s", line) {
			continue
		}
		name, input := f[0], unhex(f[1])
		cases += 1

		value, err := from_slice(input)
		got: string
		want: string
		if err == nil {
			got = fmt.tprintf(
				"ok %s %s",
				to_string(value, context.temp_allocator),
				to_string_pretty(value, context.temp_allocator),
			)
		} else {
			got = fmt.tprintf("err %s %s", category_names[error_classify(err)], error_text(err))
		}
		value_destroy(&value)
		if f[2] == "ok" {
			want = fmt.tprintf("ok %s %s", unhex(f[3]), unhex(f[4]))
		} else {
			want = fmt.tprintf("err %s %s", f[3], unhex(f[4]))
		}
		if got != want {
			failed += 1
			if failed <= MAX_REPORTED {
				testing.expectf(t, false, "%s (%q): Value\n got: %q\nwant: %q", name, string(input), got, want)
			}
		}

		doc: Document
		doc_err := document_parse(&doc, string(input))
		if doc_err == nil {
			got = fmt.tprintf("ok %s", to_string(doc.root, context.temp_allocator))
		} else {
			got = fmt.tprintf("err %s", error_text(doc_err))
		}
		document_destroy(&doc)
		want = fmt.tprintf("%s %s", f[5], unhex(f[6]))
		if got != want {
			failed += 1
			if failed <= MAX_REPORTED {
				testing.expectf(t, false, "%s (%q): Document\n got: %q\nwant: %q", name, string(input), got, want)
			}
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, failed == 0, "%d of %d cases differ", failed, cases)
	testing.expect(t, cases > 300)
}

// Every JSON file of mln-rs reads and writes as serde_json's does:
// the same verdict, and byte-identical compact and pretty output (and
// serde_json_borrow's compact output, duplicates kept).
@(test)
port__de__repository_corpus_reads_as_serde_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t, "corpus.tsv")
	defer delete(data)
	text := string(data)
	files, failed := 0, 0
	for line in strings.split_lines_iterator(&text) {
		if line == "" {
			continue
		}
		f := strings.split(line, "\t", context.temp_allocator)
		path := f[0]
		bytes, ok := testkit.read_crate_file(t, "", path)
		if !ok {
			continue
		}
		defer delete(bytes)
		files += 1
		got, want: string
		value, err := from_slice(bytes)
		if err == nil {
			compact := to_string(value, context.temp_allocator)
			pretty := to_string_pretty(value, context.temp_allocator)
			doc: Document
			doc_err := document_parse(&doc, string(bytes))
			borrowed := to_string(doc.root, context.temp_allocator)
			document_destroy(&doc)
			testing.expect(t, doc_err == nil, path)
			got = fmt.tprintf(
				"ok %d:%016x %d:%016x %d:%016x",
				len(compact),
				fnv(transmute([]u8)compact),
				len(pretty),
				fnv(transmute([]u8)pretty),
				len(borrowed),
				fnv(transmute([]u8)borrowed),
			)
		} else {
			got = fmt.tprintf("err %s %s", category_names[error_classify(err)], error_text(err))
		}
		value_destroy(&value)
		want = strings.join(f[1:], " ", context.temp_allocator)
		if got != want {
			failed += 1
			if failed <= MAX_REPORTED {
				testing.expectf(t, false, "%s\n got: %s\nwant: %s", path, got, want)
			}
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, failed == 0, "%d of %d files differ", failed, files)
	testing.expect(t, files > 1000)
}

// The golden generator's xorshift64 (testdata/README.md).
Rng :: struct {
	s: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return r.s
}

// The oracle's `random_number`: a pseudo-random JSON number text, sometimes
// malformed.
random_number :: proc(r: ^Rng) -> string {
	b := strings.builder_make(context.temp_allocator)
	if rng_next(r) % 2 == 0 {
		strings.write_byte(&b, '-')
	}
	int_len := rng_next(r) % 24
	if int_len == 0 {
		strings.write_byte(&b, '0')
	} else {
		strings.write_u64(&b, rng_next(r) % 9 + 1)
		for _ in 1 ..< int_len {
			strings.write_u64(&b, rng_next(r) % 10)
		}
	}
	if rng_next(r) % 3 != 0 {
		strings.write_byte(&b, '.')
		frac_len: u64 = 0
		if rng_next(r) % 16 != 0 {
			frac_len = 1 + rng_next(r) % 30
		}
		for _ in 0 ..< frac_len {
			strings.write_u64(&b, rng_next(r) % 10)
		}
	}
	if rng_next(r) % 2 == 0 {
		if rng_next(r) % 2 == 0 {
			strings.write_byte(&b, 'e')
		} else {
			strings.write_byte(&b, 'E')
		}
		switch rng_next(r) % 3 {
		case 0:
			strings.write_byte(&b, '-')
		case 1:
			strings.write_byte(&b, '+')
		}
		if rng_next(r) % 10 == 0 {
			strings.write_u64(&b, rng_next(r) % 20_000_000_000)
		} else {
			strings.write_u64(&b, rng_next(r) % 400)
		}
	}
	if rng_next(r) % 20 == 0 {
		junk := "-+.eE0x a"
		at := int(rng_next(r) % u64(strings.builder_len(b)))
		c := junk[rng_next(r) % u64(len(junk))]
		b.buf[at] = c
	}
	return strings.to_string(b)
}

CHUNK :: 10_000

// 200,000 pseudo-random number texts, many of them long, huge, tiny or
// malformed, read as serde_json reads them: each chunk's outcomes hash as
// the oracle's do.
@(test)
port__de__random_numbers_read_as_serde_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t, "random.tsv")
	defer delete(data)
	text := string(data)
	r := Rng{0xd1b5_4a32_d192_ed03}
	chunks := 0
	for line in strings.split_lines_iterator(&text) {
		f := strings.split(line, "\t", context.temp_allocator)
		if len(f) != 3 || f[0] != "number_parse" {
			continue
		}
		chunk, want := f[1], f[2]
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		for _ in 0 ..< CHUNK {
			number := random_number(&r)
			value, err := from_str(number)
			if err == nil {
				fmt.sbprintf(&b, "%s %s\n", number, to_string(value, context.temp_allocator))
			} else {
				fmt.sbprintf(&b, "%s E %s\n", number, error_text(err))
			}
			value_destroy(&value)
		}
		got := fmt.tprintf("%016x", fnv(b.buf[:]))
		testing.expectf(t, got == want, "number_parse chunk %s: %s, want %s", chunk, got, want)
		chunks += 1
	}
	testing.expect_value(t, chunks, 20)
}

// The positions mln-rs's tests assert: a style nested 128 deep
// (style/parse_test.rs) and a corrupt TileJSON (sources/tileset_test.rs).
@(test)
port__de__errors_mln_rs_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	nest := proc(depth: int) -> string {
		return strings.concatenate(
			{strings.repeat("[", depth, context.temp_allocator), strings.repeat("]", depth, context.temp_allocator)},
			context.temp_allocator,
		)
	}
	doc: Document
	testing.expect(t, document_parse(&doc, nest(127)) == nil)
	document_destroy(&doc)
	testing.expect_value(
		t,
		error_text(document_parse(&doc, nest(128))),
		"recursion limit exceeded at line 1 column 128",
	)
	deep := error_text(document_parse(&doc, nest(1_000_000)))
	testing.expect(t, strings.has_prefix(deep, "recursion limit exceeded"), deep)

	_, err := from_slice(transmute([]u8)string("CORRUPTED"))
	testing.expect_value(t, error_text(err), "expected value at line 1 column 1")
	testing.expect_value(t, error_classify(err), Category.Syntax)
	_, err = from_str(`{"a":`)
	testing.expect_value(t, error_classify(err), Category.Eof)
}

// A failed read frees everything it had read, nested values and pending keys
// included.
@(test)
port__de__failed_reads_free_what_they_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	for text in ([]string{`{"a": ["x", {"b": "y\n", "c": [1, 2, "z"]}], "d": "e", "a": "f" `, `[["a", "b"], {"k": "v", "k2": `, `{"key": "value", "k2" 1}`, `["a", "b"] x`, `{"a":1,"a":"x","a":[1]`}) {
		value, err := from_str(text)
		testing.expect(t, err != nil, text)
		testing.expect(t, value == nil, text)
	}
}

// `from_str` copies every string; a `Document` aliases the text where a string
// has no escape, and keeps a key named twice.
@(test)
port__de__documents_borrow_their_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := `{"a": "plain", "b": "esc\"aped", "a": 2}`
	inside :: proc(s, text: string) -> bool {
		start := uintptr(raw_data(text))
		p := uintptr(raw_data(s))
		return p >= start && p < start + uintptr(len(text))
	}

	doc: Document
	testing.expect(t, document_parse(&doc, text) == nil)
	object := doc.root.(Object)
	testing.expect_value(t, len(object), 3)
	testing.expect(t, inside(object[0].value.(string), text))
	testing.expect_value(t, object[1].value.(string), `esc"aped`)
	testing.expect(t, !inside(object[1].value.(string), text))
	last, _ := object_get(object, "a")
	testing.expect(t, value_equal(last, u64(2)))
	document_destroy(&doc)
	document_destroy(&doc)

	value, err := from_str(text)
	defer value_destroy(&value)
	testing.expect(t, err == nil)
	owned := value.(Object)
	testing.expect_value(t, len(owned), 2)
	testing.expect_value(t, owned[0].key, "a")
	testing.expect(t, value_equal(owned[0].value, u64(2)))
	testing.expect(t, !inside(owned[1].value.(string), text))
	testing.expect(t, !inside(owned[0].key, text))
}

// A tree read into an arena is freed with the arena.
@(test)
port__de__trees_read_into_an_arena :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	value, err := from_str(`{"a": [1, -2, 3.5, "x\ty"], "b": {"c": null}}`, mem.dynamic_arena_allocator(&arena))
	testing.expect(t, err == nil)
	testing.expect_value(t, to_string(value, context.temp_allocator), `{"a":[1,-2,3.5,"x\ty"],"b":{"c":null}}`)
}

// A skipped value's grammar is checked and nothing else.
@(test)
port__de__ignored_values_are_not_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	ignore :: proc(text: string) -> string {
		d := deserializer_from_str(text)
		defer deserializer_destroy(&d)
		err := deserializer_ignore_value(&d)
		if err == nil {
			err = deserializer_end(&d)
		}
		return error_text(err) if err != nil else ""
	}
	deep := strings.concatenate(
		{strings.repeat("[", 300, context.temp_allocator), strings.repeat("]", 300, context.temp_allocator)},
		context.temp_allocator,
	)
	cases := [?][2]string {
		{` {"a":[1e999,-0.5E+3,{"\ud800":"\udc00"}],"b":{}} `, ""},
		{deep, ""},
		{"[1 2]", "expected `,` or `]` at line 1 column 4"},
		{`{"a":1 "b":2}`, "expected `,` or `}` at line 1 column 8"},
		{"[1,", "EOF while parsing a value at line 1 column 3"},
		{`{"a":[`, "EOF while parsing a list at line 1 column 6"},
		{"[}", "expected value at line 1 column 2"},
		{"{1:2}", "key must be a string at line 1 column 2"},
		{`{"a" 1}`, "expected `:` at line 1 column 6"},
		{"01", "invalid number at line 1 column 2"},
		{"1.", "invalid number at line 1 column 2"},
		{"1e+", "invalid number at line 1 column 3"},
		{"-", "invalid number at line 1 column 1"},
		{`"\u00z0"`, "invalid escape at line 1 column 7"},
		{`"\u12`, "EOF while parsing a string at line 1 column 5"},
		{`"\x"`, "invalid escape at line 1 column 3"},
		{`"abc`, "EOF while parsing a string at line 1 column 4"},
		{"\"\x01\"", "control character (\\u0000-\\u001F) found while parsing a string at line 1 column 1"},
		{"[1,]", "expected value at line 1 column 4"},
		{"nul", "EOF while parsing a value at line 1 column 3"},
		{"", "EOF while parsing a value at line 1 column 0"},
		{"1 1", "trailing characters at line 1 column 3"},
	}
	for case_ in cases {
		testing.expect_value(t, ignore(case_[0]), case_[1])
	}
}
