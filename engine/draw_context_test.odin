#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The buffer that an upload of `vertices` makes or writes.
upload :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	vertices: ^Vertex_Buffer,
	loc := #caller_location,
) -> mln_gfx.Buffer_Id {
	buffer, ok, err := draw_context_upload_vertices(context_, gpu, vertices)
	testing.expectf(t, err == nil, "uploads: %v", err, loc = loc)
	testing.expect(t, ok, "a buffer", loc = loc)
	return buffer
}

// Whether the context has the vertices of `vertices` and they need an upload,
// or, with `needs` false, need none.
stored_needs_upload :: proc(context_: ^Draw_Context, vertices: ^Vertex_Buffer, needs: bool) -> bool {
	stored := draw_context_vertices(context_, vertices)
	return stored != nil && vertices_needs_upload(stored) == needs
}

// Stored vertices free their CPU copy once they are in a buffer.
@(test)
draw__context__tests__stored_vertices_free_their_data_once_they_have_a_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		vertices := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{1, 2}, {3, 4}}))
		defer vertex_buffer_destroy(&vertices)
		stored := draw_context_vertices(context_, &vertices)
		testing.expect(t, stored != nil && vertices_needs_upload(stored) && len(vertices_bytes(stored)) == 8)

		upload(t, gpu, context_, &vertices)
		stored = draw_context_vertices(context_, &vertices)
		testing.expect(t, stored != nil && !vertices_needs_upload(stored) && len(vertices_bytes(stored)) == 0)
		testing.expect_value(t, vertices.count, 2)
	})
}

// Dynamic vertices take updates of as many vertices of their type, which
// the next upload writes over their buffer, counted as a buffer update, and
// which the draws that bind them bind again.
@(test)
draw__context__tests__dynamic_vertices_take_updates_of_as_many_vertices :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			typed := draw_context_add_dynamic_vertices(context_, [][2]i16{{1, 2}, {3, 4}})
			defer vertex_buffer_destroy(&typed)
			vertices := vertex_buffer_clone(&typed)
			defer vertex_buffer_destroy(&vertices)
			buffer := upload(t, gpu, context_, &vertices)
			testing.expect(t, stored_needs_upload(context_, &vertices, false))

			testing.expect(t, !draw_context_update_vertices(context_, &typed, [][2]i16{{5, 6}}), "another count")
			testing.expect(t, draw_context_update_vertices(context_, &typed, [][2]i16{{5, 6}, {7, 8}}))
			stored := draw_context_vertices(context_, &vertices)
			testing.expect(
				t,
				stored != nil &&
				slice.equal(vertices_bytes(stored), slice.reinterpret([]u8, []i16{5, 6, 7, 8})) &&
				vertices_needs_upload(stored),
			)
			before := context_.device.stats
			rewritten := upload(t, gpu, context_, &vertices)
			testing.expect_value(t, buffer, rewritten)
			after := context_.device.stats
			testing.expect_value(t, after.vertex_update_bytes, before.vertex_update_bytes + 8)
			testing.expect_value(t, after.buffer_updates, before.buffer_updates + 1)
			testing.expect_value(t, after.num_vertex_buffers, before.num_vertex_buffers)
			testing.expect(t, stored_needs_upload(context_, &vertices, false))

			// An upload without an update writes nothing.
			_, _, err := draw_context_upload_vertices(context_, gpu, &vertices)
			testing.expect(t, err == nil, "uploads")
			testing.expect_value(t, context_.device.stats.buffer_updates, after.buffer_updates)
			testing.expect_value(t, vertices.count, 2)
		},
	)
}

// An upload after updates of dynamic vertices leaves their buffer holding the
// last update, writing only the bounding span of bytes that changed since it
// last wrote them in a single write; an update that changes none needs no upload.
@(test)
draw__context__tests__dynamic_vertices_write_only_what_changed :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	vertices := make([][4]u32, 2048)
	defer delete(vertices)
	typed := draw_context_add_dynamic_vertices(&context_, vertices)
	defer vertex_buffer_destroy(&typed)
	buffer := upload(t, &gpu.gpu, &context_, &typed)
	size := u64(slice.size(vertices))

	// The vertices each update changes, whether an upload follows it, and
	// the writes that upload makes: two updates combined into one span before
	// upload, a small middle span, and an unchanged update.
	Update :: struct {
		changed: []int,
		upload:  bool,
		writes:  u64,
	}
	updates := [4]Update{{{100, 1000}, false, 0}, {{100, 107, 300}, true, 1}, {{500, 505}, true, 1}, {{}, true, 0}}
	for update in updates {
		changed := update.changed
		for index in changed {
			vertices[index][index % 4] += 1
		}
		testing.expect(t, draw_context_update_vertices(&context_, &typed, vertices))
		if !update.upload {
			continue
		}
		testing.expect_value(t, stored_needs_upload(&context_, &typed, true), len(changed) != 0)
		before := context_.device.stats
		_, _, err := draw_context_upload_vertices(&context_, &gpu.gpu, &typed)
		testing.expect(t, err == nil, "uploads")
		after := &context_.device.stats
		written := after.vertex_update_bytes - before.vertex_update_bytes
		testing.expectf(t, written < size, "%v bytes written of %v for %v", written, size, changed)
		testing.expectf(t, after.buffer_updates - before.buffer_updates == update.writes, "%v", changed)
		testing.expectf(
			t,
			slice.equal(fake_gpu_buffer_bytes(&gpu, buffer), slice.reinterpret([]u8, vertices)),
			"%v",
			changed,
		)
	}

	// The last byte of vertices whose bytes end inside a 4-byte word.
	odd := make([][3]u8, 101)
	defer delete(odd)
	odd_typed := draw_context_add_dynamic_vertices(&context_, odd)
	defer vertex_buffer_destroy(&odd_typed)
	odd_buffer := upload(t, &gpu.gpu, &context_, &odd_typed)
	odd[100][2] = 1
	testing.expect(t, draw_context_update_vertices(&context_, &odd_typed, odd))
	_, _, err := draw_context_upload_vertices(&context_, &gpu.gpu, &odd_typed)
	testing.expect(t, err == nil, "uploads")
	bytes_ := slice.reinterpret([]u8, odd)
	written := fake_gpu_buffer_bytes(&gpu, odd_buffer)
	testing.expect(t, len(written) >= len(bytes_) && slice.equal(written[:len(bytes_)], bytes_))

	draw_context_tear_down(&context_, &gpu.gpu)
}

// After a submission that failed, which may have dropped the writes before
// it, the next upload of dynamic vertices writes all of them, though their
// update changes none.
@(test)
draw__context__tests__dynamic_vertices_write_all_again_after_a_failed_submission :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		vertices: [8][4]u32
		for &vertex in vertices {
			vertex = 1
		}
		typed := draw_context_add_dynamic_vertices(context_, vertices[:])
		defer vertex_buffer_destroy(&typed)
		_, _, err := draw_context_upload_vertices(context_, gpu, &typed)
		testing.expect(t, err == nil, "uploads")
		draw_context_write_dynamic_vertices_again(context_)
		testing.expect(t, draw_context_update_vertices(context_, &typed, vertices[:]))
		before := context_.device.stats.vertex_update_bytes
		_, _, err = draw_context_upload_vertices(context_, gpu, &typed)
		testing.expect(t, err == nil, "uploads")
		testing.expect_value(t, context_.device.stats.vertex_update_bytes - before, u64(size_of(vertices)))
	})
}

// A draw that binds vertices writes their update in its next upload, however
// soon after its last upload the update comes.
@(test)
draw__context__tests__a_draw_writes_an_update_of_the_vertices_it_binds :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			variant := mln_gfx.Projection_Variant.Mercator
			shader := draw_context_shader_key(context_, &programs_clipping_mask, Uniforms{}, variant)
			vertex :: proc(x: i16) -> Raster_Layout_Vertex {
				return {a1 = {x, x}, a2 = {0, 0}}
			}
			typed := draw_context_add_dynamic_vertices(
				context_,
				[]Raster_Layout_Vertex{vertex(0), vertex(1), vertex(2)},
			)
			defer vertex_buffer_destroy(&typed)
			stride := u32(size_of(Raster_Layout_Vertex))
			attrs := vertex_attribute_array_make()
			vertex_attribute_array_set(
				&attrs,
				"pos",
				shared_attribute_make(vertex_buffer_clone(&typed), .Short2, 0, stride),
			)
			geometry := Draw_Geometry {
				vertices     = attrs,
				vertex_count = 3,
				mode         = mln_gfx.DRAW_MODE_TRIANGLES,
				indexes      = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
				ranges       = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(0)}),
				instances    = nil,
			}
			mesh := objects_mesh_make(
				context_,
				shader,
				mln_gfx.COLOR_MODE_ALPHA_BLENDED,
				mln_gfx.CULL_FACE_MODE_DISABLED,
				geometry,
				Textures{},
			)
			defer objects_mesh_destroy(&mesh)
			objects_mesh_upload(&mesh, gpu, context_)
			uploaded := context_.device.stats.buffer_updates

			for x in i16(3) ..< 6 {
				testing.expect(
					t,
					draw_context_update_vertices(
						context_,
						&typed,
						[]Raster_Layout_Vertex{vertex(x), vertex(x), vertex(x)},
					),
				)
				objects_mesh_upload(&mesh, gpu, context_)
				testing.expectf(t, stored_needs_upload(context_, &typed, false), "%v", x)
				testing.expectf(t, context_.device.stats.buffer_updates == uploaded + u64(x) - 2, "%v", x)
			}
			// Without an update, an upload writes nothing.
			objects_mesh_upload(&mesh, gpu, context_)
			testing.expect_value(t, context_.device.stats.buffer_updates, uploaded + 3)
		},
	)
}

// A mesh whose buffers and textures did not change since its last upload skips
// its walk, and an update of anything it reads ends that: its dynamic indexes,
// the vertices of a frame that the GPU never got, and a texture's image.
@(test)
draw__context__tests__mesh_upload_still_writes_mutated_dynamic_buffers_and_textures :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			vertex :: proc(x: i16) -> Raster_Layout_Vertex {
				return {a1 = {x, x}, a2 = {0, 0}}
			}
			image :: proc() -> ^mln_style.Shared_Premultiplied_Image {
				pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
				return mln_style.shared_premultiplied_image_create(pixels)
			}
			// A triangle of `vertices` and `indexes`, which the mesh takes.
			triangle_mesh :: proc(
				context_: ^Draw_Context,
				vertices: Vertex_Buffer,
				indexes: Index_Buffer,
				textures: Textures,
			) -> Objects_Mesh {
				shader := draw_context_shader_key(context_, &programs_clipping_mask, Uniforms{}, .Mercator)
				attrs := vertex_attribute_array_make()
				stride := u32(size_of(Raster_Layout_Vertex))
				vertex_attribute_array_set(&attrs, "pos", shared_attribute_make(vertices, .Short2, 0, stride))
				return objects_mesh_make(
					context_,
					shader,
					mln_gfx.COLOR_MODE_ALPHA_BLENDED,
					mln_gfx.CULL_FACE_MODE_DISABLED,
					Draw_Geometry {
						vertices = attrs,
						vertex_count = 3,
						mode = mln_gfx.DRAW_MODE_TRIANGLES,
						indexes = indexes,
						ranges = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(0)}),
						instances = nil,
					},
					textures,
				)
			}
			corners := []Raster_Layout_Vertex{vertex(0), vertex(1), vertex(2)}
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}

			// Buffers that never change, and a texture.
			texture := resources_image_texture(&res, image(), mln_gfx.SAMPLER_STATE_DEFAULT)
			defer store_shared_destroy(&texture)
			textures: Textures
			textures[0] = store_shared_clone(&texture)
			static_mesh := triangle_mesh(
				context_,
				draw_context_add_vertices(context_, slice.clone_to_dynamic(corners)),
				draw_context_add_indexes(context_, indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2}))),
				textures,
			)
			defer objects_mesh_destroy(&static_mesh)

			// Vertices and indexes that change.
			indexes := draw_context_add_indexes(context_, indexes_dynamic([]u16{0, 1, 2}, 6))
			defer store_shared_destroy(&indexes)
			dynamic_mesh := triangle_mesh(
				context_,
				draw_context_add_dynamic_vertices(context_, corners),
				store_shared_clone(&indexes),
				Textures{},
			)
			defer objects_mesh_destroy(&dynamic_mesh)

			objects_mesh_upload(&static_mesh, gpu, context_)
			objects_mesh_upload(&dynamic_mesh, gpu, context_)
			stats := &context_.device.stats

			// New indexes go up with the next upload.
			testing.expect(t, draw_context_update_indexes(context_, &indexes, []u16{0, 2, 1}))
			buffer_updates := stats.buffer_updates
			objects_mesh_upload(&dynamic_mesh, gpu, context_)
			testing.expect_value(t, stats.buffer_updates, buffer_updates + 1)

			// The dynamic buffers of a frame that failed go up again.
			draw_context_write_dynamic_vertices_again(context_)
			buffer_updates = stats.buffer_updates
			objects_mesh_upload(&dynamic_mesh, gpu, context_)
			testing.expect(t, stats.buffer_updates > buffer_updates)

			// So does a new image of a texture whose mesh is otherwise static.
			resources_set_image(&res, &texture, image())
			texture_updates := stats.num_texture_updates
			objects_mesh_upload(&static_mesh, gpu, context_)
			testing.expect_value(t, stats.num_texture_updates, texture_updates + 1)

			// Without a change, an upload writes nothing.
			buffer_updates, texture_updates = stats.buffer_updates, stats.num_texture_updates
			objects_mesh_upload(&static_mesh, gpu, context_)
			objects_mesh_upload(&dynamic_mesh, gpu, context_)
			testing.expect_value(t, stats.buffer_updates, buffer_updates)
			testing.expect_value(t, stats.num_texture_updates, texture_updates)
		},
	)
}

// Draws of an image with the vertices of `pos`.
@(rodata)
textured_attributes := [?]mln_gfx.Attribute{{name = "pos", format = .Short2}}

@(rodata)
textured_textures := [?]mln_gfx.Program_Texture{{name = "image", stages = .Fragment}}

// Not written after start.
textured_program := mln_gfx.Program {
	name       = "TexturedBindTestProgram",
	projection = .None,
	attributes = textured_attributes[:],
	textures   = textured_textures[:],
	sources    = mln_gfx.SOURCES_NONE,
}

// A frame keeps the bindings of each of its meshes, also of more than it
// searches one by one, drops those of dropped meshes, and makes those of a mesh
// again when its texture takes another size or sampler.
@(test)
draw__context__tests__draw_buffers_caches_many_meshes_and_invalidates_on_texture_or_sampler_change :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			textured_mesh :: proc(
				context_: ^Draw_Context,
				vertices: ^Vertex_Buffer,
				texture: ^Texture,
			) -> Objects_Mesh {
				attributes := vertex_attribute_array_make()
				shared := shared_attribute_make(vertex_buffer_clone(vertices), .Short2, 0, 4)
				vertex_attribute_array_set(&attributes, "pos", shared)
				textures: Textures
				textures[0] = store_shared_clone(texture)
				return objects_mesh_make(
					context_,
					draw_context_shader_key(context_, &textured_program, {}, .Mercator),
					mln_gfx.COLOR_MODE_ALPHA_BLENDED,
					mln_gfx.CULL_FACE_MODE_DISABLED,
					Draw_Geometry {
						vertices = attributes,
						vertex_count = 3,
						mode = mln_gfx.DRAW_MODE_TRIANGLES,
						indexes = draw_context_add_indexes(
							context_,
							indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
						),
						ranges = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(0)}),
					},
					textures,
				)
			}
			// The bindings of `mesh`, which are made.
			bind :: proc(
				t: ^testing.T,
				buffers: ^Draw_Buffers,
				gpu: ^mln_gfx.Gpu,
				context_: ^Draw_Context,
				mesh: ^Objects_Mesh,
				loc := #caller_location,
			) -> mln_gfx.Bindings_Id {
				id, err := draw_buffers_bind(buffers, gpu, context_, mesh)
				testing.expectf(t, err == nil, "the bindings: %v", err, loc = loc)
				return id
			}

			vertices := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{0, 0}, {1, 0}, {0, 1}}))
			defer vertex_buffer_destroy(&vertices)
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			texels: [64]u8
			texture := resources_texture(&res, .Rgba8_Unorm, mln_gfx.SAMPLER_STATE_DEFAULT)
			defer store_shared_destroy(&texture)
			testing.expect(t, resources_write_texture(&res, &texture, texels[:16], {2, 2}) == nil)

			buffers := draw_buffers_default()
			defer draw_buffers_destroy(&buffers)
			meshes := make([dynamic]Objects_Mesh)
			defer support.destroy_list(&meshes, objects_mesh_destroy)
			for _ in 0 ..< 24 {
				append(&meshes, textured_mesh(context_, &vertices, &texture))
			}
			first := bind(t, &buffers, gpu, context_, &meshes[0])
			for &mesh in meshes[1:] {
				bind(t, &buffers, gpu, context_, &mesh)
			}
			testing.expect_value(t, draw_buffers_bound_meshes(&buffers), 24)
			testing.expect_value(t, bind(t, &buffers, gpu, context_, &meshes[0]), first)

			linear := mln_gfx.SAMPLER_STATE_DEFAULT
			linear.filter = .Linear
			resources_set_sampler(&res, &texture, linear)
			resampled := bind(t, &buffers, gpu, context_, &meshes[0])
			testing.expect(t, resampled != first, "the sampler")

			testing.expect(t, resources_write_texture(&res, &texture, texels[:], {4, 4}) == nil)
			resized := bind(t, &buffers, gpu, context_, &meshes[0])
			testing.expect(t, resized != resampled, "the size")

			for _ in 0 ..< 12 {
				dropped := pop(&meshes)
				objects_mesh_destroy(&dropped)
			}
			draw_buffers_sweep(&buffers)
			testing.expect_value(t, draw_buffers_bound_meshes(&buffers), 12)
			testing.expect_value(t, bind(t, &buffers, gpu, context_, &meshes[0]), resized)
		},
	)
}

// What draws share stays in the context's stores while a handle to it lasts,
// and goes once the last one drops and the context destroys what the
// renderer released.
@(test)
draw__context__tests__store_entries_last_as_long_as_their_handles :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		vertices := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{1, 2}}))
		held := vertex_buffer_clone(&vertices)
		texture := draw_context_add_texture(context_, TEXTURE2_D_DEFAULT)
		draw_texture := store_shared_clone(&texture)
		vertex_buffer_destroy(&vertices)
		store_shared_destroy(&texture)
		draw_context_destroy_released(context_, gpu)
		testing.expect(t, draw_context_vertices(context_, &held) != nil)
		testing.expect(t, draw_context_texture(context_, &draw_texture) != nil)

		key := vertex_buffer_key(&held)
		vertex_buffer_destroy(&held)
		store_shared_destroy(&draw_texture)
		draw_context_destroy_released(context_, gpu)
		testing.expect(t, !draw_context_has_vertices(context_, key))
	})
}

// A storage buffer outgrown one block at a time doubles each time it is
// replaced, so 64 blocks replace it 6 times, not 63.
@(test)
draw__context__tests__an_outgrown_storage_buffer_at_least_doubles :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		block := 64
		slot: Maybe(Buffer)
		defer if buffer, ok := &slot.?; ok {
			buffer_destroy(buffer)
		}
		replaced := 0
		for blocks in 1 ..= 64 {
			data := make([]u8, blocks * block)
			defer delete(data)
			if resources_device_write_uniforms(&context_.device, gpu, &slot, data, true) {
				replaced += 1
			}
		}
		testing.expect_value(t, replaced, 6)
		buffer, ok := &slot.?
		testing.expect(t, ok && buffer.size == 64 * block)
	})
}

// Stored indexes free their CPU copy once uploaded, preserve their count,
// and share the GPU buffer across subsequent draws.
@(test)
draw__context__tests__stored_indexes_free_their_data_and_keep_their_count_once_uploaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		indexes := draw_context_add_indexes(context_, indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2, 2, 1, 3})))
		first := Draw_Indexes(store_shared_clone(&indexes))
		defer draw_indexes_destroy(&first)
		testing.expect(t, draw_indexes_upload(&first, gpu, context_) == nil, "uploads")
		buffer, made := draw_indexes_buffer(&first, context_)
		testing.expect(t, made, "a buffer")
		testing.expect(t, !draw_indexes_has_data(&first, context_))
		testing.expect_value(t, draw_indexes_len(&first, context_), 6)

		second := Draw_Indexes(indexes)
		defer draw_indexes_destroy(&second)
		testing.expect(t, draw_indexes_upload(&second, gpu, context_) == nil, "reuses uploaded buffer")
		reused, reused_ok := draw_indexes_buffer(&second, context_)
		testing.expect(t, reused_ok && reused == buffer)
		testing.expect(t, !draw_indexes_has_data(&second, context_))
		testing.expect_value(t, draw_indexes_len(&second, context_), 6)
	})
}

// Dynamic indexes update in place within their initial capacity without
// replacing their GPU buffer, skip unchanged writes, reject static or
// over-capacity updates, and rewrite after a failed submission.
@(test)
draw__context__tests__dynamic_indexes_update_in_place_within_capacity :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	stats := &context_.device.stats

	static_ := draw_context_add_indexes(&context_, indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})))
	defer store_shared_destroy(&static_)
	testing.expect(t, !draw_context_update_indexes(&context_, &static_, {0, 1, 2}))

	dynamic_ := draw_context_add_indexes(&context_, indexes_dynamic({0, 1, 2}, 6))
	defer store_shared_destroy(&dynamic_)
	draw := Draw_Indexes(store_shared_clone(&dynamic_))
	defer draw_indexes_destroy(&draw)
	testing.expect(t, draw_indexes_upload(&draw, &gpu.gpu, &context_) == nil, "uploads initial dynamic indexes")
	buffer, made := draw_indexes_buffer(&draw, &context_)
	testing.expect(t, made, "a buffer")
	testing.expect_value(t, draw_indexes_len(&draw, &context_), 3)
	bytes_ := fake_gpu_buffer_bytes(&gpu, buffer)
	testing.expect_value(t, len(bytes_), 12)
	testing.expect(t, slice.equal(slice.reinterpret([]u16, bytes_)[:3], []u16{0, 1, 2}))

	testing.expect(t, !draw_context_update_indexes(&context_, &dynamic_, {0, 1, 2, 3, 4, 5, 6}), "over capacity")

	// Updating within capacity rewrites the same GPU buffer in place.
	before := stats.buffer_updates
	testing.expect(t, draw_context_update_indexes(&context_, &dynamic_, {0, 1, 2, 2, 1, 3}))
	testing.expect(t, draw_indexes_upload(&draw, &gpu.gpu, &context_) == nil, "updates in place")
	updated, still_made := draw_indexes_buffer(&draw, &context_)
	testing.expect(t, still_made && updated == buffer)
	testing.expect_value(t, draw_indexes_len(&draw, &context_), 6)
	testing.expect_value(t, stats.buffer_updates, before + 1)
	bytes_ = fake_gpu_buffer_bytes(&gpu, buffer)
	testing.expect(t, slice.equal(slice.reinterpret([]u16, bytes_), []u16{0, 1, 2, 2, 1, 3}))

	// An identical update performs no GPU write.
	testing.expect(t, draw_context_update_indexes(&context_, &dynamic_, {0, 1, 2, 2, 1, 3}))
	testing.expect(t, draw_indexes_upload(&draw, &gpu.gpu, &context_) == nil, "skips unchanged update")
	testing.expect_value(t, stats.buffer_updates, before + 1)

	// After a failed submission, the next upload rewrites the buffer even
	// without a new update.
	draw_context_write_dynamic_vertices_again(&context_)
	testing.expect(t, draw_indexes_upload(&draw, &gpu.gpu, &context_) == nil, "rewrites after failed submission")
	testing.expect_value(t, stats.buffer_updates, before + 2)
}

pulled_program := mln_gfx.Program {
	name                = "PulledTestProgram",
	buffers             = []mln_gfx.Program_Buffer{mln_gfx.program_buffer_vertices("wallVertices", 0, .Uint)},
	paint_params        = nil,
	projection          = .None,
	clip_layer_depth    = false,
	attributes          = nil,
	instance_attributes = nil,
	textures            = nil,
	properties          = nil,
	defines             = nil,
	sources             = mln_gfx.SOURCES_NONE,
}

// A draw binds the buffer of the vertices it reads as a storage buffer,
// writes dynamic updates to the same buffer, and clears the binding when unset.
@(test)
draw__context__tests__a_draw_binds_the_vertices_it_reads_as_a_storage_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			id, id_ok := mln_gfx.program_vertices_binding(&pulled_program, "wallVertices")
			testing.expect(t, id_ok)
			variant := mln_gfx.Projection_Variant.Mercator
			shader := draw_context_shader_key(context_, &pulled_program, Uniforms{}, variant)
			vertices := draw_context_add_dynamic_vertices(context_, [][2]u32{{0, 0}, {1, 1}})
			defer vertex_buffer_destroy(&vertices)
			geometry := Draw_Geometry {
				vertices     = vertex_attribute_array_make(),
				vertex_count = 4,
				mode         = mln_gfx.DRAW_MODE_TRIANGLES,
				indexes      = indexes_make(slice.clone_to_dynamic([]u16{0, 2, 1, 1, 2, 3})),
				ranges       = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(0)}),
				instances    = nil,
			}
			mesh := objects_mesh_make(
				context_,
				shader,
				mln_gfx.COLOR_MODE_ALPHA_BLENDED,
				mln_gfx.CULL_FACE_MODE_BACK_CCW,
				geometry,
				Textures{},
			)
			defer objects_mesh_destroy(&mesh)
			{
				res := Resources {
					gpu      = gpu,
					context_ = context_,
				}
				objects_mesh_read_as_storage(&mesh, &res, id, vertex_buffer_clone(&vertices))
			}
			testing.expect(
				t,
				testkit.maybe(objects_mesh_storage_buffer(&mesh, context_, id)) == nil,
				"bound before the upload",
			)

			objects_mesh_upload(&mesh, gpu, context_)
			buffer, ok, err := draw_context_upload_vertices(context_, gpu, &vertices)
			testing.expect(t, err == nil, "uploads")
			bound, bound_ok := objects_mesh_storage_buffer(&mesh, context_, id)
			testing.expect(t, ok && bound_ok && bound == buffer)
			uploaded := context_.device.stats.buffer_updates

			// An update goes to the same buffer.
			testing.expect(t, draw_context_update_vertices(context_, &vertices, [][2]u32{{2, 2}, {3, 3}}))
			objects_mesh_upload(&mesh, gpu, context_)
			testing.expect_value(t, context_.device.stats.buffer_updates, uploaded + 1)
			bound, bound_ok = objects_mesh_storage_buffer(&mesh, context_, id)
			testing.expect(t, bound_ok && bound == buffer)

			{
				res := Resources {
					gpu      = gpu,
					context_ = context_,
				}
				objects_mesh_read_as_storage(&mesh, &res, id, nil)
			}
			objects_mesh_upload(&mesh, gpu, context_)
			testing.expect(t, testkit.maybe(objects_mesh_storage_buffer(&mesh, context_, id)) == nil)
		},
	)
}

// A texture goes to the release queue once, when its owner or the last of its
// shared handles drops it, and leaves the stats, where they count it, when the
// context destroys it.
@(test)
port__draw__context__a_gpu_texture_goes_to_the_release_queue_when_it_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		device := &context_.device
		desc := mln_gfx.Texture_Desc {
			label = "texture",
			size = {2, 2},
			format = .Rgba8_Unorm,
			usage = {sampled = true},
			sample_count = 1,
		}
		owned, err := resources_device_texture(device, gpu, &desc, 16)
		testing.expect(t, err == nil, "a texture")
		attachment: Gpu_Texture
		attachment, err = resources_device_attachment(device, gpu, "depth", {2, 2}, .Depth32_Float)
		testing.expect(t, err == nil, "an attachment")
		testing.expect_value(t, device.stats.num_active_textures, 1)
		testing.expect_value(t, device.stats.mem_textures, 16)
		gpu_texture_destroy(&attachment)
		gpu_texture_destroy(&owned)
		gpu_texture_destroy(&owned)
		draw_context_destroy_released(context_, gpu)
		testing.expect_value(t, device.stats.num_active_textures, 0)
		testing.expect_value(t, device.stats.mem_textures, 0)

		owned, err = resources_device_texture(device, gpu, &desc, 16)
		testing.expect(t, err == nil, "a texture")
		shared: Shared_Gpu_Texture = support.arc_create(owned, gpu_texture_destroy)
		held := support.arc_clone(shared)
		support.arc_release(shared)
		draw_context_destroy_released(context_, gpu)
		testing.expect_value(t, device.stats.num_active_textures, 1)
		support.arc_release(held)
		draw_context_destroy_released(context_, gpu)
		testing.expect_value(t, device.stats.num_active_textures, 0)
	})
}

// The context builds each shader and pipeline once. One that the backend
// refuses fails without another build until `draw_context_forget_failed_builds`,
// and one that ran out of memory builds again.
@(test)
port__draw__context__builds_are_kept_and_refusals_remembered :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fake := container_of(gpu, Fake_Gpu, "gpu")
			flat := draw_context_shader_key(context_, &programs_clipping_mask, Uniforms{}, .Mercator)
			defer mln_gfx.shader_key_destroy(&flat)
			globe := draw_context_shader_key(context_, &programs_clipping_mask, Uniforms{}, .Globe)
			defer mln_gfx.shader_key_destroy(&globe)
			keys := [2]mln_gfx.Shader_Key{mln_gfx.shader_key_clone(&flat), mln_gfx.shader_key_clone(&flat)}
			jobs := make([dynamic]mln_gfx.Compile_Job)
			defer delete(jobs)
			draw_context_prepare_shaders(context_, gpu, keys[:], &jobs)
			run_compile_jobs(&jobs)
			testing.expect_value(t, len(fake.shader_calls), 1)

			shader, err := draw_context_shader(context_, gpu, &flat)
			testing.expectf(t, err == nil, "a shader: %v", err)
			again, again_err := draw_context_shader(context_, gpu, &flat)
			testing.expect(t, again_err == nil && again == shader)
			testing.expect_value(t, fake.shaders_made, 1)

			fake_gpu_fail_builds(fake, .Shaders, mln_gfx.Gpu_Error_Invalid("refused"))
			calls := len(fake.shader_calls)
			for _ in 0 ..< 2 {
				_, err = draw_context_shader(context_, gpu, &globe)
				testing.expect(t, err == mln_gfx.Gpu_Error(mln_gfx.Gpu_Error_Invalid("refused")))
			}
			testing.expect_value(t, len(fake.shader_calls), calls + 1)
			// Neither one made nor one refused is prepared.
			keys = {mln_gfx.shader_key_clone(&flat), mln_gfx.shader_key_clone(&globe)}
			draw_context_prepare_shaders(context_, gpu, keys[:], &jobs)
			run_compile_jobs(&jobs)
			testing.expect_value(t, len(fake.shader_calls), calls + 1)
			draw_context_forget_failed_builds(context_)
			fake_gpu_fail_builds(fake, .Shaders, mln_gfx.Gpu_Error_Out_Of_Memory("full"))
			for _ in 0 ..< 2 {
				_, err = draw_context_shader(context_, gpu, &globe)
				testing.expect(t, err == mln_gfx.Gpu_Error(mln_gfx.Gpu_Error_Out_Of_Memory("full")))
			}
			testing.expect_value(t, len(fake.shader_calls), calls + 3)

			key := mln_gfx.pipeline_desc_to_key({shader = shader, targets = {color = .Rgba8_Unorm, sample_count = 1}})
			defer mln_gfx.pipeline_key_destroy(&key)
			// Prepares the pipeline of `key` and runs its job, if any, counted in
			// `ran`.
			prepare :: proc(
				context_: ^Draw_Context,
				gpu: ^mln_gfx.Gpu,
				key: ^mln_gfx.Pipeline_Key,
				ran: ^int,
			) -> Maybe(mln_gfx.Pipeline_Id) {
				jobs := make([dynamic]mln_gfx.Compile_Job)
				defer delete(jobs)
				pipeline := testkit.maybe(
					draw_context_prepare_pipeline(context_, gpu, mln_gfx.pipeline_key_clone(key), &jobs),
				)
				ran^ += len(jobs)
				run_compile_jobs(&jobs)
				return pipeline
			}
			ran := 0
			for _ in 0 ..< 2 {
				testing.expect(t, prepare(context_, gpu, &key, &ran) == nil)
			}
			testing.expect_value(t, ran, 1)
			// The draw that ran out of memory took what the work made.
			fake_gpu_fail_builds(fake, .Pipelines, mln_gfx.Gpu_Error_Out_Of_Memory("full"))
			_, err = draw_context_pipeline(context_, gpu, &key)
			testing.expect(t, err == mln_gfx.Gpu_Error(mln_gfx.Gpu_Error_Out_Of_Memory("full")))

			testing.expect(t, prepare(context_, gpu, &key, &ran) == nil)
			testing.expect_value(t, ran, 2)
			fake_gpu_fail_builds(fake, .Pipelines, mln_gfx.Gpu_Error_Invalid("refused"))
			calls = len(fake.shader_calls)
			for _ in 0 ..< 2 {
				_, err = draw_context_pipeline(context_, gpu, &key)
				testing.expect(t, err == mln_gfx.Gpu_Error(mln_gfx.Gpu_Error_Invalid("refused")))
			}
			testing.expect_value(t, len(fake.shader_calls), calls + 1)
			testing.expect(t, prepare(context_, gpu, &key, &ran) == nil)
			testing.expect_value(t, ran, 2)
			draw_context_forget_failed_builds(context_)
			fake_gpu_fail_builds(fake, .Shaders, mln_gfx.Gpu_Error_Invalid("refused"))
			pipeline, pipeline_err := draw_context_pipeline(context_, gpu, &key)
			testing.expectf(t, pipeline_err == nil, "a pipeline: %v", pipeline_err)
			kept, was_kept := prepare(context_, gpu, &key, &ran).?
			testing.expect(t, was_kept && kept == pipeline)
			testing.expect_value(t, ran, 2)

			// A release forgets what was prepared and refused with what was made.
			_, err = draw_context_shader(context_, gpu, &globe)
			testing.expect(t, err == mln_gfx.Gpu_Error(mln_gfx.Gpu_Error_Invalid("refused")))
			draw_context_release_shaders(context_)
			draw_context_destroy_released(context_, gpu)
			testing.expect_value(t, fake_gpu_live(fake), 0)
			for round in 1 ..= 2 {
				calls = len(fake.shader_calls)
				keys = {mln_gfx.shader_key_clone(&flat), mln_gfx.shader_key_clone(&globe)}
				draw_context_prepare_shaders(context_, gpu, keys[:], &jobs)
				run_compile_jobs(&jobs)
				testing.expect_value(t, len(fake.shader_calls), calls + 2)
				testing.expect(t, prepare(context_, gpu, &key, &ran) == nil)
				testing.expect_value(t, ran, 2 + round)
				draw_context_release_shaders(context_)
			}
		},
	)
}

// The buffer of default values of a format serves draws of as many vertices
// or fewer, and at least doubles to grow; its holders keep the one
// it replaces.
@(test)
port__draw__context__default_vertex_buffers_grow_geometrically :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		fake := container_of(gpu, Fake_Gpu, "gpu")
		three, err := draw_context_default_vertex_buffer(context_, gpu, .Float2, 3)
		defer support.arc_release(three)
		testing.expect(t, err == nil, "a buffer")
		ones := [6]f32{1, 1, 1, 1, 1, 1}
		testing.expect(t, slice.equal(fake_gpu_buffer_bytes(fake, three.id), slice.reinterpret([]u8, ones[:])))
		two, two_err := draw_context_default_vertex_buffer(context_, gpu, .Float2, 2)
		defer support.arc_release(two)
		testing.expect(t, two_err == nil && two == three)
		same, same_err := draw_context_default_vertex_buffer(context_, gpu, .Float2, 3)
		defer support.arc_release(same)
		testing.expect(t, same_err == nil && same == three, "as many as it covers")
		four, four_err := draw_context_default_vertex_buffer(context_, gpu, .Float2, 4)
		defer support.arc_release(four)
		testing.expect(t, four_err == nil && four != three)
		testing.expect_value(t, four.size, 6 * size_of([2]f32))
		zeros, zeros_err := draw_context_default_vertex_buffer(context_, gpu, .Short2, 0)
		defer support.arc_release(zeros)
		testing.expect(t, zeros_err == nil, "a buffer")
		testing.expect(t, slice.equal(fake_gpu_buffer_bytes(fake, zeros.id), []u8{0, 0, 0, 0}))
		testing.expect_value(t, zeros.size, 4)
		for format in ([2]mln_gfx.Attribute_Data_Type{.Float4, .Float}) {
			one, one_err := draw_context_default_vertex_buffer(context_, gpu, format, 1)
			testing.expect(t, one_err == nil, "a buffer")
			held := slice.reinterpret([]f32, fake_gpu_buffer_bytes(fake, one.id))
			testing.expect(t, slice.equal(held, []f32{1, 1, 1, 1} if format == .Float4 else []f32{0}))
			support.arc_release(one)
		}
		for format in ([2]mln_gfx.Attribute_Data_Type{.Float4, .Float}) {
			support.arc_release(context_.default_vertex_buffers[format].buffer)
			delete_key(&context_.default_vertex_buffers, format)
		}
		draw_context_destroy_released(context_, gpu)
		testing.expect_value(t, fake_gpu_live(fake), 3)
	})
}

// Adds a dynamic style image of `size` to `images`.
add_dynamic_image :: proc(t: ^testing.T, images: ^Image_Store, name: string, size: mln_style.Size) {
	image, err := mln_style.style_image_make(strings.clone(name), size, 1, false, {}, {}, nil, nil, nil)
	testing.expectf(t, err == nil, "an image: %v", err)
	image_store_add_image(images, support.arc_create(image, mln_style.style_image_destroy))
}

// Publishes `frame`, which it takes over, as the frame of `name`.
publish :: proc(images: ^Image_Store, name: string, frame: Image_Frame) {
	frames := make(Image_Frames)
	frames[strings.clone(name)] = shared_image_frame_create(frame)
	shared := shared_image_frames_create(frames)
	image_store_set_frames(images, shared)
	support.arc_release(shared)
}

// A style image's texture is shared while a plugin holds it, takes each new
// frame once, refuses the plugin's own writes, and goes with its last handle or
// its registration.
@(test)
port__draw__context__style_textures_follow_their_images_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			images := image_store_default()
			defer image_store_destroy(&images)
			size := mln_style.Size{2, 100}
			add_dynamic_image(t, &images, "dynamic", size)
			_, unknown := draw_context_style_image_texture(context_, gpu, &images, "unknown")
			testing.expect(t, !unknown)

			texture, ok := draw_context_style_image_texture(context_, gpu, &images, "dynamic")
			testing.expect(t, ok, "a texture")
			stats := &context_.device.stats
			// Cleared in bands of 64 rows.
			testing.expect_value(t, stats.num_texture_updates, 2)
			testing.expect_value(t, stats.texture_update_bytes, 2 * 100 * 4)
			same, same_ok := draw_context_style_image_texture(context_, gpu, &images, "dynamic")
			testing.expect(t, same_ok && store_shared_equal(&same, &texture))
			store_shared_destroy(&same)
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			texels: [4]u8
			testing.expect(t, resources_write_texture_region(&res, &texture, texels[:], 0, 0, {1, 1}) != nil)
			testing.expect(t, resources_write_texture(&res, &texture, texels[:], {1, 1}) != nil)

			testing.expect(t, !draw_context_refresh_style_textures(context_, gpu, &images))
			publish(&images, "dynamic", Image_Frame(mln_style.bitmap_image_make(mln_style.Premultiplied, size)))
			testing.expect(t, draw_context_refresh_style_textures(context_, gpu, &images))
			testing.expect(t, !draw_context_refresh_style_textures(context_, gpu, &images))
			testing.expect_value(t, stats.num_texture_updates, 3)

			// A frame on the GPU, whose first copy fails and is tried again.
			source := mln_gfx.gpu_image_create(int(1))
			publish(&images, "dynamic", Image_Frame_Texture{source = source, region = {size = {2, 100}}})
			container_of(gpu, Fake_Gpu, "gpu").next_texture_write_error = mln_gfx.Gpu_Error_Invalid("copy")
			testing.expect(t, !draw_context_refresh_style_textures(context_, gpu, &images))
			testing.expect(t, draw_context_refresh_style_textures(context_, gpu, &images))
			testing.expect_value(t, stats.num_texture_updates, 3)

			// Another registration of the name has a texture of its own, also
			// while the first's is held, and the refresh lets go of the first's.
			image_store_clear(&images)
			add_dynamic_image(t, &images, "dynamic", size)
			second, second_ok := draw_context_style_image_texture(context_, gpu, &images, "dynamic")
			testing.expect(t, second_ok && !store_shared_equal(&second, &texture))
			again, again_ok := draw_context_style_image_texture(context_, gpu, &images, "dynamic")
			testing.expect(t, again_ok && store_shared_equal(&again, &second))
			store_shared_destroy(&again)
			testing.expect_value(t, len(context_.style_textures), 1)
			image_store_clear(&images)
			add_dynamic_image(t, &images, "dynamic", size)
			testing.expect(t, !draw_context_refresh_style_textures(context_, gpu, &images))
			testing.expect_value(t, len(context_.style_textures), 0)
			store_shared_destroy(&second)
			image_store_clear(&images)
			testing.expect(t, !draw_context_refresh_style_textures(context_, gpu, &images))
			testing.expect_value(t, len(context_.style_textures), 0)
			add_dynamic_image(t, &images, "dynamic", size)
			other, other_ok := draw_context_style_image_texture(context_, gpu, &images, "dynamic")
			testing.expect(t, other_ok && !store_shared_equal(&other, &texture))
			store_shared_destroy(&texture)
			store_shared_destroy(&other)
			testing.expect(t, !draw_context_refresh_style_textures(context_, gpu, &images))
			testing.expect_value(t, len(context_.style_textures), 0)

			// A texture that can't be filled isn't handed out.
			image_store_clear_frames(&images)
			container_of(gpu, Fake_Gpu, "gpu").next_texture_write_error = mln_gfx.Gpu_Error_Invalid("write")
			_, filled := draw_context_style_image_texture(context_, gpu, &images, "dynamic")
			testing.expect(t, !filled)
		},
	)
}

// An image texture uploads its image once, with its mips, and binds the
// context's one sampler of its state.
@(test)
port__draw__context__image_textures_upload_once_with_their_mips :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		fake := container_of(gpu, Fake_Gpu, "gpu")
		shared_image :: proc() -> ^mln_style.Shared_Premultiplied_Image {
			pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
			return mln_style.shared_premultiplied_image_create(pixels)
		}
		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		texture := resources_mipmapped_image_texture(&res, shared_image(), mln_gfx.SAMPLER_STATE_DEFAULT)
		defer store_shared_destroy(&texture)
		resources_set_image(&res, &texture, shared_image())
		testing.expect_value(t, resources_texture_size(&res, &texture), mln_gfx.Size{2, 2})
		id, sampler_id, err := draw_context_texture_binding(context_, gpu, &texture, nil)
		testing.expectf(t, err == nil, "a binding: %v", err)
		generations, has_mips := fake_gpu_mip_generations(fake, id)
		testing.expect(t, has_mips && generations == 1)
		testing.expect_value(t, context_.device.stats.mem_textures, 21)

		linear_state := mln_gfx.SAMPLER_STATE_DEFAULT
		linear_state.filter = .Linear
		linear_texture := resources_image_texture(&res, shared_image(), linear_state)
		testing.expect(t, draw_context_texture(context_, &linear_texture).sampler == linear_state)
		store_shared_destroy(&linear_texture)

		state := mln_gfx.SAMPLER_STATE_DEFAULT
		again, own_sampler, again_err := draw_context_texture_binding(context_, gpu, &texture, state)
		testing.expect(t, again_err == nil && again == id && own_sampler == sampler_id)
		testing.expect_value(t, context_.device.stats.num_texture_updates, 1)

		sampler := state
		sampler.filter = .Linear
		resources_set_sampler(&res, &texture, sampler)
		_, linear, linear_err := draw_context_texture_binding(context_, gpu, &texture, nil)
		testing.expect(t, linear_err == nil && linear != sampler_id)
	})
}

// A target holds what the frame draws into it from its declaration on, and
// after the frame only if it drew and the GPU took it, until it changes size.
@(test)
port__draw__target__holds_what_a_submitted_frame_drew :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		clear_ := mln_gfx.Rgba{0, 0, 0, 1}
		target := resources_target(&res, {4, 4}, .Unsigned_Byte, clear_)
		defer target_destroy(&target)
		testing.expect(t, !target_holds(&target, &res))
		for submitted in ([2]bool{false, true}) {
			draw_context_declare_target(context_, &target)
			testing.expect(t, target_holds(&target, &res))
			draw_context_target(context_, &target).drawn = true
			draw_context_end_targets(context_, submitted)
			testing.expect_value(t, target_holds(&target, &res), submitted)
			testing.expect(t, !draw_context_target(context_, &target).drawn, "drawn is of one frame")
		}
		draw_context_declare_target(context_, &target)
		draw_context_end_targets(context_, true)
		testing.expect(t, !target_holds(&target, &res), "not drawn")

		attachment, format, size, err := target_color_attachment(&target, gpu, context_)
		testing.expectf(t, err == nil, "an attachment: %v", err)
		testing.expect_value(t, format, mln_gfx.Texture_Format.Rgba8_Unorm)
		testing.expect_value(t, size, mln_gfx.Size{4, 4})
		cleared, clears := attachment.load.(mln_gfx.Rgba)
		testing.expect(t, clears && cleared == clear_)

		draw_context_declare_target(context_, &target)
		target_set_size(&target, &res, {4, 4})
		testing.expect(t, target_holds(&target, &res))
		target_set_size(&target, &res, {8, 4})
		testing.expect(t, !target_holds(&target, &res))
		testing.expect_value(t, resources_texture_size(&res, &target.texture), mln_gfx.Size{8, 4})
		attachment, format, size, err = target_color_attachment(&target, gpu, context_)
		testing.expect(t, err == nil && size == {8, 4})
		testing.expect(t, attachment.load == mln_gfx.Load_Op(mln_gfx.Rgba)(clear_), "the same clear color")
		info := mln_gfx.slot_map_get(&container_of(gpu, Fake_Gpu, "gpu").textures, attachment.texture)
		testing.expect(t, info != nil && info.usage == {sampled = true, render_target = true, copy_src = true})
	})
}

// The quads' indexes stay one entry of the store while a draw holds them, whose
// buffer is destroyed in the call that takes the entry out.
@(test)
port__draw__context__a_release_that_releases_more_goes_in_one_call :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fake := container_of(gpu, Fake_Gpu, "gpu")
			first := draw_context_quad_indexes(context_)
			second := draw_context_quad_indexes(context_)
			testing.expect(t, store_shared_equal(&first, &second))
			testing.expect_value(t, draw_context_indexes(context_, &first).len, 16383 * 6)
			testing.expect(t, draw_context_upload_indexes(context_, gpu, &first) == nil, "uploads")
			testing.expect_value(t, context_.device.stats.num_index_buffers, 1)
			testing.expect_value(t, fake_gpu_live(fake), 1)
			store_shared_destroy(&first)
			draw_context_destroy_released(context_, gpu)
			testing.expect_value(t, fake_gpu_live(fake), 1)
			// Taking out the entry drops its buffer, which goes to the queue.
			store_shared_destroy(&second)
			draw_context_destroy_released(context_, gpu)
			testing.expect_value(t, fake_gpu_live(fake), 0)
			testing.expect_value(t, context_.device.stats.num_index_buffers, 0)
			again := draw_context_quad_indexes(context_)
			testing.expect(t, !indexes_is_uploaded(draw_context_indexes(context_, &again)))
			store_shared_destroy(&again)
		},
	)
}

// Whether the CPU copy of `indexes` went to a buffer.
indexes_is_uploaded :: proc(indexes: ^Indexes) -> bool {
	return !indexes_has_data(indexes)
}

// A render target's half floats are bytes where the device can't draw into
// them, and only they.
@(test)
port__draw__context__render_targets_fall_back_from_half_floats :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		Kind :: mln_gfx.Texture_Channel_Data_Type
		testing.expect_value(t, draw_context_render_target_type(context_, .Half_Float), Kind.Half_Float)
		testing.expect_value(t, draw_context_render_target_type(context_, .Unsigned_Byte), Kind.Unsigned_Byte)
		context_.caps.half_float_render_targets = false
		testing.expect_value(t, draw_context_render_target_type(context_, .Half_Float), Kind.Unsigned_Byte)
		testing.expect_value(t, draw_context_render_target_type(context_, .Float), Kind.Float)
		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		target := resources_target(&res, {4, 4}, .Half_Float, {})
		defer target_destroy(&target)
		_, format, _, err := target_color_attachment(&target, gpu, context_)
		testing.expect(t, err == nil && format == .Rgba8_Unorm)
		testing.expect(t, draw_context_texture(context_, &target.texture).sampler.filter == .Linear)
	})
}

// The value of the field `name` of `event`, nil without one.
field_of :: proc(event: support.Event, name: string) -> support.Field_Value {
	for field in event.fields {
		if field.name == name {
			return field.value
		}
	}
	return nil
}

// The context logs a shader that no layer prepared, with its defines, but
// neither a prepared one nor one of a backend that prepares none; each failure
// of the frame; and a drop without its tear-down.
@(test)
port__draw__context__logs_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	capture := support.capture_make()
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	context.logger = support.subscriber_logger(&subscriber)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	{
		context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
		defer draw_context_destroy(&context_)
		stands := draw_context_shader_key(&context_, &programs_clipping_mask, Uniforms{}, .Globe)
		defer mln_gfx.shader_key_destroy(&stands)
		_, err := draw_context_shader(&context_, &gpu.gpu, &stands)
		testing.expect(t, err == nil)
		testing.expect_value(t, len(capture.events), 1)
		if len(capture.events) == 1 {
			event := capture.events[0]
			testing.expect_value(t, event.level, support.Level.Debug)
			testing.expect_value(t, event.target, LOG_TARGET_RENDER)
			testing.expect_value(t, event.message, "A draw compiles a shader that no layer prepared")
			testing.expect_value(t, field_of(event, "program"), support.Str(programs_clipping_mask.name))
			testing.expect_value(t, field_of(event, "defines"), string(`[("PROJECTION_GLOBE", "")]`))
		}
		// Kept: a second use logs nothing.
		_, err = draw_context_shader(&context_, &gpu.gpu, &stands)
		testing.expect(t, err == nil)
		draw_context_release_shaders(&context_)
		keys := [1]mln_gfx.Shader_Key{mln_gfx.shader_key_clone(&stands)}
		jobs := make([dynamic]mln_gfx.Compile_Job)
		defer delete(jobs)
		draw_context_prepare_shaders(&context_, &gpu.gpu, keys[:], &jobs)
		run_compile_jobs(&jobs)
		_, err = draw_context_shader(&context_, &gpu.gpu, &stands)
		testing.expect(t, err == nil)
		draw_context_release_shaders(&context_)
		fake_gpu_prepare_no_shaders(&gpu)
		_, err = draw_context_shader(&context_, &gpu.gpu, &stands)
		testing.expect(t, err == nil)
		testing.expect_value(t, len(capture.events), 1)

		draw_context_fail(&context_, "first")
		draw_context_fail(&context_, "second")
		testing.expect_value(t, len(capture.events), 3)
		for name, i in ([2]string{"first", "second"}) {
			event := capture.events[1 + i]
			testing.expect_value(t, event.level, support.Level.Error)
			testing.expect_value(t, event.message, "A GPU operation of the frame failed")
			testing.expect_value(t, field_of(event, "error"), support.Str(name))
		}
		device := &context_.device
		testing.expect(t, resources_device_failed(device))
		testing.expect_value(t, resources_device_take_failure(device), "first")
		testing.expect(t, !resources_device_failed(device) && resources_device_take_failure(device) == nil)
	}
	testing.expect_value(t, len(capture.events), 4)
	testing.expect_value(t, capture.events[3].level, support.Level.Warn)
	testing.expect_value(
		t,
		capture.events[3].message,
		"A renderer was dropped without its tear-down; its GPU objects stay until the backend goes",
	)

	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	draw_context_tear_down(&context_, &gpu.gpu)
	draw_context_destroy(&context_)
	testing.expect_value(t, len(capture.events), 4)
}

// A write's last word that isn't whole has zeros after the bytes.
@(test)
draw__resources__tests__unaligned_buffer_writes_zero_pad_trailing_word :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		bytes := [?]u8{1, 2, 3, 4, 5, 6, 7, 0}
		for count in ([?]int{1, 2, 3, 5, 6, 7}) {
			buffer, err := resources_device_buffer(&context_.device, gpu, .Index, bytes[:count])
			defer buffer_destroy(&buffer)
			testing.expect(t, err == nil, "a buffer")
			expected: [8]u8
			copy(expected[:], bytes[:count])
			held := fake_gpu_buffer_bytes(container_of(gpu, Fake_Gpu, "gpu"), buffer.id)
			testing.expectf(t, slice.equal(held, expected[:support.next_multiple_of(count, 4)]), "%v", held)
		}
	})
}

// A write takes whole words of the buffer it fits in, padded with zeros, at an
// offset of whole words.
@(test)
port__draw__resources__writes_are_checked_padded_and_counted :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fake := container_of(gpu, Fake_Gpu, "gpu")
			device := &context_.device
			buffer, err := resources_device_buffer(device, gpu, .Vertex, []u8{1, 2, 3, 4, 5, 6, 7, 8, 9})
			defer buffer_destroy(&buffer)
			testing.expect(t, err == nil, "a buffer")
			testing.expect_value(t, device.stats.total_buffers, 1)
			testing.expect_value(t, device.stats.total_buffer_objs, 1)
			testing.expect_value(t, device.stats.buffer_updates, 0)
			testing.expect_value(t, device.stats.mem_vertex_buffers, 12)
			held := fake_gpu_buffer_bytes(fake, buffer.id)
			testing.expect(t, slice.equal(held, []u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 0, 0, 0}))

			testing.expect(t, resources_device_write_at(device, gpu, &buffer, 4, []u8{50, 60, 70, 80, 90}) == nil)
			testing.expect(t, slice.equal(held, []u8{1, 2, 3, 4, 50, 60, 70, 80, 90, 0, 0, 0}))
			testing.expect(t, resources_device_write(device, gpu, &buffer, []u8{10}) == nil)
			testing.expect(t, slice.equal(held, []u8{10, 0, 0, 0, 50, 60, 70, 80, 90, 0, 0, 0}))
			testing.expect_value(t, device.stats.buffer_updates, 2)
			testing.expect_value(t, device.stats.vertex_update_bytes, 6)

			// Past the size it was made with, though within its last word.
			ten: [10]u8
			err = resources_device_write(device, gpu, &buffer, ten[:])
			testing.expect_value(
				t,
				err,
				mln_gfx.Gpu_Error(mln_gfx.Gpu_Error_Invalid("a write of 10 bytes at 0 to a buffer of 9")),
			)
			err = resources_device_write_at(device, gpu, &buffer, 2, ten[:4])
			testing.expect_value(
				t,
				err,
				mln_gfx.Gpu_Error(mln_gfx.Gpu_Error_Invalid("a write of 4 bytes at 2 to a buffer of 9")),
			)
			testing.expect(t, resources_device_write_at(device, gpu, &buffer, 8, ten[:2]) != nil)
			testing.expect(t, resources_device_write_at(device, gpu, &buffer, max(int) - 3, ten[:4]) != nil)
			testing.expect(t, resources_device_write_at(device, gpu, &buffer, 8, nil) == nil)
			testing.expect_value(t, device.stats.buffer_updates, 2)
		},
	)
}

// `write_uniforms` writes over a buffer of the usage that the data fits in, and
// else replaces it: a uniform buffer by one of the data's size. Without a
// buffer to make, the slot has none and the frame failed.
@(test)
port__draw__resources__uniforms_replace_a_buffer_they_do_not_fit :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fake := container_of(gpu, Fake_Gpu, "gpu")
			device := &context_.device
			slot: Maybe(Buffer)
			defer if buffer, ok := &slot.?; ok {
				buffer_destroy(buffer)
			}
			data: [100]u8
			size_of_slot :: proc(slot: ^Maybe(Buffer)) -> int {
				buffer, ok := &slot.?
				return buffer.size if ok else -1
			}
			testing.expect(t, !resources_device_write_uniforms(device, gpu, &slot, data[:64], false))
			testing.expect(t, !resources_device_write_uniforms(device, gpu, &slot, data[:16], false))
			testing.expect_value(t, size_of_slot(&slot), 64)
			testing.expect_value(t, device.stats.num_uniform_updates, 2)
			testing.expect_value(t, device.stats.uniform_update_bytes, 80)
			testing.expect(t, resources_device_write_uniforms(device, gpu, &slot, data[:68], false))
			testing.expect_value(t, size_of_slot(&slot), 68)
			// Of another usage, however large: no doubling either.
			testing.expect(t, resources_device_write_uniforms(device, gpu, &slot, data[:8], true))
			testing.expect_value(t, size_of_slot(&slot), 8)
			testing.expect(t, resources_device_write_uniforms(device, gpu, &slot, data[:12], true))
			testing.expect_value(t, size_of_slot(&slot), 16)
			testing.expect(t, resources_device_write_uniforms(device, gpu, &slot, data[:100], true))
			testing.expect_value(t, size_of_slot(&slot), 100)
			draw_context_destroy_released(context_, gpu)
			testing.expect_value(t, fake_gpu_live(fake), 1)
			testing.expect_value(t, device.stats.num_uniform_buffers, 1)

			// The backend refuses every write.
			vtable, fakes := gpu.vtable^, gpu.vtable
			vtable.write_buffer = proc(
				gpu: ^mln_gfx.Gpu,
				buffer: mln_gfx.Buffer_Id,
				offset: u64,
				data: []u8,
			) -> mln_gfx.Gpu_Error {
				return mln_gfx.Gpu_Error_Out_Of_Memory("full")
			}
			gpu.vtable = &vtable
			testing.expect(t, !resources_device_write_uniforms(device, gpu, &slot, data[:8], true))
			testing.expect_value(t, size_of_slot(&slot), 100)
			testing.expect_value(
				t,
				resources_device_take_failure(device),
				"Writing a buffer failed: out of memory: full",
			)
			testing.expect(t, resources_device_write_uniforms(device, gpu, &slot, data[:8], false))
			testing.expect_value(t, size_of_slot(&slot), -1)
			testing.expect_value(
				t,
				resources_device_take_failure(device),
				"Making a buffer failed: out of memory: full",
			)
			gpu.vtable = fakes
			draw_context_destroy_released(context_, gpu)
			testing.expect_value(t, fake_gpu_live(fake), 0)
			testing.expect_value(t, device.stats.num_uniform_buffers, 0)
			testing.expect_value(t, device.stats.mem_uniform_buffers, 0)
		},
	)
}

// The bytes of a pass's attachment by its format.
@(test)
port__draw__resources__attachments_take_their_formats_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, attachment_bytes({3, 5}, .Depth32_Float), 60)
	testing.expect_value(t, attachment_bytes({3, 5}, .Depth24_Plus_Stencil8), 60)
	testing.expect_value(t, attachment_bytes({3, 5}, .Depth32_Float_Stencil8), 120)
	testing.expect_value(t, attachment_bytes({3, 5}, .Rgba8_Unorm), 60)
	testing.expect_value(t, attachment_bytes({3, 5}, .Rgba16_Float), 120)
	testing.expect_value(t, attachment_bytes({max(u32), max(u32)}, .R8_Unorm), u64(max(u32)) * u64(max(u32)))
}

// A made texture goes when its size, format or mips change, and stays through
// a set of what it has; a sampler state's sampler is made again only for
// another state, of an anisotropy of at least 1.
@(test)
port__draw__texture2d__a_change_lets_go_of_the_made_texture :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			state := mln_gfx.SAMPLER_STATE_DEFAULT
			state.max_anisotropy = 0
			texture := resources_texture(&res, .R8_Unorm, state)
			defer store_shared_destroy(&texture)
			testing.expect_value(t, resources_texture_size(&res, &texture), mln_gfx.Size{})
			texels: [24]u8
			// Without a texture yet, an empty region makes none.
			testing.expect(t, resources_write_texture_region(&res, &texture, nil, 0, 0, {0, 4}) == nil)
			testing.expect(t, draw_context_gpu_texture(context_, &texture) == nil)
			testing.expect(t, draw_context_generate_mipmaps(context_, gpu, &texture) != nil, "not made")
			testing.expect(t, resources_write_texture(&res, &texture, texels[:], {6, 4}) == nil)
			made := draw_context_gpu_texture(context_, &texture)
			testing.expect(t, made != nil)
			info := mln_gfx.slot_map_get(&container_of(gpu, Fake_Gpu, "gpu").textures, made.id)
			testing.expect(t, info != nil && info.usage == {sampled = true})
			stats := &context_.device.stats
			testing.expect_value(t, stats.mem_textures, 24)
			// A region goes to the texture made, without another.
			testing.expect(t, resources_write_texture_region(&res, &texture, texels[:4], 4, 2, {2, 2}) == nil)
			testing.expect(t, resources_write_texture_region(&res, &texture, texels[:4], 5, 2, {2, 2}) != nil)
			testing.expect(t, resources_write_texture(&res, &texture, nil, {6, 4}) == nil)
			testing.expect(t, draw_context_gpu_texture(context_, &texture) == made)
			testing.expect_value(t, stats.num_texture_updates, 2)
			testing.expect_value(t, stats.texture_update_bytes, 28)

			texture_mut := draw_context_texture(context_, &texture)
			testing.expect(t, texture_mut != nil)
			testing.expect_value(t, texture_mut.sampler.max_anisotropy, 1)
			_, sampler_id, err := draw_context_texture_binding(context_, gpu, &texture, nil)
			testing.expect(t, err == nil && texture_mut.sampler_id == sampler_id)
			texture2_d_set_sampler(texture_mut, state)
			testing.expect(t, texture_mut.sampler_id != nil)
			state.max_anisotropy = 4
			texture2_d_set_sampler(texture_mut, state)
			testing.expect(t, texture_mut.sampler_id == nil)

			texture2_d_set_size(texture_mut, {6, 4})
			texture2_d_set_format(texture_mut, .R8_Unorm)
			texture2_d_set_mipmapped(texture_mut, false)
			testing.expect(t, draw_context_gpu_texture(context_, &texture) == made)
			texture2_d_set_format(texture_mut, .Rgba8_Unorm)
			testing.expect(t, draw_context_gpu_texture(context_, &texture) == nil)
			_, err = draw_context_create_texture(context_, gpu, &texture)
			testing.expect(t, err == nil && draw_context_gpu_texture(context_, &texture) != nil)
			texture2_d_set_mipmapped(texture_mut, true)
			testing.expect(t, draw_context_gpu_texture(context_, &texture) == nil)
			_, err = draw_context_create_texture(context_, gpu, &texture)
			testing.expect(t, err == nil && draw_context_generate_mipmaps(context_, gpu, &texture) == nil)
			texture2_d_set_size(texture_mut, {6, 5})
			testing.expect(t, draw_context_gpu_texture(context_, &texture) == nil)
			draw_context_destroy_released(context_, gpu)
			testing.expect_value(t, stats.num_active_textures, 0)
			testing.expect_value(t, stats.num_created_textures, 3)
			testing.expect_value(t, stats.mem_textures, 0)

			// The image that the last set gives is what an upload writes.
			pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 3})
			texture2_d_set_format(texture_mut, .R8_Unorm)
			resources_set_image(&res, &texture, mln_style.shared_premultiplied_image_create(pixels))
			testing.expect_value(t, texture_mut.format, mln_gfx.Texture_Format.Rgba8_Unorm)
			testing.expect(t, texture2_d_has_image(texture_mut))
			testing.expect(t, draw_context_upload_texture(context_, gpu, &texture) == nil)
			testing.expect(t, !texture2_d_has_image(texture_mut))
			testing.expect(t, draw_context_upload_texture(context_, gpu, &texture) == nil)
			testing.expect_value(t, stats.texture_update_bytes, 28 + 24)
			testing.expect_value(t, resources_texture_size(&res, &texture), mln_gfx.Size{2, 3})
		},
	)
}

// A style image that the device has no texture large enough for gets none.
@(test)
port__draw__context__a_style_image_past_the_largest_texture_gets_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		images := image_store_default()
		defer image_store_destroy(&images)
		context_.caps.max_texture_size = 100
		add_dynamic_image(t, &images, "fits", {100, 3})
		add_dynamic_image(t, &images, "wide", {101, 3})
		add_dynamic_image(t, &images, "tall", {3, 101})
		texture, ok := draw_context_style_image_texture(context_, gpu, &images, "fits")
		testing.expect(t, ok, "a texture")
		testing.expect(t, draw_context_texture(context_, &texture).sampler.filter == .Linear)
		store_shared_destroy(&texture)
		for name in ([2]string{"wide", "tall"}) {
			_, ok = draw_context_style_image_texture(context_, gpu, &images, name)
			testing.expect(t, !ok, name)
		}
		testing.expect_value(t, len(context_.style_textures), 1)
	})
}

// `target_render` draws each pass as the first layer of a pass that clears the
// target, which then holds what it drew unless a draw or the pass failed.
@(test)
port__draw__target__render_draws_both_passes_into_the_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fake := container_of(gpu, Fake_Gpu, "gpu")
			clip_masks, layer_composite := clip_masks_default(), layer_composite_default()
			defer clip_masks_destroy(&clip_masks)
			defer layer_composite_destroy(&layer_composite)
			transform := transform_make(.Height_Only)
			defer transform_destroy(&transform)
			testing.expect(t, transform_resize(&transform, {64, 64}) == nil)
			frame := render_frame_make(&transform.state.view, false, nil)
			defer render_frame_destroy(&frame)
			paint_target := Paint_Target {
				pixel_ratio     = 1.0,
				renderable_size = {64, 64},
				scissor_rect    = mln_gfx.scissor_whole({64, 64}),
			}
			parameters := paint_parameters_make(context_, &clip_masks, &layer_composite, &frame, paint_target)
			defer paint_parameters_destroy(&parameters)
			parameters.pass_state.current_layer = 9
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			target := resources_target(&res, {4, 4}, .Unsigned_Byte, {})
			defer target_destroy(&target)

			Env :: struct {
				t:      ^testing.T,
				passes: [dynamic]Pass,
				fails:  Maybe(Pass),
			}
			env := Env {
				t      = t,
				passes = make([dynamic]Pass),
			}
			defer delete(env.passes)
			draw :: proc(gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters, env: ^Env) -> bool {
				state := &parameters.pass_state
				testing.expect_value(env.t, state.current_layer, 0)
				testing.expect_value(env.t, state.scissor_rect, mln_gfx.scissor_whole({4, 4}))
				testing.expect_value(env.t, state.depth_layout, layer_depth_layout_for_groups(1, false))
				append(&env.passes, state.pass)
				state.current_layer = 5
				return env.fails != state.pass
			}
			for fails in ([3]Maybe(Pass){nil, .Opaque, .Translucent}) {
				env.fails = fails
				clear(&env.passes)
				draw_context_declare_target(context_, &target)
				target_render(&target, gpu, &parameters, draw, &env)
				testing.expect(t, slice.equal(env.passes[:], []Pass{.Opaque, .Translucent}))
				draw_context_end_targets(context_, true)
				testing.expect_value(t, target_holds(&target, &res), fails == nil)
				testing.expect(t, !resources_device_failed(&context_.device))
			}
			testing.expect_value(t, parameters.pass_state.current_layer, 9)
			testing.expect_value(t, len(fake.passes), 3)
			testing.expect_value(t, fake.passes[0].label, "render target")
			testing.expect(t, fake.passes[0].depth_stencil == nil)

			// Its pass doesn't end.
			vtable, fakes := gpu.vtable^, gpu.vtable
			vtable.end_pass = proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
				container_of(gpu, Fake_Gpu, "gpu").in_pass = false
				return mln_gfx.Gpu_Error_Invalid("lost")
			}
			gpu.vtable = &vtable
			env.fails = nil
			draw_context_declare_target(context_, &target)
			target_render(&target, gpu, &parameters, draw, &env)
			gpu.vtable = fakes
			testing.expect_value(
				t,
				resources_device_take_failure(&context_.device),
				"Rendering a render target's pass failed: lost",
			)
			draw_context_end_targets(context_, true)
			testing.expect(t, !target_holds(&target, &res))

			// Its texture isn't made.
			target_set_size(&target, &res, {8, 8})
			fake.next_texture_creation_error = mln_gfx.Gpu_Error_Out_Of_Memory("texture")
			clear(&env.passes)
			target_render(&target, gpu, &parameters, draw, &env)
			testing.expect_value(t, len(env.passes), 0)
			testing.expect_value(
				t,
				resources_device_take_failure(&context_.device),
				"Beginning a render target's pass failed: out of memory: texture",
			)
		},
	)
}

// A tile's atlas textures are its pages', once the atlas uploaded them, which
// a clone holds too.
@(test)
port__draw__tile_render_data__finds_each_pages_texture :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		atlas := dynamic_texture_atlas_default()
		defer dynamic_texture_atlas_destroy(&atlas)
		glyphs := glyph_map_default()
		defer mln_style.sorted_map_destroy(&glyphs)
		glyph_page := atlas_pack_glyphs(&atlas, &glyphs)
		defer glyph_page_destroy(&glyph_page)
		icons, patterns := image_map_make(), image_map_make()
		defer mln_style.sorted_map_destroy(&icons)
		defer mln_style.sorted_map_destroy(&patterns)
		image_page := dynamic_texture_atlas_pack_images(&atlas, &icons, &patterns)
		defer image_page_destroy(&image_page)

		textures := Tile_Atlas_Textures {
			glyph_page = glyph_page.lease.page,
			icon_page  = image_page.lease.page,
		}
		defer tile_atlas_textures_destroy(&textures)
		tile_atlas_textures_resolve(&textures, &atlas)
		testing.expect(t, tile_atlas_textures_glyph(&textures) == nil, "not uploaded")
		testing.expect(t, tile_atlas_textures_icon(&textures) == nil, "not uploaded")
		dynamic_texture_atlas_upload(&atlas, gpu, context_)
		for _ in 0 ..< 2 {
			tile_atlas_textures_resolve(&textures, &atlas)
		}
		clone := tile_atlas_textures_clone(&textures)
		defer tile_atlas_textures_destroy(&clone)
		for of in ([2]^Tile_Atlas_Textures{&textures, &clone}) {
			glyph := dynamic_texture_atlas_page_texture(&atlas, glyph_page.lease.page)
			icon := dynamic_texture_atlas_page_texture(&atlas, image_page.lease.page)
			testing.expect(t, glyph != nil && icon != nil && !store_shared_equal(glyph, icon))
			testing.expect(t, store_shared_equal(tile_atlas_textures_glyph(of), glyph))
			testing.expect(t, store_shared_equal(tile_atlas_textures_icon(of), icon))
		}

		unknown := Tile_Atlas_Textures {
			glyph_page = max(Page_Id),
			icon_page  = glyph_page.lease.page,
		}
		defer tile_atlas_textures_destroy(&unknown)
		tile_atlas_textures_resolve(&unknown, &atlas)
		testing.expect(t, tile_atlas_textures_glyph(&unknown) == nil)
		testing.expect(t, tile_atlas_textures_icon(&unknown) != nil)
	})
}

// A `Gpu` over another, which records what is written to textures.
Recording_Gpu :: struct {
	gpu:    mln_gfx.Gpu,
	inner:  ^mln_gfx.Gpu, // Borrowed: valid while the recording is.
	writes: [dynamic]mln_gfx.Texture_Region, // Owned.
	copies: [dynamic]mln_gfx.Texture_Copy, // Owned.
}

@(rodata)
recording_gpu_vtable := mln_gfx.Gpu_VTable {
	caps = proc(gpu: ^mln_gfx.Gpu) -> ^mln_gfx.Caps {
		return mln_gfx.gpu_caps(container_of(gpu, Recording_Gpu, "gpu").inner)
	},
	create_texture = proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Texture_Desc,
	) -> (
		id: mln_gfx.Texture_Id,
		err: mln_gfx.Gpu_Error,
	) {
		return mln_gfx.gpu_create_texture(container_of(gpu, Recording_Gpu, "gpu").inner, desc)
	},
	write_texture = proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		region: mln_gfx.Texture_Region,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Recording_Gpu, "gpu")
		append(&self.writes, region)
		return mln_gfx.gpu_write_texture(self.inner, texture, region, data)
	},
	copy_texture = proc(
		gpu: ^mln_gfx.Gpu,
		texture: mln_gfx.Texture_Id,
		source: mln_gfx.Copy_Source,
		regions: []mln_gfx.Texture_Copy,
	) -> mln_gfx.Gpu_Error {
		self := container_of(gpu, Recording_Gpu, "gpu")
		append(&self.copies, ..regions)
		return mln_gfx.gpu_copy_texture(self.inner, texture, source, regions)
	},
}

// A style image without a frame is cleared band by band, and a frame on the
// GPU is copied from its region to the whole of an RGBA texture of the region's
// size.
@(test)
port__draw__context__style_textures_are_written_where_they_should :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		recording := Recording_Gpu {
			gpu = {vtable = &recording_gpu_vtable},
			inner = gpu,
			writes = make([dynamic]mln_gfx.Texture_Region),
			copies = make([dynamic]mln_gfx.Texture_Copy),
		}
		defer delete(recording.writes)
		defer delete(recording.copies)
		images := image_store_default()
		defer image_store_destroy(&images)
		add_dynamic_image(t, &images, "dynamic", {2, 150})
		texture, ok := draw_context_style_image_texture(context_, &recording.gpu, &images, "dynamic")
		testing.expect(t, ok, "a texture")
		store_shared_destroy(&texture)
		bands := []mln_gfx.Texture_Region {
			{x = 0, y = 0, size = {2, 64}},
			{x = 0, y = 64, size = {2, 64}},
			{x = 0, y = 128, size = {2, 22}},
		}
		testing.expectf(t, slice.equal(recording.writes[:], bands), "%v", recording.writes)

		res := Resources {
			gpu      = &recording.gpu,
			context_ = context_,
		}
		texture = resources_texture(&res, .R8_Unorm, mln_gfx.SAMPLER_STATE_DEFAULT)
		defer store_shared_destroy(&texture)
		region := mln_gfx.Texture_Region {
			x    = 1,
			y    = 2,
			size = {3, 4},
		}
		frame := Image_Frame(Image_Frame_Texture{source = mln_gfx.gpu_image_create(int(1)), region = region})
		defer image_frame_destroy(&frame)
		err := draw_context_upload_image_frame(context_, &recording.gpu, &texture, &frame)
		testing.expectf(t, err == nil, "a copy: %v", err)
		copies := []mln_gfx.Texture_Copy{{source = region, x = 0, y = 0}}
		testing.expectf(t, slice.equal(recording.copies[:], copies), "%v", recording.copies)
		testing.expect_value(t, resources_texture_size(&res, &texture), mln_gfx.Size{3, 4})
		testing.expect_value(t, draw_context_texture(context_, &texture).format, mln_gfx.Texture_Format.Rgba8_Unorm)
	})
}

// One batch destroys what was made of a resource before it, whatever the order
// they were released in: the fake refuses to destroy a resource in use.
@(test)
port__draw__context__a_batch_destroys_each_resource_after_its_users :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		device := &context_.device
		key := draw_context_shader_key(context_, &programs_clipping_mask, Uniforms{}, .Mercator)
		defer mln_gfx.shader_key_destroy(&key)
		shader, err := mln_gfx.gpu_create_shader(gpu, &key)
		testing.expect(t, err == nil, "a shader")
		pipeline: mln_gfx.Pipeline_Id
		pipeline, err = mln_gfx.gpu_create_pipeline(gpu, &mln_gfx.Pipeline_Desc{shader = shader})
		testing.expect(t, err == nil, "a pipeline")
		buffer: Buffer
		buffer, err = resources_device_buffer(device, gpu, .Uniform, []u8{1, 2, 3, 4})
		testing.expect(t, err == nil, "a buffer")
		bindings: mln_gfx.Bindings_Id
		bindings, err = mln_gfx.gpu_create_bindings(
			gpu,
			&mln_gfx.Bindings_Desc {
				label = "bindings",
				shader = shader,
				entries = {mln_gfx.Bind_Group_Entry_Buffer{buffer = buffer.id, size = 4}},
			},
		)
		testing.expect(t, err == nil, "bindings")
		release_queue_push(device.queue, mln_gfx.Resource_Id(shader))
		release_queue_push(device.queue, mln_gfx.Resource_Id(pipeline))
		buffer_destroy(&buffer)
		release_queue_push(device.queue, mln_gfx.Resource_Id(bindings))
		draw_context_destroy_released(context_, gpu)
		testing.expect_value(t, fake_gpu_live(container_of(gpu, Fake_Gpu, "gpu")), 0)
	})
}

// A device's epochs of uniform buffers are never 0 nor given twice, and its
// failure epoch changes with a submission that failed.
@(test)
port__draw__resources__epochs_are_new :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		device := &context_.device
		testing.expect_value(t, resources_device_next_uniform_epoch(device), 1)
		testing.expect_value(t, resources_device_next_uniform_epoch(device), 2)
		before := device.write_failure_epoch
		draw_context_write_dynamic_vertices_again(context_)
		testing.expect_value(t, device.write_failure_epoch, before + 1)
	})
}

// A raster texture shares its image with its tile until its upload, which lets
// go of it, as a texture that goes before its upload does.
@(test)
port__draw__texture2d__a_raster_texture_shares_its_image_until_its_upload :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 2})
		image := raster_image_from_premultiplied_image(pixels)
		defer raster_image_destroy(&image)
		shared := image.(^mln_style.Shared_Premultiplied_Image)
		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		for mipmapped in ([2]bool{false, true}) {
			state := mln_gfx.SAMPLER_STATE_DEFAULT
			texture := resources_raster_texture(&res, raster_image_clone(&image), state, mipmapped)
			defer store_shared_destroy(&texture)
			testing.expect_value(t, support.arc_strong_count(shared), 2)
			testing.expect_value(t, resources_texture_size(&res, &texture), mln_gfx.Size{4, 2})
			id, _, err := draw_context_texture_binding(context_, gpu, &texture, nil)
			testing.expectf(t, err == nil, "a binding: %v", err)
			testing.expect_value(t, support.arc_strong_count(shared), 1)
			generations, has_mips := fake_gpu_mip_generations(container_of(gpu, Fake_Gpu, "gpu"), id)
			testing.expect(t, has_mips == mipmapped && generations == (1 if mipmapped else 0))
		}
		testing.expect_value(t, context_.device.stats.texture_update_bytes, 2 * 32)

		unused := resources_raster_texture(&res, raster_image_clone(&image), mln_gfx.SAMPLER_STATE_DEFAULT, false)
		store_shared_destroy(&unused)
		draw_context_destroy_released(context_, gpu)
		testing.expect_value(t, support.arc_strong_count(shared), 1)
	})
}
