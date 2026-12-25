#requires -Version 5.1
param(
    [string[]]$Platforms = @('Win32', 'x64'),
    [switch]$Package,
    [switch]$SkipTests,
    [string[]]$Only = @(),
    [string]$TestFilter = '',
    [switch]$MemoryCheck
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'build'
$logs = Join-Path $build 'logs'
$sdk = Join-Path $root 'third_party\foobar2000-sdk'
$wtl = Join-Path $root 'third_party\wtl\Include'
$uiProps = Join-Path $root 'tools\msbuild\unison.sdk-ui.props'
$sdkDefine = '/D_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR'
$sizeLimit = 2MB
$Only = @($Only | ForEach-Object { $_ -split '[,+]' } | Where-Object { $_ })
$Platforms = @($Platforms | ForEach-Object { $_ -split '[,+]' } | Where-Object { $_ })
$ownBuild = $build
$ownOptions = @('/t:Rebuild')
$logSuffix = ''
if ($MemoryCheck) {
    if ($Package) { throw 'a build for the memory check is never packaged: leave out -Package or -MemoryCheck' }
    $Platforms = @('x64')
    if ($Only.Count -eq 0) { $Only = @('unison_core', 'unison_net', 'core_tests', 'net_tests') }
    $ownBuild = Join-Path $build 'memory'
    $ownOptions += @('/p:EnableASAN=true', '/p:WholeProgramOptimization=false')
    $logSuffix = '-memory'
}
$allowedImports = @(
    '^shared\.dll$', '^kernel32\.dll$', '^user32\.dll$', '^gdi32\.dll$', '^advapi32\.dll$', '^ole32\.dll$',
    '^oleaut32\.dll$', '^shell32\.dll$', '^shlwapi\.dll$', '^comctl32\.dll$', '^ws2_32\.dll$', '^bcrypt\.dll$',
    '^iphlpapi\.dll$', '^version\.dll$', '^dwmapi\.dll$', '^uxtheme\.dll$', '^gdiplus\.dll$', '^msimg32\.dll$', '^oleacc\.dll$', '^msvcp140\.dll$', '^vcruntime140\.dll$', '^vcruntime140_1\.dll$',
    '^api-ms-win-crt-[a-z0-9-]+\.dll$'
)

function Write-Step($text) {
    Write-Host ("==== {0} {1}" -f (Get-Date -Format 'HH:mm:ss'), $text)
}

function Find-VsTool($pattern) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path $vswhere)) { throw "vswhere.exe not found at $vswhere" }
    $found = & $vswhere -latest -products * -find $pattern | Select-Object -First 1
    if (-not $found) { throw "not found in Visual Studio: $pattern" }
    return $found
}

function Invoke-MSBuild($project, $platform, $logName, $extra) {
    $log = Join-Path $logs "$logName-$platform$logSuffix.log"
    $arguments = @($project, '/nologo', '/m', '/v:q', '/p:Configuration=Release', "/p:Platform=$platform", "/flp:logfile=$log;verbosity=normal;encoding=utf-8") + $extra
    & $script:msbuild @arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "msbuild failed for $logName ($platform), see $log" }
    $summary = Select-String -Path $log -Pattern '^\s*(\d+) Warning\(s\)' | Select-Object -Last 1
    if (-not $summary) { throw "no warning summary in $log" }
    return [int]$summary.Matches[0].Groups[1].Value
}

function Get-SdkStamp {
    $folders = @('pfc', 'foobar2000\SDK', 'foobar2000\foobar2000_component_client', 'foobar2000\shared', 'libPPUI', 'foobar2000\helpers')
    $text = New-Object System.Text.StringBuilder
    [void]$text.AppendLine($sdkDefine)
    $files = @()
    foreach ($folder in $folders) { $files += @(Get-ChildItem (Join-Path $sdk $folder) -File -Recurse) }
    $files += @(Get-ChildItem $wtl -File -Recurse)
    $files += @(Get-Item $uiProps)
    foreach ($file in ($files | Sort-Object FullName)) {
        [void]$text.AppendLine(('{0} {1}' -f (Get-FileHash $file.FullName -Algorithm SHA256).Hash, $file.FullName.Substring($root.Length)))
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes($text.ToString())
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '') } finally { $sha.Dispose() }
}

function Build-Sdk($platform, $stamp) {
    $out = Join-Path $build "sdk\$platform"
    $stampFile = Join-Path $out 'stamp.txt'
    $libs = @('pfc.lib', 'foobar2000_SDK.lib', 'foobar2000_component_client.lib', 'libPPUI.lib', 'foobar2000_sdk_helpers.lib')
    $present = @($libs | Where-Object { Test-Path (Join-Path $out $_) }).Count -eq $libs.Count
    if ($present -and (Test-Path $stampFile) -and ((Get-Content $stampFile -Raw).Trim() -eq $stamp)) {
        Write-Step "SDK libraries for $platform are current"
        return
    }
    if (Test-Path $stampFile) { Remove-Item $stampFile -Force }
    $projects = @(
        @{ name = 'pfc'; path = 'pfc\pfc.vcxproj' },
        @{ name = 'foobar2000_SDK'; path = 'foobar2000\SDK\foobar2000_SDK.vcxproj' },
        @{ name = 'foobar2000_component_client'; path = 'foobar2000\foobar2000_component_client\foobar2000_component_client.vcxproj' },
        @{ name = 'libPPUI'; path = 'libPPUI\libPPUI.vcxproj'; ui = $true },
        @{ name = 'foobar2000_sdk_helpers'; path = 'foobar2000\helpers\foobar2000_sdk_helpers.vcxproj'; ui = $true }
    )
    $env:CL = $sdkDefine
    try {
        foreach ($project in $projects) {
            Write-Step "SDK $($project.name) $platform"
            $int = Join-Path $build "obj\sdk\$($project.name)\$platform"
            $extra = @("/p:OutDir=$out/", "/p:IntDir=$int/", "/p:SolutionDir=$sdk/")
            if ($project.ContainsKey('ui')) { $extra += @("/p:ForceImportAfterCppTargets=$uiProps", "/p:UnisonWtlDir=$wtl\") }
            $warnings = Invoke-MSBuild (Join-Path $sdk $project.path) $platform "sdk-$($project.name)" $extra
            $script:report += "sdk $($project.name) $platform warnings $warnings"
        }
    } finally {
        Remove-Item Env:\CL -ErrorAction SilentlyContinue
    }
    Set-Content -Path $stampFile -Value $stamp -Encoding ascii
}

function Build-Own($platform) {
    $projects = @(
        @{ name = 'unison_core'; path = 'src\core\unison_core.vcxproj' },
        @{ name = 'unison_net'; path = 'src\net\unison_net.vcxproj' },
        @{ name = 'core_tests'; path = 'tests\core_tests\core_tests.vcxproj' },
        @{ name = 'net_tests'; path = 'tests\net_tests\net_tests.vcxproj' },
        @{ name = 'foo_unison'; path = 'src\host\foo_unison.vcxproj' },
        @{ name = 'foo_unison_testdriver'; path = 'tests\testdriver\foo_unison_testdriver.vcxproj' },
        @{ name = 'unison_client'; path = 'tests\client\unison_client.vcxproj' }
    )
    foreach ($project in $projects) {
        if ($Only.Count -gt 0 -and $Only -notcontains $project.name) { continue }
        Write-Step "$($project.name) $platform"
        $warnings = Invoke-MSBuild (Join-Path $root $project.path) $platform $project.name (@("/p:UnisonBuildDir=$ownBuild/") + $ownOptions)
        $script:report += "$($project.name) $platform warnings $warnings"
        if ($warnings -ne 0) { throw "$($project.name) ($platform) built with $warnings warning(s)" }
    }
}

function Test-Binary($platform) {
    $dll = Join-Path $build "bin\$platform\foo_unison.dll"
    $size = (Get-Item $dll).Length
    $script:report += "foo_unison.dll $platform size $size"
    if ($size -gt $sizeLimit) { throw "foo_unison.dll ($platform) is $size bytes, over the limit of $sizeLimit" }
    $dependents = & $script:dumpbin /nologo /dependents $dll
    if ($LASTEXITCODE -ne 0) { throw "dumpbin /dependents failed for $dll" }
    $imports = @($dependents | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Za-z0-9_.-]+\.dll$' })
    if ($imports.Count -eq 0) { throw "no imports read from $dll" }
    foreach ($import in $imports) {
        $known = @($allowedImports | Where-Object { $import -match $_ }).Count -gt 0
        if (-not $known) { throw "foo_unison.dll ($platform) imports $import, which is not on the allowed list" }
    }
    $script:report += "foo_unison.dll $platform imports $($imports -join ', ')"
    $exportLines = & $script:dumpbin /nologo /exports $dll
    if ($LASTEXITCODE -ne 0) { throw "dumpbin /exports failed for $dll" }
    $exports = @($exportLines | ForEach-Object { if ($_ -match '^\s+\d+\s+[0-9A-Fa-f]+\s+[0-9A-Fa-f]+\s+(\S+)') { $Matches[1] } })
    if (($exports -join ',') -ne 'foobar2000_get_interface') { throw "foo_unison.dll ($platform) exports '$($exports -join ',')', expected only foobar2000_get_interface" }
    $script:report += "foo_unison.dll $platform exports $($exports -join ', ')"
}

function Invoke-Tests($platform, $name) {
    if ($Only.Count -gt 0 -and $Only -notcontains $name) { return }
    $exe = Join-Path $ownBuild "bin\$platform\$name.exe"
    $log = Join-Path $logs "$name-$platform$logSuffix.txt"
    Write-Step "$name $platform"
    $started = Get-Date
    & cmd.exe /d /c """$exe"" $TestFilter > ""$log"" 2>&1"
    $code = $LASTEXITCODE
    $output = @(Get-Content $log -Encoding UTF8)
    $output | Where-Object { $_ -notmatch '^ok ' } | Out-Host
    $reports = @($output | Where-Object { $_ -match 'ERROR: AddressSanitizer' }).Count
    if ($code -ne 0 -or $reports -gt 0) {
        $problem = "$name failed for $platform (exit $code$(if ($MemoryCheck) { ", $reports report(s) of the memory checker" })), see $log"
        if (-not $MemoryCheck) { throw $problem }
        $script:problems += $problem
    }
    $last = $output | Where-Object { $_ -match '^\d+ tests, ' } | Select-Object -Last 1
    if (-not $last) { $last = $output | Select-Object -Last 1 }
    $script:report += "$name $platform $last" + (' in {0:N0} s' -f ((Get-Date) - $started).TotalSeconds)
}

function Get-VersionText {
    $header = Get-Content (Join-Path $root 'src\host\version.h') -Raw
    $parts = foreach ($name in 'MAJOR', 'MINOR', 'PATCH') {
        if ($header -notmatch "#define UNISON_VERSION_$name (\d+)") { throw "UNISON_VERSION_$name not found in version.h" }
        $Matches[1]
    }
    return $parts -join '.'
}

function New-Package {
    foreach ($platform in 'Win32', 'x64') {
        if ($Platforms -notcontains $platform) { throw 'packaging needs both Win32 and x64' }
    }
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $folder = Join-Path $build 'package'
    if (Test-Path $folder) { Remove-Item $folder -Recurse -Force }
    New-Item -ItemType Directory -Force $folder | Out-Null
    $file = Join-Path $folder 'foo_unison.fb2k-component'
    $entries = [ordered]@{
        'foo_unison.dll' = Join-Path $build 'bin\Win32\foo_unison.dll'
        'x64/foo_unison.dll' = Join-Path $build 'bin\x64\foo_unison.dll'
    }
    $zip = [IO.Compression.ZipFile]::Open($file, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $entries.Keys) {
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $entries[$name], $name, [IO.Compression.CompressionLevel]::Optimal)
        }
    } finally {
        $zip.Dispose()
    }
    $check = [IO.Compression.ZipFile]::OpenRead($file)
    try {
        $names = @($check.Entries | ForEach-Object { $_.FullName })
        if (($names -join '|') -ne (@($entries.Keys) -join '|')) { throw "package entries are '$($names -join '|')'" }
        $sha = [Security.Cryptography.SHA256]::Create()
        try {
            foreach ($entry in $check.Entries) {
                $stream = $entry.Open()
                try { $packed = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '') } finally { $stream.Dispose() }
                $source = (Get-FileHash $entries[$entry.FullName] -Algorithm SHA256).Hash
                if ($packed -ne $source) { throw "package entry $($entry.FullName) does not match its source file" }
            }
        } finally {
            $sha.Dispose()
        }
    } finally {
        $check.Dispose()
    }
    foreach ($platform in 'Win32', 'x64') {
        $pdbFolder = Join-Path $folder "pdb\$platform"
        New-Item -ItemType Directory -Force $pdbFolder | Out-Null
        Copy-Item (Join-Path $build "bin\$platform\foo_unison.pdb") $pdbFolder
    }
    $version = Get-VersionText
    $lines = @("foo_unison $version", "package sha256 $((Get-FileHash $file -Algorithm SHA256).Hash) size $((Get-Item $file).Length)")
    foreach ($name in $entries.Keys) {
        $lines += "$name sha256 $((Get-FileHash $entries[$name] -Algorithm SHA256).Hash) size $((Get-Item $entries[$name]).Length)"
    }
    $treeId = Join-Path $root 'tree-id.txt'
    if (Test-Path $treeId) { $lines += "tree $((Get-Content $treeId -Raw).Trim())" }
    Set-Content -Path (Join-Path $folder 'manifest.txt') -Value $lines -Encoding utf8
    $script:report += "package $file version $version"
}

$report = @()
$problems = @()
try {
    New-Item -ItemType Directory -Force $logs | Out-Null
    $msbuild = Find-VsTool 'MSBuild\**\Bin\MSBuild.exe'
    $dumpbin = Find-VsTool 'VC\Tools\MSVC\**\bin\Hostx64\x64\dumpbin.exe'
    Write-Step "msbuild $msbuild"
    if ($MemoryCheck) {
        $env:PATH = "$(Split-Path -Parent $dumpbin);$env:PATH"
        $env:UNISON_SLOWER = '8'
        $env:ASAN_OPTIONS = 'continue_on_error=1'
    } else {
        $stamp = Get-SdkStamp
    }
    foreach ($platform in $Platforms) {
        if (-not $MemoryCheck) { Build-Sdk $platform $stamp }
        Build-Own $platform
        if ($Only.Count -eq 0 -or $Only -contains 'foo_unison') { Test-Binary $platform }
        if (-not $SkipTests) {
            Invoke-Tests $platform 'core_tests'
            Invoke-Tests $platform 'net_tests'
        }
    }
    if ($problems.Count -gt 0) { throw ($problems -join '; ') }
    if ($Package) { New-Package }
    Set-Content -Path (Join-Path $build 'report.txt') -Value $report -Encoding utf8
    Write-Step 'build finished'
    $report | ForEach-Object { Write-Host $_ }
    exit 0
} catch {
    Write-Host "BUILD FAILED: $($_.Exception.Message)"
    Write-Host $_.ScriptStackTrace
    $report | ForEach-Object { Write-Host $_ }
    exit 1
}
