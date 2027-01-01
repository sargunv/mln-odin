package mln_ffi_c

@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins

// Central opcode router for all guest-to-host RPC calls (`mln_plugin_abi.Host_Op`).

when FEATURE_PLUGINS {
	@(private)
	handle_host_call :: proc(
		owner: Handle_Owner,
		opcode: u32,
		handle: u64,
		req: []u8,
		payload: []u8,
	) -> (
		reply: Host_Reply,
		err: Error,
	) {
		switch mln_plugin_abi.Host_Op(opcode) {
		// 0x0000: Registration & global
		case .Register_Layer:
			return register_layer(owner, req, payload)
		case .Register_Expression:
			return register_expression(owner, req, payload)
		case .Register_Projection:
			return register_projection(owner, req, payload)
		case .Register_Member:
			return register_member(owner, req, payload)
		case .Register_Feature_Transform:
			return register_feature_transform(owner, req, payload)
		case .Register_Sprite:
			return register_sprite(owner, req, payload)
		case .Clock_Now_Ns:
			now := mln_plugin_abi.encode_i64(mln_style.clock_now_ns())
			return host_reply_from_slice(now[:]), nil

		// 0x0100: Shader programs & ground-height caches
		case .Program_Create:
			return create_program(owner, req)
		case .Program_Release:
			return release_program(owner, handle), nil
		case .Program_Buffer_Id:
			return buffer_id(owner, handle, req)
		case .Program_Texture_Slot:
			return texture_slot(owner, handle, req)
		case .Ground_Heights_Create:
			return ground_heights_create(owner, handle)
		case .Ground_Heights_Release:
			return ground_heights_release(owner, handle), nil
		case .Ground_Heights_Apply:
			return ground_heights_apply(owner, handle, req, payload)

		// 0x0200: EvaluatedLayer & EvaluateCx
		case .Evaluated_Layer_Id:
			return evaluated_layer_id(handle)
		case .Evaluated_Layer_Paint:
			return evaluated_layer_paint(handle, req, payload)
		case .Evaluated_Layer_Member:
			return evaluated_layer_member(handle, req)
		case .Evaluate_Cx_Eval_Expr:
			return evaluate_cx_eval_expr(owner, handle, req)

		// 0x0300: View & Frame
		case .View_Info:
			return view_info(handle)
		case .View_Eye_World:
			return view_eye_world(handle)
		case .View_World_From_Lat_Lng:
			return view_world_from_lat_lng(handle, req)
		case .View_Lat_Lng_Near_Center:
			return view_lat_lng_near_center(handle, req)
		case .View_Ground_Meters_Per_World_Unit:
			return view_ground_meters_per_world_unit(handle, req)
		case .View_World_Copies:
			return view_world_copies(handle)
		case .View_Project_Tile_Point:
			return view_project_tile_point(handle, req)
		case .View_Map_Aligned_Scale_At:
			return view_map_aligned_scale_at(handle, req)
		case .View_Globe_Extrude_Scale:
			return view_globe_extrude_scale(handle, req)
		case .View_Tile_Unit_Translation:
			return view_tile_unit_translation(handle, req)
		case .View_Tile_Ground_Frame:
			return view_tile_ground_frame(handle, req)
		case .View_Height_Meters_Per_World_Unit:
			return view_height_meters_per_world_unit(handle)
		case .Frame_Info:
			return frame_info(handle)
		case .Frame_Tile_Projection:
			return frame_tile_projection(handle, req)
		case .Frame_Camera_Relative_Projection:
			return frame_camera_relative_projection(handle, req)
		case .Frame_Ground_Height:
			return frame_ground_height(handle, req)
		case .Frame_Ground_Depth_Texture:
			return frame_ground_depth_texture(owner, handle)
		case .Frame_Collision_Shapes:
			return frame_collision_shapes(handle)
		case .Frame_Shadow_Map_Texture:
			return frame_shadow_map_texture(owner, handle)
		case .Frame_Shadow_Caster_Projection:
			return frame_shadow_caster_projection(handle, req)
		case .Frame_Shadow_Tile_Receiver:
			return frame_shadow_tile_receiver(handle, req)

		// 0x0400: Tile & TileGeometry
		case .Tile_Info:
			return tile_info(handle)
		case .Tile_Geometry_Vertices:
			return tile_geometry_vertices(owner, handle, req)
		case .Tile_Geometry_Indexes:
			return tile_geometry_indexes(owner, handle, req)
		case .Tile_Paint_Attributes:
			return tile_paint_attributes(owner, handle, req, payload)
		case .Tile_Raster_Info:
			return tile_raster_info(handle)
		case .Tile_Resource:
			return tile_resource(owner, handle, req)
		case .Tile_Placement_States:
			return tile_placement_states(handle)
		case .Tile_Geometry_Info:
			return tile_geometry_info(handle)
		case .Tile_Geometry_Binder_Interpolation_Factor:
			return tile_geometry_binder_interpolation_factor(handle, req, payload)
		case .Tile_Geometry_Binder_Statistics_Max_F32:
			return tile_geometry_binder_statistics_max_f32(handle, req)

		// 0x0500: UpdateCx, PrepareCx & PaintResources
		case .Update_Cx_Info:
			return update_cx_info(handle)
		case .Update_Cx_Pick_Tiles:
			return update_cx_pick_tiles(handle, req)
		case .Update_Cx_Set_Elevation_Bounds:
			return update_cx_set_elevation_bounds(handle, req)
		case .Prepare_Cx_Info:
			return prepare_cx_info(handle)
		case .Prepare_Cx_Tile_Resources:
			return prepare_cx_tile_resources(handle, req)
		case .Prepare_Cx_Take_Tile_Changes:
			return prepare_cx_take_tile_changes(handle, req)
		case .Prepare_Cx_Style_Image:
			return prepare_cx_style_image(handle, req)
		case .Prepare_Cx_Style_Image_Texture:
			return prepare_cx_style_image_texture(owner, handle, req)
		case .Prepare_Cx_Read_Shared_Target:
			return prepare_cx_read_shared_target(owner, handle, req)
		case .Prepare_Cx_Shared_Target_Info:
			return prepare_cx_shared_target_info(handle, req)
		case .Prepare_Cx_Request_Repaint:
			return prepare_cx_request_repaint(handle, req)
		case .Paint_Resource:
			return paint_resource(owner, handle, req)

		// 0x0600: TileBuildCx & TileGeometryBuilder
		case .Tile_Build_Cx_Info:
			return tile_build_cx_info(handle)
		case .Tile_Build_Cx_Eval_Layout:
			return tile_build_cx_eval_layout(handle, req)
		case .Tile_Build_Cx_Eval_Draw_Resource:
			return tile_build_cx_eval_draw_resource(handle, req)
		case .Tile_Build_Cx_Eval_Layout_Resource:
			return tile_build_cx_eval_layout_resource(handle, req)
		case .Tile_Build_Cx_Load_Feature:
			return tile_build_cx_load_feature(handle, req)
		case .Tile_Build_Cx_Feature_Ring:
			return tile_build_cx_feature_ring(handle, req)
		case .Tile_Build_Cx_Populate_Binders:
			return tile_build_cx_populate_binders(handle, req)
		case .Tile_Build_Cx_Index_Current_Feature:
			return tile_build_cx_index_current_feature(handle)
		case .Tile_Build_Cx_Depend_On_Image:
			return tile_build_cx_depend_on_image(handle, req)
		case .Tile_Build_Cx_Ground_Frames:
			return tile_build_cx_ground_frames(handle, payload)
		case .Tile_Geom_Builder_Add_Vertices:
			return tile_geom_builder_add_vertices(handle, req, payload)
		case .Tile_Geom_Builder_Add_Indexes:
			return tile_geom_builder_add_indexes(handle, payload)
		case .Tile_Geom_Builder_Add_Draw_Range:
			return tile_geom_builder_add_draw_range(handle, req)
		case .Tile_Geom_Builder_Set_Metadata:
			return tile_geom_builder_set_metadata(handle, payload)
		case .Tile_Geom_Builder_Set_Max_Elevation:
			return tile_geom_builder_set_max_elevation(handle, req)
		case .Tile_Geom_Builder_Add_Collision_Item:
			return tile_geom_builder_add_collision_item(handle, req)

		// 0x0700: GPU Resources & handle lifecycle
		case .Resources_Create_Vertices:
			return create_vertices(owner, handle, req, payload)
		case .Resources_Update_Vertices:
			return update_vertices(owner, handle, req, payload)
		case .Resources_Create_Indexes:
			return create_indexes(owner, handle, payload)
		case .Resources_Quad_Indexes:
			return quad_indexes(owner, handle)
		case .Resources_Create_Texture:
			return create_texture(owner, handle, req)
		case .Resources_Write_Texture:
			return write_texture(owner, handle, req, payload)
		case .Resources_Create_Target:
			return create_target(owner, handle, req)
		case .Resources_Target_Set_Size:
			return target_set_size(owner, handle, req)
		case .Resources_Target_Holds:
			return target_holds(owner, handle, req)
		case .Target_Texture:
			return target_texture(owner, handle)
		case .Resources_Create_Mesh:
			return create_mesh(owner, handle, req)
		case .Resources_Mesh_Set_Texture:
			return mesh_set_texture(owner, handle, req)
		case .Resources_Mesh_Set_Sampler:
			return mesh_set_sampler(owner, handle, req)
		case .Resources_Mesh_Set_Paint:
			return mesh_set_paint(owner, handle, req)
		case .Resources_Mesh_Bind_Vertices:
			return mesh_bind_vertices(owner, handle, req)
		case .Texture_Clone:
			return texture_clone(owner, handle)
		case .Vertex_Buffer_Release:
			return vertex_buffer_release(owner, handle), nil
		case .Index_Buffer_Release:
			return index_buffer_release(owner, handle), nil
		case .Texture_Release:
			return texture_release(owner, handle), nil
		case .Target_Release:
			return target_release(owner, handle), nil
		case .Paint_Attributes_Release:
			return paint_attributes_release(owner, handle), nil
		case .Mesh_Release:
			return mesh_release(owner, handle), nil

		// 0x0800: Draws, DrawGroup & AfterGpu
		case .Draws_Push:
			return draws_push(owner, handle, req, payload)
		case .Draws_Set_Block:
			return draws_set_block(owner, handle, req, payload)
		case .Draws_Set_Composite:
			return draws_set_composite(owner, handle, req)
		case .Draws_Lend:
			return draws_lend(owner, handle, req)
		case .After_Gpu_Clone:
			return after_gpu_clone(owner, handle)
		case .After_Gpu_Release:
			return after_gpu_release(owner, handle), nil
		case .After_Gpu_Push:
			return after_gpu_push(owner, handle, req, payload)

		// 0x0900: Decoded resources
		case .Resource_Builder_Set_Layout:
			return resource_builder_set_layout(handle, payload)
		case .Resource_Builder_Add_Buffer:
			return resource_builder_add_buffer(handle, payload)
		case .Resource_Builder_Add_Encoded_Image:
			return resource_builder_add_encoded_image(handle, req, payload)
		case .Loaded_Resource_Buffer:
			return loaded_resource_buffer(owner, handle, req)
		case .Loaded_Resource_Image:
			return loaded_resource_image(owner, handle, req)
		case .Loaded_Resource_Downgrade:
			return loaded_resource_downgrade(owner, handle)
		case .Loaded_Resource_Release:
			return loaded_resource_release(owner, handle), nil
		case .Weak_Resource_Is_Alive:
			return weak_resource_is_alive(owner, handle)
		case .Weak_Resource_Release:
			return weak_resource_release(owner, handle), nil

		// 0x0A00: Rendered-feature queries (HitCx & FrameQueryCx)
		case .Hit_Cx_Info:
			return hit_cx_info(handle)
		case .Hit_Cx_Feature_Ring:
			return hit_cx_feature_ring(handle, req)
		case .Hit_Cx_Eval_Property:
			return hit_cx_eval_property(handle, req)
		case .Hit_Cx_Ground_Height:
			return hit_cx_ground_height(handle, req)
		case .Hit_Cx_Translated_Query_Geometry:
			return hit_cx_translated_query_geometry(handle, req)
		case .Hit_Cx_Plane_Geometry:
			return hit_cx_plane_geometry(handle, req)
		case .Hit_Cx_Viewport_Point:
			return hit_cx_viewport_point(handle, req)
		case .Hit_Cx_Map_Aligned_Scale_At:
			return hit_cx_map_aligned_scale_at(handle, req)
		case .Hit_Cx_Pitch_Scaled_Size:
			return hit_cx_pitch_scaled_size(handle, req)
		case .Hit_Cx_Shows:
			return hit_cx_shows(handle, req)
		case .Frame_Query_Cx_Info:
			return frame_query_cx_info(handle)
		case .Frame_Query_Cx_Ground_Height:
			return frame_query_cx_ground_height(handle, req)
		case .Frame_Query_Cx_Ground_Visibility:
			return frame_query_cx_ground_visibility(handle, req)
		case .Frame_Query_Cx_Push_Feature_Json:
			return frame_query_cx_push_feature_json(handle, payload)
		case .Frame_Query_Cx_Push_Point_Feature:
			return frame_query_cx_push_point_feature(handle, req)

		// 0x0B00: Style extensions (ExprCompileCx, StyleView & FeatureTransform)
		case .Expr_Compile:
			return expr_compile(owner, handle, req, payload)
		case .Compiled_Expr_Release:
			return compiled_expr_release(owner, handle), nil
		case .Style_View_Layers:
			return style_view_layers(handle)
		case .Style_View_Root_Member:
			return style_view_root_member(handle, req)
		case .Style_View_Layer_Member:
			return style_view_layer_member(handle, req)
		case .Style_View_Layer_Infos:
			return style_view_layer_infos(handle)
		case .Transform_Plan_Attach:
			return transform_plan_attach(handle, req, payload)
		case .Transform_Cx_Info:
			return transform_cx_info(handle)
		case .Transform_Cx_Load_Feature:
			return transform_cx_load_feature(handle, req)
		case .Transform_Cx_Feature_Ring:
			return transform_cx_feature_ring(handle, req)
		case .Transform_Cx_Load_Aux_Feature:
			return transform_cx_load_aux_feature(handle, req)
		case .Transform_Cx_Aux_Feature_Ring:
			return transform_cx_aux_feature_ring(handle, req)
		case .Transform_Builder_Drop_Feature:
			return transform_builder_drop_feature(handle, req)
		case .Transform_Builder_Replace_Geometry:
			return transform_builder_replace_geometry(handle, req, payload)
		}
		return {}, error_makef(.Unsupported, "unknown plugin host opcode %#x", opcode)
	}
}
