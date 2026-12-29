package mln_backends_metal

// Shader compilation, declarative binding tables, and vertex descriptors.

import "base:runtime"
import "core:fmt"
import NS "core:sys/darwin/Foundation"
import mln_gfx "mln:gfx"
import "mln:support"
import MTL "vendor:darwin/Metal"

// The vertex descriptor of `layouts` for the attributes of `program` that
// `active` marks by index, and the buffer index each layout's slot binds
// at, nil for a slot without such attributes.
//
// A shader variant that takes a property as a uniform doesn't declare its
// attribute, which the layouts still hold. Metal rejects a layout that no
// attribute reads, so such a slot gets no layout and binds no buffer.
//
// The slots bind in order from the program's first vertex buffer index
// (`first_vertex_buffer`), which is past the indexes of the shader's own
// buffers. Which attributes a slot holds is the layouts' choice, not the
// tables' grouping of them.
//
// The descriptor is Strong (+1): the caller releases it. The indices are
// from `allocator`.
@(private)
vertex_descriptor :: proc(
	program: ^mln_gfx.Program,
	active: u32,
	layouts: []^mln_gfx.Vertex_Buffer_Layout,
	allocator := context.allocator,
) -> (
	descriptor: ^MTL.VertexDescriptor,
	buffer_indices: []Maybe(int),
	err: mln_gfx.Gpu_Error,
) {
	descriptor = MTL.VertexDescriptor.alloc()->init()
	name := program.name
	first, has_first := first_vertex_buffer(program)
	buffer_indices = make([]Maybe(int), len(layouts), allocator)
	Active_Attribute :: struct {
		attribute: ^mln_gfx.Vertex_Attribute,
		location:  int,
	}
	for layout, slot in layouts {
		attributes := make([dynamic]Active_Attribute, 0, len(layout.attributes), context.temp_allocator)
		for &attribute in layout.attributes {
			location := int(attribute.location)
			step, _, found := mln_gfx.program_attribute_at(program, location)
			if !found || step != layout.step {
				descriptor->release()
				delete(buffer_indices, allocator)
				return nil, nil, mln_gfx.Gpu_Error_Invalid(
					fmt.tprintf(
						"%s has no %s attribute at %d",
						name,
						mln_gfx.vertex_step_debug_names[layout.step],
						location,
					),
				)
			}
			if active & (u32(1) << uint(location)) != 0 {
				append(&attributes, Active_Attribute{&attribute, location})
			}
		}
		if len(attributes) == 0 {
			continue
		}
		buffer_index := first + slot
		if !has_first || buffer_index >= MAX_BUFFERS {
			descriptor->release()
			delete(buffer_indices, allocator)
			return nil, nil, mln_gfx.Gpu_Error_Unsupported(
				fmt.tprintf("%s: vertex buffer slot %d past Metal's buffer indexes", name, slot),
			)
		}
		for entry in attributes {
			format := vertex_format(entry.attribute.format)
			attribute := descriptor->attributes()->objectAtIndexedSubscript(NS.UInteger(entry.location))
			attribute->setFormat(format)
			attribute->setOffset(NS.UInteger(entry.attribute.offset))
			attribute->setBufferIndex(NS.UInteger(buffer_index))
		}
		buffer_layout := descriptor->layouts()->objectAtIndexedSubscript(NS.UInteger(buffer_index))
		buffer_layout->setStride(NS.UInteger(layout.stride))
		switch layout.step {
		case .Vertex:
			buffer_layout->setStepFunction(.PerVertex)
		case .Instance:
			buffer_layout->setStepFunction(.PerInstance)
		}
		buffer_layout->setStepRate(1)
		buffer_indices[slot] = buffer_index
	}
	return descriptor, buffer_indices, nil
}

// The attribute indexes that `function`, a vertex function, reads, by bit.
@(private)
active_attributes :: proc(function: ^MTL.Function) -> u32 {
	attributes := function->vertexAttributes()
	if attributes == nil {
		return 0
	}
	active: u32
	for i in 0 ..< attributes->count() {
		attribute := (^MTL.VertexAttribute)(attributes->objectAtIndex(i))
		if attribute->isActive() {
			active |= u32(1) << uint(attribute->attributeIndex())
		}
	}
	return active
}

// Derives what `key`'s shaders read, and at which Metal argument-table
// slots, from the program declarations (matching
// shaders_declarations_darwin.odin). Returns memory from `allocator`; free
// with `shader_table_destroy`.
@(private)
shader_table :: proc(key: ^mln_gfx.Shader_Key, has_fragment: bool, allocator := context.allocator) -> Shader_Table {
	bindings := make([dynamic]Shader_Table_Binding, allocator)
	reads := make([dynamic]mln_gfx.Shader_Binding, allocator)
	global_vertex, global_fragment: bool
	push :: proc(bindings: ^[dynamic]Shader_Table_Binding, resource: Resource, index: int, vertex, fragment: bool) {
		if !vertex && !fragment {
			return
		}
		for &bound in bindings {
			if bound.resource == resource {
				bound.slot.vertex |= vertex
				bound.slot.fragment |= fragment
				return
			}
		}
		append(bindings, Shader_Table_Binding{resource, Slot{index = index, vertex = vertex, fragment = fragment}})
	}
	buffers := mln_gfx.shader_key_buffers(key)
	for buffer in mln_gfx.shader_key_buffers_next(&buffers) {
		buffer := buffer
		vertex := mln_gfx.stages_vertex(buffer.stages)
		fragment := mln_gfx.stages_fragment(buffer.stages) && has_fragment
		if !vertex && !fragment {
			continue
		}
		if _, storage := buffer.kind.(mln_gfx.Buffer_Kind_Storage); storage {
			global_vertex |= vertex
			global_fragment |= fragment
		}
		push(&bindings, Resource_Buffer(buffer.id), mln_gfx.buffer_binding_index(buffer.id), vertex, fragment)
		mln_gfx.shader_binding_merge(
			&reads,
			mln_gfx.Shader_Binding_Buffer{id = buffer.id, min_size = u64(mln_gfx.program_buffer_min_size(&buffer))},
		)
	}
	if global_vertex || global_fragment {
		push(
			&bindings,
			Resource_Global_Index{},
			mln_gfx.buffer_binding_index(mln_gfx.GLOBAL_INDEX_ID),
			global_vertex,
			global_fragment,
		)
	}
	textures := mln_gfx.shader_key_textures(key)
	for slot, texture in mln_gfx.shader_key_textures_next(&textures) {
		vertex := mln_gfx.stages_vertex(texture.stages)
		fragment := mln_gfx.stages_fragment(texture.stages) && has_fragment
		if !vertex && !fragment {
			continue
		}
		push(&bindings, Resource_Texture(slot), int(slot), vertex, fragment)
		if mln_gfx.program_texture_sampled(texture) {
			push(&bindings, Resource_Sampler(slot), int(slot), vertex, fragment)
		}
		mln_gfx.shader_binding_merge(
			&reads,
			mln_gfx.Shader_Binding_Texture {
				slot = slot,
				depth_compare = mln_gfx.program_texture_is_depth_compare(texture),
			},
		)
	}
	return Shader_Table{bindings = bindings, reads = reads}
}

// A shader's functions.
@(private)
Functions :: struct {
	vertex:   ^MTL.Function, // Strong (+1).
	fragment: ^MTL.Function, // Strong (+1); nil for none.
}

// What a prepared compile hands over from the job's thread: the functions, or
// the error, whose text is owned by `allocator`.
@(private)
Functions_Result :: struct {
	value:     Functions,
	err:       mln_gfx.Gpu_Error,
	// The allocator of `err`'s text.
	allocator: runtime.Allocator,
}

@(private)
functions_result_destroy :: proc(self: ^Functions_Result) {
	self.value.vertex->release()
	self.value.fragment->release()
	mln_gfx.gpu_error_destroy(&self.err, self.allocator)
	self^ = {}
}

// Compiles the MSL of `key`'s program with its defines, in an autorelease
// pool of its own. Fails with `Gpu_Error_Unsupported` for a program
// without MSL. The error's text lives in temp memory.
@(private)
compile_shader :: proc(
	device: ^MTL.Device,
	key: ^mln_gfx.Shader_Key,
) -> (
	functions: Functions,
	err: mln_gfx.Gpu_Error,
) {
	program := key.program
	source := program.sources.msl
	if source == nil {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s has no MSL", program.name))
	}
	text := compose(source, program, context.temp_allocator) or_return
	support.autorelease_scope()
	values := mln_gfx.shader_key_define_values(key, context.temp_allocator)
	return compile(
		device,
		program.name,
		text,
		source.vertex_main_function,
		source.fragment_main_function,
		values,
		source.fast_math,
	)
}

// Compiles `source`, with `defines` as preprocessor macros and with fast
// math if `fast_math`, and finds its `vertex` function and its `fragment`
// one, if named. The error's text lives in temp memory.
@(private = "file")
compile :: proc(
	device: ^MTL.Device,
	name: string,
	source: string,
	vertex: string,
	fragment: string,
	defines: []mln_gfx.Define_Value,
	fast_math: bool,
) -> (
	functions: Functions,
	err: mln_gfx.Gpu_Error,
) {
	keys := make([]^NS.Object, len(defines), context.temp_allocator)
	values := make([]^NS.Object, len(defines), context.temp_allocator)
	for define, i in defines {
		keys[i] = NS.to_ns_string(define.name)
		values[i] = NS.to_ns_string(define.value)
	}
	macros: ^NS.Dictionary
	if len(defines) > 0 {
		macros = NS.Dictionary.alloc()->initWithObjects(
			(^NS.id)(raw_data(values)),
			(^^NS.Copying)(raw_data(keys)),
			NS.UInteger(len(defines)),
		)
	} else {
		macros = NS.Dictionary.alloc()->init()
	}
	defer macros->release()
	for i in 0 ..< len(defines) {
		keys[i]->release()
		values[i]->release()
	}
	options := MTL.CompileOptions.alloc()->init()
	defer options->release()
	options->setPreprocessorMacros(macros)
	// Fast math is Metal's default.
	if !fast_math {
		// Its replacement, mathMode, needs macOS 15 and iOS 18.
		options->setFastMathEnabled(false)
	}
	options->setLanguageVersion(._2_4)
	// Lets the position outputs marked [[invariant]] be computed the same
	// way in every shader.
	options->setPreserveInvariance(true)

	text := NS.to_ns_string(source)
	defer text->release()
	library, library_err := device->newLibraryWithSource(text, options)
	// The library, not the error, says whether it compiled: Metal may also
	// report warnings through the error.
	if library == nil {
		description := "" if library_err == nil else library_err->localizedDescription()->odinString()
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", name, description))
	}
	defer library->release()
	function :: proc(library: ^MTL.Library, name: string, function: string) -> (^MTL.Function, mln_gfx.Gpu_Error) {
		function_name := NS.to_ns_string(function)
		defer function_name->release()
		made := library->newFunctionWithName(function_name)
		if made == nil {
			return nil, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s has no function %s", name, function))
		}
		return made, nil
	}
	vertex_function := function(library, name, vertex) or_return
	defer if err != nil {
		vertex_function->release()
	}
	fragment_function: ^MTL.Function
	if len(fragment) != 0 {
		fragment_function = function(library, name, fragment) or_return
	}
	return Functions{vertex_function, fragment_function}, nil
}
