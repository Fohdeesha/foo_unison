#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$port = 48361
$scroll = 26

function Get-Clash($rig, [string]$name) {
    $row = @((Get-WindowRows $rig $titleDecisions $idClashList) | Where-Object { $_.Name -ceq $name })
    if ($row.Count -eq 0) { return $null }
    return $row[0]
}

function Assert-Button($rig, [string]$expected) {
    [void](Wait-RigUntil { "$(Get-PageText $rig $idDecisions)".Replace('&', '') -ceq $expected } 5)
    $text = "$(Get-PageText $rig $idDecisions)".Replace('&', '')
    Assert-Rig ($text -ceq $expected) "$($rig.Name): the button on the page reads '$expected' ('$text')"
}

function Get-Chosen($rig, [int]$list) {
    return ,@((Get-WindowRows $rig $titleDecisions $list) | Where-Object { ([int]$_.State -band 2) -ne 0 } | ForEach-Object { $_.Name })
}

function Assert-ListFocused($rig, [string]$title, [int]$list, [string]$what) {
    $window = [RigWindows]::FindWindow([uint32]$rig.Process.Id, $title)
    $front = [RigScreen]::Front($window)
    $focused = [RigScreen]::FocusedControl($window)
    Assert-Rig ($focused -eq $list) "$($rig.Name): the list has the focus when $what opens (control $focused, in front: $front)"
}

try {
    $leader = New-Instance 'waiting-leader-2.26.3-x64' '2.26.3-x64'
    $followers = @((New-Instance 'waiting-follower-1.6.20' '1.6.20'), (New-Instance 'waiting-follower-2.26.3-x86' '2.26.3-x86'))
    [void](Add-Playlist $leader 'Differs' (Tracks 'Differs' 1, 2, 3, 4, 5))
    [void](Add-Playlist $leader 'Order' (Tracks 'Order' 1, 2, 3, 4))
    foreach ($n in 1..$scroll) { [void](Add-Playlist $leader ('Scroll {0:D2}' -f $n) (Tracks "Scroll $n" (1..3))) }
    foreach ($follower in $followers) {
        [void](Add-Playlist $follower 'Differs' (@(Tracks 'Differs' 1, 2, 3, 4) + @((Mine 'a'), (Mine 'b'))))
        [void](Add-Playlist $follower 'Order' (Tracks 'Order' 2, 1, 3, 4))
        foreach ($n in 1..$scroll) { [void](Add-Playlist $follower ('Scroll {0:D2}' -f $n) @(Mine "scroll $n")) }
        [void](Add-Playlist $follower "Comes $($follower.Name)" @(Mine 'comes'))
        [void](Add-Playlist $follower 'Late' @(Mine 'late'))
        $follower.Own = Get-Lists $follower
    }
    Set-Leader $leader $port
    foreach ($follower in $followers) { Set-Follower $follower $port }

    $waiting = $scroll + 2
    foreach ($follower in $followers) {
        $label = $follower.Name
        $process = [uint32]$follower.Process.Id
        Write-Rig "---- $label, what differs"
        Assert-Rig (Wait-RigUntil { (Read-Status $follower) -like ($say.Waiting -f $waiting) } 20) "${label}: the page says that $waiting decisions wait"
        Assert-Rig (Open-UnisonPage $follower) "${label}: the page opens"
        Assert-Button $follower "Decisions ($waiting)"
        [void](Push-AskingButton $follower $titlePage $idDecisions)
        if (Wait-RigUntil { Test-WindowOpen $follower $titleDecisions } 10) { [void][RigScreen]::Front([RigWindows]::FindWindow($process, $titleDecisions)) }
        $script:comparing = $false
        $told = Wait-RigUntil {
            $rows = Get-WindowRows $follower $titleDecisions $idClashList
            if (@($rows | Where-Object { $_.Description -like $say.Comparing }).Count) { $script:comparing = $true }
            return ($rows.Count -eq $waiting -and @($rows | Where-Object { $_.Description -like $say.Comparing }).Count -eq 0)
        } 40
        Assert-Rig (Close-UnisonPage $follower) "${label}: the page closes"
        Save-RigWindowShot $follower $titleDecisions (Join-Path $Out "$label-decisions.png")
        Note "${label}: a row that is not compared yet was $(if ($script:comparing) { 'seen' } else { 'not seen, the rig may be slower than the component' })"
        Assert-Rig $told "${label}: then every one of the $waiting rows says what differs"
        $differs = Get-Clash $follower 'Differs'
        Assert-Rig ($differs -and $differs.Description -like ($say.Differs -f 2, 1)) "${label}: 'Differs' has 2 only here and 1 only on the leader ($(if ($differs) { $differs.Description }))"
        Assert-Rig ($differs -and $differs.Description -match 'Tracks here: 6\b' -and $differs.Description -match 'On the leader: 5\b') "${label}: with 6 tracks here and 5 on the leader"
        $order = Get-Clash $follower 'Order'
        Assert-Rig ($order -and $order.Description -like $say.DiffersOrder) "${label}: 'Order' has the same tracks in another order ($(if ($order) { $order.Description }))"

        Write-Rig "---- $label, a double click, the window's size, and what is chosen while playlists arrive"
        $window = [RigWindows]::FindWindow($process, $titleDecisions)
        [RigScreen]::Place($window, 90, 60, 760, 640)
        Start-Sleep -Milliseconds 400
        [void][RigScreen]::Front($window)
        $order = Get-Clash $follower 'Order'
        $refused = if ($order) { [RigScreen]::DoubleClick($window, $order.Left + 30, $order.Top + [int]($order.Height / 2)) } else { 'no such row' }
        $active = Wait-RigUntil { @((Get-Heads $follower) | Where-Object { $_.Flags -match 'a' -and $_.Name -ceq 'Order' }).Count -eq 1 } 5
        Assert-Rig $active "${label}: a double click on 'Order' made my playlist of that name the active one ($refused)"
        $list = [RigWindows]::FindControl($process, $titleDecisions, $idClashList)
        $names = Get-ListNames $follower $titleDecisions $idClashList
        $place = [array]::IndexOf([string[]]$names, 'Scroll 20')
        [void](Select-ListItem $follower $titleDecisions $idClashList $place)
        [RigScreen]::ShowRow($list, $names.Count - 1)
        Start-Sleep -Milliseconds 300
        $top = [RigScreen]::TopRow($list)
        Assert-Rig ($top -gt 0 -and (Get-Chosen $follower $idClashList) -ccontains 'Scroll 20') "${label}: 'Scroll 20' chosen and the list scrolled to row $top"
        foreach ($n in 1..4) { [void](Add-Playlist $leader "$label new $n" (Tracks "New $n" (1..3))); Start-Sleep -Milliseconds 400 }
        Assert-List $follower "$label new 4" (Tracks 'New 4' (1..3)) 'four more playlists arrived meanwhile'
        $chosen = Get-Chosen $follower $idClashList
        Assert-Rig ($chosen.Count -eq 1 -and $chosen[0] -ceq 'Scroll 20' -and [RigScreen]::TopRow($list) -eq $top) "${label}: 'Scroll 20' is still the one chosen, at the same place in the list ($($chosen -join ', '), row $([RigScreen]::TopRow($list)))"
        $goes = 'Scroll {0:D2}' -f (4 + [array]::IndexOf($followers, $follower))
        [void](Invoke-Driver $leader 'remove' @("$(Find-Index $leader $goes)"))
        [void](Add-Playlist $leader "Comes $label" (Tracks 'Comes' (1..3)))
        $changed = Wait-RigUntil { $now = Get-ListNames $follower $titleDecisions $idClashList; $now -cnotcontains $goes -and $now -ccontains "Comes $label" } 20
        Assert-Rig $changed "${label}: '$goes' has gone from the list and 'Comes $label' has come"
        $chosen = Get-Chosen $follower $idClashList
        Assert-Rig ($chosen.Count -eq 1 -and $chosen[0] -ceq 'Scroll 20') "${label}: 'Scroll 20' is still the one chosen, although the rows have moved ($($chosen -join ', '))"
        $size = [RigScreen]::Bounds($window) -join ','
        Assert-Rig (Close-Decisions $follower) "${label}: the window closes"
        Open-Decisions $follower
        Assert-ListFocused $follower $titleDecisions $idClashList 'Decisions'
        $again = [RigScreen]::Bounds([RigWindows]::FindWindow($process, $titleDecisions)) -join ','
        Assert-Rig ($again -eq $size) "${label}: opened again it has the place and size it had ($size, $again)"

        Write-Rig "---- $label, two at once, and all"
        [void](Wait-RigUntil { (Get-Clashes $follower) -eq $waiting } 10)
        $names = [string[]](Get-ListNames $follower $titleDecisions $idClashList)
        $both = (Select-ListItem $follower $titleDecisions $idClashList ([array]::IndexOf($names, 'Scroll 01'))) -and (Select-ListItem $follower $titleDecisions $idClashList ([array]::IndexOf($names, 'Scroll 02')) -More)
        Assert-Rig ($both -and (Get-Chosen $follower $idClashList).Count -eq 2) "${label}: two rows chosen ($((Get-Chosen $follower $idClashList) -join ', '))"
        foreach ($case in @(@{ Id = $idSkip; Text = $say.AskSkip -f 2; What = 'Do not mirror it here, for two' }, @{ Id = $idKeepAll; Text = $say.AskKeep -f $waiting; What = 'Keep all mine' }, @{ Id = $idReplaceAll; Text = $say.AskReplace -f $waiting; What = 'Replace all mine' }, @{ Id = $idSkipAll; Text = $say.AskSkip -f $waiting; What = 'Mirror none of them' })) {
            Assert-Rig (Push-AskingButton $follower $titleDecisions $case.Id) "${label}: $($case.What) pressed"
            $asked = Read-Question $follower 'No'
            Assert-Rig ($asked -like $case.Text) "${label}: $($case.What) asks first and says how many: '$asked'"
            Start-Sleep -Seconds 1
            Assert-Rig ((Get-Clashes $follower) -eq $waiting) "${label}: answered No, nothing is decided ($(Get-Clashes $follower) wait)"
        }
        Assert-NoCopies $follower 'nothing was changed by the questions'
        Assert-Rig ((Get-Chosen $follower $idClashList).Count -eq 2) "${label}: the two rows are still chosen"
        [void](Push-AskingButton $follower $titleDecisions $idSkip)
        [void](Read-Question $follower 'Yes')
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq $waiting - 2 -and (Get-Skipped $follower) -eq 2 } 10) "${label}: answered Yes, both are out ($(Get-Clashes $follower) wait, $(Get-Skipped $follower) not mirrored)"
        $left = Get-SkippedNames $follower
        Assert-Rig ($left -ccontains 'Scroll 01' -and $left -ccontains 'Scroll 02') "${label}: the two that were chosen ($($left -join ', '))"
        [void](Push-AskingButton $follower $titleDecisions $idSkipAll)
        $asked = Read-Question $follower 'Yes'
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 0 -and (Get-Skipped $follower) -eq $waiting } 10) "${label}: Mirror none of them, answered Yes: none waits, all $waiting are out"
        Assert-NoCopies $follower 'my playlists are as they were'
        Assert-Rig (Close-Decisions $follower) "${label}: the window closes"
        $waiting--
    }

    Write-Rig '---- Replace mine answered while the leader is closed, then Apply and a restart before it is back'
    [void](Add-Playlist $leader 'Late' (Tracks 'Late' (1..3)))
    foreach ($follower in $followers) {
        Open-Decisions $follower
        Assert-Rig (Wait-RigUntil { (Get-ListNames $follower $titleDecisions $idClashList) -ccontains 'Late' } 15) "$($follower.Name): 'Late' waits for a decision"
    }
    Assert-Rig (Stop-Rig $leader).Clean 'the leader closes cleanly'
    foreach ($follower in $followers) {
        Assert-Rig (Wait-RigUntil { Push-AnswerFor $follower $idClashList 'Late' $idReplace } 5) "$($follower.Name): Replace mine answered for 'Late' without the leader"
        Assert-Rig (Wait-RigUntil { (Get-Clashes $follower) -eq 0 } 5) "$($follower.Name): it does not wait any more"
        Assert-Rig (Open-UnisonPage $follower) "$($follower.Name): the page opens"
        Assert-Button $follower 'Decisions'
        [void](Push-AskingButton $follower $titlePage $idRestore)
        Assert-Rig (Wait-RigUntil { Test-WindowOpen $follower $titleRestore } 8) "$($follower.Name): the window for restoring opens"
        Assert-ListFocused $follower $titleRestore $idBackupList 'Restore backup'
        [void](Invoke-RigButton $follower $titleRestore 'Close')
        Assert-Rig (Wait-RigUntil { -not (Test-WindowOpen $follower $titleRestore) } 5) "$($follower.Name): the window for restoring closes"
        Assert-Rig ((Get-Status $follower) -like ($say.AnswersWait -f '1 answer of yours is')) "$($follower.Name): the page says that an answer waits: '$(Get-Status $follower)'"
        Assert-Rig ((Set-PageTyped $follower $idName "again $($follower.Name)") -and (Push-RigApply $follower)) "$($follower.Name): Apply pressed"
        Start-Sleep -Seconds 2
        Assert-Rig (Test-WindowOpen $follower $titleDecisions) "$($follower.Name): the decisions window is still open after Apply"
        Assert-Rig (Close-Decisions $follower) "$($follower.Name): the window closes"
        Assert-Rig (Close-UnisonPage $follower) "$($follower.Name): the page closes"
        Assert-Rig (Stop-Rig $follower).Clean "$($follower.Name) closes cleanly"
        Assert-Rig ((Start-Rig $follower) -ge 0) "$($follower.Name) started again"
    }
    Assert-Rig ((Start-Rig $leader) -ge 0) 'the leader started again'
    foreach ($follower in $followers) {
        Assert-List $follower 'Late' (Tracks 'Late' (1..3)) 'the answer is carried out once the leader is back' 60
        Assert-Rig ((Read-Status $follower) -notlike $say.WaitingAny) "$($follower.Name): and nothing is asked again: '$(Read-Status $follower)'"
        $saved = @((Find-Backups $follower $reason.TakingOver) | ForEach-Object { $_.Files } | Where-Object { $_.Name -ceq 'Late' -and $_.Count -eq 1 })
        Assert-Rig ($saved.Count -eq 1) "$($follower.Name): mine was saved to a backup first"
    }
    Close-Rigs (@($leader) + $followers)
} catch {
    Assert-Rig $false "waiting stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'waiting-stopped.png')
} finally {
    Complete-RigRun $Out
}
