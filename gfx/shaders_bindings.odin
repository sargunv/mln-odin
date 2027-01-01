package mln_gfx

import "core:fmt"
import "core:slice"
import "core:strings"

// The ids that draws bind buffers at, and how many buffers, textures and
// vertex attributes a program can have. A program names its buffers by
// their `Program_Buffer`s, whose constructors give them their ids, and the
// engine's by theirs (`paint_params_buffer`, `projection_buffer`): the ids here are the
// layout that those constructors and the backends' bindings share.
//
// The constructors are `proc "contextless"`, so that the package variables
// that hold programs can call them in their initializers.

// The id a draw binds a buffer at.
Buffer_Binding :: union #no_nil {
	// One of the engine's or a program's blocks.
	Block_Binding,
	// A vertex buffer that a program's vertex stage reads as a storage
	// buffer.
	Vertices_Binding,
}

// The id `id`, if a draw can bind a buffer there.
@(require_results)
buffer_binding_make :: proc "contextless" (id: int) -> (binding: Buffer_Binding, ok: bool) {
	if id >= 0 && id < BUFFER_IDS {
		return Buffer_Binding(Block_Binding(id)), true
	} else if id >= 0 && id < int(FIRST_VERTICES_ID) + VERTICES_SLOTS {
		return Buffer_Binding(Vertices_Binding(id)), true
	} else {
		return {}, false
	}
}

// The id as a number, from 0.
@(require_results)
buffer_binding_index :: proc "contextless" (self: Buffer_Binding) -> int {
	switch id in self {
	case Block_Binding:
		return int(id)
	case Vertices_Binding:
		return int(id)
	}
	return 0
}

// Orders the blocks before the vertex buffers, then by id.
buffer_binding_cmp :: proc(a, b: Buffer_Binding) -> slice.Ordering {
	switch x in a {
	case Block_Binding:
		switch y in b {
		case Block_Binding:
			return slice.cmp(x, y)
		case Vertices_Binding:
			return .Less
		}
	case Vertices_Binding:
		switch y in b {
		case Block_Binding:
			return .Greater
		case Vertices_Binding:
			return slice.cmp(x, y)
		}
	}
	return .Equal
}

// Writes the id as a number.
buffer_binding_format :: proc(b: ^strings.Builder, self: Buffer_Binding) {
	strings.write_int(b, buffer_binding_index(self))
}

// The id of one of the engine's or a program's blocks, below
// `BUFFER_IDS`. A `T` for each block is a `[BUFFER_IDS]T`, which an id
// indexes.
Block_Binding :: distinct u8

// The id of a program's uniform block at uniform block slot `slot`.
@(require_results)
block_binding_uniform :: proc "contextless" (slot: int) -> (binding: Block_Binding, ok: bool) {
	if slot >= 0 && slot < UNIFORM_SLOTS {
		return FIRST_UNIFORM_ID + Block_Binding(slot), true
	} else {
		return {}, false
	}
}

// The id of a vertex buffer that a program's vertex stage reads as a
// storage buffer, from `FIRST_VERTICES_ID`.
Vertices_Binding :: distinct u8

// The id of a program's vertex buffer at vertex buffer slot `slot`.
@(require_results)
vertices_binding_slot :: proc "contextless" (slot: int) -> (binding: Vertices_Binding, ok: bool) {
	if slot >= 0 && slot < VERTICES_SLOTS {
		return FIRST_VERTICES_ID + Vertices_Binding(slot), true
	} else {
		return {}, false
	}
}

// A program's texture slot: the index of a texture in its
// `Program.textures`, below `MAX_TEXTURES`. A `T` for each slot is a
// `[MAX_TEXTURES]T`, which a slot indexes.
Texture_Slot :: distinct u8

// Slot `slot`, or `Texture_Slot_Out_Of_Range` from `MAX_TEXTURES` on.
texture_slot_try_from_u32 :: proc(slot: u32) -> (value: Texture_Slot, err: Maybe(Texture_Slot_Out_Of_Range)) {
	if int(slot) < MAX_TEXTURES {
		return Texture_Slot(slot), nil
	} else {
		return {}, Texture_Slot_Out_Of_Range(slot)
	}
}

// A texture slot past the `MAX_TEXTURES` a program can sample: the slot.
Texture_Slot_Out_Of_Range :: distinct u32

// Writes the error's text, "texture slot 3 exceeds maximum (3)".
texture_slot_out_of_range_format :: proc(b: ^strings.Builder, err: Texture_Slot_Out_Of_Range) {
	fmt.sbprintf(b, "texture slot %d exceeds maximum (%d)", u32(err), MAX_TEXTURES)
}

// Writes the slot as a number.
texture_slot_format :: proc(b: ^strings.Builder, self: Texture_Slot) {
	strings.write_uint(b, uint(self))
}

// The paint parameters' block (`Global_Paint_Params_UBO`), which the
// renderer binds for every draw.
PAINT_PARAMS_ID :: Block_Binding(0)
// The draw's index into the storage buffers it reads, `globalIndex`
// (`Draw.global_index`), which the backend binds.
GLOBAL_INDEX_ID :: Block_Binding(1)
// A program's buffer of each draw's values that only its vertex stage
// reads.
VERTEX_DRAW_ID :: Block_Binding(2)
// A program's buffer of each draw's values that only its fragment stage
// reads, or a second one that only its vertex stage does
// (`program_buffer_vertex_only`).
FRAGMENT_DRAW_ID :: Block_Binding(3)
// A draw's projection block (`Projection_UBO`).
PROJECTION_ID :: Block_Binding(4)
// The id of a program's uniform block at slot 0, and of its buffer of each
// draw's values that both stages read; slot 1's is the next.
FIRST_UNIFORM_ID :: Block_Binding(5)
// How many uniform block slots a program has.
UNIFORM_SLOTS :: 2
// The uniform and storage buffer ids, from 0: the engine's and a
// program's blocks.
BUFFER_IDS :: int(FIRST_UNIFORM_ID) + UNIFORM_SLOTS
// The id of a program's first vertex buffer that its vertex stage reads as
// a storage buffer, after the blocks' ids.
FIRST_VERTICES_ID :: Vertices_Binding(BUFFER_IDS)
// How many vertex buffers a program's vertex stage can read as storage
// buffers, at the ids from `FIRST_VERTICES_ID`.
VERTICES_SLOTS :: 3
// How many textures a program can sample.
MAX_TEXTURES :: 5
// How many vertex attributes a program can read.
MAX_ATTRIBUTES :: 15
