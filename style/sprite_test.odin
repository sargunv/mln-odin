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
	collection :: proc(options: string, template_options := "{}") -> Sprite {
		made := Sprite_Collection {
			kind               = strings.clone("svg"),
			template           = strings.clone("{name}"),
			template_options   = strings.clone(template_options),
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
	sized := collection("{}", `{"size":36}`)
	defer sprite_destroy(&sized)
	clone := sprite_clone(&sprite)
	defer sprite_destroy(&clone)
	testing.expect(t, clone.source == sprite.source && sprite_equal(&clone, &sprite))
	testing.expect(t, same.source != sprite.source && sprite_equal(&same, &sprite))
	testing.expect(t, !sprite_equal(&other, &sprite) && !sprite_equal(&sized, &sprite))
	testing.expect(t, !sprite_equal(&Sprite{id = "icons", source = "svg"}, &sprite))
}

@(test)
port__sprite__a_fonts_sprite_has_a_text_for_each_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	font :: proc(assets: [][2]string) -> Sprite {
		made := Sprite_Font {
			family             = strings.clone("Signs"),
			contents_allocator = context.allocator,
		}
		for asset in assets {
			made.assets[strings.clone(asset[0])] = strings.clone(asset[1])
		}
		return {id = strings.clone("routes"), source = support.arc_create(made, sprite_font_destroy)}
	}
	named, direct := font({{"express", "A12"}}), font({})
	defer sprite_destroy(&named)
	defer sprite_destroy(&direct)
	clone := sprite_clone(&named)
	defer sprite_destroy(&clone)
	same := font({{"express", "A12"}})
	defer sprite_destroy(&same)
	testing.expect(t, clone.source == named.source && sprite_equal(&clone, &named))
	testing.expect(t, sprite_equal(&same, &named) && !sprite_equal(&direct, &named))

	text, ok := sprite_font_text(named.source.(^Sprite_Font), "express")
	testing.expect(t, ok && text == "A12")
	_, ok = sprite_font_text(named.source.(^Sprite_Font), "A12")
	testing.expect(t, !ok)
	text, ok = sprite_font_text(direct.source.(^Sprite_Font), "A12")
	testing.expect(t, ok && text == "A12")
	_, ok = sprite_font_text(direct.source.(^Sprite_Font), "")
	testing.expect(t, !ok)
}
