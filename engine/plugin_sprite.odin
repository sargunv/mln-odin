package mln_engine

// The hosts of sprite plugins: the interface that the image store and the
// renderer call, and its adapter for a plugin of this process. The C plugin ABI
// has one of its own. Both record into one of the engine's draw groups.

import "base:runtime"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

// A registered sprite type.
//
// An interface, embedded in its implementation, which `owner` counts the
// references to. Crosses threads.
Sprite_Provider :: struct {
	owner:        ^support.Arc, // the implementation's header
	// The type's name in a style. Borrowed: valid while the provider lives.
	name:         string,
	using vtable: ^Sprite_Provider_VTable,
}

Sprite_Provider_VTable :: struct {
	// Makes the image of `request` on a worker. Returns memory from `allocator`
	// (`mln_plugin.prepared_sprite_destroy`); the error lives in temp memory.
	prepare: proc(
		self: ^Sprite_Provider,
		request: ^mln_plugin.Sprite_Request,
		allocator: runtime.Allocator,
	) -> (
		prepared: mln_plugin.Prepared_Sprite,
		err: mln_plugin.Error,
	),
	// Makes what draws an image that `prepare` answered with `recipe`, which it
	// borrows, on the render thread. Returns memory from `allocator`; the error
	// lives in temp memory.
	create:  proc(
		self: ^Sprite_Provider,
		info: mln_plugin.Style_Image_Info,
		recipe: []u8,
		allocator: runtime.Allocator,
	) -> (
		renderer: ^Sprite_Renderer,
		err: mln_plugin.Error,
	),
}

// Draws one image of a sprite provider, on the render thread.
//
// An interface, embedded in its implementation. Free it with `destroy`.
Sprite_Renderer :: struct {
	using vtable: ^Sprite_Renderer_VTable,
}

Sprite_Renderer_VTable :: struct {
	// Draws the image at `time_point_ns` into `group`, or returns its pixels from
	// `allocator`. The error lives in temp memory.
	render:  proc(
		self: ^Sprite_Renderer,
		time_point_ns: Maybe(i64),
		resources: ^Resources,
		group: ^Group,
		allocator: runtime.Allocator,
	) -> (
		result: Sprite_Result,
		err: mln_plugin.Error,
	),
	destroy: proc(self: ^Sprite_Renderer),
}

// A frame of a `Sprite_Renderer`.
Sprite_Result :: struct {
	// Top-first premultiplied RGBA8; nil for a frame that drew.
	pixels:   Maybe([]u8), // Owned.
	// When the next frame is due; nil for an image that stays as it is.
	delay_ns: Maybe(u64),
}

// A sprite plugin of this process. Crosses threads.
@(private = "file")
Plugin_Sprite_Provider :: struct {
	using arc:       support.Arc,
	sprite_provider: Sprite_Provider,
	plugin:          support.Erased, // Owned.
	table:           ^mln_plugin.Sprite_Plugin_Type(struct {}, support.Erased), // Borrowed: valid while `plugin` lives.
}

@(private = "file", rodata)
plugin_sprite_provider_vtable := Sprite_Provider_VTable {
	prepare = plugin_sprite_provider_prepare,
	create  = plugin_sprite_provider_create_renderer,
}

// Takes ownership of `plugin`. Returns a strong reference from `allocator`,
// which must be thread-safe.
@(private, require_results)
plugin_sprite_provider_make :: proc(
	plugin: support.Erased,
	table: ^mln_plugin.Sprite_Plugin_Type(struct {}, support.Erased),
	allocator := context.allocator,
) -> ^Sprite_Provider {
	self := support.arc_create(
		Plugin_Sprite_Provider{plugin = plugin, table = table},
		proc(self: ^Plugin_Sprite_Provider) {
			support.erased_destroy(&self.plugin)
		},
		allocator,
	)
	self.sprite_provider = {
		owner  = &self.arc,
		name   = table.name,
		vtable = &plugin_sprite_provider_vtable,
	}
	return &self.sprite_provider
}

@(private = "file")
plugin_sprite_provider_prepare :: proc(
	self: ^Sprite_Provider,
	request: ^mln_plugin.Sprite_Request,
	allocator: runtime.Allocator,
) -> (
	prepared: mln_plugin.Prepared_Sprite,
	err: mln_plugin.Error,
) {
	provider := container_of(self, Plugin_Sprite_Provider, "sprite_provider")
	return provider.table.prepare((^struct{})(provider.plugin.ptr), request, allocator)
}

@(private = "file")
plugin_sprite_provider_create_renderer :: proc(
	self: ^Sprite_Provider,
	info: mln_plugin.Style_Image_Info,
	recipe: []u8,
	allocator: runtime.Allocator,
) -> (
	renderer: ^Sprite_Renderer,
	err: mln_plugin.Error,
) {
	context.allocator = allocator // the plugin's box of the instance comes from it
	provider := container_of(self, Plugin_Sprite_Provider, "sprite_provider")
	if provider.table.create_instance == nil {
		return nil, mln_plugin.sprite_plugin_only_returns_pixels()
	}
	instance := provider.table.create_instance((^struct{})(provider.plugin.ptr), info, recipe) or_return
	made := new(Plugin_Sprite_Renderer, allocator)
	made^ = {
		sprite_renderer = {vtable = &plugin_sprite_renderer_vtable},
		instance = instance,
		provider = support.arc_clone(self),
		allocator = allocator,
	}
	return &made.sprite_renderer, nil
}

// An instance of a sprite plugin of this process.
@(private = "file")
Plugin_Sprite_Renderer :: struct {
	sprite_renderer: Sprite_Renderer,
	instance:        support.Erased, // Owned.
	provider:        ^Sprite_Provider, // Strong. It has the instance's procs.
	allocator:       runtime.Allocator, // the box's
}

@(private = "file", rodata)
plugin_sprite_renderer_vtable := Sprite_Renderer_VTable {
	render  = plugin_sprite_renderer_render,
	destroy = plugin_sprite_renderer_destroy,
}

@(private = "file")
plugin_sprite_renderer_render :: proc(
	self: ^Sprite_Renderer,
	time_point_ns: Maybe(i64),
	resources: ^Resources,
	group: ^Group,
	allocator: runtime.Allocator,
) -> (
	result: Sprite_Result,
	err: mln_plugin.Error,
) {
	renderer := container_of(self, Plugin_Sprite_Renderer, "sprite_renderer")
	table := container_of(renderer.provider, Plugin_Sprite_Provider, "sprite_provider").table
	res := engine_resources_make(resources)
	lent: Group_Draw_Group_Backend
	cx := mln_plugin.sprite_render_cx_make(time_point_ns, &res.resources_backend, lend_group(&lent, group), allocator)
	defer mln_plugin.sprite_render_cx_destroy(&cx)
	table.instance_type.render(&renderer.instance, &cx) or_return
	result.pixels, result.delay_ns = mln_plugin.sprite_render_cx_finish(&cx) or_return
	return result, nil
}

@(private = "file")
plugin_sprite_renderer_destroy :: proc(self: ^Sprite_Renderer) {
	renderer := container_of(self, Plugin_Sprite_Renderer, "sprite_renderer")
	support.erased_destroy(&renderer.instance)
	support.arc_release(renderer.provider.owner)
	free(renderer, renderer.allocator)
}

// Checks the name of a sprite type. The error lives in temp memory.
validate_sprite_type :: proc(name: string) -> mln_plugin.Error {
	invalid := name == "font" || name == "" || len(name) > 127 || strings.contains_rune(name, 0)
	for char in name {
		invalid ||= support.is_whitespace(char)
	}
	if invalid {
		return mln_plugin.error_invalid_argument("invalid sprite type name")
	}
	return nil
}
