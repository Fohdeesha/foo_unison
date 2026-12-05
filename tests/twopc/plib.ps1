$mirrorGuid = '9B526E5C-C5B7-4FE6-B2E7-C4DDFC882998'
$mainGuid = '647A018B-05AA-4232-A7B3-6BD03BBD55EB'
$verboseGuid = '7DF7D1C7-817A-48C9-A46E-56A21FCE0A0B'
$idReturn = 1113
$idTags = 1114
$idSyncNow = 1115
$work = 'C:\work\foo_unison-twopc'
$res = Join-Path $work 'results'
$port = Join-Path $work 'port'
$idRole = 1101
$idName = 1102
$idPort = 1103
$idKey = 1104
$idStatus = 1106
$idMain = 1109
$idAddress = 1112
if (-not (Get-Variable ports -Scope Global -ErrorAction SilentlyContinue)) { $global:ports = @{} }

function Wait-Until {
    param([scriptblock]$Condition, [double]$TimeoutSeconds = 15)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds) {
        if (& $Condition) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Get-PackageDll([string]$package, [string]$platform, [string]$into) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($package)
    try {
        $wanted = if ($platform -eq 'x64') { 'x64/foo_unison.dll' } else { 'foo_unison.dll' }
        $entry = $zip.Entries | Where-Object { $_.FullName -eq $wanted } | Select-Object -First 1
        if (-not $entry) { throw "no $wanted in $package" }
        New-Item -ItemType Directory -Force $into | Out-Null
        $target = Join-Path $into 'foo_unison.dll'
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $true)
        return $target
    } finally {
        $zip.Dispose()
    }
}

function New-Port([string]$name, [string]$installer, [string]$platform, [string]$package = (Join-Path $work 'bin\foo_unison.fb2k-component')) {
    $r = New-Rig -Root $port -Name $name -Installer (Join-Path $work "bin\$installer") -Platform $platform
    $dll = Get-PackageDll $package $platform (Join-Path $work "unpacked\$name")
    Add-RigComponent $r $dll
    Copy-Item (Join-Path $work "bin\foo_unison_testdriver-$platform.dll") (Join-Path $r.Dir 'components\foo_unison_testdriver.dll') -Force
    $global:ports[$name] = $r
    return $r
}

function Use-Port([string]$name) { return $global:ports[$name] }

function Find-Port([string]$name, [string]$platform) {
    $dir = Join-Path $port $name
    $r = [pscustomobject]@{ Name = $name; Dir = $dir; Exe = Join-Path $dir 'foobar2000.exe'; Profile = Join-Path $dir 'profile'; Driver = Join-Path $dir 'profile\unison-testdriver'; Platform = $platform; Process = $null; Counter = 500000 }
    $p = @(Get-Process foobar2000 -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $r.Exe -and -not $_.HasExited }) | Select-Object -First 1
    if ($p) { $r.Process = $p; $null = $p.Handle }
    $global:ports[$name] = $r
    return "$name attached: $(if ($p) { "process $($p.Id)" } else { 'not running' })"
}

function Start-Port($r) {
    $ms = Start-Rig $r 90
    if ($ms -lt 0) { return "$($r.Name) did not start" }
    $null = $r.Process.Handle
    [void](Close-RigFirstRunDialog $r)
    return "$($r.Name) started in $ms ms, process $($r.Process.Id)"
}

function Stop-Port($r) {
    $s = Stop-Rig $r 60
    return "$($r.Name) closed: clean $($s.Clean), exit $($s.ExitCode), $($s.Milliseconds) ms"
}

function Read-Lists([string[]]$lines) {
    $lists = New-Object System.Collections.Generic.List[object]
    $current = $null
    foreach ($line in $lines) {
        if ($line.StartsWith("P`t")) {
            $parts = $line -split "`t"
            $current = [pscustomobject]@{ Index = [int]$parts[1]; Name = $parts[2]; Count = [int]$parts[3]; Flags = $parts[4]; Mirror = $false; Shared = $false; Entries = New-Object System.Collections.Generic.List[string] }
            $lists.Add($current)
        } elseif ($line.StartsWith("X`t") -and $current) {
            $parts = $line -split "`t"
            if ($parts[1] -eq $mirrorGuid) { $current.Mirror = $true }
            if ($parts[1] -eq $mainGuid) { $current.Shared = $true }
        } elseif ($line.StartsWith("E`t") -and $current) {
            $current.Entries.Add($line)
        }
    }
    return , $lists.ToArray()
}

function Get-ListsOf($r) {
    $lines = Invoke-Driver $r 'dump' @($mirrorGuid, $mainGuid) 300
    return , (Read-Lists $lines)
}

function Get-Hash($list) {
    if ($null -eq $list) { return 'none' }
    $sha = [Security.Cryptography.SHA256]::Create()
    $bytes = [Text.Encoding]::UTF8.GetBytes(($list.Entries -join "`n"))
    return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').Substring(0, 16)
}

function Save-ListsOf($r, [string]$label) {
    $lines = Invoke-Driver $r 'dump' @($mirrorGuid, $mainGuid) 300
    [IO.File]::WriteAllLines((Join-Path $res "$($r.Name)-$label.txt"), [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    $lists = Read-Lists $lines
    $entries = 0
    foreach ($l in $lists) { $entries += $l.Count }
    "saved $($r.Name)-$label : $($lists.Count) playlists, $entries entries, $(@($lists | Where-Object { $_.Mirror }).Count) mirrors, $(@($lists | Where-Object { $_.Shared }).Count) shared"
}

function Get-Signature($r, [switch]$MirrorsOnly, [switch]$SharedOnly) {
    $lists = Get-ListsOf $r
    $lines = foreach ($l in ($lists | ForEach-Object { $_ })) {
        if ($MirrorsOnly -and -not $l.Mirror) { continue }
        if ($SharedOnly -and -not $l.Shared) { continue }
        "$($l.Name)`t$($l.Count)`t$(Get-Hash $l)"
    }
    return , @($lines | Sort-Object)
}

function Get-StatusOf($r) { return Get-PageText $r $idStatus }

function Set-Role($r, [int]$role, $address = $null, $key = $null, $name = $null) {
    [void](Invoke-Driver $r 'stall' @('start'))
    $opened = Open-UnisonPage $r
    if (-not $opened) { return "page did not open in $($r.Name)" }
    if ($null -ne $name) { [void](Set-PageText $r $idName $name) }
    if ($null -ne $key) { [void](Set-PageText $r $idKey $key) }
    [void](Set-PageChoice $r $idRole $role)
    if ($null -ne $address) {
        Start-Sleep -Milliseconds 300
        [void](Set-PageTyped $r $idAddress $address)
    }
    $applied = Push-RigApply $r
    Start-Sleep -Milliseconds 500
    $status = Get-StatusOf $r
    return "role $role applied in $($r.Name): $applied; status: $status"
}

function Wait-Status($r, [string]$like, [double]$timeout = 120) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $text = ''
    while ($watch.Elapsed.TotalSeconds -lt $timeout) {
        $text = Get-StatusOf $r
        if ($text -like $like) { return ("{0:N1} s: {1}" -f $watch.Elapsed.TotalSeconds, $text) }
        Start-Sleep -Milliseconds 300
    }
    return "NOT SEEN in $timeout s; status: $text"
}

function Get-ConsoleOf($r, [string]$like = '*') {
    $lines = Invoke-Driver $r 'console' @()
    return , @($lines | Where-Object { $_ -like $like })
}

function Get-UnisonComponent($r) {
    $lines = Invoke-Driver $r 'components'
    return (@($lines | Where-Object { $_ -like 'foo_unison*' }) -join ' / ') -replace "`t", ' '
}

function Get-LocalCopies($r) {
    $rows = Get-Brief $r
    return @($rows | ForEach-Object { $_ } | Where-Object { $_.Name -like '*(local*' }).Count
}

function Get-CpuMs($r) {
    $r.Process.Refresh()
    return [int]$r.Process.TotalProcessorTime.TotalMilliseconds
}

function Get-BackupFolders($r) {
    $b = Join-Path $r.Profile 'unison-backups'
    if (-not (Test-Path $b)) { return , @() }
    return , @(Get-ChildItem $b -Directory | Sort-Object Name | ForEach-Object { "$($_.Name): $(@(Get-ChildItem $_.FullName -File).Count) files" })
}

function Get-Brief($r) {
    $lines = Invoke-Driver $r 'list' @()
    return , @($lines | Where-Object { $_.StartsWith("P`t") } | ForEach-Object { $p = $_ -split "`t"; [pscustomobject]@{ Index = [int]$p[1]; Name = $p[2]; Count = [int]$p[3]; Flags = $p[4] } })
}

function Find-IndexOf($r, [string]$name, [switch]$Mirror) {
    if (-not $Mirror) {
        foreach ($l in ((Get-Brief $r) | ForEach-Object { $_ })) { if ($l.Name -ceq $name) { return $l.Index } }
        return -1
    }
    foreach ($l in ((Get-ListsOf $r) | ForEach-Object { $_ })) {
        if ($l.Name -ceq $name -and $l.Mirror) { return $l.Index }
    }
    return -1
}

function Add-Fake($r, [int]$index, [int]$count, [string]$stem) {
    $file = Join-Path $work "lists\$($r.Name)-$stem.txt"
    New-Item -ItemType Directory -Force (Split-Path -Parent $file) | Out-Null
    $lines = for ($i = 0; $i -lt $count; $i++) { "Z:\Unison test\$stem\$('{0:D6}' -f $i) $stem.flac" }
    [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    return (Invoke-Driver $r 'additemsfile' @("$index", 'end', $file) 120)
}

function Get-SigHash([string[]]$lines) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $bytes = [Text.Encoding]::UTF8.GetBytes(($lines -join "`n"))
    return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').Substring(0, 16)
}

function Show-Sig($r, [switch]$Mirrors) {
    $lines = if ($Mirrors) { Get-Signature $r -MirrorsOnly } else { Get-Signature $r -SharedOnly }
    $file = Join-Path $res "$($r.Name)-sig-$(Get-Date -Format HHmmss).txt"
    [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object Text.UTF8Encoding $false))
    return "SIG $($r.Name) $(if ($Mirrors) { 'mirrors' } else { 'shared' }) $($lines.Count) $(Get-SigHash $lines) ($file)"
}

function Wait-Synced($r, [double]$timeout = 300, [double]$stable = 12) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $timeline = @()
    $last = ''
    $since = 0
    while ($watch.Elapsed.TotalSeconds -lt $timeout) {
        $s = Get-StatusOf $r
        if ($s -ne $last) { $timeline += ('{0,6:N1} s  {1}' -f $watch.Elapsed.TotalSeconds, $s); $last = $s; $since = $watch.Elapsed.TotalSeconds }
        if ($s -like 'Connected to*' -and ($watch.Elapsed.TotalSeconds - $since) -ge $stable) { break }
        Start-Sleep -Milliseconds 200
    }
    return , $timeline
}

function Compare-Leader($leader, $follower) {
    $a = Get-Signature $leader -SharedOnly
    $b = Get-Signature $follower -MirrorsOnly
    $missing = @($a | Where-Object { $b -notcontains $_ })
    $extra = @($b | Where-Object { $a -notcontains $_ })
    return "leader $($leader.Name) shares $($a.Count), $($follower.Name) mirrors $($b.Count); not exact on the follower: $($missing.Count); mirrors not on the leader: $($extra.Count)$(if ($missing.Count) { ' first: ' + ($missing | Select-Object -First 3) -join ' | ' })"
}
