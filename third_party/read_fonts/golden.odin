#+test
package mln_third_party_read_fonts

// The golden tests: the corpus of fonts, a dump builder and the comparison with
// the files of testdata.
//
// The oracle is the program that wrote those files, from the read-fonts crate
// (testdata/README.md). A golden test writes the same text for the same corpus,
// in the same order and under the same names, and compares it with
// `testdata/<slug>/<font>.<what>.txt` through `golden_expect`. What a macOS font
// makes is not in the tree: `testdata/<slug>/system-fonts.sha256` has the SHA-256
// of the text.

import "core:fmt"
import "core:hash"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// What a corpus file holds.
@(private)
Golden_Kind :: enum u8 {
	// A font or font collection file.
	Font,
	// A WOFF or WOFF2 container, read as it is (not decoded).
	Woff,
	// A synthesized file that exercises an edge of the parser; it may not be
	// a valid font.
	Edge,
}

// Where a corpus font's bytes come from.
@(private)
Golden_Source :: enum u8 {
	// A file of mln-rs: `dir` is a directory relative to its root, and
	// `path` the file's path in it.
	Repo,
	// A file checked in under `testdata/fonts/`, named `name`.
	Testdata,
	// A macOS font at `path`, used only when its SHA-256 (lowercase hex) is
	// `sha256`.
	System,
}

// A corpus file.
@(private)
Golden_Entry :: struct {
	// The name golden files use for this font.
	name:   string,
	kind:   Golden_Kind,
	source: Golden_Source,
	dir:    string,
	path:   string,
	sha256: string,
}

@(private = "file")
ENGINE :: "crates/core/engine"
@(private = "file")
RENDER_TEST :: "tools/render-test"

// The corpus, in the order every dump visits it.
@(private, rodata)
golden_corpus := [?]Golden_Entry {
	{name = "cjk-100.otf", kind = .Font, source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-100.otf"},
	{name = "cjk-400.otf", kind = .Font, source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-400.otf"},
	{name = "cjk-vf.otf", kind = .Font, source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-vf.otf"},
	{name = "collection.ttc", kind = .Font, source = .Repo, dir = ENGINE, path = "tests/fixtures/collection.ttc"},
	{name = "fraction.ttf", kind = .Font, source = .Repo, dir = ENGINE, path = "tests/fixtures/fraction.ttf"},
	{name = "khmer.ttf", kind = .Font, source = .Repo, dir = ENGINE, path = "tests/fixtures/khmer.ttf"},
	{name = "khmer.woff", kind = .Woff, source = .Repo, dir = ENGINE, path = "tests/fixtures/khmer.woff"},
	{name = "khmer.woff2", kind = .Woff, source = .Repo, dir = ENGINE, path = "tests/fixtures/khmer.woff2"},
	{name = "mac-roman.ttf", kind = .Font, source = .Repo, dir = ENGINE, path = "tests/fixtures/mac-roman.ttf"},
	{
		name = "serbian-forms.ttf",
		kind = .Font,
		source = .Repo,
		dir = ENGINE,
		path = "tests/fixtures/serbian-forms.ttf",
	},
	{
		name = "unpositioned-marks.ttf",
		kind = .Font,
		source = .Repo,
		dir = ENGINE,
		path = "tests/fixtures/unpositioned-marks.ttf",
	},
	{
		name = "noto-sans-devanagari.ttf",
		kind = .Font,
		source = .Repo,
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/devanagari.ttf",
	},
	{
		name = "noto-sans-khmer.ttf",
		kind = .Font,
		source = .Repo,
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/khmer.ttf",
	},
	{
		name = "noto-sans-myanmar.ttf",
		kind = .Font,
		source = .Repo,
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/myanmar.ttf",
	},
	{name = "synth-empty.bin", kind = .Edge, source = .Testdata},
	{name = "synth-not-a-font.bin", kind = .Edge, source = .Testdata},
	{name = "synth-bad-sfnt.bin", kind = .Edge, source = .Testdata},
	{name = "synth-true.ttf", kind = .Edge, source = .Testdata},
	{name = "synth-unsorted.ttf", kind = .Edge, source = .Testdata},
	{name = "synth-ttc-v2-dsig.ttc", kind = .Edge, source = .Testdata},
	{name = "synth-ttc-v1-1-extended.ttc", kind = .Edge, source = .Testdata},
	{name = "synth-ttc-v2-1-extended.ttc", kind = .Edge, source = .Testdata},
	{name = "synth-ttc-bad-members.ttc", kind = .Edge, source = .Testdata},
	{
		name = "system-lastresort.otf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/LastResort.otf",
		sha256 = "c6fd31c2d68597249258d931c88b28060b545599d4817559245db33ebea82bcb",
	},
	{
		name = "system-geneva.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Geneva.ttf",
		sha256 = "dee335fb5951cd4793e2cc6640061460d5531df578e6e987d444ffa7be4b4496",
	},
	{
		name = "system-nisc18030.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/NISC18030.ttf",
		sha256 = "16873a59395e34beeaa8e79d20a2ba437711352c59aa438bb1fe491aec6c4401",
	},
	{
		name = "system-raanana.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Raanana.ttc",
		sha256 = "471b7adcea8cd54842b1fa4da8b6afc49d0ec98dfc0c6d7a22d30fb6a2ba7e13",
	},
	{
		name = "system-helvetica.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Helvetica.ttc",
		sha256 = "658718d77497145281cb0ec45ff2fe7c6e18062b2a38f837d0d792d9be3a9ba3",
	},
}

// The bytes of a corpus entry (free them with `delete`), or `ok = false`
// for a system font that is missing or whose hash differs from the recorded
// one. A repository or testdata file that can't be read fails the test.
@(private)
golden_read :: proc(t: ^testing.T, entry: Golden_Entry, loc := #caller_location) -> (data: []u8, ok: bool) {
	switch entry.source {
	case .Repo:
		return testkit.read_crate_file(t, entry.dir, entry.path, context.allocator, loc)
	case .Testdata:
		rel := strings.concatenate({"testdata/fonts/", entry.name}, context.temp_allocator)
		path := testkit.package_file(rel)
		err: os.Error
		data, err = os.read_entire_file(path, context.allocator)
		if err != nil {
			testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
			return nil, false
		}
		return data, true
	case .System:
		err: os.Error
		data, err = os.read_entire_file(entry.path, context.allocator)
		if err != nil {
			log.infof("skipping %s: %s", entry.path, os.error_string(err))
			return nil, false
		}
		if actual := testkit.sha256_hex(data); actual != entry.sha256 {
			log.infof("skipping %s: SHA-256 %s, recorded %s", entry.path, actual, entry.sha256)
			delete(data)
			return nil, false
		}
		return data, true
	}
	return nil, false
}

// A dump: lines of text, each ended by `\n`. Destroy with
// `golden_dump_destroy`.
@(private)
Golden_Dump :: struct {
	text: strings.Builder,
}

@(private)
golden_dump_make :: proc() -> Golden_Dump {
	return {text = strings.builder_make()}
}

@(private)
golden_dump_destroy :: proc(d: ^Golden_Dump) {
	strings.builder_destroy(&d.text)
}

// Appends the formatted line and its `\n`.
@(private)
golden_line :: proc(d: ^Golden_Dump, format: string, args: ..any) {
	fmt.sbprintf(&d.text, format, ..args)
	strings.write_byte(&d.text, '\n')
}

// An `f32` as golden files write it: its IEEE bits, `0x` and eight
// lowercase hex digits.
@(private)
golden_f32 :: proc(b: ^strings.Builder, x: f32) {
	fmt.sbprintf(b, "0x%08x", transmute(u32)x)
}

// An `f64` as golden files write it: its IEEE bits, `0x` and sixteen
// lowercase hex digits.
@(private)
golden_f64 :: proc(b: ^strings.Builder, x: f64) {
	fmt.sbprintf(b, "0x%016x", transmute(u64)x)
}

// The names of the macOS fonts of the corpora begin with this.
@(private)
GOLDEN_SYSTEM_PREFIX :: "system-"

// Compares `actual`, made of a macOS font, with the SHA-256 that
// `testdata/<slug>/system-fonts.sha256` has for the file `name`.
@(private = "file")
golden_expect_system :: proc(t: ^testing.T, slug, name, actual: string, loc := #caller_location) -> bool {
	rel := strings.concatenate({"testdata/", slug, "/system-fonts.sha256"}, context.temp_allocator)
	digests := testkit.read_package_file(t, rel, context.temp_allocator) or_return
	rest := string(digests)
	for line in strings.split_lines_iterator(&rest) {
		// As shasum writes it.
		if digest, _, file := strings.partition(line, "  "); file == name {
			dump := strings.concatenate({"read_fonts/", slug, "/", name}, context.temp_allocator)
			return testkit.expect_sha256(t, dump, digest, actual, loc)
		}
	}
	testing.expectf(t, false, "%s has no %s", rel, name, loc = loc)
	return false
}

// Compares `actual` with the golden `testdata/<rel>`, failing the test at
// the first line that differs (or when the golden can't be read); for a macOS
// font, whose golden is a digest, see `golden_expect_system`.
@(private)
golden_expect :: proc(t: ^testing.T, rel: string, actual: string, loc := #caller_location) -> bool {
	if slug, _, name := strings.partition(rel, "/"); strings.has_prefix(name, GOLDEN_SYSTEM_PREFIX) {
		return golden_expect_system(t, slug, name, actual, loc)
	}
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	want_bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return false
	}
	defer delete(want_bytes)
	want := string(want_bytes)
	if testkit.golden_text(actual, want, hashes = true, loc = loc) {
		return true
	}
	want_rest, got_rest := want, actual
	line := 1
	for {
		w, w_ok := strings.split_lines_iterator(&want_rest)
		g, g_ok := strings.split_lines_iterator(&got_rest)
		if !w_ok && !g_ok {
			break
		}
		if w_ok != g_ok || !testkit.golden_text(g, w, hashes = true, loc = loc) {
			testing.expectf(
				t,
				false,
				"%s: line %d differs\n  want: %s\n  got:  %s",
				rel,
				line,
				w if w_ok else "<end>",
				g if g_ok else "<end>",
				loc = loc,
			)
			return false
		}
		line += 1
	}
	// Equal lines; the texts differ only in a final newline.
	testing.expectf(t, false, "%s: differs in its final newline", rel, loc = loc)
	return false
}

// The parts of a font a mutant changes: its table directory and each table
// inside the file, or the whole of a file that is no SFNT font. Temp memory.
@(private = "file")
golden_mutant_regions :: proc(data: []u8) -> [][]u8 {
	regions := make([dynamic][]u8, context.temp_allocator)
	magic := string(data[:min(4, len(data))])
	if len(data) >= 12 && (magic == "\x00\x01\x00\x00" || magic == "OTTO" || magic == "true") {
		directory := 12 + 16 * (int(data[4]) << 8 | int(data[5]))
		if directory <= len(data) {
			append(&regions, data[:directory])
			for record := 12; record < directory; record += 16 {
				start, length := 0, 0
				for i in 0 ..< 4 {
					start = start << 8 | int(data[record + 8 + i])
					length = length << 8 | int(data[record + 12 + i])
				}
				if length != 0 && start + length <= len(data) {
					append(&regions, data[start:][:length])
				}
			}
			return regions[:]
		}
	}
	append(&regions, data)
	return regions[:]
}

// A copy of `data` cut short, or with one to four bytes overwritten, half of
// them near the start of a table, as `seed` chooses, the same way as the
// oracle. Free it with `delete`.
@(private = "file")
golden_mutant :: proc(data: []u8, seed: u64) -> []u8 {
	next :: proc(state: ^u64) -> int {
		state^ = state^ * 6364136223846793005 + 1442695040888963407
		return int(state^ >> 32)
	}
	state := seed
	if next(&state) % 8 == 0 {
		return slice.clone(data[:next(&state) % len(data)])
	}
	mutant := slice.clone(data)
	regions := golden_mutant_regions(mutant)
	count := 1 + next(&state) % 4
	for _ in 0 ..< count {
		region := regions[next(&state) % len(regions)]
		span := min(len(region), 32) if next(&state) % 2 == 0 else len(region)
		at := next(&state) % span
		switch next(&state) % 4 {
		case 0:
			region[at] = 0
		case 1:
			region[at] = 0xff
		case 2:
			region[at] ~= 1 << uint(next(&state) % 8)
		case:
			region[at] = u8(next(&state)) // truncating
		}
	}
	return mutant
}

// Compares what `dump` writes of the first `count` mutants of each of `fonts` (a path under
// testdata/, or in mln-rs when it starts with "crates/") with
// `testdata/<unit>/mutants.txt`, which holds the FNV-1a 64 of each text.
// `dump` may leave memory on the temp allocator, which this frees.
@(private)
golden_expect_mutants :: proc(
	t: ^testing.T,
	unit: string,
	fonts: []string,
	count: u64,
	dump: proc(t: ^testing.T, d: ^Golden_Dump, data: []u8),
	loc := #caller_location,
) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for rel in fonts {
		path: string
		if strings.has_prefix(rel, "crates/") {
			path = testkit.crate_file("", rel)
		} else {
			path = testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
		}
		data, err := os.read_entire_file(path, context.allocator)
		if err != nil {
			testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
			return
		}
		defer delete(data)
		golden_line(&d, "font %s", rel)
		for seed in 0 ..< count {
			mutant := golden_mutant(data, seed)
			defer delete(mutant)
			text := golden_dump_make()
			defer golden_dump_destroy(&text)
			dump(t, &text, mutant)
			golden_line(&d, "%d %016x", seed, hash.fnv64a(text.text.buf[:]))
			free_all(context.temp_allocator)
		}
	}
	golden_expect(
		t,
		strings.concatenate({unit, "/mutants.txt"}, context.temp_allocator),
		strings.to_string(d.text),
		loc,
	)
}
