#+build darwin
#+test
#+private file
package mln_backends_metal

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import MTL "vendor:darwin/Metal"

when ODIN_PLATFORM_SUBTARGET == .Default {
	@(test)
	device__tests__a_power_preference_picks_a_gpu_of_its_kind_or_else_the_default_one :: proc(t: ^testing.T) {
		testkit.begin(t)
		default_device := MTL.CreateSystemDefaultDevice()
		if !testkit.require_metal(t, default_device != nil) do return
		default := default_device->registryID()
		default_device->release()
		all := MTL.CopyAllDevices()
		defer all->release()
		Case :: struct {
			preference: mln_gfx.Power_Preference,
			low_power:  bool,
		}
		cases := [2]Case{{.Low_Power, true}, {.High_Performance, false}}
		for c in cases {
			picked, err := device_with_power_preference(c.preference)
			if !testing.expectf(t, err == nil, "%v", c.preference) do return
			defer device_destroy(&picked)
			any_of_kind := false
			for i in 0 ..< all->count() {
				if (^MTL.Device)(all->objectAtIndex(i))->isLowPower() == c.low_power {
					any_of_kind = true
				}
			}
			if any_of_kind {
				testing.expectf(t, picked.device->isLowPower() == c.low_power, "%v", c.preference)
			} else {
				testing.expectf(t, picked.device->registryID() == default, "%v", c.preference)
			}
		}
	}
}
