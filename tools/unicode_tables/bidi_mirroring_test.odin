#+test
#+private file
package mln_tools_unicode_tables

import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The table from the pinned UCD file holds what
// crates/core/engine/src/text/bidi_mirroring.rs does, entry for entry.
@(test)
port__bidi_mirroring__table_equals_the_engines :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	bidi_mirroring, ok_ucd := read_ucd(t, UNICODE_BIDI_VERSION, "BidiMirroring.txt")
	rust, ok_rust := testkit.read_crate_file(t, "crates/core/engine", "src/text/bidi_mirroring.rs")
	if !ok_ucd || !ok_rust {
		return
	}

	out, err := bidi_mirroring_table(bidi_mirroring)
	testing.expect_value(t, err, nil)
	want := hex_literals(string(rust), "static BIDI_MIRRORING_GLYPH:")
	got := hex_literals(out, "bidi_mirroring_glyph :=")
	testing.expect(t, len(want) > 0)
	testing.expect(t, slice.equal(got, want), "bidi_mirroring_glyph differs from the Rust table")
	testing.expect(
		t,
		strings.contains(
			out,
			"bidi_mirroring_glyph := [428]Bidi_Mirroring_Glyph_Entry{\n\t{0x0028, 0x0029}, {0x0029, 0x0028}, ",
		),
	)
}

@(test)
port__bidi_mirroring__writes_six_pairs_a_line_sorted :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	b := strings.builder_make()
	strings.write_string(&b, "# BidiMirroring-16.0.0.txt\n")
	for c in ([]string{"0029; 0028", "0028; 0029 # PAREN", "003C; 003E", "003E; 003C", "005B; 005D", "005D; 005B", "007B; 007D"}) {
		strings.write_string(&b, c)
		strings.write_byte(&b, '\n')
	}
	out, err := bidi_mirroring_table(strings.to_string(b))
	testing.expect_value(t, err, nil)
	testing.expect(
		t,
		strings.has_suffix(
			out,
			"bidi_mirroring_glyph := [7]Bidi_Mirroring_Glyph_Entry{\n" +
			"\t{0x0028, 0x0029}, {0x0029, 0x0028}, {0x003c, 0x003e}, {0x003e, 0x003c}, {0x005b, 0x005d}, {0x005d, 0x005b},\n" +
			"\t{0x007b, 0x007d},\n" +
			"}\n",
		),
		out,
	)
}

@(test)
port__bidi_mirroring__rejects_malformed_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	_, err := bidi_mirroring_table("# BidiMirroring-16.0.0.txt\n0028; 0029\n0028; 0029\n")
	testing.expect_value(t, err, "U+0028 is mapped twice")
	_, err = bidi_mirroring_table("# BidiMirroring-16.0.0.txt\n# nothing\n")
	testing.expect_value(t, err, "no mappings")
	_, err = bidi_mirroring_table("# BidiMirroring-16.0.0.txt\n0028; 0029; 0030\n")
	testing.expect_value(t, err, `["0028", "0029", "0030"] isn't a character and its mirror`)
	_, err = bidi_mirroring_table("# BidiMirroring-16.0.0.txt\n1D6DB; 2202\n")
	testing.expect_value(t, err, "U+1D6DB is outside the BMP")
	_, err = bidi_mirroring_table("0028; 0029\n")
	testing.expect_value(t, err, "not a BidiMirroring.txt")
}
