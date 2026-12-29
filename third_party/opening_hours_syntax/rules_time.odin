package mln_third_party_opening_hours_syntax

// The time selectors of a rule.

import "core:slice"
import "mln:support"

// The time spans of a rule.
//
// Owns its list; free with `time_selector_destroy`.
Time_Selector :: struct {
	spans: [dynamic]Time_Span, // Owned.
}

// Whether the selector is the whole day as one span. False for another selector
// that covers it.
@(private)
time_selector_is_00_24 :: proc(self: ^Time_Selector) -> bool {
	return(
		len(self.spans) == 1 &&
		self.spans[0] == time_span_fixed_range(EXTENDED_TIME_MIDNIGHT_00, EXTENDED_TIME_MIDNIGHT_24) \
	)
}

// A selector with `spans`, or with the whole day when there are none. Takes
// ownership of `spans`; the list of the whole day is made with `allocator`.
// Free with `time_selector_destroy`.
time_selector_make :: proc(spans: [dynamic]Time_Span, allocator := context.allocator) -> Time_Selector {
	spans := spans
	if len(spans) == 0 {
		delete(spans)
		return time_selector_default(allocator)
	}
	return {spans}
}

// One span, 00:00-24:00. Returns memory from `allocator`; free with
// `time_selector_destroy`.
time_selector_default :: proc(allocator := context.allocator) -> Time_Selector {
	spans := make([dynamic]Time_Span, allocator)
	append(&spans, time_span_fixed_range(EXTENDED_TIME_MIDNIGHT_00, EXTENDED_TIME_MIDNIGHT_24))
	return {spans}
}

// Frees the list.
time_selector_destroy :: proc(self: ^Time_Selector) {
	delete(self.spans)
	self^ = {}
}

// A span of time from `range.start` to `range.end` (exclusive), possibly
// open-ended or repeating every `repeats`.
Time_Span :: struct {
	range:    support.Range(Time),
	open_end: bool,
	repeats:  Maybe(Time_Delta),
}

time_span_fixed_range :: proc(start: Extended_Time, end: Extended_Time) -> Time_Span {
	return {range = {Time(start), Time(end)}}
}

// A time of day: fixed, or relative to a solar event.
Time :: union #no_nil {
	Extended_Time,
	Variable_Time,
}

// The solar event of the time, if it is relative to one.
time_as_time_event :: proc(self: Time) -> (event: Time_Event, ok: bool) {
	v := self.(Variable_Time) or_return
	return v.event, true
}

// Fixed times order before variable ones, then by value.
time_cmp :: proc(a, b: Time) -> slice.Ordering {
	switch x in a {
	case Extended_Time:
		switch y in b {
		case Extended_Time:
			return extended_time_cmp(x, y)
		case Variable_Time:
			return .Less
		}
	case Variable_Time:
		switch y in b {
		case Extended_Time:
			return .Greater
		case Variable_Time:
			return variable_time_cmp(x, y)
		}
	}
	return .Equal
}

// A solar event shifted by `offset` minutes.
Variable_Time :: struct {
	event:  Time_Event,
	offset: i16,
}

// The order that the two times have all year; `ok` is false when it depends on
// the season, as for `dusk+02:00` and `dawn-02:00`.
variable_time_stable_partial_ord :: proc(self: Variable_Time, other: Variable_Time) -> (slice.Ordering, bool) {
	event_cmp := slice.Ordering(int(self.event > other.event) - int(self.event < other.event))
	offset_cmp := slice.Ordering(int(self.offset > other.offset) - int(self.offset < other.offset))
	switch {
	case event_cmp == .Equal:
		return offset_cmp, true
	case offset_cmp == .Equal:
		return event_cmp, true
	case event_cmp == offset_cmp:
		return event_cmp, true
	case:
		return {}, false
	}
}

// Whether `self` comes before `other` all year.
variable_time_is_before :: proc(self: Variable_Time, other: Variable_Time) -> bool {
	ord, ok := variable_time_stable_partial_ord(self, other)
	return ok && ord == .Less
}

// By event, then offset.
variable_time_cmp :: proc(a, b: Variable_Time) -> slice.Ordering {
	if a.event != b.event {
		return .Less if a.event < b.event else .Greater
	}
	if a.offset != b.offset {
		return .Less if a.offset < b.offset else .Greater
	}
	return .Equal
}

// derive(Debug)
Time_Event :: enum {
	Dawn,
	Sunrise,
	Sunset,
	Dusk,
}
