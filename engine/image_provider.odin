package mln_engine

import "base:runtime"
import "core:math/bits"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The images that sprite plugins make, and those that are text of the style's font
// faces (image_glyph.odin), one for each name, on the render thread.
//
// A layout that waits for an image holds its preparation (`Sprites_Wait`),
// which ends once nothing holds it. The store keeps what was made, whoever asked
// for it, until `sprites_remove`.

// The largest file, options or name that a plugin gets.
@(private)
MAX_SPRITE_INPUT_BYTES :: 4 * 1024 * 1024

// How many preparations run or wait for a worker at once.
@(private = "file")
MAX_PENDING_SPRITES :: 64

// The `Sprite_Failure.revision` of a failure that another try wouldn't mend.
@(private)
SPRITE_FAILURE_PERMANENT :: bits.U64_MAX

// What a worker makes one image from. Free it with `sprite_prepare_destroy`.
// derive(Wire)
@(private)
Sprite_Prepare :: struct {
	provider:           ^Sprite_Provider `wire:"with=sprite_provider"`, // Strong.
	id:                 string, // Owned.
	// The asset's options, as JSON.
	options:            string, // Owned.
	scale:              u8,
	// Whether the plugin reads a file.
	file:               bool,
	// The file, once it loaded.
	data:               ^mln_wire.Shared_Bytes `wire:"with=optional_shared_bytes"`, // Strong; may be nil.
	contents_allocator: runtime.Allocator, // The strings'.
}

@(private)
sprite_prepare_destroy :: proc(self: ^Sprite_Prepare) {
	if self.provider != nil {
		support.arc_release(self.provider.owner)
	}
	// `sprite_prepare_read` sets the allocator last.
	allocator := self.contents_allocator if self.contents_allocator.procedure != nil else context.allocator
	delete(self.id, allocator)
	delete(self.options, allocator)
	support.arc_release(self.data)
	self^ = {}
}

// A preparation that layouts hold. Crosses threads.
@(private)
Shared_Sprite_Prepare :: struct {
	using arc:     support.Arc,
	using prepare: Sprite_Prepare, // Owned.
}

// `wire:"with=sprite_provider"`: a provider crosses as its name.
@(private)
sprite_provider_write :: proc(self: ^^Sprite_Provider, w: ^mln_wire.Writer) {
	mln_wire.write_str(w, self^.name)
}

// Returns a strong reference to the provider that the `Registry` in the
// reader's context has by the name.
@(private)
sprite_provider_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == ^Sprite_Provider {
	name := mln_wire.read_str(r) or_return
	registry, found := mln_wire.context_part(r.context_, Registry)
	provider := registry_sprite_type(registry, name) if found else nil
	if provider == nil {
		mln_wire.reader_fail(r, "unknown sprite type")
		return
	}
	return support.arc_clone(provider), true
}

// `wire:"with=optional_shared_bytes"`: shared bytes, or nil.
@(private)
optional_shared_bytes_write :: proc(self: ^^mln_wire.Shared_Bytes, w: ^mln_wire.Writer) {
	has := self^ != nil
	mln_wire.bool_write(&has, w)
	if has {
		mln_wire.shared_bytes_write(self, w)
	}
}

// Returns a strong reference, or nil.
@(private)
optional_shared_bytes_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^mln_wire.Shared_Bytes {
	if mln_wire.bool_read(bool, r) or_return {
		value = mln_wire.shared_bytes_read(T, r) or_return
	}
	return value, true
}

// A copy for a worker, with the file `data`, which it takes a reference to.
// Returns memory from `allocator`; free it with `sprite_prepare_destroy`.
@(private, require_results)
sprite_prepare_with_data :: proc(
	self: ^Sprite_Prepare,
	data: ^mln_wire.Shared_Bytes,
	allocator := context.allocator,
) -> Sprite_Prepare {
	return {
		provider = support.arc_clone(self.provider),
		id = strings.clone(self.id, allocator),
		options = strings.clone(self.options, allocator),
		scale = self.scale,
		file = self.file,
		data = support.arc_clone(data) if self.file else nil,
		contents_allocator = allocator,
	}
}

// Calls the plugin, on a worker. Returns memory from `allocator`, which the
// error lives in too: free it with `mln_style.error_destroy`.
@(private)
sprite_prepare_run :: proc(
	self: ^Sprite_Prepare,
	allocator := context.allocator,
) -> (
	output: Sprite_Output,
	err: mln_style.Error,
) {
	_, name := split_sprite_id(self.id)
	request := mln_plugin.Sprite_Request {
		name    = name,
		options = self.options,
		density = f32(self.scale),
	}
	if self.data != nil {
		request.data = self.data.bytes[:]
	}
	prepared, plugin_err := self.provider->prepare(&request, allocator)
	if plugin_err != nil {
		return {}, mln_style.error_clone(mln_style.error_failed(plugin_err.message), allocator)
	}
	switch made in prepared {
	case mln_plugin.Prepared_Sprite_Pixels:
		return {info = made.info, bytes = dynamic_from_bytes(made.rgba, allocator)}, nil
	case mln_plugin.Prepared_Sprite_Render:
		return {info = made.info, render = true, bytes = dynamic_from_bytes(made.recipe, allocator)}, nil
	}
	return
}

// `bytes_`, which came from `allocator`, as the array that the images have.
@(private, require_results)
dynamic_from_bytes :: proc(bytes_: []u8, allocator: runtime.Allocator) -> [dynamic]u8 {
	array := runtime.Raw_Dynamic_Array {
		data      = raw_data(bytes_),
		len       = len(bytes_),
		cap       = len(bytes_),
		allocator = allocator,
	}
	return transmute([dynamic]u8)array
}

// What a plugin made of a `Sprite_Prepare`, not yet checked. Free it with
// `sprite_output_destroy`.
// derive(Wire)
@(private)
Sprite_Output :: struct {
	info:   mln_plugin.Style_Image_Info `wire:"with=style_image_info"`,
	// Whether `bytes` is a recipe for the renderer, not pixels.
	render: bool,
	bytes:  [dynamic]u8 `wire:"with=mln_wire.bytes"`, // Owned.
}

@(private)
sprite_output_destroy :: proc(self: ^Sprite_Output) {
	delete(self.bytes)
	self^ = {}
}

// `wire:"with=style_image_info"`: the plugin SDK has no wire procs.
@(private)
style_image_info_write :: proc(self: ^mln_plugin.Style_Image_Info, w: ^mln_wire.Writer) {
	mln_wire.u32_write(&self.width, w)
	mln_wire.u32_write(&self.height, w)
	mln_wire.f32_write(&self.pixel_ratio, w)
	mln_wire.bool_write(&self.sdf, w)
}

@(private)
style_image_info_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	mln_plugin.Style_Image_Info {
	value.width = mln_wire.u32_read(u32, r) or_return
	value.height = mln_wire.u32_read(u32, r) or_return
	value.pixel_ratio = mln_wire.f32_read(f32, r) or_return
	value.sdf = mln_wire.bool_read(bool, r) or_return
	return value, true
}

// The image `id` that `output` gives, and the recipe of one that the renderer
// draws. Fails, in temp memory, for an output past the limits, or that isn't
// another rendition of `old`, which may be nil. Takes ownership of `output` on
// every path. Returns memory from `allocator`.
@(private = "file")
sprite_output_register :: proc(
	output: Sprite_Output,
	id: string,
	old: ^mln_style.Style_Image,
	allocator: runtime.Allocator,
) -> (
	image: mln_style.Style_Image,
	recipe: Maybe([dynamic]u8),
	err: mln_style.Error,
) {
	output := output
	defer sprite_output_destroy(&output)
	logical :: proc(pixels: u32, ratio: f32) -> f32 {return f32(pixels) / ratio}
	size := mln_style.Size{output.info.width, output.info.height}
	ratio := output.info.pixel_ratio
	if mln_style.size_is_empty(size) ||
	   size.width > 4096 ||
	   size.height > 4096 ||
	   len(output.bytes) > 64 * 1024 * 1024 ||
	   !support.is_finite(ratio) ||
	   ratio <= 0 ||
	   !support.is_finite(logical(max(size.width, size.height), ratio)) {
		return {}, nil, mln_style.error_invalid_argument("invalid sprite dimensions or payload")
	}
	if old != nil {
		old_size := mln_style.style_image_size(old)
		width := logical(size.width, ratio) - logical(old_size.width, old.pixel_ratio)
		height := logical(size.height, ratio) - logical(old_size.height, old.pixel_ratio)
		if old.sdf != output.info.sdf || !(abs(width) < 0.001) || !(abs(height) < 0.001) {
			return {}, nil, mln_style.error_invalid_argument("sprite changed its logical dimensions or paint mode")
		}
	}
	source: mln_style.Style_Image_Source
	if output.render {
		source = size
	} else {
		if len(output.bytes) != int(size.width) * int(size.height) * 4 {
			return {}, nil, mln_style.error_invalid_argument("invalid sprite pixel length")
		}
		source = mln_style.Premultiplied_Image {
			size = size,
			data = output.bytes,
		}
		output.bytes = nil
	}
	image = mln_style.style_image_make(
		strings.clone(id, allocator),
		source,
		ratio,
		output.info.sdf,
		make(mln_style.Image_Stretches, allocator),
		make(mln_style.Image_Stretches, allocator),
		nil,
		nil,
		nil,
		allocator,
	) or_return
	if output.render {
		recipe = output.bytes
		output.bytes = nil
	}
	return image, recipe, nil
}

// How a preparation ended. Free it with `sprite_reply_destroy`.
@(private)
Sprite_Reply :: struct {
	input:     ^Shared_Sprite_Prepare, // Strong.
	// The file it was made from.
	data:      ^mln_wire.Shared_Bytes, // Strong; may be nil.
	output:    Sprite_Output, // Owned. Zero with an `err`.
	err:       mln_style.Error, // Owned.
	// Whether another try may mend a failure.
	retry:     bool,
	allocator: runtime.Allocator, // The error's.
}

@(private)
sprite_reply_destroy :: proc(self: ^Sprite_Reply) {
	support.arc_release(self.input)
	support.arc_release(self.data)
	sprite_output_destroy(&self.output)
	mln_style.error_destroy(&self.err, self.allocator)
	self^ = {}
}

// What the renderer draws an image with, after a lost device too.
@(private)
Sprite_Recipe :: struct {
	provider: ^Sprite_Provider, // Strong.
	bytes:    [dynamic]u8, // Owned.
}

// A failed try at an image.
@(private)
Sprite_Failure :: struct {
	scale:    u8,
	// The count of failures at the time, or `SPRITE_FAILURE_PERMANENT`.
	revision: u64,
}

// An image that was asked for.
@(private)
Sprite_Entry :: struct {
	image:   ^mln_style.Style_Image, // Strong; nil until it is made.
	recipe:  Maybe(Sprite_Recipe), // Owned.
	// The file, for a rendition at another scale.
	data:    ^mln_wire.Shared_Bytes, // Strong; may be nil.
	scale:   u8,
	failure: Maybe(Sprite_Failure),
	pending: support.Weak(Shared_Sprite_Prepare), // Weak.
}

@(private = "file")
sprite_entry_destroy :: proc(self: ^Sprite_Entry) {
	support.arc_release(self.image)
	sprite_entry_remove_recipe(self)
	support.arc_release(self.data)
	support.weak_release(&self.pending)
	self^ = {}
}

@(private = "file")
sprite_entry_remove_recipe :: proc(self: ^Sprite_Entry) {
	if recipe, ok := &self.recipe.?; ok {
		support.arc_release(recipe.provider.owner)
		delete(recipe.bytes)
	}
	self.recipe = nil
}

// The bytes that the entry holds besides itself.
@(private = "file", require_results)
sprite_entry_bytes :: proc(self: ^Sprite_Entry) -> int {
	held := 0
	if self.data != nil {
		held += len(self.data.bytes)
	}
	if recipe, ok := self.recipe.?; ok {
		held += len(recipe.bytes)
	}
	if self.image != nil {
		size := mln_style.style_image_size(self.image)
		held += int(size.width) * int(size.height) * 4
	}
	return held
}

// A collection that a plugin makes the images of.
@(private = "file")
Sprites_Plugin :: struct {
	collection: ^mln_style.Sprite_Collection, // Strong.
	provider:   ^Sprite_Provider, // Strong.
}

@(private = "file")
Sprites_Collection :: union #no_nil {
	Sprites_Plugin,
	^mln_style.Sprite_Font, // Strong.
}

// The collections of a style's sprite plugins and fonts, and the images that they
// made. Nil is allowed where a procedure only asks something of it.
@(private)
Sprites :: struct {
	collections: map[string]Sprites_Collection, // Owned, keys and values.
	pending:     [dynamic]support.Weak(Shared_Sprite_Prepare), // Owned; each Weak.
	entries:     map[string]Sprite_Entry, // Owned, keys and values.
	// The entries with a recipe, by their keys in `entries`.
	producers:   map[string]struct{}, // Owned.
	// About how many bytes the entries take.
	bytes:       int,
	// Counts the failures that another try may mend.
	failures:    u64,
	allocator:   runtime.Allocator,
}

// A layout's wait for sprites. Free it with `sprites_wait_destroy`.
@(private)
Sprites_Wait :: struct {
	// `Sprites.failures` when the wait began: an older failure is tried again.
	since: Maybe(u64),
	held:  [dynamic]^Shared_Sprite_Prepare, // Owned; each Strong.
}

@(private)
sprites_wait_destroy :: proc(self: ^Sprites_Wait) {
	for input in self.held {
		support.arc_release(input)
	}
	delete(self.held)
	self^ = {}
}

// Lets go of the preparations of images that `wants` lacks.
@(private)
sprites_wait_retain :: proc(self: ^Sprites_Wait, wants: ^Image_Dependencies) {
	kept := 0
	for input in self.held {
		if input.id in wants {
			self.held[kept] = input
			kept += 1
		} else {
			support.arc_release(input)
		}
	}
	resize(&self.held, kept)
}

// The id of an image's collection and its name there. Borrows `id`.
@(private = "file", require_results)
split_sprite_id :: proc(id: string) -> (collection, name: string) {
	colon := strings.index_byte(id, ':')
	if colon < 0 {
		return "default", id
	}
	return id[:colon], id[colon + 1:]
}

// The URL of the image `name` by the template `url`; not ok for a name that could
// lead out of the template's directory. Returns memory from `allocator`.
@(private = "file", require_results)
sprite_template_url :: proc(
	url: string,
	name: string,
	allocator := context.allocator,
) -> (
	expanded: string,
	ok: bool,
) {
	if url == "" || name == "" || strings.index_byte(name, 0) >= 0 {
		return
	}
	nested := strings.contains_any(name, "/\\")
	if nested && reads_local_files(url) {
		return
	}
	rest := name
	for part in strings.split_multi_iterate(&rest, {"/", "\\"}) {
		if part == "." || part == ".." {
			return
		}
	}
	// A copy, as `strings.replace_all` may return its input.
	replaced, allocated := strings.replace_all(
		url,
		"{name}",
		encode_component(name, context.temp_allocator),
		allocator,
	)
	return replaced if allocated else strings.clone(replaced, allocator), true
}

// The collections of `sprites`, without images. A plugin's whose type `registry`
// lacks is left out, with a warning. Returns memory from `allocator`; free it with
// `sprites_destroy`.
@(private, require_results)
sprites_create :: proc(sprites: []mln_style.Sprite, registry: ^Registry, allocator := context.allocator) -> ^Sprites {
	self := new(Sprites, allocator)
	self^ = {
		collections = make(map[string]Sprites_Collection, allocator),
		pending     = make([dynamic]support.Weak(Shared_Sprite_Prepare), allocator),
		entries     = make(map[string]Sprite_Entry, allocator),
		producers   = make(map[string]struct{}, allocator),
		allocator   = allocator,
	}
	for sprite in sprites {
		of: Sprites_Collection
		switch source in sprite.source {
		case string:
			continue
		case ^mln_style.Sprite_Font:
			of = support.arc_clone(source)
		case ^mln_style.Sprite_Collection:
			provider := registry_sprite_type(registry, source.kind)
			if provider == nil {
				support.log_event(.Warn, LOG_TARGET_STYLE, "Unknown sprite type", {"kind", support.Str(source.kind)})
				continue
			}
			of = Sprites_Plugin{support.arc_clone(source), support.arc_clone(provider)}
		}
		self.collections[strings.clone(sprite.id, allocator)] = of
	}
	return self
}

// Frees `self` too. Nil is allowed.
@(private)
sprites_destroy :: proc(self: ^Sprites) {
	if self == nil {
		return
	}
	for id, collection in self.collections {
		switch of in collection {
		case Sprites_Plugin:
			support.arc_release(of.collection)
			support.arc_release(of.provider.owner)
		case ^mln_style.Sprite_Font:
			support.arc_release(of)
		}
		delete(id, self.allocator)
	}
	delete(self.collections)
	for &input in self.pending {
		support.weak_release(&input)
	}
	delete(self.pending)
	delete(self.producers)
	for id, &entry in self.entries {
		sprite_entry_destroy(&entry)
		delete(id, self.allocator)
	}
	delete(self.entries)
	free(self, self.allocator)
}

// The entry of the image `id`, or nil. Nil is allowed. Borrowed: valid until the
// sprites change.
@(private, require_results)
sprites_entry :: proc(self: ^Sprites, id: string) -> ^Sprite_Entry {
	return &self.entries[id] if self != nil else nil
}

// The names of the style's font faces that the collections draw with, in temp memory.
// They borrow the collections. Nil is allowed.
@(private, require_results)
sprites_fonts :: proc(self: ^Sprites) -> []string {
	if self == nil {
		return nil
	}
	fonts := make([dynamic]string, context.temp_allocator)
	for _, of in self.collections {
		if font, is_font := of.(^mln_style.Sprite_Font); is_font {
			append(&fonts, font.family)
		}
	}
	return fonts[:]
}

// Whether `id` names an image of a collection. Nil is allowed.
@(private, require_results)
sprites_owns :: proc(self: ^Sprites, id: string) -> bool {
	if self == nil {
		return false
	}
	collection, _ := split_sprite_id(id)
	return collection in self.collections
}

// Whether the image `id` is yet to be made, or to be made at `scale`.
@(private, require_results)
sprites_needs :: proc(self: ^Sprites, id: string, scale: u8) -> bool {
	entry := sprites_entry(self, id)
	return entry == nil || entry.image == nil || (entry.scale < scale && entry.failure == nil)
}

// Forgets the preparations that ended. Whether that makes room for some that
// wait for it. Nil is allowed.
@(private)
sprites_sweep :: proc(self: ^Sprites) -> bool {
	if self == nil {
		return false
	}
	previous := len(self.pending)
	kept := 0
	for &input in self.pending {
		held := false
		if prepare := support.weak_upgrade(input); prepare != nil {
			entry := sprites_entry(self, prepare.id)
			held = entry != nil && entry.pending == input
			support.arc_release(prepare)
		}
		if held {
			self.pending[kept] = input
			kept += 1
		} else {
			support.weak_release(&input)
		}
	}
	resize(&self.pending, kept)
	return previous >= MAX_PENDING_SPRITES && kept < previous
}

// Ignores the answer to the preparation of `id`, which an image of the app took
// the place of. Nil is allowed.
@(private)
sprites_cancel :: proc(self: ^Sprites, id: string) {
	if entry := sprites_entry(self, id); entry != nil {
		support.weak_release(&entry.pending)
		entry.pending = {}
	}
}

// Drops the image `id` and doesn't make it again.
@(private)
sprites_reject :: proc(self: ^Sprites, id: string) {
	entry := sprites_entry(self, id)
	if entry == nil {
		return
	}
	self.bytes -= sprite_entry_bytes(entry)
	delete_key(&self.producers, id)
	sprite_entry_destroy(entry)
	entry.failure = Sprite_Failure{1, SPRITE_FAILURE_PERMANENT}
}

// Starts to make the images of `wants` that aren't there at their scales, but
// for those that `images` has. Whether `wait` has to wait for any: it holds the
// preparations. Adds the images that are text to `texts`, for the caller to resolve
// with the faces of `glyphs`.
@(private, require_results)
sprites_request :: proc(
	self: ^Sprites,
	wants: ^Image_Dependencies,
	images: ^Image_Map,
	wait: ^Sprites_Wait,
	resources: ^Layer_Resource_Store,
	cx: ^Load_Cx,
	glyphs: ^Glyph_Store,
	texts: ^Glyph_Image_Batch,
) -> bool {
	since, begun := wait.since.?
	if !begun {
		since = self.failures
		wait.since = since
	}
	held := make([dynamic]^Shared_Sprite_Prepare, self.allocator)
	// The images to start on, sorted, as the order of a map isn't the same in
	// every run.
	wanted := make([dynamic]string, context.temp_allocator)
	for id, want in wants {
		if mln_style.sorted_map_contains_key(images, id) {
			continue
		}
		if entry := sprites_entry(self, id); entry != nil {
			if entry.scale >= want.scale {
				continue
			}
			if failure, failed := entry.failure.?; failed && want.scale >= failure.scale && failure.revision > since {
				continue
			}
			if input := support.weak_upgrade(entry.pending); input != nil {
				append(&held, input)
				continue
			}
		}
		if sprites_owns(self, id) {
			append(&wanted, id)
		}
	}
	support.sort_unstable(wanted[:])
	deferred := false
	for id in wanted {
		prefix, name := split_sprite_id(id)
		collection := self.collections[prefix]
		if font, is_font := collection.(^mln_style.Sprite_Font); is_font {
			if text, has_text := mln_style.sprite_font_text(font, name); has_text {
				glyph_image_batch_add(texts, id, font.family, text, wants[id].scale, glyphs)
			}
			continue
		}
		of := collection.(Sprites_Plugin) or_continue
		input, started := sprites_start(self, id, of, name, wants[id].scale, resources, cx)
		if input != nil {
			append(&held, input)
		}
		deferred ||= !started
	}
	sprites_wait_destroy(&Sprites_Wait{held = wait.held})
	wait.held = held
	return deferred || len(held) > 0
}

// Starts to make the image `id`, which is `name` in the collection `of`: a strong
// reference to its preparation, or nil for one that the collection lacks or that failed.
// `started` is false where too many others are under way.
@(private = "file", require_results)
sprites_start :: proc(
	self: ^Sprites,
	id: string,
	of: Sprites_Plugin,
	name: string,
	scale: u8,
	resources: ^Layer_Resource_Store,
	cx: ^Load_Cx,
) -> (
	input: ^Shared_Sprite_Prepare,
	started: bool,
) {
	url, options: string
	has_url := true
	if asset, known := of.collection.assets[name]; known {
		url, has_url = asset.url.?
		options = asset.options
	} else {
		template, has_template := of.collection.template.?
		if !has_template {
			return nil, true
		}
		expanded, valid := sprite_template_url(template, name, context.temp_allocator)
		if !valid {
			return nil, true
		}
		url, options = expanded, of.collection.template_options
	}
	// Keeps the queue bounded across tiles. An end or a cancellation makes room,
	// and wakes the layouts that wait for it.
	if len(self.pending) >= MAX_PENDING_SPRITES {
		return nil, false
	}
	entry := sprites_add_entry(self, id)
	failure := Sprite_Failure{scale, SPRITE_FAILURE_PERMANENT}
	if len(options) > MAX_SPRITE_INPUT_BYTES || len(id) > MAX_SPRITE_INPUT_BYTES {
		entry.failure = failure
		return nil, true
	}
	prepare := Sprite_Prepare {
		provider           = support.arc_clone(of.provider),
		id                 = strings.clone(id, self.allocator),
		options            = strings.clone(options, self.allocator),
		scale              = scale,
		file               = has_url,
		data               = support.arc_clone(entry.data),
		contents_allocator = self.allocator,
	}
	input = support.arc_create(Shared_Sprite_Prepare{prepare = prepare}, proc(self: ^Shared_Sprite_Prepare) {
			sprite_prepare_destroy(&self.prepare)
		}, self.allocator)
	if !layer_resource_store_prepare_sprite(resources, input, url if has_url else nil, cx) {
		support.arc_release(input)
		entry.failure = failure
		return nil, true
	}
	support.weak_release(&entry.pending)
	entry.pending = support.arc_downgrade(input)
	append(&self.pending, support.arc_downgrade(input))
	return input, true
}

// The entry of the image `id`, a new one if there is none.
@(private = "file")
sprites_add_entry :: proc(self: ^Sprites, id: string) -> ^Sprite_Entry {
	if id not_in self.entries {
		self.entries[strings.clone(id, self.allocator)] = {}
		self.bytes += len(id) + size_of(Sprite_Entry)
	}
	return &self.entries[id]
}

// Takes in what `reply` says of its image, unless another preparation took its
// place. Takes what it keeps out of `reply`, which the caller destroys. The error,
// of a failure that it noted, lives in temp memory or in `reply`.
@(private)
sprites_receive :: proc(self: ^Sprites, reply: ^Sprite_Reply) -> (received: bool, err: mln_style.Error) {
	input := reply.input
	entry := sprites_entry(self, input.id)
	if entry == nil || entry.pending.ptr != input {
		return false, nil
	}
	support.weak_release(&entry.pending)
	entry.pending = {}
	output := reply.output
	reply.output = {}
	if reply.err != nil {
		err = reply.err
		sprites_fail(self, entry, input.scale, reply.retry)
		return true, err
	}
	return true, sprites_publish(self, input.id, input.scale, output, input.provider, reply.data)
}

@(private = "file")
sprites_fail :: proc(self: ^Sprites, entry: ^Sprite_Entry, scale: u8, retry: bool) {
	self.failures += 1
	entry.failure = Sprite_Failure{scale, self.failures if retry else SPRITE_FAILURE_PERMANENT}
}

// Keeps `output`, a text drawn as the image `id` at `scale`, or notes that it can't
// be drawn without one. Takes ownership of `output`. The error lives in temp memory.
@(private)
sprites_publish_text :: proc(
	self: ^Sprites,
	id: string,
	scale: u8,
	output: Maybe(Sprite_Output),
) -> (
	err: mln_style.Error,
) {
	drawn, ok := output.?
	if !ok {
		sprites_fail(self, sprites_add_entry(self, id), scale, false)
		return mln_style.error_failed("font image has missing glyphs or no ink")
	}
	return sprites_publish(self, id, scale, drawn, nil, nil)
}

// Keeps what `provider`, which is nil for a text, made of the image `id` at `scale`
// from the file `data`, which may be nil and which it takes a reference to. Takes
// ownership of `output` on every path. The error, for an output that it can't use,
// lives in temp memory.
@(private = "file")
sprites_publish :: proc(
	self: ^Sprites,
	id: string,
	scale: u8,
	output: Sprite_Output,
	provider: ^Sprite_Provider,
	data: ^mln_wire.Shared_Bytes,
) -> (
	err: mln_style.Error,
) {
	entry := sprites_add_entry(self, id)
	image, recipe, register_err := sprite_output_register(output, id, entry.image, self.allocator)
	if register_err != nil {
		sprites_fail(self, entry, scale, false)
		return register_err
	}
	self.bytes -= sprite_entry_bytes(entry)
	support.arc_release(entry.image)
	sprite_entry_remove_recipe(entry)
	old_data := entry.data
	// An SDF serves every scale, and needs no file for another.
	entry.scale = max(u8) if image.sdf else scale
	entry.data = nil if image.sdf else support.arc_clone(data)
	support.arc_release(old_data)
	entry.image = support.arc_create(image, mln_style.style_image_destroy, self.allocator)
	entry.failure = nil
	if bytes_, renders := recipe.?; renders {
		entry.recipe = Sprite_Recipe {
			provider = support.arc_clone(provider),
			bytes    = bytes_,
		}
		key, _, _, _ := map_entry(&self.entries, id)
		self.producers[key^] = {}
	} else {
		delete_key(&self.producers, id)
	}
	self.bytes += sprite_entry_bytes(entry)
	return nil
}

// The ids of the images that `used` lacks and that nothing waits for. In temp
// memory; they borrow the entries.
@(private, require_results)
sprites_unused :: proc(self: ^Sprites, used: ^map[string]struct{}) -> []string {
	unused := make([dynamic]string, context.temp_allocator)
	for id, entry in self.entries {
		pending := entry.pending.header
		if id not_in used && (pending == nil || support.arc_strong_count(pending) == 0) {
			append(&unused, id)
		}
	}
	return unused[:]
}

// Forgets the image `id`, which may be the entry's own key.
@(private)
sprites_remove :: proc(self: ^Sprites, id: string) {
	delete_key(&self.producers, id)
	key, entry := delete_key(&self.entries, id)
	self.bytes -= sprite_entry_bytes(&entry) + len(key) + size_of(Sprite_Entry)
	sprite_entry_destroy(&entry)
	delete(key, self.allocator)
}
