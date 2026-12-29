package mln_third_party_opening_hours_syntax

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time/datetime"

// A time of a day or of the one after it, 00:00 ..= 48:00. `extended_time_make`
// checks the range.
Extended_Time :: struct {
	hour:   u8,
	minute: u8,
}

// 00:00 (start of day)
EXTENDED_TIME_MIDNIGHT_00 :: Extended_Time{0, 0}

// 24:00 (end of day)
EXTENDED_TIME_MIDNIGHT_24 :: Extended_Time{24, 0}

// 48:00 (end of next day)
EXTENDED_TIME_MIDNIGHT_48 :: Extended_Time{48, 0}

// `ok` is false for a time out of range.
//
//	extended_time_make(28, 30) == {28, 30}, true
//	extended_time_make(72, 15) == {}, false // hours are out of bound
//	extended_time_make(24, 60) == {}, false // minutes are out of bound
extended_time_make :: proc(hour: u8, minute: u8) -> (Extended_Time, bool) {
	if hour > 48 || minute > 59 || (hour == 48 && minute > 0) {
		return {}, false
	}
	return {hour, minute}, true
}

// The time `minutes` later; `ok` is false when it is out of range.
//
//	time := extended_time_make(24, 0) or_return
//	extended_time_add_minutes(time, 75) == extended_time_make(25, 15)
//	extended_time_add_minutes(time, 24 * 60 + 1) == {}, false
//	extended_time_add_minutes(time, -24 * 60 - 1) == {}, false
extended_time_add_minutes :: proc(self: Extended_Time, minutes: i16) -> (Extended_Time, bool) {
	as_minutes := i32(i16(extended_time_mins_from_midnight(self))) + i32(minutes)
	if as_minutes < i32(min(i16)) || as_minutes > i32(max(i16)) {
		return {}, false
	}
	if as_minutes < 0 {
		return {}, false
	}
	return extended_time_from_mins_from_midnight(u16(as_minutes))
}

// The time `hours` later; `ok` is false when it is out of range.
//
//	time := extended_time_make(24, 15) or_return
//	extended_time_add_hours(time, 3) == extended_time_make(27, 15)
//	extended_time_add_hours(time, 25) == {}, false
//	extended_time_add_hours(time, -25) == {}, false
extended_time_add_hours :: proc(self: Extended_Time, hours: i8) -> (Extended_Time, bool) {
	hour := i16(self.hour) + i16(hours)
	if hour < 0 || hour > i16(max(u8)) {
		return {}, false
	}
	return extended_time_make(u8(hour), self.minute)
}

// The minutes from 00:00.
//
//	time := extended_time_make(25, 15) or_return
//	extended_time_mins_from_midnight(time) == 25 * 60 + 15
extended_time_mins_from_midnight :: proc(self: Extended_Time) -> u16 {
	return u16(self.minute) + 60 * u16(self.hour)
}

// The time that many minutes after 00:00; `ok` is false when it is out of
// range.
//
//	extended_time_from_mins_from_midnight(26 * 60 + 15) == extended_time_make(26, 15)
//	extended_time_from_mins_from_midnight(65_000) == {}, false
extended_time_from_mins_from_midnight :: proc(minute: u16) -> (Extended_Time, bool) {
	hour := minute / 60
	if hour > u16(max(u8)) {
		return {}, false
	}
	return extended_time_make(u8(hour), u8(minute % 60))
}

extended_time_cmp :: proc(a, b: Extended_Time) -> slice.Ordering {
	if a.hour != b.hour {
		return .Less if a.hour < b.hour else .Greater
	}
	if a.minute != b.minute {
		return .Less if a.minute < b.minute else .Greater
	}
	return .Equal
}

// Writes `HH:MM`.
extended_time_format :: proc(b: ^strings.Builder, self: Extended_Time) {
	fmt.sbprintf(b, "%02d:%02d", self.hour, self.minute)
}

// The time of day; `ok` is false from 24:00 on.
naive_time_try_from_extended_time :: proc(self: Extended_Time) -> (datetime.Time, bool) {
	return naive_time_from_hms_opt(u32(self.hour), u32(self.minute), 0)
}

extended_time_from_naive_time :: proc(time_: datetime.Time) -> Extended_Time {
	return {hour = u8(time_.hour), minute = u8(time_.minute)}
}
