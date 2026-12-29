package mln_engine

// A gesture recognizer that every host shares: pointer, touch, platform
// pinch and other camera input turned into camera moves on a
// `Gesture_Camera`, such as `mln_runtime`'s `Map`, through the map's camera
// calls with their gesture phases (`map_apply_camera_delta`), and
// releases continued with the map's momentum. Hosts translate each platform
// event into an `Input`: which buttons and keys map to a pointer's
// `Drag_Action`, `Pointer_Flags` and `Modes`, and how far a wheel, a dial
// or a key moves the camera. The recognizer interprets them over time, and
// reports what gestures mean beyond camera moves as `Gesture_Event`s: taps and
// pending drags.
// `Gesture_Options` separates which camera axes gestures may drive
// (`Gesture_Axes`), per-gesture behavior (`Gesture_Behavior`), and
// platform/accessibility metrics (`Gesture_Metrics`).
//
// Hosts feed `Input`s with their timestamps and call
// `gesture_recognizer_tick` when it asks. The recognizer keeps no clock
// or thread of its own.
//
// Hosts read two clocks each frame: the recognizer's, in milliseconds on any
// clock their input events use (`performance.now()`, a `time.Tick`), which
// times taps, releases and scrolls; and the map's `mln_style.clock_now`, which
// they give the map's frame time (`mln_runtime`'s `Render_Session`'s frames) and
// which times the camera's animations. The two never meet, so their epochs don't
// matter.
