#+test
package mln_backends_glsl_tests_unit

// What the tests read of a SPIR-V module: its interface. The packs' modules are
// valid (`spirv-val`), so nothing here checks their framing.

import "core:fmt"

// A resource a module declares in a descriptor set.
Resource :: union {
	Resource_Uniform,
	Resource_Storage,
	Resource_Texture,
	Resource_Sampler,
}
// A uniform buffer, with the size of its struct.
Resource_Uniform :: distinct int
// A read-only storage buffer holding an array, with the array's stride.
Resource_Storage :: distinct int
Resource_Texture :: struct {}
Resource_Sampler :: struct {}

// A set and a binding in it.
Slot :: [2]u32

Scalar_Kind :: enum {
	Float,
	Sint,
	Uint,
}

// What passes through a location of a stage's interface: its scalar kind
// and component count and, between the stages, whether it is flat.
Varying :: struct {
	kind:       Scalar_Kind,
	components: int,
	flat:       bool,
}

// The interface of a module. The maps are in temp memory.
Module :: struct {
	bindings:       map[Slot]Resource,
	// The size of the push-constant block, if there is one.
	push_constants: Maybe(int),
	inputs:         map[u32]Varying,
	outputs:        map[u32]Varying,
	// What the module declares that a pipeline layout can't hold.
	failures:       [dynamic]string,
}

@(private = "file")
Decorations :: struct {
	set, binding, location:     Maybe(u32),
	flat, buffer_block:         bool,
	non_writable:               bool,
	array_stride:               int,
	offsets:                    [dynamic]int,
	members_non_writable:       int,
	built_in_members, built_in: bool,
}

@(private = "file")
Type :: union {
	Type_Scalar,
	Type_Vector,
	Type_Matrix,
	Type_Array,
	Type_Struct,
	Type_Pointer,
	Type_Image,
	Type_Sampler,
}
@(private = "file")
Type_Scalar :: distinct Scalar_Kind
@(private = "file")
Type_Vector :: struct {
	element: u32,
	count:   int,
}
@(private = "file")
Type_Matrix :: distinct Type_Vector
@(private = "file")
Type_Array :: struct {
	id, element: u32,
	// 0 for an array without a size.
	count:       int,
}
@(private = "file")
Type_Struct :: struct {
	id:      u32,
	members: []u32,
}
@(private = "file")
Type_Pointer :: distinct u32
@(private = "file")
Type_Image :: struct {}
@(private = "file")
Type_Sampler :: struct {}

@(private = "file")
Reader :: struct {
	types:       map[u32]Type,
	constants:   map[u32]u32,
	decorations: map[u32]Decorations,
}

// The interface of the module of `words`. In temp memory.
module_read :: proc(words: []u32) -> (module: Module) {
	context.allocator = context.temp_allocator
	OP_TYPE_INT :: 21
	OP_TYPE_FLOAT :: 22
	OP_TYPE_VECTOR :: 23
	OP_TYPE_MATRIX :: 24
	OP_TYPE_IMAGE :: 25
	OP_TYPE_SAMPLER :: 26
	OP_TYPE_ARRAY :: 28
	OP_TYPE_RUNTIME_ARRAY :: 29
	OP_TYPE_STRUCT :: 30
	OP_TYPE_POINTER :: 32
	OP_CONSTANT :: 43
	OP_VARIABLE :: 59
	OP_DECORATE :: 71
	OP_MEMBER_DECORATE :: 72
	reader: Reader
	for rest := words[5:]; len(rest) > 0; {
		op := rest[:rest[0] >> 16]
		rest = rest[len(op):]
		switch op[0] & 0xffff {
		case OP_DECORATE:
			decorations := reader.decorations[op[1]]
			decorate(&decorations, op[2], op[3:])
			reader.decorations[op[1]] = decorations
		case OP_MEMBER_DECORATE:
			decorations := reader.decorations[op[1]]
			decorate_member(&decorations, int(op[2]), op[3], op[4:])
			reader.decorations[op[1]] = decorations
		case OP_TYPE_INT:
			reader.types[op[1]] = Type_Scalar(.Sint if op[3] == 1 else .Uint)
		case OP_TYPE_FLOAT:
			reader.types[op[1]] = Type_Scalar(.Float)
		case OP_TYPE_VECTOR:
			reader.types[op[1]] = Type_Vector{op[2], int(op[3])}
		case OP_TYPE_MATRIX:
			reader.types[op[1]] = Type_Matrix{op[2], int(op[3])}
		case OP_TYPE_IMAGE:
			reader.types[op[1]] = Type_Image{}
		case OP_TYPE_SAMPLER:
			reader.types[op[1]] = Type_Sampler{}
		case OP_TYPE_ARRAY:
			reader.types[op[1]] = Type_Array{op[1], op[2], int(reader.constants[op[3]])}
		case OP_TYPE_RUNTIME_ARRAY:
			reader.types[op[1]] = Type_Array{op[1], op[2], 0}
		case OP_TYPE_STRUCT:
			reader.types[op[1]] = Type_Struct{op[1], op[2:]}
		case OP_TYPE_POINTER:
			reader.types[op[1]] = Type_Pointer(op[3])
		case OP_CONSTANT:
			reader.constants[op[2]] = op[3]
		case OP_VARIABLE:
			pointer, _ := reader.types[op[1]].(Type_Pointer)
			read_variable(&reader, &module, op[2], u32(pointer), op[3])
		}
	}
	return module
}

// The decorations that the tests read.
@(private = "file")
BUFFER_BLOCK :: 3
@(private = "file")
ARRAY_STRIDE :: 6
@(private = "file")
BUILT_IN :: 11
@(private = "file")
FLAT :: 14
@(private = "file")
NON_WRITABLE :: 24
@(private = "file")
LOCATION :: 30
@(private = "file")
BINDING :: 33
@(private = "file")
DESCRIPTOR_SET :: 34
@(private = "file")
OFFSET :: 35

@(private = "file")
decorate :: proc(decorations: ^Decorations, decoration: u32, operands: []u32) {
	switch decoration {
	case BUFFER_BLOCK:
		decorations.buffer_block = true
	case ARRAY_STRIDE:
		decorations.array_stride = int(operands[0])
	case BUILT_IN:
		decorations.built_in = true
	case FLAT:
		decorations.flat = true
	case NON_WRITABLE:
		decorations.non_writable = true
	case LOCATION:
		decorations.location = operands[0]
	case BINDING:
		decorations.binding = operands[0]
	case DESCRIPTOR_SET:
		decorations.set = operands[0]
	}
}

@(private = "file")
decorate_member :: proc(decorations: ^Decorations, member: int, decoration: u32, operands: []u32) {
	switch decoration {
	case BUILT_IN:
		decorations.built_in_members = true
	case NON_WRITABLE:
		decorations.members_non_writable += 1
	case OFFSET:
		if member >= len(decorations.offsets) {
			resize(&decorations.offsets, member + 1)
		}
		decorations.offsets[member] = int(operands[0])
	}
}

// Adds the variable `id` of the type `type` to `module`.
@(private = "file")
read_variable :: proc(reader: ^Reader, module: ^Module, id, type, storage_class: u32) {
	UNIFORM_CONSTANT :: 0
	INPUT :: 1
	UNIFORM :: 2
	OUTPUT :: 3
	PUSH_CONSTANT :: 9
	fail :: proc(module: ^Module, id: u32, format: string, args: ..any) {
		append(&module.failures, fmt.tprintf("%%%d: %s", id, fmt.tprintf(format, ..args)))
	}
	decorations := reader.decorations[id]
	structure, is_struct := reader.types[type].(Type_Struct)
	resource: Resource
	switch storage_class {
	case INPUT, OUTPUT:
		if decorations.built_in || is_struct && reader.decorations[type].built_in_members {
			return
		}
		location, has_location := decorations.location.?
		if !has_location {
			fail(module, id, "no location")
			return
		}
		varying := Varying {
			components = 1,
			flat       = decorations.flat,
		}
		element := type
		if vector, is_vector := reader.types[type].(Type_Vector); is_vector {
			varying.components = vector.count
			element = vector.element
		}
		scalar, is_scalar := reader.types[element].(Type_Scalar)
		if !is_scalar {
			fail(module, id, "location %d has no scalar or vector", location)
			return
		}
		varying.kind = Scalar_Kind(scalar)
		interface := &module.inputs if storage_class == INPUT else &module.outputs
		if location in interface {
			fail(module, id, "location %d is declared twice", location)
		}
		interface[location] = varying
		return
	case PUSH_CONSTANT:
		if module.push_constants != nil {
			fail(module, id, "a second push-constant block")
		}
		module.push_constants = type_size(reader, type)
		return
	case UNIFORM:
		if !is_struct {
			fail(module, id, "a buffer that isn't a struct")
			return
		}
		of_type := reader.decorations[type]
		if !of_type.buffer_block {
			// A block's size is a multiple of 16.
			resource = Resource_Uniform((type_size(reader, type) + 15) / 16 * 16)
			break
		}
		if !decorations.non_writable && of_type.members_non_writable != len(structure.members) {
			fail(module, id, "a storage buffer that isn't read-only")
		}
		if len(structure.members) != 1 {
			fail(module, id, "a storage buffer of %d members", len(structure.members))
			return
		}
		array, is_array := reader.types[structure.members[0]].(Type_Array)
		if !is_array || array.count != 0 {
			fail(module, id, "a storage buffer that isn't one unsized array")
			return
		}
		resource = Resource_Storage(reader.decorations[array.id].array_stride)
	case UNIFORM_CONSTANT:
		#partial switch _ in reader.types[type] {
		case Type_Image:
			resource = Resource_Texture{}
		case Type_Sampler:
			resource = Resource_Sampler{}
		case:
			fail(module, id, "a constant that isn't a texture or a sampler")
			return
		}
	case:
		// Private to the stage.
		return
	}
	set, has_set := decorations.set.?
	binding, has_binding := decorations.binding.?
	if !has_set || !has_binding {
		fail(module, id, "no set and binding")
		return
	}
	if (Slot{set, binding}) in module.bindings {
		fail(module, id, "set %d binding %d is declared twice", set, binding)
	}
	module.bindings[{set, binding}] = resource
}

// The bytes of the type `id` in a buffer.
@(private = "file")
type_size :: proc(reader: ^Reader, id: u32) -> int {
	switch type in reader.types[id] {
	case Type_Scalar:
		return 4
	case Type_Vector:
		return 4 * type.count
	case Type_Matrix:
		// Every matrix of the blocks has columns of 16 bytes.
		return 16 * type.count
	case Type_Array:
		return reader.decorations[type.id].array_stride * type.count
	case Type_Struct:
		last := len(type.members) - 1
		return reader.decorations[type.id].offsets[last] + type_size(reader, type.members[last])
	case Type_Pointer, Type_Image, Type_Sampler:
	}
	return 0
}
