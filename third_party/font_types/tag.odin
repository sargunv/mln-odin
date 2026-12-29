package mln_third_party_font_types

import "core:fmt"
import "core:slice"
import "core:strings"

// An OpenType tag.
//
// [Per the spec][spec], a tag is a 4-byte array where each byte is in the
// printable ASCII range `(0x20..=0x7E)`.
//
// We do not strictly enforce this constraint as it is possible to encounter
// invalid tags in existing fonts, and these need to be representable.
//
// When creating new tags we encourage ensuring that the tag is valid,
// either by using `tag_make_checked` or by calling `tag_validate` on an
// existing tag.
//
// [spec]: https://learn.microsoft.com/en-us/typography/opentype/spec/otff#data-types
//
// Order tags with `tag_cmp`. The default is `TAG_DEFAULT`, not the zero value.
Tag :: distinct [4]u8

// Four spaces: a meaningless placeholder value.
TAG_DEFAULT :: Tag{' ', ' ', ' ', ' '}

// Attempt to create a `Tag` from raw bytes.
//
// The slice must contain between 1 and 4 bytes, each in the printable
// ascii range (`0x20..=0x7E`).
//
// If the input has fewer than four bytes, it will be padded with spaces.
//
// This method returns an `Invalid_Tag` error if the tag does not conform to
// the spec.
tag_make_checked :: proc(src: []u8) -> (tag: Tag, err: Invalid_Tag) {
	if len(src) == 0 || len(src) > 4 {
		return {}, Invalid_Tag_Invalid_Length(len(src))
	}
	raw := [4]u8{0x20, 0x20, 0x20, 0x20}
	seen_space := false
	for byte_, i in src {
		switch {
		case byte_ == 0x20 && i == 0:
			return {}, Invalid_Tag_Invalid_Byte{pos = i, byte = byte_}
		case byte_ <= 0x1F || byte_ >= 0x7f:
			return {}, Invalid_Tag_Invalid_Byte{pos = i, byte = byte_}
		case byte_ >= 0x21 && byte_ <= 0x7e && seen_space:
			return {}, Invalid_Tag_Invalid_Byte{pos = i, byte = byte_}
		}

		seen_space |= byte_ == 0x20

		raw[i] = byte_
	}
	return Tag(raw), nil
}

// Construct a new `Tag` from a big-endian `u32`, without performing validation.
//
// This is provided as a convenience method for interop with code that
// stores tags as big-endian u32s.
tag_from_u32 :: #force_inline proc(src: u32) -> Tag {
	return Tag(transmute([4]u8)u32be(src))
}

// Check that the tag conforms with the spec.
//
// This is intended for use during things like sanitization or lint passes
// on existing fonts; if you are creating a new tag, you should prefer
// `tag_make_checked`.
//
// Specifically, this checks the following conditions
//
// - the tag is not empty
// - the tag contains only characters in the printable ascii range (`0x20..=0x7E`)
// - the tag does not begin with a space
// - the tag does not contain any non-space characters after the first space
tag_validate :: proc(self: Tag) -> Invalid_Tag {
	if self == TAG_DEFAULT {
		return Invalid_Tag_Invalid_Length(0)
	}

	seen_space := false
	for byte_, i in self {
		switch {
		case byte_ == 0x20 && i == 0:
			return Invalid_Tag_Invalid_Byte{pos = i, byte = byte_}
		case byte_ == 0x20:
			seen_space = true
		case byte_ <= 0x1F || byte_ >= 0x7f:
			return Invalid_Tag_Invalid_Byte{pos = i, byte = byte_}
		case byte_ >= 0x21 && byte_ <= 0x7e && seen_space:
			return Invalid_Tag_Byte_After_Space{pos = i}
		}
	}
	return nil
}

// An error representing an invalid tag; nil is success.
//
// This is returned as an error from `tag_make_checked` and
// `tag_validate`.
Invalid_Tag :: union {
	Invalid_Tag_Invalid_Length,
	Invalid_Tag_Invalid_Byte,
	Invalid_Tag_Byte_After_Space,
}

// The tag was not between 1 and 4 bytes in length.
Invalid_Tag_Invalid_Length :: distinct int

// The tag contained an invalid byte, not within the printable
// ASCII range `(0x20..=0x7E)`.
Invalid_Tag_Invalid_Byte :: struct {
	pos:  int,
	byte: u8,
}

// The tag contained one or more non-space characters after a space.
Invalid_Tag_Byte_After_Space :: struct {
	pos: int,
}

// `tag_make_checked` for the bytes of a string.
tag_from_str :: proc(src: string) -> (tag: Tag, err: Invalid_Tag) {
	return tag_make_checked(transmute([]u8)src)
}

// impl(Scalar)
tag_from_raw :: #force_inline proc($T: typeid, raw: [4]u8) -> T where T == Tag {
	return Tag(raw)
}

// impl(Scalar)
tag_to_raw :: #force_inline proc(self: Tag) -> [4]u8 {
	return ([4]u8)(self)
}

// Writes printable bytes as characters, others as `{0xXX}`.
tag_format :: proc(b: ^strings.Builder, self: Tag) {
	for byte_ in self {
		if byte_ >= 0x20 && byte_ <= 0x7E {
			strings.write_byte(b, byte_)
		} else {
			fmt.sbprintf(b, "{{0x%02X}}", byte_)
		}
	}
}

invalid_tag_format :: proc(b: ^strings.Builder, err: Invalid_Tag) {
	switch e in err {
	case Invalid_Tag_Invalid_Byte:
		fmt.sbprintf(b, "Invalid byte 0x%X at index %d", e.byte, e.pos)
	case Invalid_Tag_Invalid_Length:
		fmt.sbprintf(b, "Invalid length (%d)", int(e))
	case Invalid_Tag_Byte_After_Space:
		strings.write_string(b, "Non-space character after first space")
	}
}

// Writes `Tag(<text>)`, with the text of `tag_format`.
tag_debug_format :: proc(b: ^strings.Builder, self: Tag) {
	strings.write_string(b, "Tag(")
	tag_format(b, self)
	strings.write_string(b, ")")
}

// The order of the bytes.
tag_cmp :: proc(a, b: Tag) -> slice.Ordering {
	for i in 0 ..< 4 {
		if a[i] != b[i] {
			return .Less if a[i] < b[i] else .Greater
		}
	}
	return .Equal
}
