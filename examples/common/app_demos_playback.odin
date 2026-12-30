package mln_examples_common

// Video time comes from the primary decoder. Buffering must freeze overlays,
// and scrubbing must update them even while the decoder is paused.

import "core:fmt"
import "core:math"
import "core:time"
import "mln:support"

// The state of the videos that a demo plays together: the first of the `sources`
// that its procs take is the primary.
@(private)
Playback :: struct {
	playing:    bool,
	// Where the primary video is, in seconds.
	position:   f64,
	duration:   f64,
	generation: u64,
}

// From the start of videos of `duration` seconds.
@(private, require_results)
playback_make :: proc "contextless" (duration: f64) -> Playback {
	return Playback{playing = true, duration = duration}
}

@(private = "file", require_results)
playback_time :: proc(self: ^Playback) -> time.Duration {
	position, _ := support.duration_try_from_secs_f64(self.position)
	return position
}

// Brings the players of `sources`, which are new, to this state.
@(private)
playback_attach :: proc(self: ^Playback, cx: ^Scene, sources: []string) {
	self.generation = 0
	for source in sources {
		if !self.playing {
			scene_video_pause(cx, source)
		}
		if !self.playing || self.position > 0.0 {
			scene_video_seek(cx, source, playback_time(self))
		}
		if self.playing {
			scene_video_play(cx, source)
		}
	}
}

// Advances the scene on each frame but publishes timeline changes at 5 Hz: returns
// whether there is one.
@(private)
playback_advance :: proc(self: ^Playback, cx: ^Scene, source: string) -> bool {
	generation, seconds := scene_video_frame_time(cx, source) or_return
	if generation == self.generation {
		return false
	}
	self.generation = generation
	previous := self.position
	self.position = support.min_num(seconds, self.duration)
	return math.floor(previous * 5.0) != math.floor(self.position * 5.0)
}

// The button and the timeline. Returns the scene when `position` moved to where
// the overlays must follow.
@(private)
playback_ui :: proc(self: ^Playback, ui: ^Ui, sources: []string) -> ^Scene {
	if len(sources) == 0 {
		return nil
	}
	if playing, cx := ui_play(ui, "playback", "Play", "Pause", self.playing); cx != nil {
		self.playing = playing
		if !playing {
			playback_advance(self, cx, sources[0])
		}
		for source in sources {
			if playing {
				scene_video_play(cx, source)
			} else {
				scene_video_pause(cx, source)
			}
		}
		return nil if playing else cx
	}
	position, cx := ui_slider_display(
		ui,
		"timeline",
		"Timeline",
		self.position,
		0.0,
		self.duration,
		0.1,
		fmt.tprintf("%s s", fixed_text(self.position, 1)),
	)
	if cx != nil {
		self.position = position
		self.generation = scene_video_frame_generation(cx, sources[0])
		for source in sources {
			scene_video_seek(cx, source, playback_time(self))
		}
	}
	return cx
}
