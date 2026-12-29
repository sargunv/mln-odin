# egui goldens

`egui_shapes.txt` is what `examples/desktop/src/widgets.rs` and `ui.rs` paint
with egui 0.37.0, for the tests of `ui_test.odin` whose names end in
`shapes_are_eguis`: without the text cursor and the buttons as wide as their
text, whose metrics the Odin code doesn't share, and without what is transparent. A
text has its ASCII characters but spaces, and where it starts from the top. A
scene has its count of shapes, and its shapes, but the scenes of the
instruments after the first only those that the first doesn't have.

Written by a Rust program, which compiles the Rust files with stand-ins for
`backend.rs` and `network.rs`.

`egui_keyboard.txt` is where the widget is that has the keyboard after each key
in some of the scenes, for `port__controls__the_keyboard_goes_where_eguis_does`:
Tab (`t`), Shift and Tab (`T`), an arrow (`l`, `r`, `u`, `d`) or a pass without a
key (`.`). `--bin shapes keyboard` prints it.

Its other program, `--bin widgets`, prints egui's answers to the pointer and
the keys that `port__ui__a_slider_follows_the_pointer_as_eguis_does`,
`port__ui__a_text_field_edits_as_eguis_does`,
`port__ui__the_keyboard_works_the_widgets_as_eguis_do`,
`port__ui__clicks_in_a_row_select_a_word_and_a_line_as_eguis_do` and
`port__ui__a_tooltip_shows_as_eguis_does` have in their tables.
