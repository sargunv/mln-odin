package mln_gfx

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import "mln:support"

// The checks of `Gpu` calls that every backend makes alike.
//
// What a draw reads is checked where it is made: a backend runs
// `check_bindings` in `create_bindings` and `check_geometry` in
// `create_geometry`, with what it knows of the resources they name, and
// keeps what they return. A draw then needs only `check_draw`'s
// comparisons of what the pipeline, bindings and geometry it names were
// made for. `check_mips` checks a texture's mips and `check_samples` its
// samples in `create_texture`, `check_pass` a pass's attachments in
// `begin_pass`, `check_readback` a readback in `read_texture`, and
// `check_write` a write in `write_buffer`. `Dependents` keeps what pipelines, bindings
// and geometry are made of, which `destroy` checks.

// What the checks read of a buffer.
Buffer_Info :: struct {
	usage: Buffer_Usage,
	// The size the caller asked for, rounded up to a multiple of 4: the
	// bytes that writes, bindings and draws may reach.
	size:  u64,
}

// What the checks read of a texture.
Texture_Info :: struct {
	// nil for a texture made elsewhere, of a format with no
	// `Texture_Format`. Such a texture is a color attachment that no
	// pipeline draws into.
	format:       Maybe(Texture_Format),
	size:         Size,
	usage:        Texture_Usage,
	sample_count: u8,
}

// What the checks read of a sampler.
Sampler_Info :: struct {
	// Whether the sampler performs hardware depth comparison.
	compare: bool,
}

// A resource that a shader reads from its bindings.
Shader_Binding :: union #no_nil {
	// The buffer at uniform or storage buffer id `id`, of which the
	// shader reads at least `min_size` bytes: of a storage buffer, the
	// size of each of its elements, of which a draw reads the one at
	// `globalIndex`. 0 where the backend can't tell.
	Shader_Binding_Buffer,
	// The texture at texture slot `slot`, and its sampler. `depth_compare`
	// is true when the shader reads it as a depth comparison texture.
	Shader_Binding_Texture,
}

Shader_Binding_Buffer :: struct {
	id:       Buffer_Binding,
	min_size: u64,
}

Shader_Binding_Texture :: struct {
	slot:          Texture_Slot,
	depth_compare: bool,
}

// Adds `binding` to `reads`, or raises the existing entry's `min_size`
// when `reads` already has a buffer of the same `id` (such as when both
// stages read it). Returns `true` when `binding` was newly inserted.
shader_binding_merge :: proc(reads: ^[dynamic]Shader_Binding, binding: Shader_Binding) -> bool {
	buffer, is_buffer := binding.(Shader_Binding_Buffer)
	for &earlier in reads {
		if read, ok := &earlier.(Shader_Binding_Buffer); ok && is_buffer && read.id == buffer.id {
			read.min_size = max(read.min_size, buffer.min_size)
			return false
		}
		if earlier == binding {
			return false
		}
	}
	append(reads, binding)
	return true
}

// An error for an operation `what` that requires an open render pass. Its
// text lives in temp memory.
@(require_results)
no_pass :: proc(what: string) -> Gpu_Error {
	return Gpu_Error_Invalid(fmt.tprintf("%s outside a pass", what))
}

// An error for an operation `what` that cannot run while a render pass is
// open. Its text lives in temp memory.
@(require_results)
open_pass :: proc(what: string) -> Gpu_Error {
	return Gpu_Error_Invalid(fmt.tprintf("%s while a pass is open", what))
}

// A backend's resources, as the checks of bindings and geometry see them:
// not `ok` for an id the backend doesn't have. Each proc gets `data`. The struct
// is built on the stack for one call and never stored.
Lookup :: struct {
	buffer:  proc(id: Buffer_Id, data: rawptr) -> (info: Buffer_Info, ok: bool),
	texture: proc(id: Texture_Id, data: rawptr) -> (info: Texture_Info, ok: bool),
	sampler: proc(id: Sampler_Id, data: rawptr) -> (info: Sampler_Info, ok: bool),
	data:    rawptr, // Borrowed: valid for the call.
}

// Checks `desc`, whose shader reads `reads`: its entries name live
// resources, buffers of `Uniform` or `Storage` usage, or with
// `vertex_buffers` of `Vertex` usage, bound from an offset that
// `alignment` aligns, over a range inside the buffer that isn't empty, and
// `sampled` textures; no two entries bind one id; and an entry binds each
// of `reads`, a buffer range of at least the bytes the shader reads.
// Returns how many elements of the `Storage` buffers the shader reads that
// the entries bind, the global indices a draw may have: `max(u32)` where it
// reads none. A vertex buffer's elements don't count, which a shader reads
// by vertex index.
check_bindings :: proc(
	desc: ^Bindings_Desc,
	reads: []Shader_Binding,
	alignment: u32,
	vertex_buffers: bool,
	lookup: ^Lookup,
) -> (
	elements: u32,
	err: Gpu_Error,
) {
	label := desc.label
	for &entry, index in desc.entries {
		for &earlier in desc.entries[:index] {
			if same_id(&earlier, &entry) {
				b := strings.builder_make(context.temp_allocator)
				fmt.sbprintf(&b, "%s: two entries bind ", label)
				write_bind_group_entry_debug(&b, entry)
				strings.write_string(&b, "'s id")
				return 0, Gpu_Error_Invalid(strings.to_string(b))
			}
		}
		switch e in entry {
		case Bind_Group_Entry_Buffer:
			info, found := lookup.buffer(e.buffer, lookup.data)
			if !found {
				return 0, Gpu_Error_Unknown_Id("buffer")
			}
			if info.usage == .Index || (info.usage == .Vertex && !vertex_buffers) {
				return 0, invalid_buffer_entry(
					label,
					e.id,
					fmt.tprintf("a %s buffer", buffer_usage_debug_names[info.usage]),
				)
			}
			if e.size == 0 {
				return 0, invalid_buffer_entry(label, e.id, "an empty range")
			}
			if e.offset % u64(max(alignment, 1)) != 0 {
				return 0, invalid_buffer_entry(
					label,
					e.id,
					fmt.tprintf("an offset of %d, which %d doesn't align", e.offset, alignment),
				)
			}
			if end, overflow := intrinsics.overflow_add(e.offset, e.size); overflow || end > info.size {
				return 0, invalid_buffer_entry(
					label,
					e.id,
					fmt.tprintf("%d bytes at %d of a buffer of %d", e.size, e.offset, info.size),
				)
			}
		case Bind_Group_Entry_Texture:
			info, found := lookup.texture(e.texture, lookup.data)
			if !found {
				return 0, Gpu_Error_Unknown_Id("texture")
			}
			if !info.usage.sampled {
				return 0, Gpu_Error_Invalid(
					fmt.tprintf("%s: texture slot %d: a texture that isn't sampled", label, e.slot),
				)
			}
			if _, ok := lookup.sampler(e.sampler, lookup.data); !ok {
				return 0, Gpu_Error_Unknown_Id("sampler")
			}
		}
	}

	elements = max(u32)
	for binding in reads {
		entry: ^Bind_Group_Entry
		for &candidate in desc.entries {
			if entry_binds(&candidate, binding) {
				entry = &candidate
				break
			}
		}
		if entry == nil {
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "%s: the shader reads ", label)
			write_shader_binding_debug(&b, binding)
			strings.write_string(&b, ", which no entry binds")
			return 0, Gpu_Error_Invalid(strings.to_string(b))
		}
		switch b in binding {
		case Shader_Binding_Buffer:
			e := entry.(Bind_Group_Entry_Buffer) or_break
			if e.size < b.min_size {
				msg := strings.builder_make(context.temp_allocator)
				fmt.sbprintf(&msg, "%s: the shader reads %d bytes of buffer id ", label, b.min_size)
				buffer_binding_format(&msg, b.id)
				fmt.sbprintf(&msg, ", which binds %d", e.size)
				return 0, Gpu_Error_Invalid(strings.to_string(msg))
			}
			info, found := lookup.buffer(e.buffer, lookup.data)
			if !found {
				return 0, Gpu_Error_Unknown_Id("buffer")
			}
			if info.usage == .Storage && b.min_size > 0 {
				elements = min(elements, support.try_int_cast(u32, e.size / b.min_size) or_else max(u32))
			}
		case Shader_Binding_Texture:
			e := entry.(Bind_Group_Entry_Texture) or_break
			tex, found := lookup.texture(e.texture, lookup.data)
			if !found {
				return 0, Gpu_Error_Unknown_Id("texture")
			}
			samp, has_sampler := lookup.sampler(e.sampler, lookup.data)
			if !has_sampler {
				return 0, Gpu_Error_Unknown_Id("sampler")
			}
			format, has_format := tex.format.?
			is_depth := has_format && texture_format_is_depth(format)
			if b.depth_compare {
				if !is_depth {
					return 0, Gpu_Error_Invalid(
						fmt.tprintf("%s: depth-compare texture slot %d requires a depth texture", label, b.slot),
					)
				}
				if !samp.compare {
					return 0, Gpu_Error_Invalid(
						fmt.tprintf("%s: depth-compare texture slot %d requires a comparison sampler", label, b.slot),
					)
				}
			} else {
				if is_depth {
					return 0, Gpu_Error_Invalid(
						fmt.tprintf("%s: color texture slot %d cannot bind a depth texture", label, b.slot),
					)
				}
				if samp.compare {
					return 0, Gpu_Error_Invalid(
						fmt.tprintf("%s: color texture slot %d cannot bind a comparison sampler", label, b.slot),
					)
				}
			}
		}
	}
	return elements, nil
}

// Whether `entry` binds what `binding` reads.
@(private = "file")
entry_binds :: proc(entry: ^Bind_Group_Entry, binding: Shader_Binding) -> bool {
	switch b in binding {
	case Shader_Binding_Buffer:
		e, ok := entry.(Bind_Group_Entry_Buffer)
		return ok && e.id == b.id
	case Shader_Binding_Texture:
		e, ok := entry.(Bind_Group_Entry_Texture)
		return ok && e.slot == b.slot
	}
	return false
}

// Whether two entries bind the same id.
@(private = "file")
same_id :: proc(a: ^Bind_Group_Entry, b: ^Bind_Group_Entry) -> bool {
	switch x in a {
	case Bind_Group_Entry_Buffer:
		y, ok := b.(Bind_Group_Entry_Buffer)
		return ok && x.id == y.id
	case Bind_Group_Entry_Texture:
		y, ok := b.(Bind_Group_Entry_Texture)
		return ok && x.slot == y.slot
	}
	return false
}

// Checks a `gpu_write_buffer` of `len_` bytes at `offset` into a buffer of
// `size` bytes: that `offset` and `len_` are multiples of 4, and that the
// bytes end inside the buffer.
check_write :: proc(offset: u64, len_: int, size: u64) -> Gpu_Error {
	len_ := u64(len_)
	if offset % 4 != 0 || len_ % 4 != 0 {
		return Gpu_Error_Invalid(fmt.tprintf("a write of %d bytes at %d, not multiples of 4", len_, offset))
	}
	if end, overflow := intrinsics.overflow_add(offset, len_); overflow || end > size {
		return Gpu_Error_Invalid(fmt.tprintf("a write of %d bytes at %d to a buffer of %d", len_, offset, size))
	}
	return nil
}

// How much of its buffers geometry holds.
Geometry_Ranges :: struct {
	// The indices its index buffer holds.
	indices:   u32,
	// The instances its per-instance buffers hold, `max(u32)` where it
	// has none.
	instances: u32,
}

// Checks `desc`: vertex buffers of `Vertex` usage from an offset inside
// them, and an index buffer of `Index` usage. Returns what the buffers
// hold.
check_geometry :: proc(
	desc: ^Geometry_Desc,
	buffer: proc(id: Buffer_Id, data: $D) -> (info: Buffer_Info, ok: bool),
	data: D,
) -> (
	ranges: Geometry_Ranges,
	err: Gpu_Error,
) {
	instances := max(u32)
	for &binding, slot in desc.vertex_buffers {
		layout, offset := binding.layout, binding.slice.offset
		info, found := buffer(binding.slice.buffer, data)
		if !found {
			return {}, Gpu_Error_Unknown_Id("buffer")
		}
		if info.usage != .Vertex {
			return {}, Gpu_Error_Invalid(fmt.tprintf("a %s buffer in vertex buffer slot %d", buffer_usage_debug_names[info.usage], slot))
		}
		if offset >= info.size {
			return {}, Gpu_Error_Invalid(fmt.tprintf("vertex buffer slot %d from %d of %d bytes", slot, offset, info.size))
		}
		if layout.step == .Instance {
			instances = min(instances, elements(layout, info.size - offset))
		}
	}
	index, found := buffer(desc.index_buffer, data)
	if !found {
		return {}, Gpu_Error_Unknown_Id("buffer")
	}
	if index.usage != .Index {
		return {}, Gpu_Error_Invalid(fmt.tprintf("indices in a %s buffer", buffer_usage_debug_names[index.usage]))
	}
	indices := support.try_int_cast(u32, index.size / 2) or_else max(u32)
	return Geometry_Ranges{indices = indices, instances = instances}, nil
}

// How many elements of `layout` the `bytes_` of a buffer hold.
@(private = "file")
elements :: proc(layout: ^Vertex_Buffer_Layout, bytes_: u64) -> u32 {
	end: u64 = 0
	for attribute in layout.attributes {
		end = max(end, u64(attribute.offset) + u64(attribute_data_type_stride(attribute.format)))
	}
	if end == 0 {
		return max(u32)
	}
	if bytes_ < end {
		return 0
	}
	if layout.stride == 0 {
		return max(u32)
	}
	return support.try_int_cast(u32, (bytes_ - end) / u64(layout.stride) + 1) or_else max(u32)
}

// A number for each pair of a shader and the vertex buffer layouts its
// pipelines read, so that geometry and the pipelines that draw it can
// tell theirs equal with one comparison. Make one with
// `layout_tags_make`; free it with `layout_tags_destroy`.
Layout_Tags :: struct {
	// The tag of each set of layouts, by shader.
	tags: map[Shader_Id][dynamic]Layout_Tags_Tag, // Owned.
	next: u32,
}

// A set of layouts and its tag.
@(private = "file")
Layout_Tags_Tag :: struct {
	layouts: [dynamic]Vertex_Buffer_Layout, // Owned.
	tag:     u32,
}

// No layouts. What it keeps comes from `allocator`; free with `layout_tags_destroy`.
@(require_results)
layout_tags_make :: proc(allocator := context.allocator) -> Layout_Tags {
	return Layout_Tags{tags = make(map[Shader_Id][dynamic]Layout_Tags_Tag, allocator)}
}

// Frees every set of layouts that it keeps.
layout_tags_destroy :: proc(self: ^Layout_Tags) {
	for _, &tags in self.tags {
		for &tag in tags {
			support.destroy_list(&tag.layouts, vertex_buffer_layout_destroy)
		}
		delete(tags)
	}
	delete(self.tags)
	self^ = {}
}

// The tag of `shader` reading `layouts`, the same for every equal pair. The
// tags keep clones of the layouts.
layout_tags_tag :: proc(self: ^Layout_Tags, shader: Shader_Id, layouts: []^Vertex_Buffer_Layout) -> u32 {
	_, tags, _, _ := map_entry(&self.tags, shader)
	if tags.allocator.procedure == nil {
		tags^ = make([dynamic]Layout_Tags_Tag, self.tags.allocator)
	}
	search: for &made in tags {
		if len(made.layouts) != len(layouts) {
			continue
		}
		for &layout, i in made.layouts {
			if !vertex_buffer_layout_equal(&layout, layouts[i]) {
				continue search
			}
		}
		return made.tag
	}
	tag := self.next
	self.next += 1
	cloned := make([dynamic]Vertex_Buffer_Layout, 0, len(layouts), self.tags.allocator)
	for layout in layouts {
		append(&cloned, vertex_buffer_layout_clone(layout, self.tags.allocator))
	}
	append(tags, Layout_Tags_Tag{cloned, tag})
	return tag
}

// The buffers, textures, samplers and shaders that a backend's live
// pipelines, bindings and geometry were made of, which a backend keeps in
// debug builds: there, destroying one of them fails with
// `Gpu_Error_In_Use` until what was made of it goes. A backend records
// what it made in `create_pipeline` (`dependents_pipeline`),
// `create_bindings` (`dependents_bindings`) and `create_geometry`
// (`dependents_geometry`), and checks each `destroy` first
// (`dependents_remove`). Release builds (`-disable-assert`) keep nothing,
// and every destroy passes.
// Make one with `dependents_make`; free it with `dependents_destroy`.
Dependents :: struct {
	counts:  Dependents_Counts, // Owned.
	// What each of the live pipelines, bindings and geometry was made of.
	made_of: Dependents_Made_Of, // Owned.
}

when !ODIN_DISABLE_ASSERT {
	// How many of the live pipelines, bindings and geometry were made of each
	// resource; no entry for none.
	@(private = "file")
	Dependents_Counts :: map[Resource_Id]u32
	@(private = "file")
	Dependents_Made_Of :: map[Resource_Id][dynamic]Resource_Id
} else {
	@(private = "file")
	Dependents_Counts :: struct {}
	@(private = "file")
	Dependents_Made_Of :: struct {}
}

// Nothing made. What it keeps comes from `allocator`; free with
// `dependents_destroy`.
@(require_results)
dependents_make :: proc(allocator := context.allocator) -> Dependents {
	self: Dependents
	when !ODIN_DISABLE_ASSERT {
		self.counts = make(Dependents_Counts, allocator)
		self.made_of = make(Dependents_Made_Of, allocator)
	}
	return self
}

// Records that `pipeline` was made of its shader.
dependents_pipeline :: proc(self: ^Dependents, pipeline: Pipeline_Id, shader: Shader_Id) {
	when !ODIN_DISABLE_ASSERT {
		of := make([dynamic]Resource_Id, 0, 1, self.made_of.allocator)
		append(&of, Resource_Id(shader))
		dependents_made(self, pipeline, of)
	}
}

// Records that `bindings` were made of `desc`'s shader, buffers,
// textures and samplers.
dependents_bindings :: proc(self: ^Dependents, bindings: Bindings_Id, desc: ^Bindings_Desc) {
	when !ODIN_DISABLE_ASSERT {
		of := make([dynamic]Resource_Id, 0, 1 + 2 * len(desc.entries), self.made_of.allocator)
		append(&of, Resource_Id(desc.shader))
		for entry in desc.entries {
			switch e in entry {
			case Bind_Group_Entry_Buffer:
				append(&of, Resource_Id(e.buffer))
			case Bind_Group_Entry_Texture:
				append(&of, Resource_Id(e.texture), Resource_Id(e.sampler))
			}
		}
		dependents_made(self, bindings, of)
	}
}

// Records that `geometry` was made of `desc`'s shader and its vertex
// and index buffers.
dependents_geometry :: proc(self: ^Dependents, geometry: Geometry_Id, desc: ^Geometry_Desc) {
	when !ODIN_DISABLE_ASSERT {
		of := make([dynamic]Resource_Id, 0, 2 + len(desc.vertex_buffers), self.made_of.allocator)
		append(&of, Resource_Id(desc.shader))
		for binding in desc.vertex_buffers {
			append(&of, Resource_Id(binding.slice.buffer))
		}
		append(&of, Resource_Id(desc.index_buffer))
		dependents_made(self, geometry, of)
	}
}

when !ODIN_DISABLE_ASSERT {
	// Takes ownership of `of`.
	@(private = "file")
	dependents_made :: proc(self: ^Dependents, dependent: Resource_Id, of: [dynamic]Resource_Id) {
		for resource in of {
			self.counts[resource] += 1
		}
		if dependent in self.made_of {
			_, previous := delete_key(&self.made_of, dependent)
			delete(previous)
		}
		self.made_of[dependent] = of
	}
}

// Inserts `pipeline` into `table`, records that it was made of `shader`,
// and returns its id. Takes ownership of `pipeline`.
dependents_insert_pipeline :: proc(
	self: ^Dependents,
	table: ^Slot_Map(Pipeline_Id, $P),
	shader: Shader_Id,
	pipeline: P,
) -> Pipeline_Id {
	id := slot_map_insert(table, pipeline)
	dependents_pipeline(self, id, shader)
	return id
}

// Inserts `bindings` into `table`, records what `desc` made them of, and
// returns their id. Takes ownership of `bindings`.
dependents_insert_bindings :: proc(
	self: ^Dependents,
	table: ^Slot_Map(Bindings_Id, $B),
	desc: ^Bindings_Desc,
	bindings: B,
) -> Bindings_Id {
	id := slot_map_insert(table, bindings)
	dependents_bindings(self, id, desc)
	return id
}

// Inserts `geometry` into `table`, records what `desc` made it of, and
// returns its id. Takes ownership of `geometry`.
dependents_insert_geometry :: proc(
	self: ^Dependents,
	table: ^Slot_Map(Geometry_Id, $G),
	desc: ^Geometry_Desc,
	geometry: G,
) -> Geometry_Id {
	id := slot_map_insert(table, geometry)
	dependents_geometry(self, id, desc)
	return id
}

// Checks that `resource` may be destroyed, and forgets it: fails with
// `Gpu_Error_In_Use` in debug builds for a buffer, texture, sampler
// or shader that live pipelines, bindings or geometry were made of.
// Destroying a pipeline, bindings or geometry lets go of what they
// were made of.
dependents_remove :: proc(self: ^Dependents, resource: Resource_Id) -> Gpu_Error {
	when !ODIN_DISABLE_ASSERT {
		switch _ in resource {
		case Buffer_Id, Texture_Id, Sampler_Id, Shader_Id:
			if resource in self.counts {
				return Gpu_Error_In_Use(resource_id_kind(resource))
			}
		case Pipeline_Id, Bindings_Id, Geometry_Id:
			if resource in self.made_of {
				_, made_of := delete_key(&self.made_of, resource)
				for of in made_of {
					if count, ok := &self.counts[of]; ok {
						count^ -= 1
						if count^ == 0 {
							delete_key(&self.counts, of)
						}
					}
				}
				delete(made_of)
			}
		case Readback_Id:
		}
	}
	return nil
}

// Frees what debug builds keep.
dependents_destroy :: proc(self: ^Dependents) {
	when !ODIN_DISABLE_ASSERT {
		delete(self.counts)
		for _, of in self.made_of {
			delete(of)
		}
		delete(self.made_of)
	}
	self^ = {}
}

// What a draw's checks read of its pipeline.
Pipeline_Tags :: struct {
	shader:  Shader_Id,
	// Its `Layout_Tags` tag.
	layout:  u32,
	targets: Target_Formats,
}

// What a draw's checks read of its bindings.
Bindings_Tags :: struct {
	shader:   Shader_Id,
	// What `check_bindings` returned.
	elements: u32,
}

// What a draw's checks read of its geometry.
Geometry_Tags :: struct {
	// Its `Layout_Tags` tag.
	layout: u32,
	ranges: Geometry_Ranges,
}

// Checks `draw`, into a pass over attachments of `targets` (nil where
// one has a format with no `Texture_Format`), of a pipeline, bindings and
// geometry of these tags: they were made for one shader and layout, the
// pipeline for the attachments, the draw's indices, instances and global
// index are inside them.
check_draw :: proc(
	draw: ^Draw,
	targets: Maybe(Target_Formats),
	pipeline: ^Pipeline_Tags,
	bindings: ^Bindings_Tags,
	geometry: ^Geometry_Tags,
) -> Gpu_Error {
	if formats, ok := targets.?; !ok || formats != pipeline.targets {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "a pipeline for ")
		target_formats_debug_format(&b, pipeline.targets)
		strings.write_string(&b, " in a pass over ")
		support.write_rust_debug_maybe(&b, targets, target_formats_debug_format)
		return Gpu_Error_Invalid(strings.to_string(b))
	}
	if bindings.shader != pipeline.shader {
		return Gpu_Error_Invalid("bindings of another shader than the pipeline's")
	}
	if geometry.layout != pipeline.layout {
		return Gpu_Error_Invalid("geometry of other vertex layouts than the pipeline's")
	}
	if draw.index_count > 0 && past(draw.first_index, draw.index_count, geometry.ranges.indices) {
		return Gpu_Error_Invalid(
			fmt.tprintf("%d indices from %d of %d", draw.index_count, draw.first_index, geometry.ranges.indices),
		)
	}
	if draw.instance_count > 0 && past(draw.first_instance, draw.instance_count, geometry.ranges.instances) {
		return Gpu_Error_Invalid(
			fmt.tprintf(
				"%d instances from %d of %d",
				draw.instance_count,
				draw.first_instance,
				geometry.ranges.instances,
			),
		)
	}
	if draw.global_index >= bindings.elements {
		return Gpu_Error_Invalid(
			fmt.tprintf("global index %d of %d bound elements", draw.global_index, bindings.elements),
		)
	}
	return nil
}

// What a pass draws into.
Pass_Target :: struct {
	size:    Size,
	// The formats of its attachments, nil where one has a format with
	// no `Texture_Format`, which no pipeline draws into.
	targets: Maybe(Target_Formats),
}

// Checks `desc`: its attachments are render targets of one size and sample
// count, a color texture and a depth one, and at least one is given. A
// transient one is neither loaded nor stored. The color's resolve target is a
// color render target of one sample, of the size and format of the color
// attachment, which has several.
check_pass :: proc(
	desc: ^Pass_Desc,
	texture: proc(id: Texture_Id, data: $D) -> (info: Texture_Info, ok: bool),
	data: D,
) -> (
	target: Pass_Target,
	err: Gpu_Error,
) {
	label := desc.label
	size: Maybe(Size)
	known := true
	targets := Target_Formats {
		sample_count = 1,
	}
	if attachment, ok := desc.color.?; ok {
		info, found := texture(attachment.texture, data)
		if !found {
			return {}, Gpu_Error_Unknown_Id("texture")
		}
		format, has_format := info.format.?
		color := !has_format || !texture_format_is_depth(format)
		if !info.usage.render_target || !color {
			return {}, Gpu_Error_Invalid(fmt.tprintf("%s: the color attachment isn't a color render target", label))
		}
		if info.usage.transient && (is_load(attachment.load) || attachment.store == .Store) {
			return {}, Gpu_Error_Invalid(fmt.tprintf("%s: transient color attachment cannot load or store", label))
		}
		size = info.size
		known = has_format
		targets.color = info.format
		targets.sample_count = info.sample_count
		if resolve_id, resolves := attachment.resolve_target.?; resolves {
			if info.sample_count <= 1 {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: resolve target requires a multisampled color attachment", label))
			}
			if resolve_id == attachment.texture {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: resolve target matches color attachment", label))
			}
			resolve, resolve_found := texture(resolve_id, data)
			if !resolve_found {
				return {}, Gpu_Error_Unknown_Id("texture")
			}
			resolve_format, resolve_has_format := resolve.format.?
			resolve_color := !resolve_has_format || !texture_format_is_depth(resolve_format)
			if !resolve.usage.render_target || !resolve_color {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: the resolve target isn't a color render target", label))
			}
			if resolve.sample_count != 1 {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: resolve target must be single-sampled", label))
			}
			if resolve.size != info.size {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: resolve target size differs from color attachment", label))
			}
			if has_format && resolve_has_format && resolve_format != format {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: resolve target format differs from color attachment", label))
			}
		}
	}
	if attachment, ok := desc.depth_stencil.?; ok {
		info, found := texture(attachment.texture, data)
		if !found {
			return {}, Gpu_Error_Unknown_Id("texture")
		}
		format, has_format := info.format.?
		if !has_format || !texture_format_is_depth(format) || !info.usage.render_target {
			return {}, Gpu_Error_Invalid(fmt.tprintf("%s: the depth attachment isn't a depth render target", label))
		}
		if info.usage.transient {
			loads_or_stores :=
				is_load(attachment.depth) ||
				attachment.depth_store == .Store ||
				(texture_format_has_stencil(format) &&
						(is_load(attachment.stencil) || attachment.stencil_store == .Store))
			if loads_or_stores {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: transient depth-stencil attachment cannot load or store", label))
			}
		}
		if color_size, has_color := size.?; has_color {
			if color_size != info.size {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: attachments of different sizes", label))
			}
			if targets.sample_count != info.sample_count {
				return {}, Gpu_Error_Invalid(fmt.tprintf("%s: attachments of different sample counts", label))
			}
		}
		size = info.size
		targets.depth_stencil = format
		targets.sample_count = info.sample_count
	}
	pass_size, ok := size.?
	if !ok {
		return {}, Gpu_Error_Invalid(fmt.tprintf("%s: a pass without attachments", label))
	}
	return Pass_Target{size = pass_size, targets = targets if known else nil}, nil
}

@(private = "file")
is_load :: proc(op: Load_Op($T)) -> bool {
	_, load := op.(Load_Op_Load)
	return load
}

// Checks the samples of `desc`: its `sample_count` is 1 or one of
// `supported`, and a multisampled or transient texture is a render target only:
// neither sampled, copied from nor with mips. Fails with
// `Gpu_Error_Unsupported` for a count that only this device lacks. Returns the
// count.
check_samples :: proc(desc: ^Texture_Desc, supported: Sample_Counts) -> (count: u8, err: Gpu_Error) {
	label := desc.label
	usage := desc.usage
	render_target_only := usage.render_target && !usage.sampled && !usage.copy_src && !desc.mipmapped
	if usage.transient && !render_target_only {
		return 0, Gpu_Error_Invalid(
			fmt.tprintf("%s: transient texture must be render-target-only without mipmaps", label),
		)
	}
	if desc.sample_count == 1 {
		return 1, nil
	}
	if !sample_counts_contains(~Sample_Counts{}, desc.sample_count) {
		return 0, Gpu_Error_Invalid(fmt.tprintf("%s: invalid sample count %d", label, desc.sample_count))
	}
	if !render_target_only {
		return 0, Gpu_Error_Invalid(
			fmt.tprintf("%s: multisampled texture must be render-target-only without mipmaps", label),
		)
	}
	if !sample_counts_contains(supported, desc.sample_count) {
		return 0, Gpu_Error_Unsupported(fmt.tprintf("%s: sample count %d not supported", label, desc.sample_count))
	}
	return desc.sample_count, nil
}

// Checks that `desc`, if `mipmapped`, is of a `sampled` texture of a
// `texture_format_mipmappable` format, as making its mips takes; fails
// with `Gpu_Error_Unsupported` for another format. Returns its number of
// mip levels.
check_mips :: proc(desc: ^Texture_Desc) -> (levels: u32, err: Gpu_Error) {
	if !desc.mipmapped {
		return 1, nil
	}
	label := desc.label
	if !desc.usage.sampled {
		return 0, Gpu_Error_Invalid(fmt.tprintf("%s: mips of a texture that isn't sampled", label))
	}
	if !texture_format_mipmappable(desc.format) {
		return 0, Gpu_Error_Unsupported(
			fmt.tprintf("%s: mips of a %s texture", label, texture_format_debug_names[desc.format]),
		)
	}
	return texture_desc_mip_level_count(desc), nil
}

// A texture that a readback copies out of, and the region it copies.
Readback :: struct {
	format:        Texture_Format,
	// The bytes in each row of the region.
	bytes_per_row: int,
	region:        Texture_Region,
}

// The bytes of the region's texels.
@(require_results)
readback_len :: proc(self: ^Readback) -> int {
	return self.bytes_per_row * int(self.region.size.height)
}

@(require_results)
readback_is_empty :: proc(self: ^Readback) -> bool {
	return readback_len(self) == 0
}

// Checks that `info`, the texture's, is of a live `copy_src` texture of a
// color format, and that `region` is inside it and not empty.
check_readback :: proc(info: Maybe(Texture_Info), region: Texture_Region) -> (readback: Readback, err: Gpu_Error) {
	texture, found := info.?
	if !found {
		return {}, Gpu_Error_Unknown_Id("texture")
	}
	format, has_format := texture.format.?
	if !has_format {
		return {}, Gpu_Error_Invalid("a readback of a texture of no known format")
	}
	if !texture.usage.copy_src {
		return {}, Gpu_Error_Invalid(fmt.tprintf("a readback of a %s texture that isn't copy_src", texture_format_debug_names[format]))
	}
	if size_is_empty(region.size) {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "a readback of an empty region, ")
		texture_region_debug_format(&b, region)
		return {}, Gpu_Error_Invalid(strings.to_string(b))
	}
	region := region
	bytes_per_row := texture_region_bytes_per_row(&region, texture.size, format) or_return
	return Readback{format = format, bytes_per_row = bytes_per_row, region = region}, nil
}

// The error "<label>: buffer id <id>: <problem>", in temp memory.
@(private = "file")
invalid_buffer_entry :: proc(label: string, id: Buffer_Binding, problem: string) -> Gpu_Error {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s: buffer id ", label)
	buffer_binding_format(&b, id)
	fmt.sbprintf(&b, ": %s", problem)
	return Gpu_Error_Invalid(strings.to_string(b))
}

// Whether `count` from `first` ends past `limit`.
@(private = "file")
past :: proc(first: u32, count: u32, limit: u32) -> bool {
	return u64(first) + u64(count) > u64(limit)
}

// Writes `Block(BlockBinding(2))` or `Vertices(VerticesBinding(5))`.
@(private = "file")
write_buffer_binding_debug :: proc(b: ^strings.Builder, id: Buffer_Binding) {
	switch x in id {
	case Block_Binding:
		strings.write_string(b, "Block(BlockBinding(")
		strings.write_uint(b, uint(x))
	case Vertices_Binding:
		strings.write_string(b, "Vertices(VerticesBinding(")
		strings.write_uint(b, uint(x))
	}
	strings.write_string(b, "))")
}

// Writes `TextureSlot(1)`.
@(private = "file")
write_texture_slot_debug :: proc(b: ^strings.Builder, slot: Texture_Slot) {
	strings.write_string(b, "TextureSlot(")
	strings.write_uint(b, uint(slot))
	strings.write_byte(b, ')')
}

// Writes the entry with its fields, for an error's text.
@(private = "file")
write_bind_group_entry_debug :: proc(b: ^strings.Builder, entry: Bind_Group_Entry) {
	switch e in entry {
	case Bind_Group_Entry_Buffer:
		strings.write_string(b, "Buffer { id: ")
		write_buffer_binding_debug(b, e.id)
		strings.write_string(b, ", buffer: ")
		id_debug_format(b, "BufferId", Id_Data(e.buffer))
		strings.write_string(b, ", offset: ")
		strings.write_u64(b, e.offset)
		strings.write_string(b, ", size: ")
		strings.write_u64(b, e.size)
		strings.write_string(b, " }")
	case Bind_Group_Entry_Texture:
		strings.write_string(b, "Texture { slot: ")
		write_texture_slot_debug(b, e.slot)
		strings.write_string(b, ", texture: ")
		id_debug_format(b, "TextureId", Id_Data(e.texture))
		strings.write_string(b, ", sampler: ")
		id_debug_format(b, "SamplerId", Id_Data(e.sampler))
		strings.write_string(b, " }")
	}
}

// Writes the binding with its fields, for an error's text.
@(private = "file")
write_shader_binding_debug :: proc(b: ^strings.Builder, binding: Shader_Binding) {
	switch x in binding {
	case Shader_Binding_Buffer:
		strings.write_string(b, "Buffer { id: ")
		write_buffer_binding_debug(b, x.id)
		strings.write_string(b, ", min_size: ")
		strings.write_u64(b, x.min_size)
		strings.write_string(b, " }")
	case Shader_Binding_Texture:
		strings.write_string(b, "Texture { slot: ")
		write_texture_slot_debug(b, x.slot)
		strings.write_string(b, ", depth_compare: ")
		strings.write_string(b, "true" if x.depth_compare else "false")
		strings.write_string(b, " }")
	}
}
