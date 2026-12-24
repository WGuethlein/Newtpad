#+build-project-name !product
package ui

import "core:testing"

@(private = "file")
tn_measure :: proc(ctx: rawptr, s: string, size: Text_Size) -> f32 {return f32(len(s)) * 7}

@(private = "file")
TN_M :: Tab_Note_Metrics{pad_x = 18, pad_y = 7, icon = 16, icon_gap = 10, line_h = 18, act_gap = 16, act_pad = 4, act_h = 24, text_min = 220}

@(test)
tab_note_layout_test :: proc(t: ^testing.T) {
	mm := Metrics{measure = tn_measure}
	long := Tab_Note_In{"This file changed on disk. Your edits are not saved.", {42, 63}, 2, mm}
	short := Tab_Note_In{"Save it.", {35, 0}, 1, mm}
	for w in ([]f32{2560, 1280, 700, 420, 300, 120}) {
		for n in 1 ..= 3 {
			ins := [3]Tab_Note_In{long, short, long}
			for max_h in ([]f32{1000, 60, 10}) {
				L := tab_note_layout(ins[:n], w, 700, max_h, TN_M)
				testing.expect(t, L.h <= max_h && (max_h < 1000 || L.n == n)) // whole, or not there
				for k in L.n ..< TAB_NOTE_ROWS_MAX {testing.expect(t, L.rows[k].n_acts == 0)}
				y := f32(700) - L.h
				for k in 0 ..< L.n {
					R := L.rows[k]
					testing.expectf(t, R.row.y == y && R.row.x == 0 && R.row.w == w, "w %v: row %d at %v, want %v", w, k, R.row.y, y)
					y += R.row.h
					in_row :: proc(r, row: Rect) -> bool {return r.y >= row.y - 0.5 && r.y + r.h <= row.y + row.h + 0.5}
					testing.expect(t, in_row(R.text, R.row) && in_row(R.icon, R.row) && R.n_lines >= 1)
					for a in 0 ..< R.n_acts {
						b := R.acts[a]
						testing.expectf(t, in_row(b, R.row) && b.h >= 24, "w %v h %v: button %d out of row %d: %v in %v", w, max_h, a, k, b, R.row)
						if w >= 300 {testing.expectf(t, b.x + b.w <= w, "w %v: button %d ends at %v", w, a, b.x + b.w)}
						// Beside the text or under it, never on it.
						testing.expect(t, b.x >= R.text.x + tn_measure(nil, ins[k].text[R.lines[0].lo:R.lines[0].hi], .Body) || b.y >= R.text.y + R.text.h)
						row, act, ok := tab_note_hit(L, b.x + b.w * 0.5, b.y + b.h * 0.5)
						testing.expect(t, ok && row == k && act == a)
					}
				}
				testing.expect(t, y == 700)
			}
		}
	}
	// One row with its buttons beside it is as low as one line.
	L := tab_note_layout({long}, 1280, 700, 1000, TN_M)
	testing.expect(t, L.h == 32 && L.rows[0].n_lines == 1 && L.rows[0].acts[0].y < 700 - 7)
}
