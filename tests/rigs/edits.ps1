#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Out
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

Import-Module (Join-Path $PSScriptRoot 'Rig.psm1') -Force
Start-RigRun $Out

$sets = @(
    @{ Leader = '1.6.20'; Followers = @('2.26.3-x64', '2.26.3-x86'); Port = 48311 },
    @{ Leader = '2.26.3-x64'; Followers = @('1.6.20'); Port = 48312 }
)

function Get-ById($rig, [string]$id) {
    return ,@((Get-Lists $rig) | Where-Object { $_.Mirror -and $_.Tag.IndexOf($id, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
}

function Assert-ById($rig, [string]$id, [string]$name, [string[]]$expected, [string]$what) {
    $script:found = @()
    $same = Wait-RigUntil {
        $script:found = Get-ById $rig $id
        $script:found.Count -eq 1 -and $script:found[0].Name -ceq $name -and (Test-Same $script:found[0] $expected 'mirror')
    } 20
    Assert-Rig $same "$($rig.Name): $what ($(@($script:found | ForEach-Object { "$($_.Name): $(Seen $_)" }) -join '; '))"
}

function Get-NewId($rig, [int]$index, [string]$old, [string]$what) {
    $script:newId = ''
    $given = Wait-RigUntil { $script:newId = (Get-Heads $rig)[$index].LeaderId; $script:newId -ne '' -and $script:newId -ne $old } 20
    Assert-Rig $given "leader: $what has an id of its own ($($script:newId))"
    return $script:newId
}

try {
    foreach ($set in $sets) {
        $port = $set.Port
        Write-Rig "---- a leader on $($set.Leader)"
        $leader = New-Instance "edits-leader-$($set.Leader)" $set.Leader
        $followers = @($set.Followers | ForEach-Object { New-Instance "edits-follower-$_" $_ })
        [void](Add-Playlist $leader 'Rock' (Tracks 'Rock' (1..4)))
        [void](Add-Playlist $leader 'Sorted' (Tracks 'Sorted' 3, 1, 4, 2))
        foreach ($name in 'Reversed', 'Cleared', 'Copied', 'Free') { [void](Add-Playlist $leader $name (Tracks $name (1..4))) }
        foreach ($follower in $followers) {
            [void](Add-Playlist $follower 'Mine' @((Mine 'one'), (Mine 'two')))
            $follower.Own = Get-Lists $follower
        }
        Set-Leader $leader $port
        foreach ($follower in $followers) {
            Set-Follower $follower $port
            Assert-Rig (Wait-RigUntil { (Get-MirrorDifference $leader $follower) -eq '' } 30) "$($follower.Name): every playlist of the leader arrived$(Show-Difference (Get-MirrorDifference $leader $follower))"
        }

        Write-Rig '---- the leader duplicates a shared playlist, once under a new name and once under the same name'
        $rock = Get-List $leader 'Rock'
        Assert-Rig ($rock.LeaderId -ne '') "leader: Rock has an id ($($rock.LeaderId))"
        foreach ($follower in $followers) { Assert-ById $follower $rock.LeaderId 'Rock' (Tracks 'Rock' (1..4)) 'the mirror of Rock carries that id' }
        $copyAt = [int]((Invoke-Driver $leader 'duplicate' @("$($rock.Index)", 'Rock (copy)'))[0] -split "`t")[0]
        $copyId = Get-NewId $leader $copyAt $rock.LeaderId 'the duplicate Rock (copy)'
        $twinAt = [int]((Invoke-Driver $leader 'duplicate' @("$($rock.Index)", 'Rock'))[0] -split "`t")[0]
        $twinId = Get-NewId $leader $twinAt $rock.LeaderId 'the duplicate Rock of the same name'
        Assert-Rig ($copyId -ne $twinId) 'leader: the two duplicates have different ids'
        Assert-Rig ((Get-Heads $leader)[$rock.Index].LeaderId -ceq $rock.LeaderId) 'leader: the original kept its id'
        foreach ($follower in $followers) {
            Assert-ById $follower $copyId 'Rock (copy)' (Tracks 'Rock' (1..4)) 'Rock (copy) is a mirror of its own'
            Assert-ById $follower $twinId 'Rock' (Tracks 'Rock' (1..4)) 'the second Rock is a mirror of its own'
            Assert-ById $follower $rock.LeaderId 'Rock' (Tracks 'Rock' (1..4)) 'the first Rock is still the mirror of the original'
        }

        Write-Rig '---- each of the three goes its own way'
        Add-Items $leader $rock.Index (Tracks 'Rock' 5)
        Add-Items $leader $copyAt (Tracks 'Rock' 6)
        [void](Invoke-Driver $leader 'removeitems' @("$twinAt", '0', '1'))
        foreach ($follower in $followers) {
            Assert-ById $follower $rock.LeaderId 'Rock' (Tracks 'Rock' 1, 2, 3, 4, 5) 'the original takes the track added to it'
            Assert-ById $follower $copyId 'Rock (copy)' (Tracks 'Rock' 1, 2, 3, 4, 6) 'the copy takes the track added to it'
            Assert-ById $follower $twinId 'Rock' (Tracks 'Rock' 2, 3, 4) 'the one of the same name loses the track removed from it'
        }
        [void](Invoke-Driver $leader 'remove' @("$copyAt"))
        foreach ($follower in $followers) {
            Assert-Rig (Wait-RigUntil { (Get-ById $follower $copyId).Count -eq 0 } 20) "$($follower.Name): the copy deleted on the leader goes"
            Assert-ById $follower $rock.LeaderId 'Rock' (Tracks 'Rock' 1, 2, 3, 4, 5) 'the original stays'
            Assert-ById $follower $twinId 'Rock' (Tracks 'Rock' 2, 3, 4) 'the one of the same name stays'
            Assert-NoCopies $follower 'nothing was copied'
        }

        Write-Rig '---- the followers sort, reverse and clear a mirror with the options as they come'
        foreach ($follower in $followers) {
            [void](Invoke-Driver $follower 'sort' @("$(Find-Index $follower 'Sorted')", '%path%'))
            [void](Invoke-Driver $follower 'reverse' @("$(Find-Index $follower 'Reversed')"))
            [void](Invoke-Driver $follower 'clear' @("$(Find-Index $follower 'Cleared')"))
        }
        foreach ($follower in $followers) {
            Assert-Stays $follower 'Sorted' (Tracks 'Sorted' 1, 2, 3, 4) 'the sorted mirror stays sorted'
            Assert-Stays $follower 'Reversed' (Tracks 'Reversed' 4, 3, 2, 1) 'the reversed mirror stays reversed' 1
            Assert-Stays $follower 'Cleared' @() 'the cleared mirror stays empty' 1
            Assert-NoCopies $follower 'the edits were kept in the mirrors'
            $panel = Open-Panel $follower
            Test-Column $follower.Name 'after the edits' $panel @{ Sorted = $sync.Edited; Reversed = $sync.Edited; Cleared = $sync.Edited; Free = $sync.Synced }
            Close-Panel $follower
        }

        Write-Rig '---- later changes of the leader still arrive in them'
        foreach ($name in 'Sorted', 'Reversed', 'Cleared') { Add-Items $leader (Find-Index $leader $name) (Tracks $name 5) }
        foreach ($follower in $followers) {
            Assert-List $follower 'Sorted' (Tracks 'Sorted' 1, 2, 5, 3, 4) 'the track added after 2 on the leader comes after 2 in the sorted mirror'
            Assert-List $follower 'Reversed' (Tracks 'Reversed' 4, 5, 3, 2, 1) 'the track added after 4 on the leader comes after 4 in the reversed mirror'
            Assert-List $follower 'Cleared' (Tracks 'Cleared' 5) 'the cleared mirror takes the new track only'
        }
        foreach ($name in 'Sorted', 'Reversed') { [void](Invoke-Driver $leader 'removeitems' @("$(Find-Index $leader $name)", '1', '1')) }
        foreach ($follower in $followers) {
            Assert-List $follower 'Sorted' (Tracks 'Sorted' 2, 5, 3, 4) 'a track the leader removes leaves the sorted mirror'
            Assert-List $follower 'Reversed' (Tracks 'Reversed' 4, 5, 3, 1) 'a track the leader removes leaves the reversed mirror'
            Assert-Stays $follower 'Cleared' (Tracks 'Cleared' 5) 'the tracks cleared here stay out' 3
            Assert-NoCopies $follower 'still no copy'
        }

        Write-Rig '---- the first track copied to the end, then the first one removed'
        foreach ($follower in $followers) { Add-Items $follower (Find-Index $follower 'Copied') (Tracks 'Copied' 1) }
        foreach ($follower in $followers) { Assert-Stays $follower 'Copied' (Tracks 'Copied' 1, 2, 3, 4, 1) 'the track is there twice' 3 }
        foreach ($follower in $followers) { [void](Invoke-Driver $follower 'removeitems' @("$(Find-Index $follower 'Copied')", '0', '1')) }
        foreach ($follower in $followers) {
            Assert-Stays $follower 'Copied' (Tracks 'Copied' 2, 3, 4, 1) 'the one left stays where it was put' 3
            $panel = Open-Panel $follower
            Test-Column $follower.Name 'after the copy' $panel @{ Copied = $sync.Edited }
            Close-Panel $follower
        }
        Add-Items $leader (Find-Index $leader 'Copied') (Tracks 'Copied' 5)
        foreach ($follower in $followers) {
            Assert-List $follower 'Copied' (Tracks 'Copied' 2, 3, 4, 1, 5) 'it stays there when the leader adds a track'
            Assert-NoCopies $follower 'and there is no copy'
        }
        Close-Rigs (@($leader) + $followers)
    }
} catch {
    Assert-Rig $false "edits stopped: $($_.Exception.Message) at $($_.InvocationInfo.ScriptLineNumber)"
    Save-RigScreenshot (Join-Path $Out 'edits-stopped.png')
} finally {
    Complete-RigRun $Out
}
