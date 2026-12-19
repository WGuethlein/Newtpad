# Newtpad

A Windows text editor for big logs and CSV files, and a Notepad replacement. It opens
multi-gigabyte files, filters them to the matching lines as you type, and follows a growing log
like `tail -f`. It's one program file of about 2.7 MB. Versions before 1.0 are free.

Claude, Anthropic's AI model, writes the code. I direct it, test it and use it every day.
[How it's made](#how-its-made) has the details.

![Newtpad with a generated 2 GB test log of 20.7 million lines, filtered to the 94 lines that contain the word FATAL](img/filter.png)

- **Download:** take `newtpad.exe` from the newest entry on the
  [Releases](https://github.com/WGuethlein/Newtpad/releases) page. There is nothing to install.
- **Try it** on your largest log, and open an issue if it's slow, wrong or crashes.

## What it does

- Opens UTF-8 files of 16 MB or more on a local fixed NTFS or ReFS drive in blocks, not whole. The
  largest file tested so far is 4.5 GB (4,608 MB). A file on a network share or a USB drive, or in
  UTF-16, is loaded whole, so a multi-gigabyte one needs that much memory.
- Filter-as-you-type (`Ctrl+L`) shows only the lines that match, with their real line numbers and
  with regular expressions.
- A log that only grows is followed at the end, like `tail -f`.
- Doesn't lock your file. Another program can write, replace or delete it while it's open.
- Log level words (ERROR, WARN, FATAL and others) are colored. Field wrap (`Alt+Shift+Z`) puts one
  field on each row.
- `Ctrl+click` on a `path:line` in a build log or a stack trace opens the file at that line.
- CSV and TSV as a table (`Ctrl+T`), with sort and a column filter up to 100,000 rows.
- Tabs, with unsaved text restored at the next start (up to 128 MB a tab).
- Asks before a save overwrites a file that another program changed.
- Markdown as Write, Split or Read views, a command palette (`Ctrl+P`), and keyboard shortcuts you
  can change.

Your text stays on your PC. There's no account and no telemetry. On its own, Newtpad makes one kind
of request to the internet: a check for a new version, at most once a day, which you can turn off.
Anything else happens only when you ask for it, for example the download of an update.

## What it doesn't do

- No project tree, terminal or language server. It's a notepad, not an IDE.
- No screen reader support yet.
- No right-to-left or complex scripts (Arabic, Hebrew, Hindi): the text is drawn on a fixed grid.
- It runs on 64-bit Windows 11. Windows 10 is not tested.

## The download isn't code-signed yet

Windows may show "Windows protected your PC". To run it, select **More info**, then **Run anyway**.
Signing is planned before version 1.0.

To check the file: each release's notes give the SHA-256 of `newtpad.exe`. In PowerShell,
`Get-FileHash .\newtpad.exe` must print the same value, and so must the `sha256` line in
`newtpad.exe.sig`. Newtpad's own updater installs an update only when that file's Ed25519 signature
checks out. To check the signature yourself, build `tools\sign` from this repository and run
`newtpad-sign verify newtpad.exe newtpad.exe.sig`; the public key is in
`src/program/release_pubkey.txt`.

Know the limit of this check: the hash, the key and the file all come from this one GitHub account.
It finds a damaged or swapped file. It can't tell you that the account itself is trustworthy.

## How it's made

I'm Wyatt Guethlein. I decide what Newtpad does and use it as my Notepad every day. I don't write
the code: Claude, Anthropic's AI model, writes it, and Claude also drafted this README.

I review every change before I use it: I read Claude's report of what changed and I test the
result. I don't read every line. The code is checked by automated tests, by separate review passes
that Claude also runs, and by my daily use. The program itself has no AI features.

I work in a private repository. Its history and my working notes, including the instructions I give
Claude, are not published. This repository gets one commit per release.

## License

Versions before 1.0, including the current release, are under the Sustainable Use License:
you may use and change them for your own use, at home and at work, and pass them on only free of
charge, not for business purposes, and with the license and copyright notices kept.
[LICENSE.txt](LICENSE.txt) is the binding text.

Version 1.0 will be a paid program with a free evaluation, under its own license. A version you
already have keeps the license it came with.

The source code is public, but Newtpad isn't open source. I don't take pull requests. Issues are
welcome.

## Build from source

You need Windows, the [Odin](https://odin-lang.org) compiler and the MSVC build tools.

```
build.bat            debug build, with the headless test modes
build.bat release    the release build
```

`odin test src\base -collection:src=src` runs the unit tests.

## Report a security problem

See [SECURITY.md](SECURITY.md).
