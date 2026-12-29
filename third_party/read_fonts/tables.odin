package mln_third_party_read_fonts

// The tables of a font: each has a file `tables_<table>.odin` or
// `generated_<table>.odin`, or both.
//
// A union `Selected_<Table>` holds the original table or its extended one, and
// `<selected>_<field>` reads a field of the one that it holds.

// Computes the table checksum for the given data.
//
// See the OpenType [specification](https://learn.microsoft.com/en-us/typography/opentype/spec/otff#calculating-checksums)
// for details.
compute_checksum :: proc "contextless" (table: []u8) -> u32 {
	sum := u32(0)
	n := len(table) / 4 * 4
	for i := 0; i < n; i += 4 {
		quad := table[i:i + 4]
		sum += u32(quad[0]) << 24 | u32(quad[1]) << 16 | u32(quad[2]) << 8 | u32(quad[3])
	}
	// The last bytes count as a word filled up with zeros.
	for b, i in table[n:] {
		sum += u32(b) << uint(24 - 8 * i)
	}
	return sum
}
