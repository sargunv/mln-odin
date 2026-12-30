#+test
#+private file
package mln_examples_common

// The footprints of the aerial video, and the JSON that demos write.

import "core:testing"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The bits are those of the oracle, built with optimizations.
@(test)
port__app__demos__aerial_video__footprint_coords_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		mode:       string,
		position_s: f64,
		want:       [4][2]u64,
	}
	cases := []Case {
		{
			"oblique",
			0.0,
			{
				{0xc05ea113cde00000, 0x4042c7f82fcd048a},
				{0xc05ea0f537e00000, 0x4042c8499bf072de},
				{0xc05ea0d802000000, 0x4042c80db8b09fe2},
				{0xc05ea0e241800000, 0x4042c7edc38c24ce},
			},
		},
		{
			"sweep",
			0.0,
			{
				{0xc05ea100a3ab1436, 0x4042c7f02ff8107a},
				{0xc05ea0f8f8441c4d, 0x4042c83067400a53},
				{0xc05ea0db94c198f1, 0x4042c828a3b94b5d},
				{0xc05ea0e0844f368b, 0x4042c7e7edac0691},
			},
		},
		{
			"sweep",
			1.3,
			{
				{0xc05ea0f3f4ba96d6, 0x4042c812eeb9e187},
				{0xc05ea0eb16b705c0, 0x4042c852c27aba31},
				{0xc05ea0cddbaffc6c, 0x4042c8499e260594},
				{0xc05ea0d40087fa49, 0x4042c8092ac7d18b},
			},
		},
		{
			"sweep",
			7.77,
			{
				{0xc05ea0f333e4b1f4, 0x4042c7dad617c8d3},
				{0xc05ea0d543006211, 0x4042c807c3337284},
				{0xc05ea0c04f614186, 0x4042c7e62e1aba3d},
				{0xc05ea0dc37de8c29, 0x4042c7b65061a1cb},
			},
		},
		{
			"sweep",
			12.6,
			{
				{0xc05ea120611532a9, 0x4042c83253d2e3e7},
				{0xc05ea103f37672eb, 0x4042c861a8c180f8},
				{0xc05ea0eded567849, 0x4042c841d912b1c9},
				{0xc05ea1083a97e433, 0x4042c80fbf687888},
			},
		},
	}
	for c in cases {
		coords := footprint_coords(c.mode, c.position_s)
		for p, i in coords {
			got := [2]u64{transmute(u64)p[0], transmute(u64)p[1]}
			testing.expectf(
				t,
				got == c.want[i],
				"%s at %v, corner %d: %x, want %x",
				c.mode,
				c.position_s,
				i,
				got,
				c.want[i],
			)
		}
	}
}

// The demos free what they own, and the JSON that they write
// without the app's readers is JSON.
@(test)
port__app__demos__demos_write_json_and_free_what_they_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_json :: proc(t: ^testing.T, text: string, loc := #caller_location) {
		_, err := serde_json.from_str(text, context.temp_allocator)
		testing.expectf(t, err == nil, "not JSON: %s", text, loc = loc)
	}

	video := aerial_video_default()
	expect_json(t, aerial_video_video_source_json(&video, context.temp_allocator))
	expect_json(t, aerial_video_video_layer_json(&video, context.temp_allocator))
	expect_json(t, aerial_video_outline_source_json(&video, context.temp_allocator))
	expect_json(t, aerial_video_outline_layer_json(&video, context.temp_allocator))

	atmosphere := global_atmosphere_default()
	specs := global_atmosphere_validation_specs(&atmosphere, context.temp_allocator)
	testing.expect_value(t, len(specs), 3)
	for spec in specs {
		expect_json(t, spec.source_json)
		expect_json(t, spec.layer_json)
	}

	location := LIVE_LOCATION_DEFAULT
	expect_json(t, live_location_puck_layer_json(&location, context.temp_allocator))

	forecast := forecast_make()
	defer forecast_destroy(&forecast)
	expect_json(t, forecast_build_style_json(context.temp_allocator))
}
