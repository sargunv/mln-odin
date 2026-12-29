#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

key :: proc(index: int) -> Depth_Pass_Mesh_Key {
	return {u8(index), false, false}
}

@(test)
render__globe__depth_pass__tests__eviction_keeps_the_frames_meshes_and_those_drawn_most_recently :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// (each mesh's last frame, the frame, the meshes kept by index)
	Case :: struct {
		last_drawn: []u64,
		frame:      u64,
		kept:       support.Range(int),
	}
	OVER :: MAX_MESHES + 4
	// 1 to 10, 1 to `OVER`, and all 5.
	first_ten, all: [OVER]u64
	fives: [OVER]u64
	for i in 0 ..< OVER {
		first_ten[i] = u64(i) + 1
		all[i] = u64(i) + 1
		fives[i] = 5
	}
	cases := [3]Case{{first_ten[:10], 10, {0, 10}}, {all[:], OVER, {4, OVER}}, {fives[:], 5, {0, OVER}}}
	for test_case in cases {
		meshes := mln_style.sorted_map_make(
			Depth_Pass_Mesh_Key,
			Evict_Meshes_Mesh(struct {}),
			nil,
			nil,
			depth_pass_mesh_key_cmp,
		)
		defer mln_style.sorted_map_destroy(&meshes)
		for last, index in test_case.last_drawn {
			mln_style.sorted_map_insert(&meshes, key(index), Evict_Meshes_Mesh(struct {}){{}, last})
		}
		evict_meshes(&meshes, test_case.frame)
		expected := make([dynamic]Depth_Pass_Mesh_Key)
		defer delete(expected)
		for index in test_case.kept.start ..< test_case.kept.end {
			append(&expected, key(index))
		}
		testing.expectf(
			t,
			slice.equal(mln_style.sorted_map_keys(&meshes), expected[:]),
			"last drawn %v, frame %v",
			test_case.last_drawn,
			test_case.frame,
		)
	}
}
