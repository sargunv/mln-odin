#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

@(test)
port__sprite__a_clone_owns_equal_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	sprite := sprite_make("id", "url")
	defer sprite_destroy(&sprite)
	testing.expect(t, sprite.id == "id" && sprite.source == Sprite_Source("url"))
	clone := sprite_clone(&sprite)
	testing.expect(t, sprite_equal(&clone, &sprite) && raw_data(clone.id) != raw_data(sprite.id))
	sprite_destroy(&clone)
	sprite_destroy(&clone)
	testing.expect(t, !sprite_equal(&clone, &sprite))
	testing.expect(t, !sprite_equal(&sprite, &Sprite{id = "id", source = "other"}))
	testing.expect(t, !sprite_equal(&sprite, &Sprite{id = "other", source = "url"}))
}

@(test)
port__sprite__clones_of_a_plugins_sprite_share_its_collection :: proc(t: ^testing.T) {
	testkit.begin(t)
	collection :: proc(options: string) -> Sprite {
		made := Sprite_Collection {
			kind               = strings.clone("svg"),
			template           = strings.clone("{name}"),
			assets             = make(map[string]Sprite_Asset),
			contents_allocator = context.allocator,
		}
		made.assets[strings.clone("park")] = {
			url     = strings.clone("tree"),
			options = strings.clone(options),
		}
		return {id = strings.clone("icons"), source = support.arc_create(made, sprite_collection_destroy)}
	}
	sprite, same, other := collection("{}"), collection("{}"), collection("[]")
	defer sprite_destroy(&sprite)
	defer sprite_destroy(&same)
	defer sprite_destroy(&other)
	clone := sprite_clone(&sprite)
	defer sprite_destroy(&clone)
	testing.expect(t, clone.source == sprite.source && sprite_equal(&clone, &sprite))
	testing.expect(t, same.source != sprite.source && sprite_equal(&same, &sprite))
	testing.expect(t, !sprite_equal(&other, &sprite))
	testing.expect(t, !sprite_equal(&Sprite{id = "icons", source = "svg"}, &sprite))
}
