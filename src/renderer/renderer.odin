// Layer: renderer — the CPU-side draw list (UI spec §19.3). It owns no GPU
// object: per the layer rule all D3D11/COM lives in platform, and this package
// hands platform plain-data instance slices (plat.Quad, plat.Text_Instance).
//
// THE START OF THE RENDERER EXTRACTION (Hearth plan, batch 1). Today only the
// CHROME draws through a Draw_List -- tab rail, menu bar and dropdowns, palette,
// find bar, filter banner, status bar, Settings / Font pages, history panel. The
// document passes (editor, grid, preview) still call plat.quads_draw and
// plat.text_draw directly; moving them, and moving quads.odin's pipeline and the
// glyph pass here, is the plan's batch 10.
//
// What it buys: before it, every chrome rect and every chrome string was its own
// Map + DrawInstanced (a menu-open frame measured ~90 draws), and every string
// heap-allocated its own instance array. Now program appends commands in paint
// order; consecutive commands of one kind merge into one run; flush submits one
// draw per run. Order is preserved exactly -- a run boundary is wherever the kind
// changes -- so the instance stream the GPU consumes is the same bytes in the
// same order, which drawcount's frame digest checks (it is blind to call
// boundaries by design, see platform/draw_trace.odin).
//
// Memory: the three arrays live on context.temp_allocator (the project rules's Memory
// row): built and flushed inside one frame, freed by the frame's free_all, or by
// on_resize's own per-invocation arena when the repaint comes from WM_SIZE.
// No new arena.
//
// Not here yet: scissor commands (§19.3 lists them; no chrome surface clips
// today, so a command with no producer would be dead code). Icon glyphs landed
// in batch 2 as `glyph`: an atlas entry like any other, no new kind.
package renderer

import plat "src:platform"

Cmd_Kind :: enum u8 {
	Rects,
	Glyphs,
}

// One run of instances of one kind: rects[first:first+count] or
// glyphs[first:first+count].
Cmd :: struct {
	kind:  Cmd_Kind,
	first: int,
	count: int,
}

Draw_List :: struct {
	gfx:    ^plat.Gfx,
	qp:     ^plat.Quad_Pipeline,
	txt:    ^plat.Text,
	rects:  [dynamic]plat.Quad,
	glyphs: [dynamic]plat.Text_Instance,
	cmds:   [dynamic]Cmd,
	// Runs flush issued, for drawcount and the tests (one per run per MAX_*
	// chunk). The platform counters count the same draws from the other side.
	runs:   int,
}

// Start an empty list on the frame's temp allocator.
begin :: proc(dl: ^Draw_List, gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, txt: ^plat.Text, allocator := context.temp_allocator) {
	dl^ = Draw_List {
		gfx    = gfx,
		qp     = qp,
		txt    = txt,
		rects  = make([dynamic]plat.Quad, 0, 256, allocator),
		glyphs = make([dynamic]plat.Text_Instance, 0, 2048, allocator),
		cmds   = make([dynamic]Cmd, 0, 64, allocator),
	}
}

@(private)
note :: proc(dl: ^Draw_List, kind: Cmd_Kind, first, n: int) {
	if n <= 0 {return}
	if k := len(dl.cmds); k > 0 && dl.cmds[k - 1].kind == kind {
		dl.cmds[k - 1].count += n // same kind as the last command: one run
		return
	}
	append(&dl.cmds, Cmd{kind, first, n})
}

// Append rects, in order, after everything already in the list.
rects :: proc(dl: ^Draw_List, qs: []plat.Quad) {
	if len(qs) == 0 {return}
	first := len(dl.rects)
	append(&dl.rects, ..qs)
	note(dl, .Rects, first, len(qs))
}

rect :: proc(dl: ^Draw_List, q: plat.Quad) {
	first := len(dl.rects)
	append(&dl.rects, q)
	note(dl, .Rects, first, 1)
}

// A string, placed by the same glyph walk plat.text_draw uses (so position,
// snapping and the atlas UVs are what that call would have drawn).
text :: proc(dl: ^Draw_List, s: string, x, y, px: f32, color: [4]f32, set := plat.Font_Set.UI) {
	first := len(dl.glyphs)
	plat.text_glyphs(dl.gfx, dl.txt, s, x, y, px, color, nil, set, &dl.glyphs)
	note(dl, .Glyphs, first, len(dl.glyphs) - first)
}

// One atlas glyph instance -- an icon (Hearth batch 2: icons are atlas entries
// under the reserved .Icon set, so they need no new kind and batch with text).
glyph :: proc(dl: ^Draw_List, g: plat.Text_Instance) {
	first := len(dl.glyphs)
	append(&dl.glyphs, g)
	note(dl, .Glyphs, first, 1)
}

// Submit every run in order and empty the list. The atlas cannot move between
// the walk that produced a glyph's UVs and this flush: it is grown or recycled
// only in plat.text_frame_begin, before any draw of the frame.
flush :: proc(dl: ^Draw_List) {
	for c in dl.cmds {
		switch c.kind {
		case .Rects:
			for i := 0; i < c.count; i += plat.MAX_QUADS {
				n := min(plat.MAX_QUADS, c.count - i)
				plat.quads_draw(dl.gfx, dl.qp, dl.rects[c.first + i:c.first + i + n])
				dl.runs += 1
			}
		case .Glyphs:
			for i := 0; i < c.count; i += plat.MAX_TEXT_INSTANCES {
				n := min(plat.MAX_TEXT_INSTANCES, c.count - i)
				plat.text_submit(dl.gfx, dl.txt, dl.glyphs[c.first + i:c.first + i + n])
				dl.runs += 1
			}
		}
	}
	clear(&dl.rects)
	clear(&dl.glyphs)
	clear(&dl.cmds)
}
