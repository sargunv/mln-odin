package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// A layer's draws of a frame, which the engine holds, writes, uploads and
// draws.
//
// Each frame, a layer pushes its draws into its `Draws`' main
// `Group`: each a `Draw` of one of its `Objects_Mesh`es, placed in the
// group's order, with how it tests depth and whether it clips to its tile,
// with the values of its program's blocks of each draw, and, for a draw of a
// tile, the tile's projection. The blocks the group's
// draws share go in once (`group_block`), and the group may composite
// onto the frame as one surface (`group_composite`). A layer can also
// push draws into textures of its own (`draws_target`), which its draws
// of the frame sample, and have the frame lend it the backend's commands
// at its time in the frame (`draws_lend`). The engine then
// sorts the draws, writes the buffers they read once for the group, with
// a drape's paint parameters where the frame is a drape's, uploads their
// meshes, places the group in the layers' order and depth, and draws it in
// the frame's passes, with the masks of the layer's tiles in the stencil
// where its draws clip. A layer sees its frame as a `Layer_Frame`: the
// map's, or a drape's.
//
// The procs that take a draw's values take the layouts of their blocks beside
// them, as the blocks are mostly other packages' structs: `&<name>_ubo_block`
// for a block that draws share, and a slice of these, in the order the program
// lists its blocks of each draw, for a draw's own. The values of a draw are a
// block's struct, or for a pair a struct of the two blocks, one after the
// other. A block's size is a multiple of its alignment, so the bytes of either
// are its blocks':
//	group_push(group, &mesh, DRAW_DEFAULT)
//	group_push_at(group, &mesh, tile, &projection, draw, {&fill_drawable_ubo_block}, drawable)

// What a layer's frame draws into.
@(private)
Draws_Into :: union #no_nil {
	Draws_Into_Map,
	Draws_Into_Drape,
	Draws_Into_Blended_Drape,
}

// The map.
@(private)
Draws_Into_Map :: struct {}

// A drape of a terrain tile, whose shading the terrain's surface adds
// where `lit` (`Surface_Shading`).
@(private)
Draws_Into_Drape :: struct {
	lit: bool,
}

// Layers with different mixes must be shaded before a non-normal blend.
@(private)
Draws_Into_Blended_Drape :: struct {}

// The frame a layer makes its draws for, as it reads it: the camera, the
// target's size and scale, the light and ground, and what it draws into.
// Stack-built; its borrowed pointers and slices are valid until the frame's
// encode ends.
//
// Free it with `layer_frame_destroy`.
Layer_Frame :: struct {
	view:                        ^View, // Borrowed: valid until the frame's encode ends.
	transform_params:            ^Transform_Parameters, // Borrowed: valid until the frame's encode ends.
	// Whether a gesture or an animation moves the camera: draws favor speed
	// over crispness then.
	camera_moving:               bool,
	light:                       ^Evaluated_Light, // Borrowed: valid until the frame's encode ends.
	pixel_ratio:                 f32,
	renderable_size:             mln_gfx.Size,
	pixels_to_gl_units:          [2]f32,
	// Whether the frame draws terrain, under which 2D layers draw without
	// depth.
	terrain:                     bool,
	// Whether a screen-space layer needs to supply depth for sky fog.
	fog:                         bool,
	// Whether a group drawn as a whole (`group_composite`) can draw
	// with the frame's depth and stencil: the frame has them, and a pass can
	// draw into them together with the layer composite's texture.
	composites_with_frame_depth: bool,
	// The ground that the layers that stand on terrain stand on, where the
	// frame has terrain and such layers; nil elsewhere.
	ground:                      ^Frame_Ground, // Strong.
	// The frame's directional shadow map and fitted light frustum, where
	// shadows are active (`light.shadow-intensity > 0`, at least one layer
	// casts shadows, and not in tile or drape mode); nil elsewhere.
	shadow:                      ^Frame_Shadow, // Strong.
	// The frame's time, from the host's clock; nil in still modes, which
	// have no clock and show transitions and animations as ended.
	time_point:                  Maybe(time.Tick),
	// Fade progress since the last placement commit (`[0.0, 1.0]`, `1.0` in
	// still modes and drapes).
	placement_fade:              f32,
	// The shapes the frame's placement tested, while a layer the frame
	// draws reads them (`Evaluation.reads_collision_shapes`); empty
	// otherwise.
	collision_shapes:            []Tested_Shape, // Borrowed: valid until the frame's encode ends.
	// The backend's clip-space depth convention (`.Zero_To_One` or
	// `.Negative_One_To_One`).
	clip_depth:                  mln_gfx.Clip_Depth_Range,
	into:                        Draws_Into,
}

// Gives up the ground and the shadow.
layer_frame_destroy :: proc(self: ^Layer_Frame) {
	support.arc_release(self.ground)
	support.arc_release(self.shadow)
	self^ = {}
}

// Whether the frame draws into an offscreen terrain drape rather than the
// map target itself.
@(require_results)
layer_frame_is_drape :: proc(self: ^Layer_Frame) -> bool {
	_, map_ := self.into.(Draws_Into_Map)
	return !map_
}

// Whether ground lighting is applied after this layer draws.
@(require_results)
layer_frame_defers_ground_lighting :: proc(self: ^Layer_Frame) -> bool {
	_, drape := self.into.(Draws_Into_Drape)
	return drape
}

// Whether the frame is a drape whose shading the terrain's surface
// adds: a hillshade draws its slopes there, unlit.
@(require_results)
layer_frame_drape_lit :: proc(self: ^Layer_Frame) -> bool {
	drape, ok := self.into.(Draws_Into_Drape)
	return ok && drape.lit
}

// One of the depth steps a 2D layer owns; a lower one draws beneath a higher
// one.
Sub_Layer :: enum u8 {
	L0,
	L1,
	L2,
}

// The number of depth steps a 2D layer owns.
@(private)
SUB_LAYER_COUNT :: u32(Sub_Layer.L2) + 1

// How a draw tests and writes depth.
Depth :: union #no_nil {
	Depth_Off,
	Depth_Layer,
	Depth_Volume,
}

// It draws without a depth test.
Depth_Off :: struct {}

// It tests the depth of a sub-layer of the layer's depth, and writes it
// as `mask` says.
Depth_Layer :: struct {
	sub_layer: Sub_Layer,
	mask:      mln_gfx.Depth_Mask_Type,
}

// It tests the depth range of 3D geometry, which the 3D draws of all
// layers share, and writes it as `mask` says.
Depth_Volume :: struct {
	mask: mln_gfx.Depth_Mask_Type,
}

@(private = "file")
is_volume :: proc(depth: Depth) -> bool {
	_, volume := depth.(Depth_Volume)
	return volume
}

// How a draw of a mesh draws: its place among its group's draws, its pass,
// its depth and whether it clips.
//
// Start from `DRAW_DEFAULT`, not from the zero value.
Draw :: struct {
	// Where the draw is among its group's draws: lower orders draw first,
	// and draws of one order in the order they were pushed. A layer that
	// draws its meshes in the order they were made gives each draw its
	// mesh's `objects_mesh_seq`.
	order:  i64,
	// Whether the draw may draw in the opaque pass, where its layer draws
	// there, rather than in the translucent pass. It draws in one of the
	// two.
	opaque: bool,
	depth:  Depth,
	// Whether the draw clips: a draw at the layer's depth to the mask of
	// its tile (`group_push_at`), a 3D one to where none of the group's
	// 3D draws of the pass drew before it, so no pixel blends twice. A
	// group with a draw that clips draws the masks of its layer's tiles.
	clip:   bool,
}

// A draw of order 0 in the translucent pass that tests, and doesn't
// write, the nearest depth of its layer, and doesn't clip.
DRAW_DEFAULT :: Draw {
	order = 0,
	depth = Depth_Layer{sub_layer = .L0, mask = .Read_Only},
	clip = false,
}

// The passes the draw draws in.
@(private = "file")
draw_passes :: proc(self: Draw) -> Passes {
	return PASSES_ALL if self.opaque else {.Translucent}
}

// Parameters for patching 2D layer draws' clip-space Z
// (`Projection_UBO.depth_offset`) during `group_upload`.
@(private)
Clip_Layer_Depth :: struct {
	depth_range_size: f32,
	current_layer:    u32,
}

// How `group_upload` patched a draw's `Projection_UBO.depth_offset` for
// non-globe 2D layer depth.
@(private)
Clip_Depth_Patch :: enum u8 {
	// `depth_offset` is untouched; the draw uses a per-layer viewport depth
	// range.
	None,
	// `depth_offset > 0.0` carries the sublayer depth in clip-space Z with a
	// fixed `(0.0, 1.0)` viewport depth range.
	Fixed_Viewport,
	// `depth_offset < 0.0` flattens clip-space Z to 0 while keeping the
	// per-layer viewport depth range `(d, d)`.
	Flat_Zero,
}

// One of a group's draws as the engine draws it. Its uniform values are
// the entries at its index in the storage buffers of its group. Free it with
// `group_draw_destroy`.
@(private)
Group_Draw :: struct {
	mesh:             Objects_Mesh, // Owned.
	// The mesh's ranges it draws, nil for all of them.
	ranges:           Maybe(support.Range(int)),
	// The tile whose mask it clips to.
	tile:             Maybe(Overscaled_Tile_ID),
	passes:           Passes,
	depth:            Depth,
	clip:             bool,
	// How `Projection_UBO.depth_offset` was patched by `group_upload`.
	clip_depth_patch: Clip_Depth_Patch,
}

@(private)
group_draw_destroy :: proc(self: ^Group_Draw) {
	objects_mesh_destroy(&self.mesh)
	self^ = {}
}

// The block of each draw that a buffer of `kind` holds, nil for a block that
// draws share and for vertices. Borrowed: static.
@(private = "file")
draw_block :: proc(kind: mln_gfx.Buffer_Kind) -> ^mln_gfx.Block {
	#partial switch v in kind {
	case mln_gfx.Buffer_Kind_Storage:
		return v.block
	case mln_gfx.Buffer_Kind_Draw_Uniform:
		return (^mln_gfx.Block)(v)
	case:
		return nil
	}
}

// The next block of each draw that `buffers`, what is left of a program's, list,
// past which it moves `buffers`; nil without one. Borrowed: static.
@(private = "file")
draw_blocks_next :: proc(buffers: ^[]mln_gfx.Program_Buffer) -> ^mln_gfx.Block {
	for len(buffers) != 0 {
		block := draw_block(buffers[0].kind)
		buffers^ = buffers[1:]
		if block != nil {
			return block
		}
	}
	return nil
}

// Whether `layouts` are, by name, `program`'s blocks of each draw, in order.
@(private = "file")
lists_draw_blocks :: proc(program: ^mln_gfx.Program, layouts: []^mln_gfx.Block) -> bool {
	expected := program.buffers
	for layout in layouts {
		if block := draw_blocks_next(&expected); block == nil || block.name != layout.name {
			return false
		}
	}
	return draw_blocks_next(&expected) == nil
}

// Where a program's blocks of each draw are in the bytes a draw was pushed
// with, by the ids of their buffers: each block with its offset. A plain value
// that owns nothing.
@(private = "file")
Program_Blocks :: struct {
	program: ^mln_gfx.Program, // Borrowed: static.
	at:      [mln_gfx.BUFFER_IDS]Maybe(Program_Blocks_At),
	// Whether one of the draws whose buffers a write writes draws with it.
	drawn:   bool,
}

// A block's offset and its layout.
@(private = "file")
Program_Blocks_At :: struct {
	offset: int,
	block:  ^mln_gfx.Block, // Borrowed: static.
}

@(private = "file", require_results)
program_blocks_of :: proc(program: ^mln_gfx.Program) -> Program_Blocks {
	blocks := Program_Blocks {
		program = program,
	}
	offset := 0
	for &buffer in program.buffers {
		id := buffer.id.(mln_gfx.Block_Binding) or_continue
		if block := draw_block(buffer.kind); block != nil {
			blocks.at[id] = Program_Blocks_At{offset, block}
			offset += block.size
		}
	}
	return blocks
}

// A draw as it was pushed: the index of its program's blocks, its
// projection, where its blocks start in the pushes' bytes, and the parts of the
// shadow map that it draws into, which only a group of shadow casters reads.
@(private = "file")
Pushed :: struct {
	program:    int,
	projection: mln_gfx.Projection_UBO,
	blocks:     int,
	cascades:   Shadow_Cascades,
}

// A frame's draws as a layer pushed them, by the index it pushed them at,
// with the bytes of their blocks and of the blocks they share, which the
// engine writes to the buffers of the group's draws. Make it with
// `pushes_default`; free it with `pushes_destroy`.
@(private = "file")
Pushes :: struct {
	pushed:       [dynamic]Pushed, // Owned.
	// The bytes of the pushed draws' blocks.
	bytes:        [dynamic]u8, // Owned.
	// The blocks of each draw of the pushed draws' programs.
	programs:     [dynamic]Program_Blocks, // Owned.
	// The blocks the draws share, each its layout and where its bytes are
	// in `shared_bytes`.
	shared:       [dynamic]Pushes_Shared, // Owned.
	shared_bytes: [dynamic]u8, // Owned.
	// Where a write of one of the draws' buffers gathers its bytes.
	scratch:      [dynamic]u8, // Owned.
}

// A shared block's layout, and where its bytes are.
@(private = "file")
Pushes_Shared :: struct {
	block: ^mln_gfx.Block, // Borrowed: static.
	range: support.Range(int),
}

// Whether `a` and `b` are the layout of one block.
@(private = "file", require_results)
same_block :: proc(a, b: ^mln_gfx.Block) -> bool {
	return a == b || a.name == b.name
}

// No draws. The lists grow in memory from `allocator`; free them with
// `pushes_destroy`.
@(private = "file", require_results)
pushes_default :: proc(allocator := context.allocator) -> Pushes {
	return {
		pushed = make([dynamic]Pushed, allocator),
		bytes = make([dynamic]u8, allocator),
		programs = make([dynamic]Program_Blocks, allocator),
		shared = make([dynamic]Pushes_Shared, allocator),
		shared_bytes = make([dynamic]u8, allocator),
		scratch = make([dynamic]u8, allocator),
	}
}

@(private = "file")
pushes_destroy :: proc(self: ^Pushes) {
	delete(self.pushed)
	delete(self.bytes)
	delete(self.programs)
	delete(self.shared)
	delete(self.shared_bytes)
	delete(self.scratch)
	self^ = {}
}

@(private = "file")
pushes_clear :: proc(self: ^Pushes) {
	clear(&self.pushed)
	clear(&self.bytes)
	clear(&self.shared)
	clear(&self.shared_bytes)
}

// Adds a draw of `program` with `projection` (nil: zeros), whose blocks, of
// the layouts `layouts`, are the pushes' bytes from `start`.
@(private = "file")
pushes_push :: proc(
	self: ^Pushes,
	program: ^mln_gfx.Program,
	projection: ^mln_gfx.Projection_UBO,
	start: int,
	layouts: []^mln_gfx.Block,
) {
	fmt.assertf(
		lists_draw_blocks(program, layouts),
		"a draw of %s pushed with blocks other than its program's of each draw",
		program.name,
	)
	fmt.assertf(program.projection != .Own, "a draw of %s with a projection of its own", program.name)
	pushes_push_unchecked(self, program, projection, start)
}

// Adds a draw of `program` with `projection` (nil: zeros), whose
// already-validated per-draw blocks are the pushes' bytes from `start`.
@(private = "file")
pushes_push_unchecked :: proc(
	self: ^Pushes,
	program: ^mln_gfx.Program,
	projection: ^mln_gfx.Projection_UBO,
	start: int,
) {
	index, found := pushes_find_program(self, program)
	if !found {
		append(&self.programs, program_blocks_of(program))
	}
	append(
		&self.pushed,
		Pushed {
			program = index,
			projection = projection^ if projection != nil else {},
			blocks = start,
			cascades = SHADOW_CASCADES_ALL,
		},
	)
}

// The index in `self.programs` of `program`, or their count.
@(private = "file", require_results)
pushes_find_program :: proc(self: ^Pushes, program: ^mln_gfx.Program) -> (index: int, found: bool) {
	for &of, i in self.programs {
		if of.program == program {
			return i, true
		}
	}
	return len(self.programs), false
}

// The shared block given of the layout `layout`, or nil. Borrowed: valid until
// another is given.
@(private = "file")
pushes_find_shared :: proc(self: ^Pushes, layout: ^mln_gfx.Block) -> ^Pushes_Shared {
	for &given in self.shared {
		if same_block(given.block, layout) {
			return &given
		}
	}
	return nil
}

// Makes `bytes_` the value of the shared block of the layout `layout`.
@(private = "file")
pushes_block :: proc(self: ^Pushes, layout: ^mln_gfx.Block, bytes_: []u8) {
	if shared := pushes_find_shared(self, layout); shared != nil {
		range := shared.range
		assert(range.end - range.start == len(bytes_), "two blocks of one name and of different sizes")
		copy(self.shared_bytes[range.start:range.end], bytes_)
	} else {
		start := len(self.shared_bytes)
		append(&self.shared_bytes, ..bytes_)
		append(&self.shared, Pushes_Shared{layout, {start, len(self.shared_bytes)}})
	}
}

// Validated version of `pushes_block` for raw plugin bytes:
// checks `len(bytes_) == layout.size` and guards against same-name
// different-size collisions before copying. The error lives in temp memory.
@(private = "file")
pushes_try_block :: proc(self: ^Pushes, layout: ^mln_gfx.Block, bytes_: []u8) -> (err: mln_style.Error) {
	if len(bytes_) != layout.size {
		return mln_style.error_invalid_argumentf(
			"uniform block '%s' expects %d bytes, got %d",
			layout.name,
			layout.size,
			len(bytes_),
		)
	}
	if given := pushes_find_shared(self, layout); given != nil {
		range := given.range
		if range.end - range.start != len(bytes_) {
			return mln_style.error_invalid_argumentf(
				"uniform block '%s' size %d conflicts with existing block '%s' of size %d",
				layout.name,
				len(bytes_),
				given.block.name,
				range.end - range.start,
			)
		}
		copy(self.shared_bytes[range.start:range.end], bytes_)
	} else {
		start := len(self.shared_bytes)
		append(&self.shared_bytes, ..bytes_)
		append(&self.shared, Pushes_Shared{layout, {start, len(self.shared_bytes)}})
	}
	return nil
}

// Writes to `buffers` the buffers that the pushed draws at `order`'s
// indexes, in drawing order, read: at the id of each of their
// programs' uniform blocks, the block of its layout that they share; at
// the id of each storage buffer of an element per draw, each draw's
// block, or zeros for a draw whose program reads none there; at the id
// of a uniform block of a draw's own, which one draw reads, its block;
// the draws' projections, where a draw reads one; and the frame's paint
// parameters, `paint_params`, where it has its own (nil elsewhere).
@(private = "file")
pushes_write :: proc(
	self: ^Pushes,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	order: []Group_Order,
	paint_params: ^mln_gfx.Global_Paint_Params_UBO,
	buffers: ^Draw_Buffers,
	projections: ^[dynamic]mln_gfx.Projection_UBO,
) {
	for &of in self.programs {
		of.drawn = false
	}
	for pushed in order {
		self.programs[self.pushed[pushed.pending_index].program].drawn = true
	}
	written: [mln_gfx.BUFFER_IDS]bool
	per_draw_projection, reads_paint_params := false, false
	for &of in self.programs {
		if of.drawn {
			per_draw_projection |= of.program.projection == .Per_Draw
			reads_paint_params |= of.program.paint_params != nil
		}
	}
	// The shared blocks first, then the draws': a backend joins writes
	// to buffers next to each other into one copy, and the shared
	// blocks' buffers, whose size doesn't change, stay where the first
	// frame made them, before the draws' buffers.
	for shared in ([2]bool{true, false}) {
		for &of in self.programs {
			if !of.drawn {
				continue
			}
			for &buffer in of.program.buffers {
				if _, uniform := buffer.kind.(mln_gfx.Buffer_Kind_Uniform); uniform != shared {
					continue
				}
				// A mesh binds its vertices read as storage buffers.
				id := buffer.id.(mln_gfx.Block_Binding) or_continue
				if written[id] {
					continue
				}
				written[id] = true
				pushes_write_buffer(self, gpu, context_, order, id, buffer.kind, buffers)
			}
		}
	}
	clear(projections)
	if per_draw_projection {
		reserve(projections, len(order))
		for pushed in order {
			append(projections, self.pushed[pushed.pending_index].projection)
		}
	}
	if paint_params != nil && reads_paint_params {
		draw_buffers_write_pod(buffers, gpu, mln_gfx.PAINT_PARAMS_ID, paint_params, &context_.device)
	}
}

// What `pushes_write` writes to the buffer at `id`, of `kind`, of a program
// that one of the draws draws with.
@(private = "file")
pushes_write_buffer :: proc(
	self: ^Pushes,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	order: []Group_Order,
	id: mln_gfx.Block_Binding,
	kind: mln_gfx.Buffer_Kind,
	buffers: ^Draw_Buffers,
) {
	device := &context_.device
	switch v in kind {
	case mln_gfx.Buffer_Kind_Uniform:
		shared := pushes_find_shared(self, (^mln_gfx.Block)(v))
		if shared == nil {
			// A plugin can push draws without the block they share.
			return
		}
		draw_buffers_write_uniform(buffers, gpu, id, self.shared_bytes[shared.range.start:shared.range.end], device)
	case mln_gfx.Buffer_Kind_Storage:
		clear(&self.scratch)
		reserve(&self.scratch, len(order) * v.stride)
		for draw in order {
			pushed := &self.pushed[draw.pending_index]
			end := len(self.scratch) + v.stride
			if own, ok := self.programs[pushed.program].at[id].?; ok {
				at := pushed.blocks + own.offset
				append(&self.scratch, ..self.bytes[at:at + own.block.size])
			}
			resize(&self.scratch, end)
		}
		draw_buffers_write_storage(buffers, gpu, id, self.scratch[:], device)
	case mln_gfx.Buffer_Kind_Draw_Uniform:
		block := (^mln_gfx.Block)(v)
		for draw in order {
			pushed := &self.pushed[draw.pending_index]
			own := self.programs[pushed.program].at[id].? or_continue
			if !same_block(own.block, block) {
				continue
			}
			// The first draw's, though a plugin can push two that have one. It
			// can also push draws of two programs whose blocks share a name and
			// not their size, hence the `min`.
			at := pushed.blocks + own.offset
			draw_buffers_write_uniform(buffers, gpu, id, self.bytes[at:at + min(block.size, own.block.size)], device)
			return
		}
	case mln_gfx.Vertex_Word:
	}
}

// A layer's draws of a frame in one place in the layers' order and depth,
// which the engine writes, uploads and draws in each of the frame's
// passes, and what they share. Make it with `group_default`, as each has an id
// of its own; free it with `group_destroy`.
Group :: struct {
	// Tells the group apart in the layer composite.
	id:                  Simple_Identity,
	// The draws, in their order. A draw's index is the index of its
	// entries in the storage buffers, which shaders read as `globalIndex`.
	draws:               [dynamic]Group_Draw, // Owned.
	// The buffers the draws bind, by id, and the bindings of the meshes
	// they draw.
	buffers:             Draw_Buffers, // Owned.
	// The per-draw projections in drawing order, written to `PROJECTION_ID`
	// during `group_upload` once the pass's layer depth is known.
	projections:         [dynamic]mln_gfx.Projection_UBO, // Owned.
	// Whether `projections` changed since the last `group_upload`.
	projections_dirty:   bool,
	// The `clip_depth` that `PROJECTION_ID` was last uploaded with.
	uploaded_clip_depth: Maybe(Clip_Layer_Depth),
	// Whether `draws` changed since the last `group_upload` and
	// needs its meshes uploaded.
	meshes_dirty:        bool,
	// Whether any of `draws` can draw in either pass, any draws in the
	// translucent one alone, and any is a volume, so that `group_render` skips a
	// pass without draws.
	has_opaque:          bool,
	has_translucent:     bool,
	has_volume:          bool,
	// How the draws composite onto the frame in the translucent pass, as one
	// surface, after they draw into a texture of their own; nil where
	// they draw straight onto the frame.
	composite:           Maybe(Composite),
	// Applied to the layer's own color before blending when the ground
	// below it needs a different shadow multiplier; nil where it doesn't.
	ground_shadow:       ^Group, // Owned.
	// Writes depth after the raised layers have drawn their colors; nil for
	// a layer that writes none.
	late_depth:          ^Group, // Owned.
	// The tiles whose masks the stencil buffer holds when the draws draw:
	// none where no draw clips.
	stencil_tiles:       [dynamic]Unwrapped_Tile_ID, // Owned.
	// Where `stencil_tiles` are more than the stencil has values, the runs
	// of draws whose tiles the stencil masks at once, in the draws' order;
	// empty otherwise.
	stencil_runs:        [dynamic]Stencil_Run, // Owned.
	// The draws pushed for the next frame, by the index they were pushed
	// at, until `group_finish` makes them the frame's.
	pending:             [dynamic]Maybe(Group_Draw), // Owned.
	// The pushed draws' orders, each with the draw's index in `pending`.
	order:               [dynamic]Group_Order, // Owned.
	pushes:              Pushes, // Owned.
	// For shadow casters drawn into a shadow map of two cascades, the index of
	// the first draw into the far one (`group_project_cascades`).
	cascade_split:       Maybe(int),
	allocator:           runtime.Allocator, // the lists'
}

// A pushed draw's order, and its index in `Group.pending`. The engine sorts
// them by both.
@(private)
Group_Order :: struct {
	order:         i64,
	pending_index: int,
}

// No draws, with an id of their own. What the group keeps comes from
// `allocator`; free it with `group_destroy`.
@(require_results)
group_default :: proc(allocator := context.allocator) -> Group {
	return {
		id = simple_identity_make(),
		draws = make([dynamic]Group_Draw, allocator),
		buffers = draw_buffers_default(allocator),
		projections = make([dynamic]mln_gfx.Projection_UBO, allocator),
		stencil_tiles = make([dynamic]Unwrapped_Tile_ID, allocator),
		stencil_runs = make([dynamic]Stencil_Run, allocator),
		pending = make([dynamic]Maybe(Group_Draw), allocator),
		order = make([dynamic]Group_Order, allocator),
		pushes = pushes_default(allocator),
		allocator = allocator,
	}
}

group_destroy :: proc(self: ^Group) {
	group_clear_draws(self)
	group_drop_ground_shadow(self)
	group_drop_late_depth(self)
	delete(self.draws)
	draw_buffers_destroy(&self.buffers)
	delete(self.projections)
	delete(self.stencil_tiles)
	group_clear_stencil_runs(self)
	delete(self.stencil_runs)
	group_clear_pending(self)
	delete(self.pending)
	delete(self.order)
	pushes_destroy(&self.pushes)
	self^ = {}
}

// The group's ground shadow, made without draws where it has none. Borrowed:
// valid until the group drops it.
@(private, require_results)
group_with_ground_shadow :: proc(self: ^Group) -> ^Group {
	if self.ground_shadow == nil {
		self.ground_shadow = new_clone(group_default(self.allocator), self.allocator)
	}
	return self.ground_shadow
}

// Drops the group's ground shadow, if any.
@(private)
group_drop_ground_shadow :: proc(self: ^Group) {
	if self.ground_shadow != nil {
		group_destroy(self.ground_shadow)
		free(self.ground_shadow, self.allocator)
		self.ground_shadow = nil
	}
}

// Drops the group's draws into depth, if any.
@(private)
group_drop_late_depth :: proc(self: ^Group) {
	if self.late_depth != nil {
		group_destroy(self.late_depth)
		free(self.late_depth, self.allocator)
		self.late_depth = nil
	}
}

// Adds a draw of `mesh`, not of a tile, to the next frame's, with
// `blocks`, the values of the draw's own of the blocks of each draw
// that the mesh's program reads, in its order, whose layouts are `layouts`
// (see the file's doc); neither where it reads none. The draw's projection,
// where its program reads one, is zeros. The group takes a handle of its own
// to `mesh`.
group_push :: proc {
	group_push_plain,
	group_push_blocks,
}

group_push_plain :: proc(self: ^Group, mesh: ^Objects_Mesh, draw: Draw) {
	group_add_bytes(self, mesh, nil, nil, nil, draw, nil, nil)
}

group_push_blocks :: proc(self: ^Group, mesh: ^Objects_Mesh, draw: Draw, layouts: []^mln_gfx.Block, blocks: $B) {
	group_add(self, mesh, nil, nil, nil, draw, layouts, blocks)
}

// Adds a draw of `mesh` of the tile `tile` with `projection`, as
// `group_push` does: the draw reads `projection` where its
// program reads a projection of each draw, and clips to `tile` where it
// clips.
group_push_at :: proc {
	group_push_at_plain,
	group_push_at_blocks,
}

group_push_at_plain :: proc(
	self: ^Group,
	mesh: ^Objects_Mesh,
	tile: Overscaled_Tile_ID,
	projection: ^mln_gfx.Projection_UBO,
	draw: Draw,
) {
	group_add_bytes(self, mesh, nil, tile, projection, draw, nil, nil)
}

group_push_at_blocks :: proc(
	self: ^Group,
	mesh: ^Objects_Mesh,
	tile: Overscaled_Tile_ID,
	projection: ^mln_gfx.Projection_UBO,
	draw: Draw,
	layouts: []^mln_gfx.Block,
	blocks: $B,
) {
	group_add(self, mesh, nil, tile, projection, draw, layouts, blocks)
}

// Adds a draw of the ranges `ranges` of `mesh`, by their index among
// its ranges, as `group_push_at` does. Several draws of one
// mesh can draw its ranges apart, with draws of other meshes between
// them. A selection past the mesh's ranges draws none.
group_push_ranges_at :: proc {
	group_push_ranges_at_plain,
	group_push_ranges_at_blocks,
}

group_push_ranges_at_plain :: proc(
	self: ^Group,
	mesh: ^Objects_Mesh,
	ranges: support.Range(int),
	tile: Overscaled_Tile_ID,
	projection: ^mln_gfx.Projection_UBO,
	draw: Draw,
) {
	group_add_bytes(self, mesh, ranges, tile, projection, draw, nil, nil)
}

group_push_ranges_at_blocks :: proc(
	self: ^Group,
	mesh: ^Objects_Mesh,
	ranges: support.Range(int),
	tile: Overscaled_Tile_ID,
	projection: ^mln_gfx.Projection_UBO,
	draw: Draw,
	layouts: []^mln_gfx.Block,
	blocks: $B,
) {
	group_add(self, mesh, ranges, tile, projection, draw, layouts, blocks)
}

// What `group_push`, `group_push_at` and `group_push_ranges_at` do; `ranges`,
// `tile` and `projection` are nil where they have none.
@(private = "file")
group_add :: proc(
	self: ^Group,
	mesh: ^Objects_Mesh,
	ranges: Maybe(support.Range(int)),
	tile: Maybe(Overscaled_Tile_ID),
	projection: ^mln_gfx.Projection_UBO,
	draw: Draw,
	layouts: []^mln_gfx.Block,
	blocks: $B,
) {
	values := blocks
	group_add_bytes(self, mesh, ranges, tile, projection, draw, layouts, mem.ptr_to_bytes(&values))
}

// The part of `group_add` that doesn't depend on the type of the blocks, whose
// bytes are `bytes_`.
@(private = "file")
group_add_bytes :: proc(
	self: ^Group,
	mesh: ^Objects_Mesh,
	ranges: Maybe(support.Range(int)),
	tile: Maybe(Overscaled_Tile_ID),
	projection: ^mln_gfx.Projection_UBO,
	draw: Draw,
	layouts: []^mln_gfx.Block,
	bytes_: []u8,
) {
	assert(!draw.clip || tile != nil || is_volume(draw.depth), "a draw that clips without a tile")
	size := 0
	for layout in layouts {
		size += layout.size
	}
	assert(size == len(bytes_), "blocks that their layouts don't describe")
	start := len(self.pushes.bytes)
	append(&self.pushes.bytes, ..bytes_)
	pushes_push(&self.pushes, mesh.program, projection, start, layouts)
	append(&self.order, Group_Order{draw.order, len(self.pending)})
	append(
		&self.pending,
		Group_Draw {
			mesh = objects_mesh_clone(mesh),
			ranges = ranges,
			tile = tile,
			passes = draw_passes(draw),
			depth = draw.depth,
			clip = draw.clip,
		},
	)
}

// Has the draw that was pushed last, a shadow caster's, draw into `cascades` of
// the shadow map alone (`frame_shadow_bounded_caster`).
group_cast_into :: proc(self: ^Group, cascades: Shadow_Cascades) {
	self.pushes.pushed[len(self.pushes.pushed) - 1].cascades = cascades
}

// Makes `block` the value that the next frame's draws read of their programs'
// uniform block of its layout `layout`, the last given. A draw whose program
// has none ignores it. Copies `block`.
group_block :: proc(self: ^Group, layout: ^mln_gfx.Block, block: ^$T) {
	assert(layout.size == size_of(T), "a block that its layout doesn't describe")
	pushes_block(&self.pushes, layout, mem.ptr_to_bytes(block))
}

// Adds a draw of `mesh`, not of a tile, with raw per-draw block byte
// slices matching `mesh.program`'s per-draw
// `Buffer_Kind_Storage`/`Buffer_Kind_Draw_Uniform` blocks in order. Adds none
// where it returns an error, which lives in temp memory.
group_push_raw :: proc(self: ^Group, mesh: ^Objects_Mesh, draw: Draw, blocks: [][]u8) -> (err: mln_style.Error) {
	return group_add_raw(self, mesh, nil, nil, draw, blocks)
}

// Adds a draw of `mesh` of the tile `tile` with `projection` and raw
// per-draw block byte slices, as `group_push_raw` does.
group_push_at_raw :: proc(
	self: ^Group,
	mesh: ^Objects_Mesh,
	tile: Overscaled_Tile_ID,
	projection: ^mln_gfx.Projection_UBO,
	draw: Draw,
	blocks: [][]u8,
) -> (
	err: mln_style.Error,
) {
	return group_add_raw(self, mesh, tile, projection, draw, blocks)
}

@(private = "file")
group_add_raw :: proc(
	self: ^Group,
	mesh: ^Objects_Mesh,
	tile: Maybe(Overscaled_Tile_ID),
	projection: ^mln_gfx.Projection_UBO,
	draw: Draw,
	blocks: [][]u8,
) -> (
	err: mln_style.Error,
) {
	if draw.clip && tile == nil && !is_volume(draw.depth) {
		return mln_style.error_invalid_argument("a non-volume draw that clips requires a tile")
	}
	program := mesh.program
	if program.projection == .Own {
		return mln_style.error_invalid_argumentf(
			"program '%s' uses Projection::Own and cannot be pushed through Group",
			program.name,
		)
	}
	expected := program.buffers
	for bytes_, i in blocks {
		block := draw_blocks_next(&expected)
		if block == nil {
			return mln_style.error_invalid_argumentf(
				"program '%s' received too many per-draw blocks (unexpected block at index %d)",
				program.name,
				i,
			)
		}
		if len(bytes_) != block.size {
			return mln_style.error_invalid_argumentf(
				"program '%s' per-draw block '%s' expects %d bytes, got %d",
				program.name,
				block.name,
				block.size,
				len(bytes_),
			)
		}
	}
	if missing := draw_blocks_next(&expected); missing != nil {
		return mln_style.error_invalid_argumentf(
			"program '%s' missing per-draw block '%s' (got %d blocks)",
			program.name,
			missing.name,
			len(blocks),
		)
	}
	start := len(self.pushes.bytes)
	for bytes_ in blocks {
		append(&self.pushes.bytes, ..bytes_)
	}
	pushes_push_unchecked(&self.pushes, program, projection, start)
	append(&self.order, Group_Order{draw.order, len(self.pending)})
	append(
		&self.pending,
		Group_Draw {
			mesh = objects_mesh_clone(mesh),
			tile = tile,
			passes = draw_passes(draw),
			depth = draw.depth,
			clip = draw.clip,
		},
	)
	return nil
}

// Validated raw-bytes counterpart to `group_block`. The error lives in temp
// memory.
group_block_raw :: proc(self: ^Group, layout: ^mln_gfx.Block, bytes_: []u8) -> (err: mln_style.Error) {
	return pushes_try_block(&self.pushes, layout, bytes_)
}

// Makes the frame's draws composite onto the frame as `composite` says,
// or draw straight onto it for nil, which each frame starts with.
group_composite :: proc(self: ^Group, composite: Maybe(Composite)) {
	self.composite = composite
}

// Drops the draws, those pushed too, their composite, and the bindings
// of the meshes that dropped.
@(private)
group_clear :: proc(self: ^Group) {
	self.composite = nil
	group_drop_ground_shadow(self)
	if self.late_depth != nil {
		group_clear(self.late_depth)
	}
	group_clear_draws(self)
	self.cascade_split = nil
	clear(&self.projections)
	self.projections_dirty = false
	self.uploaded_clip_depth = nil
	self.meshes_dirty = false
	group_clear_pushed(self)
	draw_buffers_sweep(&self.buffers)
}

// Drops the bindings of the meshes that dropped, and leaves the draws.
@(private)
group_sweep_bindings :: proc(self: ^Group) {
	draw_buffers_sweep(&self.buffers)
	if self.late_depth != nil {
		group_sweep_bindings(self.late_depth)
	}
}

@(private = "file")
group_clear_pushed :: proc(self: ^Group) {
	group_clear_pending(self)
	clear(&self.order)
	pushes_clear(&self.pushes)
}

// Drops the draws, and keeps their list's memory.
@(private = "file")
group_clear_draws :: proc(self: ^Group) {
	support.destroy_all(self.draws[:], group_draw_destroy)
	clear(&self.draws)
	self.has_opaque, self.has_translucent, self.has_volume = false, false, false
}

// Drops the runs, and keeps their list's memory.
@(private = "file")
group_clear_stencil_runs :: proc(self: ^Group) {
	support.destroy_all(self.stencil_runs[:], stencil_run_destroy)
	clear(&self.stencil_runs)
}

// Drops the draws pushed, but those `group_finish` took, and keeps their list's
// memory.
@(private = "file")
group_clear_pending :: proc(self: ^Group) {
	for &pending in self.pending {
		if draw, ok := &pending.?; ok {
			group_draw_destroy(draw)
		}
	}
	clear(&self.pending)
}

@(private = "file")
group_order_less :: proc(a, b: Group_Order) -> bool {
	return a.order < b.order || a.order == b.order && a.pending_index < b.pending_index
}

@(private = "file")
group_sort_pushed :: proc(self: ^Group) {
	if !slice.is_sorted_by(self.order[:], group_order_less) {
		support.sort_unstable_by(self.order[:], group_order_less)
	}
}

// Has each pushed draw draw into the cascades of the shadow map that it casts
// into: first every draw into the near one, in their order, then those into the
// far one. Without `two_cascades`, all draw into the near one, which is the map.
@(private)
group_project_cascades :: proc(self: ^Group, two_cascades: bool) {
	if !two_cascades {
		self.cascade_split = nil
		return
	}
	group_sort_pushed(self)
	count, near := len(self.order), 0
	for i in 0 ..< count {
		pushed := self.order[i]
		draw := (&self.pending[pushed.pending_index].?) or_continue
		cascades := self.pushes.pushed[pushed.pending_index].cascades
		if .Far in cascades {
			far := self.pushes.pushed[pushed.pending_index]
			frame_shadow_atlas_projection(&far.projection, .Far)
			again := draw^
			again.mesh = objects_mesh_clone(&draw.mesh)
			append(&self.order, Group_Order{pushed.order, len(self.pending)})
			append(&self.pushes.pushed, far)
			append(&self.pending, again)
		}
		if .Near in cascades {
			frame_shadow_atlas_projection(&self.pushes.pushed[pushed.pending_index].projection, .Near)
			self.order[near] = pushed
			near += 1
		}
	}
	remove_range(&self.order, near, count)
	self.cascade_split = near
}

// Draws the draws into `cascade` of the shadow map, as `group_render` does. The
// pass's scissor is the cascade's.
@(private)
group_render_cascade :: proc(
	self: ^Group,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	cascade: Shadow_Cascade,
) -> bool {
	split := self.cascade_split.? or_else len(self.draws)
	switch cascade {
	case .Near:
		return group_render_range(self, gpu, parameters, {0, split})
	case .Far:
		return group_render_range(self, gpu, parameters, {split, len(self.draws)})
	}
	return true
}

// Makes the pushed draws the frame's, in their order and in the order
// they were pushed among draws of the same order. Where there are any,
// it first writes the buffers they read, with `paint_params` where the
// frame has paint parameters of its own (a drape's; nil elsewhere). Where a
// draw clips, the group clips to the masks of `tiles`.
@(private)
group_finish :: proc(
	self: ^Group,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	paint_params: ^mln_gfx.Global_Paint_Params_UBO,
	tiles: []Unwrapped_Tile_ID,
) {
	if self.late_depth != nil {
		group_finish(self.late_depth, gpu, context_, paint_params, nil)
		if !group_draws(self.late_depth) {
			group_drop_late_depth(self)
		}
	}
	if self.cascade_split == nil {
		group_sort_pushed(self)
	}
	if len(self.order) == 0 {
		clear(&self.projections)
	} else {
		pushes_write(&self.pushes, gpu, context_, self.order[:], paint_params, &self.buffers, &self.projections)
	}
	group_clear_draws(self)
	reserve(&self.draws, len(self.order))
	clips := false
	for pushed in self.order {
		if draw, ok := self.pending[pushed.pending_index].?; ok {
			self.pending[pushed.pending_index] = nil // The draw moved out.
			append(&self.draws, draw)
			clips ||= draw.clip
			if draw.passes == PASSES_ALL {
				self.has_opaque = true
			} else {
				self.has_translucent = true
			}
			self.has_volume ||= is_volume(draw.depth)
		}
	}
	clear(&self.stencil_tiles)
	group_clear_stencil_runs(self)
	if clips {
		append(&self.stencil_tiles, ..tiles)
		if len(self.stencil_tiles) > PAINT_PARAMETERS_MAX_STENCIL_VALUE {
			delete(self.stencil_runs)
			self.stencil_runs = stencil_run_of(self.draws[:], self.allocator)
		}
	}
	self.projections_dirty = len(self.projections) != 0
	self.uploaded_clip_depth = nil
	self.meshes_dirty = len(self.draws) != 0
	draw_buffers_sweep(&self.buffers)
	group_clear_pushed(self)
}

// The tiles whose masks the stencil buffer holds when the group draws;
// nil for a group that needs no masks. Borrowed: valid until the group
// changes.
@(private, require_results)
group_stencil_tiles :: proc(self: ^Group) -> []Unwrapped_Tile_ID {
	return self.stencil_tiles[:] if len(self.stencil_tiles) != 0 else nil
}

// Whether the group draws anything.
@(private, require_results)
group_draws :: proc(self: ^Group) -> bool {
	return len(self.draws) != 0
}

// Whether any draw in the group skips the depth test, so layers above it
// must not draw ahead of it in the opaque pass.
@(private, require_results)
group_bypasses_depth :: proc(self: ^Group) -> bool {
	for &draw in self.draws {
		if _, off := draw.depth.(Depth_Off); off {
			return true
		}
	}
	return false
}

// How the draws composite onto the frame, with the id that tells them
// apart in the layer composite, if there are any and they composite.
@(private, require_results)
group_composited :: proc(self: ^Group) -> (id: Simple_Identity, composite: Composite, ok: bool) {
	if len(self.draws) == 0 {
		return {}, {}, false
	}
	composite, ok = self.composite.?
	if !ok {
		if self.ground_shadow == nil {
			return {}, {}, false
		}
		composite = COMPOSITE_NORMAL
	}
	return self.id, composite, true
}

// Composited groups already draw into an RGBA texture.
@(private)
group_needs_frame_alpha :: proc(self: ^Group, context_: ^Draw_Context) -> bool {
	if _, _, composites := group_composited(self); composites {
		return false
	}
	for &draw in self.draws {
		if objects := draw_context_mesh(context_, &draw.mesh);
		   objects != nil && draw_objects_reads_destination_alpha(objects) {
			return true
		}
	}
	return false
}

// Writes the per-draw projections (patching `depth_offset` for draws
// eligible for clip-space 2D layer depth) and uploads the meshes of the
// draws, in drawing order. Skips work when the group's draws and
// `clip_depth` haven't changed since the previous upload.
@(private)
group_upload :: proc(self: ^Group, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, clip_depth: Maybe(Clip_Layer_Depth)) {
	for group in ([2]^Group{self.ground_shadow, self.late_depth}) {
		if group != nil {
			group_upload(group, gpu, context_, nil)
		}
	}
	if len(self.projections) != 0 && (self.projections_dirty || self.uploaded_clip_depth != clip_depth) {
		changed := self.projections_dirty
		for &draw, i in self.draws[:min(len(self.draws), len(self.projections))] {
			projection := &self.projections[i]
			patch, target_offset := Clip_Depth_Patch.None, f32(0.0)
			depth, has_depth := clip_depth.?
			layer, is_layer := draw.depth.(Depth_Layer)
			if has_depth && is_layer && draw.mesh.program.clip_layer_depth {
				switch layer.mask {
				case .Read_Only:
					patch = .Fixed_Viewport
					target_offset = paint_parameters_sublayer_depth(
						depth.depth_range_size,
						depth.current_layer,
						layer.sub_layer,
					)
				case .Read_Write:
					// A 2D depth-writing layer keeps its per-layer viewport
					// depth range `(d, d)` so overlapping geometry within the
					// layer never self-z-fights from perspective `z / w`
					// rounding, while flattening clip Z to 0 avoids both
					// far-plane clipping artifacts on oversized pitched quads
					// and Mali Vulkan's minimum viewport depth span (~3.8e-5)
					// pushing `z_ndc ≈ 1` draws past the next layer's depth.
					patch = .Flat_Zero
					target_offset = -1.0
				}
			}
			if patch != .None {
				if projection.depth_offset != target_offset {
					projection.depth_offset = target_offset
					changed = true
				}
			} else if draw.clip_depth_patch != .None {
				projection.depth_offset = 0.0
				changed = true
			}
			draw.clip_depth_patch = patch
		}
		if changed {
			draw_buffers_write_storage(
				&self.buffers,
				gpu,
				mln_gfx.PROJECTION_ID,
				slice.to_bytes(self.projections[:]),
				&context_.device,
			)
		}
		self.projections_dirty = false
		self.uploaded_clip_depth = clip_depth
	}
	if self.meshes_dirty {
		for &draw in self.draws {
			objects_mesh_upload(&draw.mesh, gpu, context_)
		}
		self.meshes_dirty = false
	}
}

// Starts compiling, through `gpu`, the pipelines that the group's draws
// draw with in the map's passes into `targets`, as
// `group_render` decides their depth and stencil, those of
// 2D draws testing depth if `layer_depth_test`: the draws take what the
// compiles made (`draw_objects_prepare_pipeline`). A group that
// composites draws into the layer composite's texture instead, and
// composites it onto the pass (`layer_composite_prepare_pipeline`).
// Makes the draws' shaders, and returns the formats the draws draw
// into, which the masks of the tiles they clip to draw into too. The caller
// owns the jobs that this appends to `jobs`.
@(private)
group_prepare_pipelines :: proc(
	self: ^Group,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	layer_composite: ^Layer_Composite,
	targets: mln_gfx.Target_Formats,
	layer_depth_test: bool,
	jobs: ^[dynamic]mln_gfx.Compile_Job,
) -> mln_gfx.Target_Formats {
	if len(self.draws) == 0 {
		return targets
	}
	if self.late_depth != nil {
		_ = group_prepare_pipelines(self.late_depth, gpu, context_, layer_composite, targets, false, jobs)
	}
	group_targets := targets
	if _, _, composites := group_composited(self); composites && layer_composite_composites(layer_composite, self.id) {
		layer_composite_prepare_pipeline(layer_composite, gpu, context_, self.id, targets, layer_depth_test, jobs)
		group_targets = layer_composite_group_targets(layer_composite, self.id, targets)
	}
	if self.ground_shadow != nil {
		_ = group_prepare_pipelines(self.ground_shadow, gpu, context_, layer_composite, group_targets, false, jobs)
	}
	tests :: proc(mask: mln_gfx.Depth_Mask_Type) -> mln_gfx.Depth_State {
		return mln_gfx.depth_state_from_depth_mode(&{func = .Less_Equal, mask = mask, range = {0.0, 1.0}})
	}
	disabled_mode := mln_gfx.STENCIL_MODE_DISABLED
	disabled := mln_gfx.stencil_state_from_stencil_mode(&disabled_mode)
	for &draw in self.draws {
		tile_stencil := disabled
		if draw.clip && draw.tile != nil {
			mode := paint_parameters_clipping_stencil(0)
			tile_stencil = mln_gfx.stencil_state_from_stencil_mode(&mode)
		}
		mode := mln_gfx.DEPTH_MODE_DISABLED
		depth, stencil := mln_gfx.depth_state_from_depth_mode(&mode), tile_stencil
		switch how in draw.depth {
		case Depth_Off:
		case Depth_Layer:
			if layer_depth_test {
				depth = tests(how.mask)
			}
		case Depth_Volume:
			stencil = disabled
			if draw.clip {
				volume := paint_parameters_volume_stencil(0)
				stencil = mln_gfx.stencil_state_from_stencil_mode(&volume)
			}
			depth = tests(how.mask)
		}
		objects := draw_context_take_mesh(context_, &draw.mesh)
		if objects == nil {
			continue
		}
		// A compile that fails here fails again in the draw, which fails
		// the frame.
		pass := Pipeline_Pass {
			depth   = depth,
			stencil = stencil,
			targets = group_targets,
		}
		_ = draw_objects_prepare_pipeline(objects, gpu, context_, pass, draw.ranges, jobs)
		draw_context_put_mesh(context_, &draw.mesh, objects)
	}
	return group_targets
}

// Conservative upper bound on stencil IDs this group can consume across
// the opaque and translucent passes (used to decide whether
// `Stencil_Clear_Method.New_Pass` can clear stencil mid-pass).
@(private)
group_stencil_budget :: proc(self: ^Group) -> int {
	if len(self.draws) == 0 {
		return 0
	}
	if len(self.stencil_runs) != 0 {
		return PAINT_PARAMETERS_MAX_STENCIL_VALUE + 1
	}
	if len(self.stencil_tiles) != 0 {
		shadow := group_stencil_budget(self.ground_shadow) if self.ground_shadow != nil else 0
		return intrinsics.saturating_add(support.saturating_mul(len(self.stencil_tiles), 2), shadow)
	}
	for &draw in self.draws {
		if is_volume(draw.depth) && draw.clip {
			return 2
		}
	}
	return 0
}

// Draws the draws of `parameters`' pass into the open pass of `gpu`,
// the context's: into the layer composite's texture in the translucent
// pass where they composite, and onto the frame otherwise. Where none
// of the pass's draws is 3D, this draws the masks of the tiles that
// those that clip clip to: all of them first, or, for more tiles than
// the stencil has values, again before the first draw of each run
// (`Stencil_Run`). 3D draws that clip share one stencil value of their
// own. Returns whether no draw failed.
@(private)
group_render :: proc(self: ^Group, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) -> bool {
	return group_render_range(self, gpu, parameters, {0, len(self.draws)})
}

// `group_render` of the draws of `range` alone.
@(private = "file")
group_render_range :: proc(
	self: ^Group,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	range: support.Range(int),
) -> bool {
	if range.start >= range.end {
		return true
	}
	if _, _, open := paint_parameters_pass_target(parameters); !open {
		return true
	}
	// A draw for both the opaque and the translucent pass draws in one:
	// the opaque where its layer draws there, and the translucent
	// otherwise. Drawn in both, it would cover itself. Each pass decides
	// by the frame's pass, before a composite takes its place.
	drawn_in: Pass = .Translucent
	if self.ground_shadow == nil && paint_parameters_opaque_pass_enabled_for_layer(parameters) {
		drawn_in = .Opaque
	}
	pass := parameters.pass_state.pass
	has_draws := self.has_opaque && drawn_in == pass
	if pass == .Translucent {
		has_draws ||= self.has_translucent
	}
	_, _, composites := group_composited(self)
	composites &&= pass == .Translucent
	if !has_draws && !composites {
		return true
	}
	composited: Maybe(Composited)
	if composites {
		composited = paint_parameters_begin_composited(
			parameters,
			gpu,
			self.id,
			group_stencil_budget(self) > PAINT_PARAMETERS_MAX_STENCIL_VALUE,
		)
	}
	drawing := has_draws
	if begun, ok := &composited.?; ok {
		drawing &&= begun.began
	}
	draws := self.draws[range.start:range.end] if drawing else nil
	in_pass :: proc(draw: ^Group_Draw, pass, drawn_in: Pass) -> bool {
		return pass in draw.passes && (pass == drawn_in || draw.passes != PASSES_ALL)
	}
	volume, volume_clips := false, false
	if self.has_volume {
		for &draw in draws {
			if in_pass(&draw, pass, drawn_in) && is_volume(draw.depth) {
				volume = true
				volume_clips ||= draw.clip
			}
		}
	}
	in_runs := !volume && len(self.stencil_runs) != 0
	volume_stencil: Maybe(mln_gfx.Stencil_Mode)
	if volume {
		if volume_clips {
			volume_stencil = paint_parameters_stencil_mode_for_3d(parameters, gpu)
		}
	} else if drawing && len(self.stencil_tiles) != 0 && !in_runs {
		paint_parameters_render_tile_clipping_masks(parameters, gpu, self.stencil_tiles[:])
	}
	masked_run := -1 // None.
	bindings_cursor := 0
	drawn := true
	target, open := paint_parameters_draw_target(parameters)
	if !open {
		draws = nil
	}
	// The stencil mode of the tile whose draws come next to each other.
	clip_tile: Maybe(Unwrapped_Tile_ID)
	clip_mode: mln_gfx.Stencil_Mode
	for &draw, in_range in draws {
		if !in_pass(&draw, pass, drawn_in) {
			continue
		}
		index := range.start + in_range
		if in_runs && draw.clip && draw.tile != nil {
			// The last run that starts at or before the draw, -1 for none.
			run := stencil_run_at(self.stencil_runs[:], index)
			if run >= 0 && masked_run != run {
				paint_parameters_render_tile_clipping_mask_run(
					parameters,
					gpu,
					self.stencil_tiles[:],
					&self.stencil_runs[run].tiles,
				)
				masked_run = run
				clip_tile = nil
				// The masks may have ended the pass that the draws were in.
				target, open = paint_parameters_draw_target(parameters)
				if !open {
					break
				}
			}
		}
		stencil := mln_gfx.STENCIL_MODE_DISABLED
		if is_volume(draw.depth) {
			if mode, ok := volume_stencil.?; ok && draw.clip {
				stencil = mode
			}
		} else if tile, ok := draw.tile.?; ok && draw.clip {
			unwrapped := overscaled_tile_id_to_unwrapped(tile)
			if clip_tile != unwrapped {
				clip_tile = unwrapped
				clip_mode = paint_parameters_stencil_mode_for_clipping(parameters, unwrapped)
			}
			stencil = clip_mode
		}
		depth: mln_gfx.Depth_Mode
		switch how in draw.depth {
		case Depth_Off:
			depth = mln_gfx.DEPTH_MODE_DISABLED
		case Depth_Layer:
			if draw.clip_depth_patch == .Fixed_Viewport {
				depth = paint_parameters_depth_mode_for_clip_sublayer(parameters, how.mask)
			} else {
				depth = paint_parameters_depth_mode_for_sublayer(parameters, how.sub_layer, how.mask)
			}
		case Depth_Volume:
			depth = paint_parameters_depth_mode_for_3d(parameters, how.mask)
		}
		objects := draw_context_take_mesh(parameters.context_, &draw.mesh)
		if objects == nil {
			// A plugin can push a mesh that another renderer made.
			continue
		}
		at := Draw_At {
			global_index = u32(index),
			ranges       = draw.ranges,
		}
		if !draw_objects_draw(
			objects,
			gpu,
			parameters.context_,
			target,
			&self.buffers,
			&bindings_cursor,
			depth,
			stencil,
			at,
		) {
			drawn = false
		}
		draw_context_put_mesh(parameters.context_, &draw.mesh, objects)
	}
	if begun, ok := composited.?; ok {
		if drawing && self.ground_shadow != nil {
			drawn &= group_render(self.ground_shadow, gpu, parameters)
		}
		paint_parameters_end_composited(parameters, gpu, begun)
	}
	return drawn
}

// Draws of a group that clips to more tiles than the stencil has values,
// which the stencil masks at once: those from `first_draw` to the next
// run's first draw, which clip to at most
// `PAINT_PARAMETERS_MAX_STENCIL_VALUE` tiles.
//
// Free it with `stencil_run_destroy`.
@(private)
Stencil_Run :: struct {
	first_draw: int,
	tiles:      mln_style.Sorted_Set(Unwrapped_Tile_ID), // Owned.
}

@(private)
stencil_run_destroy :: proc(self: ^Stencil_Run) {
	mln_style.sorted_set_destroy(&self.tiles)
	self^ = {}
}

// A run from the draw `first_draw` on, of no tiles yet. Returns memory from
// `allocator`; free it with `stencil_run_destroy`.
@(private = "file")
stencil_run_from :: proc(first_draw: int, allocator: runtime.Allocator) -> Stencil_Run {
	tiles := mln_style.sorted_set_make(Unwrapped_Tile_ID, nil, unwrapped_tile_id_cmp, allocator)
	return {first_draw = first_draw, tiles = tiles}
}

// The index of the run that the draw `draw` is in, the last that starts no
// later, or -1 without one.
@(private = "file")
stencil_run_at :: proc(runs: []Stencil_Run, draw: int) -> int {
	after, _ := support.binary_search_by(runs, draw, proc(run: Stencil_Run, draw: int) -> slice.Ordering {
		return .Less if run.first_draw <= draw else .Greater
	})
	return after - 1
}

// The fewest runs that `draws` split into in their order: each run
// takes draws until the next would add a tile past the stencil's
// values. Returns memory from `allocator`; free each run with
// `stencil_run_destroy`, then the array.
@(private = "file")
stencil_run_of :: proc(draws: []Group_Draw, allocator := context.allocator) -> [dynamic]Stencil_Run {
	tiles := make([dynamic]Maybe(Unwrapped_Tile_ID), 0, len(draws), context.temp_allocator)
	for &draw in draws {
		if tile, ok := draw.tile.?; ok && draw.clip {
			append(&tiles, overscaled_tile_id_to_unwrapped(tile))
		} else {
			append(&tiles, nil)
		}
	}
	return stencil_run_of_tiles(tiles[:], allocator)
}

// `stencil_run_of` the draws that clip to `tiles`, by draw, nil for
// a draw that doesn't clip to a tile.
@(private)
stencil_run_of_tiles :: proc(
	tiles: []Maybe(Unwrapped_Tile_ID),
	allocator := context.allocator,
) -> [dynamic]Stencil_Run {
	runs := make([dynamic]Stencil_Run, allocator)
	run := stencil_run_from(0, allocator)
	for clipped, index in tiles {
		tile := clipped.? or_continue
		if mln_style.sorted_set_len(&run.tiles) == PAINT_PARAMETERS_MAX_STENCIL_VALUE &&
		   !mln_style.sorted_set_contains(&run.tiles, tile) {
			append(&runs, run)
			run = stencil_run_from(index, allocator)
		}
		mln_style.sorted_set_insert(&run.tiles, tile)
	}
	append(&runs, run)
	return runs
}

// When a frame lends a layer the backend's commands (`draws_lend`).
Lend_At :: enum u8 {
	// Before the frame's passes, after the layer drew into its targets
	// (`draws_target`): the frame's commands outside a pass.
	Before_Passes,
	// In the frame's translucent pass, at the layer's place in the layers'
	// order and depth, after the layer's draws there: the open pass.
	Pass,
}

// What a frame lends a layer (`Layer_Type.lend`). Stack-built; valid until the
// hook returns.
Lent :: struct {
	// The backend's commands, as its `Gpu` lends them
	// (`mln_gfx.gpu_lend`): before the passes `mln_mtl.Custom_Layer_Encoder`,
	// and in a pass `mln_mtl.Custom_Layer_Pass`, whose docs say what the layer
	// may change. Read it with `p, ok := &lent.raw.(T)`.
	raw:         any, // Borrowed: valid until the hook returns.
	// The frame.
	frame:       ^Layer_Frame, // Borrowed: valid until the hook returns.
	// Where the frame draws the map, and the depth it writes there.
	transform:   ^Frame_Transform, // Borrowed: valid until the hook returns.
	// The depth that the frame's 2D layers write at the layer's place in
	// the layers' order, in a pass; nil before the passes.
	layer_depth: Maybe(f64),
	// Where the layer queues what waits for the GPU to finish what it
	// drew with the commands, such as the freeing of what it made with
	// them. A clone stays usable for as long as the layer.
	after_gpu:   ^After_Gpu, // Borrowed: valid until the hook returns.
}

// A layer's draws of a frame, the map's or a drape's, which the engine
// keeps between frames: its main group, which takes a place in the layers'
// order and depth while the layer has draws in the frame; a group of draws
// into each target of the layer's that the frame draws into (`draws_target`);
// and where the frame lends the layer the backend's commands (`draws_lend`).
// Make it with `draws_default`; free it with `draws_destroy`.
Draws :: struct {
	main:          Group, // Owned.
	// Draws cast into the frame's depth-only shadow map before the main pass;
	// nil for none.
	// Boxed lazily because most layers and all terrain drapes never cast
	// shadows, keeping `Draws` compact in per-drape layer arrays.
	shadow:        ^Group, // Owned.
	// The groups of the draws into the layer's targets, each with its
	// target: the frame's, in the order the layer first pushed into them,
	// then those of the last frame that the frame hasn't drawn into yet,
	// which keep their buffers for it until the draws are written.
	targets:       [dynamic]Draws_Target, // Owned.
	// How many of `targets` are the frame's.
	frame_targets: int,
	// Whether the frame lends the layer the backend's commands, at each
	// `Lend_At`.
	lends:         [Lend_At]bool,
	// Whether a frame started the draws, from which the main group takes
	// its place.
	started:       bool,
	allocator:     runtime.Allocator, // the groups' and the shadow group's box
}

// A target of the layer's, and the group of the draws into it.
@(private)
Draws_Target :: struct {
	target: Target, // Owned.
	group:  Group, // Owned.
}

// No draws. What the draws keep comes from `allocator`; free them with
// `draws_destroy`.
@(require_results)
draws_default :: proc(allocator := context.allocator) -> Draws {
	return {main = group_default(allocator), targets = make([dynamic]Draws_Target, allocator), allocator = allocator}
}

draws_destroy :: proc(self: ^Draws) {
	group_destroy(&self.main)
	draws_destroy_shadow(self)
	draws_truncate_targets(self, 0)
	delete(self.targets)
	self^ = {}
}

// Depth-only draws for a raised layer. They run just before the next volume
// that tests their depth, with no clipping masks or composite. Borrowed: valid
// until the draws are written.
draws_late_depth :: proc(self: ^Draws) -> ^Group {
	if self.main.late_depth == nil {
		self.main.late_depth = new_clone(group_default(self.main.allocator), self.main.allocator)
	}
	return self.main.late_depth
}

// The group of the frame's shadow-caster draws into the shared depth-only
// shadow map, rendered before the main pass with full `[0, 1]` depth range.
// Shadow draws must not clip or composite. Borrowed: valid until the draws are
// written.
draws_shadow :: proc(self: ^Draws) -> ^Group {
	if self.shadow == nil {
		self.shadow = new_clone(group_default(self.allocator), self.allocator)
	}
	return self.shadow
}

// The group of the frame's draws into `target`, a target of the
// layer's own. Once the frame's draws are written, the engine clears
// the target and draws the group into it, before the frame's passes
// or, in a drape, the drape's: in the opaque pass and then the
// translucent one, without depth from the frame, and without clipping
// to tiles. A target the frame asks for draws, cleared, even without
// draws. The frame's draws sample what it drew.
//
// The draws keep a handle of their own to `target`. The group is Borrowed:
// valid until the next `draws_target`, which can move it.
draws_target :: proc(self: ^Draws, target: ^Target) -> ^Group {
	frame := self.frame_targets
	at, found := draws_find_target(self, target)
	if !found {
		append(&self.targets, Draws_Target{target_clone(target), group_default(self.allocator)})
	} else if at < frame {
		return &self.targets[at].group
	}
	slice.swap(self.targets[:], at, frame)
	self.frame_targets += 1
	return &self.targets[frame].group
}

// The index in `self.targets` of `target`, or their count.
@(private = "file", require_results)
draws_find_target :: proc(self: ^Draws, target: ^Target) -> (index: int, found: bool) {
	for &given, i in self.targets {
		if target_equal(&given.target, target) {
			return i, true
		}
	}
	return len(self.targets), false
}

// Makes the frame lend the layer the backend's commands `at` its time
// in the frame (`Layer_Type.lend`).
draws_lend :: proc(self: ^Draws, at: Lend_At) {
	self.lends[at] = true
}

// Whether the draws include any offscreen targets of the layer's own.
@(private, require_results)
draws_has_targets :: proc(self: ^Draws) -> bool {
	return self.frame_targets > 0
}

// Whether the draws lend backend commands at any point in the frame.
@(private, require_results)
draws_lends_any :: proc(self: ^Draws) -> bool {
	return self.lends[.Before_Passes] || self.lends[.Pass]
}

// Starts the draws of a frame the layer has something to draw in: none
// yet, and the main group from now on takes its place.
@(private)
draws_begin :: proc(self: ^Draws) {
	self.started = true
	draws_reset(self)
}

// Drops the frame's draws, the groups of the draws into targets, and the
// main group's place in the layers' order and depth.
@(private)
draws_clear :: proc(self: ^Draws) {
	if !self.started && len(self.targets) == 0 && self.shadow == nil {
		return
	}
	self.started = false
	draws_reset(self)
	draws_truncate_targets(self, 0)
	draws_destroy_shadow(self)
}

// Drops the bindings of the meshes that dropped since the last frame, which hold
// its buffers and textures, and leaves the draws.
@(private)
draws_sweep_bindings :: proc(self: ^Draws) {
	group_sweep_bindings(&self.main)
	for &target in self.targets {
		group_sweep_bindings(&target.group)
	}
	if self.shadow != nil {
		group_sweep_bindings(self.shadow)
	}
}

// Drops the frame's draws and lends.
@(private = "file")
draws_reset :: proc(self: ^Draws) {
	for &target in self.targets {
		group_clear(&target.group)
	}
	self.frame_targets = 0
	self.lends = {}
	group_clear(&self.main)
	if self.shadow != nil {
		group_clear(self.shadow)
	}
}

// Drops the targets past the first `len_`, each with its group.
@(private = "file")
draws_truncate_targets :: proc(self: ^Draws, len_: int) {
	for &target in self.targets[len_:] {
		target_destroy(&target.target)
		group_destroy(&target.group)
	}
	resize(&self.targets, len_)
}

// Drops the shadow group, if any, and its box.
@(private = "file")
draws_destroy_shadow :: proc(self: ^Draws) {
	if self.shadow != nil {
		group_destroy(self.shadow)
		free(self.shadow, self.allocator)
		self.shadow = nil
	}
}

// See `group_project_cascades`, for the shadow casters.
@(private)
draws_project_cascades :: proc(self: ^Draws) {
	if self.shadow != nil {
		group_project_cascades(self.shadow, true)
	}
}

// See `group_finish`, for every group: the draws into the frame's
// targets, which don't clip, first, whose targets then hold what the
// draws draw (`draw_context_declare_target`). The groups of the targets
// the frame doesn't draw into go.
@(private)
draws_finish :: proc(
	self: ^Draws,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	paint_params: ^mln_gfx.Global_Paint_Params_UBO,
	tiles: []Unwrapped_Tile_ID,
) {
	draws_finish_targets(self, gpu, context_, paint_params)
	if self.shadow != nil {
		// Not asserted that they don't composite: a plugin can give its shadow
		// draws a composite.
		//
		// Only draws that the layer kept use the last frame's shadow depth: new
		// ones have a new id, as what their buffers hold may have changed.
		self.shadow.id = simple_identity_make()
		group_finish(self.shadow, gpu, context_, paint_params, nil)
		if !group_draws(self.shadow) {
			draws_destroy_shadow(self)
		}
	}
	group_finish(&self.main, gpu, context_, paint_params, tiles)
}

// The targets' part of `draws_finish`.
@(private = "file")
draws_finish_targets :: proc(
	self: ^Draws,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	paint_params: ^mln_gfx.Global_Paint_Params_UBO,
) {
	draws_truncate_targets(self, self.frame_targets)
	for &target in self.targets {
		// Not asserted that they don't composite: a plugin can give them a
		// composite.
		group_finish(&target.group, gpu, context_, paint_params, nil)
		draw_context_declare_target(context_, &target.target)
	}
}

// The groups that take a place in the layers' order and depth, in drawing
// order. Borrowed: valid until the draws change.
@(private, require_results)
draws_groups :: proc(self: ^Draws) -> []Group {
	return slice.from_ptr(&self.main, 1) if self.started else nil
}

// The layer's shadow-caster group, or nil if it has no shadow draws.
// Borrowed: valid until the draws change.
@(private, require_results)
draws_shadow_group :: proc(self: ^Draws) -> ^Group {
	return self.shadow if self.started && self.shadow != nil && group_draws(self.shadow) else nil
}

// Whether a draw of the frame binds `texture`.
@(private, require_results)
draws_use_texture :: proc(self: ^Draws, context_: ^Draw_Context, texture: ^Texture) -> bool {
	uses :: proc(group: ^Group, context_: ^Draw_Context, texture: ^Texture) -> bool {
		for &draw in group.draws {
			if mesh := draw_context_mesh(context_, &draw.mesh);
			   mesh != nil && draw_objects_use_texture(mesh, texture) {
				return true
			}
		}
		return false
	}
	if !self.started {
		return false
	}
	for &target in self.targets[:self.frame_targets] {
		if uses(&target.group, context_, texture) {
			return true
		}
	}
	return uses(&self.main, context_, texture) || self.shadow != nil && uses(self.shadow, context_, texture)
}

// Uploads the meshes of the groups' draws: those into the frame's
// targets, the shadow-caster group, then the main group's.
@(private)
draws_upload :: proc(self: ^Draws, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, clip_depth: Maybe(Clip_Layer_Depth)) {
	if !self.started {
		return
	}
	for &target in self.targets[:self.frame_targets] {
		group_upload(&target.group, gpu, context_, nil)
	}
	if self.shadow != nil {
		group_upload(self.shadow, gpu, context_, nil)
	}
	group_upload(&self.main, gpu, context_, clip_depth)
}

// Draws the layer's shadow-caster draws into `cascade` of the open shadow pass.
@(private)
draws_render_shadows :: proc(self: ^Draws, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, cascade: Shadow_Cascade) {
	if shadow := draws_shadow_group(self); shadow != nil {
		group_render_cascade(shadow, gpu, parameters, cascade)
	}
}

// Clears each of the frame's targets and draws the draws into it
// (`target_render`), outside any pass of `gpu`, the context's.
@(private)
draws_render_targets :: proc(self: ^Draws, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	for &target in self.targets[:self.frame_targets] {
		target_render(
			&target.target,
			gpu,
			parameters,
			proc(gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, data: ^Group) -> bool {
				return group_render(data, gpu, parameters)
			},
			&target.group,
		)
	}
}

// Draws the pass's draws of the groups into the open pass of `gpu`,
// the context's, each at its depth, in `order`.
@(private)
draws_render :: proc(self: ^Draws, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, order: Draw_Order) {
	if draws_render_main(self, gpu, parameters) {
		draw_order_step(order, parameters)
	}
}

// Draws the pass's draws of the main group, as `draws_render` does, but leaves
// the depth where the group drew. Where this returns true, the frame has the
// group: the caller draws what else goes there, and then calls
// `draw_order_step`.
@(private, require_results)
draws_render_main :: proc(self: ^Draws, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) -> bool {
	if self.started {
		group_render(&self.main, gpu, parameters)
	}
	return self.started
}

// Moves `parameters` past the depth that `draws_render`
// would draw the groups at, in `order`, without drawing them.
@(private)
draws_skip :: proc(self: ^Draws, parameters: ^Paint_Parameters, order: Draw_Order) {
	if self.started {
		draw_order_step(order, parameters)
	}
}

// One mesh and a frame's draw of it, with the buffers it binds: a draw of
// the engine's own. Free it with `single_draw_destroy`.
@(private)
Single_Draw :: struct {
	mesh:  Objects_Mesh, // Owned.
	// How the draw draws.
	draw:  Draw,
	group: Group, // Owned.
}

// A draw of `mesh`, as `draw` draws, which draws once its blocks are
// written (`single_draw_write`). Takes ownership of `mesh`. What the draw
// keeps comes from `allocator`; free it with `single_draw_destroy`.
@(private, require_results)
single_draw_make :: proc(mesh: Objects_Mesh, draw: Draw, allocator := context.allocator) -> Single_Draw {
	return {mesh = mesh, draw = draw, group = group_default(allocator)}
}

@(private)
single_draw_destroy :: proc(self: ^Single_Draw) {
	objects_mesh_destroy(&self.mesh)
	group_destroy(&self.group)
	self^ = {}
}

// Makes `block` the value the draw reads of its program's uniform block of its
// layout `layout`, as `group_block` does, from the next `single_draw_write`.
@(private)
single_draw_block :: proc(self: ^Single_Draw, layout: ^mln_gfx.Block, block: ^$T) {
	group_block(&self.group, layout, block)
}

// Writes the buffers the draw reads, as `group_finish` does.
@(private)
single_draw_write :: proc(self: ^Single_Draw, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	group_push(&self.group, &self.mesh, self.draw)
	group_finish(&self.group, gpu, context_, nil, nil)
}

// Uploads the mesh, if the draw's blocks were written.
@(private)
single_draw_upload :: proc(self: ^Single_Draw, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
	group_upload(&self.group, gpu, context_, nil)
}

// Draws the draw, if it draws in the pass, into the open pass of `gpu`,
// the context's. Returns whether it didn't fail.
@(private)
single_draw_render :: proc(self: ^Single_Draw, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) -> bool {
	return group_render(&self.group, gpu, parameters)
}

// What a frame's groups, or a drape's, need of the passes: their number,
// which sets the passes' depth range; the masks of the tiles they clip to;
// and the groups drawn as a whole, each into the layer composite's texture
// and then onto the frame.
//
// `draw_groups_make` makes one without groups, `draw_groups_add` adds the
// groups in drawing order, and `draw_groups_finish` ends that. Free it with
// `draw_groups_destroy`.
@(private)
Draw_Groups :: struct {
	count:      int,
	clip_tiles: [dynamic]Unwrapped_Tile_ID, // Owned.
	composited: [dynamic]Draw_Groups_Composited, // Owned.
	// The tiles of the last group added. Borrowed: valid until
	// `draw_groups_finish`, which clears it.
	last:       []Unwrapped_Tile_ID,
}

// A group that composites, by its id, and how.
@(private)
Draw_Groups_Composited :: struct {
	id:        Simple_Identity,
	composite: Composite,
}

@(private)
draw_groups_destroy :: proc(self: ^Draw_Groups) {
	delete(self.clip_tiles)
	delete(self.composited)
	self^ = {}
}

// Returns memory from `allocator`; free with `draw_groups_destroy`.
@(private, require_results)
draw_groups_make :: proc(allocator := context.allocator) -> Draw_Groups {
	return {
		clip_tiles = make([dynamic]Unwrapped_Tile_ID, allocator),
		composited = make([dynamic]Draw_Groups_Composited, allocator),
	}
}

// Adds `groups`, the next in drawing order, which must stay unchanged until
// `draw_groups_finish`.
@(private)
draw_groups_add :: proc(self: ^Draw_Groups, groups: []Group) {
	self.count += len(groups)
	for &group in groups {
		// Groups of one source clip to the same tiles, which are added once.
		if tiles := group_stencil_tiles(&group); tiles != nil && !slice.equal(self.last, tiles) {
			append(&self.clip_tiles, ..tiles)
			self.last = tiles
		}
		if id, composite, ok := group_composited(&group); ok {
			append(&self.composited, Draw_Groups_Composited{id, composite})
		}
	}
}

// Sorts the tiles, each once.
@(private)
draw_groups_finish :: proc(self: ^Draw_Groups) {
	self.last = nil
	if !slice.is_sorted_by_cmp(self.clip_tiles[:], unwrapped_tile_id_cmp) {
		support.sort_unstable_by_cmp(self.clip_tiles[:], unwrapped_tile_id_cmp)
	}
	resize(&self.clip_tiles, len(slice.unique(self.clip_tiles[:])))
}

// The depth range of the 3D draws of passes of `groups` draw groups, from
// 0, below the depths of the groups' 2D draws.
@(private, require_results)
depth_range_size :: proc(groups: int) -> f32 {
	return 1.0 - f32((groups + 2) * int(PAINT_PARAMETERS_NUM_SUBLAYERS)) * PAINT_PARAMETERS_DEPTH_EPSILON
}

// The order the frame draws the layers' groups in, each at the depth of
// `Pass_State.current_layer`, which `draw_order_step` moves to
// the next group's.
@(private)
Draw_Order :: enum u8 {
	// The layers' order, bottom to top, with the depth going down by one
	// after each group, to 0.
	Bottom_Up,
	// The reverse order, top to bottom, with the depth going up by one
	// after each group.
	Top_Down,
}

// Moves `parameters` to the depth of the group after the one it is at.
@(private)
draw_order_step :: proc(self: Draw_Order, parameters: ^Paint_Parameters) {
	state := &parameters.pass_state
	switch self {
	case .Bottom_Up:
		state.current_layer = intrinsics.saturating_sub(state.current_layer, 1)
	case .Top_Down:
		state.current_layer += 1
	}
}
