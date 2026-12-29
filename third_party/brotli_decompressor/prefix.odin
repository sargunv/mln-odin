package mln_third_party_brotli_decompressor

// The values that a symbol stands for: `offset` plus the number in the
// `extra_bits` bits after it.
@(private)
Prefix_Range :: struct {
	offset:     u16,
	extra_bits: u8,
}

@(private)
NUM_BLOCK_LENGTH_SYMBOLS :: 26

@(private, rodata)
block_length_ranges := [NUM_BLOCK_LENGTH_SYMBOLS]Prefix_Range {
	{1, 2},
	{5, 2},
	{9, 2},
	{13, 2},
	{17, 3},
	{25, 3},
	{33, 3},
	{41, 3},
	{49, 4},
	{65, 4},
	{81, 4},
	{97, 4},
	{113, 5},
	{145, 5},
	{177, 5},
	{209, 5},
	{241, 6},
	{305, 6},
	{369, 7},
	{497, 8},
	{753, 9},
	{1265, 10},
	{2289, 11},
	{4337, 12},
	{8433, 13},
	{16625, 24},
}

// By insert length code.
@(private, rodata)
insert_length_ranges := [24]Prefix_Range {
	{0, 0},
	{1, 0},
	{2, 0},
	{3, 0},
	{4, 0},
	{5, 0},
	{6, 1},
	{8, 1},
	{10, 2},
	{14, 2},
	{18, 3},
	{26, 3},
	{34, 4},
	{50, 4},
	{66, 5},
	{98, 5},
	{130, 6},
	{194, 7},
	{322, 8},
	{578, 9},
	{1090, 10},
	{2114, 12},
	{6210, 14},
	{22594, 24},
}

// By copy length code.
@(private, rodata)
copy_length_ranges := [24]Prefix_Range {
	{2, 0},
	{3, 0},
	{4, 0},
	{5, 0},
	{6, 0},
	{7, 0},
	{8, 0},
	{9, 0},
	{10, 1},
	{12, 1},
	{14, 2},
	{18, 2},
	{22, 3},
	{30, 3},
	{38, 4},
	{54, 4},
	{70, 5},
	{102, 5},
	{134, 6},
	{198, 7},
	{326, 8},
	{582, 9},
	{1094, 10},
	{2118, 24},
}

@(private)
NUM_INSERT_AND_COPY_SYMBOLS :: 704

// The insert and the copy length code that each group of 64 insert-and-copy
// symbols begins with. Within one, the lowest 3 bits add to the copy code and
// the 3 above them to the insert code.
@(private, rodata)
insert_and_copy_cells := [NUM_INSERT_AND_COPY_SYMBOLS / 64][2]u8 {
	{0, 0},
	{0, 8},
	{0, 0},
	{0, 8},
	{8, 0},
	{8, 8},
	{0, 16},
	{16, 0},
	{8, 16},
	{16, 8},
	{16, 16},
}

// The insert-and-copy symbols below this one reuse the last distance and have
// no distance symbol.
@(private)
NUM_LAST_DISTANCE_SYMBOLS :: 128

// The distance symbols below this one take a distance from the last four.
@(private)
NUM_SHORT_DISTANCE_CODES :: 16

// What each of those takes: the distance `back` places back, 1 being the last,
// plus `delta`.
@(private, rodata)
short_distances := [NUM_SHORT_DISTANCE_CODES]struct {
	back, delta: int,
} {
	{1, 0},
	{2, 0},
	{3, 0},
	{4, 0},
	{1, -1},
	{1, 1},
	{1, -2},
	{1, 2},
	{1, -3},
	{1, 3},
	{2, -1},
	{2, 1},
	{2, -2},
	{2, 2},
	{2, -3},
	{2, 3},
}
