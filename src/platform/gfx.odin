// Layer: platform — D3D11 device, DXGI flip-model swapchain, and present.
// For this first milestone it only clears to a color; the quad pipeline moves
// into the renderer layer once it exists. COM stays isolated here.
package platform

import "core:fmt"
import "core:math"
import win "core:sys/windows"
import d3d "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

// An sRGB-typed view over a UNORM buffer, so the GPU converts on read and write
// and every BLEND happens in linear light.
//
// UI spec 19: "Gamma matters more than antialiasing here. Light text on a dark
// ground gets thin if blended in sRGB." Text is composited as
// text*cov + dst*(1-cov), and doing that on gamma-encoded values weights the
// partially-covered pixels wrongly -- light glyphs on a dark page lose stem
// weight, which is one honest candidate for the chrome text Wyatt reported as
// hard to read.
//
// The TYPE is on the VIEW, not the buffer: a flip-model swapchain is created
// UNORM, and the offscreen path keeps UNORM too so gfx_readback_bgra's staging
// copy still matches formats.
//
// What this does NOT change: opaque fills. Writing a color through an sRGB
// view converts it once, and the value was authored in sRGB, so a solid quad
// lands on the same bytes it always did. Only BLENDED pixels move -- glyph
// antialiasing and the rounded-rect SDF's edges -- which is exactly the target,
// and what makes the theme's measured ratios true rather than optimistic.
@(private)
SRGB_RTV := d3d.RENDER_TARGET_VIEW_DESC {
	Format        = .B8G8R8A8_UNORM_SRGB,
	ViewDimension = .TEXTURE2D,
}

Gfx :: struct {
	device:        ^d3d.IDevice,
	ctx:           ^d3d.IDeviceContext,
	swapchain:     ^dxgi.ISwapChain,
	rtv:           ^d3d.IRenderTargetView,
	// Set only by gfx_init_offscreen: the render target when there is no
	// swapchain to get a backbuffer from. nil on the windowed path, which is
	// also how the rest of this file tells the two apart (`swapchain == nil`).
	offscreen:     ^d3d.ITexture2D,
	width:         i32, // client/viewport size (what we render into)
	height:        i32,
	buf_w:         i32, // fixed swapchain buffer size (>= any window size)
	buf_h:         i32,
	tearing:       bool, // allow-tearing supported
	// The GPU went away: driver update, TDR (a hung shader anywhere on the
	// system), eGPU unplug, a Remote Desktop session change. Routine events, not
	// exotic ones. Every D3D object is invalid afterwards and every call on them
	// is undefined, so the frame loop must stop drawing the moment this is set.
	lost:          bool,
}

// Result of presenting a frame. Anything other than .Ok means the device is
// gone and the caller must stop rendering.
Device_Status :: enum {
	Ok,
	Lost,
}

// Why the device was lost, for the message the user gets. HRESULTs here are the
// documented DXGI removal reasons.
gfx_lost_reason :: proc(gfx: ^Gfx) -> string {
	if gfx.device == nil {return "the graphics device was released"}
	switch gfx.device->GetDeviceRemovedReason() {
	case dxgi.ERROR_DEVICE_HUNG:
		return "the graphics driver stopped responding"
	case dxgi.ERROR_DEVICE_REMOVED:
		return "the graphics device was removed or the driver was updated"
	case dxgi.ERROR_DEVICE_RESET:
		return "the graphics device was reset"
	case dxgi.ERROR_DRIVER_INTERNAL_ERROR:
		return "the graphics driver reported an internal error"
	}
	return "the graphics device became unavailable"
}

// Whether the OS/driver supports DXGI allow-tearing (Win10 1607+). Needed so a
// sync-interval-0 present is truly immediate instead of vblank-locked (a flip-
// model present can't tear without this flag, which is what made resize stutter).
@(private)
gfx_check_tearing :: proc() -> bool {
	factory: ^dxgi.IFactory5
	if !win.SUCCEEDED(dxgi.CreateDXGIFactory1(dxgi.IFactory5_UUID, (^rawptr)(&factory))) || factory == nil {
		return false
	}
	defer factory->Release()
	allow: win.BOOL
	if !win.SUCCEEDED(factory->CheckFeatureSupport(.PRESENT_ALLOW_TEARING, &allow, size_of(allow))) {
		return false
	}
	return bool(allow)
}

// The device and its immediate context, with no target attached. Shared by the
// windowed path (gfx_init) and the headless one (gfx_init_offscreen) so a
// measurement taken without a window runs against the same device
// configuration — same flags, same feature levels — the product runs against.
@(private)
gfx_create_device :: proc(gfx: ^Gfx) -> bool {
	// The D3D11 debug layer validates every API call — a large per-call overhead.
	// Opt in with -define:D3D_DEBUG=true; don't tie it to Odin's -debug.
	flags := d3d.CREATE_DEVICE_FLAGS{.BGRA_SUPPORT}
	when #config(D3D_DEBUG, false) {
		flags |= {.DEBUG}
	}
	levels := [?]d3d.FEATURE_LEVEL{._11_1, ._11_0}

	if hr := d3d.CreateDevice(nil, .HARDWARE, nil, flags, raw_data(levels[:]), u32(len(levels)), d3d.SDK_VERSION, &gfx.device, nil, &gfx.ctx); !win.SUCCEEDED(hr) {
		fmt.eprintfln("D3D11CreateDevice failed: 0x%X", u32(hr))
		return false
	}
	return true
}

// A real device drawing into an offscreen texture instead of a swapchain: no
// HWND, no message pump, nothing on screen, and the process exits when the
// caller is done with it.
//
// This exists because a D3D device does not need a *window* — only a swapchain
// does — but the only way to get one here used to be gfx_init, so every headless
// mode that needed the GPU (`drawcount`, `atlasgrowtest`) created a visible
// window it never pumped. That is what development-loop.md §6 warns about, and
// it also made `drawcount`'s output depend on the machine: the monitor's DPI
// scaled every metric, and the physical mouse position over that window changed
// how many hover quads the frame drew. An instrument whose reading moves with
// where the pointer happens to be cannot support a before/after comparison.
//
// The format matches the swapchain's backbuffer so the pipeline state, blend
// and shaders are exercised exactly as they are on screen.
gfx_init_offscreen :: proc(width, height: i32) -> (gfx: Gfx, ok: bool) {
	gfx.width, gfx.height = width, height
	gfx.buf_w, gfx.buf_h = width, height
	if !gfx_create_device(&gfx) {
		return gfx, false
	}
	desc := d3d.TEXTURE2D_DESC {
		Width      = u32(width),
		Height     = u32(height),
		MipLevels  = 1,
		ArraySize  = 1,
		// _SRGB, so blending happens in LINEAR light. See gfx_srgb_note below for
		// why this matters and what it does and does not change.
		// TYPELESS, so the sRGB-typed RTV below is legal. A view may only
		// reinterpret a typeless resource -- an _SRGB view over a typed UNORM
		// texture is E_INVALIDARG, which is what this returned first. The
		// swapchain path needs no equivalent: a flip-model backbuffer created
		// UNORM accepts an _SRGB view, and that is the documented pattern.
		Format     = .B8G8R8A8_TYPELESS,
		SampleDesc = {Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.RENDER_TARGET},
	}
	if hr := gfx.device->CreateTexture2D(&desc, nil, &gfx.offscreen); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateTexture2D(offscreen %dx%d) failed: 0x%X", width, height, u32(hr))
		return gfx, false
	}
	if hr := gfx.device->CreateRenderTargetView((^d3d.IResource)(gfx.offscreen), &SRGB_RTV, &gfx.rtv); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateRenderTargetView(offscreen) failed: 0x%X", u32(hr))
		return gfx, false
	}
	return gfx, true
}

// Read the offscreen render target back to the CPU, as BGRA8 rows.
//
// Offscreen ONLY -- there is deliberately no windowed path. This exists so a
// headless mode can assert what the GPU actually produced instead of asserting
// the arithmetic a shader was supposed to perform, which the project rules asks for
// whenever the claim is about the GPU ("a real device over arithmetic"). The
// rounded-rect pipeline is exactly that kind of claim: its antialiasing comes
// from `fwidth`, a hardware derivative that no CPU-side reimplementation of the
// distance function would exercise.
//
// Returns a freshly allocated [width*height*4] buffer the caller owns. A
// STAGING copy is made per call rather than cached: this runs a handful of
// times in a test mode, never in a frame.
gfx_readback_bgra :: proc(gfx: ^Gfx, allocator := context.allocator) -> (pixels: []u8, ok: bool) {
	if gfx.offscreen == nil {return nil, false}
	desc := d3d.TEXTURE2D_DESC {
		Width          = u32(gfx.width),
		Height         = u32(gfx.height),
		MipLevels      = 1,
		ArraySize      = 1,
		// Matches the offscreen texture's type so CopyResource is legal; the
		// readback wants raw bytes either way.
		Format         = .B8G8R8A8_TYPELESS,
		SampleDesc     = {Count = 1},
		Usage          = .STAGING,
		CPUAccessFlags = {.READ},
	}
	staging: ^d3d.ITexture2D
	if hr := gfx.device->CreateTexture2D(&desc, nil, &staging); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateTexture2D(staging) failed: 0x%X", u32(hr))
		return nil, false
	}
	defer staging->Release()
	gfx.ctx->CopyResource((^d3d.IResource)(staging), (^d3d.IResource)(gfx.offscreen))

	mapped: d3d.MAPPED_SUBRESOURCE
	if hr := gfx.ctx->Map((^d3d.IResource)(staging), 0, .READ, {}, &mapped); !win.SUCCEEDED(hr) {
		fmt.eprintfln("Map(staging) failed: 0x%X", u32(hr))
		return nil, false
	}
	defer gfx.ctx->Unmap((^d3d.IResource)(staging), 0)

	return copy_mapped_rows(mapped, gfx.width, gfx.height, allocator), true
}

// A mapped BGRA texture to tightly packed rows. RowPitch is the GPU's stride and
// is NOT width*4 in general -- it is padded to the driver's alignment. Copying the
// whole mapped block would shear the image; copy row by row. Shared by the
// offscreen readback and the driver's swapchain capture so there is one copy loop.
@(private)
copy_mapped_rows :: proc(mapped: d3d.MAPPED_SUBRESOURCE, width, height: i32, allocator := context.allocator) -> []u8 {
	out := make([]u8, int(width) * int(height) * 4, allocator)
	src := ([^]u8)(mapped.pData)
	row := int(width) * 4
	for y in 0 ..< int(height) {
		copy(out[y * row:][:row], src[y * int(mapped.RowPitch):][:row])
	}
	return out
}

when NEWTPAD_TESTS {
	// The live driver's screenshot (drive.odin). The swapchain is FLIP_DISCARD,
	// so after Present the back buffer's contents are undefined: the copy has to
	// happen BEFORE Present, inside gfx_end_frame, of exactly the frame that is
	// about to be shown. GetBuffer(0) is always the current back buffer in D3D11's
	// flip model. Because the copy precedes Present it does not depend on DWM
	// compositing the window, so a --hidden window captures the same pixels.
	//
	// The bytes are sRGB-encoded exactly as displayed (the RTV is _SRGB over this
	// UNORM buffer); the alpha byte means nothing.
	@(private)
	Gfx_Capture :: struct {
		armed, copied: bool,
		staging:       ^d3d.ITexture2D,
		w, h:          i32,
	}
	@(private)
	g_capture: Gfx_Capture

	// Ask for the next presented frame to be captured.
	gfx_capture_arm :: proc(gfx: ^Gfx) {
		g_capture.armed = true
		g_capture.copied = false
	}

	@(private)
	gfx_capture_copy :: proc(gfx: ^Gfx) {
		g_capture.armed = false
		w, h := gfx.width, gfx.height
		if w <= 0 || h <= 0 {return}
		back: ^d3d.ITexture2D
		if hr := gfx.swapchain->GetBuffer(0, d3d.ITexture2D_UUID, (^rawptr)(&back)); !win.SUCCEEDED(hr) || back == nil {return}
		defer back->Release()
		if g_capture.staging != nil && (g_capture.w != w || g_capture.h != h) {
			g_capture.staging->Release()
			g_capture.staging = nil
		}
		if g_capture.staging == nil {
			desc := d3d.TEXTURE2D_DESC {
				Width          = u32(w),
				Height         = u32(h),
				MipLevels      = 1,
				ArraySize      = 1,
				Format         = .B8G8R8A8_UNORM, // the swapchain's own format
				SampleDesc     = {Count = 1},
				Usage          = .STAGING,
				CPUAccessFlags = {.READ},
			}
			if hr := gfx.device->CreateTexture2D(&desc, nil, &g_capture.staging); !win.SUCCEEDED(hr) {
				g_capture.staging = nil
				return
			}
			g_capture.w, g_capture.h = w, h
		}
		// The window-sized top-left of a buffer that is larger than the window
		// (SCALING_NONE presents exactly this region).
		box := d3d.BOX{0, 0, 0, u32(w), u32(h), 1}
		gfx.ctx->CopySubresourceRegion((^d3d.IResource)(g_capture.staging), 0, 0, 0, 0, (^d3d.IResource)(back), 0, &box)
		g_capture.copied = true
	}

	// The captured frame as tightly packed BGRA rows. Map waits for the copy.
	gfx_capture_take :: proc(gfx: ^Gfx, allocator := context.allocator) -> (bgra: []u8, w, h: i32, ok: bool) {
		if !g_capture.copied || g_capture.staging == nil {return}
		g_capture.copied = false
		mapped: d3d.MAPPED_SUBRESOURCE
		if hr := gfx.ctx->Map((^d3d.IResource)(g_capture.staging), 0, .READ, {}, &mapped); !win.SUCCEEDED(hr) {return}
		defer gfx.ctx->Unmap((^d3d.IResource)(g_capture.staging), 0)
		return copy_mapped_rows(mapped, g_capture.w, g_capture.h, allocator), g_capture.w, g_capture.h, true
	}
}

// Release everything gfx_init / gfx_init_offscreen created, in reverse order.
// The product leaks these deliberately (process exit reclaims them and the
// teardown would only slow the exit), but a headless mode that creates and
// destroys a device inside one run needs them back.
gfx_destroy :: proc(gfx: ^Gfx) {
	if gfx.rtv != nil {gfx.rtv->Release();gfx.rtv = nil}
	if gfx.offscreen != nil {gfx.offscreen->Release();gfx.offscreen = nil}
	if gfx.swapchain != nil {gfx.swapchain->Release();gfx.swapchain = nil}
	if gfx.ctx != nil {gfx.ctx->Release();gfx.ctx = nil}
	if gfx.device != nil {gfx.device->Release();gfx.device = nil}
}

gfx_init :: proc(w: ^Window) -> (gfx: Gfx, ok: bool) {
	gfx.width = w.width
	gfx.height = w.height
	gfx.tearing = gfx_check_tearing()

	if !gfx_create_device(&gfx) {
		return gfx, false
	}

	factory: ^dxgi.IFactory2
	if hr := dxgi.CreateDXGIFactory2({}, dxgi.IFactory2_UUID, (^rawptr)(&factory)); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateDXGIFactory2 failed: 0x%X", u32(hr))
		return gfx, false
	}
	defer factory->Release()

	// The swapchain buffer is fixed at the largest a window can be, so resizing
	// the window only moves the viewport — it never reallocates the swapchain
	// (ResizeBuffers stalls the GPU and is what made resize stutter). SCALING_NONE
	// presents the top-left window-sized region of the buffer 1:1.
	gfx.buf_w = max(i32(win.GetSystemMetrics(win.SM_CXMAXTRACK)), w.width)
	gfx.buf_h = max(i32(win.GetSystemMetrics(win.SM_CYMAXTRACK)), w.height)

	desc := dxgi.SWAP_CHAIN_DESC1 {
		Width       = u32(gfx.buf_w),
		Height      = u32(gfx.buf_h),
		Format      = .B8G8R8A8_UNORM,
		SampleDesc  = {Count = 1},
		BufferUsage = {.RENDER_TARGET_OUTPUT},
		BufferCount = 2,
		Scaling     = .NONE,
		SwapEffect  = .FLIP_DISCARD,
		AlphaMode   = .UNSPECIFIED,
		Flags       = {.ALLOW_TEARING} if gfx.tearing else {},
	}

	swapchain1: ^dxgi.ISwapChain1
	if hr := factory->CreateSwapChainForHwnd((^dxgi.IUnknown)(rawptr(gfx.device)), w.hwnd, &desc, nil, nil, &swapchain1); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateSwapChainForHwnd failed: 0x%X", u32(hr))
		return gfx, false
	}
	gfx.swapchain = (^dxgi.ISwapChain)(rawptr(swapchain1))

	gfx_create_rtv(&gfx)
	return gfx, true
}

@(private)
gfx_create_rtv :: proc(gfx: ^Gfx) {
	backbuffer: ^d3d.ITexture2D
	// GetBuffer's HRESULT was discarded and backbuffer released unconditionally.
	// On a lost device GetBuffer fails and leaves the pointer nil, so the Release
	// was a call through a nil vtable -- an access violation on the resize path,
	// at exactly the moment things were already going wrong.
	if hr := gfx.swapchain->GetBuffer(0, d3d.ITexture2D_UUID, (^rawptr)(&backbuffer)); !win.SUCCEEDED(hr) || backbuffer == nil {
		if hr == dxgi.ERROR_DEVICE_REMOVED || hr == dxgi.ERROR_DEVICE_RESET {gfx.lost = true}
		gfx.rtv = nil
		return
	}
	defer backbuffer->Release()
	if hr := gfx.device->CreateRenderTargetView((^d3d.IResource)(backbuffer), &SRGB_RTV, &gfx.rtv); !win.SUCCEEDED(hr) {
		gfx.rtv = nil
	}
}

gfx_resize :: proc(gfx: ^Gfx, width, height: i32) {
	if gfx.swapchain == nil || width <= 0 || height <= 0 {
		return
	}
	gfx.width = width
	gfx.height = height
	// The fixed buffer covers any normal resize, so this is just a viewport change
	// (no realloc → no stutter). Only grow the buffer if the window somehow exceeds
	// it (e.g. dragged onto a larger monitor).
	if width > gfx.buf_w || height > gfx.buf_h {
		gfx.buf_w = max(width, gfx.buf_w)
		gfx.buf_h = max(height, gfx.buf_h)
		if gfx.rtv != nil {
			gfx.rtv->Release()
			gfx.rtv = nil
		}
		gfx.swapchain->ResizeBuffers(0, u32(gfx.buf_w), u32(gfx.buf_h), .UNKNOWN, {.ALLOW_TEARING} if gfx.tearing else {})
		gfx_create_rtv(gfx)
	}
}

// Bind the backbuffer, set the viewport, and clear. Draw calls go after this.
gfx_begin_frame :: proc(gfx: ^Gfx, r, g, b: f32) {
	// Nothing may be issued against a dead device, and rtv is nil when the target
	// could not be created — binding it would render into nothing at best.
	if gfx.lost || gfx.rtv == nil {return}
	// Linearized, because ClearRenderTargetView on an sRGB-typed view treats the
	// color it is given as LINEAR and encodes it on write -- exactly as a shader
	// return value is treated. The caller hands us an sRGB value (a theme file
	// says #221F1C), so passing it through raw brightens the whole canvas by a
	// full gamma stop.
	//
	// That shipped in v0.26.0 and Wyatt's word for it was "all washed out". The
	// shaders were converted and the CLEAR was not, which is the failure mode of
	// changing a pipeline's color space: every producer has to move, and the one
	// that is not a shader is the one you forget.
	srgb_lin :: proc(c: f32) -> f32 {
		return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
	}
	color := [4]f32{srgb_lin(r), srgb_lin(g), srgb_lin(b), 1}
	viewport := d3d.VIEWPORT{0, 0, f32(gfx.width), f32(gfx.height), 0, 1}

	gfx.ctx->OMSetRenderTargets(1, &gfx.rtv, nil)
	gfx.ctx->RSSetViewports(1, &viewport)
	gfx.ctx->ClearRenderTargetView(gfx.rtv, &color)
	// Reset to default opaque blend so per-pass blend state never leaks frames.
	gfx.ctx->OMSetBlendState(nil, nil, 0xFFFFFFFF)
}

when NEWTPAD_TESTS {
	// Block until the GPU has run every command submitted so far. An offscreen
	// harness never presents, so nothing bounds how many frames the driver queues
	// ahead of the GPU -- each one's WRITE_DISCARD maps can take fresh memory --
	// while the product's flip-model Present does bound it (bigfileperf, the peak
	// private row). False when the query could not be made.
	gfx_wait_idle :: proc(gfx: ^Gfx) -> bool {
		if gfx.lost {return false}
		desc := d3d.QUERY_DESC {
			Query = .EVENT,
		}
		q: ^d3d.IQuery
		if gfx.device->CreateQuery(&desc, &q) < 0 || q == nil {return false}
		defer q->Release()
		gfx.ctx->End(q)
		gfx.ctx->Flush()
		for gfx.ctx->GetData(q, nil, 0, 0) == 1 {} // S_FALSE: not yet
		return true
	}
}

// Present the frame. sync=1 = vsync (default, calm GPU); sync=0 = immediate,
// used during a live resize so per-WM_SIZE presents don't each block on vblank.
// Sync-0 needs the ALLOW_TEARING present flag to actually be immediate (otherwise
// a flip-model present stays vblank-locked).
gfx_end_frame :: proc(gfx: ^Gfx, sync: u32 = 1) -> Device_Status {
	if gfx.lost {return .Lost}
	// Offscreen (gfx_init_offscreen): nothing to present. Flush anyway, so the
	// frame's commands are actually submitted to the GPU rather than left
	// queued in the context — otherwise a headless "frame" would be a list of
	// API calls that never ran, and a driver validation failure in one of them
	// would go unreported.
	if gfx.swapchain == nil {
		gfx.ctx->Flush()
		return .Ok
	}
	flags: dxgi.PRESENT
	if sync == 0 && gfx.tearing {
		flags = {.ALLOW_TEARING}
	}
	// Present's HRESULT was discarded, so a removed device produced a window that
	// never updated again while the loop kept issuing calls into dead COM objects
	// -- a frozen editor holding every unsaved buffer, with no message and no way
	// to get the text back.
	when NEWTPAD_TESTS {
		if g_capture.armed {gfx_capture_copy(gfx)} // before Present: see Gfx_Capture
	}
	hr := gfx.swapchain->Present(sync, flags)
	if hr == dxgi.ERROR_DEVICE_REMOVED || hr == dxgi.ERROR_DEVICE_RESET {
		gfx.lost = true
		return .Lost
	}
	return .Ok
}

gfx_is_lost :: proc(gfx: ^Gfx) -> bool {return gfx.lost}

// Test seam. A real device removal needs a TDR or a driver update, neither of
// which can be provoked here, so this is the only way to exercise the paths that
// must go inert afterwards. It sets the same flag Present would.
gfx_force_lost :: proc(gfx: ^Gfx) {gfx.lost = true}
