. "$PSScriptRoot\common.ps1"
Assert-HingeFocus

# Collect profile text while scrolling through the full profile.
# Stop after 3 consecutive unchanged layout captures, or after 20 upward swipes.
$all = [System.Collections.Generic.List[string]]::new()
$seen = @{}
$statsRead = $false
$previousSignature = $null
$stableCount = 0
$maxSwipes = 20
$maxStableCaptures = 3

function Get-ProfileLayoutSignature {
    param([object[]]$Nodes)

    $signatureParts = foreach ($node in $Nodes) {
        $label = [string]$node.Label
        $bounds = [string]$node.Bounds
        if ($label -and $label.Trim() -and $bounds) {
            if ($label -notmatch '^(Discover|Likes You|Matches|More|Profile Hub|Standouts|Like photo|Like prompt|Skip .+|Save .+)$') {
                "$label $bounds"
            }
        }
    }
    return (@($signatureParts | Sort-Object) -join "`n")
}

# PASS 1: Read from top toward bottom.
for ($step = 0; $step -le $maxSwipes; $step++) {
    $nodes = Get-UiNodes
    foreach ($line in @(Format-UiNodes $nodes)) {
        if ($line -and -not $seen.ContainsKey($line)) {
            $seen[$line] = $true
            $all.Add($line)
        }
    }

    # Read any horizontally hidden profile statistics once.
    if (-not $statsRead) {
        $ageNode = $nodes | Where-Object { $_.Label -match '^Age$' } | Select-Object -First 1
        if ($ageNode -and $ageNode.Bounds -match '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
            $y = [int](($matches[2] + $matches[4]) / 2)
            Invoke-Adb shell input swipe 600 $y 100 $y 700 | Out-Null
            Start-Sleep -Milliseconds 900
            $sideNodes = Get-UiNodes
            foreach ($line in @(Format-UiNodes $sideNodes)) {
                if ($line -and -not $seen.ContainsKey($line)) {
                    $seen[$line] = $true
                    $all.Add($line)
                }
            }
            Invoke-Adb shell input swipe 100 $y 600 $y 700 | Out-Null
            Start-Sleep -Milliseconds 700
            $statsRead = $true
        }
    }

    $signature = Get-ProfileLayoutSignature -Nodes $nodes
    if ($null -ne $previousSignature -and $signature -eq $previousSignature) { $stableCount++ }
    else { $stableCount = 0 }
    $previousSignature = $signature

    Write-Host ("Read pass | Capture {0}/{1} | unchanged captures: {2}/{3}" -f ($step + 1), ($maxSwipes + 1), $stableCount, $maxStableCaptures)

    if ($stableCount -ge $maxStableCaptures) {
        Write-Host 'Read pass: layout unchanged for 3 captures; stopping scroll.'
        break
    }
    if ($step -ge $maxSwipes) {
        Write-Host 'Read pass: reached the 20-swipe safety limit; stopping.'
        break
    }

    Invoke-Adb shell input swipe 600 1500 600 700 1000 | Out-Null
    Start-Sleep -Milliseconds 700
}

Write-Host "`n===== PROFILE DETAILS COLLECTED ====="
$all | ForEach-Object { $_ -replace '^\[[^\]]+\]\s*\|\s*','' } | Where-Object { $_ } | Select-Object -Unique

# PASS 2: Return to top; stop after 3 consecutive unchanged layouts.
Write-Host "`n===== RETURN-TO-TOP PASS ====="
$previousSignature = $null
$stableCount = 0

for ($step = 0; $step -le $maxSwipes; $step++) {
    $nodes = Get-UiNodes
    $signature = Get-ProfileLayoutSignature -Nodes $nodes

    if ($null -ne $previousSignature -and $signature -eq $previousSignature) { $stableCount++ }
    else { $stableCount = 0 }
    $previousSignature = $signature

    Write-Host ("Return pass | Capture {0}/{1} | unchanged captures: {2}/{3}" -f ($step + 1), ($maxSwipes + 1), $stableCount, $maxStableCaptures)

    if ($stableCount -ge $maxStableCaptures) {
        Write-Host 'Return pass: layout unchanged for 3 captures; assuming profile is at the top.'
        break
    }
    if ($step -ge $maxSwipes) {
        Write-Host 'Return pass: reached the 20-swipe safety limit; top may not have been reached.'
        break
    }

    Invoke-Adb shell input swipe 600 700 600 1500 1000 | Out-Null
    Start-Sleep -Milliseconds 700
}
