# Security

## Report a problem

Please don't open a public issue for a security problem. Use GitHub's private report:
https://github.com/WGuethlein/Newtpad/security/advisories/new

Tell me the Newtpad version (Settings, then About), the Windows version, and the steps that show
the problem. I try to reply within a week.

A crash dump (`.dmp`) can hold text from your open files. Don't attach one to a public issue.

## What is in scope

The program `newtpad.exe`, its updater and its installer, the check of the update signature, and
the check of license keys.

## Supported versions

Only the newest release gets fixes. When a problem is fixed, I publish a GitHub security advisory
and credit the person who reported it, if they want that.

Newtpad checks for a new version at most once a day. An update is installed only after its Ed25519
signature checks out against the key compiled into the program.
