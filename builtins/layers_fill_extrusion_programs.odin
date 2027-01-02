package mln_builtins

// The fill extrusions' programs.

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// The fill extrusions' buffers. The uniform block is at slot 1, which
// leaves slot 0 for the pattern's tiles. The fragment stages read the
// uniform block too: the patterns', and those of the variants that color by
// elevation, which light each fragment. Not written after start.
@(private = "file")
fill_extrusion_drawable := mln_gfx.program_buffer_shared_with_fragment(
	mln_gfx.program_buffer_storage(&fill_extrusion_drawable_ubo_block, "drawableVector", .Vertex),
)

// Not written after start.
@(private = "file")
fill_extrusion_props := mln_gfx.program_buffer_uniform(&fill_extrusion_props_ubo_block, "props", 1, .Both)

// The define of the roofs' and walls' variants that darken the walls near
// the ground, by the props' wall occlusion.
@(private)
WALL_OCCLUSION_DEFINE :: "WALL_OCCLUSION"

// The define of the variants that draw one part of a tile alone. Only partial
// fallbacks need a fragment discard: whole tiles can use early depth rejection
// even when other tiles of the layer are clipped.
@(private)
PARTIAL_TILE_DEFINE :: "PARTIAL_TILE"

// The define of the variants of the programs that draw roofs and walls in one
// mesh that write only depth, before a translucent layer draws in color and into
// the shadow map: they skip the color, its light and the fog.
@(private)
DEPTH_ONLY_DEFINE :: "DEPTH_ONLY"

// The defines that the text of the roofs and walls drawn apart tests.
@(private = "file", rodata)
fill_extrusion_defines := [?]string{PARTIAL_TILE_DEFINE, WALL_OCCLUSION_DEFINE, SOURCE_ROWS_DEFINE}

// The defines that the text of the roofs and walls in one mesh tests.
@(private = "file", rodata)
fill_extrusion_unified_text_defines := [?]string {
	PARTIAL_TILE_DEFINE,
	WALL_OCCLUSION_DEFINE,
	DEPTH_ONLY_DEFINE,
	SOURCE_ROWS_DEFINE,
}

// The define of the variant of `programs_fill_extrusion_ground_occlusion` that
// darkens the frame by what the other drew into the layer's target.
@(private)
OCCLUSION_RESOLVE_DEFINE :: "OCCLUSION_RESOLVE"

// Not written after start.
@(private = "file")
fill_extrusion_buffers := [?]mln_gfx.Program_Buffer{fill_extrusion_drawable, fill_extrusion_props}

// Not written after start.
@(private = "file")
fill_extrusion_pattern_buffers := [?]mln_gfx.Program_Buffer {
	fill_extrusion_drawable,
	mln_gfx.program_buffer_storage(&fill_extrusion_tile_props_ubo_block, "tilePropsVector", .Both),
	fill_extrusion_props,
}

// The ground occlusion's buffers: its vertex stage reads the base, height
// and opacity of the layer's values. Not written after start.
@(private = "file")
fill_extrusion_ground_occlusion_buffers := [?]mln_gfx.Program_Buffer {
	fill_extrusion_drawable,
	mln_gfx.program_buffer_uniform(&fill_extrusion_props_ubo_block, "props", 1, .Vertex),
}

// The buffers of the programs that read the rows from a buffer. Not written after
// start.
@(private = "file")
fill_extrusion_row_buffers := [?]mln_gfx.Program_Buffer{fill_extrusion_drawable, fill_extrusion_props, row_buffer}

// Not written after start.
@(private = "file")
fill_extrusion_pattern_row_buffers := [?]mln_gfx.Program_Buffer {
	fill_extrusion_pattern_buffers[0],
	fill_extrusion_pattern_buffers[1],
	fill_extrusion_pattern_buffers[2],
	row_buffer,
}

// Not written after start.
@(private = "file")
fill_extrusion_ground_occlusion_row_buffers := [?]mln_gfx.Program_Buffer {
	fill_extrusion_ground_occlusion_buffers[0],
	fill_extrusion_ground_occlusion_buffers[1],
	row_buffer,
}

// What the ground occlusion's draws into the layer's target drew, which
// its resolve darkens the frame by.
@(private)
GROUND_OCCLUSION :: mln_gfx.Program_Texture {
	name     = "ground_occlusion",
	read     = .Filtered,
	stages   = .Fragment,
	variants = OCCLUSION_RESOLVE_DEFINE,
}

// The defines that the ground occlusion's text tests.
@(private = "file", rodata)
fill_extrusion_ground_occlusion_defines := [?]string{PARTIAL_TILE_DEFINE, SOURCE_ROWS_DEFINE}

// The defines of the programs that color their roofs or walls.
@(private = "file", rodata)
fill_extrusion_color_defines := [?]string {
	PARTIAL_TILE_DEFINE,
	ELEVATION_COLOR_DEFINE,
	PITCHED_ROOFS_DEFINE,
	WALL_OCCLUSION_DEFINE,
	mln_engine.SHADOWS_DEFINE,
	SOURCE_ROWS_DEFINE,
}

// The defines of the programs that draw flat roofs and walls in one mesh.
@(private = "file", rodata)
fill_extrusion_unified_defines := [?]string {
	PARTIAL_TILE_DEFINE,
	ELEVATION_COLOR_DEFINE,
	WALL_OCCLUSION_DEFINE,
	mln_engine.SHADOWS_DEFINE,
	DEPTH_ONLY_DEFINE,
	SOURCE_ROWS_DEFINE,
}

// The defines of the pattern programs, which don't color by elevation.
@(private = "file", rodata)
fill_extrusion_pattern_defines := [?]string {
	PARTIAL_TILE_DEFINE,
	PITCHED_ROOFS_DEFINE,
	WALL_OCCLUSION_DEFINE,
	mln_engine.SHADOWS_DEFINE,
	SOURCE_ROWS_DEFINE,
}

// The defines of the variants.
// `port__layers__fill_extrusion__programs__const_asserts` looks them up in the
// programs.

// The define of the variants that draw one part of a tile alone.
@(private)
PARTIAL_TILE :: mln_gfx.Define(PARTIAL_TILE_DEFINE)

// The define of the variants that color by elevation.
@(private)
ELEVATION_COLOR :: mln_gfx.Define(ELEVATION_COLOR_DEFINE)

// The define of the variants that draw a bucket with roofs that aren't flat.
@(private)
PITCHED_ROOFS :: mln_gfx.Define(PITCHED_ROOFS_DEFINE)

// The define of the walls' variants that darken near the ground.
@(private)
WALL_OCCLUSION :: mln_gfx.Define(WALL_OCCLUSION_DEFINE)

// The define of the variants that receive directional shadows.
@(private)
SHADOWS :: mln_gfx.Define(mln_engine.SHADOWS_DEFINE)

// The define of the variants that write only depth.
@(private)
DEPTH_ONLY :: mln_gfx.Define(DEPTH_ONLY_DEFINE)

// The define of the ground occlusion's resolve variant.
@(private)
OCCLUSION_RESOLVE :: mln_gfx.Define(OCCLUSION_RESOLVE_DEFINE)

// The runs of colors by elevation (layers_fill_extrusion_elevation.odin), which
// the variants that color by elevation read.
@(private)
ELEVATION_COLORS :: mln_gfx.Program_Texture {
	name     = "elevation_colors",
	read     = .Texels,
	stages   = .Fragment,
	variants = ELEVATION_COLOR_DEFINE,
}

// The define of the programs' variants that draw a bucket with roofs that
// aren't flat: they read where each vertex is on its roof.
@(private)
PITCHED_ROOFS_DEFINE :: "PITCHED_ROOFS"

// Where a vertex is on its roof (`Fill_Extrusion_Roof_Vertex`);
// for a wall, its outline vertex.
@(private = "file")
FILL_EXTRUSION_ROOF :: mln_gfx.Attribute {
	name     = "roof",
	format   = .U_Short4,
	variants = PITCHED_ROOFS_DEFINE,
}

@(private = "file")
FILL_EXTRUSION_DECIMALS_ED :: mln_gfx.Attribute {
	name     = "decimals_ed",
	format   = .U_Short2,
	variants = mln_gfx.Variants_All{},
}

// A wall instance's outline vertex, and the outline vertex after it.
@(private = "file")
FILL_EXTRUSION_OUTLINE_POS :: mln_gfx.Attribute {
	name     = "outline_pos",
	format   = .Short2,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_EXTRUSION_NEXT_OUTLINE_POS :: mln_gfx.Attribute {
	name     = "next_outline_pos",
	format   = .Short2,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_EXTRUSION_NEXT_DECIMALS_ED :: mln_gfx.Attribute {
	name     = "next_decimals_ed",
	format   = .U_Short2,
	variants = mln_gfx.Variants_All{},
}

// The polygon's anchor height and, with wall occlusion, the ground at
// both ends of the wall. A scalar binding supplies just the anchor.
@(private = "file")
WALL_GROUND :: mln_gfx.Attribute {
	name     = "ground_height",
	format   = .Float3,
	variants = mln_gfx.Variants_Standing{},
}

// The normal of a wall's end and which end of the wall it is, 0 for a roof, and
// then the feature's row, in 16 bits (`Extrusion_Unified_Vertex`).
@(private = "file")
FILL_EXTRUSION_NORMAL_T :: mln_gfx.Attribute {
	name     = "normal_t",
	format   = .U_Short2,
	variants = mln_gfx.Variants_All{},
}

// The polygon's anchor height and, with wall occlusion, the ground at the
// vertex.
@(private = "file")
UNIFIED_GROUND :: mln_gfx.Attribute {
	name     = "ground_height",
	format   = .Float2,
	variants = mln_gfx.Variants_Standing{},
}

// Not written after start.
@(private = "file")
fill_extrusion_properties := [?]mln_gfx.Property{"base", "color", "height", "opacity", "roof_height"}

// The roofs' properties: the walls', and the roofs' color. Not written after
// start.
@(private = "file")
fill_extrusion_roof_properties := [?]mln_gfx.Property {
	"base",
	"color",
	"height",
	"opacity",
	"roof_height",
	"roof_color",
}

// The properties of the programs that draw flat roofs and walls in one mesh. Not
// written after start.
@(private = "file")
fill_extrusion_unified_properties := [?]mln_gfx.Property{"base", "color", "height", "opacity", "roof_color"}

// Not written after start.
@(private = "file")
fill_extrusion_pattern_properties := [?]mln_gfx.Property {
	"base",
	"height",
	"opacity",
	"pattern_from",
	"pattern_to",
	"pattern_pixel_ratio",
	"roof_height",
}

// Not written after start.
programs_fill_extrusion := mln_gfx.Program {
	name         = "FillExtrusionShader",
	buffers      = fill_extrusion_buffers[:],
	paint_params = mln_gfx.Stages.Fragment,
	projection   = .Per_Draw,
	attributes   = []mln_gfx.Attribute {
		mln_engine.POS,
		FILL_EXTRUSION_DECIMALS_ED,
		ROW_FEATURE,
		mln_engine.GROUND_HEIGHT,
		FILL_EXTRUSION_ROOF,
	},
	textures     = []mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP, ROW_TEXTURE},
	properties   = fill_extrusion_roof_properties[:],
	defines      = fill_extrusion_color_defines[:],
	sources      = mln_gfx.sources_make(
		vertex_prelude = rows_texture,
		wgsl = &wgsl_fill_extrusion,
		msl = &msl_fill_extrusion,
		hlsl = &hlsl_fill_extrusion,
		glsl = &glsl_fill_extrusion,
		glsl_es = &glsl_fill_extrusion_es,
		spirv = #load("spirv/FillExtrusionShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

// `programs_fill_extrusion` of devices that read the rows from a buffer. Not written
// after start.
programs_fill_extrusion_buffer := rows_buffer_program(
	programs_fill_extrusion,
	"FillExtrusionBufferShader",
	fill_extrusion_row_buffers[:],
	[]mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/FillExtrusionBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Not written after start.
programs_fill_extrusion_instanced := mln_gfx.Program {
	name                = "FillExtrusionInstancedShader",
	buffers             = fill_extrusion_buffers[:],
	paint_params        = mln_gfx.Stages.Fragment,
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{mln_engine.POS},
	instance_attributes = []mln_gfx.Attribute {
		FILL_EXTRUSION_OUTLINE_POS,
		FILL_EXTRUSION_DECIMALS_ED,
		ROW_FEATURE,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
		FILL_EXTRUSION_NEXT_DECIMALS_ED,
		WALL_GROUND,
		FILL_EXTRUSION_ROOF,
	},
	textures            = []mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP, ROW_TEXTURE},
	properties          = fill_extrusion_properties[:],
	defines             = fill_extrusion_color_defines[:],
	sources             = mln_gfx.sources_make(
		vertex_prelude = rows_texture,
		wgsl = &wgsl_fill_extrusion_instanced,
		msl = &msl_fill_extrusion_instanced,
		hlsl = &hlsl_fill_extrusion_instanced,
		glsl = &glsl_fill_extrusion_instanced,
		glsl_es = &glsl_fill_extrusion_instanced_es,
		spirv = #load("spirv/FillExtrusionInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

// `programs_fill_extrusion_instanced` of devices that read the rows from a buffer. Not written
// after start.
programs_fill_extrusion_instanced_buffer := rows_buffer_program(
	programs_fill_extrusion_instanced,
	"FillExtrusionInstancedBufferShader",
	fill_extrusion_row_buffers[:],
	[]mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/FillExtrusionInstancedBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// The walls of `programs_fill_extrusion_instanced` with every attribute per
// vertex, for walls whose quads are in the vertex buffer. Not written after
// start.
programs_fill_extrusion_wall := mln_gfx.Program {
	name         = "FillExtrusionWallShader",
	buffers      = fill_extrusion_buffers[:],
	paint_params = mln_gfx.Stages.Fragment,
	projection   = .Per_Draw,
	attributes   = []mln_gfx.Attribute {
		mln_engine.POS,
		FILL_EXTRUSION_OUTLINE_POS,
		FILL_EXTRUSION_DECIMALS_ED,
		ROW_FEATURE,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
		FILL_EXTRUSION_NEXT_DECIMALS_ED,
		WALL_GROUND,
		FILL_EXTRUSION_ROOF,
	},
	textures     = []mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP, ROW_TEXTURE},
	properties   = fill_extrusion_properties[:],
	defines      = fill_extrusion_color_defines[:],
	// The instanced walls' text with every attribute per vertex, for walls
	// that draw as indexed quads of their own: on devices that don't pull
	// vertices from storage buffers or that rasterize on the CPU.
	sources      = mln_gfx.sources_make(
		vertex_prelude = rows_texture,
		wgsl = &wgsl_fill_extrusion_instanced,
		msl = &msl_fill_extrusion_instanced,
		hlsl = &hlsl_fill_extrusion_instanced,
		glsl = &glsl_fill_extrusion_instanced,
		glsl_es = &glsl_fill_extrusion_instanced_es,
		spirv = #load("spirv/FillExtrusionInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

// `programs_fill_extrusion_wall` of devices that read the rows from a buffer. Not written
// after start.
programs_fill_extrusion_wall_buffer := rows_buffer_program(
	programs_fill_extrusion_wall,
	"FillExtrusionWallBufferShader",
	fill_extrusion_row_buffers[:],
	[]mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/FillExtrusionInstancedBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Flat roofs and their walls in one mesh without vertex attributes: a vertex
// reads its outline vertex, a wall's next one and their paint row from storage
// buffers, by its index (`build_unified_pulled_indices`). Not written after
// start.
programs_fill_extrusion_pulled := mln_gfx.Program {
	name         = "FillExtrusionPulledShader",
	buffers      = []mln_gfx.Program_Buffer {
		fill_extrusion_buffers[0],
		fill_extrusion_buffers[1],
		mln_gfx.program_buffer_vertices("wallVertices", 0, .Uint),
		mln_gfx.program_buffer_only_in(
			mln_gfx.program_buffer_vertices("featureRows", 1, .Float4),
			mln_gfx.Variants_Per_Vertex{},
		),
		mln_gfx.program_buffer_only_in(
			mln_gfx.program_buffer_vertices("wallHeights", 2, .Float),
			mln_gfx.Variants_Standing{},
		),
	},
	paint_params = mln_gfx.Stages.Fragment,
	projection   = .Per_Draw,
	textures     = []mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP},
	properties   = fill_extrusion_unified_properties[:],
	defines      = fill_extrusion_unified_defines[:],
	// No GL ES, whose vertex stages read no storage buffers.
	sources      = mln_gfx.sources_make(
		vertex_prelude = rows_buffer,
		wgsl = &wgsl_fill_extrusion_pulled,
		msl = &msl_fill_extrusion_pulled,
		hlsl = &hlsl_fill_extrusion_pulled,
		glsl = &glsl_fill_extrusion_pulled,
		spirv = #load("spirv/FillExtrusionPulledShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_unified_text_defines[:],
	),
}

// Flat roofs and their walls in one mesh of compact vertices
// (`Extrusion_Unified_Vertex`), for devices whose vertex stages read no storage
// buffers. Not written after start.
programs_fill_extrusion_unified := mln_gfx.Program {
	name         = "FillExtrusionUnifiedShader",
	buffers      = fill_extrusion_buffers[:],
	paint_params = mln_gfx.Stages.Fragment,
	projection   = .Per_Draw,
	attributes   = []mln_gfx.Attribute{mln_engine.POS, FILL_EXTRUSION_NORMAL_T, UNIFIED_GROUND},
	textures     = []mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP, ROW_TEXTURE},
	properties   = fill_extrusion_unified_properties[:],
	defines      = fill_extrusion_unified_defines[:],
	sources      = mln_gfx.sources_make(
		vertex_prelude = rows_texture,
		wgsl = &wgsl_fill_extrusion_unified,
		msl = &msl_fill_extrusion_unified,
		hlsl = &hlsl_fill_extrusion_unified,
		glsl = &glsl_fill_extrusion_unified,
		glsl_es = &glsl_fill_extrusion_unified_es,
		spirv = #load("spirv/FillExtrusionUnifiedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_unified_text_defines[:],
	),
}

// Not written after start.
programs_fill_extrusion_pattern := mln_gfx.Program {
	name         = "FillExtrusionPatternShader",
	buffers      = fill_extrusion_pattern_buffers[:],
	paint_params = mln_gfx.Stages.Fragment,
	projection   = .Per_Draw,
	attributes   = []mln_gfx.Attribute {
		mln_engine.POS,
		FILL_EXTRUSION_DECIMALS_ED,
		ROW_FEATURE,
		mln_engine.GROUND_HEIGHT,
		FILL_EXTRUSION_ROOF,
	},
	textures     = []mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP, ROW_TEXTURE},
	properties   = fill_extrusion_pattern_properties[:],
	defines      = fill_extrusion_pattern_defines[:],
	sources      = mln_gfx.sources_make(
		vertex_prelude = rows_texture,
		wgsl = &wgsl_fill_extrusion_pattern,
		msl = &msl_fill_extrusion_pattern,
		hlsl = &hlsl_fill_extrusion_pattern,
		glsl = &glsl_fill_extrusion_pattern,
		glsl_es = &glsl_fill_extrusion_pattern_es,
		spirv = #load("spirv/FillExtrusionPatternShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

// `programs_fill_extrusion_pattern` of devices that read the rows from a buffer. Not written
// after start.
programs_fill_extrusion_pattern_buffer := rows_buffer_program(
	programs_fill_extrusion_pattern,
	"FillExtrusionPatternBufferShader",
	fill_extrusion_pattern_row_buffers[:],
	[]mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/FillExtrusionPatternBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// Not written after start.
programs_fill_extrusion_pattern_instanced := mln_gfx.Program {
	name                = "FillExtrusionPatternInstancedShader",
	buffers             = fill_extrusion_pattern_buffers[:],
	paint_params        = mln_gfx.Stages.Fragment,
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{mln_engine.POS},
	instance_attributes = []mln_gfx.Attribute {
		FILL_EXTRUSION_OUTLINE_POS,
		FILL_EXTRUSION_DECIMALS_ED,
		ROW_FEATURE,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
		FILL_EXTRUSION_NEXT_DECIMALS_ED,
		WALL_GROUND,
		FILL_EXTRUSION_ROOF,
	},
	textures            = []mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP, ROW_TEXTURE},
	properties          = fill_extrusion_pattern_properties[:],
	defines             = fill_extrusion_pattern_defines[:],
	sources             = mln_gfx.sources_make(
		vertex_prelude = rows_texture,
		wgsl = &wgsl_fill_extrusion_pattern_instanced,
		msl = &msl_fill_extrusion_pattern_instanced,
		hlsl = &hlsl_fill_extrusion_pattern_instanced,
		glsl = &glsl_fill_extrusion_pattern_instanced,
		glsl_es = &glsl_fill_extrusion_pattern_instanced_es,
		spirv = #load("spirv/FillExtrusionPatternInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

// `programs_fill_extrusion_pattern_instanced` of devices that read the rows from a buffer. Not written
// after start.
programs_fill_extrusion_pattern_instanced_buffer := rows_buffer_program(
	programs_fill_extrusion_pattern_instanced,
	"FillExtrusionPatternInstancedBufferShader",
	fill_extrusion_pattern_row_buffers[:],
	[]mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/FillExtrusionPatternInstancedBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// `programs_fill_extrusion_wall` of the pattern walls. Not written after start.
programs_fill_extrusion_pattern_wall := mln_gfx.Program {
	name         = "FillExtrusionPatternWallShader",
	buffers      = fill_extrusion_pattern_buffers[:],
	paint_params = mln_gfx.Stages.Fragment,
	projection   = .Per_Draw,
	attributes   = []mln_gfx.Attribute {
		mln_engine.POS,
		FILL_EXTRUSION_OUTLINE_POS,
		FILL_EXTRUSION_DECIMALS_ED,
		ROW_FEATURE,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
		FILL_EXTRUSION_NEXT_DECIMALS_ED,
		WALL_GROUND,
		FILL_EXTRUSION_ROOF,
	},
	textures     = []mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP, ROW_TEXTURE},
	properties   = fill_extrusion_pattern_properties[:],
	defines      = fill_extrusion_pattern_defines[:],
	sources      = mln_gfx.sources_make(
		vertex_prelude = rows_texture,
		wgsl = &wgsl_fill_extrusion_pattern_instanced,
		msl = &msl_fill_extrusion_pattern_instanced,
		hlsl = &hlsl_fill_extrusion_pattern_instanced,
		glsl = &glsl_fill_extrusion_pattern_instanced,
		glsl_es = &glsl_fill_extrusion_pattern_instanced_es,
		spirv = #load("spirv/FillExtrusionPatternInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

// `programs_fill_extrusion_pattern_wall` of devices that read the rows from a buffer. Not written
// after start.
programs_fill_extrusion_pattern_wall_buffer := rows_buffer_program(
	programs_fill_extrusion_pattern_wall,
	"FillExtrusionPatternWallBufferShader",
	fill_extrusion_pattern_row_buffers[:],
	[]mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP},
	rows_buffer,
	#load("spirv/FillExtrusionPatternInstancedBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)

// The ground's occlusion around the walls of `programs_fill_extrusion_instanced`:
// an instance is a wall, and draws a quad on the ground around it. Its
// draws into the layer's target keep, at each pixel, the occlusion of the
// nearest wall, and those of its resolve variant (`OCCLUSION_RESOLVE`)
// darken the frame by what the target holds at their pixels. Not written after
// start.
programs_fill_extrusion_ground_occlusion := mln_gfx.Program {
	name                = "FillExtrusionGroundOcclusionShader",
	buffers             = fill_extrusion_ground_occlusion_buffers[:],
	paint_params        = mln_gfx.Stages.Fragment,
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{mln_engine.POS},
	instance_attributes = []mln_gfx.Attribute {
		FILL_EXTRUSION_OUTLINE_POS,
		FILL_EXTRUSION_DECIMALS_ED,
		ROW_FEATURE,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
	},
	textures            = []mln_gfx.Program_Texture{GROUND_OCCLUSION, mln_gfx.PROGRAM_TEXTURE_UNUSED, ROW_TEXTURE},
	properties          = []mln_gfx.Property{"base", "height", "opacity"},
	defines             = []string{PARTIAL_TILE_DEFINE, OCCLUSION_RESOLVE_DEFINE, SOURCE_ROWS_DEFINE},
	sources             = mln_gfx.sources_make(
		vertex_prelude = rows_texture,
		wgsl = &wgsl_fill_extrusion_ground_occlusion,
		msl = &msl_fill_extrusion_ground_occlusion,
		hlsl = &hlsl_fill_extrusion_ground_occlusion,
		glsl = &glsl_fill_extrusion_ground_occlusion,
		glsl_es = &glsl_fill_extrusion_ground_occlusion_es,
		spirv = #load("spirv/FillExtrusionGroundOcclusionShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_ground_occlusion_defines[:],
	),
}

// `programs_fill_extrusion_ground_occlusion` of devices that read the rows from a buffer. Not written
// after start.
programs_fill_extrusion_ground_occlusion_buffer := rows_buffer_program(
	programs_fill_extrusion_ground_occlusion,
	"FillExtrusionGroundOcclusionBufferShader",
	fill_extrusion_ground_occlusion_row_buffers[:],
	[]mln_gfx.Program_Texture{GROUND_OCCLUSION},
	rows_buffer,
	#load("spirv/FillExtrusionGroundOcclusionBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)
