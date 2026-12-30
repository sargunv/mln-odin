package mln_builtins

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// The define of the line programs' variants that color along a gradient.
@(private = "file")
LINE_GRADIENT_DEFINE :: "LINE_GRADIENT"

// The define of the line programs' variants that draw lines at their height.
@(private = "file")
LINE_HEIGHT_DEFINE :: "LINE_HEIGHT"

// The defines of the line programs that support `line-gradient`.
@(private = "file", rodata)
line_gradient_defines := [?]string {
	"TILE_CLIP",
	LINE_GRADIENT_DEFINE,
	LINE_HEIGHT_DEFINE,
	mln_engine.SHADOWS_DEFINE,
	SOURCE_ROWS_DEFINE,
}

// The defines of the line pattern program.
@(private = "file", rodata)
line_pattern_defines := [?]string{"TILE_CLIP", LINE_HEIGHT_DEFINE, mln_engine.SHADOWS_DEFINE, SOURCE_ROWS_DEFINE}

// The defines that the sources of the programs of map lines have.
@(private = "file", rodata)
line_source_defines := [?]string{SOURCE_ROWS_DEFINE}

// The defines that the programs of lines that face the viewport always set, and
// those of `line_source_defines`.
@(private = "file", rodata)
line_viewport_source_defines := [?]string{LINE_HEIGHT_DEFINE, SOURCE_ROWS_DEFINE}

// The define of the line programs' variants that clip to their tile.
//
// `port__layers__line__programs__const_asserts` checks it, and the three below,
// against the programs.
@(private)
LINE_PROGRAMS_TILE_CLIP :: mln_gfx.Define("TILE_CLIP")

// The define of the line programs' variants that color along a gradient.
@(private)
LINE_GRADIENT :: mln_gfx.Define(LINE_GRADIENT_DEFINE)

// The define of the line programs' variants that draw lines at their height, and
// clip them to their tile.
@(private)
LINE_HEIGHT :: mln_gfx.Define(LINE_HEIGHT_DEFINE)

// The define of the line programs' variants that sample the frame's shadow map.
@(private)
LINE_SHADOWS :: mln_gfx.Define(mln_engine.SHADOWS_DEFINE)

// The tile's color ramp texture, read under `LINE_GRADIENT`.
@(private = "file")
LINE_COLOR_RAMP :: mln_gfx.Program_Texture {
	name     = "color_ramp",
	read     = .Filtered,
	stages   = .Fragment,
	variants = LINE_GRADIENT_DEFINE,
}

// A line program's buffer of draws, of `block`s: the draws of a layer's line
// programs write one buffer of draws and one of tiles.
@(private = "file", require_results)
line_drawable :: proc "contextless" (block: ^mln_gfx.Block) -> mln_gfx.Program_Buffer {
	return mln_gfx.program_buffer_shared_with_fragment(
		mln_gfx.program_buffer_union_storage(block, Line_Drawable_Union_UBO, "drawableVector", .Vertex),
	)
}

// A line program's buffer of tiles, of `block`s.
@(private = "file", require_results)
line_tile_props :: proc "contextless" (block: ^mln_gfx.Block) -> mln_gfx.Program_Buffer {
	return mln_gfx.program_buffer_union_storage(block, Line_Tile_Props_Union_UBO, "tilePropsVector", .Fragment)
}

// Not written after start.
@(private = "file")
line_props := mln_gfx.program_buffer_uniform(&line_evaluated_props_ubo_block, "props", 0, .Both)

// Not written after start.
@(private = "file")
line_shadow := mln_gfx.program_buffer_only_in(
	mln_gfx.program_buffer_uniform(&line_shadow_ubo_block, "shadow", 1, .Both),
	mln_engine.SHADOWS_DEFINE,
)

// A vertex's position, doubled, with its round and up flags in the low
// bits.
@(private = "file")
LINE_POS_NORMAL :: mln_gfx.Attribute {
	name     = "pos_normal",
	format   = .Short2,
	variants = mln_gfx.Variants_All{},
}

// The extrusion and offset directions at a map vertex.
@(private = "file")
LINE_DATA :: mln_gfx.Attribute {
	name     = "data",
	format   = .Byte4,
	variants = mln_gfx.Variants_All{},
}

// Where a vertex is on the painted path, which dashes and image patterns repeat
// along (`Line_Path_Vertex`).
@(private = "file")
LINE_PATH :: mln_gfx.Attribute {
	name     = "path",
	format   = .Float3,
	variants = mln_gfx.Variants_All{},
}

// A vertex's progress along its clipped line, and the row of the tile's
// color ramp that covers the clipped line.
@(private = "file")
LINE_PROGRESS :: mln_gfx.Attribute {
	name     = "progress",
	format   = .Float2,
	variants = LINE_GRADIENT_DEFINE,
}

// A raised vertex's height in meters.
@(private = "file")
LINE_HEIGHTS :: mln_gfx.Attribute {
	name     = "height",
	format   = .Float,
	variants = LINE_HEIGHT_DEFINE,
}

// How the corner of a vertex that faces the viewport joins (`Viewport_Vertex`).
@(private = "file")
LINE_JOIN :: mln_gfx.Attribute {
	name     = "join_data",
	format   = .U_Short4,
	variants = mln_gfx.Variants_All{},
}

// The points before and after a corner.
@(private = "file")
LINE_NEIGHBORS :: mln_gfx.Attribute {
	name     = "neighbors",
	format   = .Short4,
	variants = mln_gfx.Variants_All{},
}

// How far those points are.
@(private = "file")
LINE_LENGTHS :: mln_gfx.Attribute {
	name     = "lengths",
	format   = .Float2,
	variants = mln_gfx.Variants_All{},
}

// The heights in meters of the points before, at and after a corner.
@(private = "file")
LINE_VIEWPORT_HEIGHTS :: mln_gfx.Attribute {
	name     = "heights",
	format   = .Float3,
	variants = mln_gfx.Variants_All{},
}

// Not written after start.
programs_line := mln_gfx.Program {
	name             = "LineShader",
	buffers          = []mln_gfx.Program_Buffer{line_drawable(&line_drawable_ubo_block), line_props, line_shadow},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute{ROW_FEATURE, LINE_POS_NORMAL, LINE_DATA, LINE_PROGRESS, LINE_HEIGHTS},
	textures         = []mln_gfx.Program_Texture {
		LINE_COLOR_RAMP,
		mln_engine.SHADOW_MAP,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		ROW_TEXTURE,
	},
	properties       = []mln_gfx.Property{"color", "blur", "opacity", "gapwidth", "offset", "width"},
	defines          = line_gradient_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_line,
		msl = &msl_line,
		hlsl = &hlsl_line,
		glsl = &glsl_line,
		glsl_es = &glsl_line_es,
		spirv = #load("spirv/LineShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = line_source_defines[:],
		vertex_prelude = rows_texture,
	),
}

// `programs_line` on devices that can read paint directly from a
// storage buffer. Not written after start.
programs_line_buffer := rows_buffer_program(
	programs_line,
	"LineBufferShader",
	[]mln_gfx.Program_Buffer{line_drawable(&line_drawable_ubo_block), line_props, line_shadow, row_buffer},
	[]mln_gfx.Program_Texture{LINE_COLOR_RAMP, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/LineBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// The same of lines that face the viewport, whose sources share the `TILE_CLIP`
// and `SHADOWS` conditionals and which bind nothing that enables a shadow
// variant. Not written after start.
programs_line_viewport := mln_gfx.Program {
	name             = "LineViewportShader",
	buffers          = []mln_gfx.Program_Buffer{line_drawable(&line_drawable_ubo_block), line_props},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		ROW_FEATURE,
		LINE_POS_NORMAL,
		LINE_JOIN,
		LINE_NEIGHBORS,
		LINE_LENGTHS,
		LINE_PROGRESS,
		LINE_VIEWPORT_HEIGHTS,
	},
	textures         = []mln_gfx.Program_Texture {
		LINE_COLOR_RAMP,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		ROW_TEXTURE,
	},
	properties       = []mln_gfx.Property{"color", "blur", "opacity", "gapwidth", "offset", "width"},
	defines          = line_gradient_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_line_viewport,
		msl = &msl_line_viewport,
		hlsl = &hlsl_line_viewport,
		glsl = &glsl_line_viewport,
		glsl_es = &glsl_line_viewport_es,
		spirv = #load("spirv/LineViewportShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = line_viewport_source_defines[:],
		vertex_prelude = rows_texture,
	),
}

// `programs_line_viewport` on devices that can read paint directly from a
// storage buffer. Not written after start.
programs_line_viewport_buffer := rows_buffer_program(
	programs_line_viewport,
	"LineViewportBufferShader",
	[]mln_gfx.Program_Buffer{line_drawable(&line_drawable_ubo_block), line_props, row_buffer},
	[]mln_gfx.Program_Texture{LINE_COLOR_RAMP},
	rows_buffer,
	#load("spirv/LineViewportBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Not written after start.
programs_line_pattern := mln_gfx.Program {
	name             = "LinePatternShader",
	buffers          = []mln_gfx.Program_Buffer {
		line_drawable(&line_pattern_drawable_ubo_block),
		line_tile_props(&line_pattern_tile_props_ubo_block),
		line_props,
		line_shadow,
	},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute{ROW_FEATURE, LINE_POS_NORMAL, LINE_DATA, LINE_PATH, LINE_HEIGHTS},
	textures         = []mln_gfx.Program_Texture {
		IMAGE,
		mln_engine.SHADOW_MAP,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		ROW_TEXTURE,
	},
	properties       = []mln_gfx.Property {
		"blur",
		"opacity",
		"gapwidth",
		"offset",
		"width",
		"pattern_from",
		"pattern_to",
	},
	defines          = line_pattern_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_line_pattern,
		msl = &msl_line_pattern,
		hlsl = &hlsl_line_pattern,
		glsl = &glsl_line_pattern,
		glsl_es = &glsl_line_pattern_es,
		spirv = #load("spirv/LinePatternShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = line_source_defines[:],
		vertex_prelude = rows_texture,
	),
}

// `programs_line_pattern` on devices that can read paint directly from a
// storage buffer. Not written after start.
programs_line_pattern_buffer := rows_buffer_program(
	programs_line_pattern,
	"LinePatternBufferShader",
	[]mln_gfx.Program_Buffer {
		line_drawable(&line_pattern_drawable_ubo_block),
		line_tile_props(&line_pattern_tile_props_ubo_block),
		line_props,
		line_shadow,
		row_buffer,
	},
	[]mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/LinePatternBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// The same of lines that face the viewport, whose sources share the `TILE_CLIP`
// and `SHADOWS` conditionals and which bind nothing that enables a shadow
// variant. Not written after start.
programs_line_pattern_viewport := mln_gfx.Program {
	name             = "LinePatternViewportShader",
	buffers          = []mln_gfx.Program_Buffer {
		line_drawable(&line_pattern_drawable_ubo_block),
		line_tile_props(&line_pattern_tile_props_ubo_block),
		line_props,
	},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		ROW_FEATURE,
		LINE_POS_NORMAL,
		LINE_JOIN,
		LINE_NEIGHBORS,
		LINE_LENGTHS,
		LINE_PATH,
		LINE_VIEWPORT_HEIGHTS,
	},
	textures         = []mln_gfx.Program_Texture {
		IMAGE,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		mln_gfx.PROGRAM_TEXTURE_UNUSED,
		ROW_TEXTURE,
	},
	properties       = []mln_gfx.Property {
		"blur",
		"opacity",
		"gapwidth",
		"offset",
		"width",
		"pattern_from",
		"pattern_to",
	},
	defines          = line_pattern_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_line_pattern_viewport,
		msl = &msl_line_pattern_viewport,
		hlsl = &hlsl_line_pattern_viewport,
		glsl = &glsl_line_pattern_viewport,
		glsl_es = &glsl_line_pattern_viewport_es,
		spirv = #load("spirv/LinePatternViewportShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = line_viewport_source_defines[:],
		vertex_prelude = rows_texture,
	),
}

// `programs_line_pattern_viewport` on devices that can read paint directly from a
// storage buffer. Not written after start.
programs_line_pattern_viewport_buffer := rows_buffer_program(
	programs_line_pattern_viewport,
	"LinePatternViewportBufferShader",
	[]mln_gfx.Program_Buffer {
		line_drawable(&line_pattern_drawable_ubo_block),
		line_tile_props(&line_pattern_tile_props_ubo_block),
		line_props,
		row_buffer,
	},
	[]mln_gfx.Program_Texture{IMAGE},
	rows_buffer,
	#load("spirv/LinePatternViewportBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Not written after start.
programs_line_sdf := mln_gfx.Program {
	name             = "LineSDFShader",
	buffers          = []mln_gfx.Program_Buffer {
		line_drawable(&line_sdf_drawable_ubo_block),
		line_tile_props(&line_sdf_tile_props_ubo_block),
		line_props,
		line_shadow,
	},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		ROW_FEATURE,
		LINE_POS_NORMAL,
		LINE_DATA,
		LINE_PROGRESS,
		LINE_PATH,
		LINE_HEIGHTS,
	},
	textures         = []mln_gfx.Program_Texture{IMAGE, LINE_COLOR_RAMP, mln_engine.SHADOW_MAP, ROW_TEXTURE},
	properties       = []mln_gfx.Property {
		"color",
		"blur",
		"opacity",
		"gapwidth",
		"offset",
		"width",
		"floorwidth",
		"dasharray",
	},
	defines          = line_gradient_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_line_sdf,
		msl = &msl_line_sdf,
		hlsl = &hlsl_line_sdf,
		glsl = &glsl_line_sdf,
		glsl_es = &glsl_line_sdf_es,
		spirv = #load("spirv/LineSDFShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = line_source_defines[:],
		vertex_prelude = rows_texture,
	),
}

// `programs_line_sdf` on devices that can read paint directly from a
// storage buffer. Not written after start.
programs_line_sdf_buffer := rows_buffer_program(
	programs_line_sdf,
	"LineSDFBufferShader",
	[]mln_gfx.Program_Buffer {
		line_drawable(&line_sdf_drawable_ubo_block),
		line_tile_props(&line_sdf_tile_props_ubo_block),
		line_props,
		line_shadow,
		row_buffer,
	},
	[]mln_gfx.Program_Texture{IMAGE, LINE_COLOR_RAMP, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/LineSDFBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// The same of lines that face the viewport, whose sources share the `TILE_CLIP`
// and `SHADOWS` conditionals and which bind nothing that enables a shadow
// variant. Not written after start.
programs_line_sdf_viewport := mln_gfx.Program {
	name             = "LineSDFViewportShader",
	buffers          = []mln_gfx.Program_Buffer {
		line_drawable(&line_sdf_drawable_ubo_block),
		line_tile_props(&line_sdf_tile_props_ubo_block),
		line_props,
	},
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute {
		ROW_FEATURE,
		LINE_POS_NORMAL,
		LINE_JOIN,
		LINE_NEIGHBORS,
		LINE_LENGTHS,
		LINE_PROGRESS,
		LINE_PATH,
		LINE_VIEWPORT_HEIGHTS,
	},
	textures         = []mln_gfx.Program_Texture{IMAGE, LINE_COLOR_RAMP, mln_gfx.PROGRAM_TEXTURE_UNUSED, ROW_TEXTURE},
	properties       = []mln_gfx.Property {
		"color",
		"blur",
		"opacity",
		"gapwidth",
		"offset",
		"width",
		"floorwidth",
		"dasharray",
	},
	defines          = line_gradient_defines[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_line_sdf_viewport,
		msl = &msl_line_sdf_viewport,
		hlsl = &hlsl_line_sdf_viewport,
		glsl = &glsl_line_sdf_viewport,
		glsl_es = &glsl_line_sdf_viewport_es,
		spirv = #load("spirv/LineSDFViewportShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = line_viewport_source_defines[:],
		vertex_prelude = rows_texture,
	),
}

// `programs_line_sdf_viewport` on devices that can read paint directly from a
// storage buffer. Not written after start.
programs_line_sdf_viewport_buffer := rows_buffer_program(
	programs_line_sdf_viewport,
	"LineSDFViewportBufferShader",
	[]mln_gfx.Program_Buffer {
		line_drawable(&line_sdf_drawable_ubo_block),
		line_tile_props(&line_sdf_tile_props_ubo_block),
		line_props,
		row_buffer,
	},
	[]mln_gfx.Program_Texture{IMAGE, LINE_COLOR_RAMP},
	rows_buffer,
	#load("spirv/LineSDFViewportBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)
