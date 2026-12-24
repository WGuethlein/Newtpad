#+build-project-name !product
// Layer: program -- savestreamtest's flush rows:
// the atomic commit does not replace the target when the temp's flush or close
// fails. The dispatch arm is savestreamtest's, in test_modes.odin.
//
// Row 1, 2 and 4 make the REAL FlushFileBuffers fail (plat.atomic_flush_readonly
// swaps the temp's handle for a read-only one: error 5). Row 3 reports the real
// CloseHandle as failed (plat.atomic_close_fault), since nothing makes a close
// fail after a good flush on demand. Every row compares the bytes on disk.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	sf_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	sf_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	save_stream_flush_rows :: proc(bad: ^int, dir: string) {
		fmt.println("-- A3: a failed flush or close stops the commit --")
		defer {
			plat.atomic_flush_readonly = false
			plat.atomic_close_fault = false
			plat.atomic_flush_unsupported = false
		}
		p := fmt.tprintf("%s\\npflush_%d.txt", dir, os.get_pid())
		tmp := strings.concatenate({p, ".newtpad~"}, context.temp_allocator)
		{
			// 1. The target exists; the real flush fails.
			plat.file_delete(p)
			made := plat.file_write_atomic(p, transmute([]u8)string("ORIGINAL"))
			plat.atomic_flush_readonly = true
			err := plat.file_write_atomic_err(p, transmute([]u8)string("NEW BYTES"))
			plat.atomic_flush_readonly = false
			disk := sf_disk(p)
			left := plat.file_stamp(tmp).ok
			sf_chk(bad, made && err == .Flush && disk == "ORIGINAL" && !left, fmt.tprintf("A3-1 flush fails over an existing file: %v, disk %q, temp left %v", err, disk, left))
		}
		{
			// 2. No target yet (a first save); the real flush fails.
			plat.file_delete(p)
			plat.atomic_flush_readonly = true
			err := plat.file_write_atomic_err(p, transmute([]u8)string("NEW BYTES"))
			plat.atomic_flush_readonly = false
			exists := plat.file_stamp(p).ok
			left := plat.file_stamp(tmp).ok
			sf_chk(bad, err == .Flush && !exists && !left, fmt.tprintf("A3-2 flush fails on a first save: %v, target exists %v, temp left %v", err, exists, left))
		}
		{
			// 3. A good flush, then the close reported failed.
			plat.file_delete(p)
			made := plat.file_write_atomic(p, transmute([]u8)string("ORIGINAL"))
			plat.atomic_close_fault = true
			err := plat.file_write_atomic_err(p, transmute([]u8)string("NEW BYTES"))
			plat.atomic_close_fault = false
			disk := sf_disk(p)
			left := plat.file_stamp(tmp).ok
			sf_chk(bad, made && err == .Flush && disk == "ORIGINAL" && !left, fmt.tprintf("A3-3 close fails after a good flush: %v, disk %q, temp left %v", err, disk, left))
		}
		{
			// 4. A dirty tab saved through doc_save_err; the flush fails. The tab
			// stays dirty with the stamp it had, and the file is as it was.
			plat.file_delete(p)
			plat.file_write_atomic(p, transmute([]u8)string("ORIGINAL"))
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone("ORIGINAL"), p, .UTF8)
			d.disk_stamp = plat.file_stamp_id(p)
			d.cursor = d.pt.length
			d.anchor = d.cursor
			doc_insert_text(d, transmute([]u8)string(" EDIT"))
			stamp0 := d.disk_stamp
			dirty0 := d.modified
			plat.atomic_flush_readonly = true
			err := doc_save_err(d, p)
			plat.atomic_flush_readonly = false
			disk := sf_disk(p)
			sf_chk(bad, dirty0 && err == .Flush && d.modified && d.disk_stamp == stamp0 && disk == "ORIGINAL", fmt.tprintf("A3-4 doc_save_err with a failed flush: %v, still modified %v, stamp unchanged %v, disk %q", err, d.modified, d.disk_stamp == stamp0, disk))
			doc_close(d)
			free(d)
		}
		{
			// 6. A driver with no flush (ERROR_INVALID_FUNCTION): the save goes ahead,
			// as before A3. Every other flush error still stops it (row 1).
			plat.file_delete(p)
			made := plat.file_write_atomic(p, transmute([]u8)string("ORIGINAL"))
			plat.atomic_flush_unsupported = true
			err := plat.file_write_atomic_err(p, transmute([]u8)string("NEW BYTES"))
			plat.atomic_flush_unsupported = false
			disk := sf_disk(p)
			left := plat.file_stamp(tmp).ok
			sf_chk(bad, made && err == .None && disk == "NEW BYTES" && !left, fmt.tprintf("A3-6 flush not supported by the driver: %v, disk %q, temp left %v", err, disk, left))
		}
		{
			// 5. Both texts exist and name the file.
			long := plat.write_error_text(.Flush, p)
			short := save_error_text({err = .Flush}, p)
			name := "npflush_"
			sf_chk(bad, len(long) > 20 && strings.contains(long, p) && len(short) > 20 && strings.contains(short, name), fmt.tprintf("A3-5 the texts: %q / %q", short, long))
		}
		plat.file_delete(p)
	}
}
