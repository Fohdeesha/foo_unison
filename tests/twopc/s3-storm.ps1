$L = Use-Port 'S-leader'
$random = New-Object System.Random 4711
$names = @()
for ($i = 1; $i -le 5; $i++) {
    $index = [int](Invoke-Driver $L 'create' @("Storm $i"))[0]
    [void](Add-Fake $L $index 200 "storm$i")
    $names += "Storm $i"
}
$watch = [Diagnostics.Stopwatch]::StartNew()
$done = @{}
$serial = 0
while ($watch.Elapsed.TotalSeconds -lt 60) {
    $name = $names[$random.Next($names.Count)]
    $brief = Get-Brief $L
    $row = @($brief | ForEach-Object { $_ } | Where-Object { $_.Name -ceq $name }) | Select-Object -First 1
    if (-not $row) { continue }
    $index = $row.Index
    $count = $row.Count
    $kind = $random.Next(7)
    try {
        switch ($kind) {
            0 { $serial++; [void](Invoke-Driver $L 'additems' @("$index", "$($random.Next($count + 1))", "0`tZ:\Unison test\storm\added $serial.flac")); $what = 'add' }
            1 { if ($count -gt 2) { [void](Invoke-Driver $L 'removeitems' @("$index", "$($random.Next($count - 1))", '1')) }; $what = 'remove' }
            2 { if ($count -gt 2) { [void](Invoke-Driver $L 'moveitem' @("$index", "$($random.Next($count))", "$($random.Next($count))")) }; $what = 'move' }
            3 { [void](Invoke-Driver $L 'reverse' @("$index")); $what = 'reverse' }
            4 { $new = "$name x"; if ($name.Length -gt 12) { $new = $name.Substring(0, 7) }; [void](Invoke-Driver $L 'rename' @("$index", $new)); $names = @($names | ForEach-Object { if ($_ -ceq $name) { $new } else { $_ } }); $what = 'rename' }
            5 { $total = $brief.Count; [void](Invoke-Driver $L 'moveplaylist' @("$index", "$($random.Next($total))")); $what = 'move playlist' }
            6 { $serial++; [void](Invoke-Driver $L 'additems' @("$index", 'end', "0`tZ:\Unison test\storm\end $serial.flac", "0`tZ:\Unison test\storm\end $serial b.flac")); $what = 'add two' }
        }
        $done[$what] = 1 + [int]$done[$what]
    } catch {
        $done['refused'] = 1 + [int]$done['refused']
    }
    Start-Sleep -Milliseconds ($random.Next(50, 400))
}
"edits in 60 s: $(($done.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Value)" }) -join ', ')"
"storm names now: $($names -join ' | ')"
Start-Sleep -Seconds 20
Show-Sig $L
