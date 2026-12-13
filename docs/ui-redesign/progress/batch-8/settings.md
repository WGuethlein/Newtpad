# Batch 8: every setting, and where it went

**Approved by the owner, 2026-12-13** (wording review W03 in `docs/ui-redesign/decisions/answers-2026-12-13.md`). No row was changed.

The Settings sheet (UI spec §11) replaced the Settings tab and the Font tab.
Every key in `settings.txt` has a control here, or a reason it is file-only.
`settingstest` checks this list against the file and fails on a key with
neither.

| Section | Label | Control | Default | Key | Before (v0.124.0) |
|---|---|---|---|---|---|
| General | Restore session | switch | on | `restore_session` | Settings tab, "Restore session on launch" |
| General | Remember last view | switch | on | `remember_views` | Settings tab, "Remember last view used" |
| General | Markdown files open in | segments Write / Split / Read | Write | `md_default` | Settings tab, "Markdown default view" |
| General | CSV and TSV files open in | segments Text / Table | Text | `table_default` | Settings tab, "Table default view" |
| Appearance | Theme | segments Follow Windows / Light / Dark | Follow Windows (new file) | `theme_name` | Settings tab, "Theme" (cycled every theme) |
| Appearance | Theme | select "More themes" (Obsidian Dark, Obsidian Light, user themes) | - | `theme_name` | Settings tab, "Theme" |
| Appearance | Menu bar | segments In title bar / Own row | In title bar | `menu_bar_row` | Settings tab, "Menu bar" |
| Appearance | Text font | select (fixed-width fonts) and link "Font options…" | Consolas | `font_family` | Font tab, "Family" |
| Appearance | Reading font | segments Sans / Serif (a third segment names an older saved family) | Sans | `preview_font` | Settings tab, "Preview font" (cycled every body face) |
| Appearance | Zoom | stepper | 100% | `zoom_pct` | Settings tab, "Zoom" |
| Editor | Word wrap for new tabs | switch | off | `wrap_default` | Settings tab, "Word wrap new documents" |
| Editor | Tab size | stepper 1-16 | 4 | `tab_width` | Settings tab, "Tab width" |
| Editor | Reflow column | stepper 20-200, steps of 4 | 80 | `reflow_col` | Settings tab, "Reflow column" |
| Editor | Line numbers | switch | off | `gutter` | Settings tab, "Line numbers" |
| Editor | Blink the caret | switch | on | `caret_blink` | Settings tab, "Blink the caret" |
| Editor | Highlight the current line | switch | off | `current_line` | Settings tab, "Highlight the current line" |
| Editor | Links | select On Ctrl / Always underlined / Always tinted | On Ctrl | `link_style` | Settings tab, "Show links" |
| Font screen | Family | search field and list | Consolas | `font_family` | Font tab, "Family" |
| Font screen | Style | segments Regular / Bold / Italic / Bold Italic | Regular | `font_style` | Font tab, "Style" |
| Font screen | Size | stepper 8-72 | 16 | `font_size` | Font tab, "Size" |
| Font screen | Preview | the real face at the real size | - | - | Font tab, preview |
| Advanced | Theme file | button "Edit…" | - | - | View menu / palette only |
| Advanced | Keyboard shortcuts | button "Edit…" | - | - | View menu / palette only |
| Advanced | Colour rules | button "Edit…" | - | - | View menu / palette only |
| Advanced | Folders | buttons Themes / Logs / Languages | - | - | palette only |
| Advanced | Settings file | link "Open settings file" | - | - | not reachable in the app |
| About | Newtpad version | text | - | - | Settings tab footer |
| About | Updates | primary button "Check for updates", with the answer | - | - | Help menu / palette |
| About | Licence | text | - | - | - |
| About | Logs | link "Open logs folder" | - | - | palette only |

## File-only keys

| Key | Why there is no control |
|---|---|
| `split_frac` | Set by dragging the Split view's divider. |
| `table_header_mode` | Set from the table's own header menu, per file. |
| `md_column` | Set from the Read view's column control. |
| `field_wrap_types` | Learned per file type from View > Wrap fields. |

## Removed

- **Interface font** (`ui_font_family`): gone since §2.5; an old file's line is read and ignored.
- **Show menu bar: off** (`show_menu_bar`): gone since §11.3; read and ignored.
- No accent setting was added (owner's decision).

## Notes

- `md_default` and `table_default` keep today's defaults (Write, Text). Spec
  §11.3 shows Split and Table in bold; changing a default changes behaviour for
  every user, so it is left for the owner.
- Spec §11.7 calls the family a select; the batch asked for a list with search,
  which is what the Font screen has. The Appearance page's Text font is the
  select.
- An older `preview_font` (any family but Segoe UI or Georgia) is kept and shown
  as a third segment until Sans or Serif is picked (spec §9.3).
- Reading font Serif is Georgia.
