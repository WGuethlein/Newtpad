// Layer: platform — accounting for what a frame actually costs, and for what it
// actually contains. Read by `newtpad drawcount`.
//
// Two instruments, and the split between them is the point.
//
//   * The COUNTERS answer "how many draw calls?". They are what says whether
//     batching the text pipeline did anything: today text_draw_spans does one
//     heap allocation, two buffer maps and one DrawInstanced per string, at 74
//     call sites, several inside per-row loops.
//
//   * The DIGEST answers "did the pixels move?". A draw-call count is exactly
//     the kind of assertion that passes while the content is wrong — halving the
//     count by dropping half the glyphs scores as a win. So the ordered stream of
//     instances the GPU consumes (position, size, color, UVs, per instance) is
//     hashed as well. Two runs that produce the same digest submitted the same
//     geometry in the same order, whatever number of DrawInstanced calls it took
//     to get there.
//
// The digest is deliberately blind to call boundaries: no per-call marker is
// mixed in, so merging two draws into one leaves it unchanged. That is the
// property the batching work needs — call count down, digest identical — and it
// is why the two instruments have to be read together. `drawcount` prints both.
//
// Three digests, not one. text and quad instances go to their own streams and
// also to a combined one in submission order, so a change that preserves each
// pass's content but reorders the passes against each other (drawing all text
// after all quads, say) shows up in `frame` while `text` and `quad` stay put.
// That distinction matters because the passes alpha-blend over each other:
// reordering them is a real pixel change, not a bookkeeping one.
package platform

import "base:intrinsics"

// The instance layouts are hashed as raw bytes, so any padding the compiler
// inserted would be hashed too — uninitialized, and therefore different between
// two runs that drew identical frames. Both structs are all-f32 today and pack
// exactly; these assert that nobody adds a field that breaks it.
#assert(size_of(Text_Instance) == 12 * size_of(f32))
// 16, not 8: batch 12 added radius [4]f32 and softness f32 for the rounded-box
// SDF, plus [3]f32 of explicit padding to keep the instance 16-byte aligned.
// The padding is DECLARED rather than left to the compiler precisely because of
// the note above -- these bytes are hashed, and implicit padding would be
// uninitialized and differ between two runs that drew the same frame.
// Hearth batch 1 took `stroke` out of that padding ([2]f32 left): still 64 bytes,
// which the UI design requires and this asserts.
#assert(size_of(Quad) == 16 * size_of(f32))
#assert(offset_of(Quad, stroke) == 13 * size_of(f32)) // ISTROKE's byte offset, 52, in quads_init

Draw_Stats :: struct {
	// Calls into text_draw_spans, including those whose string produced no
	// glyphs at all (a blank status field, a zero-length span). Those still pay
	// the allocation and the per-rune walk, so they are part of what batching
	// has to remove, and hiding them would understate the work.
	text_calls:     int,
	// Of those, the ones that reached DrawInstanced.
	text_draws:     int,
	// Calls into quads_draw that had a non-empty list (an empty one returns
	// before doing anything).
	quad_calls:     int,
	text_instances: int,
	quad_instances: int,
	// Instances the caller built that MAX_TEXT_INSTANCES / MAX_QUADS refused to
	// submit. Zero today, because each call draws one short string — but batching
	// is precisely the change that makes one call carry a whole frame's worth, and
	// the clamp is silent: it drops the tail and draws the rest. The digest would
	// register that (it hashes what was submitted, not what was asked for) but
	// only as "different", with nothing saying why. This says why.
	text_clamped:   int,
	quad_clamped:   int,
	text_digest:    u64,
	quad_digest:    u64,
	frame_digest:   u64,
}

@(private)
g_draw: Draw_Stats

// Hashing is off unless something asks for it: the product's frame loop should
// not pay ~100 KB of FNV per frame to compute a number nobody reads. The
// counters are a single increment each and stay always-on.
@(private)
g_draw_digest_on: bool

// FNV-1a, 64-bit. Chosen for being three lines with no table and no dependency;
// this is a change-detector, not a security primitive.
@(private)
FNV64_OFFSET :: 0xcbf29ce484222325
@(private)
FNV64_PRIME :: 0x00000100000001b3

@(private)
digest_bytes :: proc "contextless" (h: u64, b: []u8) -> u64 {
	x := h
	for c in b {
		x ~= u64(c)
		x *= FNV64_PRIME
	}
	return x
}

// Turn instance-stream hashing on or off. Resetting the counters also reseeds
// the digests, so enable this before the frame you intend to measure.
draw_digest_enable :: proc(on: bool) {g_draw_digest_on = on}

draw_stats :: proc() -> Draw_Stats {return g_draw}

// A LOOK AT THE NEXT PICTURE WITHOUT DRAWING IT. The idle frame loop wakes about once a
// second and has to know whether anything on the screen would change. Asking each thing
// that can change it (a worker's result, a notice that fades, a file that grew) would need
// a list, and what the list forgets stays on the screen as an old picture. So the frame is
// built as always, and every list that goes to the GPU goes into one number instead. The
// same number as the last look: the picture on the screen is right, and nothing is drawn.
//
// All of a frame goes through five procedures: gfx_begin_frame, quads_draw,
// text_submit_instances, image_draw and gfx_end_frame. Each one asks look_takes first. The
// textures are not in those lists, so a new one changes the number too (textures_made).
@(private = "file")
g_look: struct {
	on: bool,
	h:  u64,
}
@(private)
g_textures_made: u64

draw_look_begin :: proc() {g_look = {on = true, h = FNV64_OFFSET}}

// The number, never 0. `ok` false: the device is gone, and the picture on the screen may be
// too, so a real frame has to find that out.
draw_look_end :: proc(gfx: ^Gfx) -> (picture: u64, ok: bool) {
	made := g_textures_made
	look_takes(&made, size_of(made))
	g_look.on = false
	return max(g_look.h, 1), gfx.device != nil && gfx.device->GetDeviceRemovedReason() == 0
}

@(private)
look_takes :: proc "contextless" (p: rawptr, n: int) -> bool {
	if !g_look.on {return false}
	h := g_look.h
	b := ([^]u8)(p)[:n]
	#no_bounds_check for ; len(b) >= 8; b = b[8:] {
		h = (h ~ intrinsics.unaligned_load((^u64)(raw_data(b)))) * FNV64_PRIME
		h ~= h >> 32
	}
	for c in b {h = (h ~ u64(c)) * FNV64_PRIME}
	g_look.h = h
	return true
}

// A third instrument, for the seam tests (chromeseamtest): every glyph instance
// handed to the GPU, appended to `into` in submission order, so a test can hold
// what was DRAWN against what the layout says is clickable. nil (the product)
// costs one compare per submitted batch.
@(private)
g_draw_capture: ^[dynamic]Text_Instance
draw_capture :: proc(into: ^[dynamic]Text_Instance) {g_draw_capture = into}

draw_counts_reset :: proc() {
	g_draw = {}
	g_draw.text_digest = FNV64_OFFSET
	g_draw.quad_digest = FNV64_OFFSET
	g_draw.frame_digest = FNV64_OFFSET
}

// Called by text_draw_spans / quads_draw at the moment the instances are handed
// to the GPU — after the MAX_* clamp, so what is hashed is what is drawn and not
// what was asked for. A clamped-away instance is a real pixel difference and
// must not be hashed as though it had been submitted.
@(private)
draw_note_text :: proc "contextless" (inst: []Text_Instance) {
	g_draw.text_draws += 1
	g_draw.text_instances += len(inst)
	if !g_draw_digest_on || len(inst) == 0 {return}
	bytes := (cast([^]u8)raw_data(inst))[:len(inst) * size_of(Text_Instance)]
	g_draw.text_digest = digest_bytes(g_draw.text_digest, bytes)
	g_draw.frame_digest = digest_bytes(g_draw.frame_digest, bytes)
}

@(private)
draw_note_quads :: proc "contextless" (quads: []Quad) {
	g_draw.quad_instances += len(quads)
	if !g_draw_digest_on || len(quads) == 0 {return}
	bytes := (cast([^]u8)raw_data(quads))[:len(quads) * size_of(Quad)]
	g_draw.quad_digest = digest_bytes(g_draw.quad_digest, bytes)
	g_draw.frame_digest = digest_bytes(g_draw.frame_digest, bytes)
}
