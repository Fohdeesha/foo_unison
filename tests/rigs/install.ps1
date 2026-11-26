#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

function Wait-Until {
    param([scriptblock]$Condition, [int]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

try {
    $cache = Join-Path $root 'cache'
    $rigRoot = Join-Path $root 'rigs'
    $bin = Join-Path $root 'build\bin'
    $package = Join-Path $root 'build\package\foo_unison.fb2k-component'

    $header = Get-Content (Join-Path $root 'src\host\version.h') -Raw
    $parts = foreach ($name in 'MAJOR', 'MINOR', 'PATCH') {
        if ($header -notmatch "#define UNISON_VERSION_$name (\d+)") { throw "UNISON_VERSION_$name not found" }
        $Matches[1]
    }
    $expected = "foo_unison`tUnison`t$($parts -join '.')"

    $rigs = @(
        @{ name = 'install-1.6.20-x86'; installer = 'foobar2000_v1.6.20.exe'; platform = 'Win32'; folder = 'user-components'; other = 'x64' },
        @{ name = 'install-2.26.3-x86'; installer = 'foobar2000_v2.26.3.exe'; platform = 'Win32'; folder = 'user-components'; other = 'x64' },
        @{ name = 'install-2.26.3-x64'; installer = 'foobar2000-x64_v2.26.3.exe'; platform = 'x64'; folder = 'user-components-x64'; other = '' }
    )

    foreach ($definition in $rigs) {
        Write-Rig "---- $($definition.name)"
        $rig = New-Rig -Root $rigRoot -Name $definition.name -Installer (Join-Path $cache $definition.installer) -Platform $definition.platform
        Add-RigComponent $rig (Join-Path $bin "$($definition.platform)\foo_unison_testdriver.dll")
        $started = Start-Rig $rig
        Assert-Rig ($started -ge 0) "started ($started ms)"
        Start-Sleep -Seconds 2
        Write-RigWindows $rig 'after first start'
        if (Invoke-RigButton $rig 'Quick Appearance Setup' 'OK') { Write-Rig '  closed Quick Appearance Setup'; Start-Sleep -Seconds 1 }
        $firstId = $rig.Process.Id

        Start-Process $rig.Exe -ArgumentList '/addcomponent', "`"$package`"" -WorkingDirectory $rig.Dir
        $asked = Wait-Until { (Get-RigDialogTitles $rig) -contains 'foobar2000 Component Installer' }
        Assert-Rig $asked 'foobar2000 asks whether to install the package'
        Write-RigWindows $rig 'install question'
        Save-RigScreenshot (Join-Path $Out "$($definition.name)-1-question.png")
        Assert-Rig (Invoke-RigButton $rig 'foobar2000 Component Installer' 'Yes') 'answered Yes'

        $applied = Wait-Until { Invoke-RigButton $rig 'Preferences: Components' 'Apply' }
        Assert-Rig $applied 'the Components page offers Apply, pressed'
        Start-Sleep -Milliseconds 300
        Save-RigScreenshot (Join-Path $Out "$($definition.name)-2-after-apply.png")
        $prompted = Wait-Until { @((Get-RigDialogTitles $rig) | Where-Object { $_ -ne 'Preferences: Components' }).Count -gt 0 } 10
        Write-RigWindows $rig 'after Apply'
        if ($prompted) {
            $title = @((Get-RigDialogTitles $rig) | Where-Object { $_ -ne 'Preferences: Components' })[0]
            $pressed = (Invoke-RigButton $rig $title 'OK') -or (Invoke-RigButton $rig $title 'Yes')
            Assert-Rig $pressed "restart prompt '$title' confirmed"
        } else {
            Write-Rig '  no prompt followed Apply'
        }

        $ready = Join-Path $rig.Driver 'ready'
        $restarted = Wait-Until {
            if (-not (Test-Path $ready)) { return $false }
            $text = ''
            try { $text = [IO.File]::ReadAllText($ready).Trim() } catch { return $false }
            return ($text -ne '' -and $text -ne "$firstId")
        } 40
        Assert-Rig $restarted 'foobar2000 restarted by itself'
        if (-not $restarted) {
            Save-RigScreenshot (Join-Path $Out "$($definition.name)-stuck.png")
            Write-RigWindows $rig 'stuck'
            Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $rig.Exe } | Stop-Process -Force
            continue
        }
        $rig.Process = Get-Process -Id ([int][IO.File]::ReadAllText($ready).Trim())
        $null = $rig.Process.Handle
        Start-Sleep -Seconds 1

        $components = Invoke-Driver $rig 'components'
        Assert-Rig ($components -contains $expected) 'after the restart foobar2000 lists the component with its name and version'
        $installed = Join-Path $rig.Profile "$($definition.folder)\foo_unison\foo_unison.dll"
        Assert-Rig (Test-Path $installed) "installed at profile\$($definition.folder)\foo_unison\foo_unison.dll"
        if (Test-Path $installed) {
            $built = Join-Path $bin "$($definition.platform)\foo_unison.dll"
            Assert-Rig ((Get-FileHash $installed).Hash -eq (Get-FileHash $built).Hash) 'the installed DLL is the one built for this architecture'
        }
        Get-ChildItem (Join-Path $rig.Profile $definition.folder) -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { Write-Rig "    installed file: $($_.FullName.Substring($rig.Profile.Length + 1)) ($($_.Length) bytes)" }
        Save-RigScreenshot (Join-Path $Out "$($definition.name)-3-restarted.png")
        Write-RigWindows $rig 'after restart'

        $stopped = Stop-Rig $rig
        Assert-Rig $stopped.Clean "closed with exit code $($stopped.ExitCode)"
        $crashes = Get-RigCrashReports $rig
        Assert-Rig ($crashes.Count -eq 0) "no crash report in the profile ($($crashes.Count))"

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
