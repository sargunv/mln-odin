package mln_examples_common

// Showcase: "Open now" (`mln:plugins/opening_hours`).
//
// Real Amsterdam venues with authentic OpenStreetMap `opening_hours` rules.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"
import mln_engine "mln:engine"
import mln_opening_hours "mln:plugins/opening_hours"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

@(private = "file")
SOURCE_ID :: "lab-open-now-venues"
@(private = "file")
CIRCLE_LAYER :: "lab-open-now-circles"
@(private = "file")
LABEL_LAYER :: "lab-open-now-labels"

// Monday 2024-01-08 00:00:00 UTC (a normal non-holiday week).
@(private = "file")
MONDAY_MIDNIGHT_UNIX :: i64(1_704_672_000)

// A day's option value and its label. Constants.
@(private = "file")
Day_Option :: struct {
	value: string,
	label: string,
}

@(private = "file")
DAYS :: [7]Day_Option{{"0", "M"}, {"1", "T"}, {"2", "W"}, {"3", "T"}, {"4", "F"}, {"5", "S"}, {"6", "S"}}

@(private = "file")
DAY_NAMES :: [7]string{"Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"}

// Its strings are constants.
@(private = "file")
Venue :: struct {
	name:     string,
	category: string,
	hours:    string,
	lon:      f64,
	lat:      f64,
}

// Frozen OpenStreetMap-derived sample of real Amsterdam venues (`ODbL`).
@(private = "file", rodata)
venues := [?]Venue {
	{name = "Rijksmuseum", category = "Museum", hours = "Mo-Su 09:00-17:00", lon = 4.8852, lat = 52.3600},
	{
		name = "Van Gogh Museum",
		category = "Museum",
		hours = "Mo-Th,Sa-Su 09:00-18:00; Fr 09:00-21:00",
		lon = 4.8811,
		lat = 52.3584,
	},
	{name = "Anne Frank House", category = "Museum", hours = "Mo-Su 09:00-22:00", lon = 4.8840, lat = 52.3752},
	{name = "NEMO Science Museum", category = "Museum", hours = "Tu-Su 10:00-17:30", lon = 4.9123, lat = 52.3742},
	{name = "Eye Filmmuseum", category = "Cinema", hours = "Mo-Su 10:00-22:00", lon = 4.9009, lat = 52.3843},
	{
		name = "Winkel 43",
		category = "Café",
		hours = "Mo 07:00-01:00; Tu-Th 08:00-01:00; Fr 08:00-03:00; Sa 07:00-03:00; Su 10:00-01:00",
		lon = 4.8860,
		lat = 52.3795,
	},
	{
		name = "Café Hoppe",
		category = "Bar",
		hours = "Mo-Th 08:00-01:00; Fr-Sa 08:00-02:00; Su 09:00-01:00",
		lon = 4.8898,
		lat = 52.3688,
	},
	{
		name = "Bakkerij Wolf",
		category = "Bakery",
		hours = "Mo-Fr 07:30-16:00; Sa-Su 08:00-16:00",
		lon = 4.8856,
		lat = 52.3712,
	},
	{name = "Fort Negen", category = "Bakery", hours = "We-Su 08:00-17:00", lon = 4.8648, lat = 52.3708},
	{
		name = "Noordermarkt",
		category = "Market",
		hours = "Mo 09:00-14:00; Sa 09:00-16:00",
		lon = 4.8865,
		lat = 52.3792,
	},
	{name = "Albert Cuyp Market", category = "Market", hours = "Mo-Sa 09:00-17:00", lon = 4.8950, lat = 52.3558},
	{
		name = "Scheltema Books",
		category = "Bookshop",
		hours = "Mo-Sa 09:30-18:00; Th 09:30-21:00; Su 11:00-18:00",
		lon = 4.8925,
		lat = 52.3711,
	},
	{
		name = "Foodhallen",
		category = "Food hall",
		hours = "Su-Th 12:00-23:00; Fr-Sa 12:00-00:00",
		lon = 4.8680,
		lat = 52.3670,
	},
	{name = "Brouwerij 't IJ", category = "Brewery", hours = "Mo-Su 14:00-20:00", lon = 4.9264, lat = 52.3667},
	{name = "Paradiso", category = "Venue", hours = "Mo-Su 19:00-04:00", lon = 4.8839, lat = 52.3622},
	{name = "OLVG Apotheek", category = "Pharmacy", hours = "24/7", lon = 4.9209, lat = 52.3578},
}

// Make it with `open_now_probe_default`. It owns nothing, so it needs no
// destroy; the `destroy` slot of its vtable frees a box of it to `allocator`.
@(private)
Open_Now_Probe :: struct {
	probe:         Probe,
	// 0 = Monday .. 6 = Sunday.
	day_index:     u32,
	// Minutes past midnight, 0..=1425 in 15-minute steps.
	minute_of_day: u32,
	playing:       bool,
	elapsed_ms:    f64,
	allocator:     runtime.Allocator,
}

// `allocator` is only that of the box that may hold the result.
@(private, require_results)
open_now_probe_default :: proc(allocator := context.allocator) -> Open_Now_Probe {
	return {
		probe = {vtable = &open_now_probe_vtable},
		day_index = 2,
		minute_of_day = 14 * 60 + 30,
		playing = false,
		elapsed_ms = 0.0,
		allocator = allocator,
	}
}

@(private, require_results)
open_now_probe_unix_seconds :: proc(self: ^Open_Now_Probe) -> i64 {
	return MONDAY_MIDNIGHT_UNIX + i64(self.day_index) * 86_400 + i64(self.minute_of_day) * 60
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
open_now_probe_formatted_time :: proc(self: ^Open_Now_Probe, allocator := context.allocator) -> string {
	return fmt.aprintf("%02d:%02d", self.minute_of_day / 60, self.minute_of_day % 60, allocator = allocator)
}

// A constant.
@(private = "file", require_results)
open_now_probe_day_name :: proc(self: ^Open_Now_Probe) -> string {
	day_names := DAY_NAMES
	if int(self.day_index) >= len(day_names) {
		return "Monday"
	}
	return day_names[self.day_index]
}

// Returns memory from `allocator`; free it with `delete`.
@(private, require_results)
open_now_probe_source_json :: proc(allocator := context.allocator) -> string {
	object :: serde_json.json_object
	array :: serde_json.json_array
	context.allocator = context.temp_allocator // the tree that `to_string` writes

	features := make(serde_json.Array, 0, len(venues))
	for v, idx in venues {
		append(
			&features,
			object(
				{"type", "Feature"},
				{"id", u64(idx + 1)},
				{"geometry", object({"type", "Point"}, {"coordinates", array(v.lon, v.lat)})},
				{"properties", object({"name", v.name}, {"category", v.category}, {"opening_hours", v.hours})},
			),
		)
	}
	source := object({"type", "geojson"}, {"data", object({"type", "FeatureCollection"}, {"features", features})})
	return serde_json.to_string(source, allocator)
}

@(private = "file")
open_now_probe_attach :: proc(cx: ^Probe_Cx) {
	object :: serde_json.json_object
	array :: serde_json.json_array

	probe_cx_remove_layer(cx, LABEL_LAYER)
	probe_cx_remove_layer(cx, CIRCLE_LAYER)
	probe_cx_remove_source(cx, SOURCE_ID)

	probe_cx_add_source_json(cx, SOURCE_ID, open_now_probe_source_json(context.temp_allocator))

	// The trees live in temp memory, where nothing is destroyed, so they can
	// share `is_open`. The style's edits run with the caller's allocator.
	circles, labels: string
	{
		context.allocator = context.temp_allocator
		is_open := array(mln_opening_hours.IS_OPEN_NOW_EXPRESSION, array("get", "opening_hours"))
		circles = serde_json.to_string(
			object(
				{"id", CIRCLE_LAYER},
				{"type", "circle"},
				{"source", SOURCE_ID},
				{
					"paint",
					object(
						{"circle-radius", array("case", is_open, 8.5, 5.5)},
						{"circle-color", array("case", is_open, "#10b981", "#64748b")},
						{"circle-opacity", array("case", is_open, 0.95, 0.45)},
						{"circle-stroke-width", array("case", is_open, 2.2, 1.2)},
						{"circle-stroke-color", "#ffffff"},
					),
				},
			),
		)
		labels = serde_json.to_string(
			object(
				{"id", LABEL_LAYER},
				{"type", "symbol"},
				{"source", SOURCE_ID},
				{
					"layout",
					object(
						{"text-field", array("get", "name")},
						{"text-font", array("Noto Sans Regular")},
						{"text-size", array("case", is_open, u64(12), 10.5)},
						{"text-offset", array(u64(0), 1.35)},
						{"text-anchor", "top"},
						{"text-optional", true},
					),
				},
				{
					"paint",
					object(
						{"text-color", array("case", is_open, "#065f46", "#64748b")},
						{"text-opacity", array("case", is_open, 1.0, 0.55)},
						{"text-halo-color", "#ffffff"},
						{"text-halo-width", 1.6},
					),
				},
			),
		)
	}
	probe_cx_add_layer_json(cx, circles, nil)
	probe_cx_add_layer_json(cx, labels, nil)
}

@(private = "file")
open_now_probe_sync_clock :: proc(self: ^Open_Now_Probe, cx: ^Probe_Cx) {
	probe_cx_emit(cx, Lab_Effect_Set_Opening_Hours_Clock(open_now_probe_unix_seconds(self)))
}

@(private = "file", rodata)
open_now_probe_vtable := Probe_VTable {
	meta = open_now_probe_meta,
	controls = open_now_probe_controls,
	activate = open_now_probe_activate,
	on_style_loaded = open_now_probe_on_style_loaded,
	on_control = open_now_probe_on_control,
	on_tap = open_now_probe_on_tap,
	on_query_result = open_now_probe_on_query_result,
	needs_tick = open_now_probe_needs_tick,
	tick = open_now_probe_tick,
	deactivate = open_now_probe_deactivate,
	destroy = proc(self: ^Probe) {
		self := container_of(self, Open_Now_Probe, "probe")
		free(self, self.allocator)
	},
}

@(private = "file")
open_now_probe_meta :: proc(self: ^Probe) -> Probe_Meta {
	return {
		id = "open-now",
		title = "Open now",
		icon = "clock",
		description = "Cafés, markets, and museums in Amsterdam at any hour.",
		needs_tap = true,
		owns_style = false,
	}
}

@(private = "file")
open_now_probe_controls :: proc(self: ^Probe, _: ^Host_State, allocator: runtime.Allocator) -> []Control {
	self := container_of(self, Open_Now_Probe, "probe")
	time_ := open_now_probe_formatted_time(self, context.temp_allocator)
	status := fmt.tprintf(
		"Sampled OpenStreetMap hours · %s %s · %d places",
		open_now_probe_day_name(self),
		time_,
		len(venues),
	)
	days := make([dynamic]Segment_Option, 0, len(DAYS), allocator)
	for day in DAYS {
		append(&days, segment_option_make(day.value, day.label, allocator))
	}

	controls := make([dynamic]Control, 0, 4, allocator)
	append(
		&controls,
		control_segmented_compact("day", "Day", fmt.tprintf("%d", self.day_index), days[:], allocator),
		control_slider_display("time", "Local time", f64(self.minute_of_day), 0.0, 1425.0, 15.0, time_, allocator),
		control_play("play", "Play time-lapse", "Pause time-lapse", self.playing, allocator),
		control_stat("summary", status, allocator),
	)
	return controls[:]
}

@(private = "file")
open_now_probe_activate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Open_Now_Probe, "probe")
	open_now_probe_sync_clock(self, cx)
	open_now_probe_attach(cx)
	center, err := mln_style.lat_lng_make(52.3695, 4.8920)
	if err != nil {
		return
	}
	probe_cx_camera(
		cx,
		{
			mode = .Ease,
			camera = {center = center, zoom = 13.2, pitch = 0.0, bearing = 0.0},
			animation = mln_engine.Animation_Options{duration = 550 * time.Millisecond},
			phase = .None,
		},
	)
}

@(private = "file")
open_now_probe_on_style_loaded :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Open_Now_Probe, "probe")
	open_now_probe_sync_clock(self, cx)
	open_now_probe_attach(cx)
}

@(private = "file")
open_now_probe_on_control :: proc(self: ^Probe, id: string, value: Control_Value, cx: ^Probe_Cx) {
	self := container_of(self, Open_Now_Probe, "probe")
	switch id {
	case "day":
		v := value.(string) or_break
		if day, ok := support.parse_int(u32, v); ok {
			self.day_index = min(day, 6)
			open_now_probe_sync_clock(self, cx)
		}
	case "time":
		if v, ok := value.(f64); ok {
			self.minute_of_day = min(support.saturating_cast(u32, math.round(v / 15.0)) * 15, 1425)
			open_now_probe_sync_clock(self, cx)
		}
	case "play":
		#partial switch _ in value {
		case Control_Value_Trigger, bool:
			self.playing = !self.playing
			self.elapsed_ms = 0.0
		}
	}
}

@(private = "file")
open_now_probe_on_tap :: proc(self: ^Probe, tap: Tap_Event, cx: ^Probe_Cx) {
	allocator := cx.effects.allocator
	layers := make([dynamic]string, 0, 2, allocator)
	append(&layers, strings.clone(CIRCLE_LAYER, allocator), strings.clone(LABEL_LAYER, allocator))
	probe_cx_emit(cx, Lab_Effect_Query_Rendered_Features{screen = tap.screen, layers = layers})
}

@(private = "file")
open_now_probe_on_query_result :: proc(self: ^Probe, tap: Tap_Event, hits: []Query_Hit, cx: ^Probe_Cx) {
	self := container_of(self, Open_Now_Probe, "probe")
	allocator := self.allocator
	hit: ^Query_Hit
	for &h in hits {
		if h.layer == CIRCLE_LAYER || h.layer == LABEL_LAYER {
			hit = &h
			break
		}
	}
	if hit == nil {
		probe_cx_set_popup(cx, nil)
		return
	}
	title := query_hit_prop(hit, "name") or_else "Place"
	subtitle := query_hit_prop(hit, "category") or_else "Venue"
	hours := query_hit_prop(hit, "opening_hours") or_else "Unknown"
	time_ := open_now_probe_formatted_time(self, context.temp_allocator)
	checked_at := fmt.aprintf("%s %s", open_now_probe_day_name(self), time_, allocator = allocator)
	rows := make([dynamic]Map_Popup_Row, 0, 2, allocator)
	append(
		&rows,
		Map_Popup_Row{strings.clone("Hours", allocator), strings.clone(hours, allocator)},
		Map_Popup_Row{strings.clone("Checked at", allocator), checked_at},
	)
	probe_cx_set_popup(
		cx,
		Map_Popup {
			screen_x = tap.screen.x,
			screen_y = tap.screen.y,
			title = strings.clone(title, allocator),
			subtitle = strings.clone(subtitle, allocator),
			rows = rows,
			allocator = allocator,
		},
	)
}

@(private = "file")
open_now_probe_needs_tick :: proc(self: ^Probe) -> bool {
	return container_of(self, Open_Now_Probe, "probe").playing
}

@(private = "file")
open_now_probe_tick :: proc(self: ^Probe, dt_ms: f64, cx: ^Probe_Cx) -> bool {
	self := container_of(self, Open_Now_Probe, "probe")
	self.elapsed_ms += dt_ms
	if self.elapsed_ms >= 300.0 {
		self.elapsed_ms = 0.0
		self.minute_of_day += 15
		if self.minute_of_day >= 1440 {
			self.minute_of_day = 0
			self.day_index = (self.day_index + 1) % 7
		}
		open_now_probe_sync_clock(self, cx)
		return true
	}
	return false
}

@(private = "file")
open_now_probe_deactivate :: proc(self: ^Probe, cx: ^Probe_Cx) {
	self := container_of(self, Open_Now_Probe, "probe")
	self.playing = false
	probe_cx_remove_layer(cx, LABEL_LAYER)
	probe_cx_remove_layer(cx, CIRCLE_LAYER)
	probe_cx_remove_source(cx, SOURCE_ID)
}
