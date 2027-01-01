// Package mln_ffi_plugin_c turns a plugin written against `mln:plugin_sdk` into
// a native shared library (`.so`, `.dylib`, `.dll`) that any host of the Plugin
// ABI can load.
//
// It takes each kind of plugin that the SDK describes:
// `mln_plugin.Layer_Plugin_Type`, `mln_plugin.Sprite_Plugin_Type`,
// `mln_plugin.Expression_Plugin_Type`, `mln_plugin.Projection_Plugin_Type`,
// `mln_plugin.Style_Member_Type` and `mln_plugin.Feature_Transform_Type`. The library and its host share no
// memory: what a plugin asks of its host crosses as bytes, through the function
// table that the host hands over.
//
// The package needs neither the engine nor `libmaplibre_native_c`, and links no
// symbol of the latter. It exports no symbol itself. A plugin library exports
// its entry point as `mln_plugin_entry`, or under the symbol name that its host
// loads, with this wrapper, where `register` is the plugin's own
// `proc(registrar: ^mln_plugin_c.Plugin_Registrar) -> mln_plugin.Error`:
//
//	@(export, link_name = "mln_plugin_entry")
//	mln_plugin_entry :: proc "c" (
//		host: ^mln_plugin_abi.Plugin_Host,
//		user_data: rawptr,
//		config: mln_plugin_abi.Buffer_View,
//		out_diagnostic: ^mln_plugin_abi.Diagnostic,
//	) -> mln_plugin_abi.Status {
//		context = support.thread_context(support.process_allocator())
//		return mln_plugin_c.run_native_entry(host, user_data, config, out_diagnostic, register)
//	}
package mln_ffi_plugin_c

import mln_plugin "mln:plugin_sdk"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Registration surface passed to a plugin's entry proc (`run_native_entry`).
//
// It implements the SDK's `mln_plugin.Plugin_Registrar`, so a plugin package's
// `register(registrar: ^mln_plugin.Plugin_Registrar)` takes it as is.
Plugin_Registrar :: struct {
	using plugin_registrar: mln_plugin.Plugin_Registrar,
	host:                   Host_Client,
	// Opaque configuration bytes supplied by the host when loading this plugin.
	config:                 []u8, // Borrowed: valid until the entry proc returns.
}

@(private = "file", rodata)
plugin_registrar_vtable := mln_plugin.Plugin_Registrar_VTable {
	add_sprite_plugin            = plugin_registrar_add_sprite_plugin,
	add_layer_plugin             = plugin_registrar_add_layer_plugin,
	add_expression_plugin        = plugin_registrar_add_expression_plugin,
	add_projection_plugin        = plugin_registrar_add_projection_plugin,
	add_member_plugin            = plugin_registrar_add_member_plugin,
	add_feature_transform_plugin = plugin_registrar_add_feature_transform_plugin,
}

// Borrows `config`.
@(private, require_results)
plugin_registrar_make :: proc(host: Host_Client, config: []u8) -> Plugin_Registrar {
	return {plugin_registrar = {vtable = &plugin_registrar_vtable}, host = host, config = config}
}

// Configuration bytes decoded as UTF-8, or an error if not valid UTF-8.
// Borrowed: valid until the entry proc returns.
plugin_registrar_config_str :: proc(self: ^Plugin_Registrar) -> (config: string, err: mln_plugin.Error) {
	if _, ok := support.utf8_validate(self.config); !ok {
		return "", mln_plugin.error_invalid_argument("plugin config is not valid UTF-8")
	}
	return string(self.config), nil
}

// Configuration bytes parsed as JSON; `ok` is false when they are empty. The
// value is from `allocator`; free it with `serde_json.value_destroy`.
plugin_registrar_config_json :: proc(
	self: ^Plugin_Registrar,
	allocator := context.allocator,
) -> (
	value: serde_json.Value,
	ok: bool,
	err: mln_plugin.Error,
) {
	if len(self.config) == 0 {
		return nil, false, nil
	}
	json_err: serde_json.Error
	value, json_err = serde_json.from_slice(self.config, allocator)
	if json_err != nil {
		return nil, false, mln_plugin.error_invalid_argumentf(
			"invalid plugin config JSON: %s",
			serde_json.error_text(json_err),
		)
	}
	return value, true, nil
}

// Registers a custom layer plugin `P`, described by `table`, with the host.
// Takes ownership of `plugin`.
plugin_registrar_register_layer :: proc(
	self: ^Plugin_Registrar,
	plugin: $P,
	table: ^mln_plugin.Layer_Plugin_Type(P, $I, $R),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_layer_plugin(&self.plugin_registrar, plugin, table)
}

// Registers a custom expression plugin `P`, described by `table`, with the
// host. Takes ownership of `plugin`.
plugin_registrar_register_expression :: proc(
	self: ^Plugin_Registrar,
	plugin: $P,
	table: ^mln_plugin.Expression_Plugin_Type(P),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_expression_plugin(&self.plugin_registrar, plugin, table)
}

// Registers a custom projection plugin `P`, described by `table`, with the
// host. Takes ownership of `plugin`.
plugin_registrar_register_projection :: proc(
	self: ^Plugin_Registrar,
	plugin: $P,
	table: ^mln_plugin.Projection_Plugin_Type(P),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_projection_plugin(&self.plugin_registrar, plugin, table)
}

// Registers a custom style extension member `M`, described by `table`, with the
// host. Takes ownership of `member`.
plugin_registrar_register_member :: proc(
	self: ^Plugin_Registrar,
	member: $M,
	table: ^mln_plugin.Style_Member_Type(M),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_member_plugin(&self.plugin_registrar, member, table)
}

// Registers a custom tile-layout feature transform `T`, described by `table`,
// with the host. Takes ownership of `transform`.
plugin_registrar_register_feature_transform :: proc(
	self: ^Plugin_Registrar,
	transform: $T,
	table: ^mln_plugin.Feature_Transform_Type(T),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_feature_transform_plugin(&self.plugin_registrar, transform, table)
}

// Registers a sprite plugin `P`, described by `table`, with the host. Takes
// ownership of `plugin`.
plugin_registrar_register_sprite :: proc(
	self: ^Plugin_Registrar,
	plugin: $P,
	table: ^mln_plugin.Sprite_Plugin_Type(P, $I),
) -> (
	err: mln_plugin.Error,
) {
	return mln_plugin.plugin_registrar_add_sprite_plugin(&self.plugin_registrar, plugin, table)
}

// Returns the host's current monotonic clock timestamp in nanoseconds on the
// same epoch as `mln_plugin.Frame_Info.time_point_ns`.
plugin_registrar_clock_now_ns :: proc(self: ^Plugin_Registrar) -> (now_ns: i64, err: mln_plugin.Error) {
	return host_client_clock_now_ns(self.host)
}

@(private = "file")
plugin_registrar_add_sprite_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Sprite_Plugin_Type(struct {}, support.Erased),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Plugin_Registrar, "plugin_registrar")
	return register_sprite(self.host, plugin, table)
}

@(private = "file")
plugin_registrar_add_layer_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Layer_Plugin_Type(struct {}, support.Erased, support.Erased),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Plugin_Registrar, "plugin_registrar")
	return register_layer(self.host, plugin, table)
}

@(private = "file")
plugin_registrar_add_expression_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Expression_Plugin_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Plugin_Registrar, "plugin_registrar")
	return register_expression(self.host, plugin, table)
}

@(private = "file")
plugin_registrar_add_projection_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	plugin: support.Erased,
	table: ^mln_plugin.Projection_Plugin_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Plugin_Registrar, "plugin_registrar")
	return register_projection(self.host, plugin, table)
}

@(private = "file")
plugin_registrar_add_member_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	member: support.Erased,
	table: ^mln_plugin.Style_Member_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Plugin_Registrar, "plugin_registrar")
	return register_member(self.host, member, table)
}

@(private = "file")
plugin_registrar_add_feature_transform_plugin :: proc(
	registrar: ^mln_plugin.Plugin_Registrar,
	transform: support.Erased,
	table: ^mln_plugin.Feature_Transform_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	self := container_of(registrar, Plugin_Registrar, "plugin_registrar")
	return register_feature_transform(self.host, transform, table)
}

// Returns the current monotonic clock timestamp in nanoseconds of the host that
// is calling into the plugin, on the same epoch as
// `mln_plugin.Frame_Info.time_point_ns`.
//
// `ok` is false outside of a plugin's entry point and callbacks, and when the
// host call fails.
@(require_results)
clock_now_ns :: proc() -> (now_ns: i64, ok: bool) {
	client := active_host.? or_return
	now, err := host_client_clock_now_ns(client)
	return now, err == nil
}
