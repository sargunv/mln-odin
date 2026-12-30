package mln_gfx

// A program's shader sources and compiled Vulkan modules. A build keeps
// each language only with its feature.
//
// The builders are `proc "contextless"`, so that the package variables that
// hold programs can call them in their initializers.

// A program's shaders for each backend, and the defines of the
// variants that the text alone tells apart.
//
// `sources_make`, and a setter for each language, keep the text only where the
// language's feature is on. A backend requires the source or modules for its
// own language. Every pointer and slice is Borrowed: static.
Sources :: struct {
	// Shared helpers inserted after the vertex declarations and before the
	// program text. Metal shares one library between stages.
	vertex_prelude: Vertex_Prelude,
	wgsl:           ^Wgsl_Source,
	msl:            ^Msl_Source,
	hlsl:           ^Hlsl_Source,
	// A Vulkan shader pack, compiled from `glsl`; nil is none.
	spirv:          []u8,
	glsl:           ^Glsl_Source,
	glsl_es:        ^Glsl_Es_Source,
	// The defines that the text tests and a draw adds to its key
	// (`shader_key_with_define`), besides those of the program's items that
	// only some variants read (`Variants`).
	defines:        []string,
}

// Vertex helpers shared by programs, in each language: none in the zero value.
// Make one with `vertex_prelude_make`.
Vertex_Prelude :: struct {
	wgsl: string, // Borrowed: static.
	msl:  string, // Borrowed: static.
	hlsl: string, // Borrowed: static.
	glsl: string, // Borrowed: static.
}

// Keeps only the languages enabled for this build, as `Sources` does.
@(require_results)
vertex_prelude_make :: proc "contextless" (wgsl, msl, hlsl, glsl: string) -> (prelude: Vertex_Prelude) {
	when FEATURE_WGSL {
		prelude.wgsl = wgsl
	}
	when FEATURE_MSL {
		prelude.msl = msl
	}
	when FEATURE_HLSL {
		prelude.hlsl = hlsl
	}
	when FEATURE_GLSL || FEATURE_GLSL_ES {
		prelude.glsl = glsl
	}
	return prelude
}

// Whether this build compiles WGSL sources (`wgsl` feature).
SOURCES_WGSL_ENABLED :: FEATURE_WGSL
// Whether this build compiles MSL sources (`msl` feature).
SOURCES_MSL_ENABLED :: FEATURE_MSL
// Whether this build compiles HLSL sources (`hlsl` feature).
SOURCES_HLSL_ENABLED :: FEATURE_HLSL
// Whether this build keeps compiled Vulkan modules (`spirv` feature).
SOURCES_SPIRV_ENABLED :: FEATURE_SPIRV
// Whether this build compiles GLSL sources (`glsl` feature).
SOURCES_GLSL_ENABLED :: FEATURE_GLSL
// Whether this build compiles GLSL ES sources (`glsl-es` feature).
SOURCES_GLSL_ES_ENABLED :: FEATURE_GLSL_ES

// No text in any language.
SOURCES_NONE :: Sources{}

// The sources given, each where its language's feature is on, and `defines` as
// the defines that the text tests.
@(require_results)
sources_make :: proc "contextless" (
	wgsl: ^Wgsl_Source = nil,
	msl: ^Msl_Source = nil,
	hlsl: ^Hlsl_Source = nil,
	glsl: ^Glsl_Source = nil,
	glsl_es: ^Glsl_Es_Source = nil,
	spirv: []u8 = nil,
	defines: []string = nil,
	vertex_prelude: Vertex_Prelude = {},
) -> Sources {
	sources := sources_wgsl(SOURCES_NONE, wgsl)
	sources = sources_msl(sources, msl)
	sources = sources_hlsl(sources, hlsl)
	sources = sources_glsl(sources, glsl)
	sources = sources_glsl_es(sources, glsl_es)
	sources = sources_spirv(sources, spirv)
	sources.vertex_prelude = vertex_prelude
	return sources_defines(sources, defines)
}

// It, with `source` as its WGSL where the `wgsl` feature is on.
@(require_results)
sources_wgsl :: proc "contextless" (self: Sources, source: ^Wgsl_Source) -> Sources {
	when FEATURE_WGSL {
		sources := self
		sources.wgsl = source
		return sources
	} else {
		return self
	}
}

// It, with `source` as its MSL where the `msl` feature is on.
@(require_results)
sources_msl :: proc "contextless" (self: Sources, source: ^Msl_Source) -> Sources {
	when FEATURE_MSL {
		sources := self
		sources.msl = source
		return sources
	} else {
		return self
	}
}

// It, with `source` as its HLSL where the `hlsl` feature is on.
@(require_results)
sources_hlsl :: proc "contextless" (self: Sources, source: ^Hlsl_Source) -> Sources {
	when FEATURE_HLSL {
		sources := self
		sources.hlsl = source
		return sources
	} else {
		return self
	}
}

// It, with `bytes_` as its Vulkan modules where the `spirv` feature is on.
@(require_results)
sources_spirv :: proc "contextless" (self: Sources, bytes_: []u8) -> Sources {
	when FEATURE_SPIRV {
		sources := self
		sources.spirv = bytes_
		return sources
	} else {
		return self
	}
}

// It, with `source` as its GLSL where the `glsl` feature is on.
@(require_results)
sources_glsl :: proc "contextless" (self: Sources, source: ^Glsl_Source) -> Sources {
	when FEATURE_GLSL {
		sources := self
		sources.glsl = source
		return sources
	} else {
		return self
	}
}

// It, with `source` as its GLSL ES where the `glsl-es` feature is on.
@(require_results)
sources_glsl_es :: proc "contextless" (self: Sources, source: ^Glsl_Es_Source) -> Sources {
	when FEATURE_GLSL_ES {
		sources := self
		sources.glsl_es = source
		return sources
	} else {
		return self
	}
}

// It, with `defines` as the defines its text tests.
@(require_results)
sources_defines :: proc "contextless" (self: Sources, defines: []string) -> Sources {
	sources := self
	sources.defines = defines
	return sources
}

// A program's WGSL, for WebGPU.
//
// Each stage follows the engine's prelude, the declarations of what the
// program reads, which the backend writes from the program, with the
// vertex stage's input in the vertex stage, and the program's own
// prelude, and is preprocessed with the variant's defines (`#ifdef`,
// `#ifndef`, `#else` and `#endif`).
Wgsl_Source :: struct {
	vertex:   Maybe(string),
	fragment: Maybe(string),
	// What both stages read after the declarations.
	prelude:  Maybe(string),
}

// A program's MSL, which `mln_backends_metal` compiles: its main functions and what
// they call.
//
// Each main function's parameters end with a placeholder,
// `MLN_VERTEX_BINDINGS` or `MLN_FRAGMENT_BINDINGS`, where the backend puts
// the parameters of what its stage reads. The variant's defines are the
// library's preprocessor macros.
Msl_Source :: struct {
	vertex_main_function:   string,
	fragment_main_function: string,
	source:                 string,
	// Whether its library compiles with fast math, Metal's default, which
	// lets the compiler fuse and reorder floating-point operations.
	fast_math:              bool,
}

// A program's HLSL for D3D12. Each stage has a `main` entry point after
// the variant's declarations, the engine's helpers and `shared`.
Hlsl_Source :: struct {
	// The interface between the vertex and pixel stages.
	shared:   string,
	// Ordered sections following the shared interface in each stage.
	vertex:   []string, // Borrowed: static.
	fragment: []string, // Borrowed: static.
}

// A program's GLSL, from which its Vulkan modules compile. Its stages read
// the program's buffers, textures and attributes by the names of the
// declarations that the backend writes from the program.
Glsl_Source :: struct {
	vertex:   string,
	fragment: string,
}

// This GLSL as a `Glsl_Es_Source` with `declarations`, where the `glsl-es`
// feature is on: elsewhere a zero value, which keeps the text out of the build.
@(require_results)
glsl_source_es :: proc "contextless" (self: ^Glsl_Source, declarations: ^Glsl_Es_Declarations) -> Glsl_Es_Source {
	when FEATURE_GLSL_ES {
		return Glsl_Es_Source{vertex = self.vertex, fragment = self.fragment, declarations = declarations}
	} else {
		return {}
	}
}

// A program's GLSL ES 3.00, for OpenGL ES, and as GLSL 3.30 for desktop
// OpenGL: its stages, which read what the program's GL ES declarations name,
// and how those declarations qualify what it reads.
Glsl_Es_Source :: struct {
	vertex:       string,
	fragment:     string,
	declarations: ^Glsl_Es_Declarations, // Borrowed: static.
}

// The precisions that GL ES reads a program's values at. They are
// MapLibre's, which keep paint values that don't need more in `lowp` or
// `mediump` registers on phones' GPUs. Only GL ES has precision
// qualifiers. What they don't name, all of it in a zero value, is `highp`,
// but a pad, which no shader reads, is `lowp`, and a sampler has GL ES's
// default, `lowp`.
Glsl_Es_Declarations :: struct {
	// The members of the program's blocks that GL ES reads at less than
	// `highp`, but pads, by block.
	members:        []Glsl_Es_Declarations_Member, // Borrowed: static.
	// The attributes that GL ES reads at less than `highp`.
	attributes:     []Glsl_Es_Declarations_Attribute, // Borrowed: static.
	// The textures that GL ES samples at `highp`, such as DEMs, whose
	// texels encode heights in their bytes.
	highp_samplers: []string, // Borrowed: static.
}

// The declarations that name nothing.
@(rodata)
glsl_es_declarations_default := Glsl_Es_Declarations{}

// Members of a block that GL ES reads at a precision, by name.
@(private = "file")
Glsl_Es_Declarations_Member :: struct {
	block:     ^Block, // Borrowed: static.
	precision: Precision,
	names:     []string, // Borrowed: static.
}

// The attributes that GL ES reads at a precision, by name.
@(private = "file")
Glsl_Es_Declarations_Attribute :: struct {
	precision: Precision,
	names:     []string, // Borrowed: static.
}

// A GL ES precision qualifier.
Precision :: enum {
	Low,
	Medium,
	High,
}

// Its qualifier.
@(require_results)
precision_qualifier :: proc "contextless" (self: Precision) -> string {
	switch self {
	case .Low:
		return "lowp"
	case .Medium:
		return "mediump"
	case .High:
		return "highp"
	}
	return ""
}
