#+build-project-name !product
// Layer: program -- `undobytestest`: what the undo history takes after large replaces.
package main

import "core:fmt"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ub_mb :: proc() -> int {
		m, _ := plat.process_memory()
		return int(m.private_bytes >> 20)
	}

	@(private = "file")
	ub_log :: proc(lines: int) -> ^Document {
		sb := strings.builder_make()
		for i in 0 ..< lines {fmt.sbprintf(&sb, "%s request %d\n", "ERROR" if i % 2 == 0 else "INFO ", i)}
		d := new(Document)
		doc_from_content_into(d, sb.buf[:], "", .UTF8)
		doc_index_start(d)
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		return d
	}

	@(private = "file")
	ub_replace :: proc(d: ^Document, from, to: string) -> int {
		find_open_seeded(d, true, from, true)
		clear(&d.find.replace)
		append(&d.find.replace, to)
		for !find_settled(d) {find_merge(d);time.sleep(time.Millisecond)}
		r := find_replace_all_ex(d)
		find_close(d)
		doc_arena_tick(d)
		return r.replaced
	}

	@(private = "file")
	ub_edits :: proc(d: ^Document, n: int) {
		for i in 0 ..< n {
			p := (i * 7919 * 13) % d.pt.length
			d.cursor, d.anchor = p, p
			doc_insert_rune(d, '*')
			doc_arena_tick(d)
			free_all(context.temp_allocator)
		}
	}

	@(private = "file")
	ub_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt))}

	// The history after `replaces` whole-file replaces with some typing between, under a limit
	// of `limit` bytes: how far back it goes, whether each step back and forward is exactly
	// the text that was there, and what it holds.
	@(private = "file")
	ub_walk :: proc(bad: ^int, limit, replaces, typed, least, most: int) {
		undo_text_max = limit
		defer undo_text_max = UNDO_TEXT_MAX
		d := ub_log(60_000)
		SIZE := d.pt.length
		texts := make([dynamic]string)
		append(&texts, ub_text(d))
		top := 0
		for i in 0 ..< replaces {
			ub_replace(d, "ERROR" if i % 2 == 0 else "FAILS", "FAILS" if i % 2 == 0 else "ERROR")
			append(&texts, ub_text(d))
			for _ in 0 ..< typed {
				ub_edits(d, 1)
				append(&texts, ub_text(d))
			}
			doc_arena_tick(d)
			top = max(top, base.pt_arena_bytes(&d.pt))
			free_all(context.temp_allocator)
		}
		steps := len(d.undo)
		right := 0
		at := len(texts) - 1
		for len(d.undo) > 0 {
			doc_undo(d)
			at -= 1
			t := ub_text(d)
			if t == texts[at] {right += 1}
			delete(t)
		}
		before := d.pt.length
		doc_undo(d) // there is nothing before the oldest one that stayed
		ok_end := d.pt.length == before && at == len(texts) - 1 - steps
		forth := 0
		for len(d.redo) > 0 {
			doc_redo(d)
			at += 1
			t := ub_text(d)
			if t == texts[at] {forth += 1}
			delete(t)
		}
		ok := steps >= least && steps <= most && right == steps && forth == steps && ok_end
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s limit %d MB, %d replaces of %.1f MB with %d keys after each: %d of %d steps stay, %d right going back, %d forward; at most %d MB of text", "ok" if ok else "FAIL", limit >> 20, replaces, f64(SIZE) / (1 << 20), typed, steps, len(texts) - 1, right, forth, top >> 20)
		// What stays is what the limit says, and the text now, and the newest step.
		if top > limit + 3 * (SIZE + 2 << 20) {
			bad^ += 1
			fmt.printfln("  FAIL %d MB of text under a limit of %d MB", top >> 20, limit >> 20)
		}
		for t in texts {delete(t)}
		delete(texts)
		doc_close(d)
		free(d)
	}

	undo_bytes_test :: proc() -> int {
		bad := 0
		row :: proc(bad: ^int, what: string, d: ^Document, m0, most, n: int, t: time.Tick) {
			mb := ub_mb() - m0
			ok := mb <= most
			if !ok {bad^ += 1}
			fmt.printfln("  %-4s %s: %d replaced, +%d MB private (at most %d), %d steps, arena %d MB, %d parts, %.0f ms", "ok" if ok else "FAIL", what, n, mb, most, len(d.undo), base.pt_arena_bytes(&d.pt) >> 20, base.pt_piece_count(&d.pt), time.duration_milliseconds(time.tick_since(t)))
			doc_close(d)
			free(d)
		}
		fmt.println("-- the steps after a large replace are small --")
		{
			m0 := ub_mb()
			d := ub_log(190_000)
			t := time.tick_now()
			n := ub_replace(d, "ERROR", "FAIL")
			ub_edits(d, 90)
			ub_replace(d, "FAIL", "ERROR")
			ub_edits(d, 90)
			row(&bad, "95,000 matches twice, 180 edits", d, m0, 60, n, t)
		}
		{
			m0 := ub_mb()
			d := ub_log(90_000)
			t := time.tick_now()
			n := ub_replace(d, "ERROR", "FAIL")
			ub_edits(d, 250)
			row(&bad, "45,000 matches, 250 edits", d, m0, 60, n, t)
		}
		fmt.println("-- the text of old steps has a limit --")
		arena_sweep_min = 1
		defer arena_sweep_min = ARENA_SWEEP_MIN
		ub_walk(&bad, UNDO_TEXT_MAX, 6, 2, 18, 18) // far from it: every step stays
		ub_walk(&bad, 4 << 20, 12, 3, 4, 20)
		ub_walk(&bad, 1, 5, 0, 1, 1) // over it at once: the newest step stays
		ub_walk(&bad, 1, 4, 5, 11, 11) // that replace, the keys after it, and those before it
		{
			// Typing that takes room of its own does not cost the last replace.
			undo_text_max = 1
			defer undo_text_max = UNDO_TEXT_MAX
			d := ub_log(60_000)
			for i in 0 ..< 4 {ub_replace(d, "ERROR" if i % 2 == 0 else "FAILS", "FAILS" if i % 2 == 0 else "ERROR")}
			held := base.pt_arena_bytes(&d.pt)
			one := len(d.undo)
			more := strings.repeat("x", 1_500_000)
			doc_insert_text(d, transmute([]u8)more)
			delete(more)
			doc_arena_tick(d)
			ok := one == 1 && held < 4 << 20 && len(d.undo) == 2
			if !ok {bad += 1}
			fmt.printfln("  %-4s one step and %d KB of text; after a paste of 1.5 MB: %d steps", "ok" if ok else "FAIL", held >> 10, len(d.undo))
			doc_close(d)
			free(d)
		}
		{
			// Memory is short: a quarter of the limit, and only the newest step is safe.
			plat.memory_free_test, plat.memory_total_test = 1 << 30, 16 << 30
			defer plat.memory_free_test = -1
			ub_walk(&bad, 4 << 20, 12, 0, 1, 2)
			ub_walk(&bad, 1, 4, 0, 1, 1)
		}
		{
			// Nothing to give back, no step dropped: the oldest one is the file itself.
			undo_text_max = 1
			defer undo_text_max = UNDO_TEXT_MAX
			d := ub_log(60_000)
			ub_edits(d, 3)
			ub_replace(d, "ERROR", "FAILS")
			ok := len(d.undo) == 4
			if !ok {bad += 1}
			fmt.printfln("  %-4s steps that hold no large text stay: %d of 4", "ok" if ok else "FAIL", len(d.undo))
			doc_close(d)
			free(d)
		}
		return bad
	}
}
