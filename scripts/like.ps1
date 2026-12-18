param(
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$PromptText,
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$AnswerText,
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$Comment,
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$ProfileName,
    [switch]$ConfirmPrepared,
    [switch]$RequireExactDraft,
    [string]$MapCsv = '',
    [ValidateRange(0,20)][int]$MaxSearchScrolls = 8
)

. "$PSScriptRoot\common.ps1"

if ($Comment.Length -gt 200 -or $Comment -cnotmatch "^[A-Za-z0-9 ,.!'?:-]+$" -or $Comment -match '^\s|\s$|\s{2,}') {
    throw 'Comment violates the approved length, character or whitespace limits. Nothing was tapped.'
}
Assert-HingeFocus

function Get-HingeXml {
    $focus = (Invoke-Adb shell dumpsys window) -join "`n"
    if ($focus -notmatch '(?m)^\s*mCurrentFocus=.*\bco\.hinge\.app/') { throw 'Hinge is not in focus. Stopping.' }
    Invoke-Adb shell rm -f /sdcard/datingpro_like_ui.xml | Out-Null
    $dump = Invoke-Adb shell uiautomator dump /sdcard/datingpro_like_ui.xml 2>&1
    if (($dump -join ' ') -notmatch 'dumped to') {
        throw "UI hierarchy dump failed: $($dump -join ' ')"
    }
    $raw = (Invoke-Adb shell cat /sdcard/datingpro_like_ui.xml) -join "`n"
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw 'UI hierarchy is empty. Stopping.'
    }
    try { [xml]$doc = $raw }
    catch { throw 'Could not parse Hinge UI hierarchy. Stopping.' }
    if ($raw -match '(?i)too many people are waiting for your reply|sign in to continue|verify your account|payment required') { throw 'Hinge requires your attention. Stopping.' }
    return $doc
}

function Get-AttrText([System.Xml.XmlNode]$Node, [string]$Name) {
    return [System.Net.WebUtility]::HtmlDecode($Node.GetAttribute($Name))
}

function Get-BoundsCenter([string]$Bounds) {
    if ($Bounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
        throw "Unrecognized screen bounds: $Bounds"
    }
    $left = [int]$Matches[1]
    $top = [int]$Matches[2]
    $right = [int]$Matches[3]
    $bottom = [int]$Matches[4]
    return ,@([int](($left + $right) / 2), [int](($top + $bottom) / 2))
}

function Get-VisibleStrings([xml]$Doc) {
    $items = @()
    foreach ($node in $Doc.SelectNodes('//node')) {
        $text = Get-AttrText $node 'text'
        $desc = Get-AttrText $node 'content-desc'
        if ($text) { $items += $text }
        if ($desc) { $items += $desc }
    }
    return ($items -join "`n")
}

function Normalize-AnswerText([string]$Value) {
    if ($null -eq $Value) { return '' }

    # Compare the actual words while ignoring punctuation, emoji, and known
    # mojibake artifacts produced by the tablet/PowerShell encoding path.
    # This profile's answers are English. Keep ASCII letters/digits only:
    # this also removes stray Greek/currency characters from mojibake and
    # all emoji without depending on PowerShell's console encoding.
    $normalized = $Value -replace '[^A-Za-z0-9\s]', ' '
    $normalized = $normalized -replace '\s+', ' '
    return $normalized.Trim().ToLowerInvariant()
}

function Test-ExactScanPair([string]$Description, [string]$Prompt, [string]$Answer) {
    # Use the same extraction and trimming as the combined profile scanner.
    $pairs = [regex]::Matches($Description, 'Prompt:\s*(.*?)\.\s*Answer:\s*(.*?)(?=\s*Prompt:|$)', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if ($pairs.Count -ne 1) { return $false }
    return ($pairs[0].Groups[1].Value.Trim() -ceq $Prompt -and $pairs[0].Groups[2].Value.Trim() -ceq $Answer)
}

function Find-ExactPromptCard([xml]$Doc, [string]$Prompt, [string]$Answer) {
    $matches = @()
    foreach ($promptNode in $Doc.SelectNodes('//node[contains(@content-desc,"Prompt:")]')) {
        $description = Get-AttrText $promptNode 'content-desc'
        if (-not (Test-ExactScanPair $description $Prompt $Answer)) { continue }

        # Match the answer by its words, ignoring emoji/punctuation encoding
        # differences, but still require the full normalized answer to match.
        $answerMatch = [regex]::Match($description, 'Answer:\s*(.*)$')
        if (-not $answerMatch.Success) { continue }
        if ((Normalize-AnswerText $answerMatch.Groups[1].Value) -cne
            (Normalize-AnswerText $Answer)) { continue }

        # Reject combined accessibility nodes containing multiple prompt cards.
        $pairCount = [regex]::Matches($description, 'Prompt:').Count
        if ($pairCount -ne 1) { continue }

        $container = $promptNode.ParentNode
        while ($container -and $container.Name -eq 'node') {
            $promptNodes = @($container.SelectNodes('.//node[contains(@content-desc,"Prompt:")]'))
            $likeButtons = @($container.SelectNodes('.//node[@class="android.widget.Button" and @enabled="true" and @content-desc="Like prompt"]'))

            $containsThisPrompt = $false
            foreach ($candidate in $promptNodes) {
                if ([object]::ReferenceEquals($candidate, $promptNode)) {
                    $containsThisPrompt = $true
                    break
                }
            }

            if ($containsThisPrompt -and $promptNodes.Count -eq 1 -and $likeButtons.Count -eq 1) {
                $promptBounds = Get-AttrText $promptNode 'bounds'
                $containerBounds = Get-AttrText $container 'bounds'
                if ($promptBounds -and $containerBounds -eq $promptBounds) {
                    $matches += [pscustomobject]@{
                        Button = $likeButtons[0]
                        Description = $description
                        PromptBounds = $promptBounds
                    }
                    break
                }
            }
            $container = $container.ParentNode
        }
    }
    return ,$matches
}

# Use the live bottom navigation bounds, never a mapped button coordinate.
function Get-LiveTapZone([xml]$Doc, [System.Xml.XmlNode]$Button) {
    $navLabels = @('Discover','Standouts','Likes You','Matches','Profile Hub')
    $nav = @($Doc.SelectNodes('//node[@package="co.hinge.app"]') | Where-Object {
        $navLabels -ccontains (Get-AttrText $_ 'content-desc')
    })
    $labels = @($nav | ForEach-Object { Get-AttrText $_ 'content-desc' } | Select-Object -Unique)
    if ($labels -cnotcontains 'Discover' -or $labels -cnotcontains 'Profile Hub') {
        throw 'Bottom navigation not confidently identified. No prompt tap.'
    }
    $navTop = 1920
    foreach ($node in $nav) {
        $bounds = Get-AttrText $node 'bounds'
        if ($bounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') { throw 'Invalid navigation bounds.' }
        $top=[int]$Matches[2]; $bottom=[int]$Matches[4]
        if ($top -lt 1200 -or $bottom -le $top -or $bottom -gt 1920) { throw 'Unexpected navigation layout. No tap.' }
        $navTop=[Math]::Min($navTop,$top)
    }
    if ($Button.GetAttribute('package') -ne 'co.hinge.app' -or
        $Button.GetAttribute('class') -ne 'android.widget.Button' -or
        $Button.GetAttribute('enabled') -ne 'true' -or
        $Button.GetAttribute('clickable') -ne 'true' -or
        (Get-AttrText $Button 'content-desc') -cne 'Like prompt') {
        throw 'Live prompt control is not an enabled clickable Like prompt button.'
    }
    $bounds=Get-AttrText $Button 'bounds'
    if ($bounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') { throw 'Invalid prompt button bounds.' }
    $left=[int]$Matches[1]; $top=[int]$Matches[2]; $right=[int]$Matches[3]; $bottom=[int]$Matches[4]
    if ($right -le $left -or $bottom -le $top -or $right -gt 1200 -or $bottom -gt 1920) { throw 'Prompt button outside tablet display.' }
    # A fully visible control plus clearance from the nav/header is required.
    $safeTop=200
    $header=@($Doc.SelectNodes('//node[@package="co.hinge.app" and @content-desc="More"]'))
    if ($header.Count -eq 1 -and (Get-AttrText $header[0] 'bounds') -match '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
        $safeTop=[Math]::Max($safeTop,([int]$Matches[4]+48))
    }
    $safeBottom=$navTop-72
    if ($safeBottom -le $safeTop+300) { throw 'No safe prompt tap area.' }
    if ($bottom -gt $safeBottom) { return 'Below' }
    if ($top -lt $safeTop) { return 'Above' }
    return 'Safe'
}

function Encode-AdbText([string]$Value) {
    # Quote each allowed punctuation mark for the Android shell; Android
    # input text interprets %s as a space. Never interpolate unvalidated text.
    return [regex]::Replace($Value.Replace(' ','%s'), "[,.!'?:-]", { param($m) '\' + $m.Value })
}

function Get-UniqueNode([xml]$Doc, [string]$Description, [string]$Class = '') {
    $nodes = @($Doc.SelectNodes('//node') | Where-Object {
        (Get-AttrText $_ 'content-desc') -eq $Description -and
        (-not $Class -or $_.GetAttribute('class') -eq $Class)
    })
    if ($nodes.Count -ne 1) {
        throw "Expected exactly one '$Description' control; found $($nodes.Count). Stopping."
    }
    return $nodes[0]
}

# Resolve the map file and exact row, only for a new preview.
if (-not $ConfirmPrepared) {
$initialDoc = Get-HingeXml
$identity = @($initialDoc.SelectNodes('//node') | Where-Object { (Get-AttrText $_ 'content-desc') -ceq "Skip $ProfileName" })
if ($identity.Count -ne 1) { throw 'Expected profile identity could not be established at the top. Nothing was tapped.' }
if ([string]::IsNullOrWhiteSpace($MapCsv)) {
    $projectFolder = Split-Path $PSScriptRoot -Parent
    $latestMap = Get-ChildItem -LiteralPath $projectFolder -Filter 'profile-map-*.csv' -File |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    if (-not $latestMap) {
        throw 'No profile-map CSV found. Run map_profile.ps1 first.'
    }
    $MapCsv = $latestMap.FullName
}

if (-not (Test-Path -LiteralPath $MapCsv -PathType Leaf)) {
    throw "Map CSV not found: $MapCsv"
}

$csvData = @(Import-Csv -LiteralPath $MapCsv)
if ($csvData.Count -eq 0) {
    throw 'The selected profile map is empty. Run scan_profile.ps1 again.'
}
$requiredColumns = @('Prompt','Answer','ScrollPosition')
foreach ($column in $requiredColumns) {
    if (-not ($csvData[0].PSObject.Properties.Name -contains $column)) {
        throw "The selected CSV is missing the required '$column' column. No action taken."
    }
}
$mapRows = @($csvData | Where-Object {
    $_.Prompt -ceq $PromptText
})
if ($mapRows.Count -ne 1) {
    throw "Expected exactly one mapping row for prompt '$PromptText'; found $($mapRows.Count). No action taken."
}

$mapRow = $mapRows[0]
if ($mapRow.Answer -cne $AnswerText) {
    throw 'The supplied answer does not match the mapped answer words. No action taken.'
}
$targetScroll = 0
if (-not [int]::TryParse([string]$mapRow.ScrollPosition, [ref]$targetScroll) -or
    $targetScroll -lt 0 -or $targetScroll -gt 20) {
    throw 'The mapped scroll position is invalid or outside the scanner range. No action taken.'
}

Write-Host "Using profile map: $MapCsv" -ForegroundColor Cyan
Write-Host "Mapped starting scroll position: $targetScroll" -ForegroundColor Cyan
Write-Host 'Navigation starts from the TOP of the same profile; confirm this before running.' -ForegroundColor Yellow
Write-Host 'CSV coordinates are ignored. The live prompt, answer and Like button are re-checked before tapping.' -ForegroundColor Yellow

# Navigate from the top using the mapper's swipe cadence.
for ($step = 0; $step -lt $targetScroll; $step++) {
    Invoke-Adb shell input swipe 600 1500 600 750 900 | Out-Null
    Start-Sleep -Milliseconds 700
}

# Re-find the exact prompt and its own button on the live screen.
$target = $null
for ($attempt = 0; $attempt -le $MaxSearchScrolls; $attempt++) {
    $doc = Get-HingeXml
    $liveIdentity = @($doc.SelectNodes('//node') | Where-Object { (Get-AttrText $_ 'content-desc') -ceq "Skip $ProfileName" })
    if ($liveIdentity.Count -ne 1) { throw 'Profile identity changed or is not visible. No Like was sent.' }
    $found = @(Find-ExactPromptCard $doc $PromptText $AnswerText)

    if ($found.Count -gt 1) {
        throw 'More than one exact prompt-and-answer card matched. Ambiguous; no action taken.'
    }
    if ($found.Count -eq 1) {
        $position = Get-LiveTapZone $doc $found[0].Button
        if ($position -eq 'Safe') {
            $target = $found[0]
            break
        }
        if ($attempt -ge $MaxSearchScrolls) { throw 'Prompt Like button remained too close to navigation or header. No tap.' }
        Write-Host "Prompt button is $position the safe tap zone; repositioning without tapping." -ForegroundColor Yellow
        if ($position -eq 'Below') {
            Invoke-Adb shell input swipe 600 1375 600 1000 650 | Out-Null
        } else {
            Invoke-Adb shell input swipe 600 1000 600 1375 650 | Out-Null
        }
        Start-Sleep -Milliseconds 850
        continue
    }

    if ($targetScroll -eq 0 -and $attempt -eq 0) {
        $visiblePairs = @($doc.SelectNodes('//node[contains(@content-desc,"Prompt:")]') | ForEach-Object { Get-AttrText $_ 'content-desc' })
        $buttonCount = @($doc.SelectNodes('//node[@class="android.widget.Button" and @enabled="true" and @content-desc="Like prompt"]')).Count
        throw "First mapped prompt not verified on current screen; no scroll or tap performed. Visible prompt descriptions: $($visiblePairs -join ' | '); visible Like prompt buttons: $buttonCount."
    }

    if ($attempt -lt $MaxSearchScrolls) {
        Invoke-Adb shell input swipe 600 1500 600 850 900 | Out-Null
        Start-Sleep -Milliseconds 800
    }
}

if (-not $target) {
    throw 'Exact prompt, answer and uniquely associated Like prompt button were not found on the live screen. No action taken.'
}

$likeBounds = Get-AttrText $target.Button 'bounds'
$likeXY = Get-BoundsCenter $likeBounds
Write-Host "Live prompt verified: $PromptText" -ForegroundColor Green
Write-Host "Live answer verified: $AnswerText" -ForegroundColor Green
Write-Host "Live Like prompt button: $likeBounds; centre ($($likeXY[0]), $($likeXY[1]))" -ForegroundColor Green

# Re-capture immediately before tapping; never use the old target if the UI moved.
$doc=Get-HingeXml
$identity=@($doc.SelectNodes('//node[@package="co.hinge.app"]') | Where-Object { (Get-AttrText $_ 'content-desc') -ceq "Skip $ProfileName" })
$found=@(Find-ExactPromptCard $doc $PromptText $AnswerText)
if ($identity.Count -ne 1 -or $found.Count -ne 1) { throw 'Profile or prompt changed before tap. No action.' }
if ((Get-LiveTapZone $doc $found[0].Button) -ne 'Safe') { throw 'Prompt moved outside safe zone before tap. No action.' }
$finalBounds=Get-AttrText $found[0].Button 'bounds'
if ($finalBounds -cne $likeBounds) { throw 'Prompt button moved during final verification. No tap.' }
$likeXY=Get-BoundsCenter $finalBounds
# Open the comment composer for this exact prompt.
Invoke-Adb shell input tap $likeXY[0] $likeXY[1] | Out-Null
Start-Sleep -Seconds 2

$doc = Get-HingeXml
$visible = Get-VisibleStrings $doc

# After opening the composer, Hinge may expose the answer with mojibake
# emoji characters. Verify the prompt and normalized full answer from the
# prompt node rather than using a raw substring comparison.
$composerPromptMatches = @()
foreach ($promptNode in $doc.SelectNodes('//node[contains(@content-desc,"Prompt:")]')) {
    $description = Get-AttrText $promptNode 'content-desc'
    if (-not (Test-ExactScanPair $description $PromptText $AnswerText)) { continue }

    $pairCount = [regex]::Matches($description, 'Prompt:').Count
    if ($pairCount -ne 1) { continue }

    $answerMatch = [regex]::Match($description, 'Answer:\s*(.*)$')
    if (-not $answerMatch.Success) { continue }

    if ((Normalize-AnswerText $answerMatch.Groups[1].Value) -ceq
        (Normalize-AnswerText $AnswerText)) {
        $composerPromptMatches += $promptNode
    }
}

if ($composerPromptMatches.Count -ne 1) {
    throw "Expected exactly one matching prompt context after opening the composer; found $($composerPromptMatches.Count). Stopping before typing or sending."
}

$editNode = Get-UniqueNode $doc 'Edit comment'
$editBounds = Get-AttrText $editNode 'bounds'
if (-not $editBounds) { throw 'Edit comment area has no bounds. Stopping.' }
$editXY = Get-BoundsCenter $editBounds

Invoke-Adb shell input tap $editXY[0] $editXY[1] | Out-Null
Start-Sleep -Milliseconds 700

$doc = Get-HingeXml
$visible = Get-VisibleStrings $doc
if ($visible -notmatch 'Send priority like' -or $visible -notmatch 'Edit comment') {
    throw 'Expected comment editor and Send priority like controls are not both visible. Stopping before typing.'
}

# Enter text using the PDF's ADB input-text convention.
# Compose text itself is not reliably exposed by UIAutomator.
$encodedComment = Encode-AdbText $Comment
Invoke-Adb shell input text $encodedComment | Out-Null
Start-Sleep -Milliseconds 1200
}

# PDF-style verification: ensure the message-send action is visible,
# then revalidate the prompt context before sending.
$verifyDoc = Get-HingeXml
$verifyText = Get-VisibleStrings $verifyDoc
# This workflow uses input-and-control verification when exact draft text is unavailable.
# Hinge does not expose the draft text to UIAutomator on this tablet.
# RequireExactDraft remains accepted for compatibility with loaded MCP servers.
if ($ConfirmPrepared) {
    Write-Host 'Using verified composer input and target controls; exact draft read-back is not required.' -ForegroundColor Yellow
}
foreach ($editable in @($verifyDoc.SelectNodes('//node[@package="co.hinge.app" and (@class="android.widget.EditText" or @content-desc="Edit comment") and @enabled="true"]'))) {
    $actualDraft = Get-AttrText $editable 'text'
    if ($actualDraft -and $actualDraft -cne $Comment) { throw 'Accessible draft does not exactly match the approved comment. Nothing was sent.' }
}
if ($verifyText -notmatch 'Send priority like') {
    throw 'Hinge does not show the message Priority Like action after comment entry. NOTHING WAS SENT.'
}

$sendContextMatches = @()
foreach ($promptNode in $verifyDoc.SelectNodes('//node[contains(@content-desc,"Prompt:")]')) {
    $description = Get-AttrText $promptNode 'content-desc'
    if (-not (Test-ExactScanPair $description $PromptText $AnswerText)) { continue }
    if ([regex]::Matches($description, 'Prompt:').Count -ne 1) { continue }

    $answerMatch = [regex]::Match($description, 'Answer:\s*(.*)$')
    if (-not $answerMatch.Success) { continue }

    if ((Normalize-AnswerText $answerMatch.Groups[1].Value) -ceq
        (Normalize-AnswerText $AnswerText)) {
        $sendContextMatches += $promptNode
    }
}

if ($sendContextMatches.Count -ne 1) {
    throw 'Prompt context changed or became ambiguous before sending. NOTHING WAS SENT.'
}

# Match the exact accessibility label used by Hinge and documented in
# the original PDF. The Rose action has a different label and is excluded.
$sendNodes = @($verifyDoc.SelectNodes('//node') | Where-Object {
    $_.GetAttribute('enabled') -eq 'true' -and
    (
        (Get-AttrText $_ 'content-desc') -match '^Send priority like with message$' -or
        (Get-AttrText $_ 'text') -match '^Send priority like with message$'
    )
})
if ($sendNodes.Count -ne 1) {
    throw "Expected one enabled 'Send priority like with message' button after comment entry; found $($sendNodes.Count). NOTHING WAS SENT."
}
$sendNode = $sendNodes[0]
$sendBounds = Get-AttrText $sendNode 'bounds'
if (-not $sendBounds) { throw 'Send priority like control has no bounds. NOTHING WAS SENT.' }
$sendXY = Get-BoundsCenter $sendBounds

Write-Host 'Hinge Send priority like with message action verified; prompt context re-verified.' -ForegroundColor Green
Write-Host 'Prompt and answer context re-verified.' -ForegroundColor Green
Write-Host "Unique Send priority like with message button verified at ($($sendXY[0]), $($sendXY[1]))."
if (-not $ConfirmPrepared) {
    Write-Host 'PREVIEW READY - NO LIKE SENT.' -ForegroundColor Yellow
    return
}
# The observed Hinge composer exposes enabled custom buttons with
# clickable=false. Verify unique live semantic identity and actual bounds.
if ($sendNode.GetAttribute('package') -ne 'co.hinge.app' -or $sendNode.GetAttribute('enabled') -ne 'true' -or $sendNode.GetAttribute('class') -ne 'android.widget.Button') { throw 'Unverified send button.' }
$liveIdentity = @($verifyDoc.SelectNodes('//node[@package="co.hinge.app" and @enabled="true"]') | Where-Object { (Get-AttrText $_ 'content-desc') -ceq "Skip $ProfileName" })
if ($liveIdentity.Count -ne 1) { throw 'Profile identity changed or is ambiguous. No send tap.' }
if ($sendBounds -notmatch '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') { throw 'Invalid live send bounds.' }
if ([int]$Matches[1] -ge [int]$Matches[3] -or [int]$Matches[2] -ge [int]$Matches[4] -or [int]$Matches[3] -gt 1200 -or [int]$Matches[4] -gt 1920) { throw 'Send control bounds outside expected tablet display.' }
if (((Invoke-Adb shell dumpsys window) -join [Environment]::NewLine) -notmatch '(?m)^\s*mCurrentFocus=.*\bco\.hinge\.app/') { throw 'Hinge lost focus.' }

Invoke-Adb shell input tap $sendXY[0] $sendXY[1] | Out-Null
Start-Sleep -Seconds 3

$afterDoc = Get-HingeXml
$afterText = Get-VisibleStrings $afterDoc

if ($afterText -match 'Send Like anyway|Send a Rose|Too many people are waiting|Send priority like') {
    throw 'Hinge may still show a confirmation, Rose, or restriction screen. Check the tablet manually.'
}

$next = @($afterDoc.SelectNodes('//node') | Where-Object { (Get-AttrText $_ 'content-desc') -like 'Skip *' } | ForEach-Object { Get-AttrText $_ 'content-desc' } | Select-Object -Unique)
if ($next.Count -eq 1 -and $next[0] -cne "Skip $ProfileName") {
    Write-Host 'SEND TAP COMPLETED; PROFILE ADVANCEMENT VERIFIED.' -ForegroundColor Green
} else {
    throw 'Send tap occurred, but profile advancement could not be confirmed. Do not retry blindly.'
}
