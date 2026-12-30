package mln_examples_common

// Registered showcases, one self-contained file per scene.

// Returns every registered showcase in gallery display order.
//
// Each probe is an owned box from `allocator`: free it with `probe_destroy`,
// then the list with `delete`.
@(private, require_results)
all_probes :: proc(allocator := context.allocator) -> []^Probe {
	probes := make([dynamic]^Probe, 0, 14, allocator)
	append(
		&probes,
		&new_clone(landmarks_probe_default(allocator), allocator).probe,
		&new_clone(live_location_probe_default(allocator), allocator).probe,
		&new_clone(global_atmosphere_probe_default(allocator), allocator).probe,
		&new_clone(aerial_video_probe_default(allocator), allocator).probe,
		&new_clone(forecast_probe_default(allocator), allocator).probe,
		&new_clone(weather_probe_default(allocator), allocator).probe,
		&new_clone(starfield_probe_default(allocator), allocator).probe,
		&new_clone(image_effects_probe_default(allocator), allocator).probe,
		&new_clone(true_width_probe_default(allocator), allocator).probe,
		&new_clone(street_names_probe_default(allocator), allocator).probe,
		&new_clone(open_now_probe_default(allocator), allocator).probe,
		&new_clone(city_flights_probe_default(allocator), allocator).probe,
		&new_clone(roof_gallery_probe_default(allocator), allocator).probe,
		&new_clone(heat_spread_probe_default(allocator), allocator).probe,
	)
	return probes[:]
}
