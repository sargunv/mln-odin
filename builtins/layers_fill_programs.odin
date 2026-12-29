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

@(private = "file")
FILL_COLOR :: mln_gfx.Attribute {
	name     = "color",
	format   = .Float4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_OPACITY :: mln_gfx.Attribute {
	name     = "opacity",
	format   = .Float2,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_OUTLINE_COLOR :: mln_gfx.Attribute {
	name     = "outline_color",
	format   = .Float4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_PATTERN_FROM :: mln_gfx.Attribute {
	name     = "pattern_from",
	format   = .U_Short4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_PATTERN_TO :: mln_gfx.Attribute {
	name     = "pattern_to",
	format   = .U_Short4,
	variants = mln_gfx.Variants_All{},
}

// The pixel ratio of a feature's pattern image, in the first of two floats as
// the other float properties' attributes are.
@(private = "file")
FILL_PATTERN_PIXEL_RATIO :: mln_gfx.Attribute {
	name     = "pattern_pixel_ratio",
	format   = .Float2,
	variants = mln_gfx.Variants_All{},
}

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
	variants = mln_gfx.Variants_All{},
}

// How an outline instance's vertex and its segment's end move with the
// corner distance.
@(private = "file")
FILL_OUTLINE_POS_ARC :: mln_gfx.Attribute {
	name     = "outline_pos_arc",
	format   = .Short4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_OUTLINE_END_ARC :: mln_gfx.Attribute {
	name     = "outline_end_arc",
	format   = .Short4,
	variants = mln_gfx.Variants_All{},
}

// The arcs are properties of the programs that read them, so that a bucket
// whose fills don't round draws a variant that reads them "from their
// uniforms": it declares and binds no arcs, and its vertices stay put.

// Not written after start.
@(private = "file")
fill_properties := [?]mln_gfx.Property{"color", "opacity", "arc"}

// Not written after start.
@(private = "file")
fill_outline_properties := [?]mln_gfx.Property{"opacity", "outline_color", "arc"}

// Not written after start.
@(private = "file")
fill_outline_pulled_properties := [?]mln_gfx.Property{"opacity", "outline_color"}

// Not written after start.
@(private = "file")
fill_outline_instanced_properties := [?]mln_gfx.Property {
	"opacity",
	"outline_color",
	"outline_pos_arc",
	"outline_end_arc",
}

// Not written after start.
@(private = "file")
fill_pattern_properties := [?]mln_gfx.Property {
	"color",
	"opacity",
	"pattern_from",
	"pattern_to",
	"pattern_pixel_ratio",
	"arc",
}

// Not written after start.
@(private = "file")
fill_outline_pattern_instanced_properties := [?]mln_gfx.Property {
	"color",
	"opacity",
	"pattern_from",
	"pattern_to",
	"pattern_pixel_ratio",
	"outline_pos_arc",
	"outline_end_arc",
}

// Not written after start.
programs_fill := mln_gfx.Program {
	name             = "FillShader",
	buffers          = fill_buffers[:],
	paint_params     = mln_gfx.Stages.Fragment,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute{mln_engine.POS, FILL_COLOR, FILL_OPACITY, FILL_ARC},
	properties       = fill_properties[:],
	defines          = tile_clip_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill,
		msl = &msl_fill,
		hlsl = &hlsl_fill,
		glsl = &glsl_fill,
		glsl_es = &glsl_fill_es,
		spirv = #load("spirv/FillShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_fill_outline := mln_gfx.Program {
	name             = "FillOutlineShader",
	buffers          = fill_outline_buffers[:],
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute{mln_engine.POS, FILL_OUTLINE_COLOR, FILL_OPACITY, FILL_ARC},
	properties       = fill_outline_properties[:],
	defines          = tile_clip_defines[:],
	// No MSL: Metal draws no lines wider than 1 px, so it draws every
	// outline as quads.
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline,
		hlsl = &hlsl_fill_outline,
		glsl = &glsl_fill_outline,
		glsl_es = &glsl_fill_outline_es,
		spirv = #load("spirv/FillOutlineShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_fill_pattern := mln_gfx.Program {
	name             = "FillPatternShader",
	buffers          = fill_pattern_buffers[:],
	paint_params     = mln_gfx.Stages.Fragment,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		mln_engine.POS,
		FILL_COLOR,
		FILL_PATTERN_FROM,
		FILL_PATTERN_TO,
		FILL_PATTERN_PIXEL_RATIO,
		FILL_OPACITY,
		FILL_ARC,
	},
	textures         = []mln_gfx.Program_Texture{IMAGE},
	properties       = fill_pattern_properties[:],
	defines          = tile_clip_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill_pattern,
		msl = &msl_fill_pattern,
		hlsl = &hlsl_fill_pattern,
		glsl = &glsl_fill_pattern,
		glsl_es = &glsl_fill_pattern_es,
		spirv = #load("spirv/FillPatternShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_fill_outline_pattern := mln_gfx.Program {
	name             = "FillOutlinePatternShader",
	buffers          = fill_pattern_buffers[:],
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		mln_engine.POS,
		FILL_COLOR,
		FILL_PATTERN_FROM,
		FILL_PATTERN_TO,
		FILL_PATTERN_PIXEL_RATIO,
		FILL_OPACITY,
		FILL_ARC,
	},
	textures         = []mln_gfx.Program_Texture{IMAGE},
	properties       = fill_pattern_properties[:],
	defines          = tile_clip_defines[:],
	// No MSL, as for `programs_fill_outline`.
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline_pattern,
		hlsl = &hlsl_fill_outline_pattern,
		glsl = &glsl_fill_outline_pattern,
		glsl_es = &glsl_fill_outline_pattern_es,
		spirv = #load("spirv/FillOutlinePatternShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_fill_outline_instanced := mln_gfx.Program {
	name                = "FillOutlineInstancedShader",
	buffers             = fill_outline_buffers[:],
	paint_params        = mln_gfx.Stages.Both,
	projection          = .Per_Draw,
	clip_layer_depth    = true,
	attributes          = []mln_gfx.Attribute{mln_engine.POS},
	instance_attributes = []mln_gfx.Attribute {
		FILL_OUTLINE_COLOR,
		FILL_OPACITY,
		FILL_OUTLINE_POS,
		FILL_OUTLINE_END,
		FILL_OUTLINE_POS_ARC,
		FILL_OUTLINE_END_ARC,
	},
	properties          = fill_outline_instanced_properties[:],
	defines             = tile_clip_defines[:],
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline_instanced,
		msl = &msl_fill_outline_instanced,
		hlsl = &hlsl_fill_outline_instanced,
		glsl = &glsl_fill_outline_instanced,
		glsl_es = &glsl_fill_outline_instanced_es,
		spirv = #load("spirv/FillOutlineInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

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
			mln_gfx.program_buffer_vertices("outlinePaint", 2, .Float),
			mln_gfx.Variants_Per_Vertex{},
		),
	},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	properties       = fill_outline_pulled_properties[:],
	defines          = tile_clip_defines[:],
	// No GL ES, whose vertex stages read no storage buffers.
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline_pulled,
		msl = &msl_fill_outline_pulled,
		hlsl = &hlsl_fill_outline_pulled,
		glsl = &glsl_fill_outline_pulled,
		spirv = #load("spirv/FillOutlinePulledShader.br") when mln_gfx.FEATURE_SPIRV else nil,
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
	instance_attributes = []mln_gfx.Attribute {
		FILL_COLOR,
		FILL_PATTERN_FROM,
		FILL_PATTERN_TO,
		FILL_PATTERN_PIXEL_RATIO,
		FILL_OPACITY,
		FILL_OUTLINE_POS,
		FILL_OUTLINE_END,
		FILL_OUTLINE_POS_ARC,
		FILL_OUTLINE_END_ARC,
	},
	textures            = []mln_gfx.Program_Texture{IMAGE},
	properties          = fill_outline_pattern_instanced_properties[:],
	defines             = tile_clip_defines[:],
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_fill_outline_pattern_instanced,
		msl = &msl_fill_outline_pattern_instanced,
		hlsl = &hlsl_fill_outline_pattern_instanced,
		glsl = &glsl_fill_outline_pattern_instanced,
		glsl_es = &glsl_fill_outline_pattern_instanced_es,
		spirv = #load("spirv/FillOutlinePatternInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}
