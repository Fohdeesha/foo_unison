$L = Use-Port 'S-leader'
[void](Invoke-Driver $L 'console' @('clear'))
$big = Find-IndexOf $L 'Big 20000'
$cpu = Get-CpuMs $L
[void](Invoke-Driver $L 'additems' @("$big", 'end', "0`tZ:\Unison test\big\one more.flac"))
Start-Sleep -Seconds 25
"leader processor time for one edit and its sends: $((Get-CpuMs $L) - $cpu) ms"
$lines = @(Get-ConsoleOf $L '*')
"fresh reads for followers: $(@($lines | Where-Object { $_ -like '*read a playlist of * tracks for a follower*' }).Count)"
"reads shared with another follower: $(@($lines | Where-Object { $_ -like '*as it was read for another follower*' }).Count)"
$lines | Where-Object { $_ -like '*Unison*' } | Select-Object -Last 14
Show-Sig $L
