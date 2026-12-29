package mln_builtins

@(require) import "base:runtime" // feature: video
@(require) import mln_engine "mln:engine" // feature: video
@(require) import mln_style "mln:style" // feature: video
@(require) import "mln:support" // feature: video

// Video sources: a video at four coordinates, which a player plays
// (`platform_players`), and raster layers draw as an image source's image.
//
// A source's description is the engine's `Video`: the map opens a player
// for it and drops it with the source, and the renderer draws the newest
// frame that the player pushed.

when FEATURE_VIDEO {
	// The engine half of the video source type, whose style half is
	// `mln_style.Video_Source_Type`. Its description is the engine's `Video`.
	@(rodata)
	video_source_type := mln_engine.Source_Type_Type(mln_style.Video_Source_Type, mln_engine.Video) {
		load                = video_source_load,
		supply              = video_source_supply,
		destroy_description = mln_engine.video_destroy,
	}

	// A video of the source's URLs, which the map opens a player of. The
	// player loads the video, so nothing loads here, and offline regions
	// download nothing of it.
	@(private = "file")
	video_source_load :: proc(
		source: ^mln_style.Source_Data(mln_style.Video_Source_Type),
		allocator: runtime.Allocator,
	) -> mln_engine.Source_Loading_Load(mln_engine.Video) {
		return mln_engine.video_make(support.arc_clone(source.options.urls), platform_players(allocator), allocator)
	}

	@(private = "file")
	video_source_supply :: proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> mln_engine.Supply {
		return mln_engine.supply_image(video_of)
	}

	// The video of `source`, if it is a video source. The result holds a new
	// reference to the video's slot; free it with
	// `mln_engine.source_image_destroy`.
	@(private = "file")
	video_of :: proc(source: ^mln_style.Source) -> Maybe(mln_engine.Source_Image) {
		data := mln_style.source_data_recover(mln_style.Video_Source_Type, source)
		if data == nil {
			return nil
		}
		result := mln_engine.Source_Image {
			coordinates = data.options.coordinates,
		}
		if video := mln_style.source_data_description(data, mln_engine.Video); video != nil {
			result.image = mln_engine.Source_Pixels(support.arc_clone(video.frames))
		}
		return result
	}

	// Runs `work`, a callback of a platform's player, with `data`, and returns
	// its result, if it has one.
	@(private)
	callback :: proc {
		callback_value,
		callback_plain,
	}

	@(private)
	callback_value :: proc(fallback: $R, work: proc(data: $D) -> R, data: D) -> R {
		value, panicked := mln_engine.catch(work, data)
		if message, failed := panicked.?; failed {
			support.log_event(.Error, LOG_TARGET_RENDER, "A video player's callback panicked", {"error", message})
			return fallback
		}
		return value
	}

	@(private)
	callback_plain :: proc(work: proc(data: $D), data: D) {
		if message, failed := mln_engine.catch(work, data).?; failed {
			support.log_event(.Error, LOG_TARGET_RENDER, "A video player's callback panicked", {"error", message})
		}
	}

	// The default players for video sources, unless overridden with
	// `mln_engine.Map_Options.video_players`: AVFoundation on Apple platforms.
	// On other systems each video fails to open, saying so.
	//
	// AVFoundation steps its players on the main thread: in a process whose
	// main thread doesn't run its run loop, such as a command-line tool, each
	// video fails after a few seconds.
	//
	// Returns a strong reference to memory from `allocator`; release it with
	// `mln_engine.video_players_release`.
	@(require_results)
	platform_players :: proc(allocator := context.allocator) -> ^mln_engine.Video_Players {
		return av_foundation_players_create(allocator)
	}
}
