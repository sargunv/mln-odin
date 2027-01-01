package mln_plugin_sdk

// Used only in generic bodies, which a library check does not type-check;
// `@(require)` keeps it from reading as unused there.
@(require) import "base:runtime"
import "core:slice"
import "mln:support"

// On-demand images: a sprite plugin makes the images of a sprite collection
// when a layer uses them, one for all uses of a style image's name.

// One named asset to prepare on a worker. The host expands and fetches the URL.
Sprite_Request :: struct {
	name:    string, // Borrowed: valid until `prepare` returns.
	// The asset's options as JSON, without the URL.
	options: string, // Borrowed: valid until `prepare` returns.
	// The file's bytes; nil for an asset without a URL.
	data:    Maybe([]u8), // Borrowed: valid until `prepare` returns.
	// Requested physical pixels per logical pixel. A provider can cap this.
	density: f32,
}

// Physical dimensions divided by the actual pixel ratio must give the same
// logical size at every density. SDFs store distance in alpha.
Prepared_Sprite :: union #no_nil {
	Prepared_Sprite_Pixels,
	Prepared_Sprite_Render,
}
// Top-first premultiplied RGBA8.
Prepared_Sprite_Pixels :: struct {
	info: Style_Image_Info,
	rgba: []u8, // Owned.
}
// Portable input to `Sprite_Plugin_Type.create_instance`, also used after
// device loss.
Prepared_Sprite_Render :: struct {
	info:   Style_Image_Info,
	recipe: []u8, // Owned.
}

// Frees the bytes, which came from `allocator`.
prepared_sprite_destroy :: proc(self: ^Prepared_Sprite, allocator := context.allocator) {
	switch prepared in self {
	case Prepared_Sprite_Pixels:
		delete(prepared.rgba, allocator)
	case Prepared_Sprite_Render:
		delete(prepared.recipe, allocator)
	}
	self^ = {}
}

// A provider of a sprite type, as a typed table over the plugin type `P` and
// the type `I` of its instances. Register it with
// `plugin_registrar_add_sprite_plugin`.
//
// Its procs on `P` run on any thread, and on several at once.
Sprite_Plugin_Type :: struct($P, $I: typeid) {
	// The type that names it in a style's sprite array, unique within a
	// registry. Borrowed: valid as long as the table.
	name:            string,
	// The table of the plugin's instances. nil for a provider that only returns
	// pixels.
	instance_type:   ^Sprite_Instance_Type(I),
	// Runs on a worker, which may be another wasm instance. Returns memory from
	// `allocator` (`prepared_sprite_destroy`).
	prepare:         proc(
		plugin: ^P,
		request: ^Sprite_Request,
		allocator: runtime.Allocator,
	) -> (
		prepared: Prepared_Sprite,
		err: Error,
	),
	// Runs on the renderer, and only for a `Prepared_Sprite_Render`, whose
	// `recipe` it borrows. nil: fails, as the provider only returns pixels.
	create_instance: proc(plugin: ^P, info: Style_Image_Info, recipe: []u8) -> (instance: I, err: Error),
	// nil when `P` owns nothing.
	destroy:         proc(plugin: ^P),
}

// One rendition of an image on one renderer, as a typed table over the instance
// type `I`.
Sprite_Instance_Type :: struct($I: typeid) {
	// A successful call supplies a complete image. Without a repaint request it
	// remains still.
	render:  proc(instance: ^I, cx: ^Sprite_Render_Cx) -> Error,
	// nil when `I` owns nothing.
	destroy: proc(instance: ^I),
}

// The error of a plugin without `create_instance`.
@(require_results)
sprite_plugin_only_returns_pixels :: proc() -> Error {
	return error_unsupported("this provider only returns pixels")
}

// One image-local frame. Draws use +Y up in clip space and blend over
// transparent black in order. Use local UVs for effects, since the backing
// texture's origin is unspecified. Never stored: valid until `render` returns.
Sprite_Render_Cx :: struct {
	// The frame's time in nanoseconds; nil without a clock, as in a still.
	time_point_ns: Maybe(i64),
	// Creates the programs, buffers, textures and meshes that the draws use.
	resources:     ^Resources, // Borrowed: valid until `render` returns.
	// For hosts: what `sprite_render_cx_finish` reads.
	group:         ^Draw_Group, // Borrowed: valid until `render` returns.
	drew:          bool,
	pixels:        Maybe([]u8), // Owned.
	delay_ns:      Maybe(u64),
	allocator:     runtime.Allocator, // `pixels`'.
}

// For hosts. A frame that wrote pixels owns them in memory from `allocator`:
// `sprite_render_cx_finish` hands them out.
@(require_results)
sprite_render_cx_make :: proc(
	time_point_ns: Maybe(i64),
	resources: ^Resources,
	group: ^Draw_Group,
	allocator := context.allocator,
) -> Sprite_Render_Cx {
	return {time_point_ns = time_point_ns, resources = resources, group = group, allocator = allocator}
}

// Draws `mesh` after the frame's earlier draws, without depth and clipping.
sprite_render_cx_draw :: proc(cx: ^Sprite_Render_Cx, mesh: ^Mesh, blocks: [][]u8) -> (err: Error) {
	if cx.pixels != nil {
		return error_invalid_argument("a sprite frame already has pixels")
	}
	cx.group->push(mesh, Draw_Options{depth = Depth_Mode_Off{}}, blocks) or_return
	cx.drew = true
	return nil
}

// Supplies one complete top-first premultiplied RGBA8 frame, a copy of `rgba`.
sprite_render_cx_write_pixels :: proc(cx: ^Sprite_Render_Cx, rgba: []u8) -> (err: Error) {
	if cx.drew || cx.pixels != nil {
		return error_invalid_argument("a sprite frame already has output")
	}
	cx.pixels = slice.clone(rgba, cx.allocator)
	return nil
}

// Asks for another frame on the next vsync (in continuous mode).
sprite_render_cx_request_repaint :: proc(cx: ^Sprite_Render_Cx) {
	sprite_render_cx_request_repaint_after_ns(cx, 0)
}

// Wakes after this delay from the frame time, while in use in continuous mode.
// The earliest request wins.
sprite_render_cx_request_repaint_after_ns :: proc(cx: ^Sprite_Render_Cx, delay_ns: u64) {
	cx.delay_ns = min(cx.delay_ns.? or_else delay_ns, delay_ns)
}

// For hosts, once `render` returned. The pixels are nil for a frame that drew;
// the caller owns them (`delete(pixels, cx.allocator)`). Fails for a frame
// without output. Nothing is left to free in `cx`, also after an error.
sprite_render_cx_finish :: proc(cx: ^Sprite_Render_Cx) -> (pixels: Maybe([]u8), delay_ns: Maybe(u64), err: Error) {
	if !cx.drew && cx.pixels == nil {
		return nil, nil, error_invalid_argument("empty sprite frame")
	}
	pixels = cx.pixels
	cx.pixels = nil
	return pixels, cx.delay_ns, nil
}

// For hosts. Frees what a frame wrote before `render` failed.
sprite_render_cx_destroy :: proc(cx: ^Sprite_Render_Cx) {
	delete(cx.pixels.? or_else nil, cx.allocator)
	cx^ = {}
}

// The box `sprite_plugin_erase` makes: a sprite plugin and the erased twin of
// its table, as an instance crosses in a box.
@(private = "file")
Sprite_Plugin_Box :: struct($P, $I: typeid) {
	plugin:          P, // Owned. First: `support.Erased.ptr` points at it.
	table:           ^Sprite_Plugin_Type(P, I), // Borrowed: valid while the plugin is registered.
	erased:          Sprite_Plugin_Type(struct {}, support.Erased),
	erased_instance: Sprite_Instance_Type(support.Erased),
}

// The box that `Sprite_Plugin_Box.erased` hands an instance out in.
@(private = "file")
Sprite_Instance_Box :: struct($I: typeid) {
	instance: I, // Owned. First: `support.Erased.ptr` points at it.
	table:    ^Sprite_Instance_Type(I), // Borrowed: valid while the plugin is registered.
}

// Boxes `plugin` in memory from `allocator`, with the erased twin of `table`,
// whose nil procs stay nil. Takes ownership of `plugin`; free the result with
// `support.erased_destroy`.
@(private = "file")
@(require_results)
sprite_plugin_erase :: proc(
	plugin: $P,
	table: ^Sprite_Plugin_Type(P, $I),
	allocator: runtime.Allocator,
) -> support.Erased {
	Erased_Type :: Sprite_Plugin_Type(struct {}, support.Erased)
	Plugin_Box :: Sprite_Plugin_Box(P, I)
	Instance_Box :: Sprite_Instance_Box(I)
	#assert(offset_of(Plugin_Box, plugin) == 0)
	#assert(offset_of(Instance_Box, instance) == 0)
	#assert(size_of(Sprite_Plugin_Type(P, I)) == size_of(Erased_Type))

	destroy_plugin :: proc(box: ^Plugin_Box) {
		if box.table.destroy != nil {
			box.table.destroy(&box.plugin)
		}
	}
	destroy_instance :: proc(box: ^Instance_Box) {
		if box.table.destroy != nil {
			box.table.destroy(&box.instance)
		}
	}

	erased := support.erased_make(Plugin_Box{plugin = plugin, table = table}, destroy_plugin, allocator)
	erased.type = P // The plugin is the box's first field.
	box := (^Plugin_Box)(erased.ptr)

	// The procs that aren't replaced differ only in what `plugin` points at.
	box.erased = (^Erased_Type)(table)^
	box.erased.instance_type = &box.erased_instance
	if table.create_instance != nil {
		// The instance's box comes from the calling host's `context.allocator`.
		box.erased.create_instance = proc(
			plugin: ^struct{},
			info: Style_Image_Info,
			recipe: []u8,
		) -> (
			instance: support.Erased,
			err: Error,
		) {
			self := (^Plugin_Box)(plugin)
			value := self.table.create_instance(&self.plugin, info, recipe) or_return
			instance = support.erased_make(
				Instance_Box{instance = value, table = self.table.instance_type},
				destroy_instance,
			)
			instance.type = I // The instance is the box's first field.
			return instance, nil
		}
	}
	box.erased_instance.render = proc(instance: ^support.Erased, cx: ^Sprite_Render_Cx) -> Error {
		self := (^Instance_Box)(instance.ptr)
		return self.table.render(&self.instance, cx)
	}
	box.erased_instance.destroy = support.erased_destroy
	return erased
}

// Registers the sprite type of `plugin`, described by `table`, unique within the
// registry. Takes ownership of `plugin`, boxing it in
// `support.process_allocator()` memory for the host, and borrows `table` for as
// long as the host keeps the plugin. Fails with a host that has none.
plugin_registrar_add_sprite_plugin :: proc(
	registrar: ^Plugin_Registrar,
	plugin: $P,
	table: ^Sprite_Plugin_Type(P, $I),
) -> (
	err: Error,
) {
	erased := sprite_plugin_erase(plugin, table, support.process_allocator())
	if registrar.add_sprite_plugin == nil {
		support.erased_destroy(&erased)
		return error_unsupported("sprite plugins are unavailable")
	}
	box := (^Sprite_Plugin_Box(P, I))(erased.ptr)
	return registrar->add_sprite_plugin(erased, &box.erased)
}
