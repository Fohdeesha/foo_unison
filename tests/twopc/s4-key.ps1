$L = Use-Port 'S-leader'
[void](Invoke-Driver $L 'console' @('clear'))
Set-Role $L 1 $null 'unison-key-1'
Wait-Status $L 'Listening on port*' 30
Close-UnisonPage $L
Start-Sleep -Seconds 20
@(Get-ConsoleOf $L '*Unison*') | Where-Object { $_ -notlike '*playlist list*' -and $_ -notlike '*a step took*' } | Select-Object -Last 12
