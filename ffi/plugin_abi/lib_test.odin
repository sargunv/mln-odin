#+test
#+private file
package mln_ffi_plugin_abi

import "base:runtime"
import "core:encoding/endian"
import "core:encoding/hex"
import "core:fmt"
import "core:math"
import "core:os"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
tests__host_and_guest_opcodes_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	host_ops := [?]Host_Op {
		.Register_Layer,
		.Register_Expression,
		.Register_Projection,
		.Register_Sprite,
		.Register_Member,
		.Register_Feature_Transform,
		.Clock_Now_Ns,
		.Program_Create,
		.Program_Release,
		.Program_Buffer_Id,
		.Program_Texture_Slot,
		.Ground_Heights_Create,
		.Ground_Heights_Release,
		.Ground_Heights_Apply,
		.Evaluated_Layer_Id,
		.Evaluated_Layer_Paint,
		.Evaluated_Layer_Member,
		.Evaluate_Cx_Eval_Expr,
		.View_Info,
		.View_Eye_World,
		.View_World_From_Lat_Lng,
		.View_Lat_Lng_Near_Center,
		.View_Ground_Meters_Per_World_Unit,
		.View_World_Copies,
		.View_Project_Tile_Point,
		.View_Map_Aligned_Scale_At,
		.View_Globe_Extrude_Scale,
		.View_Tile_Unit_Translation,
		.View_Tile_Ground_Frame,
		.View_Height_Meters_Per_World_Unit,
		.Frame_Info,
		.Frame_Tile_Projection,
		.Frame_Camera_Relative_Projection,
		.Frame_Ground_Height,
		.Frame_Ground_Depth_Texture,
		.Frame_Collision_Shapes,
		.Frame_Shadow_Map_Texture,
		.Frame_Shadow_Caster_Projection,
		.Frame_Shadow_Tile_Receiver,
		.Tile_Info,
		.Tile_Geometry_Vertices,
		.Tile_Geometry_Indexes,
		.Tile_Paint_Attributes,
		.Tile_Raster_Info,
		.Tile_Resource,
		.Tile_Placement_States,
		.Tile_Geometry_Info,
		.Tile_Geometry_Binder_Interpolation_Factor,
		.Tile_Geometry_Binder_Statistics_Max_F32,
		.Update_Cx_Info,
		.Update_Cx_Pick_Tiles,
		.Update_Cx_Set_Elevation_Bounds,
		.Prepare_Cx_Info,
		.Prepare_Cx_Tile_Resources,
		.Prepare_Cx_Take_Tile_Changes,
		.Prepare_Cx_Style_Image,
		.Prepare_Cx_Read_Shared_Target,
		.Prepare_Cx_Shared_Target_Info,
		.Prepare_Cx_Request_Repaint,
		.Paint_Resource,
		.Prepare_Cx_Style_Image_Texture,
		.Tile_Build_Cx_Info,
		.Tile_Build_Cx_Eval_Layout,
		.Tile_Build_Cx_Eval_Draw_Resource,
		.Tile_Build_Cx_Eval_Layout_Resource,
		.Tile_Build_Cx_Load_Feature,
		.Tile_Build_Cx_Feature_Ring,
		.Tile_Build_Cx_Populate_Binders,
		.Tile_Build_Cx_Index_Current_Feature,
		.Tile_Build_Cx_Depend_On_Image,
		.Tile_Build_Cx_Ground_Frames,
		.Tile_Geom_Builder_Add_Vertices,
		.Tile_Geom_Builder_Add_Indexes,
		.Tile_Geom_Builder_Add_Draw_Range,
		.Tile_Geom_Builder_Set_Metadata,
		.Tile_Geom_Builder_Set_Max_Elevation,
		.Tile_Geom_Builder_Add_Collision_Item,
		.Resources_Create_Vertices,
		.Resources_Update_Vertices,
		.Resources_Create_Indexes,
		.Resources_Quad_Indexes,
		.Resources_Create_Texture,
		.Resources_Write_Texture,
		.Resources_Create_Target,
		.Resources_Target_Set_Size,
		.Resources_Target_Holds,
		.Target_Texture,
		.Resources_Create_Mesh,
		.Resources_Mesh_Set_Texture,
		.Resources_Mesh_Set_Sampler,
		.Resources_Mesh_Set_Paint,
		.Resources_Mesh_Bind_Vertices,
		.Texture_Clone,
		.Vertex_Buffer_Release,
		.Index_Buffer_Release,
		.Texture_Release,
		.Target_Release,
		.Paint_Attributes_Release,
		.Mesh_Release,
		.Draws_Push,
		.Draws_Set_Block,
		.Draws_Set_Composite,
		.Draws_Lend,
		.After_Gpu_Clone,
		.After_Gpu_Release,
		.After_Gpu_Push,
		.Resource_Builder_Set_Layout,
		.Resource_Builder_Add_Buffer,
		.Resource_Builder_Add_Encoded_Image,
		.Loaded_Resource_Buffer,
		.Loaded_Resource_Image,
		.Loaded_Resource_Downgrade,
		.Loaded_Resource_Release,
		.Weak_Resource_Is_Alive,
		.Weak_Resource_Release,
		.Hit_Cx_Info,
		.Hit_Cx_Feature_Ring,
		.Hit_Cx_Eval_Property,
		.Hit_Cx_Ground_Height,
		.Hit_Cx_Translated_Query_Geometry,
		.Hit_Cx_Plane_Geometry,
		.Hit_Cx_Viewport_Point,
		.Hit_Cx_Map_Aligned_Scale_At,
		.Hit_Cx_Pitch_Scaled_Size,
		.Hit_Cx_Shows,
		.Frame_Query_Cx_Info,
		.Frame_Query_Cx_Ground_Height,
		.Frame_Query_Cx_Ground_Visibility,
		.Frame_Query_Cx_Push_Feature_Json,
		.Frame_Query_Cx_Push_Point_Feature,
		.Expr_Compile,
		.Compiled_Expr_Release,
		.Style_View_Layers,
		.Style_View_Root_Member,
		.Style_View_Layer_Member,
		.Style_View_Layer_Infos,
		.Transform_Plan_Attach,
		.Transform_Cx_Info,
		.Transform_Cx_Load_Feature,
		.Transform_Cx_Feature_Ring,
		.Transform_Cx_Load_Aux_Feature,
		.Transform_Cx_Aux_Feature_Ring,
		.Transform_Builder_Drop_Feature,
		.Transform_Builder_Replace_Geometry,
	}
	for op in host_ops {
		got, ok := host_op_from_u32(u32(op))
		testing.expect(t, ok)
		testing.expect_value(t, got, op)
	}
	_, some_host := host_op_from_u32(0)
	testing.expect(t, !some_host)

	guest_ops := [?]Guest_Op {
		.Release_Registration,
		.Layer_Create_Instance,
		.Layer_Destroy_Instance,
		.Layer_Evaluate,
		.Layer_Tile_Fade_Ns,
		.Layer_Update,
		.Layer_Create_Tile_Resources,
		.Layer_Destroy_Tile_Resources,
		.Layer_Prepare,
		.Layer_Build_Tile_Geometry,
		.Layer_Decode_Resource,
		.Layer_Query_Radius,
		.Layer_Hit,
		.Layer_Hit_Frame,
		.Layer_Lend,
		.Gpu_End,
		.Expr_Eval,
		.Projection_Forward,
		.Sprite_Prepare,
		.Sprite_Create_Instance,
		.Sprite_Render,
		.Sprite_Destroy_Instance,
		.Projection_Inverse,
		.Member_Parse,
		.Member_Destroy_Value,
		.Feature_Transform_Plan,
		.Feature_Transform_Run,
	}
	for op in guest_ops {
		got, ok := guest_op_from_u32(u32(op))
		testing.expect(t, ok)
		testing.expect_value(t, got, op)
	}
	_, some_guest := guest_op_from_u32(0)
	testing.expect(t, !some_guest)
}

@(test)
tests__minimal_handwritten_json_descriptors_deserialize_with_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer, layer_err := decode_json(Layer_Desc_Json, transmute([]u8)string(`{"name":"test.lend-a","input":"frame"}`))
	defer layer_desc_json_destroy(&layer)
	if !testing.expect(t, layer_err == nil) {
		return
	}
	testing.expect_value(t, layer.name, "test.lend-a")
	testing.expect_value(t, layer.input, Layer_Input_Json.Frame)
	testing.expect_value(t, layer.tile_order, Tile_Order_Json.By_Id)
	testing.expect_value(t, layer.terrain_mode, Terrain_Mode_Json.Flat)
	testing.expect(t, !layer.is_volume)
	testing.expect_value(t, len(layer.properties), 0)

	expr, expr_err := decode_json(
		Expr_Function_Desc_Json,
		transmute([]u8)string(
			`{"name":"acme:double","overloads":[{"params":{"fixed":["number"]},"result":"number"}]}`,
		),
	)
	defer expr_function_desc_json_destroy(&expr)
	if !testing.expect(t, expr_err == nil) {
		return
	}
	testing.expect_value(t, expr.name, "acme:double")
	testing.expect_value(t, len(expr.overloads), 1)
	testing.expect_value(t, len(expr.overloads[0].capabilities), 0)

	proj, proj_err := decode_json(
		Projection_Desc_Json,
		transmute([]u8)string(
			`{"name":"test:planar","tile_matrix_set":{"origin":{"x":-180.0,"y":90.0},"extent_at_zoom0":360.0},"latitude_range":[-90.0,90.0]}`,
		),
	)
	defer projection_desc_json_destroy(&proj)
	if !testing.expect(t, proj_err == nil) {
		return
	}
	testing.expect_value(t, proj.meters_per_unit, 1.0)
	testing.expect(t, !proj.wraps)
	testing.expect(t, proj.valid_bounds == nil)
	testing.expect_value(
		t,
		proj.distance_metric,
		Distance_Metric_Json(Distance_Metric_Json_Spherical{radius_m = MEAN_EARTH_RADIUS_M}),
	)
}

@(test)
tests__evaluation_result_pod_round_trips :: proc(t: ^testing.T) {
	testkit.begin(t)
	eval := Evaluation_Result_Pod {
		passes = RENDER_PASS_OPAQUE | RENDER_PASS_TRANSLUCENT,
		solid_color = [4]f32{0.25, 0.5, 0.75, 1.0},
		drapes_by_bearing = true,
		drapes_by_zoom = false,
		needs_repaint = true,
		repaint_after_ns = u64(16_666_667),
		reads_collision_shapes = true,
		blend = .Plus_Lighter,
		casts_shadow = true,
		placement = Placement_Params_Pod {
			overlap = .Cooperative,
			translate_x = 3.5,
			translate_y = -2.0,
			translate_anchor = .Viewport,
			box_scale = 1.25,
			ignore_placement = true,
			pitch_with_map = false,
			rotate_with_map = true,
		},
	}
	bytes_ := evaluation_result_pod_to_bytes(&eval)
	testing.expect_value(t, len(bytes_), EVALUATION_RESULT_POD_BYTE_SIZE)
	decoded, err := evaluation_result_pod_from_bytes(bytes_[:])
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, decoded, eval)

	bytes_[38] = u8(Wire_Layer_Blend.Plus_Lighter) + 1
	_, err = evaluation_result_pod_from_bytes(bytes_[:])
	testing.expect_value(t, err, Abi_Error_Invalid_Value("unknown layer blend"))
}

@(test)
tests__lend_parameters_pod_round_trips_all_backends :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame := Lend_Frame_Pod {
		center_latitude        = 37.7749,
		center_longitude       = -122.4194,
		zoom                   = 12.5,
		bearing_deg            = 45.0,
		pitch_deg              = 60.0,
		projection_matrix      = {
			{1.0, 0.0, 0.0, 0.0},
			{0.0, 2.0, 0.0, 0.0},
			{0.0, 0.0, 3.0, 0.0},
			{4.0, 5.0, 6.0, 1.0},
		},
		near_distance          = 10.0,
		far_distance           = 10000.0,
		far_depth              = 0.99,
		width                  = 1920,
		height                 = 1080,
		clip_depth_zero_to_one = true,
		globe                  = false,
	}
	vk_ctx := Vulkan_Context_Pod {
		instance                    = 0x1000,
		physical_device             = 0x2000,
		device                      = 0x3000,
		graphics_queue              = 0x4000,
		get_instance_proc_addr      = 0x5000,
		get_device_proc_addr        = 0x6000,
		graphics_queue_family_index = 2,
	}

	// The strings are literals, not owned: the cases are never destroyed.
	cases := [?]Lend_Parameters_Pod {
		{
			after_gpu = 99,
			frame = frame,
			stage = Lend_Stage_Pod_Before_Passes{encoder = Metal_Encoder_Pod{command_buffer = 0xdead}},
		},
		{
			after_gpu = 100,
			frame = frame,
			stage = Lend_Stage_Pod_Before_Passes {
				encoder = Vulkan_Encoder_Pod{context_ = vk_ctx, command_buffer = 0xbeef},
			},
		},
		{
			after_gpu = 0,
			frame = frame,
			stage = Lend_Stage_Pod_Before_Passes{encoder = Open_Gl_Encoder_Pod{web_context = 7}},
		},
		{
			after_gpu = 1,
			frame = frame,
			stage = Lend_Stage_Pod_Before_Passes{encoder = Web_Gpu_Encoder_Pod{device = 3, encoder = 4}},
		},
		{
			after_gpu = 2,
			frame = frame,
			stage = Lend_Stage_Pod_Before_Passes{encoder = D3d12_Encoder_Pod{device = 0xaa, command_list = 0xbb}},
		},
		{
			after_gpu = 3,
			frame = frame,
			stage = Lend_Stage_Pod_Pass {
				layer_depth = 0.75,
				pass = Metal_Pass_Pod {
					encoder = 0x11,
					command_buffer = 0x22,
					color_format = 80,
					depth_format = 252,
					stencil_format = 252,
					sample_count = 4,
				},
			},
		},
		{
			after_gpu = 4,
			frame = frame,
			stage = Lend_Stage_Pod_Pass {
				layer_depth = 0.5,
				pass = Vulkan_Pass_Pod {
					context_ = vk_ctx,
					command_buffer = 0x33,
					render_pass = 0x44,
					subpass = 1,
					sample_count = 4,
					color_format = 44,
					depth_stencil_format = 129,
				},
			},
		},
		{
			after_gpu = 5,
			frame = frame,
			stage = Lend_Stage_Pod_Pass {
				layer_depth = 0.25,
				pass = Open_Gl_Pass_Pod{framebuffer = 9, web_context = 10, web_framebuffer = 11},
			},
		},
		{
			after_gpu = 6,
			frame = frame,
			stage = Lend_Stage_Pod_Pass {
				layer_depth = 0.125,
				pass = Web_Gpu_Pass_Pod {
					device = 12,
					encoder = 13,
					sample_count = 1,
					color_format = "bgra8unorm",
					depth_stencil_format = "depth24plus-stencil8",
				},
			},
		},
		{
			after_gpu = 7,
			frame = frame,
			stage = Lend_Stage_Pod_Pass {
				layer_depth = 0.9,
				pass = D3d12_Pass_Pod {
					device = 0x55,
					command_list = 0x66,
					render_target_view = 0x77,
					depth_stencil_view = 0x88,
					color_format = 87,
					depth_stencil_format = 45,
					sample_count = 4,
				},
			},
		},
	}

	for &case_ in cases {
		bytes_, to_err := lend_parameters_pod_to_bytes(&case_)
		if !testing.expect(t, to_err == nil) {
			return
		}
		testing.expect_value(t, len(bytes_), LEND_PARAMETERS_POD_BYTE_SIZE)
		decoded, from_err := lend_parameters_pod_from_bytes(bytes_[:])
		defer lend_parameters_pod_destroy(&decoded)
		if !testing.expect(t, from_err == nil) {
			return
		}
		testing.expect(t, lend_parameters_pod_equal(&decoded, &case_))
	}
}

@(test)
tests__guest_request_pods_and_bulk_slices_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	eval_req := Layer_Evaluate_Req_Pod {
		evaluate_cx   = 10,
		evaluated     = 20,
		time_point_ns = i64(-42),
	}
	eval_bytes := layer_evaluate_req_pod_to_bytes(&eval_req)
	eval_decoded, eval_err := layer_evaluate_req_pod_from_bytes(eval_bytes[:])
	testing.expect(t, eval_err == nil)
	testing.expect_value(t, eval_decoded, eval_req)

	tile_req := Layer_Create_Tile_Resources_Req_Pod {
		tile_cx                 = 1,
		evaluated               = 2,
		frame                   = 3,
		tile                    = 4,
		resources               = 5,
		previous_tile_resources = 6,
		projection_variant      = .Globe_Standing,
	}
	tile_bytes := layer_create_tile_resources_req_pod_to_bytes(&tile_req)
	tile_decoded, tile_err := layer_create_tile_resources_req_pod_from_bytes(tile_bytes[:])
	testing.expect(t, tile_err == nil)
	testing.expect_value(t, tile_decoded, tile_req)

	prep_req := Layer_Prepare_Req_Pod {
		prepare_cx         = 11,
		evaluated          = 22,
		frame              = 33,
		draws              = 44,
		projection_variant = .Mercator_Standing,
	}
	prep_bytes := layer_prepare_req_pod_to_bytes(&prep_req)
	prep_decoded, prep_err := layer_prepare_req_pod_from_bytes(prep_bytes[:])
	testing.expect(t, prep_err == nil)
	testing.expect_value(t, prep_decoded, prep_req)

	f64_pairs := [2][2]f64{{37.5, -122.25}, {math.nan_f64(), math.nan_f64()}}
	f64_encoded := encode_f64_pairs(f64_pairs[:])
	defer delete(f64_encoded)
	decoded_f64, f64_err := decode_f64_pairs(f64_encoded[:])
	defer delete(decoded_f64)
	if !testing.expect(t, f64_err == nil) {
		return
	}
	testing.expect_value(t, decoded_f64[0], f64_pairs[0])
	testing.expect(t, math.is_nan(decoded_f64[1][0]) && math.is_nan(decoded_f64[1][1]))

	i16_pairs := [2][2]i16{{-10, 8192}, {0, 4096}}
	i16_encoded := encode_i16_pairs(i16_pairs[:])
	defer delete(i16_encoded)
	decoded_i16, i16_err := decode_i16_pairs(i16_encoded[:])
	defer delete(decoded_i16)
	testing.expect(t, i16_err == nil)
	testing.expect(t, slice.equal(decoded_i16[:], i16_pairs[:]))

	u16s := [4]u16{0, 1, 2, 65535}
	u16_encoded := encode_u16_slice(u16s[:])
	defer delete(u16_encoded)
	decoded_u16, u16_err := decode_u16_slice(u16_encoded[:])
	defer delete(decoded_u16)
	testing.expect(t, u16_err == nil)
	testing.expect(t, slice.equal(decoded_u16[:], u16s[:]))
}

@(test)
tests__wire_messages_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	mesh := Wire_Mesh_Desc {
		program_handle = 42,
		projection_variant = .Globe,
		extra_defines = slice.clone_to_dynamic([]string{strings.clone("FOO")}),
		paint_attributes_handle = u64(7),
		color_mode = .Alpha_Blended,
		cull_face_mode = Wire_Cull_Face_Mode{enabled = true, side = .Back, winding = .Ccw},
		draw_mode = Wire_Draw_Mode_Lines(2.5),
		vertex_bindings = slice.clone_to_dynamic(
			[]Wire_Vertex_Binding {
				{
					buffer_handle = 9,
					stride = 16,
					first_vertex = 0,
					attributes = slice.clone_to_dynamic(
						[]Wire_Vertex_Attribute{{name = strings.clone("a_pos"), format = .Float2, offset = 0}},
					),
				},
			},
		),
		vertex_count = 100,
		instance_bindings = make([dynamic]Wire_Vertex_Binding),
		indexes_handle = 10,
		ranges = slice.clone_to_dynamic(
			[]Wire_Draw_Range {
				{first_index = 0, index_count = 6, base_vertex = 0, first_instance = 0, instance_count = 1},
			},
		),
		texture_handles = slice.clone_to_dynamic([]Maybe(u64){u64(11), nil}),
	}
	defer wire_mesh_desc_destroy(&mesh)
	mesh_bytes, mesh_encode_err := encode_wire(&mesh)
	defer delete(mesh_bytes)
	if !testing.expect(t, mesh_encode_err == nil) {
		return
	}
	mesh_decoded, mesh_decode_err := decode_wire(Wire_Mesh_Desc, mesh_bytes[:])
	defer wire_mesh_desc_destroy(&mesh_decoded)
	if !testing.expect(t, mesh_decode_err == nil) {
		return
	}
	testing.expect(t, wire_mesh_desc_equal(&mesh_decoded, &mesh))

	expr_req := Expr_Eval_Req {
		overload_index = 1,
		args = slice.clone_to_dynamic(
			[]Wire_Expr_Arg {
				Wire_Expr_Arg_Null{},
				true,
				f64(3.25),
				Wire_Expr_Arg_String(strings.clone("hi")),
				Wire_Color{r = 1.0, g = 0.5, b = 0.0, a = 1.0},
				Wire_Expr_Arg_Array_Json(strings.clone("[1,2]")),
				Wire_Expr_Arg_Object_Json(strings.clone(`{"a":1}`)),
			},
		),
		camera = Wire_Expr_Camera{zoom = 5.0, center = Wire_Lat_Lng{latitude = 1.0, longitude = 2.0}, is_globe = true},
		tile = Wire_Canonical_Tile_Id{z = 4, x = 5, y = 6},
	}
	defer expr_eval_req_destroy(&expr_req)
	expr_req_bytes, expr_req_encode_err := encode_wire(&expr_req)
	defer delete(expr_req_bytes)
	if !testing.expect(t, expr_req_encode_err == nil) {
		return
	}
	expr_req_decoded, expr_req_decode_err := decode_wire(Expr_Eval_Req, expr_req_bytes[:])
	defer expr_eval_req_destroy(&expr_req_decoded)
	if !testing.expect(t, expr_req_decode_err == nil) {
		return
	}
	testing.expect(t, expr_eval_req_equal(&expr_req_decoded, &expr_req))

	expr_reply := Expr_Eval_Reply(Expr_Eval_Reply_Ok(Wire_Expr_Value_Json(strings.clone("[1,2,3]"))))
	defer expr_eval_reply_destroy(&expr_reply)
	expr_reply_bytes, expr_reply_encode_err := encode_wire(&expr_reply)
	defer delete(expr_reply_bytes)
	if !testing.expect(t, expr_reply_encode_err == nil) {
		return
	}
	expr_reply_decoded, expr_reply_decode_err := decode_wire(Expr_Eval_Reply, expr_reply_bytes[:])
	defer expr_eval_reply_destroy(&expr_reply_decoded)
	if !testing.expect(t, expr_reply_decode_err == nil) {
		return
	}
	testing.expect(t, expr_eval_reply_equal(&expr_reply_decoded, &expr_reply))
}

write_arg_refs :: proc(w: ^mln_wire.Writer, args: []Wire_Expr_Arg_Ref) -> Maybe(struct {}) {
	for &arg in args {
		wire_expr_arg_ref_write(&arg, w)
	}
	return nil
}

@(test)
tests__borrowed_wire_codecs_match_owned_wire_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	owned := Expr_Eval_Req {
		overload_index = 2,
		args = slice.clone_to_dynamic(
			[]Wire_Expr_Arg {
				Wire_Expr_Arg_Null{},
				true,
				f64(42.5),
				Wire_Expr_Arg_String(strings.clone("Market St")),
				Wire_Color{r = 0.2, g = 0.4, b = 0.6, a = 0.8},
				Wire_Expr_Arg_Array_Json(strings.clone("[1,2]")),
				Wire_Expr_Arg_Object_Json(strings.clone(`{"k":1}`)),
			},
		),
		camera = Wire_Expr_Camera{zoom = 14.0, is_globe = false},
		tile = Wire_Canonical_Tile_Id{z = 14, x = 2621, y = 6332},
	}
	defer expr_eval_req_destroy(&owned)
	expected, expected_err := encode_wire(&owned)
	defer delete(expected)
	if !testing.expect(t, expected_err == nil) {
		return
	}
	streamed: [dynamic]u8
	defer delete(streamed)
	args_err, stream_err := encode_expr_eval_req_into(
		&streamed,
		owned.overload_index,
		len(owned.args),
		owned.camera,
		owned.tile,
		write_arg_refs,
		[]Wire_Expr_Arg_Ref {
			Wire_Expr_Arg_Ref_Null{},
			true,
			f64(42.5),
			Wire_Expr_Arg_Ref_String("Market St"),
			Wire_Color{r = 0.2, g = 0.4, b = 0.6, a = 0.8},
			Wire_Expr_Arg_Ref_Array_Json("[1,2]"),
			Wire_Expr_Arg_Ref_Object_Json(`{"k":1}`),
		},
	)
	if !testing.expect(t, stream_err == nil) || !testing.expect(t, args_err == nil) {
		return
	}
	testing.expect(t, slice.equal(streamed[:], expected[:]))

	expr: Expr_Eval_Ref
	defer expr_eval_ref_destroy(&expr)
	if !testing.expect(t, decode_expr_eval_req_borrowed(streamed[:], &expr) == nil) {
		return
	}
	testing.expect_value(t, expr.overload_index, 2)
	testing.expect_value(t, expr.camera, owned.camera)
	testing.expect_value(t, expr.tile, owned.tile)
	testing.expect_value(t, len(expr.args), 7)
	testing.expect_value(t, expr.args[3], Wire_Expr_Arg_Ref(Wire_Expr_Arg_Ref_String("Market St")))
	testing.expect_value(t, expr.args[5], Wire_Expr_Arg_Ref(Wire_Expr_Arg_Ref_Array_Json("[1,2]")))
	testing.expect_value(t, expr.args[6], Wire_Expr_Arg_Ref(Wire_Expr_Arg_Ref_Object_Json(`{"k":1}`)))

	binder := Binder_Interp_Req {
		layer_id   = strings.clone("poi-ngon"),
		paint_slot = 3,
		zoom       = 14.5,
	}
	defer binder_interp_req_destroy(&binder)
	binder_buf: [dynamic]u8
	defer delete(binder_buf)
	if !testing.expect(t, encode_binder_interp_req_into(&binder_buf, "poi-ngon", 3, 14.5) == nil) {
		return
	}
	binder_expected, binder_expected_err := encode_wire(&binder)
	defer delete(binder_expected)
	if !testing.expect(t, binder_expected_err == nil) {
		return
	}
	testing.expect(t, slice.equal(binder_buf[:], binder_expected[:]))
	layer_id, paint_slot, zoom, binder_decode_err := decode_binder_interp_req_borrowed(binder_buf[:])
	if !testing.expect(t, binder_decode_err == nil) {
		return
	}
	testing.expect(t, layer_id == "poi-ngon" && paint_slot == 3 && zoom == 14.5)

	set_block := Draws_Set_Block_Req {
		target_handle  = u64(7),
		program_handle = 9,
		buffer_name    = strings.clone("props"),
	}
	defer draws_set_block_req_destroy(&set_block)
	block_buf: [dynamic]u8
	defer delete(block_buf)
	if !testing.expect(t, encode_draws_set_block_req_into(&block_buf, u64(7), 9, "props") == nil) {
		return
	}
	block_expected, block_expected_err := encode_wire(&set_block)
	defer delete(block_expected)
	if !testing.expect(t, block_expected_err == nil) {
		return
	}
	testing.expect(t, slice.equal(block_buf[:], block_expected[:]))
	target_handle, program_handle, buffer_name, block_decode_err := decode_draws_set_block_req_borrowed(block_buf[:])
	if !testing.expect(t, block_decode_err == nil) {
		return
	}
	testing.expect(t, target_handle == u64(7) && program_handle == 9 && buffer_name == "props")

	push := Draws_Push_Req {
		target_handle = nil,
		mesh_handle = 11,
		tile = nil,
		options = Wire_Draw_Options {
			order = 2,
			opaque = false,
			depth = Wire_Depth_Mode_Layer{sub_layer = 1, write = true},
			clip = true,
		},
		block_lengths = slice.clone_to_dynamic([]u32{4, 2}),
	}
	defer draws_push_req_destroy(&push)
	push_buf: [dynamic]u8
	defer delete(push_buf)
	blocks := [2][]u8{transmute([]u8)string("abcd"), transmute([]u8)string("ef")}
	if !testing.expect(t, encode_draws_push_req_into(&push_buf, nil, 11, nil, push.options, blocks[:]) == nil) {
		return
	}
	push_expected, push_expected_err := encode_wire(&push)
	defer delete(push_expected)
	if !testing.expect(t, push_expected_err == nil) {
		return
	}
	testing.expect(t, slice.equal(push_buf[:], push_expected[:]))
	pushed: Draws_Push_Ref
	defer draws_push_ref_destroy(&pushed)
	push_decode_err := decode_draws_push_borrowed(push_buf[:], transmute([]u8)string("abcdef"), &pushed)
	testing.expect(t, pushed.target_handle == nil)
	testing.expect_value(t, pushed.mesh_handle, 11)
	testing.expect(t, pushed.tile == nil)
	testing.expect_value(t, pushed.options, push.options)
	testing.expect(
		t,
		len(pushed.blocks) == 2 && string(pushed.blocks[0]) == "abcd" && string(pushed.blocks[1]) == "ef",
	)
	testing.expect(t, push_decode_err == nil)
}

@(test)
tests__ground_frames_pod_round_trip_and_validation :: proc(t: ^testing.T) {
	testkit.begin(t)
	frames := [3]Maybe([4]f32){[4]f32{1.25, -0.5, 0.5, -1.25}, nil, [4]f32{0.0, 2.0, -2.0, 0.0}}
	encoded := encode_ground_frames(frames[:])
	defer delete(encoded)
	testing.expect_value(t, len(encoded), 48)
	decoded, decode_err := decode_ground_frames(encoded[:])
	defer delete(decoded)
	testing.expect(t, decode_err == nil)
	testing.expect(t, slice.equal(decoded[:], frames[:]))

	// Non-finite inputs encode as None.
	overflowed := encode_ground_frames([]Maybe([4]f32){[4]f32{math.inf_f32(1), 0.0, 0.0, -1.0}})
	defer delete(overflowed)
	decoded_overflowed, overflowed_err := decode_ground_frames(overflowed[:])
	defer delete(decoded_overflowed)
	testing.expect(t, overflowed_err == nil)
	testing.expect(t, slice.equal(decoded_overflowed[:], []Maybe([4]f32){nil}))

	// Bad stride and partially non-finite payloads are rejected.
	short: [12]u8
	short_decoded, short_err := decode_ground_frames(short[:])
	defer delete(short_decoded)
	stride_err, is_stride := short_err.(Abi_Error_Invalid_Payload_Stride)
	testing.expect(t, is_stride && stride_err.stride == 16)
	partial: [16]u8
	endian.put_u32(partial[0:4], .Little, 0x7fc0_0000) // f32::NAN
	endian.put_u32(partial[4:8], .Little, transmute(u32)f32(1.0))
	partial_decoded, partial_err := decode_ground_frames(partial[:])
	defer delete(partial_decoded)
	_, is_invalid := partial_err.(Abi_Error_Invalid_Value)
	testing.expect(t, is_invalid)
}

// `support.is_whitespace`, as a proc that `core:strings` takes.
is_whitespace :: proc(r: rune) -> bool {
	return support.is_whitespace(r)
}

// Trims leading whitespace.
trim_start :: proc(s: string) -> string {
	return strings.trim_left_proc(s, is_whitespace)
}

// The first whitespace-separated word of `s`; `ok` is false when there is none.
first_word :: proc(s: string) -> (word: string, ok: bool) {
	rest := trim_start(s)
	if rest == "" {
		return "", false
	}
	end := strings.index_proc(rest, is_whitespace)
	return rest[:end] if end >= 0 else rest, true
}

// The value of `#define <name> <value>u?` in `header`; a missing or unparsable
// one fails the test.
parse_define_u32 :: proc(t: ^testing.T, header: string, name: string) -> (value: u32, ok: bool) {
	prefix := strings.concatenate({"#define ", name, " "}, context.temp_allocator)
	lines := header
	for line in strings.split_lines_iterator(&lines) {
		if !strings.has_prefix(trim_start(line), prefix) {
			continue
		}
		token, has_token := first_word(trim_start(line)[len(prefix):])
		if !has_token {
			testing.expectf(t, false, "missing value of #define %s in maplibre_plugin_abi.h", name)
			return
		}
		token = strings.trim_right(token, "u")
		parsed, parsed_ok := strconv.parse_u64_of_base(token, 10)
		if !parsed_ok || parsed > u64(max(u32)) {
			testing.expectf(t, false, "failed to parse %s=%q", name, token)
			return
		}
		return u32(parsed), true
	}
	testing.expectf(t, false, "missing #define %s in maplibre_plugin_abi.h", name)
	return
}

// The hexadecimal value of an enumerator's `= 0x..u,` text; an unparsable one
// fails the test.
parse_hex :: proc(t: ^testing.T, val: string) -> (value: u32, ok: bool) {
	trimmed := strings.trim_right(strings.trim_right(support.trim(val), ","), "u")
	hex_ := trimmed
	if strings.has_prefix(trimmed, "0x") {
		hex_ = trimmed[2:]
	} else if strings.has_prefix(trimmed, "0X") {
		hex_ = trimmed[2:]
	}
	parsed, parsed_ok := strconv.parse_u64_of_base(hex_, 16)
	if !parsed_ok || parsed > u64(max(u32)) {
		testing.expectf(t, false, "failed to parse hex %q", val)
		return
	}
	return u32(parsed), true
}

@(test)
tests__c_header_opcodes_and_constants_match_rust_definitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := testkit.read_crate_file(t, "ffi/plugin-abi", "../c/include/maplibre_plugin_abi.h")
	defer delete(data)
	if !read_ok {
		return
	}
	header := string(data)

	abi_version, abi_version_ok := parse_define_u32(t, header, "MLN_PLUGIN_ABI_VERSION")
	if !abi_version_ok {
		return
	}
	testing.expect_value(t, abi_version, ABI_VERSION)
	tile_extent, tile_extent_ok := parse_define_u32(t, header, "MLN_PLUGIN_TILE_EXTENT")
	if !tile_extent_ok {
		return
	}
	testing.expect_value(t, tile_extent, u32(TILE_EXTENT))
	wasm_buffer_align, wasm_buffer_align_ok := parse_define_u32(t, header, "MLN_PLUGIN_WASM_BUFFER_ALIGN")
	if !wasm_buffer_align_ok {
		return
	}
	testing.expect_value(t, wasm_buffer_align, u32(WASM_BUFFER_ALIGN))

	host_count := 0
	guest_count := 0
	lines := header
	for line in strings.split_lines_iterator(&lines) {
		trimmed := support.trim(line)
		if strings.has_prefix(trimmed, "MLN_PLUGIN_HOST_OP_") &&
		   strings.index_byte(trimmed[len("MLN_PLUGIN_HOST_OP_"):], '=') >= 0 {
			rest := trimmed[len("MLN_PLUGIN_HOST_OP_"):]
			eq := strings.index_byte(rest, '=')
			name, val := rest[:eq], rest[eq + 1:]
			code, code_ok := parse_hex(t, val)
			if !code_ok {
				return
			}
			op, ok := host_op_from_u32(code)
			if !ok {
				testing.expectf(
					t,
					false,
					"header MLN_PLUGIN_HOST_OP_%s = %#x missing in Host_Op",
					support.trim(name),
					code,
				)
				return
			}
			testing.expect_value(t, u32(op), code)
			host_count += 1
		} else if strings.has_prefix(trimmed, "MLN_PLUGIN_GUEST_OP_") &&
		   strings.index_byte(trimmed[len("MLN_PLUGIN_GUEST_OP_"):], '=') >= 0 {
			rest := trimmed[len("MLN_PLUGIN_GUEST_OP_"):]
			eq := strings.index_byte(rest, '=')
			name, val := rest[:eq], rest[eq + 1:]
			code, code_ok := parse_hex(t, val)
			if !code_ok {
				return
			}
			op, ok := guest_op_from_u32(code)
			if !ok {
				testing.expectf(
					t,
					false,
					"header MLN_PLUGIN_GUEST_OP_%s = %#x missing in Guest_Op",
					support.trim(name),
					code,
				)
				return
			}
			testing.expect_value(t, u32(op), code)
			guest_count += 1
		}
	}
	testing.expectf(t, host_count == 144, "HostOp count drifted from maplibre_plugin_abi.h: %d", host_count)
	testing.expectf(t, guest_count == 27, "GuestOp count drifted from maplibre_plugin_abi.h: %d", guest_count)
}

// The golden `name` of testdata/wire-02; a file that can't be read fails the
// test. Free it with `delete`.
read_golden :: proc(t: ^testing.T, name: string) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/wire-02/", name}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	testing.expectf(t, err == nil, "%s: %v", path, err)
	return data, err == nil
}

// The bytes of hexadecimal `text`, in temp memory.
from_hex :: proc(t: ^testing.T, text: string) -> []u8 {
	bytes_, err := hex.decode(transmute([]u8)text, context.temp_allocator)
	testing.expect(t, err == nil)
	return bytes_
}

to_hex :: proc(bytes_: []u8) -> string {
	return string(hex.encode(bytes_, context.temp_allocator))
}

// A row of a golden, whose columns are in temp memory.
next_row :: proc(lines: ^string) -> (columns: []string, ok: bool) {
	line := strings.split_lines_iterator(lines) or_return
	return strings.split(line, "\t", context.temp_allocator), true
}

// The previous message of each type, which the next one must differ from.
Last_Messages :: struct {
	wire_feature_id:                        Maybe(Wire_Feature_Id),
	wire_vertex_attribute:                  Maybe(Wire_Vertex_Attribute),
	wire_vertex_binding:                    Maybe(Wire_Vertex_Binding),
	wire_mesh_desc:                         Maybe(Wire_Mesh_Desc),
	wire_loaded_feature_info:               Maybe(Wire_Loaded_Feature_Info),
	name_req:                               Maybe(Name_Req),
	string_reply:                           Maybe(String_Reply),
	ground_heights_apply_req:               Maybe(Ground_Heights_Apply_Req),
	property_value_reply:                   Maybe(Property_Value_Reply),
	tile_geometry_info_reply:               Maybe(Tile_Geometry_Info_Reply),
	binder_interp_req:                      Maybe(Binder_Interp_Req),
	binder_stats_req:                       Maybe(Binder_Stats_Req),
	update_cx_info_reply:                   Maybe(Update_Cx_Info_Reply),
	prepare_cx_info_reply:                  Maybe(Prepare_Cx_Info_Reply),
	style_image_req:                        Maybe(Style_Image_Req),
	tile_build_cx_info_reply:               Maybe(Tile_Build_Cx_Info_Reply),
	mesh_bind_vertices_req:                 Maybe(Mesh_Bind_Vertices_Req),
	draws_push_req:                         Maybe(Draws_Push_Req),
	draws_set_block_req:                    Maybe(Draws_Set_Block_Req),
	hit_cx_info_reply:                      Maybe(Hit_Cx_Info_Reply),
	frame_query_cx_info_reply:              Maybe(Frame_Query_Cx_Info_Reply),
	style_view_layer_member_req:            Maybe(Style_View_Layer_Member_Req),
	style_view_layer_info:                  Maybe(Style_View_Layer_Info),
	wire_transform_aux:                     Maybe(Wire_Transform_Aux),
	transform_plan_attach_req:              Maybe(Transform_Plan_Attach_Req),
	wire_transform_feature_info:            Maybe(Wire_Transform_Feature_Info),
	transform_builder_replace_geometry_req: Maybe(Transform_Builder_Replace_Geometry_Req),
	decode_resource_req:                    Maybe(Decode_Resource_Req),
	wire_expr_arg:                          Maybe(Wire_Expr_Arg),
	expr_eval_req:                          Maybe(Expr_Eval_Req),
	wire_expr_value:                        Maybe(Wire_Expr_Value),
	expr_eval_reply:                        Maybe(Expr_Eval_Reply),
}

// Decodes a message, and checks that it encodes to the same bytes, that a copy
// equals it and that it differs from the `last` message of its type.
check_message :: proc(
	t: ^testing.T,
	$T: typeid,
	bytes_: []u8,
	last: ^Maybe(T),
	clone: proc(self: ^T, allocator: runtime.Allocator) -> T,
	equal: proc(a, b: ^T) -> bool,
	destroy: proc(self: ^T, allocator: runtime.Allocator),
) {
	value, err := decode_wire(T, bytes_)
	testing.expectf(t, err == nil, "%v: %v", typeid_of(T), err)
	copy_ := clone(&value, context.allocator)
	testing.expectf(t, equal(&value, &copy_), "a copy of a %v differs", typeid_of(T))
	encoded, encode_err := encode_wire(&copy_, context.temp_allocator)
	testing.expect(t, encode_err == nil && slice.equal(encoded[:], bytes_))
	destroy(&copy_, context.allocator)
	destroy(&copy_, context.allocator)
	if previous, ok := &last.?; ok {
		testing.expectf(t, !equal(previous, &value), "two %v messages are equal", typeid_of(T))
		destroy(previous, context.allocator)
	}

	// A message that differs in one byte is another one.
	edited := slice.clone(bytes_, context.temp_allocator)
	for &byte_, i in edited {
		for bit in ([]u8{1, 2}) {
			byte_ ~= bit
			other, other_err := decode_wire(T, edited, context.temp_allocator)
			byte_ ~= bit
			if other_err != nil {
				continue
			}
			other_bytes, _ := encode_wire(&other, context.temp_allocator)
			same := slice.equal(other_bytes[:], bytes_)
			testing.expectf(t, equal(&value, &other) == same, "%v: byte %d ~ %d", typeid_of(T), i, bit)
		}
	}
	last^ = value

	// Every prefix fails and frees what it read.
	for end in 0 ..< len(bytes_) {
		cut, cut_err := decode_wire(T, bytes_[:end])
		testing.expectf(t, cut_err != nil, "a cut %v decodes", typeid_of(T))
		destroy(&cut, context.allocator)
	}
}

@(test)
port__wire__messages_copy_compare_and_free_what_they_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_golden(t, "messages.tsv")
	defer delete(data)
	if !read_ok {
		return
	}
	last: Last_Messages
	lines := string(data)
	count := 0
	for row in next_row(&lines) {
		bytes_ := from_hex(t, row[1])
		switch row[0] {
		case "WireFeatureId":
			check_message(
				t,
				Wire_Feature_Id,
				bytes_,
				&last.wire_feature_id,
				wire_feature_id_clone,
				wire_feature_id_equal,
				wire_feature_id_destroy,
			)
		case "WireVertexAttribute":
			check_message(
				t,
				Wire_Vertex_Attribute,
				bytes_,
				&last.wire_vertex_attribute,
				wire_vertex_attribute_clone,
				wire_vertex_attribute_equal,
				wire_vertex_attribute_destroy,
			)
		case "WireVertexBinding":
			check_message(
				t,
				Wire_Vertex_Binding,
				bytes_,
				&last.wire_vertex_binding,
				wire_vertex_binding_clone,
				wire_vertex_binding_equal,
				wire_vertex_binding_destroy,
			)
		case "WireMeshDesc":
			check_message(
				t,
				Wire_Mesh_Desc,
				bytes_,
				&last.wire_mesh_desc,
				wire_mesh_desc_clone,
				wire_mesh_desc_equal,
				wire_mesh_desc_destroy,
			)
		case "WireLoadedFeatureInfo":
			check_message(
				t,
				Wire_Loaded_Feature_Info,
				bytes_,
				&last.wire_loaded_feature_info,
				wire_loaded_feature_info_clone,
				wire_loaded_feature_info_equal,
				wire_loaded_feature_info_destroy,
			)
		case "NameReq":
			check_message(t, Name_Req, bytes_, &last.name_req, name_req_clone, name_req_equal, name_req_destroy)
		case "StringReply":
			check_message(
				t,
				String_Reply,
				bytes_,
				&last.string_reply,
				string_reply_clone,
				string_reply_equal,
				string_reply_destroy,
			)
		case "GroundHeightsApplyReq":
			check_message(
				t,
				Ground_Heights_Apply_Req,
				bytes_,
				&last.ground_heights_apply_req,
				ground_heights_apply_req_clone,
				ground_heights_apply_req_equal,
				ground_heights_apply_req_destroy,
			)
		case "PropertyValueReply":
			check_message(
				t,
				Property_Value_Reply,
				bytes_,
				&last.property_value_reply,
				property_value_reply_clone,
				property_value_reply_equal,
				property_value_reply_destroy,
			)
		case "TileGeometryInfoReply":
			check_message(
				t,
				Tile_Geometry_Info_Reply,
				bytes_,
				&last.tile_geometry_info_reply,
				tile_geometry_info_reply_clone,
				tile_geometry_info_reply_equal,
				tile_geometry_info_reply_destroy,
			)
		case "BinderInterpReq":
			check_message(
				t,
				Binder_Interp_Req,
				bytes_,
				&last.binder_interp_req,
				binder_interp_req_clone,
				binder_interp_req_equal,
				binder_interp_req_destroy,
			)
		case "BinderStatsReq":
			check_message(
				t,
				Binder_Stats_Req,
				bytes_,
				&last.binder_stats_req,
				binder_stats_req_clone,
				binder_stats_req_equal,
				binder_stats_req_destroy,
			)
		case "UpdateCxInfoReply":
			check_message(
				t,
				Update_Cx_Info_Reply,
				bytes_,
				&last.update_cx_info_reply,
				update_cx_info_reply_clone,
				update_cx_info_reply_equal,
				update_cx_info_reply_destroy,
			)
		case "PrepareCxInfoReply":
			check_message(
				t,
				Prepare_Cx_Info_Reply,
				bytes_,
				&last.prepare_cx_info_reply,
				prepare_cx_info_reply_clone,
				prepare_cx_info_reply_equal,
				prepare_cx_info_reply_destroy,
			)
		case "StyleImageReq":
			check_message(
				t,
				Style_Image_Req,
				bytes_,
				&last.style_image_req,
				style_image_req_clone,
				style_image_req_equal,
				style_image_req_destroy,
			)
		case "TileBuildCxInfoReply":
			check_message(
				t,
				Tile_Build_Cx_Info_Reply,
				bytes_,
				&last.tile_build_cx_info_reply,
				tile_build_cx_info_reply_clone,
				tile_build_cx_info_reply_equal,
				tile_build_cx_info_reply_destroy,
			)
		case "MeshBindVerticesReq":
			check_message(
				t,
				Mesh_Bind_Vertices_Req,
				bytes_,
				&last.mesh_bind_vertices_req,
				mesh_bind_vertices_req_clone,
				mesh_bind_vertices_req_equal,
				mesh_bind_vertices_req_destroy,
			)
		case "DrawsPushReq":
			check_message(
				t,
				Draws_Push_Req,
				bytes_,
				&last.draws_push_req,
				draws_push_req_clone,
				draws_push_req_equal,
				draws_push_req_destroy,
			)
		case "DrawsSetBlockReq":
			check_message(
				t,
				Draws_Set_Block_Req,
				bytes_,
				&last.draws_set_block_req,
				draws_set_block_req_clone,
				draws_set_block_req_equal,
				draws_set_block_req_destroy,
			)
		case "HitCxInfoReply":
			check_message(
				t,
				Hit_Cx_Info_Reply,
				bytes_,
				&last.hit_cx_info_reply,
				hit_cx_info_reply_clone,
				hit_cx_info_reply_equal,
				hit_cx_info_reply_destroy,
			)
		case "FrameQueryCxInfoReply":
			check_message(
				t,
				Frame_Query_Cx_Info_Reply,
				bytes_,
				&last.frame_query_cx_info_reply,
				frame_query_cx_info_reply_clone,
				frame_query_cx_info_reply_equal,
				frame_query_cx_info_reply_destroy,
			)
		case "StyleViewLayerMemberReq":
			check_message(
				t,
				Style_View_Layer_Member_Req,
				bytes_,
				&last.style_view_layer_member_req,
				style_view_layer_member_req_clone,
				style_view_layer_member_req_equal,
				style_view_layer_member_req_destroy,
			)
		case "StyleViewLayerInfo":
			check_message(
				t,
				Style_View_Layer_Info,
				bytes_,
				&last.style_view_layer_info,
				style_view_layer_info_clone,
				style_view_layer_info_equal,
				style_view_layer_info_destroy,
			)
		case "WireTransformAux":
			check_message(
				t,
				Wire_Transform_Aux,
				bytes_,
				&last.wire_transform_aux,
				wire_transform_aux_clone,
				wire_transform_aux_equal,
				wire_transform_aux_destroy,
			)
		case "TransformPlanAttachReq":
			check_message(
				t,
				Transform_Plan_Attach_Req,
				bytes_,
				&last.transform_plan_attach_req,
				transform_plan_attach_req_clone,
				transform_plan_attach_req_equal,
				transform_plan_attach_req_destroy,
			)
		case "WireTransformFeatureInfo":
			check_message(
				t,
				Wire_Transform_Feature_Info,
				bytes_,
				&last.wire_transform_feature_info,
				wire_transform_feature_info_clone,
				wire_transform_feature_info_equal,
				wire_transform_feature_info_destroy,
			)
		case "TransformBuilderReplaceGeometryReq":
			check_message(
				t,
				Transform_Builder_Replace_Geometry_Req,
				bytes_,
				&last.transform_builder_replace_geometry_req,
				transform_builder_replace_geometry_req_clone,
				transform_builder_replace_geometry_req_equal,
				transform_builder_replace_geometry_req_destroy,
			)
		case "DecodeResourceReq":
			check_message(
				t,
				Decode_Resource_Req,
				bytes_,
				&last.decode_resource_req,
				decode_resource_req_clone,
				decode_resource_req_equal,
				decode_resource_req_destroy,
			)
		case "WireExprArg":
			check_message(
				t,
				Wire_Expr_Arg,
				bytes_,
				&last.wire_expr_arg,
				wire_expr_arg_clone,
				wire_expr_arg_equal,
				wire_expr_arg_destroy,
			)
		case "ExprEvalReq":
			check_message(
				t,
				Expr_Eval_Req,
				bytes_,
				&last.expr_eval_req,
				expr_eval_req_clone,
				expr_eval_req_equal,
				expr_eval_req_destroy,
			)
		case "WireExprValue":
			check_message(
				t,
				Wire_Expr_Value,
				bytes_,
				&last.wire_expr_value,
				wire_expr_value_clone,
				wire_expr_value_equal,
				wire_expr_value_destroy,
			)
		case "ExprEvalReply":
			check_message(
				t,
				Expr_Eval_Reply,
				bytes_,
				&last.expr_eval_reply,
				expr_eval_reply_clone,
				expr_eval_reply_equal,
				expr_eval_reply_destroy,
			)
		case:
			testing.expectf(t, false, "unknown message %s", row[0])
		}
		count += 1
	}
	testing.expect_value(t, count, 57)
	if value, ok := &last.wire_feature_id.?; testing.expect(t, ok) {
		wire_feature_id_destroy(value)
	}
	if value, ok := &last.wire_vertex_attribute.?; testing.expect(t, ok) {
		wire_vertex_attribute_destroy(value)
	}
	if value, ok := &last.wire_vertex_binding.?; testing.expect(t, ok) {
		wire_vertex_binding_destroy(value)
	}
	if value, ok := &last.wire_mesh_desc.?; testing.expect(t, ok) {
		wire_mesh_desc_destroy(value)
	}
	if value, ok := &last.wire_loaded_feature_info.?; testing.expect(t, ok) {
		wire_loaded_feature_info_destroy(value)
	}
	if value, ok := &last.name_req.?; testing.expect(t, ok) {
		name_req_destroy(value)
	}
	if value, ok := &last.string_reply.?; testing.expect(t, ok) {
		string_reply_destroy(value)
	}
	if value, ok := &last.ground_heights_apply_req.?; testing.expect(t, ok) {
		ground_heights_apply_req_destroy(value)
	}
	if value, ok := &last.property_value_reply.?; testing.expect(t, ok) {
		property_value_reply_destroy(value)
	}
	if value, ok := &last.tile_geometry_info_reply.?; testing.expect(t, ok) {
		tile_geometry_info_reply_destroy(value)
	}
	if value, ok := &last.binder_interp_req.?; testing.expect(t, ok) {
		binder_interp_req_destroy(value)
	}
	if value, ok := &last.binder_stats_req.?; testing.expect(t, ok) {
		binder_stats_req_destroy(value)
	}
	if value, ok := &last.update_cx_info_reply.?; testing.expect(t, ok) {
		update_cx_info_reply_destroy(value)
	}
	if value, ok := &last.prepare_cx_info_reply.?; testing.expect(t, ok) {
		prepare_cx_info_reply_destroy(value)
	}
	if value, ok := &last.style_image_req.?; testing.expect(t, ok) {
		style_image_req_destroy(value)
	}
	if value, ok := &last.tile_build_cx_info_reply.?; testing.expect(t, ok) {
		tile_build_cx_info_reply_destroy(value)
	}
	if value, ok := &last.mesh_bind_vertices_req.?; testing.expect(t, ok) {
		mesh_bind_vertices_req_destroy(value)
	}
	if value, ok := &last.draws_push_req.?; testing.expect(t, ok) {
		draws_push_req_destroy(value)
	}
	if value, ok := &last.draws_set_block_req.?; testing.expect(t, ok) {
		draws_set_block_req_destroy(value)
	}
	if value, ok := &last.hit_cx_info_reply.?; testing.expect(t, ok) {
		hit_cx_info_reply_destroy(value)
	}
	if value, ok := &last.frame_query_cx_info_reply.?; testing.expect(t, ok) {
		frame_query_cx_info_reply_destroy(value)
	}
	if value, ok := &last.style_view_layer_member_req.?; testing.expect(t, ok) {
		style_view_layer_member_req_destroy(value)
	}
	if value, ok := &last.style_view_layer_info.?; testing.expect(t, ok) {
		style_view_layer_info_destroy(value)
	}
	if value, ok := &last.wire_transform_aux.?; testing.expect(t, ok) {
		wire_transform_aux_destroy(value)
	}
	if value, ok := &last.transform_plan_attach_req.?; testing.expect(t, ok) {
		transform_plan_attach_req_destroy(value)
	}
	if value, ok := &last.wire_transform_feature_info.?; testing.expect(t, ok) {
		wire_transform_feature_info_destroy(value)
	}
	if value, ok := &last.transform_builder_replace_geometry_req.?; testing.expect(t, ok) {
		transform_builder_replace_geometry_req_destroy(value)
	}
	if value, ok := &last.decode_resource_req.?; testing.expect(t, ok) {
		decode_resource_req_destroy(value)
	}
	if value, ok := &last.wire_expr_arg.?; testing.expect(t, ok) {
		wire_expr_arg_destroy(value)
	}
	if value, ok := &last.expr_eval_req.?; testing.expect(t, ok) {
		expr_eval_req_destroy(value)
	}
	if value, ok := &last.wire_expr_value.?; testing.expect(t, ok) {
		wire_expr_value_destroy(value)
	}
	if value, ok := &last.expr_eval_reply.?; testing.expect(t, ok) {
		expr_eval_reply_destroy(value)
	}
}

@(test)
port__wire__feature_ids_hash_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_golden(t, "feature_id_hashes.tsv")
	defer delete(data)
	if !read_ok {
		return
	}
	lines := string(data)
	count := 0
	for row in next_row(&lines) {
		id, err := decode_wire(Wire_Feature_Id, from_hex(t, row[0]))
		defer wire_feature_id_destroy(&id)
		testing.expect(t, err == nil)
		hasher := support.hasher_make()
		wire_feature_id_hash(&id, &hasher)
		testing.expect_value(t, fmt.tprintf("%016x", support.hasher_finish(&hasher)), row[1])
		count += 1
	}
	testing.expect_value(t, count, 3)
}

// What the borrowed decoder `codec` makes of `request`, as the golden has it.
borrowed_result :: proc(t: ^testing.T, codec: string, request, payload: []u8) -> string {
	out: [dynamic]u8
	defer delete(out)
	err: Abi_Error
	blocks := ""
	switch codec {
	case "expr":
		expr: Expr_Eval_Ref
		defer expr_eval_ref_destroy(&expr)
		err = decode_expr_eval_req_borrowed(request, &expr)
		if err == nil {
			_, _ = encode_expr_eval_req_into(
				&out,
				expr.overload_index,
				len(expr.args),
				expr.camera,
				expr.tile,
				write_arg_refs,
				expr.args,
			)
		}
	case "binder":
		layer_id: string
		paint_slot: u32
		zoom: f32
		layer_id, paint_slot, zoom, err = decode_binder_interp_req_borrowed(request)
		testing.expect(t, encode_binder_interp_req_into(&out, layer_id, paint_slot, zoom) == nil)
	case "block":
		target_handle: Maybe(u64)
		program_handle: u64
		buffer_name: string
		target_handle, program_handle, buffer_name, err = decode_draws_set_block_req_borrowed(request)
		testing.expect(t, encode_draws_set_block_req_into(&out, target_handle, program_handle, buffer_name) == nil)
	case "push":
		push: Draws_Push_Ref
		defer draws_push_ref_destroy(&push)
		err = decode_draws_push_borrowed(request, payload, &push)
		if err == nil {
			_ = encode_draws_push_req_into(
				&out,
				push.target_handle,
				push.mesh_handle,
				push.tile,
				push.options,
				push.blocks,
			)
			b := strings.builder_make(context.temp_allocator)
			for block, i in push.blocks {
				strings.write_byte(&b, ' ' if i == 0 else ',')
				strings.write_string(&b, to_hex(block))
			}
			blocks = strings.to_string(b) if len(push.blocks) > 0 else " "
		}
	}
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		abi_error_format(&b, err)
		return strings.to_string(b)
	}
	encoded := "=" if slice.equal(out[:], request) else to_hex(out[:])
	return strings.concatenate({encoded, blocks}, context.temp_allocator)
}

@(test)
port__wire__borrowed_decoders_read_and_fail_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_golden(t, "borrowed.tsv")
	defer delete(data)
	if !read_ok {
		return
	}
	lines := string(data)
	count := 0
	for {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row := next_row(&lines) or_break
		got := borrowed_result(t, row[0], from_hex(t, row[1]), from_hex(t, row[2]))
		testing.expectf(t, got == row[3], "%s %s %s\n  got  %s\n  want %s", row[0], row[1], row[2], got, row[3])
		count += 1
	}
	testing.expect_value(t, count, 1955)
}

@(test)
port__wire__a_failed_borrowed_encode_leaves_an_empty_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := slice.clone_to_dynamic([]u8{1, 2, 3})
	defer delete(out)
	write_and_return :: proc(w: ^mln_wire.Writer, result: Maybe(int)) -> Maybe(int) {
		mln_wire.write_tag(w, 9)
		return result
	}
	fail_and_return :: proc(w: ^mln_wire.Writer, result: Maybe(int)) -> Maybe(int) {
		mln_wire.writer_fail(w, strings.clone("no", w.allocator))
		return result
	}

	// `write_args`'s own error keeps the bytes written up to it.
	args_err, err := encode_expr_eval_req_into(&out, 5, 1, nil, nil, write_and_return, Maybe(int)(0))
	testing.expect(t, err == nil && args_err == Maybe(int)(0))
	testing.expect(t, slice.equal(out[:], []u8{5, 1, 9}))

	// A value that can't be written fails the message.
	args_err, err = encode_expr_eval_req_into(&out, 5, 1, nil, nil, fail_and_return, Maybe(int)(nil))
	testing.expect(t, args_err == nil)
	testing.expect_value(t, err, Abi_Error(Abi_Error_Wire_Encode("no")))
	testing.expect_value(t, len(out), 0)

	// Both at once: the message is not an error of its own.
	args_err, err = encode_expr_eval_req_into(&out, 5, 1, nil, nil, fail_and_return, Maybe(int)(7))
	testing.expect(t, err == nil && args_err == Maybe(int)(7))
	testing.expect_value(t, len(out), 0)
}

// `name` as the goldens have it: without the underscores of Ada_Case.
golden_name :: proc(name: string) -> string {
	text, _ := strings.remove_all(name, "_", context.temp_allocator)
	return text
}

// The name a named type is declared with.
type_name :: proc(id: typeid) -> string {
	return type_info_of(id).variant.(^runtime.Type_Info_Named).name
}

// `value` as the oracle prints it: without the names of structs, of present
// options and of variants with a payload, and without parentheses.
write_debug :: proc(b: ^strings.Builder, value: any) {
	info := runtime.type_info_base(type_info_of(value.id))
	#partial switch _ in info.variant {
	case ^runtime.Type_Info_Enum:
		name, _ := reflect.enum_name_from_value_any(value)
		strings.write_string(b, golden_name(name))
	case ^runtime.Type_Info_Struct:
		fields := reflect.struct_fields_zipped(value.id)
		// The oracle prints a variant's one payload without a name.
		if value.id == Lend_Stage_Pod_Before_Passes {
			write_debug(b, reflect.struct_field_value(value, fields[0]))
			return
		}
		strings.write_string(b, "{ ")
		for field, i in fields {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			name := reflect.struct_tag_get(field.tag, "debug")
			strings.write_string(b, name if name != "" else field.name)
			strings.write_string(b, ": ")
			write_debug(b, reflect.struct_field_value(value, field))
		}
		strings.write_string(b, " }")
	case ^runtime.Type_Info_Union:
		id := reflect.union_variant_typeid(value)
		if id == nil {
			strings.write_string(b, "None")
			return
		}
		if reflect.is_struct(type_info_of(id)) && reflect.struct_field_count(id) == 0 {
			// A unit variant, `<union>_<variant>`.
			union_id := typeid_of(Wire_Expr_Value) if value.id == Expr_Eval_Reply_Ok else value.id
			prefix := len(type_name(union_id))
			strings.write_string(b, golden_name(type_name(id)[prefix:]))
			return
		}
		write_debug(b, any{value.data, id})
	case ^runtime.Type_Info_Array, ^runtime.Type_Info_Dynamic_Array:
		strings.write_byte(b, '[')
		for i in 0 ..< reflect.length(value) {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			write_debug(b, reflect.index(value, i))
		}
		strings.write_byte(b, ']')
	case ^runtime.Type_Info_String:
		text, _ := reflect.as_string(value)
		support.write_rust_debug_str(b, text)
	case ^runtime.Type_Info_Float:
		if info.size == 4 {
			support.write_rust_debug_f32(b, (^f32)(value.data)^)
		} else {
			support.write_rust_debug_f64(b, (^f64)(value.data)^)
		}
	case ^runtime.Type_Info_Boolean:
		strings.write_string(b, "true" if (^bool)(value.data)^ else "false")
	case:
		fmt.sbprint(b, value)
	}
}

// What a decoder makes of a golden row's input: the value's text and its bytes
// written again, or the error's text and no bytes.
Golden_Result :: struct {
	text:    string,
	encoded: Maybe([]u8),
}

golden_error :: proc(err: Abi_Error) -> Golden_Result {
	b := strings.builder_make(context.temp_allocator)
	abi_error_format(&b, err)
	return {strings.to_string(b), nil}
}

golden_value :: proc(value: any, encoded: []u8) -> Golden_Result {
	b := strings.builder_make(context.temp_allocator)
	write_debug(&b, value)
	return {strings.to_string(b), slice.clone(encoded, context.temp_allocator)}
}

expect_golden :: proc(t: ^testing.T, row: []string, input: []u8, got: Golden_Result) {
	encoded := "!"
	if bytes_, ok := got.encoded.?; ok {
		encoded = "=" if slice.equal(bytes_, input) else to_hex(bytes_)
	}
	testing.expectf(
		t,
		got.text == row[2] && encoded == row[3],
		"%s %s\n  got  %s %s\n  want %s %s",
		row[0],
		row[1],
		got.text,
		encoded,
		row[2],
		row[3],
	)
}

Wire_Message :: struct {
	id:     typeid,
	decode: proc(bytes_: []u8) -> Golden_Result,
}

// A message type that `decode` reads into temp memory.
wire_message :: proc($T: typeid) -> Wire_Message {
	return {id = T, decode = proc(bytes_: []u8) -> Golden_Result {
			value, err := decode_wire(T, bytes_, context.temp_allocator)
			if err != nil {
				return golden_error(err)
			}
			encoded, encode_err := encode_wire(&value, context.temp_allocator)
			assert(encode_err == nil)
			return golden_value(value, encoded[:])
		}}
}

// Every message type reads and writes the oracle's bytes.
@(test)
port__wire__values_read_and_write_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	messages := [?]Wire_Message {
		wire_message(Wire_Color),
		wire_message(Wire_Vec2),
		wire_message(Wire_Lat_Lng),
		wire_message(Wire_Screen_Point),
		wire_message(Wire_Point_I16),
		wire_message(Wire_Canonical_Tile_Id),
		wire_message(Wire_Tile_Id),
		wire_message(Wire_Draw_Range),
		wire_message(Wire_Projection_Ubo),
		wire_message(Wire_Collision_Shape_Kind),
		wire_message(Wire_Collision_Shape),
		wire_message(Wire_Map_Mode),
		wire_message(Wire_Projection_Variant),
		wire_message(Wire_Alignment),
		wire_message(Wire_Feature_Type),
		wire_message(Wire_Feature_Id),
		wire_message(Wire_Style_Image_Info),
		wire_message(Wire_Texture_Channel_Type),
		wire_message(Wire_Shared_Target_Info),
		wire_message(Wire_Tile_Matrix),
		wire_message(Wire_Tile_Transform),
		wire_message(Wire_Light_Anchor),
		wire_message(Wire_Ambient_Light),
		wire_message(Wire_Light_Info),
		wire_message(Wire_Collision_Item),
		wire_message(Wire_Placement_Item_State),
		wire_message(Wire_Frame_Info),
		wire_message(Wire_View_Info),
		wire_message(Wire_Ground_Frame),
		wire_message(Wire_Projected_Point),
		wire_message(Wire_Color_Mode),
		wire_message(Wire_Cull_Face_Side),
		wire_message(Wire_Cull_Face_Winding),
		wire_message(Wire_Cull_Face_Mode),
		wire_message(Wire_Draw_Mode),
		wire_message(Wire_Depth_Mode),
		wire_message(Wire_Draw_Options),
		wire_message(Wire_Texture_Format),
		wire_message(Wire_Texture_Filter),
		wire_message(Wire_Texture_Wrap),
		wire_message(Wire_Sampler_State),
		wire_message(Wire_Layer_Blend),
		wire_message(Wire_Composite),
		wire_message(Wire_Image_Alpha),
		wire_message(Wire_Attribute_Format),
		wire_message(Wire_Property_Scope),
		wire_message(Wire_Vertex_Attribute),
		wire_message(Wire_Vertex_Binding),
		wire_message(Wire_Mesh_Desc),
		wire_message(Wire_Loaded_Feature_Info),
		wire_message(Name_Req),
		wire_message(U32_Req),
		wire_message(U32_Reply),
		wire_message(Handle_Req),
		wire_message(Bool_Reply),
		wire_message(String_Reply),
		wire_message(Member_Value_Ref),
		wire_message(Optional_Member_Value_Reply),
		wire_message(Texture_Info_Reply),
		wire_message(Mesh_Info_Reply),
		wire_message(Loaded_Resource_Meta),
		wire_message(Decoded_Image_Meta),
		wire_message(Raster_Tile_Meta),
		wire_message(Vertex_Stream_Info),
		wire_message(Ground_Heights_Apply_Req),
		wire_message(Evaluated_Paint_Query),
		wire_message(Evaluated_Paint_Req),
		wire_message(Property_Value_Reply),
		wire_message(Compiled_Expr_Value),
		wire_message(Eval_Compiled_Expr_Req),
		wire_message(Project_Tile_Point_Req),
		wire_message(Tile_Point_F64_Req),
		wire_message(Tile_Unit_Translation_Req),
		wire_message(Frame_Meta_Reply),
		wire_message(Tile_Projection_Req),
		wire_message(Camera_Relative_Projection_Req),
		wire_message(Ground_Height_F32_Req),
		wire_message(Wire_Shadow_Frame),
		wire_message(Wire_Shadow_Tile_Receiver),
		wire_message(Tile_Info_Reply),
		wire_message(Tile_Paint_Attributes_Req),
		wire_message(Tile_Geometry_Info_Reply),
		wire_message(Binder_Interp_Req),
		wire_message(Binder_Stats_Req),
		wire_message(Update_Cx_Info_Reply),
		wire_message(Prepare_Cx_Info_Reply),
		wire_message(Style_Image_Req),
		wire_message(Tile_Build_Cx_Info_Reply),
		wire_message(Layout_Value_Kind),
		wire_message(Tile_Build_Eval_Layout_Req),
		wire_message(Tile_Build_Resource_Req),
		wire_message(Add_Vertices_Req),
		wire_message(Create_Vertices_Req),
		wire_message(Create_Texture_Req),
		wire_message(Write_Texture_Req),
		wire_message(Create_Target_Req),
		wire_message(Target_Set_Size_Req),
		wire_message(Mesh_Set_Texture_Req),
		wire_message(Mesh_Set_Sampler_Req),
		wire_message(Mesh_Set_Paint_Req),
		wire_message(Mesh_Bind_Vertices_Req),
		wire_message(Tile_Draw_At),
		wire_message(Draws_Push_Req),
		wire_message(Draws_Set_Block_Req),
		wire_message(Draws_Set_Composite_Req),
		wire_message(Hit_Cx_Info_Reply),
		wire_message(Hit_Value_Kind),
		wire_message(Hit_Eval_Property_Req),
		wire_message(Hit_Translated_Geometry_Req),
		wire_message(Hit_Plane_Geometry_Req),
		wire_message(Hit_Point3_Req),
		wire_message(Hit_Pitch_Scaled_Size_Req),
		wire_message(Frame_Query_Cx_Info_Reply),
		wire_message(Ground_Visibility_Req),
		wire_message(Compiled_Expr_Kind),
		wire_message(Expr_Compile_Req),
		wire_message(Style_View_Layer_Member_Req),
		wire_message(Style_View_Layer_Info),
		wire_message(Wire_Empty_Aux),
		wire_message(Wire_Transform_Aux),
		wire_message(Transform_Plan_Attach_Req),
		wire_message(Transform_Cx_Info_Reply),
		wire_message(Wire_Transform_Feature_Info),
		wire_message(Transform_Builder_Replace_Geometry_Req),
		wire_message(Decode_Resource_Req),
		wire_message(Layer_Hit_Reply),
		wire_message(Wire_Expr_Camera),
		wire_message(Wire_Expr_Arg),
		wire_message(Expr_Eval_Req),
		wire_message(Wire_Expr_Value),
		wire_message(Expr_Eval_Reply),
	}
	data, read_ok := read_golden(t, "values.tsv")
	defer delete(data)
	if !read_ok {
		return
	}
	lines := string(data)
	counts: [len(messages)]int
	for {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row := next_row(&lines) or_break
		known := false
		for message, i in messages {
			if golden_name(type_name(message.id)) == row[0] {
				input := from_hex(t, row[1])
				expect_golden(t, row, input, message.decode(input))
				counts[i] += 1
				known = true
			}
		}
		testing.expectf(t, known, "unknown message %s", row[0])
	}
	for message, i in messages {
		testing.expectf(t, counts[i] == 8, "%v: %d rows", message.id, counts[i])
	}
}

// What the POD codec `name` makes of `input`; `ok` is false for no codec.
pod_result :: proc(name: string, input: []u8) -> (result: Golden_Result, ok: bool) {
	switch name {
	case "f32_pair":
		a, b, err := decode_f32_pair(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_f32_pair(a, b)
		result = golden_value([2]f32{a, b}, encoded[:])
		result.text = strings.trim(result.text, "[]")
		return result, true
	case "u32":
		v, err := decode_u32(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_u32(v)
		return golden_value(v, encoded[:]), true
	case "u64":
		v, err := decode_u64(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_u64(v)
		return golden_value(v, encoded[:]), true
	case "i64":
		v, err := decode_i64(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_i64(v)
		return golden_value(v, encoded[:]), true
	case "f32":
		v, err := decode_f32(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_f32(v)
		return golden_value(v, encoded[:]), true
	case "f64_pairs":
		v, err := decode_f64_pairs(input)
		defer delete(v)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_f64_pairs(v[:])
		defer delete(encoded)
		return golden_value(v, encoded[:]), true
	case "i16_pairs":
		v, err := decode_i16_pairs(input)
		defer delete(v)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_i16_pairs(v[:])
		defer delete(encoded)
		return golden_value(v, encoded[:]), true
	case "u16_slice":
		v, err := decode_u16_slice(input)
		defer delete(v)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_u16_slice(v[:])
		defer delete(encoded)
		return golden_value(v, encoded[:]), true
	case "ground_frames":
		v, err := decode_ground_frames(input)
		defer delete(v)
		if err != nil {
			return golden_error(err), true
		}
		encoded := encode_ground_frames(v[:])
		defer delete(encoded)
		return golden_value(v, encoded[:]), true
	case "LayerCreateInstanceReqPod":
		v, err := layer_create_instance_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_create_instance_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "LayerUpdateReqPod":
		v, err := layer_update_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_update_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "LayerBuildTileGeometryReqPod":
		v, err := layer_build_tile_geometry_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_build_tile_geometry_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "LayerQueryRadiusReqPod":
		v, err := layer_query_radius_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_query_radius_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "LayerHitReqPod":
		v, err := layer_hit_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_hit_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "LayerHitFrameReqPod":
		v, err := layer_hit_frame_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_hit_frame_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "MemberParseReqPod":
		v, err := member_parse_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := member_parse_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "FeatureTransformPlanReqPod":
		v, err := feature_transform_plan_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := feature_transform_plan_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "FeatureTransformRunReqPod":
		v, err := feature_transform_run_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := feature_transform_run_req_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "LendAtPod":
		v, err := lend_at_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := lend_at_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "GpuEndPod":
		v, err := gpu_end_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := gpu_end_pod_to_bytes(v)
		return golden_value(v, encoded[:]), true
	case "LayerEvaluateReqPod":
		v, err := layer_evaluate_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_evaluate_req_pod_to_bytes(&v)
		return golden_value(v, encoded[:]), true
	case "LayerCreateTileResourcesReqPod":
		v, err := layer_create_tile_resources_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_create_tile_resources_req_pod_to_bytes(&v)
		return golden_value(v, encoded[:]), true
	case "LayerPrepareReqPod":
		v, err := layer_prepare_req_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := layer_prepare_req_pod_to_bytes(&v)
		return golden_value(v, encoded[:]), true
	case "PlacementParamsPod":
		v, err := placement_params_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := placement_params_pod_to_bytes(&v)
		return golden_value(v, encoded[:]), true
	case "EvaluationResultPod":
		v, err := evaluation_result_pod_from_bytes(input)
		if err != nil {
			return golden_error(err), true
		}
		encoded := evaluation_result_pod_to_bytes(&v)
		return golden_value(v, encoded[:]), true
	case "LendParametersPod":
		v, err := lend_parameters_pod_from_bytes(input)
		defer lend_parameters_pod_destroy(&v)
		if err != nil {
			return golden_error(err), true
		}
		encoded, encode_err := lend_parameters_pod_to_bytes(&v)
		assert(encode_err == nil)
		result = golden_value(v, encoded[:])
		at := "Pass " if lend_parameters_pod_at(&v) == .Pass else "BeforePasses "
		result.text = strings.concatenate({at, result.text}, context.temp_allocator)
		return result, true
	}
	return {}, false
}

// Every POD reads each field from where the header's struct has it, and writes
// it back there.
@(test)
port__pod__values_read_and_write_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := read_golden(t, "pods.tsv")
	defer delete(data)
	if !read_ok {
		return
	}
	lines := string(data)
	count := 0
	for {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row := next_row(&lines) or_break
		input := from_hex(t, row[1])
		result, known := pod_result(row[0], input)
		if testing.expectf(t, known, "unknown codec %s", row[0]) {
			expect_golden(t, row, input, result)
		}
		count += 1
	}
	testing.expect_value(t, count, 256)
}

// The borrowed encoders write with `out`'s allocator, whatever the context's
// is, and with the context's when `out` has none.
@(test)
port__wire__borrowed_encoders_keep_the_buffers_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := make([dynamic]u8, context.temp_allocator)
	testing.expect(t, encode_binder_interp_req_into(&out, "poi", 3, 14.5) == nil)
	testing.expect(t, out.allocator == context.temp_allocator)
	testing.expect_value(t, len(out), 9)
	none: [dynamic]u8
	defer delete(none)
	testing.expect(t, encode_binder_interp_req_into(&none, "poi", 3, 14.5) == nil)
	testing.expect(t, none.allocator == context.allocator)
	testing.expect(t, slice.equal(none[:], out[:]))
}
