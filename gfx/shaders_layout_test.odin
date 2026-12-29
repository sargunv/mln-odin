#+test
package mln_gfx

import "core:testing"
import "mln:support/testkit"

// Each buffer a program can declare has a binding of its own, which
// `resource_at` leads back from.
@(test)
port__shaders__layout__every_buffer_has_a_binding_of_its_own :: proc(t: ^testing.T) {
	testkit.begin(t)
	Place :: struct {
		set:     Descriptor_Set_Type,
		binding: u32,
	}
	taken: map[Place]Program_Buffer
	defer delete(taken)
	kinds := [4]Buffer_Kind {
		Buffer_Kind_Uniform(nil),
		Buffer_Kind_Draw_Uniform(nil),
		Buffer_Kind_Storage{},
		Vertex_Word.Uint,
	}
	for kind in kinds {
		for index in 0 ..< BUFFER_IDS + VERTICES_SLOTS {
			id, _ := buffer_binding_make(index)
			buffer := Program_Buffer {
				id   = id,
				kind = kind,
			}
			set, binding := buffer_binding(buffer) or_continue
			place := Place{set, binding}
			testing.expectf(t, place not_in taken, "%v and %v are both at %v", buffer, taken[place], place)
			taken[place] = buffer
			type, resource, ok := resource_at(u32(set), binding)
			testing.expect(t, ok)
			testing.expect_value(t, type, set)
			testing.expect_value(t, resource, Resource(id))
			_, storage := kind.(Buffer_Kind_Storage)
			_, vertices := kind.(Vertex_Word)
			testing.expect_value(
				t,
				buffer_set_shape_is_storage(BUFFER_SET_SHAPES[set], int(binding)),
				storage || vertices,
			)
		}
	}
	bindings := 0
	for shape in BUFFER_SET_SHAPES {
		bindings += buffer_set_shape_len(shape)
	}
	testing.expect_value(t, len(taken), bindings)
}

@(test)
port__shaders__layout__a_binding_past_its_set_names_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	for shape, set in BUFFER_SET_SHAPES {
		count := set == .Drawable_Image ? 2 * MAX_TEXTURES : buffer_set_shape_len(shape)
		_, _, last := resource_at(u32(set), u32(count - 1))
		testing.expect(t, last)
		_, _, past := resource_at(u32(set), u32(count))
		testing.expect(t, !past)
	}
	_, _, unknown := resource_at(len(Descriptor_Set_Type), 0)
	testing.expect(t, !unknown)

	textures := [1]Program_Texture{{name = "image"}}
	program := Program {
		name     = "program",
		textures = textures[:],
	}
	_, sampler, err := resource_for(&program, u32(Descriptor_Set_Type.Drawable_Image), IMAGE_SAMPLER_START)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, sampler, Resource(Resource_Sampler(0)))
	_, _, err = resource_for(&program, u32(Descriptor_Set_Type.Drawable_Image), 1)
	testing.expect_value(t, err, Gpu_Error(Gpu_Error_Invalid("program: no texture at slot 1 of set 3")))
	_, _, err = resource_for(&program, 4, 0)
	testing.expect_value(t, err, Gpu_Error(Gpu_Error_Invalid("program: no binding 0 in descriptor set 4")))
}
