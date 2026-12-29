#+test
#+private file
package mln_gfx

import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
webgpu__declaration__a_union_stride_pads_the_block_to_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	members := [?]Member{{name = "value", ty = Member_Type_Vec4{}, offset = 0}}
	block := Block {
		name    = "Item",
		size    = 16,
		members = members[:],
	}
	structs := webgpu_structs_make(context.temp_allocator)
	testing.expect(t, webgpu_structs_add(&structs, &block, 48) == nil)
	testing.expect(t, strings.has_suffix(strings.to_string(structs.text), "    @size(48) value: vec4<f32>,\n};\n"))
	testing.expect(t, webgpu_structs_add(&structs, &block, 48) == nil)
	testing.expect(t, webgpu_structs_add(&structs, &block) != nil)
}
