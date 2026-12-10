```batch
@echo off
REM Build script
setlocal EnableDelayedExpansion
set "TARGET=%~dp0build"
:: another comment
if not exist "%TARGET%" mkdir "%TARGET%"
for %%f in (*.txt) do (
    echo Copying %%f to !TARGET!
    copy /Y "%%f" "%TARGET%\" > nul
)
:done
goto :eof
```
