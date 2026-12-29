package mln_third_party_wuff

// Copyright 2014 Google Inc. All Rights Reserved.
//
// Distributed under MIT license.
// See file LICENSE for detail or copy at https://opensource.org/licenses/MIT

import "core:slice"

// A font table's 4-byte tag. Order with `tag_cmp`.
Tag :: distinct [4]u8

// Construct a new `Tag` from a big-endian `u32`
tag_from_u32 :: proc "contextless" (src: u32) -> Tag {
	return Tag(transmute([4]u8)u32be(src))
}

// The order of the bytes.
tag_cmp :: proc "contextless" (a, b: Tag) -> slice.Ordering {
	for i in 0 ..< 4 {
		if a[i] != b[i] {
			return a[i] < b[i] ? .Less : .Greater
		}
	}
	return .Equal
}

// The tags a WOFF2 table directory entry names by index.
@(private, rodata)
known_table_tags := [63]Tag {
	{'c', 'm', 'a', 'p'}, // 0
	{'h', 'e', 'a', 'd'}, // 1
	{'h', 'h', 'e', 'a'}, // 2
	{'h', 'm', 't', 'x'}, // 3
	{'m', 'a', 'x', 'p'}, // 4
	{'n', 'a', 'm', 'e'}, // 5
	{'O', 'S', '/', '2'}, // 6
	{'p', 'o', 's', 't'}, // 7
	{'c', 'v', 't', ' '}, // 8
	{'f', 'p', 'g', 'm'}, // 9
	{'g', 'l', 'y', 'f'}, // 10
	{'l', 'o', 'c', 'a'}, // 11
	{'p', 'r', 'e', 'p'}, // 12
	{'C', 'F', 'F', ' '}, // 13
	{'V', 'O', 'R', 'G'}, // 14
	{'E', 'B', 'D', 'T'}, // 15
	{'E', 'B', 'L', 'C'}, // 16
	{'g', 'a', 's', 'p'}, // 17
	{'h', 'd', 'm', 'x'}, // 18
	{'k', 'e', 'r', 'n'}, // 19
	{'L', 'T', 'S', 'H'}, // 20
	{'P', 'C', 'L', 'T'}, // 21
	{'V', 'D', 'M', 'X'}, // 22
	{'v', 'h', 'e', 'a'}, // 23
	{'v', 'm', 't', 'x'}, // 24
	{'B', 'A', 'S', 'E'}, // 25
	{'G', 'D', 'E', 'F'}, // 26
	{'G', 'P', 'O', 'S'}, // 27
	{'G', 'S', 'U', 'B'}, // 28
	{'E', 'B', 'S', 'C'}, // 29
	{'J', 'S', 'T', 'F'}, // 30
	{'M', 'A', 'T', 'H'}, // 31
	{'C', 'B', 'D', 'T'}, // 32
	{'C', 'B', 'L', 'C'}, // 33
	{'C', 'O', 'L', 'R'}, // 34
	{'C', 'P', 'A', 'L'}, // 35
	{'S', 'V', 'G', ' '}, // 36
	{'s', 'b', 'i', 'x'}, // 37
	{'a', 'c', 'n', 't'}, // 38
	{'a', 'v', 'a', 'r'}, // 39
	{'b', 'd', 'a', 't'}, // 40
	{'b', 'l', 'o', 'c'}, // 41
	{'b', 's', 'l', 'n'}, // 42
	{'c', 'v', 'a', 'r'}, // 43
	{'f', 'd', 's', 'c'}, // 44
	{'f', 'e', 'a', 't'}, // 45
	{'f', 'm', 't', 'x'}, // 46
	{'f', 'v', 'a', 'r'}, // 47
	{'g', 'v', 'a', 'r'}, // 48
	{'h', 's', 't', 'y'}, // 49
	{'j', 'u', 's', 't'}, // 50
	{'l', 'c', 'a', 'r'}, // 51
	{'m', 'o', 'r', 't'}, // 52
	{'m', 'o', 'r', 'x'}, // 53
	{'o', 'p', 'b', 'd'}, // 54
	{'p', 'r', 'o', 'p'}, // 55
	{'t', 'r', 'a', 'k'}, // 56
	{'Z', 'a', 'p', 'f'}, // 57
	{'S', 'i', 'l', 'f'}, // 58
	{'G', 'l', 'a', 't'}, // 59
	{'G', 'l', 'o', 'c'}, // 60
	{'F', 'e', 'a', 't'}, // 61
	{'S', 'i', 'l', 'l'}, // 62
}
