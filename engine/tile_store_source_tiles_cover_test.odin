#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"

@(test)
tile_store__source_tiles__cover__tests__stand_ins_for_offscreen_shadows_stay_out_of_the_camera_unless_shared :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	extra := overscaled_tile_id_from_zxy(3, 2, 2)
	camera := overscaled_tile_id_from_zxy(3, 4, 2)
	ideal := [?]Overscaled_Tile_ID{extra, camera, overscaled_tile_id_from_zxy(3, 3, 2)}
	cover := Desired_Covers {
		ideal = ideal[:2],
	}
	sun := [?]Unwrapped_Tile_ID{overscaled_tile_id_to_unwrapped(extra)}
	parent := unwrapped_tile_id_make(2, 1, 1)
	testing.expect(t, desired_covers_shadow_only(&cover, parent, sun[:]))
	testing.expect(t, desired_covers_shadow_only(&cover, unwrapped_tile_id_make(4, 4, 5), sun[:]))
	testing.expect(t, !desired_covers_shadow_only(&cover, unwrapped_tile_id_make(4, 20, 5), sun[:]))
	testing.expect(t, !desired_covers_shadow_only(&cover, overscaled_tile_id_to_unwrapped(camera), sun[:]))
	cover.ideal = ideal[:]
	testing.expect(t, !desired_covers_shadow_only(&cover, parent, sun[:]))
}
