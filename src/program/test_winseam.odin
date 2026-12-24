#+build-project-name !product
// Layer: program -- two places where Newtpad meets other programs' code.
//
//   `dialogdlltest`: COM classes registered with a bare DLL name load again before the Open
//   and Save dialogs (platform/dllsearch.odin). It reads the registry and writes nothing.
//
//   `caretfocustest`: a window that is not active any more gives the caret back AT ONCE, not
//   at the next frame. tools/drive/syscarettest.py tests the rest, from another process.
//
// The dispatch arms are in test_modes.odin.
package main

import "core:fmt"
import "core:strings"
import win "core:sys/windows"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {
	foreign import ole32_ws "system:Ole32.lib"
	@(default_calling_convention = "system")
	foreign ole32_ws {
		CoGetClassObject :: proc(clsid: ^win.GUID, ctx: win.DWORD, server: rawptr, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT ---
	}
	foreign import user32_ws "system:User32.lib"
	@(default_calling_convention = "system")
	foreign user32_ws {
		CreateCaret :: proc(hwnd: win.HWND, bitmap: win.HBITMAP, w, h: i32) -> win.BOOL ---
		DestroyCaret :: proc() -> win.BOOL ---
		SetCaretPos :: proc(x, y: i32) -> win.BOOL ---
		GetGUIThreadInfo :: proc(tid: win.DWORD, info: ^Ws_Gui) -> win.BOOL ---
		GetCaretPos :: proc(p: ^win.POINT) -> win.BOOL ---
	}

	Ws_Gui :: struct {
		size, flags:                                     win.DWORD,
		active, focus, capture, menu_owner, move, caret: win.HWND,
		rect:                                            win.RECT,
	}

	@(private = "file")
	ws_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	dialog_dll_test_run :: proc() -> int {
		bad := 0
		mod :: proc(name: string) -> bool {return win.GetModuleHandleW(win.utf8_to_wstring(name, context.temp_allocator)) != nil}
		ws_chk(&bad, !mod("mscoree.dll"), "at the start mscoree.dll is not loaded")

		// One class for each DLL that System32 has.
		list := make([dynamic]plat.Dialog_Class, context.temp_allocator)
		dir: [260]u16
		n := win.GetSystemDirectoryW(&dir[0], len(dir))
		sys, _ := win.utf16_to_utf8(dir[:n], context.temp_allocator)
		next: for c in plat.dialog_classes() {
			for have in list {if have.dll == c.dll {continue next}}
			if win.GetFileAttributesW(win.utf8_to_wstring(fmt.tprintf("%s\\%s", sys, c.dll), context.temp_allocator)) != win.INVALID_FILE_ATTRIBUTES {append(&list, c)}
		}
		ERROR_87 :: 0x80070057
		object :: proc(id: string) -> u32 {
			clsid: win.GUID
			if win.CLSIDFromString(win.utf8_to_wstring(id, context.temp_allocator), &clsid) != 0 {return 1}
			factory := win.GUID{0x00000001, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}
			p: rawptr
			return u32(CoGetClassObject(&clsid, 1, nil, &factory, &p))
		}
		win.CoInitializeEx(nil, .APARTMENTTHREADED)
		lost := 0
		for c in list {if object(c.id) == ERROR_87 {lost += 1}}
		t0 := time.tick_now()
		plat.dialog_dlls_load()
		first := time.duration_milliseconds(time.tick_since(t0))
		t0 = time.tick_now()
		plat.dialog_dlls_load()
		second := time.duration_milliseconds(time.tick_since(t0))
		fmt.printfln("  --   %d DLLs of System32 registered with a bare name, %d of them refused by COM before; loading took %.1f ms", len(list), lost, first)
		for c in list {
			hr := object(c.id)
			ws_chk(&bad, mod(c.dll) && hr != ERROR_87, fmt.tprintf("%s: loaded (%v), and COM finds it (%x)", c.dll, mod(c.dll), hr))
		}
		if lost == 0 {fmt.println("  --   this PC has no class to show the fault with")}
		ws_chk(&bad, second < 1, "the second dialog does not look again")

		src, ok := plat.file_read_all("src\\platform\\file.odin", context.temp_allocator)
		if ok {
			text, _ := strings.replace_all(string(src), "\r", "", context.temp_allocator)
			calls := strings.count(text, "win.GetOpenFileNameW(") + strings.count(text, "win.GetSaveFileNameW(")
			led := strings.count(text, "dialog_dlls_load()\n\tif !win.GetOpenFileNameW(") + strings.count(text, "dialog_dlls_load()\n\tif !win.GetSaveFileNameW(")
			ws_chk(&bad, calls == 2 && led == 2, fmt.tprintf("each of the %d dialog calls comes right after dialog_dlls_load (%d)", calls, led))
		} else {
			ws_chk(&bad, false, "run it in the root of the repository: it reads the source")
		}
		return bad
	}

	caret_focus_test_run :: proc() -> int {
		bad := 0
		w := plat.window_create("Newtpad caretfocustest", 640, 480) // never shown
		has :: proc() -> bool {
			g := Ws_Gui{size = size_of(Ws_Gui)}
			GetGUIThreadInfo(win.GetCurrentThreadId(), &g)
			return g.caret != nil
		}
		c := plat.System_Caret{true, 10, 20, 2, 24}
		plat.window_caret_set(w, c)
		ws_chk(&bad, has(), "an active window has its caret")
		win.SendMessageW(w.hwnd, win.WM_ACTIVATE, 0, 0)
		ws_chk(&bad, !has(), "WM_ACTIVATE takes it away before any frame")
		// A dialog of the same thread makes its own caret, and frames can still be drawn.
		CreateCaret(w.hwnd, nil, 1, 9)
		SetCaretPos(70, 80)
		plat.window_caret_set(w, c)
		plat.window_caret_set(w, {})
		p: win.POINT
		GetCaretPos(&p)
		ws_chk(&bad, has() && p == {70, 80}, fmt.tprintf("a frame while it is not active leaves a dialog's caret alone (%v)", p))
		DestroyCaret()
		win.SendMessageW(w.hwnd, win.WM_ACTIVATE, 1, 0)
		plat.window_caret_set(w, c)
		ws_chk(&bad, has(), "active again: the next frame makes it again")
		return bad
	}

	// `readerclosetest`: from window_hide on, before the teardown frees a tab, a screen reader's
	// question is not answered, and what it still holds is refused. In this process, because the
	// loop has ended by then and no call of another one would come in time to show it.
	reader_close_test_run :: proc() -> int {
		bad := 0
		w := plat.window_create("Newtpad readerclosetest", 640, 480) // never shown
		@(static) asked: int
		plat.uia_host_set(w, {nodes = proc(user: rawptr) -> []plat.Uia_Node {
			asked += 1
			return nil
		}})
		ask :: proc(w: ^plat.Window) -> int {
			ROOT_OBJECT :: -25
			return int(win.SendMessageW(w.hwnd, 0x003D, 0, ROOT_OBJECT))
		}
		ws_chk(&bad, ask(w) != 0, "a window that is open answers a screen reader")
		ws_chk(&bad, plat.uia_test_ask() && asked > 0, "...and an object it holds asks the program")
		plat.window_hide(w)
		asked = 0
		ws_chk(&bad, ask(w) == 0, "window_hide: no answer any more")
		ws_chk(&bad, !plat.uia_test_ask() && asked == 0, "...and an object it holds does not ask the program")
		return bad
	}
}
