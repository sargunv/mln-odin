#+test
#+private file
package mln_plugins_particles

// The `port__*` tests compare this file, schema.odin and travel.odin with the
// oracle's values (testdata/README.md).

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import "mln:support/testkit"

// Smooth linear prefix weight in `[0, 1]` for slot `rank` when `goal` of
// `count` slots should show. Matches `particle_prefix` in the shaders.
@(require_results)
particle_prefix :: proc(goal, rank, count: f32) -> f32 {
	ramp := support.max_num(0.125 * count, 1.0)
	near := support.clamp_nan((goal - rank - 0.5) / ramp + 0.5, 0.0, 1.0)
	return near * support.clamp_nan(2.0 * goal / ramp, 0.0, 1.0)
}

@(test)
camera__tests__viewport_density_scales_with_area_and_caps_cleanly :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, target_count_for_viewport(0.0, 800.0, 600.0, 900.0), 0.0)
	testing.expect_value(t, target_count_for_viewport(-5.0, 800.0, 600.0, 900.0), 0.0)
	// 200x200 at cam_dist=300: frustum_share = 0.16 * (40_000 / 90_000) = 0.07111...
	// visible = 5 * 4 = 20 -> volume count = 20 / 0.07111... = 281.25.
	testkit.expect_abs_diff_eq(t, target_count_for_viewport(5.0, 200.0, 200.0, 300.0), 281.25, epsilon = 1e-2)
	testing.expect_value(t, target_count_for_viewport(1_000_000.0, 3840.0, 2160.0, 3240.0), MAX_OCTAVE_COUNT)
}

@(test)
camera__tests__quantized_instance_count_stays_stable_within_power_of_two_bands :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, quantized_instance_count(0.0), 0)
	testing.expect_value(t, quantized_instance_count(1.0), 2 * MIN_OCTAVE_CAPACITY)
	testing.expect_value(t, quantized_instance_count(10.0), 2 * MIN_OCTAVE_CAPACITY)
	testing.expect_value(t, quantized_instance_count(100.0), 2 * 128)
	testing.expect_value(t, quantized_instance_count(110.0), 2 * 128)

	for count in ([?]f32{16.0, 100.0, 500.0, 4000.0}) {
		per_octave := quantized_instance_count(count) / 2
		sum: f32
		for i in 0 ..< per_octave {
			sum += particle_prefix(count, f32(i), count)
		}
		testkit.expect_abs_diff_eq(t, sum, count, epsilon = 1.0)
		testing.expect_value(t, particle_prefix(count, f32(per_octave), count), 0.0)
	}
}

@(test)
camera__tests__volume_lattice_crossfades_without_jumps_at_integer_zooms :: proc(t: ^testing.T) {
	testkit.begin(t)
	eye := [3]f64{0.5, 0.5, 500.0}
	m_per_world := f64(40_075_016.0)
	box_px := f64(1024.0)
	for z_int in ([?]f64{8.0, 9.0, 14.0, 15.0}) {
		before := volume_lattice(z_int - 1e-5, eye, m_per_world, box_px, 0.0, 0.5)
		after := volume_lattice(z_int + 1e-5, eye, m_per_world, box_px, 0.0, 0.5)
		testkit.expect_abs_diff_eq(t, before.weights[0] + before.weights[1], 1.0, epsilon = 1e-5)
		testkit.expect_abs_diff_eq(t, after.weights[0] + after.weights[1], 1.0, epsilon = 1e-5)
		if before.weights[0] > 0.9 {
			testing.expect(t, after.weights[0] > 0.9)
			for k in 0 ..< 4 {
				testkit.expect_abs_diff_eq(t, before.pool0[k], after.pool0[k], epsilon = 1e-3)
			}
		} else {
			testing.expect(t, after.weights[1] > 0.9)
			for k in 0 ..< 4 {
				testkit.expect_abs_diff_eq(t, before.pool1[k], after.pool1[k], epsilon = 1e-3)
			}
		}
	}
}

@(test)
camera__tests__volume_lattice_phase_advances_proportionally_to_pan :: proc(t: ^testing.T) {
	testkit.begin(t)
	m_per_world := f64(40_075_016.0)
	box_px := f64(1024.0)
	z := f64(12.0)
	box_world := box_px / (TILE_SIZE * math.pow(f64(2.0), z))
	a := volume_lattice(z, {0.5, 0.5, 100.0}, m_per_world, box_px, 0.0, 0.0)
	b := volume_lattice(z, {0.5 + 0.25 * box_world, 0.5, 100.0}, m_per_world, box_px, 0.0, 0.0)
	delta := support.rem_euclid(b.pool0[0] - a.pool0[0], 1.0)
	testkit.expect_abs_diff_eq(t, delta, 0.25, epsilon = 1e-5)
}

// ---- Differential tests against the crate (testdata/README.md).

@(test)
port__schema__properties_and_blends_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "property", proc(b: ^strings.Builder, input: []string) {
		property := overlay_properties[parse_int(input[0])]
		fmt.sbprintf(
			b,
			"%s %v %v %v \"%s\" %v ",
			property.name,
			property.scope,
			property.data_driven,
			property.paint_lays_out,
			property.attribute_name,
			property.transitions,
		)
		#partial switch value in property.default {
		case mln_plugin.Property_Default_Float:
			strings.write_string(b, "float")
			write_floats(b, f32(value))
		case mln_plugin.Color:
			strings.write_string(b, "color")
			write_floats(b, value.r, value.g, value.b, value.a)
		case mln_plugin.Property_Default_Rotation_Degrees:
			strings.write_string(b, "rotation")
			write_floats(b, f32(value))
		case string:
			fmt.sbprintf(b, "string \"%s\"", value)
		case mln_plugin.Property_Default_Enum:
			names := strings.join(value.variants, ",", context.temp_allocator)
			fmt.sbprintf(b, "enum %d %s", value.default_index, names)
		}
	})
	replay(t, "blend", proc(b: ^strings.Builder, input: []string) {
		index, ok := strconv.parse_u64_of_base(input[0], 10)
		assert(ok, input[0])
		strings.write_string(b, blend_name(layer_blend_from_index(u32(index))))
	})
}

@(test)
port__schema__props_and_rates_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "props", proc(b: ^strings.Builder, input: []string) {
		layer := Fake_Layer {
			evaluated_layer_backend = {vtable = &fake_layer_vtable},
			color = input[16],
			blend = input[17],
		}
		copy(layer.floats[:], input[:16])
		evaluated := &layer.evaluated_layer_backend
		props := overlay_props_read(evaluated)
		rates := rates_make(&props)
		fmt.sbprintf(b, "%v %v", overlay_is_visible(evaluated), overlay_has_motion(evaluated))
		write_floats(b, props.density, props.color.r, props.color.g, props.color.b, props.color.a, props.opacity)
		fmt.sbprintf(b, " %s", blend_name(props.layer_blend))
		write_floats(
			b,
			props.size,
			props.blur,
			props.direction_deg,
			props.elevation_deg,
			props.spread_deg,
			props.speed,
			props.stretch,
			props.turbulence,
			props.spin_deg_s,
			props.seed,
		)
		if secs, fixed := props.fixed_time_s.?; fixed {
			write_floats(b, secs)
		} else {
			strings.write_string(b, " -")
		}
		write_rates(b, rates)
	})
}

@(test)
port__camera__counts_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "density", proc(b: ^strings.Builder, input: []string) {
		size := parse_doubles(input[1:], 3)
		write_floats(b, target_count_for_viewport(parse_f32(input[0]), size[0], size[1], size[2]))
	})
	replay(t, "quantized", proc(b: ^strings.Builder, input: []string) {
		fmt.sbprintf(b, "%d", quantized_instance_count(parse_f32(input[0])))
	})
}

@(test)
port__camera__lattices_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "lattice", proc(b: ^strings.Builder, input: []string) {
		v := parse_doubles(input, 8)
		write_lattice(b, volume_lattice(v[0], {v[1], v[2], v[3]}, v[4], v[5], v[6], v[7]))
	})
}

@(test)
port__camera__camera_states_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(
		t,
		"camera",
		proc(b: ^strings.Builder, input: []string) {
			view := parse_doubles(input, 4)
			camera := Fake_Camera {
				view_backend = {vtable = &fake_view_vtable},
				frame_backend = {vtable = &fake_frame_vtable},
				view = {
					// The size a layer must not read: the frame's counts.
					width                     = 7,
					height                    = 9,
					zoom                      = view[0],
					angle_rad                 = view[1],
					pitch_rad                 = view[2],
					camera_to_center_distance = view[3],
					integer_zoom              = u8(parse_int(input[4])),
					world_wraps               = input[5] == "true",
					center                    = {12.0, 34.0},
				},
				frame = {
					width = u32(parse_int(input[6])),
					height = u32(parse_int(input[7])),
					pixel_ratio = parse_f32(input[8]),
					has_ground = input[9] == "true",
				},
				eye = parse_doubles(input[10:], 3),
				has_center = input[13] != "-",
				height_m = parse_f64(input[15]),
			}
			if camera.has_center {
				camera.center = parse_doubles(input[13:], 2)
			}
			for &value, i in camera.matrix_ {
				value = parse_f32(input[16 + i])
			}
			basis, lattice := overlay_camera_state(&camera.frame_backend)
			id := basis.center_tile
			fmt.sbprintf(b, "%d %d %d %d %d", id.wrap, id.overscaled_z, id.canonical_z, id.canonical_x, id.canonical_y)
			write_floats(b, ..basis.c[:])
			write_floats(b, ..basis.x[:])
			write_floats(b, ..basis.y[:])
			write_floats(b, ..basis.z[:])
			write_floats(b, ..basis.anchor_geo[:])
			write_floats(b, basis.m_per_px, basis.ground_clip_z)
			write_lattice(b, lattice)
		},
	)
}

@(test)
port__travel__rates_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "rates", proc(b: ^strings.Builder, input: []string) {
		props := Overlay_Props {
			direction_deg = parse_f32(input[0]),
			elevation_deg = parse_f32(input[1]),
			spread_deg    = parse_f32(input[2]),
			speed         = 80.0,
		}
		write_rates(b, rates_make(&props))
	})
}

@(test)
port__travel__totals_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay(t, "scatter", proc(b: ^strings.Builder, input: []string) {
		write_doubles(b, scatter_share(parse_f64(input[0])))
	})
	travel: Travel
	context.user_ptr = &travel
	replay(t, "travel", proc(b: ^strings.Builder, input: []string) {
		travel := (^Travel)(context.user_ptr)
		if input[0] == "true" {
			travel^ = {}
		}
		rates := Rates{parse_doubles(input[1:], 3), parse_f64(input[4]), parse_f64(input[5])}
		fixed_s: Maybe(f32)
		if input[6] != "-" {
			fixed_s = parse_f32(input[6])
		}
		elapsed_ns: Maybe(i64)
		if input[7] != "-" {
			elapsed_ns = i64(parse_int(input[7]))
		}
		totals := travel_advance(travel, rates, sim_time_make(fixed_s, elapsed_ns), parse_f64(input[8]))
		write_rates(b, totals.rates)
		write_doubles(b, ..totals.axis_box[:])
		write_doubles(b, totals.scatter_box, totals.spin_turns, totals.spin_settle, totals.wander_s)
	})
}

// Checks each `<kind> <inputs> = <outputs>` line of the golden: `compute`
// writes the outputs of its inputs.
replay :: proc(t: ^testing.T, kind: string, compute: proc(b: ^strings.Builder, input: []string)) {
	path := testkit.package_file("testdata/model.txt")
	golden, err := os.read_entire_file(path, context.allocator)
	defer delete(golden)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return
	}
	text := string(golden)
	ran := 0
	for line in strings.split_lines_iterator(&text) {
		free_all(context.temp_allocator)
		if !strings.has_prefix(line, kind) || line[len(kind)] != ' ' {
			continue
		}
		ran += 1
		inputs, _, rust := strings.partition(line[len(kind):], " = ")
		b := strings.builder_make(context.temp_allocator)
		compute(&b, strings.fields(inputs, context.temp_allocator))
		odin_ := strings.trim_prefix(strings.to_string(b), " ")
		testing.expectf(
			t,
			testkit.golden_text(odin_, rust),
			"%s%s:\n  Rust: %s\n  Odin: %s",
			kind,
			inputs,
			rust,
			odin_,
		)
	}
	testing.expectf(t, ran > 10, "%d lines of %s", ran, kind)
}

parse_int :: proc(s: string) -> int {
	value, ok := strconv.parse_int(s, 10)
	assert(ok, s)
	return value
}

parse_f32 :: proc(s: string) -> f32 {
	bits_, ok := strconv.parse_u64_of_base(s, 16)
	assert(ok || s == "nan", s)
	return transmute(f32)(u32(bits_) if ok else 0x7fc0_0000)
}

parse_f64 :: proc(s: string) -> f64 {
	bits_, ok := strconv.parse_u64_of_base(s, 16)
	assert(ok || s == "nan", s)
	return transmute(f64)(bits_ if ok else 0x7ff8_0000_0000_0000)
}

parse_doubles :: proc(words: []string, $N: int) -> (values: [N]f64) {
	for &value, i in values {
		value = parse_f64(words[i])
	}
	return values
}

write_floats :: proc(b: ^strings.Builder, values: ..f32) {
	for value in values {
		if value != value {
			strings.write_string(b, " nan")
		} else {
			fmt.sbprintf(b, " %08x", transmute(u32)value)
		}
	}
}

write_doubles :: proc(b: ^strings.Builder, values: ..f64) {
	for value in values {
		if value != value {
			strings.write_string(b, " nan")
		} else {
			fmt.sbprintf(b, " %016x", transmute(u64)value)
		}
	}
}

write_rates :: proc(b: ^strings.Builder, rates: Rates) {
	write_doubles(b, rates.axis_px_s[0], rates.axis_px_s[1], rates.axis_px_s[2])
	write_doubles(b, rates.scatter_px_s, rates.spin_turns_s)
}

write_lattice :: proc(b: ^strings.Builder, lattice: Volume_Lattice) {
	lattice := lattice
	write_floats(b, ..lattice.eye[:])
	write_floats(b, ..lattice.pool0[:])
	write_floats(b, ..lattice.pool1[:])
	write_floats(b, ..lattice.weights[:])
}

// The blend's name in testdata.
blend_name :: proc(blend: mln_plugin.Layer_Blend) -> string {
	name, _ := strings.remove_all(fmt.tprint(blend), "_", context.temp_allocator)
	return name
}

// An evaluated layer whose getters answer only for the slots of their type,
// with the golden's words, `-` being an error.
Fake_Layer :: struct {
	evaluated_layer_backend: mln_plugin.Evaluated_Layer,
	floats:                  [16]string,
	color:                   string,
	blend:                   string,
}

@(rodata)
fake_layer_vtable := mln_plugin.Evaluated_Layer_VTable {
	paint_f32 = proc(backend: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: f32, err: mln_plugin.Error) {
		self := container_of(backend, Fake_Layer, "evaluated_layer_backend")
		if slot == SLOT_DIRECTION || self.floats[slot] == "-" {
			return 0, mln_plugin.error_unsupported("no value")
		}
		return parse_f32(self.floats[slot]), nil
	},
	paint_color = proc(
		backend: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: mln_plugin.Color,
		err: mln_plugin.Error,
	) {
		self := container_of(backend, Fake_Layer, "evaluated_layer_backend")
		if slot != SLOT_COLOR || self.color == "-" {
			return {}, mln_plugin.error_unsupported("no value")
		}
		words := strings.split(self.color, ",", context.temp_allocator)
		return {parse_f32(words[0]), parse_f32(words[1]), parse_f32(words[2]), parse_f32(words[3])}, nil
	},
	paint_rotation_degrees = proc(
		backend: ^mln_plugin.Evaluated_Layer,
		slot: u32,
	) -> (
		value: f32,
		err: mln_plugin.Error,
	) {
		self := container_of(backend, Fake_Layer, "evaluated_layer_backend")
		if slot != SLOT_DIRECTION || self.floats[slot] == "-" {
			return 0, mln_plugin.error_unsupported("no value")
		}
		return parse_f32(self.floats[slot]), nil
	},
	paint_enum = proc(backend: ^mln_plugin.Evaluated_Layer, slot: u32) -> (value: u32, err: mln_plugin.Error) {
		self := container_of(backend, Fake_Layer, "evaluated_layer_backend")
		if slot != SLOT_LAYER_BLEND || self.blend == "-" {
			return 0, mln_plugin.error_unsupported("no value")
		}
		return u32(parse_int(self.blend)), nil
	},
}

// A frame and its view, with the golden's numbers.
Fake_Camera :: struct {
	view_backend:  mln_plugin.View,
	frame_backend: mln_plugin.Frame,
	view:          mln_plugin.View_Info,
	frame:         mln_plugin.Frame_Info,
	eye:           [3]f64,
	has_center:    bool, // Else the view can't project its center.
	center:        [2]f64,
	height_m:      f64,
	matrix_:       [16]f32,
}

@(rodata)
fake_view_vtable := mln_plugin.View_VTable {
	info = proc(backend: ^mln_plugin.View) -> mln_plugin.View_Info {
		return container_of(backend, Fake_Camera, "view_backend").view
	},
	eye_world = proc(backend: ^mln_plugin.View) -> [3]f64 {
		return container_of(backend, Fake_Camera, "view_backend").eye
	},
	world_from_lat_lng = proc(
		backend: ^mln_plugin.View,
		lat_lng: mln_plugin.Lat_Lng,
	) -> (
		x: f64,
		y: f64,
		err: mln_plugin.Error,
	) {
		self := container_of(backend, Fake_Camera, "view_backend")
		assert(lat_lng == self.view.center)
		if !self.has_center {
			return 0, 0, mln_plugin.error_unsupported("no value")
		}
		return self.center.x, self.center.y, nil
	},
	height_meters_per_world_unit = proc(backend: ^mln_plugin.View) -> f64 {
		return container_of(backend, Fake_Camera, "view_backend").height_m
	},
}

@(rodata)
fake_frame_vtable := mln_plugin.Frame_VTable {
	info = proc(backend: ^mln_plugin.Frame) -> mln_plugin.Frame_Info {
		return container_of(backend, Fake_Camera, "frame_backend").frame
	},
	view = proc(backend: ^mln_plugin.Frame) -> ^mln_plugin.View {
		return &container_of(backend, Fake_Camera, "frame_backend").view_backend
	},
	// The matrix, or a zero one unless asked from the eye without volume depth.
	camera_relative_projection = proc(
		backend: ^mln_plugin.Frame,
		origin_world: [3]f64,
		volume_depth: bool,
	) -> [16]f32 {
		self := container_of(backend, Fake_Camera, "frame_backend")
		same := transmute([3]u64)origin_world == transmute([3]u64)self.eye
		return self.matrix_ if same && !volume_depth else {}
	},
}
