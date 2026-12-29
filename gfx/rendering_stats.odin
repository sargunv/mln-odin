package mln_gfx

import "mln:support"

// Counters of the rendering backend. The `num_*` and `mem_*` counters of
// buffers, textures and frame buffers count the live resources; `total_*`,
// `*_updates`, `*_bytes`, `num_frames`, `num_created_textures` and the
// stencil counters grow over the context's life, in 64 bits on every target.
Rendering_Stats :: struct {
	// Frame CPU encoding time (seconds).
	encoding_time:        f64,
	// Frame CPU rendering time (seconds).
	rendering_time:       f64,
	// Number of frames rendered.
	num_frames:           u64,
	// Draw calls executed during the most recent frame.
	num_draw_calls:       i32,
	// Draw calls executed during all the frames.
	total_draw_calls:     u64,
	// Textures created.
	num_created_textures: u64,
	// Live textures.
	num_active_textures:  i32,
	// Net texture bindings.
	num_texture_bindings: i32,
	// Times a texture was updated.
	num_texture_updates:  u64,
	// Bytes written in texture updates.
	texture_update_bytes: u64,
	// Buffers created.
	total_buffers:        u64,
	// Backend buffer objects created.
	total_buffer_objs:    u64,
	// Times a buffer was updated.
	buffer_updates:       u64,
	// Times a backend buffer object was updated.
	buffer_obj_updates:   u64,
	// Bytes written in buffer updates.
	buffer_update_bytes:  u64,
	// Live buffers of every kind.
	num_buffers:          i32,
	// Live offscreen frame buffers.
	num_frame_buffers:    i32,
	// Live index buffers.
	num_index_buffers:    i32,
	// Bytes written in index buffer updates.
	index_update_bytes:   u64,
	// Live vertex buffers.
	num_vertex_buffers:   i32,
	// Bytes written in vertex buffer updates.
	vertex_update_bytes:  u64,
	// Live uniform and storage buffers.
	num_uniform_buffers:  i32,
	// Times a uniform or storage buffer was updated.
	num_uniform_updates:  u64,
	// Bytes written in uniform and storage buffer updates.
	uniform_update_bytes: u64,
	// Bytes of the live textures.
	mem_textures:         int,
	// Bytes of the live buffers of every kind.
	mem_buffers:          int,
	// Bytes of the live index buffers.
	mem_index_buffers:    int,
	// Bytes of the live vertex buffers.
	mem_vertex_buffers:   int,
	// Bytes of the live uniform and storage buffers.
	mem_uniform_buffers:  int,
	// Stencil buffer clears.
	stencil_clears:       u64,
	// Stencil buffer updates.
	stencil_updates:      u64,
	// What the drapes of 3D terrain hold, and what the most recent frame
	// drew of them.
	terrain:              Terrain_Stats,
}

// Counters that a renderer's events and a map's frame events share. Make one
// with `shared_rendering_stats_create`; release it with
// `support.arc_release`. Crosses threads.
Shared_Rendering_Stats :: struct {
	using arc:       support.Arc,
	rendering_stats: Rendering_Stats,
}

// One strong reference to a copy of `stats`, in memory from `allocator`.
@(require_results)
shared_rendering_stats_create :: proc(
	stats: Rendering_Stats,
	allocator := context.allocator,
) -> ^Shared_Rendering_Stats {
	return support.arc_create(Shared_Rendering_Stats{rendering_stats = stats}, allocator)
}

// Counts `draws` draw calls of the current frame.
rendering_stats_count_draws :: proc(stats: ^Rendering_Stats, draws: u32) {
	// Saturates at `max(i32)`.
	stats.num_draw_calls = i32(min(i64(stats.num_draw_calls) + i64(draws), i64(max(i32))))
	stats.total_draw_calls += u64(draws)
}

// What the drapes of 3D terrain hold after the most recent frame, and what
// that frame drew of them: all zero for a frame without terrain. Its byte
// counts are of what the drapes hold now, as the `mem_*` counters of
// `Rendering_Stats` are; a depth and stencil texture counts 4 bytes a
// texel, though a backend may store it in more.
Terrain_Stats :: struct {
	// Drapes whose textures are made: one for each terrain tile and stack
	// whose layers draw something there.
	drapes:       int,
	// Drapes drawn during the most recent frame, each followed by the
	// generation of its mips. The others kept what they last drew.
	drapes_drawn: int,
	// Bytes of the drapes' textures, their mips included, and of the depth
	// and stencil and composite textures they draw with.
	mem_drapes:   int,
}
