// Package mln_backends_vulkan is the Vulkan backend: the GPU and queue that
// renderers share (`Device`), and their memory, images, descriptors and pipeline
// cache. It loads Vulkan at run time, so a system without it only fails to make
// a device.
//
// Renderers use Vulkan 1.1, and of later versions and extensions what the GPU
// has. `MLN_VULKAN_VALIDATION` turns the validation layer on (`log`), on with an
// abort at its first error (`abort`), or off (`off`); unset, a build with
// assertions logs its messages where the layer is installed.
package mln_backends_vulkan

@(private)
LOG_TARGET_RENDER :: "mln_vulkan::render"
