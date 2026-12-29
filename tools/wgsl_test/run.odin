#+build darwin, freebsd, linux, netbsd, openbsd
package mln_tools_wgsl_test

import "core:encoding/json"
import "core:fmt"
import "core:strings"

import mln_gfx "mln:gfx"

// What the page runs.
@(private = "file")
SCRIPT :: #load("compile.js", string) // lint: load-path (this tool's own)

// What compile.js's `compile` takes, as JSON.
@(private = "file")
Page_Shader :: struct {
	vertex:         string,
	fragment:       string,
	buffers:        []Page_Binding,
	textures:       []Page_Binding,
	index_group:    int, // -1: none.
	index_binding:  int,
	immediate:      bool,
	vertex_buffers: []Page_Vertex_Buffer,
}

// An entry of a bind group's layout.
@(private = "file")
Page_Binding :: struct {
	binding:          u32,
	vertex, fragment: bool,
	kind:             string, // The name of a `mln_gfx.Webgpu_Binding_Kind`.
}

@(private = "file")
Page_Vertex_Buffer :: struct {
	stride:     int,
	instance:   bool,
	attributes: []Page_Attribute,
}

@(private = "file")
Page_Attribute :: struct {
	location: int,
	format:   string, // WebGPU's `GPUVertexFormat`.
	offset:   int,
}

// How a run went: how many shaders it compiled, and how many of them have
// problems.
Stats :: struct {
	programs: int,
	shaders:  int,
	failed:   int,
}

// Compiles the WGSL of every program whose name has `filter` in it (""
// for all) in the Chrome at `chrome`, and the shaders of the mip levels, and
// prints what is wrong with each. A shader fails for any message of the
// compiler, a warning too. With each device's way to pass the draw's index:
// from a uniform, and as immediate data where the browser has it. The error, of
// the browser rather than of a shader, lives in temp memory.
@(require_results)
run :: proc(chrome: string, filter: string) -> (stats: Stats, err: Maybe(string)) {
	all := programs() or_return
	defer delete(all)
	browser := browser_open(chrome) or_return
	defer browser_close(&browser)
	_ = browser_evaluate(&browser, strings.concatenate({SCRIPT, "\n0"}, context.temp_allocator)) or_return
	opened := browser_evaluate(&browser, "open()") or_return
	device, _ := opened.(json.Object)
	immediates, _ := device["immediates"].(json.Boolean)
	// lint: stderr (tool output)
	fmt.printfln(
		"wgsl-test: %s on %s, immediate data: %t",
		device["browser"].(json.String) or_else "",
		device["adapter"].(json.String) or_else "",
		immediates,
	)

	if filter == "" {
		expression := fmt.tprintf(
			"compileMipmaps(%s, %s)",
			json_text(mln_gfx.WEBGPU_MIPMAP_SHADER),
			json_text(mln_gfx.WEBGPU_MIPMAP_COMPUTE_SHADER),
		)
		compile(&browser, &stats, "the mip levels' shaders", expression) or_return
	}
	for &program in all {
		if !strings.contains(program.program.name, filter) {
			continue
		}
		stats.programs += 1
		for projection in program.variants {
			keys := variant_keys(&program, projection)
			defer delete(keys)
			for &key in keys {
				compile_variant(&browser, &stats, &program, &key, false) or_return
				if immediates {
					compile_variant(&browser, &stats, &program, &key, true) or_return
				}
				free_all(context.temp_allocator)
			}
		}
	}
	return stats, nil
}

@(private = "file")
compile_variant :: proc(
	browser: ^Browser,
	stats: ^Stats,
	program: ^Wgsl_Program,
	key: ^mln_gfx.Shader_Key,
	immediates: bool,
) -> (
	err: Maybe(string),
) {
	name := variant_name(key)
	shader, shader_err := mln_gfx.webgpu_specialize(key, program.source, immediates, context.temp_allocator)
	if shader_err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_gfx.gpu_error_format(&b, shader_err)
		report(stats, name, strings.to_string(b))
		return nil
	}
	index_group, immediate := -1, false
	switch index in shader.declaration.index {
	case mln_gfx.Webgpu_Draw_Index_Immediate:
		immediate = true
	case mln_gfx.Webgpu_Draw_Index_Uniform:
		index_group = int(index)
	}
	if immediates && !immediate {
		// The same text as without.
		return nil
	}
	if immediate {
		name = fmt.tprintf("%s immediate", name)
	}
	page := Page_Shader {
		vertex         = shader.vertex,
		fragment       = shader.fragment,
		buffers        = page_bindings(shader.declaration.buffers),
		textures       = page_bindings(shader.declaration.textures),
		index_group    = index_group,
		index_binding  = int(mln_gfx.GLOBAL_INDEX_ID),
		immediate      = immediate,
		vertex_buffers = page_vertex_buffers(program.program),
	}
	text, marshal_err := json.marshal(page, allocator = context.temp_allocator)
	if marshal_err != nil {
		return fmt.tprintf("%s: %v", name, marshal_err)
	}
	return compile(browser, stats, name, strings.concatenate({"compile(", string(text), ")"}, context.temp_allocator))
}

// Evaluates `expression`, a call that returns the problems of the shader
// `name`, and prints them.
@(private = "file")
compile :: proc(browser: ^Browser, stats: ^Stats, name: string, expression: string) -> (err: Maybe(string)) {
	value := browser_evaluate(browser, expression) or_return
	problems, ok := value.(json.Array)
	if !ok {
		return fmt.tprintf("%s: the page gave no list of problems", name)
	}
	if len(problems) == 0 {
		stats.shaders += 1
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	for problem, i in problems {
		if i > 0 {
			strings.write_string(&b, "\n  ")
		}
		strings.write_string(&b, problem.(json.String) or_else "")
	}
	report(stats, name, strings.to_string(b))
	return nil
}

@(private = "file")
report :: proc(stats: ^Stats, name: string, problems: string) {
	stats.shaders += 1
	stats.failed += 1
	fmt.printfln("FAIL %s:\n  %s", name, problems) // lint: stderr (tool output)
}

// Returns temp memory.
@(private = "file")
page_bindings :: proc(entries: []mln_gfx.Webgpu_Layout_Entry) -> []Page_Binding {
	made := make([]Page_Binding, len(entries), context.temp_allocator)
	for entry, i in entries {
		made[i] = {
			binding  = entry.binding,
			vertex   = entry.visibility != .Fragment,
			fragment = entry.visibility != .Vertex,
			kind     = fmt.tprint(entry.kind),
		}
	}
	return made
}

// A vertex buffer for each step of the program's attributes, of all of those
// that step by it, in their declared formats, each at a multiple of the 4 bytes
// that WebGPU aligns vertex attributes and strides to. Returns temp memory.
@(private = "file")
page_vertex_buffers :: proc(program: ^mln_gfx.Program) -> []Page_Vertex_Buffer {
	made := make([dynamic]Page_Vertex_Buffer, context.temp_allocator)
	for step in mln_gfx.Vertex_Step {
		attributes := make([dynamic]Page_Attribute, context.temp_allocator)
		stride := 0
		locations := mln_gfx.program_locations(program)
		for location, at, attribute in mln_gfx.program_locations_next(&locations) {
			if at != step {
				continue
			}
			append(&attributes, Page_Attribute{location, vertex_formats[attribute.format], stride})
			stride += (mln_gfx.attribute_data_type_stride(attribute.format) + 3) &~ 3
		}
		if len(attributes) > 0 {
			append(&made, Page_Vertex_Buffer{stride, step == .Instance, attributes[:]})
		}
	}
	return made[:]
}

// WebGPU's names of the formats. It has none of three bytes or shorts, which no
// attribute is.
@(private = "file", rodata)
vertex_formats := [mln_gfx.Attribute_Data_Type]string {
	.Byte               = "sint8",
	.Byte2              = "sint8x2",
	.Byte3              = "",
	.Byte4              = "sint8x4",
	.U_Byte             = "uint8",
	.U_Byte2            = "uint8x2",
	.U_Byte3            = "",
	.U_Byte4            = "uint8x4",
	.Short              = "sint16",
	.Short2             = "sint16x2",
	.Short3             = "",
	.Short4             = "sint16x4",
	.U_Short            = "uint16",
	.U_Short2           = "uint16x2",
	.U_Short3           = "",
	.U_Short4           = "uint16x4",
	.Int                = "sint32",
	.Int2               = "sint32x2",
	.Int3               = "sint32x3",
	.Int4               = "sint32x4",
	.U_Int              = "uint32",
	.U_Int2             = "uint32x2",
	.U_Int3             = "uint32x3",
	.U_Int4             = "uint32x4",
	.Float              = "float32",
	.Float2             = "float32x2",
	.Float3             = "float32x3",
	.Float4             = "float32x4",
	.U_Byte4_Normalized = "unorm8x4",
}
