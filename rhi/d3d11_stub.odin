#+build !windows
// D3D11 backend stub for non-Windows targets; the real backend is
// d3d11.odin (#+build windows). Keeping init_d3d11 defined everywhere lets
// callers reference it unconditionally and branch on the bool.
package rhi

init_d3d11 :: proc(dev: ^Device) -> bool {
	dev.backend = .D3D11
	return false
}
