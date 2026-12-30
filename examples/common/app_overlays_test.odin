#+test
#+private file
package mln_examples_common

import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
app__overlays__tests__disabling_inspect_dismisses_the_popup_and_keeps_label_boxes :: proc(t: ^testing.T) {
	testkit.begin(t)
	set_tool :: proc(app: ^App, id: string, on: bool, map_: ^mln_engine.Map) {
		drop_requests(app_edit(app, {panel = Panel_Tools{}, id = id, value = on}, map_))
	}
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	expect_style_loads(t, map_, `{"version":8,"sources":{},"layers":[]}`)
	set_tool(app, "label-boxes", true, map_)
	set_tool(app, "inspect", true, map_)
	testing.expect(t, app_can_hover(app))
	app.scene.popup = popup_from_hits({}, nil, 0)

	set_tool(app, "inspect", false, map_)
	testing.expect(t, !app_can_hover(app))
	testing.expect(t, app_snapshot(app, context.temp_allocator).popup == nil)
	testing.expect(t, mln_style.style_layer(&map_.style.style, "app-tool-collision-boxes") != nil)
}
