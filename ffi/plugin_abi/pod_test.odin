#+test
#+private file
package mln_ffi_plugin_abi

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// A fixed C string reads back what was written, and one that fills its
// field without a NUL, which the header doesn't allow, is an error.
@(test)
pod__tests__a_fixed_c_string_ends_in_a_nul_within_its_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [32]u8
	if !testing.expect_value(t, write_fixed_cstr(buf[:], 0, 32, "rgba8unorm"), nil) do return
	text, err := read_fixed_cstr(buf[:], 0, 32)
	defer delete(text)
	if !testing.expect_value(t, err, nil) do return
	testing.expect_value(t, text, "rgba8unorm")
	too_long := strings.repeat("a", 32)
	defer delete(too_long)
	testing.expect(t, write_fixed_cstr(buf[:], 0, 32, too_long) != nil)
	unterminated := [32]u8 {
		0 ..< 32 = 'a',
	}
	unterminated_text, unterminated_err := read_fixed_cstr(unterminated[:], 0, 32)
	defer delete(unterminated_text)
	testing.expect(t, unterminated_err != nil)
}

// A lending of a WebGPU pass whose strings are literals (never destroyed).
web_gpu_lending :: proc() -> Lend_Parameters_Pod {
	return {
		after_gpu = 6,
		frame = {zoom = 12.5, projection_matrix = {3 = {0, 0, 7, 0}}, width = 640, globe = true},
		stage = Lend_Stage_Pod_Pass {
			layer_depth = 0.125,
			pass = Web_Gpu_Pass_Pod {
				device = 12,
				encoder = 13,
				sample_count = 4,
				color_format = "bgra8unorm",
				depth_stencil_format = "depth24plus",
			},
		},
	}
}

// The codecs' fixed offsets are those of the header's structs, as c_abi_gen
// mirrors them.
@(test)
port__pod__bytes_are_the_headers_structs :: proc(t: ^testing.T) {
	testkit.begin(t)
	eval := Evaluation_Result_Pod {
		passes = 3,
		solid_color = [4]f32{1, 2, 3, 4},
		drapes_by_zoom = true,
		repaint_after_ns = u64(5),
		blend = .Screen,
		casts_shadow = true,
		placement = Placement_Params_Pod {
			overlap = .Cooperative,
			translate_y = -2,
			translate_anchor = .Viewport,
			box_scale = 1.5,
			rotate_with_map = true,
		},
	}
	eval_bytes := evaluation_result_pod_to_bytes(&eval)
	testing.expect_value(
		t,
		transmute(mln_plugin_evaluation_result)eval_bytes,
		mln_plugin_evaluation_result {
			size = 80,
			passes = 3,
			repaint_after_ns = 5,
			solid_color_r = 1,
			solid_color_g = 2,
			solid_color_b = 3,
			solid_color_a = 4,
			has_solid_color = 1,
			drapes_by_zoom = 1,
			has_repaint_after = 1,
			blend = u8(mln_plugin_layer_blend.SCREEN),
			has_placement = 1,
			casts_shadow = 1,
			placement = {
				size = 32,
				overlap = .COOPERATIVE,
				translate_y = -2,
				translate_anchor = .VIEWPORT,
				box_scale = 1.5,
				rotate_with_map = 1,
			},
		},
	)

	lending := web_gpu_lending()
	lending_bytes, err := lend_parameters_pod_to_bytes(&lending)
	if !testing.expect_value(t, err, nil) do return
	raw := transmute(mln_plugin_lend_parameters)lending_bytes
	testing.expect_value(t, raw.size, 328)
	testing.expect_value(t, raw.at, mln_plugin_lend_at.PASS)
	testing.expect_value(t, raw.after_gpu, 6)
	testing.expect_value(t, raw.frame.zoom, 12.5)
	testing.expect_value(t, raw.frame.projection_matrix[14], 7)
	testing.expect_value(t, raw.frame.width, 640)
	testing.expect_value(t, raw.frame.globe, 1)
	testing.expect_value(t, raw.data.pass.backend, mln_render_backend.WEB_GPU)
	testing.expect_value(t, raw.data.pass.layer_depth, 0.125)
	web_gpu := raw.data.pass.pass.web_gpu
	testing.expect_value(t, web_gpu.device, 12)
	testing.expect_value(t, web_gpu.encoder, 13)
	testing.expect_value(t, web_gpu.sample_count, 4)
	testing.expect_value(t, string(web_gpu.color_format[:11]), "bgra8unorm\x00")
	testing.expect_value(t, string(web_gpu.depth_stencil_format[:12]), "depth24plus\x00")
}

// The strings of a WebGPU pass are owned: a clone has its own, and a pass whose
// second string is malformed leaks no first one.
@(test)
port__pod__web_gpu_pass_strings_are_owned :: proc(t: ^testing.T) {
	testkit.begin(t)
	lending := web_gpu_lending()
	copy_ := lend_parameters_pod_clone(&lending)
	testing.expect(t, lend_parameters_pod_equal(&copy_, &lending))
	stage := &copy_.stage.(Lend_Stage_Pod_Pass)
	pass := &stage.pass.(Web_Gpu_Pass_Pod)
	lent := &lending.stage.(Lend_Stage_Pod_Pass)
	lent_pass := &lent.pass.(Web_Gpu_Pass_Pod)
	testing.expect(t, lend_pass_pod_equal(&stage.pass, &lent.pass) && web_gpu_pass_pod_equal(pass, lent_pass))
	pass.device = 99
	testing.expect(t, !lend_pass_pod_equal(&stage.pass, &lent.pass) && !web_gpu_pass_pod_equal(pass, lent_pass))
	testing.expect(t, !lend_parameters_pod_equal(&copy_, &lending))
	lend_parameters_pod_destroy(&copy_)
	lend_parameters_pod_destroy(&copy_)

	bytes_, to_err := lend_parameters_pod_to_bytes(&lending)
	if !testing.expect_value(t, to_err, nil) do return
	slice.fill(bytes_[240 + 48:][:32], 'a')
	_, from_err := lend_parameters_pod_from_bytes(bytes_[:])
	testing.expect_value(t, from_err, Abi_Error_Invalid_Value("fixed C string without a NUL"))
}

// Bad input is an error, not a crash: every short length and unknown tag.
@(test)
port__pod__malformed_input_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	lending := web_gpu_lending()
	bytes_, to_err := lend_parameters_pod_to_bytes(&lending)
	if !testing.expect_value(t, to_err, nil) do return
	for length in 0 ..< len(bytes_) {
		_, err := lend_parameters_pod_from_bytes(bytes_[:length])
		testing.expect_value(
			t,
			err,
			Abi_Error_Invalid_Pod_Length{expected = LEND_PARAMETERS_POD_BYTE_SIZE, actual = length},
		)
	}
	bytes_[1] = 0xff
	_, size_err := lend_parameters_pod_from_bytes(bytes_[:])
	testing.expect_value(t, size_err, Abi_Error_Invalid_Pod_Length{expected = 0xff48, actual = 328})

	// A request of one `u64` is read from exactly eight bytes, and a box scale
	// of 0 is 1.
	nine: [9]u8
	_, req_err := layer_hit_req_pod_from_bytes(nine[:])
	testing.expect_value(t, req_err, Abi_Error_Invalid_Pod_Length{expected = 8, actual = 9})
	zeros: [PLACEMENT_PARAMS_POD_BYTE_SIZE]u8
	placement, placement_err := placement_params_pod_from_bytes(zeros[:])
	testing.expect_value(t, placement_err, nil)
	testing.expect_value(t, placement, PLACEMENT_PARAMS_POD_DEFAULT)
	zeros[4] = 3
	_, overlap_err := placement_params_pod_from_bytes(zeros[:])
	testing.expect_value(t, overlap_err, Abi_Error_Invalid_Value("unknown overlap mode"))
	zero: [4]u8
	_, end_err := gpu_end_pod_from_bytes(zero[:])
	testing.expect_value(t, end_err, Abi_Error_Invalid_Value("unknown mln_plugin_gpu_end value"))
}

// A fixed C string replaces all of its field and nothing else, and its text
// holds no NUL, not even a first one.
@(test)
port__pod__a_fixed_c_string_fills_its_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := [8]u8 {
		0 ..< 8 = 'x',
	}
	testing.expect_value(t, write_fixed_cstr(buf[:], 1, 6, "ab"), nil)
	testing.expect_value(t, string(buf[:]), "xab\x00\x00\x00\x00x")
	testing.expect_value(t, write_fixed_cstr(buf[:], 1, 6, "abcde"), nil)
	testing.expect_value(t, string(buf[:]), "xabcde\x00x")
	for text in ([]string{"abcdef", "\x00", "a\x00"}) {
		err := write_fixed_cstr(buf[:], 1, 6, text)
		testing.expect_value(t, err, Abi_Error_Invalid_Value("fixed C string exceeds capacity or contains NUL"))
	}
	testing.expect_value(t, string(buf[:]), "xabcde\x00x")
	buf[2] = 0xff
	_, err := read_fixed_cstr(buf[:], 1, 6)
	testing.expect_value(t, err, Abi_Error_Invalid_Value("invalid UTF-8 in fixed C string"))
}

// A message that is itself an array or a `Maybe` of this package's types.
@(test)
port__lib__vec_and_option_messages_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := make([dynamic]Wire_Point_I16)
	defer delete(points)
	append(&points, Wire_Point_I16{x = 1, y = -1}, Wire_Point_I16{x = 2, y = 0})
	point_bytes, points_err := encode_wire(&points)
	defer delete(point_bytes)
	testing.expect_value(t, points_err, nil)
	testing.expect(t, slice.equal(point_bytes[:], []u8{2, 2, 1, 4, 0}))
	read_points, read_points_err := decode_wire([dynamic]Wire_Point_I16, point_bytes[:])
	defer delete(read_points)
	testing.expect_value(t, read_points_err, nil)
	testing.expect(t, slice.equal(read_points[:], points[:]))

	names := make([dynamic]string)
	defer delete(names)
	append(&names, "a", "bc")
	bytes_, encode_err := encode_wire(&names)
	defer delete(bytes_)
	testing.expect_value(t, encode_err, nil)
	testing.expect(t, slice.equal(bytes_[:], []u8{2, 1, 'a', 2, 'b', 'c'}))
	// Every truncation is an error, and leaves the strings it read to free.
	for length in 0 ..= len(bytes_) {
		decoded, err := decode_wire([dynamic]string, bytes_[:length])
		defer {
			for name in decoded {
				delete(name)
			}
			delete(decoded)
		}
		if length < len(bytes_) {
			testing.expect(t, err != nil)
			continue
		}
		testing.expect_value(t, err, nil)
		testing.expect(t, slice.equal(decoded[:], names[:]))
	}

	info := Maybe(Wire_Shared_Target_Info)(Wire_Shared_Target_Info{width = 300, height = 2})
	info_bytes, info_err := encode_wire(&info)
	defer delete(info_bytes)
	testing.expect_value(t, info_err, nil)
	testing.expect(t, slice.equal(info_bytes[:], []u8{1, 0xac, 2, 2, 0}))
	read, read_err := decode_wire(Maybe(Wire_Shared_Target_Info), info_bytes[:])
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, read, info)
	none, none_err := decode_wire(Maybe(Wire_Shared_Target_Info), []u8{0})
	testing.expect_value(t, none_err, nil)
	testing.expect(t, none == nil)
	_, tag_err := decode_wire(Maybe(Wire_Shared_Target_Info), []u8{2})
	testing.expect_value(t, tag_err, Abi_Error_Wire_Decode("invalid option"))
	_, more_err := decode_wire(U32_Reply, []u8{1, 1})
	testing.expect_value(t, more_err, Abi_Error_Wire_Decode("bytes after the end"))

	reused := make([dynamic]u8, 0, 64)
	defer delete(reused)
	append(&reused, 1, 2, 3)
	testing.expect_value(t, encode_wire_into(&info, &reused), nil)
	testing.expect(t, slice.equal(reused[:], info_bytes[:]))
	testing.expect_value(t, cap(reused), 64)
}

// Every error has its text, and a clone owns its own.
@(test)
port__lib__errors_format_as_rust_and_clone :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		err:  Abi_Error,
		text: string,
	}
	cases := [?]Case {
		{Abi_Error_Wire_Encode("m"), "wire encode failed: m"},
		{Abi_Error_Wire_Decode("m"), "wire decode failed: m"},
		{Abi_Error_Json("m"), "JSON codec failed: m"},
		{
			Abi_Error_Invalid_Pod_Length{expected = 80, actual = 3},
			"invalid POD buffer length: expected at least 80, got 3",
		},
		{
			Abi_Error_Invalid_Payload_Stride{stride = 16, actual = 12},
			"invalid payload length 12: not a multiple of stride 16",
		},
		{Abi_Error_Invalid_Value("m"), "invalid ABI value: m"},
	}
	for case_, i in cases {
		b := strings.builder_make(context.temp_allocator)
		abi_error_format(&b, case_.err)
		testing.expect_value(t, strings.to_string(b), case_.text)
		clone := abi_error_clone(case_.err)
		testing.expect(t, abi_error_equal(clone, case_.err))
		testing.expect(t, !abi_error_equal(clone, cases[(i + 1) % len(cases)].err))
		abi_error_destroy(&clone)
		abi_error_destroy(&clone)
		testing.expect(t, clone == nil)
	}

	_, json_err := decode_json(Layer_Desc_Json, transmute([]u8)string(`{"name":`))
	testing.expect_value(t, json_err, Abi_Error_Json("EOF while parsing a value at line 1 column 8"))
	empty, empty_err := decode_json_or_default(Layer_Desc_Json, nil)
	testing.expect_value(t, empty_err, nil)
	testing.expect_value(t, empty.name, "")
}

@(test)
port__pod__a_sprite_frame_without_a_time_crosses_as_the_least_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	for time_ns in ([?]Maybe(i64){nil, 0, -5, max(i64)}) {
		bytes_ := sprite_render_req_pod_to_bytes({resources = 1, draws = 2, time_ns = time_ns})
		testing.expect(t, (bytes_[23] == 0x80) == (time_ns == nil))
		value, err := sprite_render_req_pod_from_bytes(bytes_[:])
		testing.expect(t, err == nil)
		testing.expect_value(t, value, Sprite_Render_Req_Pod{1, 2, time_ns})
		_, err = sprite_render_req_pod_from_bytes(bytes_[:23])
		testing.expect_value(t, err, Abi_Error(Abi_Error_Invalid_Pod_Length{expected = 24, actual = 23}))
	}
}
