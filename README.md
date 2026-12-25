# Newtpad

Newtpad is a notepad for Windows 11 that helps you find things. Search for a word, and you see only the
lines that have it. Close the window without saving, and your notes are there the next time. Your text
stays on your PC: there is no account, and nobody tracks what you do.

It is free until version 1.0. Version 1.0 will be a paid program, and Newtpad tells you so before it
installs that version.

**[Download Newtpad](https://github.com/WGuethlein/Newtpad/releases/latest/download/newtpad.exe)**
(one small file, about 3.2 MB)

I'm Wyatt Guethlein. I publish Newtpad, and I use it every day. Read
[how it protects your text](#how-it-protects-your-text).

![Three notes. A note is named by its first words.](img/notes.png)

Type a word, and only the lines that have it stay:

![Only the two lines with "Anna" are shown.](img/find-lines.png)

## What it does for you

- **You see only the lines you look for.** Press `Ctrl+L` and type a word. Click **Show all lines** to see
  the rest again.
- **It searches all your open tabs at once.** Press `Ctrl+Shift+F` and type a word. You can also replace it
  from that list: each line shows the old and the new text first, and you can leave lines out.
- **It shows a list from a spreadsheet as a table.** Save the list as a `.csv` file, open it in Newtpad and
  press `Ctrl+T`. You can sort the table, change it and copy from it.
- **It warns you** before a save would replace something that another program changed in the file.
- **Undo still works after you save,** until you close the tab or Newtpad, or load the file again.
- **You can close the window without saving.** Your tabs are there the next time, with the text that you had
  not saved. You can turn this off. If you close a single tab, Newtpad asks first, and **Close without
  saving** deletes that text.
- **A new note is called by its first words,** so you can tell your notes apart.
- **It opens very large files quickly,** of several gigabytes too, when they are on a drive inside your PC.

## What it can't do

- It doesn't print, and it doesn't check spelling.
- It writes plain text: no bold letters and no pictures in your notes.
- It can't show an Excel file (`.xlsx`). Save the list as `.csv` first.
- Support for screen readers (programs that read the screen aloud) is new, and I haven't tried it with one
  yet. Tables and the Read view of Markdown files don't have it.
- Arabic, Hebrew and Hindi text doesn't look right.
- It can't keep an unsaved text of more than 128 MB, which is more than a hundred thick books. When you
  close Newtpad, it asks if you want to save that text.
- I haven't tested it on Windows 10. There is no version for a Mac or a phone.

## Get it and check it

[Download `newtpad.exe`](https://github.com/WGuethlein/Newtpad/releases/latest/download/newtpad.exe).
Before you open it, check that it's the real file:

1. In your Downloads folder, right-click `newtpad.exe` and choose **Properties**.
2. Open the **Digital Signatures** tab. The name there must be **Wyatt Guethlein**.
3. Select the name and click **Details**. It must say "This digital signature is OK."

If all of that is right, the file comes from me and nobody changed it. If the tab is missing or shows
another name, delete the file and tell me. (Versions before 0.143.2 have no signature.)

Now open the file. Windows may show a blue window, "Windows protected your PC". It does this for programs
that not many people have downloaded yet. Click **More info**. The window must show **Wyatt Guethlein** as
the publisher. Then click **Run anyway**. If you see another name, or if you aren't sure, close the window.

Newtpad offers to install itself. You then find it in the Start menu and under **Open with**, and other
programs can start it by its name (it adds itself to your PATH). You can say no and keep using the file
as it is. To remove an installed Newtpad, use **Settings > Apps** in Windows.

## What it costs

- **Every version before 1.0 is free,** at home and at work, and it stays free.
- **Version 1.0 will be a paid program.** An update is installed only when you click **Update**, and Newtpad
  tells you before it installs a paid version. If you stay on an older version, it keeps working, but it
  gets no more corrections.

## Your privacy

By itself, Newtpad uses the internet for one thing: at most once a day, it asks GitHub, the website that
holds the downloads, for the number of the newest version. It sends nothing about you or your files.
GitHub sees your internet address, as every website does. You can turn this off in **Settings > About**.

Everything else on the internet happens only when you click or choose it:

- An update is downloaded when you click **Update**.
- A web link opens in your browser when you hold `Ctrl` and click it.
- A link to a file on another computer needs the same click. Newtpad then asks first, unless Windows
  says that the computer is in your own network, or you told Newtpad to trust it.

Pictures in a Markdown file load by themselves only from your PC, from network drives and from computers
that you told Newtpad to trust.

By itself, Newtpad never sends your text to anybody. If it crashes, it writes a report on your PC and
sends nothing. You can choose to open a form on GitHub. GitHub then gets the version of Newtpad, the
version of Windows and the error.

Newtpad keeps copies of your unsaved text on your PC, so that it can bring it back. They are ordinary
files in your Windows account. A person who can use your account can read them.

## How it protects your text

A moment after you stop typing, Newtpad makes a copy of each text that you haven't saved, if it isn't
larger than 128 MB. When it saves, it writes the whole new file before it replaces the old one. Some files
can't be replaced like that. For those, Newtpad first writes your whole new text to a separate file, and
then writes it into the old one.

Automatic tests check each new version, but tests can miss mistakes. **Keep backups of files that matter to
you.**

## Report a mistake

[Open an issue](https://github.com/WGuethlein/Newtpad/issues). This needs a free GitHub account, and
everybody can read it.

Tell me the version (**Settings > About**), what you did, and what happened. Leave out private text. If
Newtpad crashed, don't send the file that ends in `.dmp`: it can hold text from your open files. The `.txt`
file beside it is the report.

For a security problem, see [SECURITY.md](SECURITY.md).

---

The rest of this page is for people who work with logs, data files or code.

## Large files, logs and data

- A UTF-8 file of 16 MB or more on a drive inside your PC (NTFS or ReFS) is read in parts, not whole.
  The largest file tested so far is 4.5 GB. A file on a network share or a USB drive, or in UTF-16, is
  loaded whole and needs that much memory.
- `Ctrl+L` shows only the matching lines, with their line numbers. Regular expressions work. There is no
  limit on the number of matches.
- `Ctrl+Shift+F` lists the matching lines of all open tabs. `Ctrl+H` in that list shows each line with its
  change, and you can leave lines out before you replace.
- `Ctrl+D` selects a word. Each further press adds a caret at the next place where it stands, so you can type
  in several places at once.
- An installed Newtpad can be the editor for Git: `git config --global core.editor "newtpad --wait"`.
- A log that grows is followed at its end, like `tail -f`. New matching lines appear in the filter too.
- Other programs can write, replace or delete a file while it's open in Newtpad.
- `Ctrl+T` shows a CSV or TSV file as a table. You can edit the cells with the keyboard, and sort and filter
  tables of any size that fits in memory. A cell with a line break in it shows as several rows.
- Markdown has a Write, a Split and a Read view.
- 48 file types have colors. `Ctrl+P` lists the commands, and you can change the keyboard shortcuts.
- It has no project tree, terminal or language server.

## A second check of the download

The notes of each release give the SHA-256 of `newtpad.exe`. In PowerShell,
`Get-FileHash .\newtpad.exe` must print the same value.

Newtpad's updater also checks an Ed25519 signature, the file `newtpad.exe.sig`, before it installs an
update.

The hash, that signature and the file all come from this one GitHub account. The name on the Digital
Signatures tab doesn't: Microsoft checked my identity before I could sign with it.

## License

Versions before 1.0 are under the Sustainable Use License. You may use them at home and at work. If you give
a copy to somebody else, it must be free of charge and not for a commercial purpose, and the license and
copyright notices must stay in it. [LICENSE.txt](LICENSE.txt) is the binding text. A version that you have
keeps the license it came with.

Newtpad isn't open source, and it doesn't accept pull requests. From version 0.144.1 on, its source code is
not published. Reports of mistakes are welcome.
