$L = Use-Port 'S-leader'
[void](Invoke-Driver $L 'console' @('clear'))
Set-Role $L 1 $null ''
Wait-Status $L 'Listening on port*' 30
Close-UnisonPage $L
Start-Sleep -Seconds 40
@(Get-ConsoleOf $L '*Unison*') | Where-Object { $_ -notlike '*playlist list*' -and $_ -notlike '*a step took*' -and $_ -notlike '*tracks for a follower*' -and $_ -notlike '*read for another*' } | Select-Object -Last 12
