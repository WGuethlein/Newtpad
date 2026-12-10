```powershell
# Deploy the build
param(
    [string]$Target = "C:\deploy",
    [switch]$Force
)

<# block
   comment #>
function Copy-Build {
    param([int]$Retries = 3)
    $files = Get-ChildItem -Path $Target -Filter *.exe
    foreach ($f in $files) {
        if ($f.Length -gt 1MB -and $Force) {
            Write-Host "Copying $($f.Name)`n" -ForegroundColor Green
        }
    }
    return $true
}
$env:PATH += ";$Target"
Copy-Build -Retries 5 | Out-Null
```
