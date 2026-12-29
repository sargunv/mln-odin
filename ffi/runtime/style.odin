package mln_ffi_runtime

import "base:runtime"
import "core:strings"
import "core:time"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// Whether a video source's video plays or pauses.
Video_Playback :: enum {
	Playing,
	Paused,
}

// Changes to a video source for `map_update_video_source`.
Video_Source_Update :: struct {
	coordinates: Maybe([4]mln_style.Lat_Lng),
	playback:    Maybe(Video_Playback),
	position:    Maybe(time.Duration),
}

// Fails the commands of `resolvers` as cancelled, for `reason`. Takes ownership
// of the resolvers; the caller frees the list.
@(private = "file")
cancel_commands :: proc(outbox: ^Outbox, resolvers: []Resolver(Applied), reason: string) {
	for resolver in resolvers {
		outbox_resolve(outbox, resolver, Applied{}, mln_style.error_cancelled(reason))
	}
}

// Cancels the GeoJSON data that waits for sources that left the style.
@(private)
reconcile :: proc(entry: ^Map_Entry, outbox: ^Outbox) {
	resolvers := mln_builtins.coalesced_geo_json_reconcile(&entry.geojson_updates, &entry.map_)
	cancel_commands(outbox, resolvers, "the source left the style before its data was ready")
	delete(resolvers, entry.geojson_updates.allocator)
}

// Cancels the GeoJSON data that waits for a released map's sources, before
// its release completes.
@(private)
release :: proc(entry: ^Map_Entry, outbox: ^Outbox) {
	resolvers := mln_builtins.coalesced_geo_json_drain_all(&entry.geojson_updates)
	cancel_commands(outbox, resolvers, "the map was released before the data was ready")
	delete(resolvers, entry.geojson_updates.allocator)
}

// Global state

// Sets the value `name` that the style's `global-state` expressions
// read, from JSON. See `mln_style.style_set_global_state_property_json`.
map_set_global_state_property :: proc(
	self: ^Map,
	name: string,
	json_: string,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	texts := command_texts_make(self, {name, json_, ""})
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_set_global_state_property(call.map_, c_.texts[0], c_.texts[1])
			}, command_texts_destroy, texts.allocator))
}

// The style's global state as a JSON object.
map_global_state :: proc(self: ^Map, reply: Reply(string)) -> (err: mln_style.Error) {
	return map_query(self, reply, support.task_from_proc(proc(call: ^Map_Call(string)) {
			call.value = mln_style.style_global_state_json(&call.map_.style.style)
		}), result_text_destroy)
}

// Invalidates host-dependent (`mln_style.Dependency.Host`) expression functions so
// affected layers re-evaluate and affected sources re-lay out. An empty
// list invalidates all host-dependent functions. Borrows `names` and copies
// them.
map_invalidate_expression_functions :: proc(
	self: ^Map,
	names: []string,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	allocator := self.handle.shared.arc.allocator
	copied := make([dynamic]string, 0, len(names), allocator)
	for name in names {
		append(&copied, strings.clone(name, allocator))
	}
	return map_command(
		self,
		reply,
		support.task_make(copied, proc(names: ^[dynamic]string, call: ^Map_Call(struct {})) {
				mln_engine.map_invalidate_expression_functions(call.map_, names[:])
			}, proc(names: ^[dynamic]string) {
				for name in names {
					delete(name, names.allocator)
				}
				delete(names^)
			}, allocator),
	)
}

// Sources

// A source of the style as a style JSON source object, or nil when
// the style has no such source. See `mln_style.source_serialize`.
map_style_source_json :: proc(self: ^Map, source_id: string, reply: Reply(Maybe(string))) -> (err: mln_style.Error) {
	texts := command_texts_make(self, {source_id, "", ""})
	return map_query(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(Maybe(string))) {
				if text, ok := mln_engine.map_source_json(call.map_, c_.texts[0]); ok {
					call.value = text
				}
			}, command_texts_destroy, texts.allocator), result_maybe_text_destroy)
}

// The style's sources as a JSON object of each source's style JSON by
// its ID, in style order.
map_style_sources_json :: proc(self: ^Map, reply: Reply(string)) -> (err: mln_style.Error) {
	return map_query(self, reply, support.task_from_proc(proc(call: ^Map_Call(string)) {
			call.value = mln_engine.map_sources_json(call.map_)
		}), result_text_destroy)
}

// Changes the settings of a source that `options` sets. Completes with
// `mln_style.Error_Kind.Invalid_Argument`, and changes
// nothing, when it sets synchronous tiling on a source that isn't a
// GeoJSON source.
map_set_style_source_options :: proc(
	self: ^Map,
	source_id: string,
	options: mln_builtins.Source_Options,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		texts:   Command_Texts, // Owned.
		options: mln_builtins.Source_Options,
	}
	captures := Captures{command_texts_make(self, {source_id, "", ""}), options}
	return map_command(self, reply, support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(struct {})) {
				call.err = mln_builtins.map_set_style_source_options(call.map_, c_.texts.texts[0], c_.options)
			}, proc(c_: ^Captures) {
				command_texts_destroy(&c_.texts)
			}, captures.texts.allocator))
}

// Refreshes the selected tiles of an application-provided source.
map_invalidate_source_tiles :: proc(
	self: ^Map,
	id: string,
	selection: mln_engine.Tile_Selection,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		texts:     Command_Texts, // Owned.
		selection: mln_engine.Tile_Selection,
	}
	captures := Captures{command_texts_make(self, {id, "", ""}), selection}
	return map_command(self, reply, support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_invalidate_source_tiles(call.map_, c_.texts.texts[0], c_.selection)
			}, proc(c_: ^Captures) {
				command_texts_destroy(&c_.texts)
			}, captures.texts.allocator))
}

// GeoJSON sources

// Makes a GeoJSON source load its data from `url`. Data that a
// `map_set_geojson_source_data` sent before
// and that isn't ready yet is cancelled.
map_set_geojson_source_url :: proc(
	self: ^Map,
	source_id: string,
	url: string,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	texts := command_texts_make(self, {source_id, url, ""})
	apply := support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
			entry := call.entry
			source_id := c_.texts[0]
			call.err = mln_builtins.map_set_geojson_source_url(&entry.map_, source_id, c_.texts[1])
			if call.err != nil {
				return
			}
			if resolver, ok := mln_builtins.coalesced_geo_json_cancel_waiting(&entry.geojson_updates, source_id); ok {
				outbox_resolve(
					call.outbox,
					resolver,
					Applied{},
					mln_style.error_cancelled("the source's URL replaced its data"),
				)
			}
		}, command_texts_destroy, texts.allocator)
	return map_command(self, reply, apply)
}

// Replaces the data of a GeoJSON source with the GeoJSON text `json_`, a
// feature collection, feature or geometry.
//
// The runtime's thread parses the data, and a background thread prepares
// it with the source's options; the command completes once the source
// holds it. Later commands don't wait for it. While the source is still
// preparing earlier data, only the newest data waits to follow it. With
// synchronous tiling on, the command prepares the data before later
// commands run.
//
// Completes with `mln_style.Error_Kind.Not_Found` when
// the style has no such source, with `.Invalid_Argument` when it isn't a
// GeoJSON source, when `json_` isn't GeoJSON, or when the source clusters
// and the data isn't a feature collection of points, and with `.Cancelled`
// when newer data replaces it while it waits, or when the source's URL,
// its removal, a style load or the map's release replaces the source's
// data before it is ready.
map_set_geojson_source_data :: proc(
	self: ^Map,
	source_id: string,
	json_: string,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	Env :: struct {
		texts:      ^Command_Texts, // Borrowed: valid for the calls.
		id:         Map_Id,
		resolver:   Resolver(Applied), // Owned.
		background: Background, // Owned.
		// Of data that the source holds already. Owned.
		installed:  Maybe(Resolver(Applied)),
	}
	texts := command_texts_make(self, {source_id, json_, ""})
	command := support.task_make(
		texts,
		proc(c_: ^Command_Texts, command: Map_Command(Applied)) {
			core, outbox, id := command.core, command.outbox, command.map_id
			if !mln_style.sorted_map_contains_key(&core.maps, id) {
				outbox_resolve(outbox, command.resolver, Applied{}, missing_map())
				return
			}
			env := Env {
				texts      = c_,
				id         = id,
				resolver   = command.resolver,
				background = runtime_core_background(core),
			}
			// What the calls took is zero, which these leave alone.
			defer {
				resolver_destroy(&env.resolver)
				background_destroy(&env.background)
				if resolver, ok := &env.installed.?; ok {
					resolver_destroy(resolver)
				}
			}
			apply_command(core, id, command.sequence, outbox, proc(entry: ^Map_Entry, outbox: ^Outbox, env: ^Env) {
					resolver := env.resolver
					env.resolver = {}
					submission, refused, err := mln_builtins.coalesced_geo_json_submit(
						&entry.geojson_updates,
						&entry.map_,
						env.texts.texts[0],
						env.texts.texts[1],
						resolver,
					)
					if err != nil {
						outbox_resolve(outbox, refused, Applied{}, err)
						return
					}
					switch submitted in submission {
					case mln_builtins.Geo_Json_Submission_Installed(Resolver(Applied)):
						cancel_commands(outbox, submitted.cancelled[:], "newer data for the source replaced it")
						delete(submitted.cancelled)
						env.installed = submitted.callback
					case mln_builtins.Geo_Json_Submission_Start(Resolver(Applied)):
						cancel_commands(
							outbox,
							submitted.cancelled[:],
							"the source left the style before its data was ready",
						)
						delete(submitted.cancelled)
						background := env.background
						env.background = {}
						spawn_geojson_build(env.id, submitted.job, background)
					case mln_builtins.Geo_Json_Submission_Queued(Resolver(Applied)):
						if replaced, ok := submitted.superseded.?; ok {
							outbox_resolve(
								outbox,
								replaced,
								Applied{},
								mln_style.error_cancelled("newer data for the source replaced it"),
							)
						}
					}
				}, proc(_: ^Map_Entry, applied: Applied, outbox: ^Outbox, env: ^Env) {
					if resolver, ok := env.installed.?; ok {
						env.installed = nil
						outbox_resolve(outbox, resolver, applied)
					}
				}, &env)
		},
		command_texts_destroy,
		texts.allocator,
	)
	return map_post(self, reply, command, nil)
}

// Images

// Adds `image` to the style, or replaces the image with its ID. Takes ownership
// of `image` on every path.
map_set_style_image :: proc(
	self: ^Map,
	image: mln_style.Style_Image,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_command(
		self,
		reply,
		support.task_make(image, proc(image: ^mln_style.Style_Image, call: ^Map_Call(struct {})) {
				taken := image^
				image^ = {}
				call.err = mln_engine.map_set_style_image(call.map_, taken)
			}, mln_style.style_image_destroy, self.handle.shared.arc.allocator),
	)
}

// Publishes a frame without replacing the style image. Takes ownership of
// `frame` on every path.
map_update_style_image :: proc(
	self: ^Map,
	id: string,
	frame: mln_engine.Image_Frame,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		texts: Command_Texts, // Owned.
		frame: mln_engine.Image_Frame, // Owned.
	}
	captures := Captures{command_texts_make(self, {id, "", ""}), frame}
	return map_command(self, reply, support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(struct {})) {
				frame := c_.frame
				c_.frame = {}
				call.err = mln_engine.map_update_style_image(call.map_, c_.texts.texts[0], frame)
			}, proc(c_: ^Captures) {
				command_texts_destroy(&c_.texts)
				mln_engine.image_frame_destroy(&c_.frame)
			}, captures.texts.allocator))
}

// An element of `map_update_style_images`'s `frames`: a dynamic style image's
// ID and its next frame. The ID is owned, from the list's allocator.
Map_Update_Style_Images_Frame :: mln_engine.Map_Update_Style_Images_Frame

// Publishes frames of several images together. A rejected call
// publishes none of them.
//
// Takes ownership of `frames` on every path: the list, and each element's ID,
// from the list's allocator, and frame.
map_update_style_images :: proc(
	self: ^Map,
	frames: [dynamic]Map_Update_Style_Images_Frame,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	Frames :: [dynamic]Map_Update_Style_Images_Frame
	return map_command(
		self,
		reply,
		support.task_make(
			frames,
			proc(frames: ^Frames, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_update_style_images(call.map_, frames[:])
				// The call took the frames and left the IDs.
				for &frame in frames {
					frame.frame = {}
				}
			},
			proc(frames: ^Frames) {
				for &frame in frames {
					delete(frame.id, frames.allocator)
					mln_engine.image_frame_destroy(&frame.frame)
				}
				delete(frames^)
			},
			self.handle.shared.arc.allocator,
		),
	)
}

// An element of `map_update_dynamic_frames`'s `frames`: what a frame updates,
// and the frame. The target's ID is owned, from the list's allocator.
Map_Update_Dynamic_Frames_Frame :: mln_engine.Map_Update_Dynamic_Frames_Frame

// Publishes frames for dynamic style images and empty image sources
// together in one atomic update. A rejected call publishes none of them.
//
// Takes ownership of `frames` on every path: the list, and each element's
// target, from the list's allocator, and frame.
map_update_dynamic_frames :: proc(
	self: ^Map,
	frames: [dynamic]Map_Update_Dynamic_Frames_Frame,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	return map_command(self, reply, dynamic_frames_apply(frames, self.handle.shared.arc.allocator))
}

// Like `map_update_dynamic_frames`, invoking
// `build` only once the map and runtime are verified live so the caller
// never transfers ownership on a synchronous failure.
//
// `build` gets `data` and runs at most once, with the map's commands locked: it
// calls nothing on the map. The command takes ownership of the list it returns.
map_update_dynamic_frames_with :: proc(
	self: ^Map,
	reply: Reply(Applied),
	build: proc(data: ^$D) -> [dynamic]Map_Update_Dynamic_Frames_Frame,
	data: ^D,
) -> (
	err: mln_style.Error,
) {
	sequence, refused := map_shared_begin_command(self.handle.shared)
	if refused != nil {
		return reply_refuse(reply, refused)
	}
	map_end_command(
		self,
		sequence,
		reply,
		dynamic_frames_apply(build(data), self.handle.shared.arc.allocator),
		applied_result,
		nil,
		nil,
	)
	return nil
}

// The command of `map_update_dynamic_frames` and
// `map_update_dynamic_frames_with`. Takes ownership of `frames`, as they do.
// Returns memory from `allocator`, the runtime's.
@(private = "file", require_results)
dynamic_frames_apply :: proc(
	frames: [dynamic]Map_Update_Dynamic_Frames_Frame,
	allocator: runtime.Allocator,
) -> support.Task(^Map_Call(struct {})) {
	Frames :: [dynamic]Map_Update_Dynamic_Frames_Frame
	return support.task_make(
		frames,
		proc(frames: ^Frames, call: ^Map_Call(struct {})) {
			// What the call takes the elements' memory to be from.
			context.allocator = frames.allocator if frames.allocator.procedure != nil else context.allocator
			call.err = mln_engine.map_update_dynamic_frames(call.map_, frames[:])
			clear(frames)
		},
		proc(frames: ^Frames) {
			for &frame in frames {
				mln_engine.dynamic_image_target_destroy(&frame.target, frames.allocator)
				mln_engine.image_frame_destroy(&frame.frame)
			}
			delete(frames^)
		},
		allocator,
	)
}

// Removes an image from the style. Completes with
// `mln_style.Error_Kind.Not_Found` when the style has no
// such image.
map_remove_style_image :: proc(self: ^Map, image_id: string, reply: Reply(Applied)) -> (err: mln_style.Error) {
	texts := command_texts_make(self, {image_id, "", ""})
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_remove_style_image(call.map_, c_.texts[0])
			}, command_texts_destroy, texts.allocator))
}

// An image of the style, or nil when the style has no such image. The result is
// a strong reference, which the reply's callback releases with
// `support.arc_release`.
map_style_image :: proc(self: ^Map, image_id: string, reply: Reply(^mln_style.Style_Image)) -> (err: mln_style.Error) {
	texts := command_texts_make(self, {image_id, "", ""})
	return map_query(
		self,
		reply,
		support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(^mln_style.Style_Image)) {
				call.value = support.arc_clone(mln_style.style_image(&call.map_.style.style, c_.texts[0]))
			}, command_texts_destroy, texts.allocator),
		proc(image: ^^mln_style.Style_Image) {
			support.arc_release(image^)
			image^ = nil
		},
	)
}

// Image sources

// Changes what `coordinates` and `content` give of an image source: its
// corners, clockwise from the top left, and its image. Completes with
// `mln_style.Error_Kind.Invalid_Argument`, and
// changes nothing, when the source isn't an image source.
//
// Takes ownership of `content`, whose URL comes from `allocator`, on every
// path. The style shares an image that it sets in memory from `allocator`,
// which any thread can free to.
map_update_image_source :: proc(
	self: ^Map,
	source_id: string,
	coordinates: Maybe([4]mln_style.Lat_Lng),
	content: Maybe(mln_builtins.Image_Source_Content),
	reply: Reply(Applied),
	allocator := context.allocator,
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		texts:       Command_Texts, // Owned.
		coordinates: Maybe([4]mln_style.Lat_Lng),
		content:     Maybe(mln_builtins.Image_Source_Content), // Owned.
		allocator:   runtime.Allocator, // `content`'s.
	}
	captures := Captures{command_texts_make(self, {source_id, "", ""}), coordinates, content, allocator}
	return map_command(self, reply, support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(struct {})) {
				content := c_.content
				c_.content = nil
				call.err = mln_builtins.map_update_image_source(
					call.map_,
					c_.texts.texts[0],
					c_.coordinates,
					content,
					c_.allocator,
				)
			}, proc(c_: ^Captures) {
				if content, ok := &c_.content.?; ok {
					mln_builtins.image_source_content_destroy(content, c_.allocator)
				}
				command_texts_destroy(&c_.texts)
			}, captures.texts.allocator))
}

// Changes what `update` sets of a video source: its corners, whether its
// video plays or pauses, and its playback position. Completes with
// `mln_style.Error_Kind.Invalid_Argument`, and
// changes nothing, when the source isn't a video source.
map_update_video_source :: proc(
	self: ^Map,
	source_id: string,
	update: Video_Source_Update,
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	Captures :: struct {
		texts:  Command_Texts, // Owned.
		update: Video_Source_Update,
	}
	captures := Captures{command_texts_make(self, {source_id, "", ""}), update}
	return map_command(self, reply, support.task_make(captures, proc(c_: ^Captures, call: ^Map_Call(struct {})) {
				call.err = apply_video_source_update(call.map_, c_.texts.texts[0], c_.update)
			}, proc(c_: ^Captures) {
				command_texts_destroy(&c_.texts)
			}, captures.texts.allocator))
}

// What the task of `map_update_video_source` does. The error lives in temp
// memory.
@(private = "file")
apply_video_source_update :: proc(
	map_: ^mln_engine.Map,
	source_id: string,
	update: Video_Source_Update,
) -> (
	err: mln_style.Error,
) {
	if !map_.loader.document_loaded {
		return mln_style.error_invalid_state("style is not loaded")
	}
	source := mln_engine.map_source(map_, source_id)
	if source == nil {
		return mln_style.error_not_foundf("source \"%s\" does not exist", source_id)
	}
	if mln_style.source_data_recover(mln_style.Video_Source_Type, source) == nil {
		return mln_style.error_invalid_argumentf("source \"%s\" is not a video source", source_id)
	}
	// Accept the whole command before issuing any controls. A decoder
	// failure during a seek belongs to playback and future commands.
	if update.playback != nil || update.position != nil {
		player := mln_engine.map_video_player(map_, source_id) or_return
		if update.playback == .Paused {
			mln_engine.video_player_pause(player)
		}
		if position, ok := update.position.?; ok {
			mln_engine.video_player_seek(player, position)
		}
		if update.playback == .Playing {
			mln_engine.video_player_play(player)
		}
	}
	if coordinates, ok := update.coordinates.?; ok {
		edit := mln_engine.map_edit_loaded_style(map_) or_return
		return mln_style.style_apply(
			edit.style,
			mln_style.video_source_type_set_coordinates(source_id, coordinates, edit.style.allocator),
		)
	}
	return nil
}

// Layers

// The style's layers, from bottom to top. The reply's callback frees each with
// `mln_engine.layer_info_destroy`, then the list.
map_style_layers :: proc(self: ^Map, reply: Reply([dynamic]mln_engine.Layer_Info)) -> (err: mln_style.Error) {
	Layers :: [dynamic]mln_engine.Layer_Info
	return map_query(self, reply, support.task_from_proc(proc(call: ^Map_Call(Layers)) {
		call.value = mln_engine.map_layer_infos(call.map_)
	}), proc(layers: ^Layers) {
		support.destroy_list(layers, mln_engine.layer_info_destroy, layers.allocator)
	})
}

// Moves a layer below `before_layer_id`, or above every layer (nil). See
// `mln_style.style_move_layer` for the errors.
map_move_style_layer :: proc(
	self: ^Map,
	layer_id: string,
	before_layer_id: Maybe(string),
	reply: Reply(Applied),
) -> (
	err: mln_style.Error,
) {
	texts := command_texts_make(self, {layer_id, "", ""}, before_layer_id)
	return map_command(self, reply, support.task_make(texts, proc(c_: ^Command_Texts, call: ^Map_Call(struct {})) {
				call.err = mln_engine.map_move_style_layer(call.map_, c_.texts[0], c_.before)
			}, command_texts_destroy, texts.allocator))
}

// Builds `job`'s data on the background pool and posts it back to the runtime's
// thread, where `install_geojson` takes it. Takes ownership of `job` and
// `background`.
@(private = "file")
spawn_geojson_build :: proc(map_id: Map_Id, job: ^mln_builtins.Geo_Json_Build_Job, background: Background) {
	Captures :: struct {
		map_id:    Map_Id,
		job:       ^mln_builtins.Geo_Json_Build_Job, // Owned.
		queue:     Core_Queue, // Owned.
		next:      Background, // Owned.
		allocator: runtime.Allocator,
	}
	Built :: struct {
		map_id: Map_Id,
		built:  mln_builtins.Geo_Json_Built, // Owned.
		next:   Background, // Owned.
	}
	background := background
	// The queue's handle moves to the captures, and the pool's stays here.
	defer background_destroy(&background)
	next := background_clone(&background)
	allocator := job.allocator
	captures := Captures{map_id, job, background.queue, next, allocator}
	background.queue = {}
	mln_engine.pool_spawn(&background.pool, support.job_make(captures, proc(c_: ^Captures) {
				job := c_.job
				c_.job = nil
				built := Built{c_.map_id, mln_builtins.geo_json_build_job_build(job), c_.next}
				c_.next = {}
				post(&c_.queue, support.task_make(built, proc(c_: ^Built, task: Run_Task) {
							built, next := c_.built, c_.next
							c_.built, c_.next = {}, {}
							install_geojson(task.core, c_.map_id, built, next, task.outbox)
						}, proc(c_: ^Built) {
							mln_builtins.geo_json_built_destroy(&c_.built)
							background_destroy(&c_.next)
						}, c_.allocator))
			}, proc(c_: ^Captures) {
				mln_builtins.geo_json_build_job_destroy(c_.job)
				mln_engine.queue_destroy(&c_.queue)
				background_destroy(&c_.next)
			}, allocator))
}

// Takes ownership of `built` and `background`.
@(private = "file")
install_geojson :: proc(
	core: ^Runtime_Core,
	map_id: Map_Id,
	built: mln_builtins.Geo_Json_Built,
	background: Background,
	outbox: ^Outbox,
) {
	built, background := built, background
	// The zero value, once the next build took it.
	defer background_destroy(&background)
	flush(core, map_id, outbox)
	entry, ok := mln_style.sorted_map_get(&core.maps, map_id)
	if !ok {
		mln_builtins.geo_json_built_destroy(&built)
		return
	}
	outcome := mln_builtins.coalesced_geo_json_finish(&entry.geojson_updates, &entry.map_, built)
	if outcome.next != nil {
		next := background
		background = {}
		spawn_geojson_build(map_id, outcome.next, next)
	}
	if cancelled, waited := outcome.cancelled_waiting.?; waited {
		outbox_resolve(outbox, cancelled, Applied{}, mln_style.error_cancelled("the source left the style"))
	}
	flush(core, map_id, outbox)
	finished, is_finished := outcome.finished.?
	if !is_finished {
		return
	}
	entry, ok = mln_style.sorted_map_get(&core.maps, map_id)
	if !ok {
		resolver_destroy(&finished.callback)
		return
	}
	outbox_resolve(
		outbox,
		finished.callback,
		map_entry_applied(entry) if finished.err == nil else Applied{},
		finished.err,
	)
}
