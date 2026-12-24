#+build-project-name !product
// Layer: program -- `undomemtest`: what typing and its undo history cost in memory
// and time, through the document code a key press runs. The numbers are printed; the
// ceilings are far above them and far below the cost of one tree node for each
// character (31,000 characters were 485 MB, 120,000 were 2 GB).
package main

import "core:fmt"
import "core:os"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	um_nodes :: proc(n: ^base.Node) -> int {
		if n == nil {return 0}
		return um_nodes(n.left) + 1 + um_nodes(n.right)
	}

	@(private = "file")
	um_private_mb :: proc() -> f64 {
		m, _ := plat.process_memory()
		return f64(m.private_bytes) / (1024 * 1024)
	}

	@(private = "file")
	Um_Row :: struct {
		label:     string,
		chars:     int, // typed characters, an Enter after each 60
		typo:      int, // a wrong character and its Backspace after each this many (0: none)
		scattered: int, // then this many one-character edits at places of their own
		max_mb:    f64,
	}

	@(private = "file")
	um_row :: proc(bad: ^int, r: Um_Row) {
		m0 := um_private_mb()
		d := new(Document)
		doc_new_into(d)
		t0 := time.tick_now()
		worst: time.Duration
		for i in 0 ..< r.chars {
			k := time.tick_now()
			if i % 60 == 59 {doc_insert_newline(d)} else {doc_insert_rune(d, rune('a' + i % 26))}
			if r.typo > 0 && i % r.typo == 0 {
				doc_insert_rune(d, '#')
				doc_backspace(d)
			}
			worst = max(worst, time.tick_since(k))
		}
		typed := time.duration_microseconds(time.tick_since(t0)) / f64(max(r.chars, 1))
		s := u64(88172645463325252)
		for _ in 0 ..< r.scattered {
			s ~= s << 13
			s ~= s >> 7
			s ~= s << 17
			p := int(s % u64(d.pt.length + 1))
			d.cursor, d.anchor = p, p
			doc_insert_rune(d, '*')
		}
		mb := um_private_mb() - m0
		nodes, steps := um_nodes(d.pt.root), len(d.undo)
		buf: [4096]u8
		t1 := time.tick_now()
		REPS :: 50
		for _ in 0 ..< REPS {base.pt_read(&d.pt, max(0, d.pt.length - len(buf)), buf[:])} // a screen of text
		read := time.duration_microseconds(time.tick_since(t1)) / REPS
		t2 := time.tick_now()
		doc_undo(d)
		undo := time.duration_milliseconds(time.tick_since(t2))
		ok := mb <= r.max_mb
		if !ok {bad^ += 1}
		fmt.printfln(
			"  %-4s %-46s +%.1f MB (at most %.0f); %d nodes, %d steps; a key %.1f us (worst %.1f ms), reading a screen %.0f us, one undo %.2f ms",
			"ok" if ok else "FAIL", r.label, mb, r.max_mb, nodes, steps, typed, time.duration_milliseconds(worst), read, undo,
		)
		doc_close(d)
		free(d)
		free_all(context.temp_allocator)
	}

	// NEWTPAD_UM_LARGE: the two that fill the history, too large for a sweep (0.5 to 2 GB).
	// Edits all over a text until the byte limit works; and a Replace All in 47,204
	// places, then edits, where every step is large.
	@(private = "file")
	um_large :: proc() {
		for places in ([]int{0, 47_204}) {
			m0 := um_private_mb()
			d := new(Document)
			doc_new_into(d)
			for _ in 0 ..< 60_000 {doc_insert_text(d, transmute([]u8)string("a line of twenty b.\n"))}
			doc_batch_begin(d, .Replace)
			for i := places; i > 0; i -= 1 {doc_replace_range(d, i * 20, 1, transmute([]u8)string("*#"))}
			doc_batch_end(d, places)
			first := um_private_mb() - m0
			edits := 250 if places > 0 else 4000
			t0 := time.tick_now()
			for i in 0 ..< edits {doc_replace_range(d, (i * 7919 * 13) % d.pt.length, 0, transmute([]u8)string("+"))}
			each := time.duration_milliseconds(time.tick_since(t0)) / f64(edits)
			mb, steps, sum := um_private_mb() - m0, len(d.undo), f64(d.hist_bytes) / (1024 * 1024)
			t1 := time.tick_now()
			doc_history_goto(d, 0)
			doc_history_goto(d, steps)
			jump := time.duration_milliseconds(time.tick_since(t1))
			t2 := time.tick_now()
			doc_close(d)
			fmt.printfln(
				"  %d places replaced (+%.0f MB), then %d edits: +%.0f MB (counted as %.0f), %d steps kept; an edit %.2f ms, to the oldest state and back %.1f ms, closing the tab %.0f ms",
				places, first, edits, mb, sum, steps, each, jump, time.duration_milliseconds(time.tick_since(t2)),
			)
			free(d)
		}
	}

	undo_mem_test :: proc() -> int {
		bad := 0
		fmt.println("undomemtest: private memory for typed text and its undo history")
		if os.get_env("NEWTPAD_UM_LARGE", context.temp_allocator) != "" {um_large()}
		um_row(&bad, {"31,000 characters", 31_000, 0, 0, 4})
		um_row(&bad, {"120,000 characters", 120_000, 0, 0, 8})
		um_row(&bad, {"6,900 characters, a typo and Backspace every 15", 6_900, 15, 0, 40})
		um_row(&bad, {"6,000 characters, then 1,000 edits all over", 6_000, 0, 1_000, 150})
		return bad
	}
}
