#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$pc = ($args[$args.Count - 2] -split '@')[-1]
$command = [string]$args[$args.Count - 1]
$folder = "$env:UNISON_WORLD\pcs\$pc"
if ($command.Contains('"')) { throw "a double quote does not survive ssh: $command" }
if (-not (Test-Path $folder)) { throw "no such PC: $pc" }
for ($try = 0; ; $try++) {
    try { [IO.File]::AppendAllText("$env:UNISON_WORLD\log.txt", "$pc> $command`r`n"); break } catch { if ($try -ge 50) { throw }; Microsoft.PowerShell.Utility\Start-Sleep -Milliseconds 20 }
}
$env:UNISON_PC = $folder
$text = "`$ProgressPreference = 'SilentlyContinue'; . '$PSScriptRoot\far.ps1'`n" + $command.Replace('C:\work\', "$folder\work\").Replace('C:/work/', "$folder/work/")
$encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($text))
$ErrorActionPreference = 'Continue'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand $encoded
exit $LASTEXITCODE
