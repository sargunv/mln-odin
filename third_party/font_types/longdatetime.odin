package mln_third_party_font_types

// A simple datetime type.
//
// This is represented as a number of seconds since 12:00 midnight, January 1, 1904, UTC.
Long_Date_Time :: distinct i64

// impl(Scalar)
long_date_time_from_raw :: #force_inline proc($T: typeid, raw: [8]u8) -> T where T == Long_Date_Time {
	return Long_Date_Time(transmute(i64be)raw)
}

// impl(Scalar)
long_date_time_to_raw :: #force_inline proc(self: Long_Date_Time) -> [8]u8 {
	return transmute([8]u8)i64be(self)
}
