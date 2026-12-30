package mln_builtins

// The fill extrusions' programs.

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// The fill extrusions' buffers. The uniform block is at slot 1, which
// leaves slot 0 for the pattern's tiles. The fragment stages read the
// uniform block too: the patterns', and those of the variants that color by
// elevation, which light each fragment. Not written after start.
@(private = "file")
fill_extrusion_drawable := mln_gfx.program_buffer_storage(
	&fill_extrusion_drawable_ubo_block,
	"drawableVector",
	.Vertex,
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

// The defines that the roofs' and walls' text tests.
@(private = "file", rodata)
fill_extrusion_defines := [?]string{PARTIAL_TILE_DEFINE, WALL_OCCLUSION_DEFINE}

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
fill_extrusion_ground_occlusion_defines := [?]string{PARTIAL_TILE_DEFINE}

// The defines of the programs that color their roofs or walls.
@(private = "file", rodata)
fill_extrusion_color_defines := [?]string {
	PARTIAL_TILE_DEFINE,
	ELEVATION_COLOR_DEFINE,
	PITCHED_ROOFS_DEFINE,
	WALL_OCCLUSION_DEFINE,
	mln_engine.SHADOWS_DEFINE,
}

// The defines of the pulled walls, which draw only under flat roofs.
@(private = "file", rodata)
fill_extrusion_pulled_defines := [?]string {
	PARTIAL_TILE_DEFINE,
	ELEVATION_COLOR_DEFINE,
	WALL_OCCLUSION_DEFINE,
	mln_engine.SHADOWS_DEFINE,
}

// The defines of the pattern programs, which don't color by elevation.
@(private = "file", rodata)
fill_extrusion_pattern_defines := [?]string {
	PARTIAL_TILE_DEFINE,
	PITCHED_ROOFS_DEFINE,
	WALL_OCCLUSION_DEFINE,
	mln_engine.SHADOWS_DEFINE,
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
FILL_EXTRUSION_ROOF_HEIGHT :: mln_gfx.Attribute {
	name     = "roof_height",
	format   = .Float2,
	variants = PITCHED_ROOFS_DEFINE,
}

@(private = "file")
FILL_EXTRUSION_DECIMALS_ED :: mln_gfx.Attribute {
	name     = "decimals_ed",
	format   = .U_Short2,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_EXTRUSION_BASE :: mln_gfx.Attribute {
	name     = "base",
	format   = .Float2,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_EXTRUSION_COLOR :: mln_gfx.Attribute {
	name     = "color",
	format   = .Float4,
	variants = mln_gfx.Variants_All{},
}

// Each feature's roof color, which the roofs of a layer with one for each
// feature read besides `color`, the walls': a roof without one takes that.
@(private = "file")
FILL_EXTRUSION_ROOF_COLOR :: mln_gfx.Attribute {
	name     = "roof_color",
	format   = .Float4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_EXTRUSION_HEIGHT :: mln_gfx.Attribute {
	name     = "height",
	format   = .Float2,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_EXTRUSION_OPACITY :: mln_gfx.Attribute {
	name     = "opacity",
	format   = .Float2,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_EXTRUSION_PATTERN_FROM :: mln_gfx.Attribute {
	name     = "pattern_from",
	format   = .U_Short4,
	variants = mln_gfx.Variants_All{},
}

@(private = "file")
FILL_EXTRUSION_PATTERN_TO :: mln_gfx.Attribute {
	name     = "pattern_to",
	format   = .U_Short4,
	variants = mln_gfx.Variants_All{},
}

// The pixel ratio of a feature's pattern image, in the first of two floats as
// the other float properties' attributes are.
@(private = "file")
FILL_EXTRUSION_PATTERN_PIXEL_RATIO :: mln_gfx.Attribute {
	name     = "pattern_pixel_ratio",
	format   = .Float2,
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

// The properties of the pulled walls, which draw only under flat roofs. Not
// written after start.
@(private = "file")
fill_extrusion_pulled_properties := [?]mln_gfx.Property{"base", "color", "height", "opacity"}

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
		FILL_EXTRUSION_COLOR,
		FILL_EXTRUSION_BASE,
		FILL_EXTRUSION_HEIGHT,
		FILL_EXTRUSION_OPACITY,
		mln_engine.GROUND_HEIGHT,
		FILL_EXTRUSION_ROOF,
		FILL_EXTRUSION_ROOF_HEIGHT,
		FILL_EXTRUSION_ROOF_COLOR,
	},
	textures     = []mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP},
	properties   = fill_extrusion_roof_properties[:],
	defines      = fill_extrusion_color_defines[:],
	sources      = mln_gfx.sources_make(
		wgsl = &wgsl_fill_extrusion,
		msl = &msl_fill_extrusion,
		hlsl = &hlsl_fill_extrusion,
		glsl = &glsl_fill_extrusion,
		glsl_es = &glsl_fill_extrusion_es,
		spirv = #load("spirv/FillExtrusionShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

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
		FILL_EXTRUSION_COLOR,
		FILL_EXTRUSION_BASE,
		FILL_EXTRUSION_HEIGHT,
		FILL_EXTRUSION_OPACITY,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
		FILL_EXTRUSION_NEXT_DECIMALS_ED,
		WALL_GROUND,
		FILL_EXTRUSION_ROOF,
		FILL_EXTRUSION_ROOF_HEIGHT,
	},
	textures            = []mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP},
	properties          = fill_extrusion_properties[:],
	defines             = fill_extrusion_color_defines[:],
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_fill_extrusion_instanced,
		msl = &msl_fill_extrusion_instanced,
		hlsl = &hlsl_fill_extrusion_instanced,
		glsl = &glsl_fill_extrusion_instanced,
		glsl_es = &glsl_fill_extrusion_instanced_es,
		spirv = #load("spirv/FillExtrusionInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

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
		FILL_EXTRUSION_COLOR,
		FILL_EXTRUSION_BASE,
		FILL_EXTRUSION_HEIGHT,
		FILL_EXTRUSION_OPACITY,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
		FILL_EXTRUSION_NEXT_DECIMALS_ED,
		WALL_GROUND,
		FILL_EXTRUSION_ROOF,
		FILL_EXTRUSION_ROOF_HEIGHT,
	},
	textures     = []mln_gfx.Program_Texture{ELEVATION_COLORS, mln_engine.SHADOW_MAP},
	properties   = fill_extrusion_properties[:],
	defines      = fill_extrusion_color_defines[:],
	// The instanced walls' text with every attribute per vertex. No MSL:
	// Metal leaves out the walls of devices that rasterize on the CPU.
	sources      = mln_gfx.sources_make(
		wgsl = &wgsl_fill_extrusion_instanced,
		hlsl = &hlsl_fill_extrusion_instanced,
		glsl = &glsl_fill_extrusion_instanced,
		glsl_es = &glsl_fill_extrusion_instanced_es,
		spirv = #load("spirv/FillExtrusionInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

// The walls of `programs_fill_extrusion_instanced` as quads without vertex
// attributes: a vertex reads its wall's outline vertices and paint values
// from storage buffers, by its index. Only under flat roofs: a program has
// no slot left for the roofs' vertices. Not written after start.
programs_fill_extrusion_pulled := mln_gfx.Program {
	name         = "FillExtrusionPulledShader",
	buffers      = []mln_gfx.Program_Buffer {
		fill_extrusion_buffers[0],
		fill_extrusion_buffers[1],
		mln_gfx.program_buffer_vertices("wallVertices", 0, .Uint),
		mln_gfx.program_buffer_only_in(
			mln_gfx.program_buffer_vertices("wallPaint", 1, .Float),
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
	properties   = fill_extrusion_pulled_properties[:],
	defines      = fill_extrusion_pulled_defines[:],
	// No GL ES, whose vertex stages read no storage buffers.
	sources      = mln_gfx.sources_make(
		wgsl = &wgsl_fill_extrusion_pulled,
		msl = &msl_fill_extrusion_pulled,
		hlsl = &hlsl_fill_extrusion_pulled,
		glsl = &glsl_fill_extrusion_pulled,
		spirv = #load("spirv/FillExtrusionPulledShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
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
		FILL_EXTRUSION_BASE,
		FILL_EXTRUSION_HEIGHT,
		FILL_EXTRUSION_OPACITY,
		FILL_EXTRUSION_PATTERN_FROM,
		FILL_EXTRUSION_PATTERN_TO,
		FILL_EXTRUSION_PATTERN_PIXEL_RATIO,
		mln_engine.GROUND_HEIGHT,
		FILL_EXTRUSION_ROOF,
		FILL_EXTRUSION_ROOF_HEIGHT,
	},
	textures     = []mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP},
	properties   = fill_extrusion_pattern_properties[:],
	defines      = fill_extrusion_pattern_defines[:],
	sources      = mln_gfx.sources_make(
		wgsl = &wgsl_fill_extrusion_pattern,
		msl = &msl_fill_extrusion_pattern,
		hlsl = &hlsl_fill_extrusion_pattern,
		glsl = &glsl_fill_extrusion_pattern,
		glsl_es = &glsl_fill_extrusion_pattern_es,
		spirv = #load("spirv/FillExtrusionPatternShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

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
		FILL_EXTRUSION_BASE,
		FILL_EXTRUSION_HEIGHT,
		FILL_EXTRUSION_OPACITY,
		FILL_EXTRUSION_PATTERN_FROM,
		FILL_EXTRUSION_PATTERN_TO,
		FILL_EXTRUSION_PATTERN_PIXEL_RATIO,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
		FILL_EXTRUSION_NEXT_DECIMALS_ED,
		WALL_GROUND,
		FILL_EXTRUSION_ROOF,
		FILL_EXTRUSION_ROOF_HEIGHT,
	},
	textures            = []mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP},
	properties          = fill_extrusion_pattern_properties[:],
	defines             = fill_extrusion_pattern_defines[:],
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_fill_extrusion_pattern_instanced,
		msl = &msl_fill_extrusion_pattern_instanced,
		hlsl = &hlsl_fill_extrusion_pattern_instanced,
		glsl = &glsl_fill_extrusion_pattern_instanced,
		glsl_es = &glsl_fill_extrusion_pattern_instanced_es,
		spirv = #load("spirv/FillExtrusionPatternInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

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
		FILL_EXTRUSION_BASE,
		FILL_EXTRUSION_HEIGHT,
		FILL_EXTRUSION_OPACITY,
		FILL_EXTRUSION_PATTERN_FROM,
		FILL_EXTRUSION_PATTERN_TO,
		FILL_EXTRUSION_PATTERN_PIXEL_RATIO,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
		FILL_EXTRUSION_NEXT_DECIMALS_ED,
		WALL_GROUND,
		FILL_EXTRUSION_ROOF,
		FILL_EXTRUSION_ROOF_HEIGHT,
	},
	textures     = []mln_gfx.Program_Texture{IMAGE, mln_engine.SHADOW_MAP},
	properties   = fill_extrusion_pattern_properties[:],
	defines      = fill_extrusion_pattern_defines[:],
	// No MSL, as for `programs_fill_extrusion_wall`.
	sources      = mln_gfx.sources_make(
		wgsl = &wgsl_fill_extrusion_pattern_instanced,
		hlsl = &hlsl_fill_extrusion_pattern_instanced,
		glsl = &glsl_fill_extrusion_pattern_instanced,
		glsl_es = &glsl_fill_extrusion_pattern_instanced_es,
		spirv = #load("spirv/FillExtrusionPatternInstancedShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_defines[:],
	),
}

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
		FILL_EXTRUSION_BASE,
		FILL_EXTRUSION_HEIGHT,
		FILL_EXTRUSION_OPACITY,
		FILL_EXTRUSION_NEXT_OUTLINE_POS,
	},
	textures            = []mln_gfx.Program_Texture{GROUND_OCCLUSION},
	properties          = []mln_gfx.Property{"base", "height", "opacity"},
	defines             = []string{PARTIAL_TILE_DEFINE, OCCLUSION_RESOLVE_DEFINE},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_fill_extrusion_ground_occlusion,
		msl = &msl_fill_extrusion_ground_occlusion,
		hlsl = &hlsl_fill_extrusion_ground_occlusion,
		glsl = &glsl_fill_extrusion_ground_occlusion,
		glsl_es = &glsl_fill_extrusion_ground_occlusion_es,
		spirv = #load("spirv/FillExtrusionGroundOcclusionShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = fill_extrusion_ground_occlusion_defines[:],
	),
}
