#+test
#+private file
package mln_style

import "core:testing"
import "mln:support/testkit"

@(test)
port__sprite__a_clone_owns_equal_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	sprite := sprite_make("id", "url")
	defer sprite_destroy(&sprite)
	testing.expect(t, sprite.id == "id" && sprite.sprite_url == "url")
	clone := sprite_clone(&sprite)
	testing.expect(t, sprite_equal(&clone, &sprite) && raw_data(clone.id) != raw_data(sprite.id))
	sprite_destroy(&clone)
	sprite_destroy(&clone)
	testing.expect(t, !sprite_equal(&clone, &sprite))
	testing.expect(t, !sprite_equal(&sprite, &Sprite{id = "id", sprite_url = "other"}))
	testing.expect(t, !sprite_equal(&sprite, &Sprite{id = "other", sprite_url = "url"}))
}
