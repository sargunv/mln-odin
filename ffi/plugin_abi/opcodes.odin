package mln_ffi_plugin_abi

// The opcodes of `maplibre_plugin_abi.h`.

// What a plugin calls the host for (`MLN_PLUGIN_HOST_OP_*`).
Host_Op :: enum u32 {
	// 0x0000: Registration & global
	Register_Layer                            = 0x0001,
	Register_Expression                       = 0x0002,
	Register_Projection                       = 0x0003,
	Register_Member                           = 0x0004,
	Register_Feature_Transform                = 0x0006,
	Register_Sprite                           = 0x0007,
	Clock_Now_Ns                              = 0x0010,

	// 0x0100: Shader programs & ground-height caches
	Program_Create                            = 0x0101,
	Program_Release                           = 0x0102,
	Program_Buffer_Id                         = 0x0103,
	Program_Texture_Slot                      = 0x0104,
	Ground_Heights_Create                     = 0x0105,
	Ground_Heights_Release                    = 0x0106,
	Ground_Heights_Apply                      = 0x0107,

	// 0x0200: Evaluated_Layer & Evaluate_Cx
	Evaluated_Layer_Id                        = 0x0201,
	Evaluated_Layer_Paint                     = 0x0202,
	Evaluated_Layer_Member                    = 0x0203,
	Evaluate_Cx_Eval_Expr                     = 0x0204,

	// 0x0300: View & Frame
	View_Info                                 = 0x0301,
	View_Eye_World                            = 0x0302,
	View_World_From_Lat_Lng                   = 0x0303,
	View_Lat_Lng_Near_Center                  = 0x0304,
	View_Ground_Meters_Per_World_Unit         = 0x0305,
	View_World_Copies                         = 0x0306,
	View_Project_Tile_Point                   = 0x0307,
	View_Map_Aligned_Scale_At                 = 0x0308,
	View_Globe_Extrude_Scale                  = 0x0309,
	View_Tile_Unit_Translation                = 0x030A,
	View_Tile_Ground_Frame                    = 0x030B,
	View_Height_Meters_Per_World_Unit         = 0x030C,
	Frame_Info                                = 0x0310,
	Frame_Tile_Projection                     = 0x0311,
	Frame_Camera_Relative_Projection          = 0x0312,
	Frame_Ground_Height                       = 0x0313,
	Frame_Ground_Depth_Texture                = 0x0314,
	Frame_Collision_Shapes                    = 0x0315,
	Frame_Shadow_Map_Texture                  = 0x0317,
	Frame_Shadow_Caster_Projection            = 0x0318,
	Frame_Shadow_Tile_Receiver                = 0x0319,

	// 0x0400: Tile & Tile_Geometry
	Tile_Info                                 = 0x0401,
	Tile_Geometry_Vertices                    = 0x0402,
	Tile_Geometry_Indexes                     = 0x0403,
	Tile_Paint_Attributes                     = 0x0404,
	Tile_Raster_Info                          = 0x0405,
	Tile_Resource                             = 0x0406,
	Tile_Placement_States                     = 0x0407,
	Tile_Geometry_Info                        = 0x0410,
	Tile_Geometry_Binder_Interpolation_Factor = 0x0411,
	Tile_Geometry_Binder_Statistics_Max_F32   = 0x0412,

	// 0x0500: Update_Cx, Prepare_Cx & Paint_Resources
	Update_Cx_Info                            = 0x0501,
	Update_Cx_Pick_Tiles                      = 0x0502,
	Update_Cx_Set_Elevation_Bounds            = 0x0503,
	Prepare_Cx_Info                           = 0x0510,
	Prepare_Cx_Tile_Resources                 = 0x0511,
	Prepare_Cx_Take_Tile_Changes              = 0x0512,
	Prepare_Cx_Style_Image                    = 0x0513,
	Prepare_Cx_Read_Shared_Target             = 0x0514,
	Prepare_Cx_Shared_Target_Info             = 0x0515,
	Prepare_Cx_Request_Repaint                = 0x0516,
	Paint_Resource                            = 0x0517,
	Prepare_Cx_Style_Image_Texture            = 0x0518,

	// 0x0600: Tile_Build_Cx & Tile_Geometry_Builder
	Tile_Build_Cx_Info                        = 0x0601,
	Tile_Build_Cx_Eval_Layout                 = 0x0602,
	Tile_Build_Cx_Eval_Draw_Resource          = 0x0603,
	Tile_Build_Cx_Eval_Layout_Resource        = 0x0604,
	Tile_Build_Cx_Load_Feature                = 0x0605,
	Tile_Build_Cx_Feature_Ring                = 0x0606,
	Tile_Build_Cx_Populate_Binders            = 0x0607,
	Tile_Build_Cx_Index_Current_Feature       = 0x0608,
	Tile_Build_Cx_Depend_On_Image             = 0x0609,
	Tile_Build_Cx_Ground_Frames               = 0x060A,
	Tile_Geom_Builder_Add_Vertices            = 0x0610,
	Tile_Geom_Builder_Add_Indexes             = 0x0611,
	Tile_Geom_Builder_Add_Draw_Range          = 0x0612,
	Tile_Geom_Builder_Set_Metadata            = 0x0613,
	Tile_Geom_Builder_Set_Max_Elevation       = 0x0614,
	Tile_Geom_Builder_Add_Collision_Item      = 0x0615,

	// 0x0700: GPU Resources & handle lifecycle
	Resources_Create_Vertices                 = 0x0701,
	Resources_Update_Vertices                 = 0x0702,
	Resources_Create_Indexes                  = 0x0703,
	Resources_Quad_Indexes                    = 0x0704,
	Resources_Create_Texture                  = 0x0705,
	Resources_Write_Texture                   = 0x0706,
	Resources_Create_Target                   = 0x0707,
	Resources_Target_Set_Size                 = 0x0708,
	Resources_Target_Holds                    = 0x0709,
	Target_Texture                            = 0x070A,
	Resources_Create_Mesh                     = 0x070B,
	Resources_Mesh_Set_Texture                = 0x070C,
	Resources_Mesh_Set_Sampler                = 0x070D,
	Resources_Mesh_Set_Paint                  = 0x070E,
	Resources_Mesh_Bind_Vertices              = 0x070F,
	Texture_Clone                             = 0x0710,
	Vertex_Buffer_Release                     = 0x0711,
	Index_Buffer_Release                      = 0x0712,
	Texture_Release                           = 0x0713,
	Target_Release                            = 0x0714,
	Paint_Attributes_Release                  = 0x0715,
	Mesh_Release                              = 0x0716,

	// 0x0800: Draws, Draw_Group & After_Gpu
	Draws_Push                                = 0x0801,
	Draws_Set_Block                           = 0x0802,
	Draws_Set_Composite                       = 0x0803,
	Draws_Lend                                = 0x0804,
	After_Gpu_Clone                           = 0x0810,
	After_Gpu_Release                         = 0x0811,
	After_Gpu_Push                            = 0x0812,

	// 0x0900: Decoded resources
	Resource_Builder_Set_Layout               = 0x0901,
	Resource_Builder_Add_Buffer               = 0x0902,
	Resource_Builder_Add_Encoded_Image        = 0x0903,
	Loaded_Resource_Buffer                    = 0x0911,
	Loaded_Resource_Image                     = 0x0912,
	Loaded_Resource_Downgrade                 = 0x0913,
	Loaded_Resource_Release                   = 0x0914,
	Weak_Resource_Is_Alive                    = 0x0915,
	Weak_Resource_Release                     = 0x0916,

	// 0x0A00: Rendered-feature queries (Hit_Cx & Frame_Query_Cx)
	Hit_Cx_Info                               = 0x0A01,
	Hit_Cx_Feature_Ring                       = 0x0A02,
	Hit_Cx_Eval_Property                      = 0x0A03,
	Hit_Cx_Ground_Height                      = 0x0A04,
	Hit_Cx_Translated_Query_Geometry          = 0x0A05,
	Hit_Cx_Plane_Geometry                     = 0x0A06,
	Hit_Cx_Viewport_Point                     = 0x0A07,
	Hit_Cx_Map_Aligned_Scale_At               = 0x0A08,
	Hit_Cx_Pitch_Scaled_Size                  = 0x0A09,
	Hit_Cx_Shows                              = 0x0A0A,
	Frame_Query_Cx_Info                       = 0x0A10,
	Frame_Query_Cx_Ground_Height              = 0x0A11,
	Frame_Query_Cx_Ground_Visibility          = 0x0A12,
	Frame_Query_Cx_Push_Feature_Json          = 0x0A13,
	Frame_Query_Cx_Push_Point_Feature         = 0x0A14,

	// 0x0B00: Style extensions (Expr_Compile_Cx, Style_View & feature transforms)
	Expr_Compile                              = 0x0B01,
	Compiled_Expr_Release                     = 0x0B02,
	Style_View_Layers                         = 0x0B10,
	Style_View_Root_Member                    = 0x0B11,
	Style_View_Layer_Member                   = 0x0B12,
	Style_View_Layer_Infos                    = 0x0B13,
	Transform_Plan_Attach                     = 0x0B30,
	Transform_Cx_Info                         = 0x0B40,
	Transform_Cx_Load_Feature                 = 0x0B41,
	Transform_Cx_Feature_Ring                 = 0x0B42,
	Transform_Cx_Load_Aux_Feature             = 0x0B43,
	Transform_Cx_Aux_Feature_Ring             = 0x0B44,
	Transform_Builder_Drop_Feature            = 0x0B50,
	Transform_Builder_Replace_Geometry        = 0x0B51,
}

@(require_results)
host_op_from_u32 :: proc(raw: u32) -> (op: Host_Op, ok: bool) {
	for known in Host_Op {
		if u32(known) == raw {
			return known, true
		}
	}
	return {}, false
}

// What the host calls a plugin for (`MLN_PLUGIN_GUEST_OP_*`).
// derive(Debug)
Guest_Op :: enum u32 {
	// 0x0000: Registration lifecycle
	Release_Registration         = 0x0001,

	// 0x0100: Layers
	Layer_Create_Instance        = 0x0101,
	Layer_Destroy_Instance       = 0x0102,
	Layer_Evaluate               = 0x0103,
	Layer_Tile_Fade_Ns           = 0x0104,
	Layer_Update                 = 0x0105,
	Layer_Create_Tile_Resources  = 0x0106,
	Layer_Destroy_Tile_Resources = 0x0107,
	Layer_Prepare                = 0x0108,
	Layer_Build_Tile_Geometry    = 0x0109,
	Layer_Decode_Resource        = 0x010A,
	Layer_Query_Radius           = 0x010B,
	Layer_Hit                    = 0x010C,
	Layer_Hit_Frame              = 0x010D,
	Layer_Lend                   = 0x010E,
	Gpu_End                      = 0x010F,

	// 0x0200: Expressions
	Expr_Eval                    = 0x0201,

	// 0x0300: Projections
	Projection_Forward           = 0x0301,
	Projection_Inverse           = 0x0302,

	// 0x0400: Style members & feature transforms
	Member_Parse                 = 0x0401,
	Member_Destroy_Value         = 0x0402,
	Feature_Transform_Plan       = 0x0404,
	Feature_Transform_Run        = 0x0405,

	// 0x0500: Sprites
	Sprite_Prepare               = 0x0501,
	Sprite_Create_Instance       = 0x0502,
	Sprite_Render                = 0x0503,
	Sprite_Destroy_Instance      = 0x0504,
}

@(require_results)
guest_op_from_u32 :: proc(raw: u32) -> (op: Guest_Op, ok: bool) {
	op = Guest_Op(raw)
	switch op {
	case .Release_Registration,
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
	     .Projection_Inverse,
	     .Member_Parse,
	     .Member_Destroy_Value,
	     .Feature_Transform_Plan,
	     .Feature_Transform_Run,
	     .Sprite_Prepare,
	     .Sprite_Create_Instance,
	     .Sprite_Render,
	     .Sprite_Destroy_Instance:
		return op, true
	}
	return {}, false
}
