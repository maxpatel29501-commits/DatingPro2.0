param(
    [int]$MaxScrolls = 20,
    [int]$UnchangedLimit = 3
)

. "$PSScriptRoot\common.ps1"
Assert-HingeFocus

function Get-ProfileMapXml {
    Invoke-Adb shell rm -f /sdcard/datingpro_map_ui.xml | Out-Null
    $dump = Invoke-Adb shell uiautomator dump /sdcard/datingpro_map_ui.xml 2>&1
    if (($dump -join ' ') -notmatch 'dumped to') {
        throw "UI hierarchy dump failed: $($dump -join ' ')"
    }

    $raw = (Invoke-Adb shell cat /sdcard/datingpro_map_ui.xml) -join "`n"
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw 'UI hierarchy is empty. Stopping.'
    }

    try { [xml]$doc = $raw }
    catch { throw 'Could not parse UI hierarchy. Stopping.' }

    return $doc
}

function Get-NodeValue([System.Xml.XmlNode]$Node, [string]$Name) {
    return [System.Net.WebUtility]::HtmlDecode($Node.GetAttribute($Name))
}

function Get-LayoutSignature([xml]$Doc) {
    $parts = @()
    foreach ($node in $Doc.SelectNodes('//node')) {
        $desc = Get-NodeValue $node 'content-desc'
        $text = Get-NodeValue $node 'text'
        if ($desc -match 'Prompt:|Like prompt|.*photo$' -or $text) {
            $parts += "$text|$desc|$(Get-NodeValue $node 'bounds')"
        }
    }
    return ($parts -join "`n")
}

function Get-PromptsAtPosition([xml]$Doc) {
    $results = @()

    foreach ($node in $Doc.SelectNodes('//node[contains(@content-desc,"Prompt:")]')) {
        $desc = Get-NodeValue $node 'content-desc'
        $bounds = Get-NodeValue $node 'bounds'

        # Reject accessibility nodes that combine multiple prompt cards.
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
            $promptNodes = @(
                $container.SelectNodes('.//node[contains(@content-desc,"Prompt:")]')
            )
            $buttons = @(
                $container.SelectNodes('.//node[@class="android.widget.Button" and @enabled="true" and @content-desc="Like prompt"]')
            )

            $containsNode = $false
            foreach ($candidate in $promptNodes) {
                if ([object]::ReferenceEquals($candidate, $node)) {
                    $containsNode = $true
                    break
                }
            }

            if ($containsNode -and
                $promptNodes.Count -eq 1 -and
                $buttons.Count -eq 1 -and
                (Get-NodeValue $container 'bounds') -eq $bounds) {
                $button = $buttons[0]
                break
            }

            $container = $container.ParentNode
        }

        $buttonBounds = ''
        if ($button) {
            $buttonBounds = Get-NodeValue $button 'bounds'
        }

        $results += [pscustomobject]@{
            PromptDescription = $desc
            Prompt = $promptText
            Answer = $answerText
            PairCount = $pairs.Count
            PromptBounds = $bounds
            LikeButtonBounds = $buttonBounds
        }
    }

    return ,$results
}

function Get-BoundsCenter([string]$Bounds) {
    if ($Bounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
        return $null
    }

    $left = [int]$Matches[1]
    $top = [int]$Matches[2]
    $right = [int]$Matches[3]
    $bottom = [int]$Matches[4]

    return [pscustomobject]@{
        X = [int](($left + $right) / 2)
        Y = [int](($top + $bottom) / 2)
    }
}

Write-Host 'PROFILE MAP - READ ONLY' -ForegroundColor Cyan
Write-Host 'No Likes, comments, skips, or profile actions will be performed.' -ForegroundColor Yellow
Write-Host 'Start from the top of the profile before running this script.' -ForegroundColor Yellow

$mapRows = @()
$savedKeys = @{}
$pendingKeys = @{}

$previousSignature = $null
$unchanged = 0

# Scan down. If a prompt is visible without its Like button, check it again
# after the next swipe. Save only a unique prompt/answer/button association.
for ($scroll = 0; $scroll -le $MaxScrolls; $scroll++) {
    $doc = Get-ProfileMapXml
    $signature = Get-LayoutSignature $doc

    if ($null -ne $previousSignature -and $signature -eq $previousSignature) {
        $unchanged++
    } else {
        $unchanged = 0
    }

    Write-Host "`n===== DOWNWARD SCROLL POSITION $scroll =====" -ForegroundColor Cyan

    $prompts = @(Get-PromptsAtPosition $doc)

    if ($prompts.Count -eq 0) {
        Write-Host 'No written prompt currently exposed.'
    }

    foreach ($item in $prompts) {
        if ($item.PairCount -ne 1 -or
            [string]::IsNullOrWhiteSpace($item.Prompt) -or
            [string]::IsNullOrWhiteSpace($item.Answer)) {
            Write-Host 'AMBIGUOUS CAPTURE: multiple or incomplete prompt/answer pairs. Not saving.' -ForegroundColor Yellow
            Write-Host "RAW: $($item.PromptDescription)"
            continue
        }

        $key = "$($item.Prompt)|$($item.Answer)"

        Write-Host "PROMPT: $($item.Prompt)"
        Write-Host "ANSWER: $($item.Answer)"
        Write-Host "PROMPT BOUNDS: $($item.PromptBounds)"

        if ([string]::IsNullOrWhiteSpace($item.LikeButtonBounds)) {
            $pendingKeys[$key] = $true
            Write-Host 'Like button not visible yet. Will check again after the next scroll.' -ForegroundColor Yellow
            continue
        }

        if ($savedKeys.ContainsKey($key)) {
            Write-Host 'Already saved this prompt. Skipping duplicate.'
            continue
        }

        $center = Get-BoundsCenter $item.LikeButtonBounds
        if ($null -eq $center) {
            Write-Host 'Could not safely read button coordinates. Not saving.' -ForegroundColor Yellow
            continue
        }

        $mapRows += [pscustomobject]@{
            ScrollPosition = $scroll
            Prompt = $item.Prompt
            Answer = $item.Answer
            PromptBounds = $item.PromptBounds
            LikeButtonBounds = $item.LikeButtonBounds
            LikeButtonCenterX = $center.X
            LikeButtonCenterY = $center.Y
        }

        $savedKeys[$key] = $true
        if ($pendingKeys.ContainsKey($key)) {
            $pendingKeys.Remove($key)
            Write-Host 'MATCHED ON FOLLOWING SCROLL: prompt and Like button captured.' -ForegroundColor Green
        } else {
            Write-Host 'Prompt and Like button uniquely identified and saved.' -ForegroundColor Green
        }

        Write-Host "LIKE BUTTON BOUNDS: $($item.LikeButtonBounds)"
        Write-Host "LIKE BUTTON CENTRE: ($($center.X), $($center.Y))"
    }

    if ($unchanged -ge $UnchangedLimit) {
        Write-Host "`nDownward scan: layout unchanged for $UnchangedLimit consecutive captures; stopping." -ForegroundColor Yellow
        break
    }

    $previousSignature = $signature

    if ($scroll -lt $MaxScrolls) {
        Invoke-Adb shell input swipe 600 1500 600 750 900 | Out-Null
        Start-Sleep -Milliseconds 700
    }
}

# Export verified mappings to a timestamped CSV in the project folder.
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$projectFolder = Split-Path $PSScriptRoot -Parent
$csvPath = Join-Path $projectFolder "profile-map-$timestamp.csv"

if ($mapRows.Count -gt 0) {
    $mapRows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8
    Write-Host "`nSaved $($mapRows.Count) verified prompt mapping(s): $csvPath" -ForegroundColor Green
} else {
    Write-Host "`nNo verified prompt/button pairs were found. No CSV was created." -ForegroundColor Yellow
}

# Return toward the top, preserving the existing three-unchanged-capture stop.
Write-Host "`n===== RETURN-TO-TOP PASS =====" -ForegroundColor Cyan
$previousSignature = $null
$unchanged = 0

for ($scroll = 0; $scroll -le $MaxScrolls; $scroll++) {
    $doc = Get-ProfileMapXml
    $signature = Get-LayoutSignature $doc

    if ($null -ne $previousSignature -and $signature -eq $previousSignature) {
        $unchanged++
    } else {
        $unchanged = 0
    }

    Write-Host "Return pass | Capture $($scroll + 1)/$($MaxScrolls + 1) | unchanged captures: $unchanged/$UnchangedLimit"

    if ($unchanged -ge $UnchangedLimit) {
        Write-Host "Return pass: layout unchanged for $UnchangedLimit captures; stopping." -ForegroundColor Yellow
        break
    }

    $previousSignature = $signature

    if ($scroll -lt $MaxScrolls) {
        Invoke-Adb shell input swipe 600 750 600 1500 900 | Out-Null
        Start-Sleep -Milliseconds 700
    }
}

Write-Host "`nProfile map complete. Return-to-top pass finished; visually confirm the profile is at the top." -ForegroundColor Green
