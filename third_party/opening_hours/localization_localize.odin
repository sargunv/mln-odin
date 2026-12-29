package mln_third_party_opening_hours

import "core:time/datetime"

import opening_hours_syntax "mln:third_party/opening_hours_syntax"

// The absence of a location: local times are taken as they are, and solar
// events are at fixed times.
No_Location :: struct {}

// The local time of `dt`, which is `dt` itself.
no_location_naive :: proc(self: No_Location, dt: datetime.DateTime) -> datetime.DateTime {
	return dt
}

// The instant of the local time `naive`, which is `naive` itself.
no_location_datetime :: proc(self: No_Location, naive: datetime.DateTime) -> datetime.DateTime {
	return naive
}

// The time of a solar event on `date`. Without coordinates it is fixed: dawn
// 06:00, sunrise 07:00, sunset 19:00 and dusk 20:00.
no_location_event_time :: proc(
	self: No_Location,
	date: datetime.Date,
	event: opening_hours_syntax.Time_Event,
) -> datetime.Time {
	switch event {
	case .Dawn:
		return {hour = 6}
	case .Sunrise:
		return {hour = 7}
	case .Sunset:
		return {hour = 19}
	case .Dusk:
		return {hour = 20}
	}
	return {}
}
