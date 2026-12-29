#+build !darwin
package mln_plugins_image_process

import mln_plugin "mln:plugin_sdk"

// No MSL off Apple platforms: `create_program` sets no `msl` there.
@(private)
IMAGE_PROCESS :: mln_plugin.Msl_Source{}
