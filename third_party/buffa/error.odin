package mln_third_party_buffa

import "core:fmt"
import "core:strings"

// An error that occurred while decoding a protobuf message. nil is success.
Decode_Error :: union {
	Decode_Error_Unexpected_Eof,
	Decode_Error_Varint_Too_Long,
	Decode_Error_Invalid_Wire_Type,
	Decode_Error_Invalid_Field_Number,
	Decode_Error_Message_Too_Large,
	Decode_Error_Wire_Type_Mismatch,
	Decode_Error_Invalid_Utf8,
	Decode_Error_Recursion_Limit_Exceeded,
	Decode_Error_Invalid_End_Group,
	Decode_Error_Element_Memory_Limit_Exceeded,
}

// The buffer ended before a complete value could be read.
Decode_Error_Unexpected_Eof :: struct {}

// A varint exceeded the maximum encoded length of 10 bytes.
Decode_Error_Varint_Too_Long :: struct {}

// The wire type in a tag was not a recognised protobuf wire type.
//
// Carries the raw 3-bit value from the tag for diagnostic purposes.
Decode_Error_Invalid_Wire_Type :: distinct u32

// The field number decoded from a tag was zero, or the tag varint
// overflowed a `u32` — both indicate a malformed message.
Decode_Error_Invalid_Field_Number :: struct {}

// The message or sub-message length exceeded the size limit.
Decode_Error_Message_Too_Large :: struct {}

// The wire type of an incoming field did not match the type expected for
// that field number.
//
// Carries the field number and the raw wire type values (as `u8` to keep
// this type independent of the encoding module).
Decode_Error_Wire_Type_Mismatch :: struct {
	field_number: u32,
	expected:     u8,
	actual:       u8,
}

// A `string` field contained bytes that are not valid UTF-8.
Decode_Error_Invalid_Utf8 :: struct {}

// The message nesting depth exceeded the recursion limit.
Decode_Error_Recursion_Limit_Exceeded :: struct {}

// An EndGroup tag was encountered with a field number that does not match
// the opening StartGroup tag, or an EndGroup was seen outside of a group.
Decode_Error_Invalid_End_Group :: distinct u32

// A decode would materialize more memory in the elements of length-delimited
// containers — repeated message, string and bytes fields, and map entries —
// than its budget allows.
//
// These elements cost far more decoded than encoded: an empty message element
// is two bytes on the wire and a whole record in the array it lands in, so a
// payload well inside the size limit can still expand by two orders of
// magnitude. By default the budget is `DEFAULT_ELEMENT_MEMORY_LIMIT` (32 MiB
// per decode).
Decode_Error_Element_Memory_Limit_Exceeded :: struct {}

// Writes `err`'s message to `b`; nothing for nil.
decode_error_format :: proc(b: ^strings.Builder, err: Decode_Error) {
	switch e in err {
	case Decode_Error_Unexpected_Eof:
		strings.write_string(b, "unexpected end of buffer")
	case Decode_Error_Varint_Too_Long:
		strings.write_string(b, "varint exceeded maximum length of 10 bytes")
	case Decode_Error_Invalid_Wire_Type:
		fmt.sbprintf(b, "invalid wire type: %d", u32(e))
	case Decode_Error_Invalid_Field_Number:
		strings.write_string(b, "invalid field number")
	case Decode_Error_Message_Too_Large:
		strings.write_string(
			b,
			"message length exceeds the size limit (2 GiB protobuf maximum, or a configured DecodeOptions limit)",
		)
	case Decode_Error_Wire_Type_Mismatch:
		fmt.sbprintf(b, "wire type mismatch on field %d: expected %d, got %d", e.field_number, e.expected, e.actual)
	case Decode_Error_Invalid_Utf8:
		strings.write_string(b, "invalid UTF-8 in string field")
	case Decode_Error_Recursion_Limit_Exceeded:
		strings.write_string(b, "recursion limit exceeded")
	case Decode_Error_Invalid_End_Group:
		fmt.sbprintf(b, "invalid end-group tag: field number %d", u32(e))
	case Decode_Error_Element_Memory_Limit_Exceeded:
		strings.write_string(b, "element memory limit exceeded")
	}
}
