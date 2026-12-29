package mln_third_party_opening_hours

import "mln:support"
import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// Pairs a set of public holidays with a set of school holidays.
//
// Holds a strong reference to each calendar; free with
// `context_holidays_destroy`.
Context_Holidays :: struct {
	public: ^Shared_Compact_Calendar, // Strong.
	school: ^Shared_Compact_Calendar, // Strong.
}

// Two empty calendars. Returns memory from `allocator`; free with
// `context_holidays_destroy`.
context_holidays_default :: proc(allocator := context.allocator) -> Context_Holidays {
	return {
		public = shared_compact_calendar_create(compact_calendar_default(allocator), allocator),
		school = shared_compact_calendar_create(compact_calendar_default(allocator), allocator),
	}
}

// Shares both calendars. Free the result with `context_holidays_destroy`.
context_holidays_clone :: proc(self: ^Context_Holidays) -> Context_Holidays {
	return {public = support.arc_clone(self.public), school = support.arc_clone(self.school)}
}

// Releases both calendars.
context_holidays_destroy :: proc(self: ^Context_Holidays) {
	support.arc_release(self.public)
	support.arc_release(self.school)
	self^ = {}
}

// The holidays of `kind`.
//
// Borrowed from `self`.
context_holidays_get_for_kind :: proc(
	self: ^Context_Holidays,
	kind: opening_hours_syntax.Holiday_Kind,
) -> ^Compact_Calendar {
	return &self.public.compact_calendar if kind == .Public else &self.school.compact_calendar
}

// A calendar shared by reference count, as `Context_Holidays` holds them.
//
// Crosses threads: the count is atomic.
Shared_Compact_Calendar :: struct {
	using arc:        support.Arc,
	compact_calendar: Compact_Calendar, // Owned.
}

// Takes ownership of `calendar` and returns it with one strong reference, in
// memory from `allocator`; release with `support.arc_release`.
shared_compact_calendar_create :: proc(
	calendar: Compact_Calendar,
	allocator := context.allocator,
) -> ^Shared_Compact_Calendar {
	return support.arc_create(
		Shared_Compact_Calendar{compact_calendar = calendar},
		proc(self: ^Shared_Compact_Calendar) {compact_calendar_destroy(&self.compact_calendar)},
		allocator,
	)
}

// What the evaluation of an expression depends on besides the expression and
// the time.
//
// Holds strong references to its calendars; free with `context_destroy`.
Context :: struct {
	// The public and school holidays.
	holidays:                   Context_Holidays,
	// Holidays of which it is unknown whether they apply at the place, such as
	// regional holidays where only the country is known.
	holidays_unknown:           Context_Holidays,
	// The place of the expression, for its time zone and solar events.
	locale:                     No_Location,
	// When set, an interval longer than this counts as infinite, which bounds
	// the search for its end.
	approx_bound_interval_size: Maybe(opening_hours_syntax.Time_Delta),
}

// Empty holiday calendars, no location and no approximation. Returns memory
// from `allocator`; free with `context_destroy`.
context_default :: proc(allocator := context.allocator) -> Context {
	return {holidays = context_holidays_default(allocator), holidays_unknown = context_holidays_default(allocator)}
}

// Shares the calendars. Free the result with `context_destroy`.
context_clone :: proc(self: ^Context) -> Context {
	return {
		holidays = context_holidays_clone(&self.holidays),
		holidays_unknown = context_holidays_clone(&self.holidays_unknown),
		locale = self.locale,
		approx_bound_interval_size = self.approx_bound_interval_size,
	}
}

// Releases the calendars.
context_destroy :: proc(self: ^Context) {
	context_holidays_destroy(&self.holidays)
	context_holidays_destroy(&self.holidays_unknown)
	self^ = {}
}
