// Layer: platform — D3D11 device, DXGI flip-model swapchain, and present.
// For this first milestone it only clears to a color; the quad pipeline moves
// into the renderer layer once it exists. COM stays isolated here.
package platform

import fmt "src:say"
import "core:math"
import base "src:base"
import win "core:sys/windows"
import d3d "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"

// An sRGB-typed view over a UNORM buffer, so the GPU converts on read and write
// and every BLEND happens in linear light.
//
// the UI design 19: "Gamma matters more than antialiasing here. Light text on a dark
// ground gets thin if blended in sRGB." Text is composited as
// text*cov + dst*(1-cov), and doing that on gamma-encoded values weights the
// partially-covered pixels wrongly -- light glyphs on a dark page lose stem
// weight, which is one honest candidate for the chrome text the owner reported as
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
	// The context's 11.1 interface, for ClearView over the viewport only. Held
	// only in SOFTWARE, and only when the device reports ClearView (nil: clear the
	// whole target, as before). See gfx_adopt_device and gfx_begin_frame.
	ctx1:          ^IDeviceContext1,
	hwnd:          win.HWND, // the swap chain's window; nil offscreen (gfx_recover makes a new chain for it)
	// The GPU went away: driver update, TDR (a hung shader anywhere on the
	// system), eGPU unplug, a Remote Desktop session change. Routine events, not
	// exotic ones. Every D3D object is invalid afterwards and every call on them
	// is undefined, so the frame loop must stop drawing the moment this is set.
	lost:          bool,

	// What the device ladder (gfx_create_device) got, for the log, About and the
	// one-time note. `software` comes from the ADAPTER's flag, not from which
	// driver type was asked for: over Remote Desktop a .HARDWARE request usually
	// lands on the Microsoft Basic Render Driver, which is software too.
	software:         bool,
	how:              Gfx_How,
	adapter_name:     [128]u8, // UTF-8, adapter_name_len bytes
	adapter_name_len: int,
	vendor:           u32,
	device_id:        u32,
	adapter_luid:     win.LUID,
	feature_level:    d3d.FEATURE_LEVEL,
	// Every CreateDevice the ladder made, for the start-up failure message and
	// the log. 0 where that step was not tried.
	hr_hardware:      i32,
	hr_warp:          i32,
	tried_hardware:   bool,
	tried_warp:       bool,
}

// ID3D11DeviceContext1, which Odin's vendor bindings do not declare. Only
// ClearView is called; the 17 methods before it are slots (their order is the
// SDK's d3d11_1.h: CopySubresourceRegion1 .. SwapDeviceContextState).
@(private = "file")
IDeviceContext1_UUID := &win.GUID{0xbb2c6faa, 0xb5fb, 0x4082, {0x8e, 0x6b, 0x38, 0x8b, 0x8c, 0xfa, 0x90, 0xe1}}
@(private)
IDeviceContext1 :: struct {
	using vtable: ^IDeviceContext1_VTable,
}
@(private)
IDeviceContext1_VTable :: struct {
	using base: d3d.IDeviceContext_VTable,
	_slots:     [17]rawptr,
	ClearView:  proc "system" (this: ^IDeviceContext1, pView: ^d3d.IView, Color: ^[4]f32, pRect: ^d3d.RECT, NumRects: u32),
	_discard1:  rawptr,
}

// Which rung of the ladder the device came from.
Gfx_How :: enum u8 {
	Hardware, // .HARDWARE succeeded (it may still be a software adapter: see `software`)
	Warp_Fallback, // .HARDWARE failed, .WARP worked
	Warp_Forced, // NEWTPAD_GFX=software, or the program asked (gfx_force_software)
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

// Whether the factory supports DXGI allow-tearing (Win10 1607+). Needed so a
// sync-interval-0 present is truly immediate instead of vblank-locked (a flip-
// model present can't tear without this flag, which is what made resize stutter).
// Asked of the factory the swap chain is made from, so the answer is about it.
@(private)
gfx_check_tearing :: proc(factory2: ^dxgi.IFactory2) -> bool {
	factory: ^dxgi.IFactory5
	if !win.SUCCEEDED(factory2->QueryInterface(dxgi.IFactory5_UUID, (^rawptr)(&factory))) || factory == nil {
		return false
	}
	defer factory->Release()
	allow: win.BOOL
	if !win.SUCCEEDED(factory->CheckFeatureSupport(.PRESENT_ALLOW_TEARING, &allow, size_of(allow))) {
		return false
	}
	return bool(allow)
}

// --- the device ladder ----------------------------------------------------------

// NEWTPAD_GFX=software: a switch in the SHIPPED build, no UI,
// for a support answer ("set this and tell me if the problem goes away"). Read
// once. gfx_force_software turns it on from inside the program: device recovery
// after repeated losses (D3), and the tests.
@(private = "file")
g_gfx_soft_read: bool
@(private = "file")
g_gfx_soft: bool

@(optimization_mode = "favor_size")
gfx_software_requested :: proc() -> bool {
	if !g_gfx_soft_read {
		g_gfx_soft_read = true
		buf: [32]u16
		n := win.GetEnvironmentVariableW(win.L("NEWTPAD_GFX"), &buf[0], u32(len(buf)))
		if n > 0 && n < u32(len(buf)) {
			v: [32]u8
			for i in 0 ..< int(n) {
				c := buf[i]
				if c >= 'A' && c <= 'Z' {c += 'a' - 'A'}
				v[i] = u8(c) if c < 128 else '?'
			}
			g_gfx_soft = string(v[:n]) == "software"
		}
	}
	return g_gfx_soft
}

gfx_force_software :: proc(on: bool) {
	g_gfx_soft_read = true
	g_gfx_soft = on
}

// The factory whose list of graphics cards gfx_adapters_changed looks at. A factory keeps
// the list it was made with, and says when Windows has another one.
@(private = "file")
g_adapters: ^dxgi.IFactory1
when NEWTPAD_TESTS {
	g_test_adapters_changed: bool // devicelosttest: the next question is answered with yes
}

// Did the list of graphics cards change since the last question (a driver that was updated, a
// card that came or went)? The first question only takes the list. A few microseconds.
gfx_adapters_changed :: proc() -> bool {
	when NEWTPAD_TESTS {
		if g_test_adapters_changed {
			g_test_adapters_changed = false
			return true
		}
	}
	had := g_adapters != nil
	if had {
		if g_adapters->IsCurrent() {return false}
		g_adapters->Release()
		g_adapters = nil
	}
	if !win.SUCCEEDED(dxgi.CreateDXGIFactory1(dxgi.IFactory1_UUID, (^rawptr)(&g_adapters))) {g_adapters = nil}
	return had
}

// Rungs a test can make fail (tests only; the type exists in every build so the
// ladder reads the same either way, and is always empty in a shipped one).
Gfx_Test_Fail :: enum u8 {
	Hardware,
	Warp,
	Swap_Chain,
}

when NEWTPAD_TESTS {
	// Make rungs fail on purpose. NEWTPAD_TEST_GFX=none|hardware-fail|warp-fail|
	// swapchain-fail for a child process (read once); gfx_test_set_fail for an
	// in-process case.
	@(private = "file")
	g_gfx_test_read: bool
	@(private = "file")
	g_gfx_test_fail: bit_set[Gfx_Test_Fail]

	gfx_test_fail :: proc() -> bit_set[Gfx_Test_Fail] {
		if !g_gfx_test_read {
			g_gfx_test_read = true
			buf: [32]u16
			n := win.GetEnvironmentVariableW(win.L("NEWTPAD_TEST_GFX"), &buf[0], u32(len(buf)))
			if n > 0 && n < u32(len(buf)) {
				v: [32]u8
				for i in 0 ..< int(n) {v[i] = u8(buf[i]) if buf[i] < 128 else '?'}
				switch string(v[:n]) {
				case "none": g_gfx_test_fail = {.Hardware, .Warp}
				case "hardware-fail": g_gfx_test_fail = {.Hardware}
				case "warp-fail": g_gfx_test_fail = {.Warp}
				case "swapchain-fail": g_gfx_test_fail = {.Swap_Chain}
				}
			}
		}
		return g_gfx_test_fail
	}
	gfx_test_set_fail :: proc(f: bit_set[Gfx_Test_Fail]) {
		g_gfx_test_read = true
		g_gfx_test_fail = f
	}
}

// The HRESULT a deliberately failed rung reports: DXGI_ERROR_UNSUPPORTED, which
// is what a machine with no usable driver of that type answers.
@(private = "file")
GFX_TEST_FAIL_HR :: i32(-2005270524) // 0x887A0004

// The device and its immediate context, with no target attached. Shared by the
// windowed path (gfx_init) and the headless one (gfx_init_offscreen) so a
// measurement taken without a window runs against the same device
// configuration — same flags, same feature levels — the product runs against.
//
// THE LADDER (crash/start-up spec): .HARDWARE, then .WARP, the software
// rasterizer every Windows since 8 has. Before it, a machine with no hardware
// device (some servers and VMs, a broken driver) made Newtpad exit with no
// window and no message. NEWTPAD_GFX=software skips the first rung.
@(private)
@(optimization_mode = "favor_size")
gfx_create_device :: proc(gfx: ^Gfx) -> bool {
	// The D3D11 debug layer validates every API call — a large per-call overhead.
	// Opt in with -define:D3D_DEBUG=true; don't tie it to Odin's -debug.
	flags := d3d.CREATE_DEVICE_FLAGS{.BGRA_SUPPORT}
	when #config(D3D_DEBUG, false) {
		flags |= {.DEBUG}
	}
	levels := [?]d3d.FEATURE_LEVEL{._11_1, ._11_0}
	fail: bit_set[Gfx_Test_Fail]
	when NEWTPAD_TESTS {fail = gfx_test_fail()}

	gfx.tried_hardware, gfx.tried_warp = false, false
	gfx.hr_hardware, gfx.hr_warp = 0, 0
	forced := gfx_software_requested()
	device: ^d3d.IDevice
	ctx: ^d3d.IDeviceContext
	how := Gfx_How.Hardware
	if !forced {
		gfx.tried_hardware = true
		hr := GFX_TEST_FAIL_HR
		if .Hardware not_in fail {
			hr = i32(d3d.CreateDevice(nil, .HARDWARE, nil, flags, raw_data(levels[:]), u32(len(levels)), d3d.SDK_VERSION, &device, nil, &ctx))
		}
		gfx.hr_hardware = hr
		if hr < 0 {device, ctx = nil, nil}
	}
	if device == nil {
		how = .Warp_Forced if forced else .Warp_Fallback
		gfx.tried_warp = true
		hr := GFX_TEST_FAIL_HR
		if .Warp not_in fail {
			hr = i32(d3d.CreateDevice(nil, .WARP, nil, flags, raw_data(levels[:]), u32(len(levels)), d3d.SDK_VERSION, &device, nil, &ctx))
		}
		gfx.hr_warp = hr
		if hr < 0 {device, ctx = nil, nil}
	}
	if device == nil {
		base.log_error("gfx: no device; tried hardware=0x%X%s, warp=0x%X", u32(gfx.hr_hardware), "" if gfx.tried_hardware else " (skipped: NEWTPAD_GFX=software)", u32(gfx.hr_warp))
		return false
	}
	gfx_adopt_device(gfx, device, ctx, how)
	buf: [256]u8
	base.log_info("gfx: device %s; tried hardware=0x%X, warp=0x%X", gfx_describe(gfx, buf[:]), u32(gfx.hr_hardware), u32(gfx.hr_warp))
	return true
}

// Take a device and record what it landed on. Separate from the ladder so a test
// can hand it a device made on a chosen adapter (the Basic Render Driver, as a
// .HARDWARE request over Remote Desktop gets) and check `software` is read from
// the adapter, not from the rung.
gfx_adopt_device :: proc(gfx: ^Gfx, device: ^d3d.IDevice, ctx: ^d3d.IDeviceContext, how: Gfx_How) {
	gfx.device, gfx.ctx, gfx.how = device, ctx, how
	gfx.feature_level = device->GetFeatureLevel()
	gfx_read_adapter(gfx)
	// The partial clear is for software only: on a GPU the whole-buffer clear is
	// free, and the path every driver has run for years is the safe one. And only
	// where the device SAYS it has ClearView: the 11.1 interface can exist on a
	// device whose driver reports the call unsupported, and there it may do nothing.
	gfx.ctx1 = nil
	if gfx.software && gfx_clear_view_supported(gfx) {
		c1: rawptr
		if win.SUCCEEDED(ctx->QueryInterface(IDeviceContext1_UUID, &c1)) {gfx.ctx1 = (^IDeviceContext1)(c1)}
	}
}

@(private = "file")
gfx_clear_view_supported :: proc(gfx: ^Gfx) -> bool {
	when NEWTPAD_TESTS {
		if g_test_no_clear_view {return false}
	}
	opts: d3d.FEATURE_DATA_OPTIONS
	hr := gfx.device->CheckFeatureSupport(.OPTIONS, &opts, size_of(opts))
	return win.SUCCEEDED(hr) && opts.ClearView
}

when NEWTPAD_TESTS {
	// gfxwarptest's hook: the device reports ClearView unsupported.
	g_test_no_clear_view: bool
}

// The device's adapter: name, ids, LUID and the SOFTWARE flag. A failure leaves
// the name empty and `software` as the rung implies, which is the best guess.
gfx_read_adapter :: proc(gfx: ^Gfx) {
	gfx.adapter_name_len, gfx.vendor, gfx.device_id = 0, 0, 0
	gfx.software = gfx.how != .Hardware
	adapter := gfx_device_adapter(gfx)
	if adapter == nil {return}
	defer adapter->Release()
	a1: ^dxgi.IAdapter1
	if !win.SUCCEEDED(adapter->QueryInterface(dxgi.IAdapter1_UUID, (^rawptr)(&a1))) || a1 == nil {return}
	defer a1->Release()
	desc: dxgi.ADAPTER_DESC1
	if !win.SUCCEEDED(a1->GetDesc1(&desc)) {return}
	gfx.software = .SOFTWARE in desc.Flags
	gfx.vendor, gfx.device_id, gfx.adapter_luid = desc.VendorId, desc.DeviceId, desc.AdapterLuid
	// UTF-16 to UTF-8 by hand: no allocation, and the name is ASCII in practice.
	n := 0
	for c in desc.Description {
		if c == 0 {break}
		r := rune(c)
		if r >= 0xD800 && r <= 0xDFFF {r = '?'} // a lone half of a pair: not worth decoding
		if r < 0x80 {
			if n + 1 > len(gfx.adapter_name) {break}
			gfx.adapter_name[n] = u8(r)
			n += 1
		} else if r < 0x800 {
			if n + 2 > len(gfx.adapter_name) {break}
			gfx.adapter_name[n], gfx.adapter_name[n + 1] = u8(0xC0 | (r >> 6)), u8(0x80 | (r & 0x3F))
			n += 2
		} else {
			if n + 3 > len(gfx.adapter_name) {break}
			gfx.adapter_name[n], gfx.adapter_name[n + 1], gfx.adapter_name[n + 2] = u8(0xE0 | (r >> 12)), u8(0x80 | ((r >> 6) & 0x3F)), u8(0x80 | (r & 0x3F))
			n += 3
		}
	}
	gfx.adapter_name_len = n
}

// The adapter the device runs on (caller releases), or nil.
@(private)
gfx_device_adapter :: proc(gfx: ^Gfx) -> ^dxgi.IAdapter {
	if gfx.device == nil {return nil}
	dd: ^dxgi.IDevice
	if !win.SUCCEEDED(gfx.device->QueryInterface(dxgi.IDevice_UUID, (^rawptr)(&dd))) || dd == nil {return nil}
	defer dd->Release()
	adapter: ^dxgi.IAdapter
	if !win.SUCCEEDED(dd->GetAdapter(&adapter)) {return nil}
	return adapter
}

gfx_adapter_name :: proc(gfx: ^Gfx) -> string {return string(gfx.adapter_name[:gfx.adapter_name_len])}

// One line for the log: `hardware|warp-fallback|warp-forced, adapter "<name>"
// vendor 0x.... software=<bool> level 11_1`. No paths. Writes into buf.
@(optimization_mode = "favor_size")
gfx_describe :: proc(gfx: ^Gfx, buf: []u8) -> string {
	how := "hardware"
	switch gfx.how {
	case .Hardware: how = "hardware"
	case .Warp_Fallback: how = "warp-fallback"
	case .Warp_Forced: how = "warp-forced"
	}
	level := "11_1" if gfx.feature_level == ._11_1 else "11_0" if gfx.feature_level == ._11_0 else "other"
	return fmt.bprintf(buf, "%s, adapter \"%s\" vendor 0x%04X device 0x%04X software=%v level %s", how, gfx_adapter_name(gfx), gfx.vendor, gfx.device_id, gfx.software, level)
}

// A real device drawing into an offscreen texture instead of a swapchain: no
// HWND, no message pump, nothing on screen, and the process exits when the
// caller is done with it.
//
// This exists because a D3D device does not need a *window* — only a swapchain
// does — but the only way to get one here used to be gfx_init, so every headless
// mode that needed the GPU (`drawcount`, `atlasgrowtest`) created a visible
// window it never pumped. That is what the project notes warns about, and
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
	return gfx, gfx_offscreen_target(&gfx)
}

when NEWTPAD_TESTS {
	// An offscreen device made on the adapter that carries DXGI's SOFTWARE flag
	// (the Microsoft Basic Render Driver), with D3D_DRIVER_TYPE_UNKNOWN: what a
	// .HARDWARE request gets over Remote Desktop. gfx_adopt_device records it as
	// the ladder would (`how` = .Hardware), so a test can check that `software`
	// comes from the adapter. ok=false when no such adapter is enumerated.
	gfx_test_init_offscreen_basic_render :: proc(width, height: i32) -> (gfx: Gfx, ok: bool) {
		gfx.width, gfx.height = width, height
		gfx.buf_w, gfx.buf_h = width, height
		factory: ^dxgi.IFactory1
		if !win.SUCCEEDED(dxgi.CreateDXGIFactory1(dxgi.IFactory1_UUID, (^rawptr)(&factory))) || factory == nil {return}
		defer factory->Release()
		for i: u32 = 0; ; i += 1 {
			a: ^dxgi.IAdapter1
			if !win.SUCCEEDED(factory->EnumAdapters1(i, &a)) || a == nil {break}
			desc: dxgi.ADAPTER_DESC1
			soft := win.SUCCEEDED(a->GetDesc1(&desc)) && .SOFTWARE in desc.Flags
			if soft {
				levels := [?]d3d.FEATURE_LEVEL{._11_1, ._11_0}
				device: ^d3d.IDevice
				ctx: ^d3d.IDeviceContext
				hr := d3d.CreateDevice((^dxgi.IAdapter)(a), .UNKNOWN, nil, {.BGRA_SUPPORT}, raw_data(levels[:]), u32(len(levels)), d3d.SDK_VERSION, &device, nil, &ctx)
				a->Release()
				if !win.SUCCEEDED(hr) {return}
				gfx_adopt_device(&gfx, device, ctx, .Hardware)
				return gfx, gfx_offscreen_target(&gfx)
			}
			a->Release()
		}
		return
	}
}

// The offscreen render target and its view, on gfx.device, at gfx.width x height.
@(private)
gfx_offscreen_target :: proc(gfx: ^Gfx) -> bool {
	width, height := gfx.width, gfx.height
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
		return false
	}
	if hr := gfx.device->CreateRenderTargetView((^d3d.IResource)(gfx.offscreen), &SRGB_RTV, &gfx.rtv); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateRenderTargetView(offscreen) failed: 0x%X", u32(hr))
		return false
	}
	return true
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
	if gfx.ctx1 != nil {gfx.ctx1.Release((^d3d.IUnknown)(gfx.ctx1));gfx.ctx1 = nil}
	if gfx.ctx != nil {gfx.ctx->Release();gfx.ctx = nil}
	if gfx.device != nil {gfx.device->Release();gfx.device = nil}
}

// Where the windowed init stopped, and with what HRESULT, for the start-up
// failure message (program/startup_gfx.odin).
Gfx_Init_Step :: enum u8 {
	None,
	Device,
	Swap_Chain,
}

gfx_init :: proc(w: ^Window) -> (gfx: Gfx, ok: bool) {
	step: Gfx_Init_Step
	gfx, step, _ = gfx_init_ex(w)
	return gfx, step == .None
}

gfx_init_ex :: proc(w: ^Window) -> (gfx: Gfx, step: Gfx_Init_Step, hr: i32) {
	gfx.width = w.width
	gfx.height = w.height
	if !gfx_create_device(&gfx) {
		return gfx, .Device, gfx.hr_warp
	}
	if !gfx_create_swapchain(&gfx, w.hwnd, &hr) {
		return gfx, .Swap_Chain, hr
	}
	return gfx, .None, 0
}

// The swap chain, from THE DEVICE'S OWN FACTORY (the one that enumerated its
// adapter), which is Microsoft's documented pattern. A separately created
// factory happened to work on WARP here, but on a machine with two adapters it
// is a different object from the one the device belongs to.
@(private)
@(optimization_mode = "favor_size")
gfx_create_swapchain :: proc(gfx: ^Gfx, hwnd: win.HWND, out_hr: ^i32) -> bool {
	when NEWTPAD_TESTS {
		if .Swap_Chain in gfx_test_fail() {
			out_hr^ = GFX_TEST_FAIL_HR
			return false
		}
	}
	factory := gfx_device_factory(gfx)
	if factory == nil {
		out_hr^ = i32(-2147467259) // E_FAIL: the device has no adapter to ask
		return false
	}
	defer factory->Release()
	gfx.tearing = gfx_check_tearing(factory)

	// The swapchain buffer is fixed at the largest a window can be, so resizing
	// the window only moves the viewport — it never reallocates the swapchain
	// (ResizeBuffers stalls the GPU and is what made resize stutter). SCALING_NONE
	// presents the top-left window-sized region of the buffer 1:1.
	gfx.buf_w = max(i32(win.GetSystemMetrics(win.SM_CXMAXTRACK)), gfx.width, gfx.buf_w)
	gfx.buf_h = max(i32(win.GetSystemMetrics(win.SM_CYMAXTRACK)), gfx.height, gfx.buf_h)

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
	if hr := factory->CreateSwapChainForHwnd((^dxgi.IUnknown)(rawptr(gfx.device)), hwnd, &desc, nil, nil, &swapchain1); !win.SUCCEEDED(hr) {
		base.log_error("gfx: CreateSwapChainForHwnd failed: 0x%X", u32(hr))
		out_hr^ = i32(hr)
		return false
	}
	gfx.swapchain = (^dxgi.ISwapChain)(rawptr(swapchain1))
	gfx.hwnd = hwnd
	// Alt+Enter is a key of Newtpad (every match of Find gets a caret). Without this DXGI takes
	// it for itself and makes the window a full screen of its own.
	factory->MakeWindowAssociation(hwnd, {.NO_ALT_ENTER})
	when NEWTPAD_TESTS {g_swapchain_factory = rawptr(factory)}
	gfx_create_rtv(gfx)
	return true
}

// The factory that enumerated the device's adapter (caller releases), or nil.
@(private)
gfx_device_factory :: proc(gfx: ^Gfx) -> ^dxgi.IFactory2 {
	adapter := gfx_device_adapter(gfx)
	if adapter == nil {return nil}
	defer adapter->Release()
	factory: ^dxgi.IFactory2
	if !win.SUCCEEDED(adapter->GetParent(dxgi.IFactory2_UUID, (^rawptr)(&factory))) {return nil}
	return factory
}

when NEWTPAD_TESTS {
	// The factory gfx_create_swapchain made the chain with, for identity only
	// (never dereferenced). Recorded because the swap chain cannot say: asked
	// with GetParent, DXGI answers with the DEVICE's factory even for a chain a
	// separate factory made (measured 2026-12-19, RTX 4090 and WARP).
	@(private = "file")
	g_swapchain_factory: rawptr

	// Pointer identity: the factory that made the swap chain IS the factory of
	// the device's adapter (gfxwarptest). COM gives one pointer per interface of
	// one object, so equal pointers mean one factory; the device's adapter keeps
	// its factory alive, so the address cannot have been reused.
	gfx_swapchain_factory_is_device_factory :: proc(gfx: ^Gfx) -> bool {
		if gfx.swapchain == nil || g_swapchain_factory == nil {return false}
		df := gfx_device_factory(gfx)
		if df == nil {return false}
		defer df->Release()
		return rawptr(df) == g_swapchain_factory
	}
}

@(private)
@(optimization_mode = "favor_size")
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

@(optimization_mode = "favor_size")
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
		// The HRESULT matters: a device removed during the resize reports it here
		// first, and Microsoft names both Present and ResizeBuffers as the places
		// to look. Without this the loss surfaced only at the next Present.
		hr := gfx.swapchain->ResizeBuffers(0, u32(gfx.buf_w), u32(gfx.buf_h), .UNKNOWN, {.ALLOW_TEARING} if gfx.tearing else {})
		when NEWTPAD_TESTS {
			if g_test_resize_lost > 0 {
				g_test_resize_lost -= 1
				hr = dxgi.ERROR_DEVICE_REMOVED
			}
		}
		if hr == dxgi.ERROR_DEVICE_REMOVED || hr == dxgi.ERROR_DEVICE_RESET {
			gfx.lost = true
			return
		}
		gfx_create_rtv(gfx)
	}
}

// Bind the backbuffer, set the viewport, and clear. Draw calls go after this.
gfx_begin_frame :: proc(gfx: ^Gfx, r, g, b: f32) {
	// Nothing may be issued against a dead device, and rtv is nil when the target
	// could not be created — binding it would render into nothing at best.
	if gfx.lost || gfx.rtv == nil {return}
	back := [5]f32{r, g, b, f32(gfx.width), f32(gfx.height)}
	if look_takes(&back, size_of(back)) {return}
	// Linearized, because ClearRenderTargetView on an sRGB-typed view treats the
	// color it is given as LINEAR and encodes it on write -- exactly as a shader
	// return value is treated. The caller hands us an sRGB value (a theme file
	// says #221F1C), so passing it through raw brightens the whole canvas by a
	// full gamma stop.
	//
	// That shipped in v0.26.0 and the owner's word for it was "all washed out". The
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
	// In software, clear the WINDOW's part of the buffer only (ctx1 is held only
	// then). The swap chain's buffer is the largest window the desktop allows
	// (gfx_create_swapchain), 4500 x 2660 here, and SCALING_NONE presents only the
	// top-left window-sized part of it. On a GPU clearing all of it is free, and
	// stays the plain clear; on WARP it is a CPU fill of ~48 MB a frame:
	// 5.4 ms of a 5.3-5.4 ms frame, measured by gfxframeperf (RTX 4090 host,
	// 2026-12-19). ClearView takes the same color ClearRenderTargetView does
	// (linear, encoded on write through the sRGB view: gfxwarptest reads it back).
	if gfx.ctx1 != nil {
		r := d3d.RECT{0, 0, gfx.width, gfx.height}
		gfx.ctx1.ClearView(gfx.ctx1, (^d3d.IView)(gfx.rtv), &color, &r, 1)
	} else {
		gfx.ctx->ClearRenderTargetView(gfx.rtv, &color)
	}
	// Reset to default opaque blend so per-pass blend state never leaks frames.
	gfx.ctx->OMSetBlendState(nil, nil, 0xFFFFFFFF)
}

when NEWTPAD_TESTS {
	// gfxframeperf's control: clear the whole target as before ClearView, so the
	// two can be measured in one run. Takes the 11.1 context away and gives it back.
	@(private = "file")
	g_ctx1_stash: ^IDeviceContext1
	gfx_test_full_clear :: proc(gfx: ^Gfx, on: bool) {
		if on && gfx.ctx1 != nil {g_ctx1_stash, gfx.ctx1 = gfx.ctx1, nil}
		if !on && g_ctx1_stash != nil {gfx.ctx1, g_ctx1_stash = g_ctx1_stash, nil}
	}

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

when NEWTPAD_TESTS {
	g_frames_shown: int // frames that went to the window (idledrawtest)
}

// Present the frame. sync=1 = vsync (default, calm GPU); sync=0 = immediate,
// used during a live resize so per-WM_SIZE presents don't each block on vblank.
// Sync-0 needs the ALLOW_TEARING present flag to actually be immediate (otherwise
// a flip-model present stays vblank-locked).
gfx_end_frame :: proc(gfx: ^Gfx, sync: u32 = 1) -> Device_Status {
	if gfx.lost {return .Lost}
	if look_takes(nil, 0) {return .Ok}
	when NEWTPAD_TESTS {g_frames_shown += 1}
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
	when NEWTPAD_TESTS {
		if g_test_present_lost > 0 {
			g_test_present_lost -= 1
			hr = dxgi.ERROR_DEVICE_REMOVED
		}
	}
	if hr == dxgi.ERROR_DEVICE_REMOVED || hr == dxgi.ERROR_DEVICE_RESET {
		gfx.lost = true
		return .Lost
	}
	return .Ok
}

gfx_is_lost :: proc(gfx: ^Gfx) -> bool {return gfx.lost}

// Release the device so that another can take the same window at once: a
// recovery (gfx_recover) and start-up's second attempt on WARP. The caller has
// released every other device object first. The chain's references go first,
// then unbind and flush: the context destroys a released object only at a
// flush, and until then the window still has a swap chain (the new one would
// fail with E_ACCESSDENIED).
@(optimization_mode = "favor_size")
gfx_release_for_new :: proc(gfx: ^Gfx) {
	when NEWTPAD_TESTS {
		if g_capture.staging != nil {g_capture.staging->Release();g_capture.staging = nil}
		g_capture.copied = false
	}
	if gfx.rtv != nil {gfx.rtv->Release();gfx.rtv = nil}
	if gfx.swapchain != nil {gfx.swapchain->Release();gfx.swapchain = nil}
	if gfx.ctx != nil {
		gfx.ctx->ClearState()
		gfx.ctx->Flush()
	}
	gfx_destroy(gfx)
}

// Make the device again after a loss: the ladder from the
// top (gfx_force_software first, to land on WARP), a new swap chain for the same
// window, its render target. The window and buffer sizes carry over.
//
// The CALLER releases every other device object first (text_device_release,
// quads_release, image_pipeline_release, every texture) and makes them again
// after: they belong to the dead device. A flip-model window takes one swap
// chain at a time, so the old one is unbound and flushed (ClearState + Flush,
// Microsoft's pattern for deferred destruction) and released before the new one.
// False: no device, or no swap chain on it. `gfx` is then inert (lost) and the
// caller falls back to save and close.
@(optimization_mode = "favor_size")
gfx_recover :: proc(gfx: ^Gfx) -> bool {
	hwnd, offscreen := gfx.hwnd, gfx.offscreen != nil
	w, h, bw, bh := gfx.width, gfx.height, gfx.buf_w, gfx.buf_h
	gfx_release_for_new(gfx)
	fresh: Gfx
	fresh.width, fresh.height, fresh.buf_w, fresh.buf_h = w, h, bw, bh
	ok := gfx_create_device(&fresh)
	if ok && hwnd != nil {
		hr: i32
		ok = gfx_create_swapchain(&fresh, hwnd, &hr)
		ok = ok && fresh.rtv != nil
	} else if ok && offscreen {
		ok = gfx_offscreen_target(&fresh)
	}
	fresh.hwnd = hwnd
	fresh.lost = !ok
	gfx^ = fresh
	return ok
}

when NEWTPAD_TESTS {
	// devicelosttest: Present reports DXGI_ERROR_DEVICE_REMOVED, as a real one
	// would, on the next `n` presents. The device itself is fine; recovery
	// replaces it all the same, which is the path under test.
	g_test_present_lost: int
	// The same for ResizeBuffers (a resize past the buffer's size).
	g_test_resize_lost: int

	// Keep the current device alive past gfx_recover (one more reference), so
	// "the device pointer changed" cannot pass by the allocator handing the new
	// device the old one's address. Drop it with gfx_test_drop_held.
	gfx_test_hold_device :: proc(gfx: ^Gfx) -> rawptr {
		if gfx.device == nil {return nil}
		gfx.device->AddRef()
		return rawptr(gfx.device)
	}
	// Returns the device's count after the drop: 0 when nothing else held it.
	gfx_test_drop_held :: proc(p: rawptr) -> u32 {
		if p == nil {return 0}
		return (^d3d.IDevice)(p)->Release()
	}
}

// Test seam. A real device removal needs a TDR or a driver update, neither of
// which can be provoked here, so this is the only way to exercise the paths that
// must go inert afterwards. It sets the same flag Present would.
gfx_force_lost :: proc(gfx: ^Gfx) {gfx.lost = true}
