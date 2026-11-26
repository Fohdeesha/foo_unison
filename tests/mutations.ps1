#requires -Version 5.1
param(
    [string]$Platform = 'x64',
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $root 'tools\build.ps1'
$tab = "`t"
$suites = @{
    net = @{ only = 'unison_net+net_tests'; program = 'net_tests' }
    core = @{ only = 'unison_core+core_tests'; program = 'core_tests' }
}

$cases = @(
    @{
        suite = 'net'
        name = 'results are handed to the main thread after stop'
        file = 'src\net\reactor.cpp'
        find = "$tab$tab${tab}if (alive->load()) task();"
        replace = "$tab$tab${tab}task();"
        filter = 'reactor_hands_nothing_to_the_main_thread_after_stop'
    },
    @{
        suite = 'net'
        name = 'a replaced timer runs for the hand-over of the old one'
        file = 'src\net\reactor.cpp'
        find = 'if (found == m_timers.end() || found->second.first != generation) return;'
        replace = 'if (found == m_timers.end() || generation == 0) return;'
        filter = 'reactor_timer_cancelled_after_it_was_handed_over_does_not_run'
    },
    @{
        suite = 'net'
        name = 'commands given while the thread is stopped run at the next start'
        file = 'src\net\reactor.cpp'
        find = "$tab${tab}if (!m_accepting) return;"
        replace = ''
        filter = 'net_thread_may_stop_before_the_objects_that_use_it'
    },
    @{
        suite = 'net'
        name = 'events of an older connection attempt are delivered'
        file = 'src\net\client.cpp'
        find = 'if (alive->load() && current->load() == attempt) task();'
        replace = 'if (alive->load()) task();'
        filter = 'net_only_the_newest_connection_of_a_follower_reports'
    },
    @{
        suite = 'net'
        name = 'the follower limit is decided when a connection opens, not at its greeting'
        file = 'src\net\server.cpp'
        find = 'if (!peer.session->accepted()) peer.session->set_room(followers() < m_config.most_followers);'
        replace = ''
        filter = 'net_connections_opened_before_the_main_filled_up_are_refused_at_the_greeting'
    },
    @{
        suite = 'net'
        name = 'discovery answers without a rate limit'
        file = 'src\net\server.cpp'
        find = 'if (++m_answers > kAnswersPerSecond) continue;'
        replace = ''
        filter = 'net_discovery_ignores_junk_and_answers_at_a_limited_rate'
    },
    @{
        suite = 'net'
        name = 'a destroyed server still reports events'
        file = 'src\net\server.cpp'
        find = "$tab$tab${tab}if (alive->load()) task();"
        replace = "$tab$tab${tab}task();"
        filter = 'net_survives_random_followers_restarts_and_abuse'
    },
    @{
        suite = 'net'
        name = 'a second request while one is in flight is dropped'
        file = 'src\net\client.cpp'
        find = 'if (!queued && m_wanted.size() < kMaxManifestEntries) m_wanted.push_back(playlist);'
        replace = 'if (!queued && m_wanted.empty() && !m_session->busy()) m_wanted.push_back(playlist);'
        filter = 'net_fetches_playlists_of_every_size_intact'
    },
    @{
        suite = 'core'
        name = 'a main PC waits forever for a follower that stopped reading'
        file = 'src\core\session.cpp'
        find = 'm_state == State::serving && !m_output.empty() && elapsed(now_ms, m_drain_mark) >= m_timings.stall_ms'
        replace = 'm_state == State::serving && m_output.empty() && elapsed(now_ms, m_drain_mark) >= m_timings.stall_ms'
        filter = 'session_main_gives_up_on_a_follower_that_stops_reading'
    },
    @{
        suite = 'core'
        name = 'a main PC that filled up still welcomes at the greeting'
        file = 'src\core\session.h'
        find = 'void set_room(bool has_room) { m_room = has_room; }'
        replace = 'void set_room(bool) {}'
        filter = 'session_a_main_that_filled_up_after_the_connection_opened_refuses_at_the_greeting'
    },
    @{
        suite = 'core'
        name = 'mirrors are not kept when the main PC gives its playlists new ids'
        file = 'src\core\follower_engine.cpp'
        find = 'if (const auto orphan = find_orphan(entry)) {'
        replace = 'if (const auto orphan = find_candidate(std::string(), 1000000)) {'
        filter = 'follower_a_main_that_lost_its_ids_keeps_every_mirror'
    },
    @{
        suite = 'core'
        name = 'a mirror deleted here comes back when the main PC gives it a new id'
        file = 'src\core\follower_engine.cpp'
        find = 'if (item.name != entry.name || listed(item.id)) continue;'
        replace = 'if (item.name != entry.name || !listed(item.id)) continue;'
        filter = 'follower_a_mirror_deleted_here_stays_gone_when_the_main_loses_its_ids'
    }
)

$results = @()
foreach ($case in $cases) {
    if ($Only -and $case.suite -ne $Only) { continue }
    $suite = $suites[$case.suite]
    $log = Join-Path $root "build\logs\$($suite.program)-$Platform.txt"
    $path = Join-Path $root $case.file
    $original = [IO.File]::ReadAllText($path)
    $first = $original.IndexOf($case.find)
    if ($first -lt 0 -or $original.IndexOf($case.find, $first + 1) -ge 0) {
        $line = "NOT RUN        $($case.name): the text to change is not there exactly once in $($case.file)"
        Write-Host $line
        $results += $line
        continue
    }
    $outcome = 'NOT RUN      '
    try {
        [IO.File]::WriteAllText($path, $original.Remove($first, $case.find.Length).Insert($first, $case.replace))
        if (Test-Path $log) { Remove-Item $log -Force }
        $output = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $build -Platforms $Platform -Only $suite.only -TestFilter $case.filter)
        $code = $LASTEXITCODE
        if (-not (Test-Path $log)) {
            $outcome = 'DID NOT BUILD'
            $output | Select-Object -Last 15 | ForEach-Object { Write-Host "    $_" }
        } elseif ($code -ne 0) {
            $outcome = 'CAUGHT       '
            Get-Content $log | Where-Object { $_ -match 'FAILED|FAIL ' } | Select-Object -First 3 | ForEach-Object { Write-Host "    $_" }
        } else {
            $outcome = 'MISSED       '
        }
    } finally {
        [IO.File]::WriteAllText($path, $original)
    }
    $line = "$outcome  $($case.name)  [$($case.filter)]"
    Write-Host $line
    $results += $line
}

Write-Host '==== mutation results'
$results | ForEach-Object { Write-Host $_ }
$missed = @($results | Where-Object { $_ -notmatch '^CAUGHT' }).Count
$restore = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $build -Platforms $Platform -Only 'unison_core+unison_net+core_tests+net_tests' -SkipTests)
if ($LASTEXITCODE -ne 0) { Write-Host 'the unchanged sources did not build again'; $restore | Select-Object -Last 10 | Out-Host; exit 2 }
if ($missed -gt 0) { exit 1 }
exit 0
