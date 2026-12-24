// Layer: base (pure) -- WHERE TWO TEXTS OF ONE HISTORY DIFFER, by the pieces they are made of
// and without reading a byte: an undo of one cell in ten million rows names that cell.
package base

Pt_Hunk :: struct {
	old_at, old_n, new_at, new_n: int,
}

// The parts of `a` that are other ones in `b`, from the start on. Between them the bytes are
// the same; a part can be longer than it has to be. False: more than `most` of them, or more
// pieces than are worth a look.
pt_hunks :: proc(a, b: ^Node, most: int, allocator := context.temp_allocator) -> (hunks: []Pt_Hunk, ok: bool) {
	PIECES :: 200_000
	flat :: proc(t: ^Node, out: ^[dynamic]Piece) -> bool {
		if t == nil {return true}
		if !flat(t.left, out) || len(out) >= PIECES {return false}
		if n, err := append(out, t.piece); n != 1 || err != nil {return false}
		return flat(t.right, out)
	}
	pa, pb := make([dynamic]Piece, allocator), make([dynamic]Piece, allocator)
	flat(a, &pa) or_return
	flat(b, &pb) or_return
	out := make([dynamic]Pt_Hunk, allocator)
	h: Pt_Hunk
	open := false
	close :: proc(out: ^[dynamic]Pt_Hunk, h: Pt_Hunk, open: ^bool, most: int) -> bool {
		if !open^ {return true}
		open^ = false
		if len(out) >= most {return false}
		n, err := append(out, h)
		return n == 1 && err == nil
	}
	i, j, x, y := 0, 0, 0, 0 // pieces, and where in a and b they begin
	skip :: proc(p: ^[dynamic]Piece, i, at: ^int, n: int) {
		p[i^].start += n
		p[i^].len -= n
		at^ += n
		if p[i^].len == 0 {i^ += 1}
	}
	for {
		for i < len(pa) && pa[i].len == 0 {i += 1}
		for j < len(pb) && pb[j].len == 0 {j += 1}
		if i == len(pa) && j == len(pb) {break}
		p, q := pa[i] if i < len(pa) else Piece{}, pb[j] if j < len(pb) else Piece{}
		same := p.len > 0 && q.len > 0 && p.from_add == q.from_add && (!p.from_add || p.chunk == q.chunk)
		if same && p.start == q.start {
			close(&out, h, &open, most) or_return
			n := min(p.len, q.len)
			skip(&pa, &i, &x, n)
			skip(&pb, &j, &y, n)
			continue
		}
		if !open {h, open = {old_at = x, new_at = y}, true}
		// Pieces of one source: the text goes on where the later one begins. Others: the
		// shorter one is what was typed.
		old := q.len == 0 || p.len > 0 && (p.start < q.start if same else p.len <= q.len)
		if old {
			n := min(p.len, q.start - p.start) if same else p.len
			skip(&pa, &i, &x, n)
			h.old_n += n
		} else {
			n := min(q.len, p.start - q.start) if same else q.len
			skip(&pb, &j, &y, n)
			h.new_n += n
		}
	}
	close(&out, h, &open, most) or_return
	return out[:], true
}
