package mln_builtins

// The fills' programs.

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// The define of the fill programs' variants that clip to their tile.
//
// `port__layers__fill__programs__const_asserts` checks that the programs have
// it.
@(private)
FILL_PROGRAMS_TILE_CLIP :: mln_gfx.Define("TILE_CLIP")

// The define of the variants that round the fills' corners, which read how each
// vertex moves (`Fill_Arc_Vertex`).
@(private)
FILL_ROUNDED_CORNERS :: mln_gfx.Define("ROUNDED_CORNERS")

// The fills' buffers: the draws of a layer's fill programs write one buffer
// of draws and one of tiles. The tiles' buffer takes the uniform block's
// slot 0. The patterns' vertex stages read the uniform block too. Not written
// after start.
@(private = "file")
fill_props := mln_gfx.program_buffer_uniform(&fill_evaluated_props_ubo_block, "props", 1, .Fragment)

// Not written after start.
@(private = "file")
fill_buffers := [?]mln_gfx.Program_Buffer {
	mln_gfx.program_buffer_union_storage(&fill_drawable_ubo_block, Fill_Drawable_Union_UBO, "drawableVector", .Vertex),
	fill_props,
}

// Not written after start.
@(private = "file")
fill_outline_buffers := [?]mln_gfx.Program_Buffer {
	mln_gfx.program_buffer_union_storage(
		&fill_outline_drawable_ubo_block,
		Fill_Drawable_Union_UBO,
		"drawableVector",
		.Vertex,
	),
	fill_props,
}

// Not written after start.
@(private = "file")
fill_pattern_buffers := [?]mln_gfx.Program_Buffer {
	mln_gfx.program_buffer_union_storage(
		&fill_pattern_drawable_ubo_block,
		Fill_Drawable_Union_UBO,
		"drawableVector",
		.Vertex,
	),
	mln_gfx.program_buffer_union_storage(
		&fill_pattern_tile_props_ubo_block,
		Fill_Tile_Props_Union_UBO,
		"tilePropsVector",
		.Both,
	),
	// `fill_props`, which the vertex stage reads too.
	{
		id = fill_props.id,
		name = fill_props.name,
		kind = fill_props.kind,
		stages = .Both,
		variants = fill_props.variants,
	},
}

// The attributes are constants, as `mln_engine.POS` is.

// An outline instance's vertex, and where its segment of the outline ends.
@(private = "file")
FILL_OUTLINE_POS :: mln_gfx.Attribute {
	name     = "outline_pos",
	format   = .Short2,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_OUTLINE_END :: mln_gfx.Attribute {
	name     = "outline_end",
	format   = .Short2,
	variants = mln_gfx.Variants_All{},
}

// How a vertex moves with the corner distance (`Fill_Arc_Vertex`).
@(private = "file")
FILL_ARC :: mln_gfx.Attribute {
	name     = "arc",
	format   = .Short4,
	variants = "ROUNDED_CORNERS",
}

// How an outline instance's vertex and its segment's end move with the
// corner distance.
@(private = "file")
FILL_OUTLINE_POS_ARC :: mln_gfx.Attribute {
	name     = "outline_pos_arc",
	format   = .Short4,
	variants = "ROUNDED_CORNERS",
}

@(private = "file")
FILL_OUTLINE_END_ARC :: mln_gfx.Attribute {
	name     = "outline_end_arc",
	format   = .Short4,
	variants = "ROUNDED_CORNERS",
}

// Not written after start.
@(private = "file")
fill_properties := [?]mln_gfx.Property{"color", "opacity"}

// Not written after start.
@(private = "file")
fill_outline_properties := [?]mln_gfx.Property{"opacity", "outline_color"}

// Not written after start.
@(private = "file")
fill_pattern_properties := [?]mln_gfx.Property{"color", "opacity", "pattern_from", "pattern_to", "pattern_pixel_ratio"}

// The programs' defines. Not written after start.
@(private = "file")
fill_defines := [?]string{"TILE_CLIP", SOURCE_ROWS_DEFINE, "ROUNDED_CORNERS"}

// The attributes of the fills' vertices. Not written after start.
@(private = "file")
fill_attributes := [?]mln_gfx.Attribute{mln_engine.POS, ROW_FEATURE, FILL_ARC}

// The attributes of the outlines' instances. Not written after start.
@(private = "file")
fill_outline_instance_attributes := [?]mln_gfx.Attribute {
	ROW_FEATURE,
	FILL_OUTLINE_POS,
	FILL_OUTLINE_END,
	FILL_OUTLINE_POS_ARC,
	FILL_OUTLINE_END_ARC,
}

// Not written after start.
@(private = "file")
fill_textures := [?]mln_gfx.Program_Texture{ROW_TEXTURE}

// Not written after start.
@(private = "file")
fill_pattern_textures := [?]mln_gfx.Program_Texture{ROW_TEXTURE, IMAGE}

// The patterns' textures where the rows are in a buffer. Not written after start.
@(private = "file")
fill_pattern_buffer_textures := [?]mln_gfx.Program_Texture{mln_gfx.PROGRAM_TEXTURE_UNUSED, IMAGE}

// Not written after start.
programs_fill := mln_gfx.Program {
	name             = "FillShader",
	buffers          = fill_buffers[:],
	paint_params     = mln_gfx.Stages.Fragment,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = fill_attributes[:],
	textures         = fill_textures[:],
	properties       = fill_properties[:],
	defines          = fill_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill,
		msl = &msl_fill,
		hlsl = &hlsl_fill,
		glsl = &glsl_fill,
		glsl_es = &glsl_fill_es,
		spirv = #load("spirv/FillShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{SOURCE_ROWS_DEFINE},
		vertex_prelude = rows_texture,
	),
}

// `programs_fill` on devices that can read paint directly from a storage
// buffer. Not written after start.
programs_fill_buffer := rows_buffer_program(
	programs_fill,
	"FillBufferShader",
	[]mln_gfx.Program_Buffer{fill_buffers[0], fill_buffers[1], row_buffer},
	nil,
	rows_buffer,
	#load("spirv/FillBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Not written after start.
programs_fill_outline := mln_gfx.Program {
	name             = "FillOutlineShader",
	buffers          = fill_outline_buffers[:],
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = fill_attributes[:],
	textures         = fill_textures[:],
	properties       = fill_outline_properties[:],
	defines          = fill_defines[:],
	// No MSL: Metal draws no lines wider than 1 px, so it draws every
	// outline as quads.
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline,
		hlsl = &hlsl_fill_outline,
		glsl = &glsl_fill_outline,
		glsl_es = &glsl_fill_outline_es,
		spirv = #load("spirv/FillOutlineShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{SOURCE_ROWS_DEFINE},
		vertex_prelude = rows_texture,
	),
}

// `programs_fill_outline` on devices that can read paint directly from a storage
// buffer. Not written after start.
programs_fill_outline_buffer := rows_buffer_program(
	programs_fill_outline,
	"FillOutlineBufferShader",
	[]mln_gfx.Program_Buffer{fill_outline_buffers[0], fill_outline_buffers[1], row_buffer},
	nil,
	rows_buffer,
	#load("spirv/FillOutlineBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Not written after start.
programs_fill_pattern := mln_gfx.Program {
	name             = "FillPatternShader",
	buffers          = fill_pattern_buffers[:],
	paint_params     = mln_gfx.Stages.Fragment,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = fill_attributes[:],
	textures         = fill_pattern_textures[:],
	properties       = fill_pattern_properties[:],
	defines          = fill_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill_pattern,
		msl = &msl_fill_pattern,
		hlsl = &hlsl_fill_pattern,
		glsl = &glsl_fill_pattern,
		glsl_es = &glsl_fill_pattern_es,
		spirv = #load("spirv/FillPatternShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{SOURCE_ROWS_DEFINE},
		vertex_prelude = rows_texture,
	),
}

// `programs_fill_pattern` on devices that can read paint directly from a storage
// buffer. Not written after start.
programs_fill_pattern_buffer := rows_buffer_program(
	programs_fill_pattern,
	"FillPatternBufferShader",
	[]mln_gfx.Program_Buffer{fill_pattern_buffers[0], fill_pattern_buffers[1], fill_pattern_buffers[2], row_buffer},
	fill_pattern_buffer_textures[:],
	rows_buffer,
	#load("spirv/FillPatternBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Not written after start.
programs_fill_outline_pattern := mln_gfx.Program {
	name             = "FillOutlinePatternShader",
	buffers          = fill_pattern_buffers[:],
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = fill_attributes[:],
	textures         = fill_pattern_textures[:],
	properties       = fill_pattern_properties[:],
	defines          = fill_defines[:],
	// No MSL, as for `programs_fill_outline`.
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline_pattern,
		hlsl = &hlsl_fill_outline_pattern,
		glsl = &glsl_fill_outline_pattern,
		glsl_es = &glsl_fill_outline_pattern_es,
		spirv = #load("spirv/FillOutlinePatternShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{SOURCE_ROWS_DEFINE},
		vertex_prelude = rows_texture,
	),
}

// `programs_fill_outline_pattern` on devices that can read paint directly from a storage
// buffer. Not written after start.
programs_fill_outline_pattern_buffer := rows_buffer_program(
	programs_fill_outline_pattern,
	"FillOutlinePatternBufferShader",
	[]mln_gfx.Program_Buffer{fill_pattern_buffers[0], fill_pattern_buffers[1], fill_pattern_buffers[2], row_buffer},
	fill_pattern_buffer_textures[:],
	rows_buffer,
	#load("spirv/FillOutlinePatternBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Not written after start.
programs_fill_outline_instanced := mln_gfx.Program {
	name                = "FillOutlineInstancedShader",
	buffers             = fill_outline_buffers[:],
	paint_params        = mln_gfx.Stages.Both,
	projection          = .Per_Draw,
	clip_layer_depth    = true,
	attributes          = []mln_gfx.Attribute{mln_engine.POS},
	instance_attributes = fill_outline_instance_attributes[:],
	textures            = fill_textures[:],
	properties          = fill_outline_properties[:],
	defines             = fill_defines[:],
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline_instanced,
		msl = &msl_fill_outline_instanced,
		hlsl = &hlsl_fill_outline_instanced,
		glsl = &glsl_fill_outline_instanced,
		glsl_es = &glsl_fill_outline_instanced_es,
		spirv = #load("spirv/FillOutlineInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{SOURCE_ROWS_DEFINE},
		vertex_prelude = rows_texture,
	),
}

// `programs_fill_outline_instanced` on devices that can read paint directly from a storage
// buffer. Not written after start.
programs_fill_outline_instanced_buffer := rows_buffer_program(
	programs_fill_outline_instanced,
	"FillOutlineInstancedBufferShader",
	[]mln_gfx.Program_Buffer{fill_outline_buffers[0], fill_outline_buffers[1], row_buffer},
	nil,
	rows_buffer,
	#load("spirv/FillOutlineInstancedBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// The outlines of `programs_fill_outline_instanced` as quads without vertex
// attributes: a vertex reads its segment's ends and paint values from
// storage buffers, by its index. Not written after start.
programs_fill_outline_pulled := mln_gfx.Program {
	name             = "FillOutlinePulledShader",
	buffers          = []mln_gfx.Program_Buffer {
		fill_outline_buffers[0],
		fill_outline_buffers[1],
		mln_gfx.program_buffer_vertices("outlineVertices", 0, .Uint),
		mln_gfx.program_buffer_vertices("outlineEnds", 1, .Uint),
		mln_gfx.program_buffer_only_in(
			mln_gfx.program_buffer_vertices("featureRows", 2, .Float4),
			mln_gfx.Variants_Per_Vertex{},
		),
	},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	properties       = fill_outline_properties[:],
	defines          = []string{"TILE_CLIP", SOURCE_ROWS_DEFINE},
	// No GL ES, whose vertex stages read no storage buffers.
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline_pulled,
		msl = &msl_fill_outline_pulled,
		hlsl = &hlsl_fill_outline_pulled,
		glsl = &glsl_fill_outline_pulled,
		spirv = #load("spirv/FillOutlinePulledShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{SOURCE_ROWS_DEFINE},
		vertex_prelude = rows_buffer,
	),
}

// Not written after start.
programs_fill_outline_pattern_instanced := mln_gfx.Program {
	name                = "FillOutlinePatternInstancedShader",
	buffers             = fill_pattern_buffers[:],
	paint_params        = mln_gfx.Stages.Both,
	projection          = .Per_Draw,
	clip_layer_depth    = true,
	attributes          = []mln_gfx.Attribute{mln_engine.POS},
	instance_attributes = fill_outline_instance_attributes[:],
	textures            = fill_pattern_textures[:],
	properties          = fill_pattern_properties[:],
	defines             = fill_defines[:],
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline_pattern_instanced,
		msl = &msl_fill_outline_pattern_instanced,
		hlsl = &hlsl_fill_outline_pattern_instanced,
		glsl = &glsl_fill_outline_pattern_instanced,
		glsl_es = &glsl_fill_outline_pattern_instanced_es,
		spirv = #load("spirv/FillOutlinePatternInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{SOURCE_ROWS_DEFINE},
		vertex_prelude = rows_texture,
	),
}

// `programs_fill_outline_pattern_instanced` on devices that can read paint directly from a storage
// buffer. Not written after start.
programs_fill_outline_pattern_instanced_buffer := rows_buffer_program(
	programs_fill_outline_pattern_instanced,
	"FillOutlinePatternInstancedBufferShader",
	[]mln_gfx.Program_Buffer{fill_pattern_buffers[0], fill_pattern_buffers[1], fill_pattern_buffers[2], row_buffer},
	fill_pattern_buffer_textures[:],
	rows_buffer,
	#load("spirv/FillOutlinePatternInstancedBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)
