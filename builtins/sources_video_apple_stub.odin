#+build !darwin
package mln_builtins

@(require) import "base:runtime" // feature: video
@(require) import mln_engine "mln:engine" // feature: video
@(require) import "mln:support" // feature: video

when FEATURE_VIDEO {
	// The players of the platforms without AVFoundation: each video fails to
	// open. It has the shape the players have on Apple platforms.
	@(private)
	Av_Foundation_Players :: struct {
		using arc:     support.Arc,
		video_players: mln_engine.Video_Players,
	}

	@(private = "file", rodata)
	av_foundation_players_vtable := mln_engine.Video_Players_VTable {
		open = av_foundation_players_open,
	}

	// Returns a strong reference to memory from `allocator`; release it with
	// `mln_engine.video_players_release`.
	@(private, require_results)
	av_foundation_players_create :: proc(allocator := context.allocator) -> ^mln_engine.Video_Players {
		self := support.arc_create(Av_Foundation_Players{}, allocator)
		self.video_players = {
			owner  = &self.arc,
			vtable = &av_foundation_players_vtable,
		}
		return &self.video_players
	}

	// `mln_engine.Video_Players_VTable.open` of an `Av_Foundation_Players`:
	// fails. Takes ownership of `request`.
	@(private = "file")
	av_foundation_players_open :: proc(
		self: ^mln_engine.Video_Players,
		request: mln_engine.Open_Request,
		allocator: runtime.Allocator,
	) -> (
		player: ^mln_engine.Video_Player,
		err: Maybe(string),
	) {
		owned := request
		mln_engine.open_request_destroy(&owned)
		return nil, "video playback is not supported on this platform"
	}
}
