package mln_gfx

import "core:slice"
import "core:strings"
import "mln:support"

// What a program reads, the same on every backend, and the text it
// compiles from in each language.
//
// A program is a package variable, whose address is its identity. The
// constructors that program declarations call are `proc "contextless"`, so
// that those variables can call them in their initializers; those that read a
// uniform block's layout take its `^Block` (`&<name>_block`). The lookups
// (`program_location`, `program_define`, `program_texture_slot`,
// `program_buffer_id`, `program_block_binding`, `program_vertices_binding`)
// return whether they found what they look up.

// A program: the buffers, attributes, textures and paint properties its
// shader reads, and the text its shaders compile from.
//
// A program is the package variable that declares it: two programs are
// equal only if they are the same variable. A backend compiles it from its text
// in the backend's language (`sources`).
//
// A buffer binds at the id of its `Program_Buffer` (`program_buffer_id`). A
// program reads the engine's paint parameters (`paint_params_buffer`) as its
// `paint_params` says, its projection as its `projection` says, and the
// draw's index where it reads a storage buffer. Each buffer, texture and
// attribute says which stages read it, and which of the program's variants
// do (`Variants`). An attribute's location is its index in `attributes`,
// or, past the vertex attributes', in `instance_attributes`, and a
// texture's slot its index in `textures`: a draw names them by these
// (`program_location`, `program_texture_slot`), and a backend binds each
// where its shaders read it, which is there unless its sources number them
// otherwise.
//
// Every slice and string is Borrowed: static.
Program :: struct {
	// Its name, for logs and labels.
	name:                string,
	// The buffers of its own that its shaders read.
	buffers:             []Program_Buffer,
	// The stages that read the engine's paint parameters (`paint_params_buffer`),
	// if any. The renderer binds them for every draw.
	paint_params:        Maybe(Stages),
	// How its vertex stage reads the draw's projection.
	projection:          Projection,
	// Whether the vertex stage honors `projection.depth_offset` in
	// `applyLayerDepth` on non-globe projections (positive for a fixed `[0,
	// 1]` viewport sublayer depth, negative to flatten clip Z to `0.0` under
	// a per-layer viewport depth range).
	clip_layer_depth:    bool,
	// The attributes that step once a vertex.
	attributes:          []Attribute,
	// The attributes that step once an instance.
	instance_attributes: []Attribute,
	// The textures it samples.
	textures:            []Program_Texture,
	// The paint properties it reads: those whose `HAS_UNIFORM_u_<name>` its
	// source tests, and no others, since a variant defines only these. At
	// most `PROPERTY_SET_CAPACITY`.
	properties:          []Property,
	// The defines a draw may add to its key (`program_define`): those of its
	// `Variants` `Defined` items, and those its sources test alone. At most
	// `DEFINE_CAPACITY`.
	defines:             []string,
	// The text its shaders compile from, in each language it has.
	sources:             Sources,
}

// How a `Program`'s vertex stage reads the draw's projection block, a
// `Projection_UBO`, at `PROJECTION_ID`.
// derive(Debug)
Projection :: enum {
	// It reads none: its geometry is in clip space or the view's, as a quad
	// over the whole frame.
	None,
	// From `projection_buffer`, the element of each draw.
	Per_Draw,
	// From `own_projection_buffer`, a block of the draw's own.
	Own,
}

// A buffer a program reads, by its name in the program's shaders.
//
// A program's buffers take the ids that the constructors give them
// (`shaders_bindings.odin`):
//
// - a uniform block that all of a layer's draws share, the id of its slot
//   (`program_buffer_uniform`);
// - a block of each draw's values, in a storage buffer of an element per
//   draw (`program_buffer_storage`) or in a uniform block of the draw's own
//   (`program_buffer_draw_uniform`), the id of the `Stages` that read it;
// - a vertex buffer that the vertex stage reads as a storage buffer, the id
//   of its slot (`program_buffer_vertices`).
Program_Buffer :: struct {
	// The id a draw binds it at.
	id:       Buffer_Binding,
	// The name its shaders read it by: the variable of a block, or of an
	// array of its elements or of the vertices. Borrowed: static.
	name:     string,
	kind:     Buffer_Kind,
	// The stages that read it.
	stages:   Stages,
	// The variants that read it.
	variants: Variants,
}

// How a program reads a `Program_Buffer`.
Buffer_Kind :: union #no_nil {
	// A block that all of a layer's draws share.
	Buffer_Kind_Uniform,
	// A block of the draw's own.
	Buffer_Kind_Draw_Uniform,
	// An array of blocks, `stride` bytes apart, which a shader indexes by
	// the draw's `globalIndex` (`Draw.global_index`). A stride larger than
	// the block's size is that of a union of the blocks of the layer's
	// programs, whose draws write one buffer.
	Buffer_Kind_Storage,
	// A vertex buffer, which the vertex stage reads as a storage buffer by
	// vertex index, where the backend binds one
	// (`Caps.binds_vertex_buffers`).
	Vertex_Word,
}
// Borrowed: static.
Buffer_Kind_Uniform :: distinct ^Block
// Borrowed: static.
Buffer_Kind_Draw_Uniform :: distinct ^Block
Buffer_Kind_Storage :: struct {
	block:  ^Block, // Borrowed: static.
	stride: int,
}

// The elements that a vertex stage reads from a vertex buffer.
Vertex_Word :: enum {
	// `u32`s, which pack integers.
	Uint,
	// `f32`s.
	Float,
	// Four `f32`s at a time, aligned to 16 bytes.
	Float4,
}

// A shader stage of a `Program`.
// derive(Debug)
Stage :: enum {
	// The vertex stage.
	Vertex,
	// The fragment stage.
	Fragment,
}

// Whether `stages` includes this stage.
@(require_results)
stage_reads :: proc(self: Stage, stages: Stages) -> bool {
	return stages_includes(stages, self)
}

// The stages of a program that read an item of it. Those that read a block
// of each draw's values give the block its id: a program has one such
// block for each, and the block that both stages read takes the id of
// uniform slot 0, so a program with one has its uniform block at slot 1.
// derive(Debug)
Stages :: enum {
	// Only the vertex stage.
	Vertex,
	// Only the fragment stage.
	Fragment,
	// Both stages.
	Both,
}

// Whether the vertex stage is one of these.
@(require_results)
stages_vertex :: proc(self: Stages) -> bool {
	return self == .Vertex || self == .Both
}

// Whether the fragment stage is one of these.
@(require_results)
stages_fragment :: proc(self: Stages) -> bool {
	return self == .Fragment || self == .Both
}

// Whether `stage` is one of these.
@(require_results)
stages_includes :: proc(self: Stages, stage: Stage) -> bool {
	switch stage {
	case .Vertex:
		return stages_vertex(self)
	case .Fragment:
		return stages_fragment(self)
	}
	return false
}

// The id of a block of each draw's values that these stages read.
@(require_results)
stages_id :: proc "contextless" (self: Stages) -> Block_Binding {
	switch self {
	case .Vertex:
		return VERTEX_DRAW_ID
	case .Fragment:
		return FRAGMENT_DRAW_ID
	case .Both:
		return FIRST_UNIFORM_ID
	}
	return FIRST_UNIFORM_ID
}

// The variants of a program that read an item of it, which a backend's
// source declares it in.
Variants :: union #no_nil {
	// All of them.
	Variants_All,
	// Those that stand on terrain (`TERRAIN_DEFINE`).
	Variants_Standing,
	// Those that read some of the program's properties per vertex: not
	// every one from its uniform.
	Variants_Per_Vertex,
	// Those compiled with the define of this name, which a draw adds to its
	// key (`shader_key_with_define`).
	// Borrowed: static.
	string,
}
Variants_All :: struct {}
Variants_Standing :: struct {}
Variants_Per_Vertex :: struct {}

// The uniform block `name` of the block `block`, which all the draws of a
// layer share, at uniform block slot `slot`, 0 or 1, and which `stages`
// read.
@(require_results)
program_buffer_uniform :: proc "contextless" (
	block: ^Block,
	name: string,
	slot: int,
	stages: Stages,
) -> Program_Buffer {
	assert_contextless(slot < UNIFORM_SLOTS, "a program has two uniform block slots")
	return program_buffer_make(FIRST_UNIFORM_ID + Block_Binding(slot), name, Buffer_Kind_Uniform(block), stages)
}

// The uniform block `name` of the block `block` of a draw's own values,
// which `stages` read.
@(require_results)
program_buffer_draw_uniform :: proc "contextless" (block: ^Block, name: string, stages: Stages) -> Program_Buffer {
	return program_buffer_make(stages_id(stages), name, Buffer_Kind_Draw_Uniform(block), stages)
}

// The storage buffer `name` of a block `block` per draw, which `stages`
// read.
@(require_results)
program_buffer_storage :: proc "contextless" (block: ^Block, name: string, stages: Stages) -> Program_Buffer {
	kind := Buffer_Kind_Storage {
		block  = block,
		stride = block.size,
	}
	return program_buffer_make(stages_id(stages), name, kind, stages)
}

// The storage buffer `name` of elements of a `U`, a union of the block
// `block` and the blocks of the other programs whose draws write the buffer,
// which `stages` read. `U` is at least as large as `block`.
@(require_results)
program_buffer_union_storage :: proc "contextless" (
	block: ^Block,
	$U: typeid,
	name: string,
	stages: Stages,
) -> Program_Buffer {
	assert_contextless(block.size <= size_of(U), "a union is as large as its blocks")
	kind := Buffer_Kind_Storage {
		block  = block,
		stride = size_of(U),
	}
	return program_buffer_make(stages_id(stages), name, kind, stages)
}

// The vertex buffer `name`, which the vertex stage reads as a storage
// buffer of `word`s, at vertex buffer slot `slot`, 0, 1 or 2.
@(require_results)
program_buffer_vertices :: proc "contextless" (name: string, slot: int, word: Vertex_Word) -> Program_Buffer {
	assert_contextless(slot < VERTICES_SLOTS, "a program has three vertex buffer slots")
	return program_buffer_make(FIRST_VERTICES_ID + Vertices_Binding(slot), name, word, .Vertex)
}

@(private = "file")
program_buffer_make :: proc "contextless" (
	id: Buffer_Binding,
	name: string,
	kind: Buffer_Kind,
	stages: Stages,
) -> Program_Buffer {
	return Program_Buffer{id = id, name = name, kind = kind, stages = stages, variants = Variants_All{}}
}

// It, read only in `variants`.
@(require_results)
program_buffer_only_in :: proc "contextless" (self: Program_Buffer, variants: Variants) -> Program_Buffer {
	buffer := self
	buffer.variants = variants
	return buffer
}

// It, read by the fragment stage too, in the slot that it has: where a uniform
// block of both stages has the one that `.Both` would give it.
@(require_results)
program_buffer_shared_with_fragment :: proc "contextless" (self: Program_Buffer) -> Program_Buffer {
	buffer := self
	buffer.stages = .Both
	return buffer
}

// It, read by the vertex stage alone, in the slot that it has, which is
// `FRAGMENT_DRAW_ID` for a second buffer of each draw's values.
@(require_results)
program_buffer_vertex_only :: proc "contextless" (self: Program_Buffer) -> Program_Buffer {
	buffer := self
	buffer.stages = .Vertex
	return buffer
}

// The block the shaders read of it, or of each of its elements; nil for a
// vertex buffer. Borrowed: static.
@(require_results)
program_buffer_block :: proc(self: ^Program_Buffer) -> ^Block {
	switch kind in self.kind {
	case Buffer_Kind_Uniform:
		return (^Block)(kind)
	case Buffer_Kind_Draw_Uniform:
		return (^Block)(kind)
	case Buffer_Kind_Storage:
		return kind.block
	case Vertex_Word:
		return nil
	}
	return nil
}

// Bytes needed for one block, one storage element including its padding, or
// one element of a vertex buffer.
@(require_results)
program_buffer_min_size :: proc(self: ^Program_Buffer) -> int {
	switch kind in self.kind {
	case Buffer_Kind_Uniform:
		return kind.size
	case Buffer_Kind_Draw_Uniform:
		return kind.size
	case Buffer_Kind_Storage:
		return kind.stride
	case Vertex_Word:
		return size_of([4]f32) if kind == .Float4 else size_of(u32)
	}
	return 0
}

// The bytes between its elements; nil for a buffer of one block or of
// vertices.
@(require_results)
program_buffer_stride :: proc(self: ^Program_Buffer) -> Maybe(int) {
	if storage, ok := self.kind.(Buffer_Kind_Storage); ok {
		return storage.stride
	}
	return nil
}

// The paint parameters' block, which the renderer binds for every draw, and
// which the stages that a program's `paint_params` names read. Not written
// after start.
paint_params_buffer := program_buffer_make(
	PAINT_PARAMS_ID,
	"paintParams",
	Buffer_Kind_Uniform(&global_paint_params_ubo_block),
	.Both,
)

// The projection of each draw, a storage buffer that a layer writes from
// the tile projections of its draws. Not written after start.
projection_buffer := program_buffer_make(
	PROJECTION_ID,
	"projectionVector",
	Buffer_Kind_Storage{block = &projection_ubo_block, stride = size_of(Projection_UBO)},
	.Vertex,
)

// The projection of a draw's own. Not written after start.
own_projection_buffer := program_buffer_make(
	PROJECTION_ID,
	"projection",
	Buffer_Kind_Draw_Uniform(&projection_ubo_block),
	.Vertex,
)

// A vertex or instance attribute of a program, which its vertex stage reads
// (in GLSL and GLSL ES, as `a_<name>`): of a paint property's values where
// it has the property's name, which only the variants that read the
// property per vertex read.
Attribute :: struct {
	name:     string, // Borrowed: static.
	// The format a draw without data for it binds.
	format:   Attribute_Data_Type,
	// The variants that read it.
	variants: Variants,
}

// A texture a program reads (in GLSL and GLSL ES, as `u_<name>`).
Program_Texture :: struct {
	name:     string, // Borrowed: static.
	read:     Texture_Read,
	// The stages that read it.
	stages:   Stages,
	// The variants that read it.
	variants: Variants,
}

// How a program's shaders read a `Program_Texture`.
// derive(Debug)
Texture_Read :: enum {
	// With a sampler, which may filter it.
	Filtered,
	// With a sampler that doesn't filter it: of a format that can't be
	// filtered, as `Rgba32_Float`.
	Unfiltered,
	// Texel by texel, without a sampler.
	Texels,
	// A depth texture read with a hardware comparison sampler.
	Depth_Compare,
}

// A slot that the program's shaders don't read, which keeps the textures
// after it at the slots their sources name.
PROGRAM_TEXTURE_UNUSED :: Program_Texture {
	read     = .Filtered,
	stages   = .Both,
	variants = Variants_All{},
}

// Whether a shader may filter it as a color texture.
@(require_results)
program_texture_filterable :: proc(self: ^Program_Texture) -> bool {
	return self.read == .Filtered
}

// Whether its shaders read it with a sampler.
@(require_results)
program_texture_sampled :: proc(self: ^Program_Texture) -> bool {
	return self.read != .Texels
}

// Whether its shaders read it as a depth texture with a comparison sampler.
@(require_results)
program_texture_is_depth_compare :: proc(self: ^Program_Texture) -> bool {
	return self.read == .Depth_Compare
}

// Whether it is `PROGRAM_TEXTURE_UNUSED`.
@(require_results)
program_texture_is_unused :: proc(self: ^Program_Texture) -> bool {
	return len(self.name) == 0
}

// A paint property a program reads: from its uniform, `u_<name>`, in a
// variant that reads it from there, otherwise from the values a layer binds
// to the program's attribute of its name.
//
// Borrowed: static.
Property :: distinct string

// The properties of a program that a variant reads from their uniforms, by
// their index in `Program.properties`, a bit each.
Property_Set :: distinct u16

// The most properties a program has.
PROPERTY_SET_CAPACITY :: 8 * size_of(u16)

// The properties of `program` that `read` picks.
property_set_of :: proc {
	property_set_of_plain,
	property_set_of_data,
}

@(require_results)
property_set_of_plain :: proc(program: ^Program, read: proc(property: ^Property) -> bool) -> Property_Set {
	return property_set_of_data(
		program,
		proc(property: ^Property, read: proc(property: ^Property) -> bool) -> bool {return read(property)},
		read,
	)
}

@(require_results)
property_set_of_data :: proc(
	program: ^Program,
	read: proc(property: ^Property, data: $D) -> bool,
	data: D,
) -> Property_Set {
	bits_: u16
	for &property, index in program.properties {
		if index >= PROPERTY_SET_CAPACITY {
			break
		}
		if read(&property, data) {
			bits_ |= u16(1) << uint(index)
		}
	}
	return Property_Set(bits_)
}

// Whether it has the property at `index`.
@(require_results)
property_set_contains :: proc(self: Property_Set, index: int) -> bool {
	return index >= 0 && index < PROPERTY_SET_CAPACITY && u16(self) & (u16(1) << uint(index)) != 0
}

// The define that compiles a program's globe variants.
GLOBE_DEFINE :: "PROJECTION_GLOBE"
// The define that compiles a program's variants that stand on terrain.
TERRAIN_DEFINE :: "TERRAIN"
// The define that compiles a program's 2D variants that apply the layer's
// depth (`Program.clip_layer_depth`).
CLIP_LAYER_DEPTH_DEFINE :: "CLIP_LAYER_DEPTH"
// The defines the engine itself sets on shader variants.
ENGINE_DEFINES :: [3]string{GLOBE_DEFINE, TERRAIN_DEFINE, CLIP_LAYER_DEPTH_DEFINE}
// The start of the define that has a variant read the property named by the
// rest from its uniform.
UNIFORM_DEFINE_PREFIX :: "HAS_UNIFORM_u_"

// One of a program's `defines`, which a draw adds to its key
// (`shader_key_with_define`). Borrowed: static.
Define :: distinct string

// The most defines a program declares.
DEFINE_CAPACITY :: 8 * size_of(u8)

// The location of the attribute `name`: its index in `attributes`, or in
// `instance_attributes` past the vertex attributes'. False where the program
// has no such attribute.
@(require_results)
program_location :: proc(self: ^Program, name: string) -> (location: int, ok: bool) {
	if index, found := position(self.attributes, name); found {
		return index, true
	}
	if index, found := position(self.instance_attributes, name); found {
		return len(self.attributes) + index, true
	}
	return 0, false
}

// The attribute at `location` (`program_location`), and the step of its
// buffer; false past the attributes. `attribute` is Borrowed: static.
@(require_results)
program_attribute_at :: proc(self: ^Program, location: int) -> (step: Vertex_Step, attribute: ^Attribute, ok: bool) {
	if location < 0 {
		return {}, nil, false
	}
	if location < len(self.attributes) {
		return .Vertex, &self.attributes[location], true
	}
	index := location - len(self.attributes)
	if index < len(self.instance_attributes) {
		return .Instance, &self.instance_attributes[index], true
	}
	return {}, nil, false
}

// The vertex attributes, then the instance attributes, each with its
// location.
Program_Locations_Iter :: struct {
	program:  ^Program, // Borrowed: static.
	location: int,
}

// The attributes, each with its location and the step of its buffer.
@(require_results)
program_locations :: proc(self: ^Program) -> Program_Locations_Iter {
	return Program_Locations_Iter{program = self, location = 0}
}

// The next attribute. `attribute` is Borrowed: static.
program_locations_next :: proc(
	it: ^Program_Locations_Iter,
) -> (
	location: int,
	step: Vertex_Step,
	attribute: ^Attribute,
	ok: bool,
) {
	location = it.location
	step, attribute = program_attribute_at(it.program, location) or_return
	it.location += 1
	return location, step, attribute, true
}

// The define `name` of `defines`. False where the program doesn't declare
// it, or declares it past `DEFINE_CAPACITY`.
@(require_results)
program_define :: proc(self: ^Program, name: string) -> (define: Define, ok: bool) {
	index := program_define_index(self, name) or_return
	return Define(self.defines[index]), true
}

// The index of the define `name` in `defines`.
@(require_results)
program_define_index :: proc(self: ^Program, name: string) -> (index: int, ok: bool) {
	for define, i in self.defines {
		if i >= DEFINE_CAPACITY {
			break
		}
		if define == name {
			return i, true
		}
	}
	return 0, false
}

// The index of the property `name` in `properties`.
@(require_results)
program_property_index :: proc(self: ^Program, name: string) -> (index: int, ok: bool) {
	for property, i in self.properties {
		if i >= PROPERTY_SET_CAPACITY {
			break
		}
		if string(property) == name {
			return i, true
		}
	}
	return 0, false
}

// The defines of the variants that read some of its buffers, attributes or
// textures only where a draw adds the define (`Variants` `Defined`), and
// those its sources test (`Sources.defines`), each once, sorted. Returns
// memory from `allocator`, of static strings; free it with `delete`.
@(require_results)
program_variant_defines :: proc(self: ^Program, allocator := context.allocator) -> []string {
	defines := make([dynamic]string, allocator)
	add :: proc(defines: ^[dynamic]string, variants: Variants) {
		if define, ok := variants.(string); ok {
			append(defines, define)
		}
	}
	for buffer in self.buffers {
		add(&defines, buffer.variants)
	}
	locations := program_locations(self)
	for _, _, attribute in program_locations_next(&locations) {
		add(&defines, attribute.variants)
	}
	for texture in self.textures {
		add(&defines, texture.variants)
	}
	append(&defines, ..self.sources.defines)
	support.sort_unstable(defines[:])
	// Drops each define equal to the one before it.
	kept := 0
	for define, i in defines {
		if i > 0 && define == defines[kept - 1] {
			continue
		}
		defines[kept] = define
		kept += 1
	}
	return defines[:kept]
}

// Whether each of `programs` samples at most `MAX_TEXTURES` textures.
@(require_results)
program_assert_textures_fit :: proc(programs: []^Program) -> bool {
	for program in programs {
		if len(program.textures) > MAX_TEXTURES {
			return false
		}
	}
	return true
}

// Whether the program declares a depth-compare texture at `slot`.
@(require_results)
program_is_depth_compare :: proc(self: ^Program, slot: Texture_Slot) -> bool {
	index := int(slot)
	return index < len(self.textures) && program_texture_is_depth_compare(&self.textures[index])
}

// The slot of the texture `name`, its index in `textures`. False where the
// program has no such texture, or has it past `MAX_TEXTURES`.
@(require_results)
program_texture_slot :: proc(self: ^Program, name: string) -> (slot: Texture_Slot, ok: bool) {
	for &texture, index in self.textures {
		if index >= MAX_TEXTURES {
			break
		}
		if !program_texture_is_unused(&texture) && texture.name == name {
			return Texture_Slot(index), true
		}
	}
	return 0, false
}

// The id of the buffer `name` of `buffers`. False where the program has no
// such buffer.
@(require_results)
program_buffer_id :: proc(self: ^Program, name: string) -> (id: Buffer_Binding, ok: bool) {
	for buffer in self.buffers {
		if buffer.name == name {
			return buffer.id, true
		}
	}
	return {}, false
}

// The id of the block `name` of `buffers`. False as `program_buffer_id`
// is, and where the buffer isn't a block.
@(require_results)
program_block_binding :: proc(self: ^Program, name: string) -> (id: Block_Binding, ok: bool) {
	buffer := program_buffer_id(self, name) or_return
	return buffer.(Block_Binding)
}

// The id of the vertex buffer `name` of `buffers`, which the vertex stage
// reads as a storage buffer. False as `program_buffer_id` is, and where the
// buffer isn't a vertex buffer.
@(require_results)
program_vertices_binding :: proc(self: ^Program, name: string) -> (id: Vertices_Binding, ok: bool) {
	buffer := program_buffer_id(self, name) or_return
	return buffer.(Vertices_Binding)
}

// The engine's buffer that the program reads its projection from, as its
// `projection` says; nil for none. Borrowed: static.
@(require_results)
program_projection_buffer :: proc(self: ^Program) -> ^Program_Buffer {
	switch self.projection {
	case .None:
		return nil
	case .Per_Draw:
		return &projection_buffer
	case .Own:
		return &own_projection_buffer
	}
	return nil
}

// Whether the fragment prelude can use the frame's paint parameters.
@(require_results)
program_fragment_reads_paint_params :: proc(self: ^Program) -> bool {
	stages, ok := self.paint_params.?
	return ok && stages_fragment(stages)
}

// The paint parameters, the projection buffer, then the program's own
// buffers.
Program_All_Buffers_Iter :: struct {
	program: ^Program, // Borrowed: static.
	// 0: the paint parameters; 1: the projection buffer; from 2, the
	// program's own buffer at `index - 2`.
	index:   int,
}

// Every buffer the program reads: the paint parameters (with the stages that
// read them), the projection buffer if any, and its own buffers.
@(require_results)
program_all_buffers :: proc(self: ^Program) -> Program_All_Buffers_Iter {
	return Program_All_Buffers_Iter{program = self, index = 0}
}

program_all_buffers_next :: proc(it: ^Program_All_Buffers_Iter) -> (buffer: Program_Buffer, ok: bool) {
	for {
		switch it.index {
		case 0:
			it.index = 1
			if stages, reads := it.program.paint_params.?; reads {
				buffer = paint_params_buffer
				buffer.stages = stages
				return buffer, true
			}
		case 1:
			it.index = 2
			if projection := program_projection_buffer(it.program); projection != nil {
				return projection^, true
			}
		case:
			index := it.index - 2
			if index >= len(it.program.buffers) {
				return {}, false
			}
			it.index += 1
			return it.program.buffers[index], true
		}
	}
}

// Whether `attribute` carries the per-vertex values of one of this
// program's `properties`.
@(require_results)
program_is_property :: proc(self: ^Program, attribute: ^Attribute) -> bool {
	for property in self.properties {
		if string(property) == attribute.name {
			return true
		}
	}
	return false
}

// The preprocessor `#if` directive that guards items read only in
// `variants`, or nil when every variant reads them. Returns a string from
// `allocator`.
@(require_results)
program_variant_condition :: proc(
	self: ^Program,
	variants: Variants,
	allocator := context.allocator,
) -> Maybe(string) {
	switch name in variants {
	case Variants_All:
		return nil
	case Variants_Standing:
		return strings.concatenate({"#if defined(", TERRAIN_DEFINE, ")"}, allocator)
	case Variants_Per_Vertex:
		if len(self.properties) == 0 {
			return nil
		}
		b := strings.builder_make(allocator)
		strings.write_string(&b, "#if ")
		for property, i in self.properties {
			if i > 0 {
				strings.write_string(&b, " || ")
			}
			strings.write_string(&b, "!defined(")
			strings.write_string(&b, UNIFORM_DEFINE_PREFIX)
			strings.write_string(&b, string(property))
			strings.write_string(&b, ")")
		}
		return strings.to_string(b)
	case string:
		return strings.concatenate({"#if defined(", name, ")"}, allocator)
	}
	return nil
}

// The preprocessor `#if` directives (one per line) that guard `attribute`:
// its `Variants` condition and, when it backs a paint property,
// `!defined(HAS_UNIFORM_u_<name>)`. Returns a string from `allocator`.
@(require_results)
program_attribute_condition :: proc(
	self: ^Program,
	attribute: ^Attribute,
	allocator := context.allocator,
) -> Maybe(string) {
	property: Maybe(string)
	if program_is_property(self, attribute) {
		property = strings.concatenate({"#if !defined(", UNIFORM_DEFINE_PREFIX, attribute.name, ")"}, allocator)
	}
	variants := program_variant_condition(self, attribute.variants, allocator)
	v, has_variants := variants.?
	p, has_property := property.?
	switch {
	case !has_variants && !has_property:
		return nil
	case has_variants && !has_property:
		return v
	case !has_variants && has_property:
		return p
	case:
		condition := strings.concatenate({v, "\n", p}, allocator)
		delete(v, allocator)
		delete(p, allocator)
		return condition
	}
}

// The key of the variant that reads `uniforms`, properties of the program,
// from their uniforms, for `variant`'s projection: a `HAS_UNIFORM_u_<name>`
// define for each of `uniforms`, and the globe's and terrain's defines of
// its variant. The pixel ratio isn't part of it: shaders read it from the
// paint parameters, so one variant draws at every ratio.
@(require_results)
program_variant_key :: proc(self: ^Program, uniforms: []Property, variant: Projection_Variant) -> Shader_Key {
	picked := property_set_of(self, proc(property: ^Property, uniforms: []Property) -> bool {
			return slice.contains(uniforms, property^)
		}, uniforms)
	return Shader_Key{program = self, projection = variant, uniforms = picked}
}

// Writes `body` to `out`, wrapped in the `#if` lines of `condition` and
// matching `#endif` lines when `condition` is not nil.
write_conditional :: proc(out: ^strings.Builder, condition: Maybe(string), body: string) {
	condition, has_condition := condition.?
	if !has_condition {
		strings.write_string(out, body)
		return
	}
	strings.write_string(out, condition)
	strings.write_byte(out, '\n')
	strings.write_string(out, body)
	for _ in 0 ..< count_lines(condition) {
		strings.write_string(out, "#endif\n")
	}
}

// Like `write_conditional` for a body that `write` appends to `out`: its
// error `E` (nil is success) ends it.
try_write_conditional :: proc(
	$E: typeid,
	out: ^strings.Builder,
	condition: Maybe(string),
	write: proc(out: ^strings.Builder) -> E,
) -> E {
	condition, has_condition := condition.?
	if !has_condition {
		return write(out)
	}
	strings.write_string(out, condition)
	strings.write_byte(out, '\n')
	write(out) or_return
	for _ in 0 ..< count_lines(condition) {
		strings.write_string(out, "#endif\n")
	}
	return nil
}

// The index of the attribute `name` in `attributes`.
@(private = "file")
position :: proc(attributes: []Attribute, name: string) -> (index: int, ok: bool) {
	for attribute, i in attributes {
		if attribute.name == name {
			return i, true
		}
	}
	return 0, false
}

// Hashes its address, which is its identity.
program_hash :: proc(self: ^Program, h: ^support.Hasher) {
	support.hasher_write_u64(h, u64(uintptr(self)))
}

// Writes its name.
program_debug_format :: proc(b: ^strings.Builder, self: ^Program) {
	strings.write_string(b, self.name)
}

// The number of lines of `text`: a last line without its `\n` counts, an
// empty one after a last `\n` does not.
@(private = "file")
count_lines :: proc(text: string) -> int {
	lines := 0
	rest := text
	for _ in strings.split_lines_iterator(&rest) {
		lines += 1
	}
	return lines
}
