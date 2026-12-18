param(
    [int]$MaxScrolls = 20,
    [int]$UnchangedLimit = 3
)

. "$PSScriptRoot\common.ps1"
Assert-HingeFocus

$ErrorActionPreference = 'Stop'
$profileLines = [System.Collections.Generic.List[string]]::new()
$seenProfileLines = @{}
$mapRows = @()
$savedKeys = @{}
$pendingKeys = @{}
$statsRead = $false

function Get-ProfileMapXml {
    $focus = (Invoke-Adb shell dumpsys window) -join "`n"
    if ($focus -notmatch '(?m)^\s*mCurrentFocus=.*\bco\.hinge\.app/') {
        throw 'Hinge is no longer in focus. Stopping scan.'
    }
    Invoke-Adb shell rm -f /sdcard/datingpro_scan_ui.xml | Out-Null
    $dump = Invoke-Adb shell uiautomator dump /sdcard/datingpro_scan_ui.xml 2>&1
    if (($dump -join ' ') -notmatch 'dumped to') {
        throw "UI hierarchy dump failed: $($dump -join ' ')"
    }
    $raw = (Invoke-Adb shell cat /sdcard/datingpro_scan_ui.xml) -join "`n"
    if ([string]::IsNullOrWhiteSpace($raw)) { throw 'UI hierarchy is empty. Stopping.' }
    try { [xml]$doc = $raw } catch { throw 'Could not parse UI hierarchy. Stopping.' }
    if ($raw -match '(?i)too many people are waiting for your reply|sign in to continue|verify your account|payment required') {
        throw 'Hinge requires your attention. Stopping scan.'
    }
    $profileControl = $doc.SelectSingleNode('//node[@package="co.hinge.app" and (@content-desc="Like photo" or @content-desc="Like prompt" or starts-with(@content-desc,"Skip ") or starts-with(@content-desc,"Prompt:"))]')
    if (-not $profileControl) {
        throw 'Current hierarchy does not contain an identifiable Hinge profile. Stopping scan.'
    }
    return $doc
}

function Get-NodeValue([System.Xml.XmlNode]$Node, [string]$Name) {
    return [System.Net.WebUtility]::HtmlDecode($Node.GetAttribute($Name))
}

function Get-ProfileLines([xml]$Doc) {
    $lines = @()
    foreach ($node in $Doc.SelectNodes('//node')) {
        $text = Get-NodeValue $node 'text'
        $desc = Get-NodeValue $node 'content-desc'
        $label = if ($text) { $text } else { $desc }
        $bounds = Get-NodeValue $node 'bounds'
        if ($label -or $bounds) {
            if ($label) { $lines += ('{0} | {1}' -f $bounds,$label) }
        }
    }
    return $lines
}

function Get-LayoutSignature([xml]$Doc) {
    $parts = @()
    foreach ($node in $Doc.SelectNodes('//node')) {
        $desc = Get-NodeValue $node 'content-desc'
        $text = Get-NodeValue $node 'text'
        $bounds = Get-NodeValue $node 'bounds'
        if ($desc -match 'Prompt:|Like prompt|.*photo$' -or $text) {
            $parts += "$text|$desc|$bounds"
        }
    }
    return ($parts -join "`n")
}

function Get-PromptsAtPosition([xml]$Doc) {
    $results = @()
    foreach ($node in $Doc.SelectNodes('//node[contains(@content-desc,"Prompt:")]')) {
        $desc = Get-NodeValue $node 'content-desc'
        $bounds = Get-NodeValue $node 'bounds'
        $pairs = [regex]::Matches(
            $desc,
            'Prompt:\s*(.*?)\.\s*Answer:\s*(.*?)(?=\s*Prompt:|$)',
            [System.Text.RegularExpressions.RegexOptions]::Singleline
        )
        $promptText = ''
        $answerText = ''
        if ($pairs.Count -eq 1) {
            $promptText = $pairs[0].Groups[1].Value.Trim()
            $answerText = $pairs[0].Groups[2].Value.Trim()
        }

        $button = $null
        $container = $node.ParentNode
        while ($container -and $container.Name -eq 'node') {
            $promptNodes = @($container.SelectNodes('.//node[contains(@content-desc,"Prompt:")]'))
            $buttons = @($container.SelectNodes('.//node[@class="android.widget.Button" and @enabled="true" and @content-desc="Like prompt"]'))
            $containsNode = $false
            foreach ($candidate in $promptNodes) {
                if ([object]::ReferenceEquals($candidate,$node)) { $containsNode = $true; break }
            }
            if ($containsNode -and $promptNodes.Count -eq 1 -and $buttons.Count -eq 1 -and
                (Get-NodeValue $container 'bounds') -eq $bounds) {
                $button = $buttons[0]
                break
            }
            $container = $container.ParentNode
        }

        $results += [pscustomobject]@{
            PromptDescription=$desc; Prompt=$promptText; Answer=$answerText
            PairCount=$pairs.Count; PromptBounds=$bounds
            LikeButtonBounds=$(if ($button) { Get-NodeValue $button 'bounds' } else { '' })
        }
    }
    return ,$results
}

function Get-BoundsCenter([string]$Bounds) {
    if ($Bounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') { return $null }
    $left=[int]$Matches[1]; $top=[int]$Matches[2]
    $right=[int]$Matches[3]; $bottom=[int]$Matches[4]
    return [pscustomobject]@{ X=[int](($left+$right)/2); Y=[int](($top+$bottom)/2) }
}

Write-Host 'DATINGPRO COMBINED PROFILE SCAN - READ ONLY' -ForegroundColor Cyan
Write-Host 'One downward scan collects profile details and prompt/button mappings; one upward pass returns to top.' -ForegroundColor Green
Write-Host 'No Likes, comments, skips, or profile actions will be performed.' -ForegroundColor Yellow

$previousSignature = $null
$unchanged = 0
$reachedBottom = $false

for ($scroll = 0; $scroll -le $MaxScrolls; $scroll++) {
    $doc = Get-ProfileMapXml
    $signature = Get-LayoutSignature $doc

    foreach ($line in @(Get-ProfileLines $doc)) {
        if ($line -and -not $seenProfileLines.ContainsKey($line)) {
            $seenProfileLines[$line]=$true
            [void]$profileLines.Add(($line -replace '^\[[^\]]+\]\s*\|\s*',''))
        }
    }

    # Preserve the reader's horizontal statistics-row sweep once Age is exposed.
    if (-not $statsRead) {
        $ageNode = $doc.SelectSingleNode('//node[@text="Age" or @content-desc="Age"]')
        if ($ageNode) {
            $ageBounds = Get-NodeValue $ageNode 'bounds'
            if ($ageBounds -match '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
                $y=[int](($Matches[2]+$Matches[4])/2)
                Invoke-Adb shell input swipe 600 $y 100 $y 700 | Out-Null
                Start-Sleep -Milliseconds 900
                $sideDoc=Get-ProfileMapXml
                foreach ($line in @(Get-ProfileLines $sideDoc)) {
                    if ($line -and -not $seenProfileLines.ContainsKey($line)) {
                        $seenProfileLines[$line]=$true
                        [void]$profileLines.Add(($line -replace '^\[[^\]]+\]\s*\|\s*',''))
                    }
                }
                Invoke-Adb shell input swipe 100 $y 600 $y 700 | Out-Null
                Start-Sleep -Milliseconds 700
                $statsRead=$true
            }
        }
    }

    Write-Host "`n===== SHARED DOWNWARD CAPTURE $scroll =====" -ForegroundColor Cyan
    $prompts=@(Get-PromptsAtPosition $doc)
    foreach ($item in $prompts) {
        if ($item.PairCount -ne 1 -or [string]::IsNullOrWhiteSpace($item.Prompt) -or [string]::IsNullOrWhiteSpace($item.Answer)) {
            # Ignore combined accessibility containers; individual prompt cards are captured on adjacent scrolls.
            continue
        }
        $key="$($item.Prompt)|$($item.Answer)"
        if ([string]::IsNullOrWhiteSpace($item.LikeButtonBounds)) {
            $pendingKeys[$key]=$true
            Write-Host "Prompt seen; Like button not yet uniquely visible: $($item.Prompt)"
            continue
        }
        if ($savedKeys.ContainsKey($key)) { continue }
        $center=Get-BoundsCenter $item.LikeButtonBounds
        if ($null -eq $center) { Write-Host 'Invalid button bounds; not saving.' -ForegroundColor Yellow; continue }
        $mapRows += [pscustomobject]@{
            ScrollPosition=$scroll; Prompt=$item.Prompt; Answer=$item.Answer
            PromptBounds=$item.PromptBounds; LikeButtonBounds=$item.LikeButtonBounds
            LikeButtonCenterX=$center.X; LikeButtonCenterY=$center.Y
        }
        $savedKeys[$key]=$true
        if ($pendingKeys.ContainsKey($key)) { $pendingKeys.Remove($key) }
        Write-Host "Mapped: $($item.Prompt) -> ($($center.X), $($center.Y))" -ForegroundColor Green
    }

    if ($null -ne $previousSignature -and $signature -eq $previousSignature) { $unchanged++ }
    else { $unchanged=0 }
    Write-Host ("Capture {0}/{1} | unchanged: {2}/{3} | profile lines: {4} | prompts mapped: {5}" -f ($scroll+1),($MaxScrolls+1),$unchanged,$UnchangedLimit,$profileLines.Count,$mapRows.Count)

    if ($unchanged -ge $UnchangedLimit) { $reachedBottom=$true; break }
    $previousSignature=$signature
    if ($scroll -lt $MaxScrolls) {
        Invoke-Adb shell input swipe 600 1500 600 750 900 | Out-Null
        Start-Sleep -Milliseconds 700
    }
}

Write-Host "`n===== PROFILE DETAILS COLLECTED =====" -ForegroundColor Cyan
$profileLines | Where-Object { $_ } | Select-Object -Unique | ForEach-Object {
    $clean = ($_ -replace '^\\[[^\\]]+\\]\\s*\\|\\s*','').Trim()
    if ($clean) { Write-Host "  $clean" }
}

$timestamp=Get-Date -Format 'yyyyMMdd-HHmmss'
$projectFolder=Split-Path $PSScriptRoot -Parent
if ($mapRows.Count -gt 0) {
    $csvPath=Join-Path $projectFolder "profile-map-$timestamp.csv"
    $mapRows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8
    Write-Host "`nSaved $($mapRows.Count) verified prompt mapping(s): $csvPath" -ForegroundColor Green
} else {
    Write-Host "`nNo verified prompt/button pairs were found; no CSV created." -ForegroundColor Yellow
}

Write-Host "`n===== SINGLE RETURN-TO-TOP PASS =====" -ForegroundColor Cyan
$previousSignature=$null
$unchanged=0
$reachedTop=$false
for ($scroll=0; $scroll -le $MaxScrolls; $scroll++) {
    $doc=Get-ProfileMapXml
    $signature=Get-LayoutSignature $doc
    if ($null -ne $previousSignature -and $signature -eq $previousSignature) { $unchanged++ }
    else { $unchanged=0 }
    Write-Host "Return capture $($scroll+1)/$($MaxScrolls+1) | unchanged: $unchanged/$UnchangedLimit"
    if ($unchanged -ge $UnchangedLimit) { $reachedTop=$true; break }
    $previousSignature=$signature
    if ($scroll -lt $MaxScrolls) {
        Invoke-Adb shell input swipe 600 750 600 1500 900 | Out-Null
        Start-Sleep -Milliseconds 700
    }
}
if (-not $reachedBottom -or -not $reachedTop) {
    throw 'Scan did not establish both scroll boundaries within the allowed captures. No action authorized.'
}
# Record the exact final, stabilized top-of-profile labels. The MCP must
# derive its Skip anchor from this capture, not from a mid-scroll prompt.
$topLabels=@(foreach($node in $doc.SelectNodes('//node[@package="co.hinge.app"]')){
    $text=Get-NodeValue $node 'text'
    $desc=Get-NodeValue $node 'content-desc'
    $label=if($text){$text}else{$desc}
    if(-not [string]::IsNullOrWhiteSpace($label)){$label.Trim()}
})
$topJson=ConvertTo-Json -InputObject $topLabels -Compress
Write-Host ("RETURN_TOP_LABELS_JSON: "+$topJson)
Write-Host "`nCombined scan finished. Visually confirm the profile is at the top." -ForegroundColor Green
