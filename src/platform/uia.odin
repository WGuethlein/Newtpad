// Layer: platform -- what a screen reader is told: Windows' UI Automation, from the side of
// the program that has something to show. The meaning (which parts there are, what a word
// is, where the caret is) comes from the program, through Uia_Host. Here is only COM.
//
// NOTHING OF THIS EXISTS UNTIL A CLIENT ASKS. The first WM_GETOBJECT with UiaRootObjectId
// loads uiautomationcore.dll by name and starts COM on this thread; without one the exe does
// not even name the DLL.
//
// WHICH THREAD: the window's own, always (ProviderOptions_UseComThreading, and COM started
// single-threaded). COM brings each call of another process as a message, so a call runs only
// where this thread takes messages: between two frames, or in the loop of a Windows dialog.
// No document changes under it. A call has UIA_BUDGET and then says how far it came.
//
// NO POINTER INTO THE PROGRAM: a client holds an object for as long as it likes, also after
// the tab is closed. An object has a key (Uia_Key) and positions, and each call asks the
// program for the part again. Gone, or not in front any more: "element not available".
package platform

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import base "src:base"
import win "core:sys/windows"

// How long one call may keep the window from its next frame. A variable only for the tests.
UIA_BUDGET :: 50 * time.Millisecond
uia_budget := UIA_BUDGET
// The longest text of one answer, in UTF-16 units. A range can be 4 GB.
UIA_TEXT_MAX :: 1_000_000
// The longest text to search for, in UTF-16 units. A longer one is refused: compared at every
// place, it would hold the window.
UIA_FIND_MAX :: 1024

Uia_Kind :: enum u8 {
	Window,
	Text,
	Control, // a button, a tab, a field ...
}

Uia_Role :: enum u8 {
	None,
	Dialog, // a window that is modal: a question, Settings
	Group,
	Text, // words that nothing can be done with
	Button,
	Check_Box,
	Radio,
	Combo_Box,
	Spinner,
	Edit,
	List,
	List_Item,
	Tab,
	Tab_Item,
	Menu_Bar,
	Menu,
	Menu_Item,
	Status_Bar,
}

// What a part can do, and how it is now.
Uia_Flag :: enum u8 {
	Press, // a click does something
	Toggle, // it is on or off...
	On,
	Choice, // one of several...
	Chosen,
	Opens, // it opens a list or a menu...
	Opened,
	Field, // text is typed there, and its caret can be asked for
}
Uia_Flags :: bit_set[Uia_Flag;u16]

// The identity of a part. It lives as long as the client wants, so never a pointer or an index.
Uia_Key :: struct {
	kind: Uia_Kind,
	id:   u64, // .Text: Document.gen. .Control: made of its name and of what it stands for
}

// One part of the screen, computed from the layout of the last frame when somebody asks.
Uia_Node :: struct {
	key, parent: Uia_Key,
	role:        Uia_Role, // of a .Control
	is:          Uia_Flags,
	name:        string,
	auto_id:     string, // the name in the program's own list: for tests
	help:        string,
	value:       string,
	chord:       string,
	pos, of:     int,
	rect:        [4]f32, // x, y, w, h in client pixels
	focused:     bool, // typed text goes here
	enabled:     bool, // false: something modal lies over it
}

// The order and the numbers of UI Automation's TextUnit.
Uia_Unit :: enum i32 {
	Character,
	Format,
	Word,
	Line, // a row on the screen
	Paragraph, // a line of the text
	Page, // as many rows as fit
	Document,
}

Uia_Press :: enum {
	Taken,
	Gone, // there is no such control any more: another one can be on its place
	Refused, // it is there and does nothing now
}

Uia_Text :: struct {
	length:    int,
	lo, hi:    int, // the selection; equal: none
	caret:     int,
	read_only: bool,
	font:      string,
	font_pt:   f64,
}

// The program's side. Every procedure runs on the window's thread, between frames. `ok` false:
// there is no such part now, or its bytes cannot be read. Results are temp-allocated.
Uia_Host :: struct {
	user:   rawptr,
	nodes:  proc(user: rawptr) -> []Uia_Node, // reading order; without the window itself
	focus:  proc(user: rawptr, key: Uia_Key) -> bool,
	text:   proc(user: rawptr, id: u64) -> (Uia_Text, bool),
	// The nearest places where a character starts: an edit can have moved the text away.
	fix:    proc(user: rawptr, id: u64, lo, hi: int) -> (int, int, bool),
	unit:   proc(user: rawptr, id: u64, pos: int, unit: Uia_Unit) -> (lo, hi: int, ok: bool), // the one around `pos`
	step:   proc(user: rawptr, id: u64, pos: int, unit: Uia_Unit, n: int) -> (to, moved: int, ok: bool),
	read:   proc(user: rawptr, id: u64, lo, hi: int) -> (b: []u8, whole, ok: bool), // not `whole`: the time was over
	find:   proc(user: rawptr, id: u64, lo, hi: int, what: []u8, back, fold: bool) -> (at, n: int, ok: bool), // n < 0: not there
	rects:  proc(user: rawptr, id: u64, lo, hi: int) -> ([][4]f32, bool),
	at:     proc(user: rawptr, id: u64, x, y: i32) -> (int, bool),
	shown:  proc(user: rawptr, id: u64) -> ([][2]int, bool), // more than one where lines are hidden
	// Both are done in the next frame, after the keys that were typed before them.
	select: proc(user: rawptr, id: u64, lo, hi: int) -> bool,
	reveal: proc(user: rawptr, id: u64, pos: int, top: bool) -> bool,
	// A click on the control, in the next frame.
	press:  proc(user: rawptr, id: u64) -> Uia_Press,
}

foreign import user32_uia "system:User32.lib"
@(default_calling_convention = "system")
foreign user32_uia {
	@(private = "file")
	GetGUIThreadInfo :: proc(tid: win.DWORD, info: rawptr) -> win.BOOL ---
}

@(private = "file")
Uia :: struct {
	host:    Uia_Host,
	ctx:     runtime.Context,
	w:       ^Window,
	thread:  win.DWORD,
	closed:  bool,
	on:      bool, // a client asked, and Windows has all of `f`
	tried:   bool,
	com:     win.HWND, // COM's window of this thread: its messages are the calls
	other:   u64, // messages of the window that are not a client's question
	wake:    bool, // a call left something for the next frame
	arena:   runtime.Arena,
	depth:   int,
	until:   time.Tick,
	kept:    [Uia_Kind]^Obj, // element()
	live:    int, // objects that a client or Windows still holds
	calls:   int,
	focus:   Uia_Key, // the last one told: Windows passes this event on for the window in front only
	focused: int, // how often
	said:    int,
	longest: time.Duration, // the call that held the window most
	began:   time.Tick,
	f:       Uia_Dll,
	teller:  Teller,
}
@(private = "file")
g: Uia

@(private = "file")
Uia_Dll :: struct {
	get_object:  proc "system" (hwnd: win.HWND, wp: win.WPARAM, lp: win.LPARAM, el: rawptr) -> win.LRESULT,
	host_of:     proc "system" (hwnd: win.HWND, out: ^rawptr) -> win.HRESULT,
	listening:   proc "system" () -> win.BOOL,
	raise:       proc "system" (el: rawptr, event: i32) -> win.HRESULT,
	raise_prop:  proc "system" (el: rawptr, prop: i32, old, new: Variant) -> win.HRESULT,
	raise_tree:  proc "system" (el: rawptr, kind: i32, id: ^i32, n: i32) -> win.HRESULT,
	raise_say:   proc "system" (el: rawptr, kind, processing: i32, text, activity: rawptr) -> win.HRESULT, // nil before Windows 10 1709
	unsupported: proc "system" (out: ^rawptr) -> win.HRESULT,
	bstr:        proc "system" (s: [^]u16, n: u32) -> rawptr,
	bstr_free:   proc "system" (s: rawptr),
	bstr_len:    proc "system" (s: rawptr) -> u32,
	array:       proc "system" (vt: u16, lower: i32, n: u32) -> rawptr,
	array_put:   proc "system" (a: rawptr, i: ^i32, v: rawptr) -> win.HRESULT,
	array_free:  proc "system" (a: rawptr) -> win.HRESULT,
}

@(private = "file")
Variant :: struct {
	vt: u16,
	_:  [3]u16,
	v:  struct #raw_union {
		b:   i16,
		i:   i32,
		p:   rawptr,
		dbl: f64,
	},
	_:  rawptr,
}
#assert(size_of(Variant) == 24)
@(private = "file") VT_I4 :: 3
@(private = "file") VT_R8 :: 5
@(private = "file") VT_BSTR :: 8
@(private = "file") VT_BOOL :: 11
@(private = "file") VT_UNKNOWN :: 13

@(private = "file") S_OK :: win.HRESULT(0)
@(private = "file") E_NOINTERFACE :: win.HRESULT(-0x7FFFBFFE) // 0x80004002
@(private = "file") E_POINTER :: win.HRESULT(-0x7FFFBFFD)
@(private = "file") E_FAIL :: win.HRESULT(-0x7FFFBFFB)
@(private = "file") E_OUTOFMEMORY :: win.HRESULT(-0x7FF8FFF2)
@(private = "file") E_INVALIDARG :: win.HRESULT(-0x7FF8FFA9)
@(private = "file") RPC_E_WRONG_THREAD :: win.HRESULT(-0x7FFEFEF2) // 0x8001010E
@(private = "file") NOT_ENABLED :: win.HRESULT(-0x7FFBFE00) // 0x80040200
@(private = "file") NOT_AVAILABLE :: win.HRESULT(-0x7FFBFDFF) // 0x80040201
@(private = "file") INVALID_OPERATION :: win.HRESULT(-0x7FECEAF7) // 0x80131509
@(private = "file") TIMED_OUT :: win.HRESULT(-0x7FECEAFB) // 0x80131505

@(private = "file") ROOT_OBJECT :: i32(-25)

// --- the life of it -----------------------------------------------------------------------

// From now on a client's question gets an answer. Starts nothing.
uia_host_set :: proc(w: ^Window, host: Uia_Host) {
	g.w, g.host, g.ctx, g.thread = w, host, context, win.GetCurrentThreadId()
}

// The window goes, or the program's data is not to be read any more. What a client still
// holds answers "not available" from here on.
uia_close :: proc "contextless" (w: ^Window) {
	if g.w != w || g.closed {return}
	g.closed = true
	if g.on {
		context = g.ctx
		g.f.get_object(w.hwnd, 0, 0, nil) // Windows forgets its objects for this window
	}
}

// Loaded by hand and not named in the exe: it must cost nothing without a client, and a
// Windows without one of these procedures must not stop the program.
@(private = "file")
uia_load :: proc() -> bool {
	load := cast(proc "system" (name: win.LPCWSTR, file: win.HANDLE, flags: win.DWORD) -> win.HMODULE)rawptr(win.LoadLibraryExW)
	SYSTEM32 :: 0x800
	core := load(win.L("uiautomationcore.dll"), nil, SYSTEM32)
	aut := load(win.L("oleaut32.dll"), nil, SYSTEM32)
	if core == nil || aut == nil {return false}
	get :: proc(m: win.HMODULE, name: cstring, to: ^$P) -> bool {
		to^ = cast(P)win.GetProcAddress(m, name)
		return to^ != nil
	}
	f := &g.f
	get(core, "UiaRaiseNotificationEvent", &f.raise_say)
	return get(core, "UiaReturnRawElementProvider", &f.get_object) &&
		get(core, "UiaHostProviderFromHwnd", &f.host_of) &&
		get(core, "UiaClientsAreListening", &f.listening) &&
		get(core, "UiaRaiseAutomationEvent", &f.raise) &&
		get(core, "UiaRaiseAutomationPropertyChangedEvent", &f.raise_prop) &&
		get(core, "UiaRaiseStructureChangedEvent", &f.raise_tree) &&
		get(core, "UiaGetReservedNotSupportedValue", &f.unsupported) &&
		get(aut, "SysAllocStringLen", &f.bstr) &&
		get(aut, "SysFreeString", &f.bstr_free) &&
		get(aut, "SysStringLen", &f.bstr_len) &&
		get(aut, "SafeArrayCreateVector", &f.array) &&
		get(aut, "SafeArrayPutElement", &f.array_put) &&
		get(aut, "SafeArrayDestroy", &f.array_free)
}

// WM_GETOBJECT. Not taken: Windows' own answer, which has the system caret (caret.odin).
// Never inlined: wnd_proc runs for every message of the window.
@(private)
@(optimization_mode = "favor_size")
uia_get_object :: #force_no_inline proc "contextless" (w: ^Window, wp: win.WPARAM, lp: win.LPARAM) -> (r: win.LRESULT, taken: bool) {
	if i32(uintptr(lp)) != ROOT_OBJECT || g.w != w || g.closed || crash_started() {return}
	context = g.ctx
	if !g.tried {
		g.tried = true
		// COM on this thread must be the single-threaded kind, or the calls would come on
		// threads of Windows, in the middle of a frame.
		hr := win.CoInitializeEx(nil, .APARTMENTTHREADED)
		g.on = win.SUCCEEDED(hr) && uia_load()
	}
	if !g.on {return}
	el := element({kind = .Window})
	if el == nil {return}
	defer obj_release(el)
	return g.f.get_object(w.hwnd, wp, lp, &el.face[0]), true
}

// Called for every other message of the window, by wnd_proc.
@(private)
uia_note_message :: #force_inline proc "contextless" () {g.other += 1}

// The loop woke up. True: only for a client's calls, and they are answered now, so nothing on
// the screen has changed and the loop sleeps on. Without this each call would cost a frame,
// and the next call of the same client would wait for the screen: 16 ms and not 0.3.
@(private)
uia_serve :: proc(w: ^Window, until: time.Tick) -> bool {
	if !g.on || g.closed || g.w != w {return false}
	seen := g.other
	msg: win.MSG
	w.taking = true
	defer w.taking = false
	for {
		more := bool(win.PeekMessageW(&msg, nil, 0, 0, win.PM_NOREMOVE)) // brings sent messages to wnd_proc
		if g.other != seen || g.wake {
			g.wake = false
			return false
		}
		if !more {return true}
		if !uia_com_window(msg.hwnd) {return false}
		if win.PeekMessageW(&msg, msg.hwnd, msg.message, msg.message, win.PM_REMOVE) {win.DispatchMessageW(&msg)}
		if time.tick_diff(base.tick(), until) <= 0 {return false}
	}
}

@(private = "file")
uia_com_window :: proc(h: win.HWND) -> bool {
	if h == nil {return false}
	if h == g.com {return true}
	name: [64]u16
	n := win.GetClassNameW(h, &name[0], len(name))
	WANT :: "OleMainThreadWndClass"
	if int(n) != len(WANT) {return false}
	for c, i in WANT {if name[i] != u16(c) {return false}}
	g.com = h
	return true
}

// Is the time of this call over? For the program's loops.
uia_time_up :: proc() -> bool {return time.tick_diff(base.tick(), g.until) <= 0}

// For tests: what is alive, how many calls there were, and where the keyboard was told to be.
uia_counts :: proc() -> (on: bool, live, calls, focused: int, focus: Uia_Key, longest: time.Duration) {
	return g.on, intrinsics.atomic_load(&g.live), g.calls, g.focused, g.focus, g.longest
}

when NEWTPAD_TESTS {
	// A question to the window's object, as a client that still holds it asks. False: refused.
	uia_test_ask :: proc() -> bool {
		o := element({kind = .Window})
		if o == nil {return false}
		defer obj_release(o)
		v: Variant
		return simple_property(&o.face[0], P_HAS_FOCUS, &v) == S_OK
	}
}

// --- events ------------------------------------------------------------------------------
//
// One place in the program tells what changed, after a frame is shown (a11y_frame). A thread
// passes it on, because Windows waits for each client in turn: one that hangs would hold the
// window for seconds at every key. While the thread waits, what is told is put together: a
// reader wants to know that the caret moved, and not how often.
//
// The thread has no part of the program. Windows asks an object for its name and more while it
// raises an event; the thread holds it through COM, so these questions come to the window's
// thread as all others do.

@(private = "file")
Told :: struct {
	tree, focus, text, selection: bool,
	name:                         string, // the text's new one
	now:                          Uia_State, // of the part with the focus: what changed in it
	say:                          [4]string,
	urgent:                       [4]bool,
	n:                            int,
}

// What can change in a control while the keyboard stays on it.
Uia_State :: struct {
	set:         bit_set[Uia_Change],
	name, value: string,
	on, opened:  bool,
}
Uia_Change :: enum {
	Name,
	Value,
	On,
	Opened,
	Chosen, // it is the chosen one now
}

// The objects that the thread raises events for.
@(private = "file")
Slot :: enum {
	Window,
	Text, // the text in front, or the field that is typed in
	Focus, // where the keyboard is
}

@(private = "file")
Teller :: struct {
	thread:  ^thread.Thread,
	failed:  bool,
	wake:    sync.Sema,
	lock:    sync.Mutex,
	table:   ^^Git, // COM's table of objects that every thread may ask for
	cookie:  [Slot]u32,
	key:     [Slot]Uia_Key,
	told:    Told, // its strings are the heap's
	// Said when it has not changed for a while: a number that runs while a person types.
	later:   string,
	due:     time.Tick,
}

// How long a number must stand before it is spoken.
UIA_PAUSE :: 600 * time.Millisecond

@(private = "file")
Git :: struct {
	using unknown: Unknown,
	register:      proc "system" (this: ^^Git, obj: rawptr, iid: ^win.GUID, cookie: ^u32) -> win.HRESULT,
	revoke:        proc "system" (this: ^^Git, cookie: u32) -> win.HRESULT,
	get:           proc "system" (this: ^^Git, cookie: u32, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT,
}

uia_listening :: proc() -> bool {return g.on && !g.closed && !g.teller.failed && bool(g.f.listening())}

// Other parts than before.
uia_tell_tree :: proc() {
	t := &g.teller
	if !teller_ready(.Window, {}) {return}
	sync.lock(&t.lock)
	t.told.tree = true
	sync.unlock(&t.lock)
	sync.sema_post(&t.wake)
}

// The keyboard is on this part now.
uia_tell_focus :: proc(key: Uia_Key) {
	t := &g.teller
	if !teller_ready(.Focus, key) {return}
	g.focus, g.focused = key, g.focused + 1
	sync.lock(&t.lock)
	t.told.focus = true
	sync.unlock(&t.lock)
	sync.sema_post(&t.wake)
}

// The text of a document or of a field, or the caret and the selection in it.
uia_tell_text :: proc(key: Uia_Key, text, selection: bool) {
	t := &g.teller
	if !text && !selection || !teller_ready(.Text, key) {return}
	sync.lock(&t.lock)
	t.told.text ||= text
	t.told.selection ||= selection
	sync.unlock(&t.lock)
	sync.sema_post(&t.wake)
}

@(optimization_mode = "favor_size")
uia_tell_name :: proc(key: Uia_Key, name: string) {
	t := &g.teller
	if !teller_ready(.Text, key) {return}
	sync.lock(&t.lock)
	delete(t.told.name, runtime.heap_allocator())
	t.told.name = strings.clone(name, runtime.heap_allocator())
	sync.unlock(&t.lock)
	sync.sema_post(&t.wake)
}

// Of the part that uia_tell_focus named last.
uia_tell_state :: proc(now: Uia_State) {
	t := &g.teller
	if now.set == {} || !teller_ready(.Focus, g.focus) {return}
	h := runtime.heap_allocator()
	sync.lock(&t.lock)
	to := &t.told.now
	if .Name in now.set {
		delete(to.name, h)
		to.name = strings.clone(now.name, h)
	}
	if .Value in now.set {
		delete(to.value, h)
		to.value = strings.clone(now.value, h)
	}
	if .On in now.set {to.on = now.on}
	if .Opened in now.set {to.opened = now.opened}
	to.set |= now.set
	sync.unlock(&t.lock)
	sync.sema_post(&t.wake)
}

// A text that is spoken though the keyboard is not there. `urgent`: before what waits.
@(optimization_mode = "favor_size")
uia_say :: proc(text: string, urgent: bool) {
	t := &g.teller
	if g.f.raise_say == nil || !teller_ready(.Window, {}) {return}
	h := runtime.heap_allocator()
	g.said += 1
	sync.lock(&t.lock)
	if t.told.n == len(t.told.say) { // the oldest one goes
		delete(t.told.say[0], h)
		copy(t.told.say[:], t.told.say[1:])
		copy(t.told.urgent[:], t.told.urgent[1:])
		t.told.n -= 1
	}
	t.told.say[t.told.n], t.told.urgent[t.told.n] = strings.clone(text, h), urgent
	t.told.n += 1
	sync.unlock(&t.lock)
	sync.sema_post(&t.wake)
}

// The same after UIA_PAUSE without another one. "": not any more.
uia_say_later :: proc(text: string) {
	t := &g.teller
	if g.f.raise_say == nil || !teller_ready(.Window, {}) {return}
	h := runtime.heap_allocator()
	sync.lock(&t.lock)
	delete(t.later, h)
	t.later = strings.clone(text, h) if text != "" else ""
	t.due = time.tick_add(base.tick(), UIA_PAUSE)
	sync.unlock(&t.lock)
	sync.sema_post(&t.wake)
}

// The thread runs, and has an object for `key` in this slot.
@(private = "file")
@(optimization_mode = "favor_size")
teller_ready :: proc(slot: Slot, key: Uia_Key) -> bool {
	t := &g.teller
	if t.failed {return false}
	register :: proc(t: ^Teller, slot: Slot, key: Uia_Key) -> bool {
		el := element(key)
		if el == nil {return false}
		defer obj_release(el) // the table holds its own
		c: u32
		if t.table^.register(t.table, &el.face[0], &IID_SIMPLE, &c) != S_OK {return false}
		h := runtime.heap_allocator()
		sync.lock(&t.lock)
		old := t.cookie[slot]
		t.cookie[slot], t.key[slot] = c, key
		// What was told of the part before is of no use to anybody.
		#partial switch slot {
		case .Text:
			t.told.text, t.told.selection = false, false
			delete(t.told.name, h)
			t.told.name = ""
		case .Focus:
			delete(t.told.now.name, h)
			delete(t.told.now.value, h)
			t.told.now = {}
		}
		sync.unlock(&t.lock)
		if old != 0 {t.table^.revoke(t.table, old)}
		return true
	}
	if t.thread == nil {
		CLSID_TABLE := win.GUID{0x00000323, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}
		IID_TABLE := win.GUID{0x00000146, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}
		t.failed = true
		if !win.SUCCEEDED(win.CoCreateInstance(&CLSID_TABLE, nil, win.CLSCTX_INPROC_SERVER, &IID_TABLE, (^rawptr)(&t.table))) || t.table == nil {return false}
		if !register(t, .Window, {}) {return false}
		t.thread = thread.create_and_start_with_data(t, teller_run, runtime.default_context())
		if t.thread == nil {return false}
		t.failed = false
	}
	return t.cookie[slot] != 0 && t.key[slot] == key || register(t, slot, key)
}

@(private = "file")
@(optimization_mode = "favor_size")
teller_run :: proc(data: rawptr) {
	t := (^Teller)(data)
	win.CoInitializeEx(nil, .MULTITHREADED)
	el :: proc(t: ^Teller, cookie: u32) -> (p: rawptr) {
		if cookie == 0 || t.table^.get(t.table, cookie, &IID_SIMPLE, &p) != S_OK {return nil}
		return
	}
	drop :: proc(p: rawptr) {if p != nil {(^^Unknown)(p)^.release((^Face)(p))}}
	say :: proc(window: rawptr, text, id: string, how: i32) {
		if window == nil {return}
		s, i := bstr_of(transmute([]u8)text, 4096), bstr_of(transmute([]u8)id, 64)
		OTHER :: 4
		g.f.raise_say(window, OTHER, how, s, i)
		g.f.bstr_free(s)
		g.f.bstr_free(i)
	}
	change :: proc(p: rawptr, prop: i32, v: Variant) {
		g.f.raise_prop(p, prop, {}, v)
		if v.vt == VT_BSTR {g.f.bstr_free(v.v.p)}
	}
	words :: proc(s: string) -> (v: Variant) {
		v.vt = VT_BSTR
		v.v.p = bstr_of(transmute([]u8)s, 4096)
		return
	}
	number :: proc(on: bool) -> (v: Variant) {
		v.vt = VT_I4
		v.v.i = 1 if on else 0
		return
	}
	wait := time.Duration(-1) // no end
	for {
		if wait < 0 {sync.sema_wait(&t.wake)} else {sync.sema_wait_with_timeout(&t.wake, wait)}
		sync.lock(&t.lock)
		now, cookie := t.told, t.cookie
		t.told = {}
		later := ""
		wait = -1
		if t.later != "" {
			wait = time.tick_diff(base.tick(), t.due)
			if wait <= 0 {later, t.later, wait = t.later, "", -1}
		}
		sync.unlock(&t.lock)
		if (now != {} || later != "") && !g.closed && !crash_started() {
			f := &g.f
			window := el(t, cookie[.Window])
			CHILDREN_INVALIDATED :: 2
			if now.tree && window != nil {f.raise_tree(window, CHILDREN_INVALIDATED, nil, 0)}
			if now.focus || now.now.set != {} {
				if p := el(t, cookie[.Focus]); p != nil {
					if now.focus {f.raise(p, 20005)}
					c := &now.now
					if .Name in c.set {change(p, P_NAME, words(c.name))}
					if .Value in c.set {change(p, P_VALUE, words(c.value))}
					if .On in c.set {change(p, P_TOGGLE, number(c.on))}
					if .Opened in c.set {change(p, P_EXPAND, number(c.opened))}
					if .Chosen in c.set {f.raise(p, 20012)}
					drop(p)
				}
			}
			if now.text || now.selection || now.name != "" {
				if p := el(t, cookie[.Text]); p != nil {
					if now.text {f.raise(p, 20015)}
					if now.selection {f.raise(p, 20014)}
					if now.name != "" {change(p, P_NAME, words(now.name))}
					drop(p)
				}
			}
			IMPORTANT_ALL, ALL, MOST_RECENT :: 0, 2, 3
			for i in 0 ..< now.n {say(window, now.say[i], "notice", IMPORTANT_ALL if now.urgent[i] else ALL)}
			if later != "" {say(window, later, "count", MOST_RECENT)}
			drop(window)
		}
		delete(now.name)
		delete(now.now.name)
		delete(now.now.value)
		for i in 0 ..< now.n {delete(now.say[i])}
		delete(later)
		free_all(context.temp_allocator)
	}
}

// --- the objects --------------------------------------------------------------------------

@(private = "file")
Obj_Kind :: enum u8 {
	Element,
	Range,
}

// A COM interface is a pointer to a pointer to a table. An element has several of them.
@(private = "file")
Face :: struct {
	table: rawptr,
	of:    ^Obj,
}

@(private = "file")
Obj :: struct {
	face:   [10]Face, // element: as in obj_new. Range: only the first
	refs:   i32,
	kind:   Obj_Kind,
	key:    Uia_Key,
	lo, hi: int, // a range
}

@(private = "file")
@(optimization_mode = "favor_size")
obj_new :: proc(kind: Obj_Kind, key: Uia_Key, lo := 0, hi := 0) -> ^Obj {
	o := new(Obj, runtime.heap_allocator())
	if o == nil {return nil}
	o.refs, o.kind, o.key, o.lo, o.hi = 1, kind, key, lo, hi
	if kind == .Range {
		o.face[0].table = &range_table
	} else {
		o.face = {{table = &simple_table}, {table = &fragment_table}, {table = &root_table}, {table = &text_table}, {table = &value_table}, {table = &invoke_table}, {table = &toggle_table}, {table = &expand_table}, {table = &choice_table}, {table = &choices_table}}
	}
	for &f in o.face {f.of = o}
	intrinsics.atomic_add(&g.live, 1)
	return o
}

// The element for `key`, with a reference for the caller. The last one of each kind is kept and
// given again: Windows asks each object that is new to it some 25 questions, and with a new one
// for every answer the event of a caret came 38 ms after the letter and not 7.
@(private = "file")
@(optimization_mode = "favor_size")
element :: proc(key: Uia_Key) -> ^Obj {
	if win.GetCurrentThreadId() != g.thread {return obj_new(.Element, key)}
	o := g.kept[key.kind]
	if o == nil || o.key != key {
		if o != nil {obj_release(o)}
		o = obj_new(.Element, key)
		g.kept[key.kind] = o
		if o == nil {return nil}
	}
	intrinsics.atomic_add(&o.refs, 1)
	return o
}

@(private = "file")
@(optimization_mode = "favor_size")
obj_release :: #force_no_inline proc "contextless" (o: ^Obj) -> u32 {
	left := intrinsics.atomic_sub(&o.refs, 1) - 1
	if left == 0 {
		context = runtime.default_context()
		free(o, runtime.heap_allocator())
		intrinsics.atomic_sub(&g.live, 1)
	}
	return u32(left)
}

@(private = "file") IID_UNKNOWN := win.GUID{0, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}
@(private = "file") IID_SIMPLE := win.GUID{0xd6dd68d1, 0x86fd, 0x4332, {0x86, 0x66, 0x9a, 0xbe, 0xde, 0xa2, 0xd2, 0x4c}}
@(private = "file") IID_FRAGMENT := win.GUID{0xf7063da8, 0x8359, 0x439c, {0x92, 0x97, 0xbb, 0xc5, 0x29, 0x9a, 0x7d, 0x87}}
@(private = "file") IID_ROOT := win.GUID{0x620ce2a5, 0xab8f, 0x40a9, {0x86, 0xcb, 0xde, 0x3c, 0x75, 0x59, 0x9b, 0x58}}
@(private = "file") IID_TEXT := win.GUID{0x3589c92c, 0x63f3, 0x4367, {0x99, 0xbb, 0xad, 0xa6, 0x53, 0xb7, 0x7c, 0xf2}}
@(private = "file") IID_TEXT2 := win.GUID{0x0dc5e6ed, 0x3e16, 0x4bf1, {0x8f, 0x9a, 0xa9, 0x79, 0x87, 0x8b, 0xc1, 0x95}}
@(private = "file") IID_RANGE := win.GUID{0x5347ad7b, 0xc355, 0x46f8, {0xaf, 0xf5, 0x90, 0x90, 0x33, 0x58, 0x2f, 0x63}}
@(private = "file") IID_VALUE := win.GUID{0xc7935180, 0x6fb3, 0x4201, {0xb1, 0x74, 0x7d, 0xf7, 0x3a, 0xdb, 0xf6, 0x4a}}
@(private = "file") IID_CONTROL := [5]win.GUID {
	{0x54fcb24b, 0xe18e, 0x47a2, {0xb4, 0xd3, 0xec, 0xcb, 0xe7, 0x75, 0x99, 0xa2}}, // Invoke
	{0x56d00bd0, 0xc4f4, 0x433c, {0xa8, 0x36, 0x1a, 0x52, 0xa5, 0x7e, 0x08, 0x92}}, // Toggle
	{0xd847d3a5, 0xcab0, 0x4a98, {0x8c, 0x32, 0xec, 0xb4, 0x5c, 0x59, 0xad, 0x24}}, // ExpandCollapse
	{0x2acad808, 0xb2d4, 0x452d, {0xa4, 0x07, 0x91, 0xff, 0x1a, 0xd1, 0x67, 0xb2}}, // SelectionItem
	{0xfb8b03af, 0x3bdf, 0x48d4, {0xbd, 0x36, 0x1a, 0x65, 0x79, 0x3b, 0xe1, 0x68}}, // Selection
}
// Ours alone: only a range of this program has it, so what a client hands in is never read as one.
@(private = "file") IID_OUR_RANGE := win.GUID{0x6e657774, 0x7061, 0x4472, {0x8e, 0x61, 0x6e, 0x67, 0x65, 0x00, 0x00, 0x01}}

@(private = "file")
Unknown :: struct {
	qi:      proc "system" (f: ^Face, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT,
	add:     proc "system" (f: ^Face) -> u32,
	release: proc "system" (f: ^Face) -> u32,
}

@(private = "file")
UNKNOWN := Unknown{face_qi, face_add, face_release}

@(private = "file")
@(optimization_mode = "favor_size")
face_qi :: proc "system" (f: ^Face, iid: ^win.GUID, out: ^rawptr) -> win.HRESULT {
	if out == nil {return E_POINTER}
	out^ = nil
	o, i := f.of, -1
	id := iid^
	if o.kind == .Range {
		if id == IID_UNKNOWN || id == IID_RANGE || id == IID_OUR_RANGE {i = 0}
	} else {
		text := o.key.kind != .Window // a field has a text too; which ones it says it has: simple_pattern
		switch {
		case id == IID_UNKNOWN || id == IID_SIMPLE:
			i = 0
		case id == IID_FRAGMENT:
			i = 1
		case id == IID_ROOT && o.key.kind == .Window:
			i = 2
		case text && (id == IID_TEXT || id == IID_TEXT2):
			i = 3
		case text && id == IID_VALUE:
			i = 4
		case o.key.kind == .Control:
			for x, k in IID_CONTROL {if id == x {i = 5 + k}}
		}
	}
	if i < 0 {return E_NOINTERFACE}
	intrinsics.atomic_add(&o.refs, 1)
	out^ = &o.face[i]
	return S_OK
}

@(private = "file")
face_add :: proc "system" (f: ^Face) -> u32 {return u32(intrinsics.atomic_add(&f.of.refs, 1) + 1)}
@(private = "file")
face_release :: proc "system" (f: ^Face) -> u32 {return obj_release(f.of)}

// --- one call -----------------------------------------------------------------------------

// May a client change something now? Only when the call came through the program's own message
// loop. In the loop of a Windows dialog or menu, in the middle of a command, a person cannot
// reach the window, and what is asked for must not be done when the dialog is over.
@(private = "file")
@(optimization_mode = "favor_size")
uia_may_act :: proc "contextless" () -> bool {return g.w.taking && bool(win.IsWindowEnabled(g.w.hwnd)) && !in_windows_loop()}

@(private = "file")
in_windows_loop :: proc "contextless" () -> bool {
	Gui :: struct {
		size, flags: win.DWORD,
		wnd:         [6]win.HWND,
		rect:        win.RECT,
	}
	i := Gui{size = size_of(Gui)}
	IN_MOVE_SIZE, IN_MENU, SYSTEM_MENU, POPUP_MENU :: 0x2, 0x4, 0x8, 0x10
	return bool(GetGUIThreadInfo(g.thread, &i)) && i.flags & (IN_MOVE_SIZE | IN_MENU | SYSTEM_MENU | POPUP_MENU) != 0
}

// The first line of every call that asks the program. Its memory is the call's own: a call can
// come while a frame is still at work (a Windows dialog in the middle of a command).
@(private = "file", deferred_out = call_end)
@(optimization_mode = "favor_size")
call :: proc "contextless" (o: ^Obj) -> (ctx: runtime.Context, hr: win.HRESULT) {
	if win.GetCurrentThreadId() != g.thread {return runtime.default_context(), RPC_E_WRONG_THREAD}
	if g.closed || crash_started() {return runtime.default_context(), NOT_AVAILABLE}
	ctx = g.ctx
	context = ctx
	g.calls += 1
	if g.depth == 0 {
		g.began = base.tick()
		g.until = time.tick_add(g.began, uia_budget)
		if g.arena.curr_block == nil && runtime.arena_init(&g.arena, 64 * 1024, runtime.heap_allocator()) != nil {return ctx, E_OUTOFMEMORY}
	}
	g.depth += 1
	ctx.temp_allocator = runtime.arena_allocator(&g.arena)
	return ctx, S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
call_end :: proc "contextless" (ctx: runtime.Context, hr: win.HRESULT) {
	if hr != S_OK {return}
	context = ctx
	g.depth -= 1
	if g.depth == 0 {
		runtime.arena_free_all(&g.arena)
		g.longest = max(g.longest, time.tick_since(g.began))
	}
}

// A range's text and its two places, on whole characters.
@(private = "file")
@(optimization_mode = "favor_size")
range_now :: proc(o: ^Obj) -> bool {
	lo, hi, ok := g.host.fix(g.host.user, o.key.id, o.lo, o.hi)
	if ok {o.lo, o.hi = lo, hi}
	return ok
}

@(private = "file")
our_range :: proc "contextless" (p: rawptr) -> (o: ^Obj) {
	if p == nil {return nil}
	f: rawptr
	if (^^Unknown)(p)^.qi((^Face)(p), &IID_OUR_RANGE, &f) != S_OK || f == nil {return nil}
	return (^Face)(f).of // with a reference: obj_release
}

@(private = "file")
@(optimization_mode = "favor_size")
node_of :: proc(key: Uia_Key) -> (n: Uia_Node, ok: bool) {
	for x in g.host.nodes(g.host.user) {if x.key == key {return x, true}}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
bstr_of :: proc(text: []u8, most: int) -> rawptr {
	u, _ := make([dynamic]u16, 0, min(len(text), most), context.temp_allocator)
	at := 0
	for at < len(text) && len(u) < most {
		c := base.char_at(text[at:])
		n := 2 if !c.surrogate && c.r > 0xFFFF else 1
		if len(u) + n > most {break} // no half of a pair
		if n == 2 {
			r := u32(c.r) - 0x10000
			append(&u, u16(0xD800 + (r >> 10)), u16(0xDC00 + (r & 0x3FF)))
		} else {
			// Windows ends the answer at a NUL, and what follows would not be heard.
			append(&u, c.unit if c.surrogate else 0xFFFD if c.r == 0 else u16(c.r))
		}
		at += c.size
	}
	return g.f.bstr(raw_data(u), u32(len(u)))
}

@(private = "file")
array_of :: proc(vt: u16, items: []$T) -> rawptr {
	a := g.f.array(vt, 0, u32(len(items)))
	if a == nil {return nil}
	for &x, i in items {
		k := i32(i)
		when T == rawptr {g.f.array_put(a, &k, x)} else {g.f.array_put(a, &k, &x)} // an interface goes in as itself
	}
	return a
}

@(private = "file")
@(optimization_mode = "favor_size")
give_range :: #force_no_inline proc(key: Uia_Key, lo, hi: int, out: ^rawptr) -> win.HRESULT {
	o := obj_new(.Range, key, lo, hi)
	if o == nil {return E_OUTOFMEMORY}
	out^ = &o.face[0]
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
give_ranges :: proc(key: Uia_Key, rs: [][2]int, out: ^rawptr) -> win.HRESULT {
	items := make([]rawptr, len(rs), context.temp_allocator)
	if len(items) != len(rs) {return E_OUTOFMEMORY}
	defer for p in items {if p != nil {obj_release((^Face)(p).of)}} // the array holds its own
	for r, i in rs {
		o := obj_new(.Range, key, r[0], r[1])
		if o == nil {return E_OUTOFMEMORY}
		items[i] = &o.face[0]
	}
	out^ = array_of(VT_UNKNOWN, items)
	return S_OK if out^ != nil else E_OUTOFMEMORY
}

@(private = "file")
give_element :: proc(key: Uia_Key, face: int, out: ^rawptr) -> win.HRESULT {
	o := element(key)
	if o == nil {return E_OUTOFMEMORY}
	out^ = &o.face[face]
	return S_OK
}

@(private = "file")
to_screen :: proc(r: [4]f32) -> [4]f64 {
	p := win.POINT{}
	win.ClientToScreen(g.w.hwnd, &p)
	return {f64(r.x) + f64(p.x), f64(r.y) + f64(p.y), f64(r.z), f64(r.w)}
}

// --- IRawElementProviderSimple ------------------------------------------------------------

@(private = "file")
Simple :: struct {
	using unknown: Unknown,
	options:       proc "system" (f: ^Face, out: ^i32) -> win.HRESULT,
	pattern:       proc "system" (f: ^Face, id: i32, out: ^rawptr) -> win.HRESULT,
	property:      proc "system" (f: ^Face, id: i32, out: ^Variant) -> win.HRESULT,
	host:          proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
}
@(private = "file")
simple_table := Simple{UNKNOWN, simple_options, simple_pattern, simple_property, simple_host}

@(private = "file")
simple_options :: proc "system" (f: ^Face, out: ^i32) -> win.HRESULT {
	SERVER_SIDE, USE_COM_THREADING :: 0x2, 0x20
	out^ = SERVER_SIDE | USE_COM_THREADING
	return S_OK
}

@(private = "file") PATTERN_VALUE :: 10002
@(private = "file") PATTERN_TEXT :: 10014
@(private = "file") PATTERN_TEXT2 :: 10024

@(private = "file")
@(optimization_mode = "favor_size")
simple_pattern :: proc "system" (f: ^Face, id: i32, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	if f.of.key.kind == .Window {return S_OK}
	is: Uia_Flags
	role := Uia_Role.None
	if f.of.key.kind == .Control {
		ctx, hr := call(f.of)
		if hr != S_OK {return hr}
		context = ctx
		n, ok := node_of(f.of.key)
		if !ok {return NOT_AVAILABLE}
		is, role = n.is, n.role
	}
	doc := f.of.key.kind == .Text
	k, has := 0, false
	switch id {
	case PATTERN_TEXT, PATTERN_TEXT2:
		k, has = 3, doc || .Field in is
	case PATTERN_VALUE:
		k, has = 4, doc || role == .Edit || role == .Combo_Box || role == .Spinner
	case 10000: // Invoke: what is on or off, chosen or opened has a word of its own for it
		k, has = 5, .Press in is && (role == .Button || role == .Menu_Item && .Opens not_in is || role == .List_Item)
	case 10015: // Toggle
		k, has = 6, .Toggle in is
	case 10005: // ExpandCollapse
		k, has = 7, .Opens in is
	case 10010: // SelectionItem
		k, has = 8, .Choice in is
	case 10001: // Selection
		k, has = 9, role == .List || role == .Tab
	}
	if !has {return S_OK}
	intrinsics.atomic_add(&f.of.refs, 1)
	out^ = &f.of.face[k]
	return S_OK
}

@(private = "file") P_CONTROL_TYPE :: 30003
@(private = "file") P_NAME :: 30005
@(private = "file") P_HAS_FOCUS :: 30008
@(private = "file") P_CAN_FOCUS :: 30009
@(private = "file") P_ENABLED :: 30010
@(private = "file") P_AUTOMATION_ID :: 30011
@(private = "file") P_IS_CONTROL :: 30016
@(private = "file") P_IS_CONTENT :: 30017
@(private = "file") P_FRAMEWORK :: 30024
@(private = "file") P_HELP :: 30013
@(private = "file") P_KEY :: 30006
@(private = "file") P_POSITION :: 30152
@(private = "file") P_SIZE_OF_SET :: 30153
@(private = "file") P_DIALOG :: 30174
@(private = "file") P_VALUE :: 30045
@(private = "file") P_TOGGLE :: 30086
@(private = "file") P_EXPAND :: 30070

@(private = "file")
@(optimization_mode = "favor_size")
simple_property :: proc "system" (f: ^Face, id: i32, out: ^Variant) -> win.HRESULT {
	out^ = {}
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	yes :: proc(b: bool) -> (v: Variant) {
		v.vt = VT_BOOL
		v.v.b = -1 if b else 0
		return
	}
	num :: proc(i: i32) -> (v: Variant) {
		v.vt = VT_I4
		v.v.i = i
		return
	}
	str :: proc(s: string) -> (v: Variant) {
		v.vt = VT_BSTR
		v.v.p = bstr_of(transmute([]u8)s, UIA_TEXT_MAX)
		return
	}
	if id == P_FRAMEWORK {out^ = str("Newtpad");return S_OK}
	if f.of.key.kind == .Window {
		// Its name, its kind and its place are Windows' own (simple_host).
		if id == P_HAS_FOCUS {
			none := g.w.active
			for x in g.host.nodes(g.host.user) {none &&= !x.focused}
			out^ = yes(none)
		} else if id == P_CAN_FOCUS {
			out^ = yes(true)
		}
		return S_OK
	}
	n, ok := node_of(f.of.key)
	if !ok {return NOT_AVAILABLE}
	if f.of.key.kind == .Control {
		KINDS := [Uia_Role]i32 {
			.None       = 50033, // Pane
			.Dialog     = 50032,
			.Group      = 50026,
			.Text       = 50020,
			.Button     = 50000,
			.Check_Box  = 50002,
			.Radio      = 50013,
			.Combo_Box  = 50003,
			.Spinner    = 50016,
			.Edit       = 50004,
			.List       = 50008,
			.List_Item  = 50007,
			.Tab        = 50018,
			.Tab_Item   = 50019,
			.Menu_Bar   = 50010,
			.Menu       = 50009,
			.Menu_Item  = 50011,
			.Status_Bar = 50017,
		}
		words := ""
		switch id {
		case P_CONTROL_TYPE:
			out^ = num(KINDS[n.role])
		case P_AUTOMATION_ID:
			words = n.auto_id
		case P_CAN_FOCUS:
			out^ = yes(n.focused || .Press in n.is || .Field in n.is)
		case P_DIALOG:
			out^ = yes(n.role == .Dialog)
		case P_HELP:
			words = n.help
		case P_KEY:
			words = n.chord
		case P_POSITION:
			if n.of > 0 {out^ = num(i32(n.pos))}
		case P_SIZE_OF_SET:
			if n.of > 0 {out^ = num(i32(n.of))}
		}
		if words != "" {out^ = str(words)}
		if out.vt != 0 {return S_OK}
	}
	switch id {
	case P_CONTROL_TYPE:
		out^ = num(50030) // Document
	case P_NAME:
		out^ = str(n.name)
	case P_AUTOMATION_ID:
		if f.of.key.kind == .Text {out^ = str("Text")}
	case P_HAS_FOCUS:
		out^ = yes(n.focused)
	case P_ENABLED:
		out^ = yes(n.enabled)
	case P_CAN_FOCUS, P_IS_CONTROL, P_IS_CONTENT:
		out^ = yes(true)
	}
	return S_OK
}

@(private = "file")
simple_host :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	if f.of.key.kind != .Window || g.closed {return S_OK}
	return g.f.host_of(g.w.hwnd, out)
}

// --- IRawElementProviderFragment and its root ---------------------------------------------

@(private = "file")
Fragment :: struct {
	using unknown: Unknown,
	navigate:      proc "system" (f: ^Face, dir: i32, out: ^rawptr) -> win.HRESULT,
	runtime_id:    proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	bounds:        proc "system" (f: ^Face, out: ^[4]f64) -> win.HRESULT,
	embedded:      proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	set_focus:     proc "system" (f: ^Face) -> win.HRESULT,
	root:          proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
}
@(private = "file")
fragment_table := Fragment{UNKNOWN, fragment_navigate, fragment_runtime_id, fragment_bounds, fragment_embedded, fragment_set_focus, fragment_root}

@(private = "file")
@(optimization_mode = "favor_size")
fragment_navigate :: proc "system" (f: ^Face, dir: i32, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	me := f.of.key
	parent: Uia_Key
	at := -1
	nodes := g.host.nodes(g.host.user)
	for n, i in nodes {if n.key == me {at, parent = i, n.parent}}
	if at < 0 && me.kind != .Window {return NOT_AVAILABLE}
	to: ^Uia_Node
	switch dir {
	case 0: // parent
		if me.kind == .Window {return S_OK}
		return give_element(parent, 1, out)
	case 1: // next
		if at >= 0 {for i := len(nodes) - 1; i > at; i -= 1 {if nodes[i].parent == parent {to = &nodes[i]}}}
	case 2: // previous
		for i in 0 ..< max(at, 0) {if nodes[i].parent == parent {to = &nodes[i]}}
	case 3: // first child
		#reverse for &n in nodes {if n.parent == me {to = &n}}
	case 4: // last child
		for &n in nodes {if n.parent == me {to = &n}}
	}
	if to == nil {return S_OK}
	return give_element(to.key, 1, out)
}

@(private = "file")
@(optimization_mode = "favor_size")
fragment_runtime_id :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	k := f.of.key
	if k.kind == .Window {return S_OK} // Windows' own
	context = g.ctx
	APPEND :: 3 // after the window's own number
	out^ = array_of(VT_I4, []i32{APPEND, i32(k.kind), i32(u32(k.id)), i32(u32(k.id >> 32))})
	return S_OK if out^ != nil else E_OUTOFMEMORY
}

@(private = "file")
@(optimization_mode = "favor_size")
fragment_bounds :: proc "system" (f: ^Face, out: ^[4]f64) -> win.HRESULT {
	out^ = {}
	if f.of.key.kind == .Window {return S_OK}
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	n, ok := node_of(f.of.key)
	if !ok {return NOT_AVAILABLE}
	out^ = to_screen(n.rect)
	return S_OK
}

@(private = "file")
fragment_embedded :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
fragment_set_focus :: proc "system" (f: ^Face) -> win.HRESULT {
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if f.of.key.kind == .Window {return S_OK}
	if _, ok := node_of(f.of.key); !ok {return NOT_AVAILABLE}
	if !uia_may_act() {return NOT_ENABLED}
	if !g.host.focus(g.host.user, f.of.key) {return INVALID_OPERATION}
	g.wake = true
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
fragment_root :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	context = g.ctx
	return give_element({kind = .Window}, 2, out)
}

@(private = "file")
Root :: struct {
	using unknown: Unknown,
	from_point:    proc "system" (f: ^Face, x, y: f64, out: ^rawptr) -> win.HRESULT,
	focus:         proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
}
@(private = "file")
root_table := Root{UNKNOWN, root_from_point, root_focus}

@(private = "file")
@(optimization_mode = "favor_size")
root_from_point :: proc "system" (f: ^Face, x, y: f64, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	#reverse for n in g.host.nodes(g.host.user) {
		r := to_screen(n.rect)
		if x >= r.x && x < r.x + r.z && y >= r.y && y < r.y + r.w {return give_element(n.key, 1, out)}
	}
	return S_OK // the window
}

@(private = "file")
@(optimization_mode = "favor_size")
root_focus :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	for n in g.host.nodes(g.host.user) {if n.focused {return give_element(n.key, 1, out)}}
	return S_OK
}

// --- ITextProvider2 -----------------------------------------------------------------------

@(private = "file")
Text_Table :: struct {
	using unknown: Unknown,
	selection:     proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	visible:       proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	from_child:    proc "system" (f: ^Face, child: rawptr, out: ^rawptr) -> win.HRESULT,
	from_point:    proc "system" (f: ^Face, p: [2]f64, out: ^rawptr) -> win.HRESULT,
	whole:         proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	selects:       proc "system" (f: ^Face, out: ^i32) -> win.HRESULT,
	annotation:    proc "system" (f: ^Face, el: rawptr, out: ^rawptr) -> win.HRESULT,
	caret:         proc "system" (f: ^Face, active: ^win.BOOL, out: ^rawptr) -> win.HRESULT,
}
@(private = "file")
text_table := Text_Table{UNKNOWN, text_selection, text_visible, text_from_child, text_from_point, text_whole, text_selects, text_from_child, text_caret}

@(private = "file")
@(optimization_mode = "favor_size")
text_selection :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	t, ok := g.host.text(g.host.user, f.of.key.id)
	if !ok {return NOT_AVAILABLE}
	return give_ranges(f.of.key, {{t.lo, t.hi}}, out)
}

@(private = "file")
@(optimization_mode = "favor_size")
text_visible :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	rs, ok := g.host.shown(g.host.user, f.of.key.id)
	if !ok {return NOT_AVAILABLE}
	return give_ranges(f.of.key, rs, out)
}

@(private = "file")
text_from_child :: proc "system" (f: ^Face, child: rawptr, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	return E_INVALIDARG // the text has no children and no notes
}

@(private = "file")
@(optimization_mode = "favor_size")
text_from_point :: proc "system" (f: ^Face, p: [2]f64, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	q := win.POINT{i32(clamp(p.x, -1e6, 1e6)), i32(clamp(p.y, -1e6, 1e6))}
	win.ScreenToClient(g.w.hwnd, &q)
	at, ok := g.host.at(g.host.user, f.of.key.id, q.x, q.y)
	if !ok {return NOT_AVAILABLE}
	return give_range(f.of.key, at, at, out)
}

@(private = "file")
@(optimization_mode = "favor_size")
text_whole :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	t, ok := g.host.text(g.host.user, f.of.key.id)
	if !ok {return NOT_AVAILABLE}
	return give_range(f.of.key, 0, t.length, out)
}

@(private = "file")
text_selects :: proc "system" (f: ^Face, out: ^i32) -> win.HRESULT {
	out^ = 1 // one selection
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
text_caret :: proc "system" (f: ^Face, active: ^win.BOOL, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	t, ok := g.host.text(g.host.user, f.of.key.id)
	if !ok {return NOT_AVAILABLE}
	n, _ := node_of(f.of.key)
	active^ = win.BOOL(n.focused)
	return give_range(f.of.key, t.caret, t.caret, out)
}

// --- IValueProvider -----------------------------------------------------------------------

@(private = "file")
Value_Table :: struct {
	using unknown: Unknown,
	set:           proc "system" (f: ^Face, val: win.LPCWSTR) -> win.HRESULT,
	get:           proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	read_only:     proc "system" (f: ^Face, out: ^win.BOOL) -> win.HRESULT,
}
@(private = "file")
value_table := Value_Table{UNKNOWN, value_set, value_get, value_read_only}

// Never: it replaces a whole document, and the client need not say so to anybody. Text comes
// in as keys and by paste, through the same guards as a person's.
@(private = "file")
value_set :: proc "system" (f: ^Face, val: win.LPCWSTR) -> win.HRESULT {return INVALID_OPERATION}

@(private = "file")
@(optimization_mode = "favor_size")
value_get :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if f.of.key.kind == .Control {
		n, ok := node_of(f.of.key)
		if !ok {return NOT_AVAILABLE}
		out^ = bstr_of(transmute([]u8)n.value, UIA_TEXT_MAX)
		return S_OK if out^ != nil else E_OUTOFMEMORY
	}
	t, ok := g.host.text(g.host.user, f.of.key.id)
	if !ok {return NOT_AVAILABLE}
	return give_text(f.of.key.id, 0, t.length, -1, out)
}

@(private = "file")
@(optimization_mode = "favor_size")
value_read_only :: proc "system" (f: ^Face, out: ^win.BOOL) -> win.HRESULT {
	out^ = true
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if f.of.key.kind == .Control {
		n, ok := node_of(f.of.key)
		if !ok {return NOT_AVAILABLE}
		out^ = win.BOOL(n.role != .Edit)
		return S_OK
	}
	t, ok := g.host.text(g.host.user, f.of.key.id)
	if !ok {return NOT_AVAILABLE}
	out^ = win.BOOL(t.read_only)
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
give_text :: proc(id: u64, lo, hi, most: int, out: ^rawptr) -> win.HRESULT {
	n := UIA_TEXT_MAX if most < 0 else min(most, UIA_TEXT_MAX)
	// A unit is at most three bytes. One character more, so the last one is never cut in two.
	b, whole, ok := g.host.read(g.host.user, id, lo, min(hi, lo + 3 * n + base.CHAR_MAX))
	if !ok {b = nil} // the file changed or cannot be read: no text, never another one
	// An error and not the part that was read: nobody could see that it is one, and a reader
	// would speak it as the whole line. Asked again, the bytes read so far come from Windows'
	// own memory, so the next call gets further. A line or a paragraph never comes here: up
	// to 256 KB are read before the clock is looked at.
	if ok && !whole {b = b[:base.char_floor(b, max(len(b) - base.CHAR_MAX, 0))]} // no half of a character
	s := bstr_of(b, n)
	if s == nil {return E_OUTOFMEMORY}
	if ok && !whole && int(g.f.bstr_len(s)) < n {
		g.f.bstr_free(s)
		return TIMED_OUT
	}
	out^ = s
	return S_OK
}

// --- a control's own patterns -------------------------------------------------------------
//
// A client can press, and nothing else: whatever it calls it (invoke, toggle, choose, open),
// the program gets one click on the control's place, in the next frame. What already is as
// asked for gets none.

@(private = "file")
@(optimization_mode = "favor_size")
press :: proc "contextless" (f: ^Face, unless := Uia_Flags{}, only := Uia_Flags{}) -> win.HRESULT {
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	n, ok := node_of(f.of.key)
	if !ok {return NOT_AVAILABLE}
	if n.is & unless != {} || only - n.is != {} {return S_OK}
	if !n.enabled {return NOT_ENABLED}
	if .Press not_in n.is {return INVALID_OPERATION}
	if !uia_may_act() {return NOT_ENABLED}
	switch g.host.press(g.host.user, f.of.key.id) {
	case .Taken:
		g.wake = true
		return S_OK
	case .Gone:
		return NOT_AVAILABLE
	case .Refused:
	}
	return NOT_ENABLED
}

@(private = "file")
Invoke_Table :: struct {
	using unknown: Unknown,
	invoke:        proc "system" (f: ^Face) -> win.HRESULT,
}
@(private = "file")
invoke_table := Invoke_Table{UNKNOWN, control_press}

@(private = "file")
control_press :: proc "system" (f: ^Face) -> win.HRESULT {return press(f)}

@(private = "file")
Toggle_Table :: struct {
	using unknown: Unknown,
	toggle:        proc "system" (f: ^Face) -> win.HRESULT,
	state:         proc "system" (f: ^Face, out: ^i32) -> win.HRESULT,
}
@(private = "file")
toggle_table := Toggle_Table{UNKNOWN, control_press, control_on}

@(private = "file")
@(optimization_mode = "favor_size")
control_has :: proc "contextless" (f: ^Face, flag: Uia_Flag) -> (on: bool, hr: win.HRESULT) {
	ctx, h := call(f.of)
	if h != S_OK {return false, h}
	context = ctx
	n, ok := node_of(f.of.key)
	if !ok {return false, NOT_AVAILABLE}
	return flag in n.is, S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
control_on :: proc "system" (f: ^Face, out: ^i32) -> win.HRESULT {
	on, hr := control_has(f, .On)
	out^ = 1 if on else 0
	return hr
}

@(private = "file")
Expand_Table :: struct {
	using unknown: Unknown,
	expand:        proc "system" (f: ^Face) -> win.HRESULT,
	collapse:      proc "system" (f: ^Face) -> win.HRESULT,
	state:         proc "system" (f: ^Face, out: ^i32) -> win.HRESULT,
}
@(private = "file")
expand_table := Expand_Table{UNKNOWN, control_expand, control_collapse, control_opened}

@(private = "file")
control_expand :: proc "system" (f: ^Face) -> win.HRESULT {return press(f, unless = {.Opened})}
@(private = "file")
control_collapse :: proc "system" (f: ^Face) -> win.HRESULT {return press(f, only = {.Opened})}
@(private = "file")
@(optimization_mode = "favor_size")
control_opened :: proc "system" (f: ^Face, out: ^i32) -> win.HRESULT {
	on, hr := control_has(f, .Opened)
	out^ = 1 if on else 0
	return hr
}

@(private = "file")
Choice_Table :: struct {
	using unknown: Unknown,
	select:        proc "system" (f: ^Face) -> win.HRESULT,
	add_:          proc "system" (f: ^Face) -> win.HRESULT,
	remove:        proc "system" (f: ^Face) -> win.HRESULT,
	chosen:        proc "system" (f: ^Face, out: ^win.BOOL) -> win.HRESULT,
	container:     proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
}
@(private = "file")
choice_table := Choice_Table{UNKNOWN, control_choose, range_select_other, range_select_other, control_chosen, control_container}

@(private = "file")
@(optimization_mode = "favor_size")
control_choose :: proc "system" (f: ^Face) -> win.HRESULT {
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	n, ok := node_of(f.of.key)
	if !ok {return NOT_AVAILABLE}
	// A row of a list is run by a click also when it is the chosen one (the palette's).
	return press(f, unless = {} if n.role == .List_Item else {.Chosen})
}
@(private = "file")
@(optimization_mode = "favor_size")
control_chosen :: proc "system" (f: ^Face, out: ^win.BOOL) -> win.HRESULT {
	on, hr := control_has(f, .Chosen)
	out^ = win.BOOL(on)
	return hr
}
@(private = "file")
@(optimization_mode = "favor_size")
control_container :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	n, ok := node_of(f.of.key)
	if !ok {return NOT_AVAILABLE}
	return give_element(n.parent, 0, out)
}

@(private = "file")
Choices_Table :: struct {
	using unknown: Unknown,
	selection:     proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	several:       proc "system" (f: ^Face, out: ^win.BOOL) -> win.HRESULT,
	required:      proc "system" (f: ^Face, out: ^win.BOOL) -> win.HRESULT,
}
@(private = "file")
choices_table := Choices_Table{UNKNOWN, choices_selection, choices_no, choices_no}

@(private = "file")
@(optimization_mode = "favor_size")
choices_selection :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	for n in g.host.nodes(g.host.user) {
		if n.parent != f.of.key || .Chosen not_in n.is {continue}
		o := element(n.key)
		if o == nil {return E_OUTOFMEMORY}
		defer obj_release(o)
		out^ = array_of(VT_UNKNOWN, []rawptr{&o.face[0]})
		return S_OK if out^ != nil else E_OUTOFMEMORY
	}
	out^ = array_of(VT_UNKNOWN, []rawptr{})
	return S_OK
}
@(private = "file")
choices_no :: proc "system" (f: ^Face, out: ^win.BOOL) -> win.HRESULT {
	out^ = false
	return S_OK
}

// --- ITextRangeProvider -------------------------------------------------------------------

@(private = "file")
Range_Table :: struct {
	using unknown:   Unknown,
	clone:           proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	compare:         proc "system" (f: ^Face, other: rawptr, out: ^win.BOOL) -> win.HRESULT,
	compare_ends:    proc "system" (f: ^Face, end: i32, other: rawptr, other_end: i32, out: ^i32) -> win.HRESULT,
	expand:          proc "system" (f: ^Face, unit: i32) -> win.HRESULT,
	find_attribute:  proc "system" (f: ^Face, id: i32, val: Variant, back: win.BOOL, out: ^rawptr) -> win.HRESULT,
	find_text:       proc "system" (f: ^Face, text: [^]u16, back, fold: win.BOOL, out: ^rawptr) -> win.HRESULT,
	attribute:       proc "system" (f: ^Face, id: i32, out: ^Variant) -> win.HRESULT,
	rects:           proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	element:         proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
	text:            proc "system" (f: ^Face, most: i32, out: ^rawptr) -> win.HRESULT,
	move:            proc "system" (f: ^Face, unit, n: i32, out: ^i32) -> win.HRESULT,
	move_end:        proc "system" (f: ^Face, end, unit, n: i32, out: ^i32) -> win.HRESULT,
	move_end_to:     proc "system" (f: ^Face, end: i32, other: rawptr, other_end: i32) -> win.HRESULT,
	select:          proc "system" (f: ^Face) -> win.HRESULT,
	select_add:      proc "system" (f: ^Face) -> win.HRESULT,
	select_remove:   proc "system" (f: ^Face) -> win.HRESULT,
	scroll:          proc "system" (f: ^Face, top: win.BOOL) -> win.HRESULT,
	children:        proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT,
}
@(private = "file")
range_table := Range_Table {
	UNKNOWN,
	range_clone,
	range_compare,
	range_compare_ends,
	range_expand,
	range_find_attribute,
	range_find_text,
	range_attribute,
	range_rects,
	range_element,
	range_text,
	range_move,
	range_move_end,
	range_move_end_to,
	range_select,
	range_select_other,
	range_select_other,
	range_scroll,
	range_children,
}

@(private = "file")
@(optimization_mode = "favor_size")
range_clone :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	context = g.ctx
	return give_range(f.of.key, f.of.lo, f.of.hi, out)
}

@(private = "file")
@(optimization_mode = "favor_size")
range_compare :: proc "system" (f: ^Face, other: rawptr, out: ^win.BOOL) -> win.HRESULT {
	out^ = false
	o := our_range(other)
	if o == nil {return S_OK}
	defer obj_release(o)
	out^ = win.BOOL(o.key == f.of.key && o.lo == f.of.lo && o.hi == f.of.hi)
	return S_OK
}

// -1, 0 or 1: how far apart they are does not fit in 32 bits.
@(private = "file")
@(optimization_mode = "favor_size")
range_compare_ends :: proc "system" (f: ^Face, end: i32, other: rawptr, other_end: i32, out: ^i32) -> win.HRESULT {
	out^ = 0
	o := our_range(other)
	if o == nil {return E_INVALIDARG}
	defer obj_release(o)
	if o.key != f.of.key {return E_INVALIDARG}
	a := f.of.hi if end != 0 else f.of.lo
	b := o.hi if other_end != 0 else o.lo
	out^ = -1 if a < b else 1 if a > b else 0
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
range_expand :: proc "system" (f: ^Face, unit: i32) -> win.HRESULT {
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if unit < 0 || unit > i32(max(Uia_Unit)) {return E_INVALIDARG}
	if !range_now(f.of) {return NOT_AVAILABLE}
	lo, hi, ok := g.host.unit(g.host.user, f.of.key.id, f.of.lo, Uia_Unit(unit))
	if !ok {return E_FAIL}
	f.of.lo, f.of.hi = lo, hi
	return S_OK
}

@(private = "file")
range_find_attribute :: proc "system" (f: ^Face, id: i32, val: Variant, back: win.BOOL, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
range_find_text :: proc "system" (f: ^Face, text: [^]u16, back, fold: win.BOOL, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	n := int(g.f.bstr_len(text)) if text != nil else 0
	if n == 0 || n > UIA_FIND_MAX {return E_INVALIDARG} // a part of it would find what is not there
	what, _ := win.utf16_to_utf8(text[:n], context.temp_allocator)
	if len(what) == 0 {return E_INVALIDARG} // half a surrogate pair
	if !range_now(f.of) {return NOT_AVAILABLE}
	at, size, ok := g.host.find(g.host.user, f.of.key.id, f.of.lo, f.of.hi, transmute([]u8)what, bool(back), bool(fold))
	if !ok {return TIMED_OUT if uia_time_up() else E_FAIL} // "not found" would be a guess
	if size < 0 {return S_OK}
	return give_range(f.of.key, at, at + size, out)
}

@(private = "file")
@(optimization_mode = "favor_size")
range_attribute :: proc "system" (f: ^Face, id: i32, out: ^Variant) -> win.HRESULT {
	out^ = {}
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	t, ok := g.host.text(g.host.user, f.of.key.id)
	if !ok {return NOT_AVAILABLE}
	switch id {
	case 40005: // font name
		out.vt = VT_BSTR
		out.v.p = bstr_of(transmute([]u8)t.font, 256)
	case 40006: // font size, points
		out.vt = VT_R8
		out.v.dbl = t.font_pt
	case 40015: // read only
		out.vt = VT_BOOL
		out.v.b = -1 if t.read_only else 0
	case:
		out.vt = VT_UNKNOWN
		return g.f.unsupported(&out.v.p)
	}
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
range_rects :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if !range_now(f.of) {return NOT_AVAILABLE}
	rs, ok := g.host.rects(g.host.user, f.of.key.id, f.of.lo, f.of.hi)
	if !ok {return NOT_AVAILABLE}
	d := make([]f64, 4 * len(rs), context.temp_allocator)
	if len(d) != 4 * len(rs) {return E_OUTOFMEMORY}
	for r, i in rs {
		s := to_screen(r)
		copy(d[4 * i:], s[:])
	}
	out^ = array_of(VT_R8, d)
	return S_OK if out^ != nil else E_OUTOFMEMORY
}

@(private = "file")
@(optimization_mode = "favor_size")
range_element :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	context = g.ctx
	return give_element(f.of.key, 0, out)
}

@(private = "file")
@(optimization_mode = "favor_size")
range_text :: proc "system" (f: ^Face, most: i32, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if most < -1 {return E_INVALIDARG}
	if !range_now(f.of) {return NOT_AVAILABLE}
	return give_text(f.of.key.id, f.of.lo, f.of.hi, int(most), out)
}

// A range with text moves by whole units and is one of them after it. An empty one stays
// empty. Neither moves to the end of the text: there is no unit there, and a reader that goes
// line by line would read the last line twice.
@(private = "file")
@(optimization_mode = "favor_size")
range_move :: proc "system" (f: ^Face, unit, n: i32, out: ^i32) -> win.HRESULT {
	out^ = 0
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if unit < 0 || unit > i32(max(Uia_Unit)) {return E_INVALIDARG}
	if !range_now(f.of) {return NOT_AVAILABLE}
	if n == 0 {return S_OK}
	h, id, u := g.host, f.of.key.id, Uia_Unit(unit)
	empty := f.of.lo == f.of.hi
	from := f.of.lo
	if !empty {
		lo, _, ok := h.unit(h.user, id, from, u)
		if !ok {return E_FAIL}
		from = lo
	}
	to, moved, ok := h.step(h.user, id, from, u, int(n))
	if !ok {return E_FAIL}
	lo, hi, uok := h.unit(h.user, id, to, u)
	if !uok {return E_FAIL}
	if n > 0 && moved > 0 {
		// At the end of the text: a unit starts there only when it is an empty last line.
		t, _ := h.text(h.user, id)
		if to >= t.length && !(lo == to && (u == .Line || u == .Paragraph)) {
			back, bmoved, bok := h.step(h.user, id, to, u, -1)
			if !bok {return E_FAIL}
			to, moved = back, max(moved + bmoved, 0)
			if to < from {to = from}
			lo, hi, uok = h.unit(h.user, id, to, u)
			if !uok {return E_FAIL}
		}
	}
	if empty {
		if moved != 0 {f.of.lo, f.of.hi = to, to}
	} else {
		f.of.lo, f.of.hi = lo, hi
	}
	out^ = i32(moved)
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
range_move_end :: proc "system" (f: ^Face, end, unit, n: i32, out: ^i32) -> win.HRESULT {
	out^ = 0
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if unit < 0 || unit > i32(max(Uia_Unit)) {return E_INVALIDARG}
	if !range_now(f.of) {return NOT_AVAILABLE}
	if n == 0 {return S_OK}
	to, moved, ok := g.host.step(g.host.user, f.of.key.id, f.of.hi if end != 0 else f.of.lo, Uia_Unit(unit), int(n))
	if !ok {return E_FAIL}
	range_put_end(f.of, end != 0, to)
	out^ = i32(moved)
	return S_OK
}

// One end goes to `to`, and takes the other along where they would cross.
@(private = "file")
range_put_end :: proc "contextless" (o: ^Obj, end: bool, to: int) {
	if end {
		o.hi = to
		o.lo = min(o.lo, to)
	} else {
		o.lo = to
		o.hi = max(o.hi, to)
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
range_move_end_to :: proc "system" (f: ^Face, end: i32, other: rawptr, other_end: i32) -> win.HRESULT {
	o := our_range(other)
	if o == nil {return E_INVALIDARG}
	defer obj_release(o)
	if o.key != f.of.key {return E_INVALIDARG}
	range_put_end(f.of, end != 0, o.hi if other_end != 0 else o.lo)
	return S_OK
}

@(private = "file")
@(optimization_mode = "favor_size")
range_select :: proc "system" (f: ^Face) -> win.HRESULT {
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if !range_now(f.of) {return NOT_AVAILABLE}
	if !uia_may_act() {return NOT_ENABLED}
	if !g.host.select(g.host.user, f.of.key.id, f.of.lo, f.of.hi) {return INVALID_OPERATION}
	g.wake = true
	return S_OK
}

@(private = "file")
range_select_other :: proc "system" (f: ^Face) -> win.HRESULT {return INVALID_OPERATION}

@(private = "file")
@(optimization_mode = "favor_size")
range_scroll :: proc "system" (f: ^Face, top: win.BOOL) -> win.HRESULT {
	ctx, hr := call(f.of)
	if hr != S_OK {return hr}
	context = ctx
	if !range_now(f.of) {return NOT_AVAILABLE}
	if !uia_may_act() {return NOT_ENABLED}
	if !g.host.reveal(g.host.user, f.of.key.id, f.of.lo if top else f.of.hi, bool(top)) {return INVALID_OPERATION}
	g.wake = true
	return S_OK
}

@(private = "file")
range_children :: proc "system" (f: ^Face, out: ^rawptr) -> win.HRESULT {
	out^ = nil
	context = g.ctx
	out^ = array_of(VT_UNKNOWN, []rawptr{})
	return S_OK
}
