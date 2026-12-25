#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

try {
    $header = Get-Content (Join-Path $root 'src\host\version.h') -Raw
    $parts = foreach ($name in 'MAJOR', 'MINOR', 'PATCH') {
        if ($header -notmatch "#define UNISON_VERSION_$name (\d+)") { throw "UNISON_VERSION_$name not found" }
        $Matches[1]
    }
    $expected = "foo_unison`tUnison`t$($parts -join '.')"

    foreach ($build in $builds.Keys) {
        Write-Rig "---- install-$build"
        $platform = $builds[$build].Platform
        $folder = if ($platform -eq 'x64') { 'user-components-x64' } else { 'user-components' }
        $rig = New-Instance "install-$build" $build -Plain
        if (-not (Install-UnisonPackage $rig $rig.Name)) {
            Stop-RigHard $rig
            continue
        }

        $components = Invoke-Driver $rig 'components'
        Assert-Rig ($components -contains $expected) 'after the restart foobar2000 lists the component with its name and version'
        $installed = Join-Path $rig.Profile "$folder\foo_unison\foo_unison.dll"
        Assert-Rig (Test-Path $installed) "installed at profile\$folder\foo_unison\foo_unison.dll"
        if (Test-Path $installed) {
            $built = Join-Path $bin "$platform\foo_unison.dll"
            Assert-Rig ((Get-FileHash $installed).Hash -eq (Get-FileHash $built).Hash) 'the installed DLL is the one built for this architecture'
        }
        Get-ChildItem (Join-Path $rig.Profile $folder) -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { Write-Rig "    installed file: $($_.FullName.Substring($rig.Profile.Length + 1)) ($($_.Length) bytes)" }
        Save-RigScreenshot (Join-Path $Out "$($rig.Name)-3-restarted.png")
        Write-RigWindows $rig 'after restart'

        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
        Assert-NoCrash $rig

        $again = Start-Rig $rig
        Assert-Rig ($again -ge 0) "second start after install ($again ms)"
        if ($again -ge 0) {
            $components = Invoke-Driver $rig 'components'
            Assert-Rig ($components -contains $expected) 'still listed after another start'
            $stopped = Stop-Rig $rig
            Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
        }
    }
} catch {
    Assert-Rig $false "scenario stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
} finally {
    Complete-RigRun $Out
}
