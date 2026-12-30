package mln_engine

// In-process shader program validation and `mln_plugin.Program` implementation
// for `mln_plugin.Program_Desc`.
//
// A descriptor is validated in every dialect it has, but only the dialects that
// this build compiles (`mln_gfx.SOURCES_*_ENABLED`) are compared and kept.
//
// A `Validated_*` value comes from the `allocator` of the proc that makes it,
// which its `_destroy` takes; interning copies out of it.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// Built-in programs may also bind feature rows after the plugin texture slots.
#assert(mln_plugin.MAX_TEXTURES <= mln_gfx.MAX_TEXTURES)

// The engine's program of a plugin. Counted by reference, as the implementation
// of its `mln_plugin.Program` (`&program.program_handle`); it owns nothing.
// Crosses threads.
@(private)
Engine_Program :: struct {
	using arc:      support.Arc,
	program_handle: mln_plugin.Program,
	program:        ^mln_gfx.Program, // Borrowed: interned, valid for the process.
}

@(private = "file", rodata)
engine_program_vtable := mln_plugin.Program_VTable {
	buffer_id    = engine_program_buffer_id,
	texture_slot = engine_program_texture_slot,
}

// The `Engine_Program` that `handle` is the interface of; `ok` is false for
// another implementation's.
@(private, require_results)
as_engine_program :: proc(handle: ^mln_plugin.Program) -> (program: ^Engine_Program, ok: bool) {
	if handle == nil || handle.vtable != &engine_program_vtable {
		return nil, false
	}
	return container_of(handle, Engine_Program, "program_handle"), true
}

@(private = "file")
engine_program_buffer_id :: proc(handle: ^mln_plugin.Program, name: string) -> (id: u32, err: mln_plugin.Error) {
	self := container_of(handle, Engine_Program, "program_handle")
	for buf in self.program.buffers {
		if buf.name == name {
			return u32(mln_gfx.buffer_binding_index(buf.id)), nil
		}
	}
	return 0, mln_plugin.error_not_foundf("program '%s' has no buffer named '%s'", self.program.name, name)
}

@(private = "file")
engine_program_texture_slot :: proc(handle: ^mln_plugin.Program, name: string) -> (slot: u32, err: mln_plugin.Error) {
	self := container_of(handle, Engine_Program, "program_handle")
	for tex, index in self.program.textures {
		if tex.name == name {
			converted, ok := support.try_int_cast(u32, index)
			if !ok {
				return 0, mln_plugin.error_invalid_argument("texture slot overflow")
			}
			return converted, nil
		}
	}
	return 0, mln_plugin.error_not_foundf("program '%s' has no texture named '%s'", self.program.name, name)
}

// The interned name of `program`'s vertex or instance attribute `name`, valid
// for as long as the program. The error lives in temp memory.
resolve_attribute_name :: proc(program: ^mln_gfx.Program, name: string) -> (attribute: string, err: mln_plugin.Error) {
	for attr in program.attributes {
		if attr.name == name {
			return attr.name, nil
		}
	}
	for attr in program.instance_attributes {
		if attr.name == name {
			return attr.name, nil
		}
	}
	return "", invalid_argument("program '%s' has no attribute named '%s'", program.name, name)
}

// The block of `program`'s uniform buffer `buffer_name`, valid for as long as
// the program. The error lives in temp memory.
resolve_uniform_block :: proc(
	program: ^mln_gfx.Program,
	buffer_name: string,
) -> (
	block: ^mln_gfx.Block,
	err: mln_plugin.Error,
) {
	for buffer in program.buffers {
		if buffer.name == buffer_name {
			uniform, ok := buffer.kind.(mln_gfx.Buffer_Kind_Uniform)
			if !ok {
				return nil, invalid_argument(
					"buffer '%s' on program '%s' is not a shared layer uniform block",
					buffer_name,
					program.name,
				)
			}
			return (^mln_gfx.Block)(uniform), nil
		}
	}
	return nil, invalid_argument("program '%s' has no uniform buffer named '%s'", program.name, buffer_name)
}

@(require_results)
to_attribute_format :: proc(format: mln_plugin.Attribute_Format) -> mln_gfx.Attribute_Data_Type {
	@(static, rodata)
	attribute_formats := [mln_plugin.Attribute_Format]mln_gfx.Attribute_Data_Type {
		.Byte               = .Byte,
		.Byte2              = .Byte2,
		.Byte3              = .Byte3,
		.Byte4              = .Byte4,
		.U_Byte             = .U_Byte,
		.U_Byte2            = .U_Byte2,
		.U_Byte3            = .U_Byte3,
		.U_Byte4            = .U_Byte4,
		.Short              = .Short,
		.Short2             = .Short2,
		.Short3             = .Short3,
		.Short4             = .Short4,
		.U_Short            = .U_Short,
		.U_Short2           = .U_Short2,
		.U_Short3           = .U_Short3,
		.U_Short4           = .U_Short4,
		.Int                = .Int,
		.Int2               = .Int2,
		.Int3               = .Int3,
		.Int4               = .Int4,
		.U_Int              = .U_Int,
		.U_Int2             = .U_Int2,
		.U_Int3             = .U_Int3,
		.U_Int4             = .U_Int4,
		.Float              = .Float,
		.Float2             = .Float2,
		.Float3             = .Float3,
		.Float4             = .Float4,
		.U_Byte4_Normalized = .U_Byte4_Normalized,
	}
	return attribute_formats[format]
}

@(private = "file", require_results)
to_stages :: proc(stages: mln_plugin.Shader_Stages) -> mln_gfx.Stages {
	@(static, rodata)
	converted := [mln_plugin.Shader_Stages]mln_gfx.Stages {
		.Vertex   = .Vertex,
		.Fragment = .Fragment,
		.Both     = .Both,
	}
	return converted[stages]
}

@(private = "file", require_results)
to_projection :: proc(mode: mln_plugin.Projection_Uniforms) -> mln_gfx.Projection {
	@(static, rodata)
	projections := [mln_plugin.Projection_Uniforms]mln_gfx.Projection {
		.None     = .None,
		.Per_Draw = .Per_Draw,
		.Own      = .Own,
	}
	return projections[mode]
}

@(private = "file", require_results)
to_texture_read :: proc(read: mln_plugin.Texture_Read) -> mln_gfx.Texture_Read {
	@(static, rodata)
	texture_reads := [mln_plugin.Texture_Read]mln_gfx.Texture_Read {
		.Filtered      = .Filtered,
		.Unfiltered    = .Unfiltered,
		.Texels        = .Texels,
		.Depth_Compare = .Depth_Compare,
	}
	return texture_reads[read]
}

@(private = "file", require_results)
to_precision :: proc(p: mln_plugin.Glsl_Precision) -> mln_gfx.Precision {
	@(static, rodata)
	precisions := [mln_plugin.Glsl_Precision]mln_gfx.Precision {
		.Low    = .Low,
		.Medium = .Medium,
		.High   = .High,
	}
	return precisions[p]
}

// The type of a block's member, and its alignment and size in bytes. The error
// lives in temp memory.
@(private = "file")
member_layout :: proc(
	ty: mln_plugin.Block_Member_Type,
) -> (
	member: mln_gfx.Member_Type,
	alignment: int,
	size: int,
	err: mln_plugin.Error,
) {
	switch array_length in ty {
	case mln_plugin.Block_Member_Type_Float:
		return mln_gfx.Member_Type_Float{}, 4, 4, nil
	case mln_plugin.Block_Member_Type_Int:
		return mln_gfx.Member_Type_Int{}, 4, 4, nil
	case mln_plugin.Block_Member_Type_Uint:
		return mln_gfx.Member_Type_Uint{}, 4, 4, nil
	case mln_plugin.Block_Member_Type_Vec2:
		return mln_gfx.Member_Type_Vec2{}, 8, 8, nil
	case mln_plugin.Block_Member_Type_Vec3:
		return mln_gfx.Member_Type_Vec3{}, 16, 12, nil
	case mln_plugin.Block_Member_Type_Vec4:
		return mln_gfx.Member_Type_Vec4{}, 16, 16, nil
	case mln_plugin.Block_Member_Type_Mat4:
		return mln_gfx.Member_Type_Mat4{}, 16, 64, nil
	case u32:
		if array_length == 0 {
			return {}, 0, 0, mln_plugin.error_invalid_argument("Vec4Array member must have length > 0")
		}
		length, in_range := support.try_int_cast(int, array_length)
		if !in_range {
			return {}, 0, 0, mln_plugin.error_invalid_argument("Vec4Array length out of range")
		}
		byte_size, overflowed := intrinsics.overflow_mul(length, 16)
		if overflowed {
			return {}, 0, 0, mln_plugin.error_invalid_argument("Vec4Array member byte size overflow")
		}
		return length, 16, byte_size, nil
	}
	return
}

@(private = "file")
Validated_Member :: struct {
	name:   string, // Owned.
	ty:     mln_gfx.Member_Type,
	offset: int,
}

// Returns memory from `allocator`; free it with `validated_member_destroy`.
@(private = "file", require_results)
validated_member_clone :: proc(self: ^Validated_Member, allocator := context.allocator) -> Validated_Member {
	return {name = strings.clone(self.name, allocator), ty = self.ty, offset = self.offset}
}

// Frees the name, which came from `allocator`.
@(private = "file")
validated_member_destroy :: proc(self: ^Validated_Member, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

@(private = "file", require_results)
validated_member_equal :: proc(a, b: ^Validated_Member) -> bool {
	return a.name == b.name && a.ty == b.ty && a.offset == b.offset
}

@(private = "file")
Validated_Block :: struct {
	name:    string, // Owned.
	size:    int,
	members: [dynamic]Validated_Member, // Owned.
}

// Returns memory from `allocator`; free it with `validated_block_destroy`.
@(private = "file", require_results)
validated_block_clone :: proc(self: ^Validated_Block, allocator := context.allocator) -> Validated_Block {
	members := make([dynamic]Validated_Member, 0, len(self.members), allocator)
	for &member in self.members {
		append(&members, validated_member_clone(&member, allocator))
	}
	return {name = strings.clone(self.name, allocator), size = self.size, members = members}
}

// Frees the name and the members, which came from `allocator`.
@(private = "file")
validated_block_destroy :: proc(self: ^Validated_Block, allocator := context.allocator) {
	delete(self.name, allocator)
	support.destroy_list(&self.members, validated_member_destroy, allocator)
	self^ = {}
}

@(private = "file", require_results)
validated_block_equal :: proc(a, b: ^Validated_Block) -> bool {
	if a.name != b.name || a.size != b.size || len(a.members) != len(b.members) {
		return false
	}
	for &member, i in a.members {
		if !validated_member_equal(&member, &b.members[i]) {
			return false
		}
	}
	return true
}

@(private = "file")
Validated_Variants :: union #no_nil {
	Validated_Variants_All,
	Validated_Variants_Standing,
	Validated_Variants_Per_Vertex,
	string, // The define that it is only with. Owned.
}

@(private = "file")
Validated_Variants_All :: struct {}
@(private = "file")
Validated_Variants_Standing :: struct {}
@(private = "file")
Validated_Variants_Per_Vertex :: struct {}

// Frees the define's name, which came from `allocator`.
@(private = "file")
validated_variants_destroy :: proc(self: ^Validated_Variants, allocator := context.allocator) {
	if text, ok := self.(string); ok {
		delete(text, allocator)
	}
	self^ = {}
}

@(private = "file")
Validated_Buffer_Kind :: union #no_nil {
	Validated_Buffer_Kind_Uniform,
	Validated_Buffer_Kind_Draw_Uniform,
	Validated_Buffer_Kind_Storage,
	mln_gfx.Vertex_Word, // A vertex buffer, of these words.
}

@(private = "file")
Validated_Buffer_Kind_Uniform :: distinct Validated_Block // Owned.
@(private = "file")
Validated_Buffer_Kind_Draw_Uniform :: distinct Validated_Block // Owned.
@(private = "file")
Validated_Buffer_Kind_Storage :: struct {
	block:  Validated_Block, // Owned.
	stride: int,
}

// Destroys the block, which came from `allocator`.
@(private = "file")
validated_buffer_kind_destroy :: proc(self: ^Validated_Buffer_Kind, allocator := context.allocator) {
	switch &kind in self {
	case Validated_Buffer_Kind_Uniform:
		validated_block_destroy((^Validated_Block)(&kind), allocator)
	case Validated_Buffer_Kind_Draw_Uniform:
		validated_block_destroy((^Validated_Block)(&kind), allocator)
	case Validated_Buffer_Kind_Storage:
		validated_block_destroy(&kind.block, allocator)
	case mln_gfx.Vertex_Word:
	}
	self^ = {}
}

@(private = "file")
Validated_Buffer :: struct {
	id:       mln_gfx.Buffer_Binding,
	name:     string, // Owned.
	kind:     Validated_Buffer_Kind, // Owned.
	stages:   mln_gfx.Stages,
	variants: Validated_Variants, // Owned.
}

// Frees the name, the block and the variants, which came from `allocator`.
@(private = "file")
validated_buffer_destroy :: proc(self: ^Validated_Buffer, allocator := context.allocator) {
	delete(self.name, allocator)
	validated_buffer_kind_destroy(&self.kind, allocator)
	validated_variants_destroy(&self.variants, allocator)
	self^ = {}
}

@(private = "file")
Validated_Attribute :: struct {
	name:     string, // Owned.
	format:   mln_gfx.Attribute_Data_Type,
	variants: Validated_Variants, // Owned.
}

// Frees the name and the variants, which came from `allocator`.
@(private = "file")
validated_attribute_destroy :: proc(self: ^Validated_Attribute, allocator := context.allocator) {
	delete(self.name, allocator)
	validated_variants_destroy(&self.variants, allocator)
	self^ = {}
}

@(private = "file")
Validated_Texture :: struct {
	name:     string, // Owned.
	read:     mln_gfx.Texture_Read,
	stages:   mln_gfx.Stages,
	variants: Validated_Variants, // Owned.
}

// Frees the name and the variants, which came from `allocator`.
@(private = "file")
validated_texture_destroy :: proc(self: ^Validated_Texture, allocator := context.allocator) {
	delete(self.name, allocator)
	validated_variants_destroy(&self.variants, allocator)
	self^ = {}
}

// Destroys the attributes, which are from the array's allocator, and frees the
// array.
@(private = "file")
validated_attributes_destroy :: proc(attributes: ^[dynamic]Validated_Attribute) {
	support.destroy_all(attributes[:], validated_attribute_destroy, attributes.allocator)
	delete(attributes^)
	attributes^ = {}
}

// Returns memory from `allocator`; free it with `validated_variants_destroy`.
// The error lives in temp memory.
@(private = "file")
validate_variants :: proc(
	v: mln_plugin.Variants,
	label: string,
	allocator := context.allocator,
) -> (
	variants: Validated_Variants,
	err: mln_plugin.Error,
) {
	switch text in v {
	case mln_plugin.Variants_All:
		return Validated_Variants_All{}, nil
	case mln_plugin.Variants_Standing:
		return Validated_Variants_Standing{}, nil
	case mln_plugin.Variants_Per_Vertex:
		return Validated_Variants_Per_Vertex{}, nil
	case string:
		if text == "" {
			return {}, invalid_argument("%s must not be empty for Variants::Defined", label)
		}
		return strings.clone(text, allocator), nil
	}
	return
}

// Returns memory from `allocator`; free it with `validated_block_destroy`. The
// error lives in temp memory.
@(private = "file")
validate_block :: proc(
	desc: mln_plugin.Block_Desc,
	context_: string,
	allocator := context.allocator,
) -> (
	block: Validated_Block,
	err: mln_plugin.Error,
) {
	if desc.name == "" {
		return {}, invalid_argument("%s: block name must not be empty", context_)
	}
	byte_size := int(desc.byte_size)
	if byte_size == 0 || byte_size % 16 != 0 {
		err = invalid_argument("block '%s' byte_size (%d) must be non-zero and a multiple of 16", desc.name, byte_size)
		return
	}
	validated := Validated_Block {
		members = make([dynamic]Validated_Member, 0, len(desc.members), allocator),
	}
	defer if err != nil {
		validated_block_destroy(&validated, allocator)
	}
	seen_members := make(map[string]struct{}, context.temp_allocator)
	running_offset := 0

	for m in desc.members {
		if m.name == "" {
			return {}, invalid_argument("block '%s' has a member with an empty name", desc.name)
		}
		if m.name in seen_members {
			return {}, invalid_argument("block '%s' has duplicate member '%s'", desc.name, m.name)
		}
		seen_members[m.name] = {}
		ty, alignment, elem_size := member_layout(m.ty) or_return
		offset := int(m.offset)
		if offset != running_offset {
			err = invalid_argument(
				"block '%s' member '%s' offset %d does not match expected contiguous offset %d",
				desc.name,
				m.name,
				offset,
				running_offset,
			)
			return
		}
		if offset % alignment != 0 {
			err = invalid_argument(
				"block '%s' member '%s' offset %d is not aligned to %d bytes",
				desc.name,
				m.name,
				offset,
				alignment,
			)
			return
		}
		overflowed: bool
		running_offset, overflowed = intrinsics.overflow_add(running_offset, elem_size)
		if overflowed {
			return {}, invalid_argument("block '%s' member offset overflow", desc.name)
		}
		append(&validated.members, Validated_Member{name = strings.clone(m.name, allocator), ty = ty, offset = offset})
	}

	if running_offset != byte_size {
		err = invalid_argument(
			"block '%s' members end at %d bytes, expected byte_size %d",
			desc.name,
			running_offset,
			byte_size,
		)
		return
	}

	validated.name = strings.clone(desc.name, allocator)
	validated.size = byte_size
	return validated, nil
}

// Adds the attributes' names to `seen`, borrowed from `attrs`. Returns memory
// from `allocator`; free each item with `validated_attribute_destroy`. The error
// lives in temp memory.
@(private = "file")
validate_attributes :: proc(
	attrs: []mln_plugin.Attribute_Desc,
	program_name: string,
	seen: ^map[string]struct{},
	allocator := context.allocator,
) -> (
	attributes: [dynamic]Validated_Attribute,
	err: mln_plugin.Error,
) {
	out := make([dynamic]Validated_Attribute, 0, len(attrs), allocator)
	defer if err != nil {
		validated_attributes_destroy(&out)
	}
	for a in attrs {
		if a.name == "" {
			return nil, invalid_argument("program '%s' has an attribute with an empty name", program_name)
		}
		if a.name in seen {
			return nil, invalid_argument("program '%s' has duplicate attribute '%s'", program_name, a.name)
		}
		seen[a.name] = {}
		variants := validate_variants(a.variants, "attribute.variants", allocator) or_return
		append(
			&out,
			Validated_Attribute {
				name = strings.clone(a.name, allocator),
				format = to_attribute_format(a.format),
				variants = variants,
			},
		)
	}
	return out, nil
}

@(private = "file")
interned_str_set: struct {
	once:  sync.Once, // makes `strs` and `arena`
	mutex: sync.Mutex,
	strs:  map[string]struct{}, // guarded by mutex. Its keys are `arena`'s.
	arena: mem.Dynamic_Arena, // guarded by mutex. Never freed.
}

@(private = "file")
interned_program_list: struct {
	once:     sync.Once, // makes `programs` and `arena`
	mutex:    sync.Mutex,
	programs: [dynamic]^mln_gfx.Program, // guarded by mutex. The programs are `arena`'s.
	arena:    mem.Dynamic_Arena, // guarded by mutex. Never freed.
}

// The strings that `intern_str` gave out, made on first use from
// `support.process_allocator()`.
//
// Lock order: `interned_programs`' mutex, then this one's.
@(private = "file")
interned_strs :: proc() -> ^type_of(interned_str_set) {
	sync.once_do(&interned_str_set.once, proc() {
		allocator := support.process_allocator()
		interned_str_set.strs = make(map[string]struct{}, allocator)
		mem.dynamic_arena_init(&interned_str_set.arena, allocator, allocator)
	})
	return &interned_str_set
}

// Every program that `program_with_source` made, made on first use from
// `support.process_allocator()`. `leak_str`, `leak_slice`, `leak_variants` and
// `leak_block` allocate from its arena, so their caller holds its mutex.
@(private = "file")
interned_programs :: proc() -> ^type_of(interned_program_list) {
	sync.once_do(&interned_program_list.once, proc() {
		allocator := support.process_allocator()
		interned_program_list.programs = make([dynamic]^mln_gfx.Program, allocator)
		mem.dynamic_arena_init(&interned_program_list.arena, allocator, allocator)
	})
	return &interned_program_list
}

// The one copy of `s` that lives for the process: equal strings give the same
// address. Copies `s`.
@(private, require_results)
intern_str :: proc(s: string) -> string {
	interned := interned_strs()
	sync.mutex_guard(&interned.mutex)
	key, _, just_inserted, _ := map_entry(&interned.strs, s)
	if just_inserted {
		key^ = strings.clone(s, mem.dynamic_arena_allocator(&interned.arena))
	}
	return key^
}

// What the parts of an interned program are from: the arena of
// `interned_programs`, whose mutex the caller holds.
@(private = "file", require_results)
leaked_allocator :: proc() -> runtime.Allocator {
	return mem.dynamic_arena_allocator(&interned_programs().arena)
}

// A copy of `s` that lives for the process.
@(private = "file", require_results)
leak_str :: proc(s: string) -> string {
	return strings.clone(s, leaked_allocator())
}

// A copy of `v`'s items that lives for the process.
@(private = "file", require_results)
leak_slice :: proc(v: []$T) -> []T {
	return slice.clone(v, leaked_allocator())
}

@(private = "file", require_results)
leak_variants :: proc(v: ^Validated_Variants) -> mln_gfx.Variants {
	switch s in v {
	case Validated_Variants_All:
		return mln_gfx.Variants_All{}
	case Validated_Variants_Standing:
		return mln_gfx.Variants_Standing{}
	case Validated_Variants_Per_Vertex:
		return mln_gfx.Variants_Per_Vertex{}
	case string:
		return intern_str(s)
	}
	return mln_gfx.Variants_All{}
}

@(private = "file", require_results)
leak_block :: proc(b: ^Validated_Block) -> ^mln_gfx.Block {
	members := make([]mln_gfx.Member, len(b.members), leaked_allocator())
	for &m, i in b.members {
		members[i] = {
			name   = intern_str(m.name),
			ty     = m.ty,
			offset = m.offset,
		}
	}
	return new_clone(mln_gfx.Block{name = intern_str(b.name), size = b.size, members = members}, leaked_allocator())
}

@(private = "file", require_results)
variants_match :: proc(a: mln_gfx.Variants, b: ^Validated_Variants) -> bool {
	switch define in a {
	case mln_gfx.Variants_All:
		_, ok := b.(Validated_Variants_All)
		return ok
	case mln_gfx.Variants_Standing:
		_, ok := b.(Validated_Variants_Standing)
		return ok
	case mln_gfx.Variants_Per_Vertex:
		_, ok := b.(Validated_Variants_Per_Vertex)
		return ok
	case string:
		text, ok := b.(string)
		return ok && define == text
	}
	return false
}

@(private = "file", require_results)
block_matches :: proc(a: ^mln_gfx.Block, b: ^Validated_Block) -> bool {
	if a.name != b.name || a.size != b.size || len(a.members) != len(b.members) {
		return false
	}
	for m, i in a.members {
		vm := &b.members[i]
		if m.name != vm.name || m.ty != vm.ty || m.offset != vm.offset {
			return false
		}
	}
	return true
}

@(private = "file", require_results)
buffer_kind_matches :: proc(a: mln_gfx.Buffer_Kind, b: ^Validated_Buffer_Kind) -> bool {
	switch x in a {
	case mln_gfx.Buffer_Kind_Uniform:
		y, ok := &b.(Validated_Buffer_Kind_Uniform)
		return ok && block_matches((^mln_gfx.Block)(x), (^Validated_Block)(y))
	case mln_gfx.Buffer_Kind_Draw_Uniform:
		y, ok := &b.(Validated_Buffer_Kind_Draw_Uniform)
		return ok && block_matches((^mln_gfx.Block)(x), (^Validated_Block)(y))
	case mln_gfx.Buffer_Kind_Storage:
		y, ok := &b.(Validated_Buffer_Kind_Storage)
		return ok && x.stride == y.stride && block_matches(x.block, &y.block)
	case mln_gfx.Vertex_Word:
		y, ok := b.(mln_gfx.Vertex_Word)
		return ok && x == y
	}
	return false
}

// `source` is nil for a program without GLSL.
@(private = "file", require_results)
sources_match :: proc(s: ^mln_gfx.Sources, desc: ^mln_plugin.Program_Desc, source: ^mln_gfx.Glsl_Source) -> bool {
	// An empty text stands for none.
	wgsl_text_matches :: proc(a: Maybe(string), b: string) -> bool {
		text, ok := a.?
		return ok == (b != "") && text == b
	}

	wgsl, has_wgsl := desc.wgsl.?
	has_wgsl &&= mln_gfx.SOURCES_WGSL_ENABLED
	if (s.wgsl != nil) != has_wgsl {
		return false
	}
	if has_wgsl {
		if !wgsl_text_matches(s.wgsl.vertex, wgsl.vertex) ||
		   !wgsl_text_matches(s.wgsl.fragment, wgsl.fragment) ||
		   !wgsl_text_matches(s.wgsl.prelude, wgsl.prelude) {
			return false
		}
	}
	msl, has_msl := desc.msl.?
	has_msl &&= mln_gfx.SOURCES_MSL_ENABLED
	if (s.msl != nil) != has_msl {
		return false
	}
	if has_msl {
		if s.msl.vertex_main_function != msl.vertex_main_function ||
		   s.msl.fragment_main_function != msl.fragment_main_function ||
		   s.msl.source != msl.source ||
		   s.msl.fast_math != msl.fast_math {
			return false
		}
	}
	hlsl, has_hlsl := desc.hlsl.?
	has_hlsl &&= mln_gfx.SOURCES_HLSL_ENABLED
	if (s.hlsl != nil) != has_hlsl {
		return false
	}
	if has_hlsl {
		if s.hlsl.shared != hlsl.shared ||
		   !slice.equal(s.hlsl.vertex, []string{hlsl.vertex}) ||
		   !slice.equal(s.hlsl.fragment, []string{hlsl.fragment}) {
			return false
		}
	}
	has_glsl := source != nil && mln_gfx.SOURCES_GLSL_ENABLED
	if (s.glsl != nil) != has_glsl {
		return false
	}
	if has_glsl && (s.glsl.vertex != source.vertex || s.glsl.fragment != source.fragment) {
		return false
	}
	spirv := desc.spirv if source == nil && mln_gfx.SOURCES_SPIRV_ENABLED else nil
	if (s.spirv != nil) != (spirv != nil) || !slice.equal(s.spirv, spirv) {
		return false
	}
	glsl_es, has_glsl_es := desc.glsl_es.?
	has_glsl_es &&= mln_gfx.SOURCES_GLSL_ES_ENABLED
	if (s.glsl_es != nil) != has_glsl_es {
		return false
	}
	if has_glsl_es {
		declarations := s.glsl_es.declarations
		if s.glsl_es.vertex != glsl_es.vertex ||
		   s.glsl_es.fragment != glsl_es.fragment ||
		   !slice.equal(declarations.highp_samplers, glsl_es.highp_samplers) ||
		   len(declarations.members) != len(glsl_es.member_precisions) ||
		   len(declarations.attributes) != len(glsl_es.attribute_precisions) {
			return false
		}
		for mp, i in glsl_es.member_precisions {
			member := declarations.members[i]
			if member.block.name != mp.block_name ||
			   member.precision != to_precision(mp.precision) ||
			   !slice.equal(member.names, mp.member_names) {
				return false
			}
		}
		for ap, i in glsl_es.attribute_precisions {
			attribute := declarations.attributes[i]
			if attribute.precision != to_precision(ap.precision) || !slice.equal(attribute.names, ap.attribute_names) {
				return false
			}
		}
	}
	return true
}

// A view of what `program_with_source` validated. Stack-built; every pointer
// and slice is Borrowed: valid until `program_with_source` returns.
@(private = "file")
Validated_Program :: struct {
	desc:                ^mln_plugin.Program_Desc,
	paint_params:        Maybe(mln_gfx.Stages),
	projection:          mln_gfx.Projection,
	buffers:             []Validated_Buffer,
	attributes:          []Validated_Attribute,
	instance_attributes: []Validated_Attribute,
	textures:            []Validated_Texture,
	properties:          []string,
	source:              ^mln_gfx.Glsl_Source, // Nil for a program without GLSL.
}

@(private = "file", require_results)
program_matches :: proc(p: ^mln_gfx.Program, v: ^Validated_Program) -> bool {
	attrs_match :: proc(a: []mln_gfx.Attribute, b: []Validated_Attribute) -> bool {
		if len(a) != len(b) {
			return false
		}
		for attr, i in a {
			validated := &b[i]
			if attr.name != validated.name ||
			   attr.format != validated.format ||
			   !variants_match(attr.variants, &validated.variants) {
				return false
			}
		}
		return true
	}
	if p.name != v.desc.name ||
	   p.paint_params != v.paint_params ||
	   p.projection != v.projection ||
	   p.clip_layer_depth != v.desc.clip_layer_depth ||
	   len(p.buffers) != len(v.buffers) {
		return false
	}
	for a, i in p.buffers {
		b := &v.buffers[i]
		if a.id != b.id ||
		   a.name != b.name ||
		   a.stages != b.stages ||
		   !variants_match(a.variants, &b.variants) ||
		   !buffer_kind_matches(a.kind, &b.kind) {
			return false
		}
	}
	if !attrs_match(p.attributes, v.attributes) ||
	   !attrs_match(p.instance_attributes, v.instance_attributes) ||
	   len(p.textures) != len(v.textures) {
		return false
	}
	for &a, i in p.textures {
		b := &v.textures[i]
		if b.name == "" {
			if !mln_gfx.program_texture_is_unused(&a) {
				return false
			}
		} else if a.name != b.name ||
		   a.read != b.read ||
		   a.stages != b.stages ||
		   !variants_match(a.variants, &b.variants) {
			return false
		}
	}
	if len(p.properties) != len(v.properties) {
		return false
	}
	for a, i in p.properties {
		if string(a) != v.properties[i] {
			return false
		}
	}
	return sources_match(&p.sources, v.desc, v.source)
}

// Validates a `Program_Desc` and gives a `Program` usable by the GPU backends,
// which lives for the process and is the same one for an identical descriptor.
// Copies what it keeps of `desc`. The error lives in temp memory.
create_program_static :: proc(desc: ^mln_plugin.Program_Desc) -> (program: ^mln_gfx.Program, err: mln_plugin.Error) {
	return program_with_source(desc, nil)
}

// The binding id and the kind of the buffer `b`, which `stages` read. Returns
// memory from `allocator`; free it with `validated_buffer_kind_destroy`. The
// error lives in temp memory.
@(private = "file")
validate_buffer_kind :: proc(
	b: ^mln_plugin.Buffer_Desc,
	stages: mln_gfx.Stages,
	allocator := context.allocator,
) -> (
	id: mln_gfx.Buffer_Binding,
	kind: Validated_Buffer_Kind,
	err: mln_plugin.Error,
) {
	desc, has_block := b.block.?
	switch b.kind {
	case .Uniform:
		slot := int(b.slot)
		uniform_id, in_range := mln_gfx.block_binding_uniform(slot)
		if !in_range {
			err = invalid_argument(
				"uniform buffer '%s' slot %d exceeds maximum (%d)",
				b.name,
				slot,
				mln_gfx.UNIFORM_SLOTS,
			)
			return
		}
		if !has_block {
			return {}, {}, invalid_argument("uniform buffer '%s' requires a block", b.name)
		}
		block := validate_block(desc, b.name, allocator) or_return
		return uniform_id, Validated_Buffer_Kind_Uniform(block), nil
	case .Draw_Uniform:
		if !has_block {
			return {}, {}, invalid_argument("draw uniform buffer '%s' requires a block", b.name)
		}
		block := validate_block(desc, b.name, allocator) or_return
		return mln_gfx.stages_id(stages), Validated_Buffer_Kind_Draw_Uniform(block), nil
	case .Storage:
		if !has_block {
			return {}, {}, invalid_argument("storage buffer '%s' requires a block", b.name)
		}
		block := validate_block(desc, b.name, allocator) or_return
		stride := block.size if b.storage_stride == 0 else int(b.storage_stride)
		if stride < block.size || stride % 16 != 0 {
			err = invalid_argument(
				"storage buffer '%s' stride (%d) must be >= block byte_size (%d) and a multiple of 16",
				b.name,
				stride,
				block.size,
			)
			validated_block_destroy(&block, allocator)
			return
		}
		return mln_gfx.stages_id(stages), Validated_Buffer_Kind_Storage{block = block, stride = stride}, nil
	case .Vertices_Uint, .Vertices_Float:
		slot := int(b.slot)
		vertices_id, in_range := mln_gfx.vertices_binding_slot(slot)
		if !in_range {
			err = invalid_argument(
				"vertex storage buffer '%s' slot %d exceeds maximum (%d)",
				b.name,
				slot,
				mln_gfx.VERTICES_SLOTS,
			)
			return
		}
		if stages != .Vertex {
			return {}, {}, invalid_argument("vertex storage buffer '%s' must use ShaderStages::Vertex", b.name)
		}
		if has_block {
			return {}, {}, invalid_argument("vertex storage buffer '%s' must not specify a block", b.name)
		}
		word: mln_gfx.Vertex_Word = .Uint if b.kind == .Vertices_Uint else .Float
		return vertices_id, word, nil
	}
	return
}

// The block of `kind`; nil for a vertex buffer. Borrowed: valid while `kind`
// is.
@(private = "file", require_results)
validated_buffer_kind_block :: proc(kind: ^Validated_Buffer_Kind) -> ^Validated_Block {
	switch &k in kind {
	case Validated_Buffer_Kind_Uniform:
		return (^Validated_Block)(&k)
	case Validated_Buffer_Kind_Draw_Uniform:
		return (^Validated_Block)(&k)
	case Validated_Buffer_Kind_Storage:
		return &k.block
	case mln_gfx.Vertex_Word:
	}
	return nil
}

// Public for the offline compiler, which so gets the same layout as the
// renderer.
//
// `source` is nil for a program without GLSL; else it must live for the
// process.
program_with_source :: proc(
	desc: ^mln_plugin.Program_Desc,
	source: ^mln_gfx.Glsl_Source,
) -> (
	program: ^mln_gfx.Program,
	err: mln_plugin.Error,
) {
	if desc.name == "" {
		return nil, mln_plugin.error_invalid_argument("program.name must not be empty")
	}
	if desc.clip_layer_depth && desc.projection == .None {
		return nil, mln_plugin.error_invalid_argument("program.clip_layer_depth requires a projection")
	}

	paint_params: Maybe(mln_gfx.Stages)
	if stages, ok := desc.paint_params.?; ok {
		paint_params = to_stages(stages)
	}
	projection := to_projection(desc.projection)

	// What is validated is freed on every return, as interning copies out of it.
	buffers := make([dynamic]Validated_Buffer, 0, len(desc.buffers))
	defer {
		support.destroy_list(&buffers, validated_buffer_destroy)
	}
	seen_buffer_ids := make(map[mln_gfx.Buffer_Binding]struct{}, context.temp_allocator)
	seen_buffer_names := make(map[string]struct{}, context.temp_allocator)
	// Each keyed by its own name.
	blocks_by_name := make(map[string]Validated_Block)
	defer {
		for _, &block in blocks_by_name {
			validated_block_destroy(&block)
		}
		delete(blocks_by_name)
	}

	for &b, idx in desc.buffers {
		if b.name == "" {
			return nil, invalid_argument("program '%s' buffer[%d] name must not be empty", desc.name, idx)
		}
		if b.name in seen_buffer_names {
			return nil, invalid_argument("program '%s' has duplicate buffer name '%s'", desc.name, b.name)
		}
		seen_buffer_names[b.name] = {}
		buffer := Validated_Buffer {
			stages = to_stages(b.stages),
		}
		defer if err != nil {
			validated_buffer_destroy(&buffer)
		}
		buffer.variants = validate_variants(b.variants, "buffer.variants") or_return
		buffer.id, buffer.kind = validate_buffer_kind(&b, buffer.stages) or_return

		if buffer.id in seen_buffer_ids {
			return nil, invalid_argument(
				"program '%s' buffer '%s' collides on binding id %d",
				desc.name,
				b.name,
				mln_gfx.buffer_binding_index(buffer.id),
			)
		}
		seen_buffer_ids[buffer.id] = {}

		if block := validated_buffer_kind_block(&buffer.kind); block != nil {
			if existing, found := &blocks_by_name[block.name]; found {
				if !validated_block_equal(existing, block) {
					return nil, invalid_argument(
						"program '%s' declares block '%s' with conflicting layouts",
						desc.name,
						block.name,
					)
				}
			} else {
				clone := validated_block_clone(block)
				blocks_by_name[clone.name] = clone
			}
		}

		buffer.name = strings.clone(b.name)
		append(&buffers, buffer)
	}

	attribute_count := len(desc.attributes) + len(desc.instance_attributes)
	if attribute_count > mln_gfx.MAX_ATTRIBUTES {
		return nil, invalid_argument(
			"program '%s' declares %d attributes, exceeding maximum (%d)",
			desc.name,
			attribute_count,
			mln_gfx.MAX_ATTRIBUTES,
		)
	}
	seen_attrs := make(map[string]struct{}, context.temp_allocator)
	attributes := validate_attributes(desc.attributes, desc.name, &seen_attrs) or_return
	defer validated_attributes_destroy(&attributes)
	instance_attributes := validate_attributes(desc.instance_attributes, desc.name, &seen_attrs) or_return
	defer validated_attributes_destroy(&instance_attributes)

	if len(desc.textures) > mln_plugin.MAX_TEXTURES {
		return nil, invalid_argument(
			"program '%s' declares %d textures, exceeding maximum (%d)",
			desc.name,
			len(desc.textures),
			mln_plugin.MAX_TEXTURES,
		)
	}
	textures := make([dynamic]Validated_Texture, 0, len(desc.textures))
	defer {
		support.destroy_list(&textures, validated_texture_destroy)
	}
	seen_textures := make(map[string]struct{}, context.temp_allocator)
	for t in desc.textures {
		if t.name != "" {
			if t.name in seen_textures {
				return nil, invalid_argument("program '%s' has duplicate texture name '%s'", desc.name, t.name)
			}
			seen_textures[t.name] = {}
		}
		variants := validate_variants(t.variants, "texture.variants") or_return
		append(
			&textures,
			Validated_Texture {
				name = strings.clone(t.name),
				read = to_texture_read(t.read),
				stages = to_stages(t.stages),
				variants = variants,
			},
		)
	}

	if len(desc.properties) > mln_gfx.PROPERTY_SET_CAPACITY {
		return nil, invalid_argument(
			"program '%s' has more than %d properties",
			desc.name,
			mln_gfx.PROPERTY_SET_CAPACITY,
		)
	}
	// The program's properties are the descriptor's own until they are
	// interned.
	seen_props := make(map[string]struct{}, context.temp_allocator)
	for p in desc.properties {
		if p == "" {
			return nil, invalid_argument("program '%s' has an empty property name", desc.name)
		}
		if p in seen_props {
			return nil, invalid_argument("program '%s' has duplicate property '%s'", desc.name, p)
		}
		seen_props[p] = {}
	}

	wgsl, has_wgsl := desc.wgsl.?
	msl, has_msl := desc.msl.?
	hlsl, has_hlsl := desc.hlsl.?
	glsl_es, has_glsl_es := desc.glsl_es.?
	if !has_wgsl && !has_msl && !has_hlsl && source == nil && desc.spirv == nil && !has_glsl_es {
		return nil, invalid_argument("program '%s' must provide at least one shader source", desc.name)
	}
	if has_wgsl && wgsl.vertex == "" && wgsl.fragment == "" {
		return nil, invalid_argument("program '%s' wgsl source must provide vertex or fragment text", desc.name)
	}
	if has_msl && (msl.vertex_main_function == "" || msl.fragment_main_function == "" || msl.source == "") {
		return nil, invalid_argument(
			"program '%s' msl source must provide non-empty vertex_main_function, fragment_main_function, and source",
			desc.name,
		)
	}
	if has_hlsl && (hlsl.vertex == "" || hlsl.fragment == "") {
		return nil, invalid_argument(
			"program '%s' hlsl source must provide non-empty vertex and fragment text",
			desc.name,
		)
	}
	if source == nil && desc.spirv != nil && len(desc.spirv) == 0 {
		return nil, mln_plugin.error_invalid_argument("empty Vulkan shader pack")
	}
	if has_glsl_es {
		if glsl_es.vertex == "" || glsl_es.fragment == "" {
			return nil, invalid_argument(
				"program '%s' glsl_es source must provide non-empty vertex and fragment text",
				desc.name,
			)
		}
		for mp in glsl_es.member_precisions {
			block, known := &blocks_by_name[mp.block_name]
			if !known {
				return nil, invalid_argument(
					"program '%s' glsl_es references unknown block '%s'",
					desc.name,
					mp.block_name,
				)
			}
			for m_name in mp.member_names {
				has_member := false
				for m in block.members {
					if m.name == m_name {
						has_member = true
						break
					}
				}
				if !has_member {
					return nil, invalid_argument(
						"program '%s' glsl_es references unknown member '%s' on block '%s'",
						desc.name,
						m_name,
						mp.block_name,
					)
				}
			}
		}
		for ap in glsl_es.attribute_precisions {
			for a_name in ap.attribute_names {
				if a_name not_in seen_attrs {
					return nil, invalid_argument(
						"program '%s' glsl_es references unknown attribute '%s'",
						desc.name,
						a_name,
					)
				}
			}
		}
		for t_name in glsl_es.highp_samplers {
			if t_name not_in seen_textures {
				return nil, invalid_argument("program '%s' glsl_es references unknown texture '%s'", desc.name, t_name)
			}
		}
	}

	// Reuse an identical already-interned static `Program` so that registering
	// the same plugin again takes no more memory.
	validated := Validated_Program {
		desc                = desc,
		paint_params        = paint_params,
		projection          = projection,
		buffers             = buffers[:],
		attributes          = attributes[:],
		instance_attributes = instance_attributes[:],
		textures            = textures[:],
		properties          = desc.properties,
		source              = source,
	}
	interned := interned_programs()
	sync.mutex_guard(&interned.mutex)
	for existing in interned.programs {
		if program_matches(existing, &validated) {
			return existing, nil
		}
	}

	// Copy what was validated into memory that lives for the process.
	leaked := leaked_allocator()
	block_cache := make(map[string]^mln_gfx.Block, context.temp_allocator)
	leak_cached_block :: proc(block_cache: ^map[string]^mln_gfx.Block, block: ^Validated_Block) -> ^mln_gfx.Block {
		if existing, found := block_cache[block.name]; found {
			return existing
		}
		leaked_block := leak_block(block)
		block_cache[leaked_block.name] = leaked_block
		return leaked_block
	}

	leaked_buffers := make([]mln_gfx.Program_Buffer, len(buffers), leaked)
	for &b, i in buffers {
		kind: mln_gfx.Buffer_Kind
		switch &k in b.kind {
		case Validated_Buffer_Kind_Uniform:
			kind = mln_gfx.Buffer_Kind_Uniform(leak_cached_block(&block_cache, (^Validated_Block)(&k)))
		case Validated_Buffer_Kind_Draw_Uniform:
			kind = mln_gfx.Buffer_Kind_Draw_Uniform(leak_cached_block(&block_cache, (^Validated_Block)(&k)))
		case Validated_Buffer_Kind_Storage:
			kind = mln_gfx.Buffer_Kind_Storage {
				block  = leak_cached_block(&block_cache, &k.block),
				stride = k.stride,
			}
		case mln_gfx.Vertex_Word:
			kind = k
		}
		leaked_buffers[i] = {
			id       = b.id,
			name     = intern_str(b.name),
			kind     = kind,
			stages   = b.stages,
			variants = leak_variants(&b.variants),
		}
	}

	leaked_attrs := make([]mln_gfx.Attribute, len(attributes), leaked)
	for &a, i in attributes {
		leaked_attrs[i] = {
			name     = intern_str(a.name),
			format   = a.format,
			variants = leak_variants(&a.variants),
		}
	}

	leaked_inst_attrs := make([]mln_gfx.Attribute, len(instance_attributes), leaked)
	for &a, i in instance_attributes {
		leaked_inst_attrs[i] = {
			name     = intern_str(a.name),
			format   = a.format,
			variants = leak_variants(&a.variants),
		}
	}

	leaked_textures := make([]mln_gfx.Program_Texture, len(textures), leaked)
	for &t, i in textures {
		if t.name == "" {
			leaked_textures[i] = mln_gfx.PROGRAM_TEXTURE_UNUSED
		} else {
			leaked_textures[i] = {
				name     = intern_str(t.name),
				read     = t.read,
				stages   = t.stages,
				variants = leak_variants(&t.variants),
			}
		}
	}

	leaked_props := make([]mln_gfx.Property, len(desc.properties), leaked)
	for p, i in desc.properties {
		leaked_props[i] = mln_gfx.Property(intern_str(p))
	}

	sources := mln_gfx.SOURCES_NONE
	if mln_gfx.SOURCES_WGSL_ENABLED && has_wgsl {
		leak_text :: proc(text: string) -> Maybe(string) {
			return leak_str(text) if text != "" else nil
		}
		leaked_wgsl := new_clone(
			mln_gfx.Wgsl_Source {
				vertex = leak_text(wgsl.vertex),
				fragment = leak_text(wgsl.fragment),
				prelude = leak_text(wgsl.prelude),
			},
			leaked,
		)
		sources = mln_gfx.sources_wgsl(sources, leaked_wgsl)
	}
	if mln_gfx.SOURCES_MSL_ENABLED && has_msl {
		leaked_msl := new_clone(
			mln_gfx.Msl_Source {
				vertex_main_function = leak_str(msl.vertex_main_function),
				fragment_main_function = leak_str(msl.fragment_main_function),
				source = leak_str(msl.source),
				fast_math = msl.fast_math,
			},
			leaked,
		)
		sources = mln_gfx.sources_msl(sources, leaked_msl)
	}
	if mln_gfx.SOURCES_HLSL_ENABLED && has_hlsl {
		leaked_hlsl := new_clone(
			mln_gfx.Hlsl_Source {
				shared = leak_str(hlsl.shared),
				vertex = leak_slice([]string{leak_str(hlsl.vertex)}),
				fragment = leak_slice([]string{leak_str(hlsl.fragment)}),
			},
			leaked,
		)
		sources = mln_gfx.sources_hlsl(sources, leaked_hlsl)
	}
	if source != nil {
		sources = mln_gfx.sources_glsl(sources, source)
	} else if mln_gfx.SOURCES_SPIRV_ENABLED && desc.spirv != nil {
		sources = mln_gfx.sources_spirv(sources, leak_slice(desc.spirv))
	}
	if mln_gfx.SOURCES_GLSL_ES_ENABLED && has_glsl_es {
		intern_names :: proc(names: []string) -> []string {
			interned_names := make([]string, len(names), leaked_allocator())
			for name, i in names {
				interned_names[i] = intern_str(name)
			}
			return interned_names
		}
		declarations := new(mln_gfx.Glsl_Es_Declarations, leaked)
		declarations.members = make(type_of(declarations.members), len(glsl_es.member_precisions), leaked)
		for mp, i in glsl_es.member_precisions {
			// Each block is one of the buffers', as checked above.
			declarations.members[i] = {
				block     = block_cache[mp.block_name],
				precision = to_precision(mp.precision),
				names     = intern_names(mp.member_names),
			}
		}
		declarations.attributes = make(type_of(declarations.attributes), len(glsl_es.attribute_precisions), leaked)
		for ap, i in glsl_es.attribute_precisions {
			declarations.attributes[i] = {
				precision = to_precision(ap.precision),
				names     = intern_names(ap.attribute_names),
			}
		}
		declarations.highp_samplers = intern_names(glsl_es.highp_samplers)
		leaked_glsl_es := new_clone(
			mln_gfx.Glsl_Es_Source {
				vertex = leak_str(glsl_es.vertex),
				fragment = leak_str(glsl_es.fragment),
				declarations = declarations,
			},
			leaked,
		)
		sources = mln_gfx.sources_glsl_es(sources, leaked_glsl_es)
	}

	program = new_clone(
		mln_gfx.Program {
			name = intern_str(desc.name),
			buffers = leaked_buffers,
			paint_params = paint_params,
			projection = projection,
			clip_layer_depth = desc.clip_layer_depth,
			attributes = leaked_attrs,
			instance_attributes = leaked_inst_attrs,
			textures = leaked_textures,
			properties = leaked_props,
			sources = sources,
		},
		leaked,
	)
	append(&interned.programs, program)
	return program, nil
}

// Creates a handle for a validated plugin program. The handle is from
// `allocator`, which must be thread-safe; free it with
// `mln_plugin.program_destroy`. The error lives in temp memory.
create_program :: proc(
	desc: ^mln_plugin.Program_Desc,
	allocator := context.allocator,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	static_program := create_program_static(desc) or_return
	// It owns nothing, so it has no destroy proc.
	self := support.arc_create(Engine_Program{program = static_program}, allocator)
	self.program_handle = {
		owner  = &self.arc,
		vtable = &engine_program_vtable,
	}
	return &self.program_handle, nil
}
