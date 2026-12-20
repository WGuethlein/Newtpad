// Layer: platform -- image decoding (WIC) and per-image textures for the
// markdown preview (HANDOFF 6dv, batch 4 item 1).
//
// Two halves with two threading rules, and the split is the point:
//
//   * image_decode runs on a WORKER thread and nowhere else. It takes the file's
//     bytes (already read, share-everything, by the caller), decodes the first
//     frame through WIC from MEMORY -- an IWICStream over the buffer, so no file
//     handle is ever held -- and converts to straight RGBA8. It refuses before
//     allocating pixels when width*height*4 is over the caller's cap, and it
//     refuses outright on the main thread (image_set_main_thread), because a
//     decode of a large JPEG is tens of milliseconds and a frame never waits.
//   * image_tex_* and image_draw run on the MAIN thread, which owns the device:
//     an immutable R8G8B8A8_UNORM_SRGB texture per image (sampling it yields
//     linear light, which is what the sRGB render target expects) drawn as one
//     instanced quad through its own small pipeline.
//
// WIC is declared here by hand, only the methods used, as DirectWrite's slice is
// in text.odin: Odin's vendor tree has no WIC bindings.
package platform

import "core:fmt"
import "core:mem"
import d3d "vendor:directx/d3d11"
import win "core:sys/windows"

// --- WIC, the slice we use ------------------------------------------------------------

@(private = "file")
WIC_Factory :: struct {
	using vtbl: ^WIC_Factory_VT,
}
@(private = "file")
WIC_Factory_VT :: struct {
	QueryInterface:              rawptr,
	AddRef:                      rawptr,
	Release:                     proc "system" (this: rawptr) -> u32,
	CreateDecoderFromFilename:   rawptr,
	CreateDecoderFromStream:     proc "system" (this: ^WIC_Factory, stream: rawptr, vendor: ^win.GUID, options: u32, out: ^^WIC_Decoder) -> win.HRESULT,
	CreateDecoderFromFileHandle: rawptr,
	CreateComponentInfo:         rawptr,
	CreateDecoder:               proc "system" (this: ^WIC_Factory, container, vendor: ^win.GUID, out: ^^WIC_Decoder) -> win.HRESULT,
	CreateEncoder:               rawptr,
	CreatePalette:               rawptr,
	CreateFormatConverter:       rawptr,
	CreateBitmapScaler:          rawptr,
	CreateBitmapClipper:         rawptr,
	CreateBitmapFlipRotator:     rawptr,
	CreateStream:                proc "system" (this: ^WIC_Factory, out: ^^WIC_Stream) -> win.HRESULT,
}

@(private = "file")
WIC_Stream :: struct {
	using vtbl: ^WIC_Stream_VT,
}
@(private = "file")
WIC_Stream_VT :: struct {
	QueryInterface:              rawptr,
	AddRef:                      rawptr,
	Release:                     proc "system" (this: rawptr) -> u32,
	// ISequentialStream, IStream
	Read, Write:                 rawptr,
	Seek, SetSize, CopyTo:       rawptr,
	Commit, Revert:              rawptr,
	LockRegion, UnlockRegion:    rawptr,
	Stat, Clone:                 rawptr,
	// IWICStream
	InitializeFromIStream:       rawptr,
	InitializeFromFilename:      rawptr,
	InitializeFromMemory:        proc "system" (this: ^WIC_Stream, buf: [^]u8, size: u32) -> win.HRESULT,
	InitializeFromIStreamRegion: rawptr,
}

@(private = "file")
WIC_Decoder :: struct {
	using vtbl: ^WIC_Decoder_VT,
}
@(private = "file")
WIC_Decoder_VT :: struct {
	QueryInterface:         rawptr,
	AddRef:                 rawptr,
	Release:                proc "system" (this: rawptr) -> u32,
	QueryCapability:        rawptr,
	Initialize:             proc "system" (this: ^WIC_Decoder, stream: rawptr, options: u32) -> win.HRESULT,
	GetContainerFormat:     rawptr,
	GetDecoderInfo:         rawptr,
	CopyPalette:            rawptr,
	GetMetadataQueryReader: rawptr,
	GetPreview:             rawptr,
	GetColorContexts:       rawptr,
	GetThumbnail:           rawptr,
	GetFrameCount:          rawptr,
	GetFrame:               proc "system" (this: ^WIC_Decoder, index: u32, out: ^^WIC_Source) -> win.HRESULT,
}

// IWICBitmapSource: a frame and a converted bitmap are both read through it.
@(private = "file")
WIC_Source :: struct {
	using vtbl: ^WIC_Source_VT,
}
@(private = "file")
WIC_Source_VT :: struct {
	QueryInterface: rawptr,
	AddRef:         rawptr,
	Release:        proc "system" (this: rawptr) -> u32,
	GetSize:        proc "system" (this: ^WIC_Source, w, h: ^u32) -> win.HRESULT,
	GetPixelFormat: rawptr,
	GetResolution:  rawptr,
	CopyPalette:    rawptr,
	CopyPixels:     proc "system" (this: ^WIC_Source, rect: rawptr, stride: u32, size: u32, buf: [^]u8) -> win.HRESULT,
}

foreign import wcodecs "system:windowscodecs.lib"
@(default_calling_convention = "system")
foreign wcodecs {
	WICConvertBitmapSource :: proc(dst_format: ^win.GUID, src: ^WIC_Source, out: ^^WIC_Source) -> win.HRESULT ---
}

@(private = "file")
CLSID_WICImagingFactory := win.GUID{0xcacaf262, 0x9370, 0x4615, {0xa1, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a}}
@(private = "file")
IID_IWICImagingFactory := win.GUID{0xec5ec8a9, 0xc395, 0x4314, {0x9c, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70}}
@(private = "file")
GUID_WICPixelFormat32bppRGBA := win.GUID{0xf5c7ad2d, 0x6a8d, 0x43dd, {0xa7, 0xa8, 0xa2, 0x99, 0x35, 0x26, 0x1a, 0xe9}}

// --- decoding (worker thread) ---------------------------------------------------------

Image_Error :: enum u8 {
	None,
	Main_Thread, // asked on the UI thread: refused, never decoded (a frame never waits)
	Too_Large, // width*height*4 over the caller's cap: refused before any pixels
	Decode, // not an image WIC can read (corrupt, truncated, unknown format)
	Com, // WIC itself unavailable
}

// A decoded image: straight (non-premultiplied) RGBA8, rows tightly packed.
Image :: struct {
	w, h:   int,
	pixels: []u8,
}

@(private = "file")
g_image_main_thread: u32

// Record the UI thread, so image_decode can refuse to run on it. Called once by
// main (and by the test that checks the refusal).
image_set_main_thread :: proc() {g_image_main_thread = win.GetCurrentThreadId()}

image_on_main_thread :: proc() -> bool {
	return g_image_main_thread != 0 && win.GetCurrentThreadId() == g_image_main_thread
}

// The containers a caller may restrict a decode to (HTML reader spec §4.2). The
// zero set is "any codec WIC has registered" -- the Markdown preview's decode,
// unchanged.
Image_Format :: enum u8 {
	Png,
	Jpeg,
	Gif,
	Webp,
}
Image_Formats :: bit_set[Image_Format;u8]
IMAGE_FORMATS_READER :: Image_Formats{.Png, .Jpeg, .Gif, .Webp}

// The GUIDs are wincodec.h's (SDK 10.0.28000), checked against the header.
@(private = "file")
GUID_VendorMicrosoftBuiltIn := win.GUID{0x257a30fd, 0x06b6, 0x462b, {0xae, 0xa4, 0x63, 0xf7, 0x0b, 0x86, 0xe5, 0x33}}
@(private = "file")
GUID_Container := [Image_Format]win.GUID {
	.Png  = {0x1b7cfaf4, 0x713f, 0x473c, {0xbb, 0xcd, 0x61, 0x37, 0x42, 0x5f, 0xae, 0xaf}},
	.Jpeg = {0x19e4a5aa, 0x5662, 0x4fc5, {0xa0, 0xc0, 0x17, 0x58, 0x02, 0x8e, 0x10, 0x57}},
	.Gif  = {0x1f8a5601, 0x7d4d, 0x4cbd, {0x9c, 0x82, 0x1b, 0xc8, 0xd4, 0xee, 0xb9, 0xa5}},
	.Webp = {0xe094b0e2, 0x67f2, 0x45b3, {0xb0, 0xea, 0x11, 0x53, 0x37, 0xca, 0x7c, 0xf3}},
}

// The container `data` says it is, by its magic bytes alone.
@(optimization_mode = "favor_size")
image_magic :: proc(data: []u8) -> (f: Image_Format, ok: bool) {
	s := string(data)
	switch {
	case len(s) >= 8 && s[:8] == "\x89PNG\r\n\x1a\n":
		return .Png, true
	case len(s) >= 3 && s[:3] == "\xff\xd8\xff":
		return .Jpeg, true
	case len(s) >= 6 && (s[:6] == "GIF87a" || s[:6] == "GIF89a"):
		return .Gif, true
	case len(s) >= 12 && s[:4] == "RIFF" && s[8:12] == "WEBP":
		return .Webp, true
	}
	return
}

// Decode the first frame of `data`. `max_bytes` caps the DECODED size
// (width * height * 4), checked from the header before a pixel is allocated, so a
// 100 MB image is refused at the cost of reading its size.
//
// `formats` non-empty (the HTML reader): the bytes must be one of those containers
// by their magic, and only that container's decoder is asked for, preferring the
// built-in Microsoft one -- never a codec picked by sniffing the stream. WIC treats
// the vendor as a PREFERENCE: with the built-in decoder present (always, for these
// four) it is the one used.
image_decode :: proc(data: []u8, max_bytes: int, formats: Image_Formats = {}, allocator := context.allocator) -> (img: Image, err: Image_Error) {
	if image_on_main_thread() {return {}, .Main_Thread}
	if len(data) == 0 || len(data) > int(max(u32)) {return {}, .Decode}
	// Not `if ok {defer ...}`: a defer runs at the end of ITS block, which would
	// uninitialize COM before the first call.
	com := win.SUCCEEDED(win.CoInitializeEx(nil, .MULTITHREADED))
	defer if com {win.CoUninitialize()}

	factory: ^WIC_Factory
	if !win.SUCCEEDED(win.CoCreateInstance(&CLSID_WICImagingFactory, nil, win.CLSCTX_INPROC_SERVER, &IID_IWICImagingFactory, (^rawptr)(&factory))) || factory == nil {
		return {}, .Com
	}
	defer factory->Release()
	stream: ^WIC_Stream
	if !win.SUCCEEDED(factory->CreateStream(&stream)) || stream == nil {return {}, .Com}
	defer stream->Release()
	if !win.SUCCEEDED(stream->InitializeFromMemory(raw_data(data), u32(len(data)))) {return {}, .Decode}
	dec: ^WIC_Decoder
	if formats == {} {
		if !win.SUCCEEDED(factory->CreateDecoderFromStream(stream, nil, 0, &dec)) || dec == nil {return {}, .Decode}
	} else {
		f, fok := image_magic(data)
		if !fok || f not_in formats {return {}, .Decode}
		if !win.SUCCEEDED(factory->CreateDecoder(&GUID_Container[f], &GUID_VendorMicrosoftBuiltIn, &dec)) || dec == nil {return {}, .Decode}
		if !win.SUCCEEDED(dec->Initialize(stream, 0)) {
			dec->Release()
			return {}, .Decode
		}
	}
	defer dec->Release()
	frame: ^WIC_Source
	if !win.SUCCEEDED(dec->GetFrame(0, &frame)) || frame == nil {return {}, .Decode}
	defer frame->Release()
	w, h: u32
	if !win.SUCCEEDED(frame->GetSize(&w, &h)) || w == 0 || h == 0 {return {}, .Decode}
	need := int(w) * int(h) * 4
	if need > max_bytes {return {int(w), int(h), nil}, .Too_Large}
	conv: ^WIC_Source
	if !win.SUCCEEDED(WICConvertBitmapSource(&GUID_WICPixelFormat32bppRGBA, frame, &conv)) || conv == nil {return {}, .Decode}
	defer conv->Release()
	px, aerr := make([]u8, need, allocator)
	if aerr != nil {return {}, .Too_Large}
	if !win.SUCCEEDED(conv->CopyPixels(nil, w * 4, u32(need), raw_data(px))) {
		delete(px, allocator)
		return {}, .Decode
	}
	return {int(w), int(h), px}, .None
}

// --- textures and drawing (main thread) ------------------------------------------------

Image_Tex :: struct {
	tex: ^d3d.ITexture2D,
	srv: ^d3d.IShaderResourceView,
	w, h: int,
}

image_tex_create :: proc(gfx: ^Gfx, img: Image) -> (it: Image_Tex, ok: bool) {
	if gfx == nil || gfx.device == nil || img.w <= 0 || img.h <= 0 || len(img.pixels) < img.w * img.h * 4 {return}
	desc := d3d.TEXTURE2D_DESC {
		Width      = u32(img.w),
		Height     = u32(img.h),
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8G8B8A8_UNORM_SRGB,
		SampleDesc = {Count = 1},
		Usage      = .IMMUTABLE,
		BindFlags  = {.SHADER_RESOURCE},
	}
	init := d3d.SUBRESOURCE_DATA {
		pSysMem     = raw_data(img.pixels),
		SysMemPitch = u32(img.w * 4),
	}
	if hr := gfx.device->CreateTexture2D(&desc, &init, &it.tex); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateTexture2D(image %dx%d) failed: 0x%X", img.w, img.h, u32(hr))
		return {}, false
	}
	if hr := gfx.device->CreateShaderResourceView((^d3d.IResource)(it.tex), nil, &it.srv); !win.SUCCEEDED(hr) {
		it.tex->Release()
		return {}, false
	}
	it.w, it.h = img.w, img.h
	return it, true
}

image_tex_free :: proc(it: ^Image_Tex) {
	if it.srv != nil {it.srv->Release()}
	if it.tex != nil {it.tex->Release()}
	it^ = {}
}

Image_Pipeline :: struct {
	vs:        ^d3d.IVertexShader,
	ps:        ^d3d.IPixelShader,
	layout:    ^d3d.IInputLayout,
	instances: ^d3d.IBuffer,
	constants: ^d3d.IBuffer,
	sampler:   ^d3d.ISamplerState,
	blend:     ^d3d.IBlendState,
	ok:        bool,
}

@(private = "file")
Image_Instance :: struct {
	pos, size: [2]f32,
	v:         [2]f32, // the texture rows shown, top and bottom, 0..1: a cropped image
}

@(private = "file")
IMAGE_HLSL := `
cbuffer Constants : register(b0) { float2 screen_size; float2 _pad; };
Texture2D tex : register(t0);
SamplerState smp : register(s0);
struct VSIn { float2 ipos : IPOS; float2 isize : ISIZE; float2 iv : IV; uint vid : SV_VertexID; };
struct VSOut { float4 pos : SV_POSITION; float2 uv : UV; };
VSOut vs_main(VSIn i) {
	float2 corner = float2(i.vid & 1, (i.vid >> 1) & 1);
	float2 px = i.ipos + corner * i.isize;
	VSOut o;
	o.pos = float4(px.x / screen_size.x * 2.0 - 1.0, 1.0 - px.y / screen_size.y * 2.0, 0.0, 1.0);
	o.uv = float2(corner.x, lerp(i.iv.x, i.iv.y, corner.y));
	return o;
}
// The texture is _SRGB-typed, so the sample is already linear light: returned as
// is, straight alpha, for the sRGB target to encode.
float4 ps_main(VSOut i) : SV_TARGET { return tex.Sample(smp, i.uv); }
`

image_pipeline_init :: proc(gfx: ^Gfx) -> (ip: Image_Pipeline, ok: bool) {
	vs_blob, vs_ok := compile_shader(IMAGE_HLSL, "vs_main", "vs_5_0")
	if !vs_ok {return}
	defer vs_blob->Release()
	ps_blob, ps_ok := compile_shader(IMAGE_HLSL, "ps_main", "ps_5_0")
	if !ps_ok {return}
	defer ps_blob->Release()
	if !win.SUCCEEDED(gfx.device->CreateVertexShader(vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), nil, &ip.vs)) {return}
	if !win.SUCCEEDED(gfx.device->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nil, &ip.ps)) {return}
	layout := [?]d3d.INPUT_ELEMENT_DESC{
		{"IPOS", 0, .R32G32_FLOAT, 0, 0, .INSTANCE_DATA, 1},
		{"ISIZE", 0, .R32G32_FLOAT, 0, 8, .INSTANCE_DATA, 1},
		{"IV", 0, .R32G32_FLOAT, 0, 16, .INSTANCE_DATA, 1},
	}
	if !win.SUCCEEDED(gfx.device->CreateInputLayout(raw_data(layout[:]), u32(len(layout)), vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), &ip.layout)) {return}
	inst := d3d.BUFFER_DESC{ByteWidth = size_of(Image_Instance), Usage = .DYNAMIC, BindFlags = {.VERTEX_BUFFER}, CPUAccessFlags = {.WRITE}}
	if !win.SUCCEEDED(gfx.device->CreateBuffer(&inst, nil, &ip.instances)) {return}
	cb := d3d.BUFFER_DESC{ByteWidth = 16, Usage = .DYNAMIC, BindFlags = {.CONSTANT_BUFFER}, CPUAccessFlags = {.WRITE}}
	if !win.SUCCEEDED(gfx.device->CreateBuffer(&cb, nil, &ip.constants)) {return}
	samp := d3d.SAMPLER_DESC{Filter = .MIN_MAG_MIP_LINEAR, AddressU = .CLAMP, AddressV = .CLAMP, AddressW = .CLAMP, MaxLOD = 3.402823466e+38}
	if !win.SUCCEEDED(gfx.device->CreateSamplerState(&samp, &ip.sampler)) {return}
	bd: d3d.BLEND_DESC
	bd.RenderTarget[0] = {
		BlendEnable           = true,
		SrcBlend              = .SRC_ALPHA,
		DestBlend             = .INV_SRC_ALPHA,
		BlendOp               = .ADD,
		SrcBlendAlpha         = .ONE,
		DestBlendAlpha        = .INV_SRC_ALPHA,
		BlendOpAlpha          = .ADD,
		RenderTargetWriteMask = u8(d3d.COLOR_WRITE_ENABLE_ALL),
	}
	if !win.SUCCEEDED(gfx.device->CreateBlendState(&bd, &ip.blend)) {return}
	ip.ok = true
	return ip, true
}

// Draw one image texture stretched over (x, y, w, h), in pixels, showing texture
// rows v0..v1 (0..1): a block the pane admits only the top of is cropped, not
// squashed and not drawn past its admitted height.
// Release the pipeline's device objects (a lost device: gfx_recover). Zero after.
image_pipeline_release :: proc(ip: ^Image_Pipeline) {
	rel :: proc(p: ^^$T) {
		if p^ != nil {p^->Release();p^ = nil}
	}
	rel(&ip.vs)
	rel(&ip.ps)
	rel(&ip.layout)
	rel(&ip.instances)
	rel(&ip.constants)
	rel(&ip.sampler)
	rel(&ip.blend)
	ip^ = {}
}

image_draw :: proc(gfx: ^Gfx, ip: ^Image_Pipeline, it: ^Image_Tex, x, y, w, h: f32, v0: f32 = 0, v1: f32 = 1) {
	if ip == nil || !ip.ok || it == nil || it.srv == nil || w <= 0 || h <= 0 {return}
	ctx := gfx.ctx
	inst := Image_Instance{{x, y}, {w, h}, {v0, v1}}
	mapped: d3d.MAPPED_SUBRESOURCE
	if win.SUCCEEDED(ctx->Map((^d3d.IResource)(ip.instances), 0, .WRITE_DISCARD, {}, &mapped)) {
		mem.copy(mapped.pData, &inst, size_of(inst))
		ctx->Unmap((^d3d.IResource)(ip.instances), 0)
	}
	if win.SUCCEEDED(ctx->Map((^d3d.IResource)(ip.constants), 0, .WRITE_DISCARD, {}, &mapped)) {
		screen := [2]f32{f32(gfx.width), f32(gfx.height)}
		mem.copy(mapped.pData, &screen, size_of(screen))
		ctx->Unmap((^d3d.IResource)(ip.constants), 0)
	}
	stride, offset := u32(size_of(Image_Instance)), u32(0)
	ctx->OMSetBlendState(ip.blend, nil, 0xFFFFFFFF)
	ctx->IASetInputLayout(ip.layout)
	ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
	ctx->IASetVertexBuffers(0, 1, &ip.instances, &stride, &offset)
	ctx->VSSetShader(ip.vs, nil, 0)
	ctx->VSSetConstantBuffers(0, 1, &ip.constants)
	ctx->PSSetShader(ip.ps, nil, 0)
	ctx->PSSetShaderResources(0, 1, &it.srv)
	ctx->PSSetSamplers(0, 1, &ip.sampler)
	ctx->DrawInstanced(4, 1, 0, 0)
}
