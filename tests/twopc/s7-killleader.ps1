$L = Use-Port 'S-leader'
$big = Find-IndexOf $L 'Big 20000'
[void](Invoke-Driver $L 'reverse' @("$big"))
[void](Invoke-Driver $L 'saveconfig' @())
Start-Sleep -Milliseconds 2600
Stop-RigHard $L
'leader killed 2.6 s after reversing Big 20000 (its scan waits 2 s after an edit)'
Start-Sleep -Seconds 15
"start again: $(Start-Port $L)"
[void](Open-UnisonPage $L)
"leader: $(Wait-Status $L 'Listening on port*' 60)"
Close-UnisonPage $L
Start-Sleep -Seconds 10
Show-Sig $L
"crash reports: $((Get-RigCrashReports $L).Count)"
