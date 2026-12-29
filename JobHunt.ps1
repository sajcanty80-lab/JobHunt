<#
JOB HUNT (PowerShell) - pick your resume, answer a few questions, get a scored job list as a Markdown file.

  Run:            powershell -ExecutionPolicy Bypass -File .\JobHunt.ps1
  After setup:    jobhunt            (the first run offers to add this command)
  New keys:       jobhunt -ResetKeys
  Skip the popup: jobhunt -Resume "C:\path\resume.pdf"

What it does: checks the file is a resume (fixed rules), reads its facts, asks your limits (ZIP, commute, pay, posting
age, titles), searches LinkedIn, Dice, Handshake and Glassdoor (Apify, your key) + USAJOBS (free, optional key), scores
every job with fixed math, and writes "Job Hunt <date> at <time>.md" in your "Job Hunt" folder.
AI: one optional step only. Claude (your own Claude Code login, no API key, uses your plan) suggests titles from the
resume and you choose. Scores never use AI.
Privacy: the resume stays on this PC, except the text Claude reads if you say yes to title suggestions. Keys are saved
encrypted for your Windows user only (DPAPI) in %LOCALAPPDATA%\JobHunt\keys.xml. Searches send only job titles + your town.
Copyright (c) 2026 seriviaco. MIT License (see LICENSE). Engine version 2856e9fd5073.
#>
param([string]$Resume, [switch]$ResetKeys)
$ErrorActionPreference = 'Stop'
$Version = '2856e9fd5073'
$IsWin = ($env:OS -eq 'Windows_NT')
$Base = $env:LOCALAPPDATA; if (-not $Base) { $Base = Join-Path $HOME '.local/share' }
$App = Join-Path $Base 'JobHunt'; $Eng = Join-Path $App 'engine'; $Lib = Join-Path $App 'pylib'; $KeyFile = Join-Path $App 'keys.xml'
try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { }

function Say($t, $c = 'Gray') { Write-Host $t -ForegroundColor $c }
function Head($t) { Write-Host ''; Write-Host "== $t ==" -ForegroundColor Cyan }
function Fail($t) { Write-Host "FAILED: $t" -ForegroundColor Red; throw 'stop' }
function Yes($q) { return ((Read-Host "$q (Y/N)").Trim() -match '^[Yy]') }
function Plain($s) {
    if (-not $s) { return '' }
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}
function Write-Utf8($Path, $Text) { [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $false)) }
function Read-Json($Path) { return (Get-Content -Raw -Encoding UTF8 $Path | ConvertFrom-Json) }

# ---- menus ------------------------------------------------------------------------------------------------------------
function Ask-Choice($Question, [string[]]$Options, [string]$CustomLabel) {
    Head $Question
    for ($i = 0; $i -lt $Options.Count; $i++) { Write-Host ('  {0}. {1}' -f ($i + 1), $Options[$i]) }
    $n = $Options.Count
    if ($CustomLabel) { $n++; Write-Host ('  {0}. {1}' -f $n, $CustomLabel) }
    while ($true) {
        $a = (Read-Host "Pick 1-$n").Trim(); $k = 0
        if ([int]::TryParse($a, [ref]$k) -and $k -ge 1 -and $k -le $n) { return ($k - 1) }
        Say "Type a number from 1 to $n." 'Yellow'
    }
}
function Parse-Minutes($s) {          # "45", "45m", "1h", "1H 30m", "1:30" -> minutes, or $null
    $s = "$s".Trim().ToLower(); if (-not $s) { return $null }
    if ($s -match '^(\d+):(\d{1,2})$') { return [int]$Matches[1] * 60 + [int]$Matches[2] }
    $h = 0; $m = 0; $hit = $false
    if ($s -match '(\d+(?:\.\d+)?)\s*h') { $h = [double]$Matches[1]; $hit = $true }
    if ($s -match '(\d+)\s*m') { $m = [int]$Matches[1]; $hit = $true }
    if (-not $hit -and $s -match '^\d+$') { $m = [int]$s; $hit = $true }
    if ($hit) { return [int]($h * 60 + $m) } else { return $null }
}
function Parse-Money($s) {            # "50,000", "$50k", "50000" -> number, or $null
    $s = "$s".Trim().ToLower() -replace '[\$,\s]', ''; if (-not $s) { return $null }
    $mult = 1; if ($s.EndsWith('k')) { $mult = 1000; $s = $s.TrimEnd('k') }
    $v = 0.0; if ([double]::TryParse($s, [ref]$v)) { return [int]($v * $mult) } else { return $null }
}
function Fmt-Min($m) { $h = [math]::Floor($m / 60); $r = $m % 60; if ($h -and $r) { return "${h}H ${r}m" } elseif ($h) { return "${h}H" } else { return "${m}m" } }
function Read-MinMax($Parse, $What) {
    Say "Type min = and max = ($What). Press Enter on either for no limit." 'Gray'
    while ($true) {
        $lo = & $Parse (Read-Host 'min ='); $hi = & $Parse (Read-Host 'max =')
        if ($null -ne $lo -and $null -ne $hi -and $lo -gt $hi) { Say 'min must be at most max.' 'Yellow'; continue }
        return @($lo, $hi)
    }
}

# ---- setup: Python, engine, keys, Claude ------------------------------------------------------------------------------
function Find-Python {
    foreach ($c in @(@('py', '-3'), @('python3'), @('python'))) {
        if (-not (Get-Command $c[0] -ErrorAction SilentlyContinue)) { continue }
        $pre = @(); if ($c.Count -gt 1) { $pre = @($c[1..($c.Count - 1)]) }
        try { $v = & $c[0] @pre -c 'import sys; print(int(sys.version_info >= (3, 9)))' 2>$null } catch { continue }
        if ("$v".Trim() -eq '1') { return [pscustomobject]@{ Exe = $c[0]; Pre = $pre } }
    }
    return $null
}
function Get-Python {
    $p = Find-Python; if ($p) { return $p }
    Say 'Python 3 is needed (free) and was not found.' 'Yellow'
    if ($IsWin -and (Get-Command winget -ErrorAction SilentlyContinue) -and (Yes 'Install Python 3.12 now with winget')) {
        winget install -e --id Python.Python.3.12 --scope user --accept-package-agreements --accept-source-agreements | Out-Host
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        $p = Find-Python; if ($p) { return $p }
    }
    Fail 'install Python 3 from https://www.python.org/downloads/ (tick "Add python.exe to PATH"), then run this again'
}
function Py([string[]]$A) { & $Script:Py.Exe @($Script:Py.Pre) -X utf8 @A | Out-Host; return $LASTEXITCODE }
function Install-Engine {
    $vf = Join-Path $Eng '.version'
    if (-not ((Test-Path $vf) -and ((Get-Content -Raw $vf).Trim() -eq $Version))) {
        New-Item -ItemType Directory -Force $Eng | Out-Null
        foreach ($k in $Files.Keys) { Write-Utf8 (Join-Path $Eng $k) $Files[$k] }
        Write-Utf8 $vf $Version
    }
    $env:PYTHONPATH = $Lib; $env:PYTHONUNBUFFERED = '1'; $env:PYTHONIOENCODING = 'utf-8'
    if (-not ((Test-Path (Join-Path $Lib 'pypdf')) -and (Test-Path (Join-Path $Lib 'zipcodes')))) {
        Say 'Installing two small Python packages (pypdf reads PDF resumes, zipcodes turns ZIP codes into map points)...'
        & $Script:Py.Exe @($Script:Py.Pre) -m pip install --quiet --disable-pip-version-check --target $Lib pypdf zipcodes | Out-Host
        if ($LASTEXITCODE) { Fail 'pip could not install pypdf + zipcodes (check the internet connection)' }
    }
}
function Get-Keys {
    if ((-not $ResetKeys) -and (Test-Path $KeyFile)) { return (Import-Clixml $KeyFile) }
    Head 'First-time setup: keys'
    Say 'Apify runs the job-site searches (LinkedIn, Dice, Handshake, Glassdoor) on its own servers: no site logins.'
    Say 'Free plan = $5 of searches a month; this tool stops itself at $4.50.'
    Say '  1. Make a free Apify account:  https://console.apify.com/sign-up'
    Say '  2. Copy your token from:       https://console.apify.com/settings/integrations  (Personal API token)'
    if ($IsWin -and (Yes 'Open the Apify token page in your browser now')) { Start-Process 'https://console.apify.com/settings/integrations' }
    while ($true) {
        $sec = Read-Host 'Paste your Apify API token (hidden)' -AsSecureString
        try {
            $me = Invoke-RestMethod -Uri 'https://api.apify.com/v2/users/me' -Headers @{ Authorization = 'Bearer ' + (Plain $sec) }
            Say ('Apify OK: signed in as ' + $me.data.username) 'Green'; break
        } catch { Say 'Apify did not accept that token. Try again (Ctrl+C stops).' 'Yellow' }
    }
    $keys = @{ APIFY_TOKEN = $sec }
    Say ''; Say 'USAJOBS adds federal jobs for free (optional). Request a key (it is emailed to you): https://developer.usajobs.gov/apirequest/'
    Say 'Press Enter at the key prompt to skip USAJOBS.'
    $u = Read-Host 'USAJOBS API key (hidden, Enter = skip)' -AsSecureString
    if ((Plain $u).Length -gt 0) {
        $keys.USAJOBS_KEY = $u
        $keys.USAJOBS_EMAIL = ConvertTo-SecureString (Read-Host 'The email the USAJOBS key was sent to') -AsPlainText -Force
    }
    New-Item -ItemType Directory -Force $App | Out-Null
    $keys | Export-Clixml $KeyFile
    Say "Keys saved, encrypted for your Windows user only: $KeyFile" 'Green'
    return $keys
}
function Use-Claude {
    Head 'Title suggestions from Claude (optional)'
    Say 'Claude can read your resume and suggest the job titles that fit it best. It signs in with your own Claude account'
    Say '(Claude Pro or Max plan, through Claude Code) and uses your plan, never an API key or API billing.'
    Say 'Scores never use AI. Your resume text goes to Claude only if you say yes.'
    Remove-Item Env:ANTHROPIC_API_KEY, Env:ANTHROPIC_AUTH_TOKEN -ErrorAction SilentlyContinue   # this window only: forces the account login
    if (-not (Yes 'Let Claude suggest titles from your resume')) { return $false }
    if (-not (Get-Command claude -ErrorAction SilentlyContinue)) {
        Say 'Claude Code is not installed.' 'Yellow'
        if ($IsWin -and (Yes 'Install it now with the official installer (irm https://claude.ai/install.ps1 | iex)')) {
            Invoke-RestMethod 'https://claude.ai/install.ps1' | Invoke-Expression
            $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User') + ";$HOME\.local\bin"
        }
        if (-not (Get-Command claude -ErrorAction SilentlyContinue)) { Say 'Skipping Claude: the research-built title list is used.' 'Yellow'; return $false }
    }
    $mark = Join-Path $App 'claude-login-done'
    if (-not (Test-Path $mark)) {
        Say 'Log in once: Claude Code opens here. Pick "Claude account with subscription", finish the login in the browser,'
        Say 'then type /exit to come back.'
        Read-Host 'Press Enter to open Claude Code' | Out-Null
        & claude
        New-Item -ItemType File -Force $mark | Out-Null
    }
    return $true
}
function Add-Command {
    if (-not $IsWin) { return }
    $dir = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps'           # on every Windows 10/11 user's PATH
    $cmd = Join-Path $dir 'jobhunt.cmd'
    if ((Test-Path $cmd) -or -not (Test-Path $dir) -or -not $PSCommandPath) { return }
    if (-not (Yes 'Add a "jobhunt" command so you can run this from any PowerShell window')) { return }
    Copy-Item -Force $PSCommandPath (Join-Path $App 'JobHunt.ps1')
    Write-Utf8 $cmd ('@powershell -NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $App 'JobHunt.ps1') + '" %*' + "`r`n")
    Say 'Done: type  jobhunt  in any PowerShell window (jobhunt -ResetKeys to change keys).' 'Green'
}

# ---- the steps --------------------------------------------------------------------------------------------------------
function Pick-Resume {
    if ($Resume) { return (Resolve-Path $Resume).Path }
    if (-not $IsWin) { return (Read-Host 'Path to your resume file') }
    Add-Type -AssemblyName System.Windows.Forms
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Title = 'Choose your resume (PDF, Word .docx or text)'
    $d.Filter = 'Resume (*.pdf;*.docx;*.txt;*.md)|*.pdf;*.docx;*.txt;*.md|All files (*.*)|*.*'
    $d.InitialDirectory = [Environment]::GetFolderPath('MyDocuments')
    $owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false }
    $r = $d.ShowDialog($owner); $owner.Dispose()
    if ($r -ne [System.Windows.Forms.DialogResult]::OK) { Fail 'no file chosen' }
    return $d.FileName
}
function Find-OutDir {
    $docs = [Environment]::GetFolderPath('MyDocuments'); $desk = [Environment]::GetFolderPath('Desktop')
    foreach ($p in @($docs, $desk, $HOME, (Join-Path $HOME 'Documents'), (Join-Path $HOME 'OneDrive\Documents'))) {
        if ($p -and (Test-Path (Join-Path $p 'Job Hunt') -PathType Container)) { return (Join-Path $p 'Job Hunt') }
    }
    $root = $docs; if (-not $root) { $root = $HOME }
    $p = Join-Path $root 'Job Hunt'; New-Item -ItemType Directory -Force $p | Out-Null; return $p
}
function Pick-Titles($Prep, $Sug) {
    $list = New-Object System.Collections.ArrayList; $seen = @{}
    foreach ($t in @($Sug.titles)) { if ($t) { [void]$list.Add([pscustomobject]@{ title = $t.title; similar = @($t.similar); tag = 'Claude: ' + $t.why }); $seen[$t.title.ToLower()] = 1 } }
    foreach ($t in @($Prep.titles)) { if ($t -and -not $seen[$t.title.ToLower()]) { [void]$list.Add([pscustomobject]@{ title = $t.title; similar = @(); tag = 'research' }); $seen[$t.title.ToLower()] = 1 } }
    Head 'Job titles to search'
    if ($Sug.note) { Say $Sug.note }
    for ($i = 0; $i -lt $list.Count; $i++) { Write-Host ('  {0,2}. {1}  [{2}]' -f ($i + 1), $list[$i].title, $list[$i].tag) }
    Say 'Each title is also searched under the other names employers use for the same job.'
    while ($true) {
        $a = (Read-Host 'Pick numbers (e.g. 1,3,5-8), A = all, C = type your own (you can mix: 1,2,C)').Trim().ToUpper()
        $pick = New-Object System.Collections.ArrayList; $bad = $false
        foreach ($part in ($a -split ',')) {
            $part = $part.Trim()
            if ($part -eq 'A') { foreach ($x in $list) { [void]$pick.Add($x) } }
            elseif ($part -eq 'C') {
                foreach ($c in ((Read-Host 'Type titles, separated by commas') -split ',')) {
                    if ($c.Trim()) { [void]$pick.Add([pscustomobject]@{ title = $c.Trim(); similar = @(); custom = $true }) } }
            }
            elseif ($part -match '^(\d+)-(\d+)$') { foreach ($k in [int]$Matches[1]..[int]$Matches[2]) { if ($k -ge 1 -and $k -le $list.Count) { [void]$pick.Add($list[$k - 1]) } else { $bad = $true } } }
            elseif ($part -match '^\d+$' -and [int]$part -ge 1 -and [int]$part -le $list.Count) { [void]$pick.Add($list[[int]$part - 1]) }
            elseif ($part) { $bad = $true }
        }
        if ($pick.Count -and -not $bad) {
            $out = @(); $s2 = @{}
            foreach ($p in $pick) { if (-not $s2[$p.title.ToLower()]) { $s2[$p.title.ToLower()] = 1; $out += [pscustomobject]@{ title = $p.title; similar = @($p.similar); custom = [bool]$p.custom } } }
            return $out
        }
        Say 'Use numbers from the list, A or C.' 'Yellow'
    }
}

function Main {
    Say 'JOB HUNT - fixed-math job scoring from your resume' 'Cyan'
    $Script:Py = Get-Python
    Install-Engine
    $work = Join-Path $App ('runs\' + (Get-Date -Format 'yyyyMMdd-HHmmss')); New-Item -ItemType Directory -Force $work | Out-Null
    $Script:Work = $work
    $cli = Join-Path $Eng 'jobhunt_cli.py'

    Head 'Your resume'
    $file = Pick-Resume
    Say "Checking: $file"
    if ((Py @($cli, 'check', $file, $work)) -ne 0) { throw 'stop' }      # the reason is already printed
    if ((Py @($cli, 'prepare', $work)) -ne 0) { Fail 'the resume facts could not be read' }
    $prep = Read-Json (Join-Path $work 'prepare.json')

    $keys = Get-Keys                                                     # after the resume check: a non-resume needs no keys
    $env:APIFY_TOKEN = Plain $keys.APIFY_TOKEN
    if ($keys.USAJOBS_KEY) { $env:USAJOBS_KEY = Plain $keys.USAJOBS_KEY; $env:USAJOBS_EMAIL = Plain $keys.USAJOBS_EMAIL }
    Add-Command

    $sug = [pscustomobject]@{ ai = $false; titles = @(); note = 'Titles built from your resume by research (no AI):' }
    if (Use-Claude) {
        Say 'Asking Claude (about 30 seconds)...'
        [void](Py @($cli, 'suggest', $work)); $sug = Read-Json (Join-Path $work 'suggest.json')
        if ($sug.note -match 'not logged in') { Remove-Item -Force (Join-Path $App 'claude-login-done') -ErrorAction SilentlyContinue }
    }

    Head 'Where you live'
    while ($true) {
        $zip = (Read-Host 'Your ZIP code (5 digits)').Trim()
        if ((Py @($cli, 'geo', $zip, $work)) -eq 0) { break }
    }
    $g = Read-Json (Join-Path $work 'geo.json')

    $cm = @(15, 30, 45, 60, 75, 90, 120)
    $opts = @($cm | ForEach-Object { '5m - ' + (Fmt-Min $_) }) + @('Remote jobs only')
    Say 'Score: a shorter drive is better (scores higher); a longer one scores lower but is never removed.' 'DarkGray'
    $c = Ask-Choice "Commute (drive time from $($g.city), $($g.state))" $opts 'Custom (type min = and max =, in minutes or like 1H 30m)'
    $cmin = 5; $cmax = 60; $ronly = $false
    if ($c -lt $cm.Count) { $cmax = $cm[$c]; $clabel = $opts[$c] }
    elseif ($c -eq $cm.Count) { $ronly = $true; $cmax = 0; $clabel = 'Remote jobs only' }
    else {
        $mm = Read-MinMax ${function:Parse-Minutes} 'minutes, or like 1H 30m'
        $cmin = $mm[0]; $cmax = $mm[1]; if ($null -eq $cmin) { $cmin = 0 }; if ($null -eq $cmax) { $cmax = 120 }
        $clabel = (Fmt-Min $cmin) + ' - ' + (Fmt-Min $cmax)
    }
    $rok = $ronly
    if (-not $ronly) { $rok = ((Ask-Choice 'Include US remote jobs too?' @('Yes', 'No')) -eq 0) }

    $pr = @(@($null, $null), @(20000, 40000), @(40000, 60000), @(60000, 80000), @(80000, 100000), @(100000, 150000), @(150000, $null))
    $popts = @('Any pay (no range)', '$20,000 - $40,000', '$40,000 - $60,000', '$60,000 - $80,000', '$80,000 - $100,000', '$100,000 - $150,000', '$150,000 or more')
    Say 'Score: pay above your range is better (scores higher); pay under it scores lower but is never removed.' 'DarkGray'
    $p = Ask-Choice 'Pay range (yearly)' $popts 'Custom (type min = and max =)'
    if ($p -lt $pr.Count) { $pmin = $pr[$p][0]; $pmax = $pr[$p][1]; $plabel = $popts[$p] }
    else {
        $mm = Read-MinMax ${function:Parse-Money} 'dollars a year, like 55,000 or 55k'; $pmin = $mm[0]; $pmax = $mm[1]
        $plabel = 'min ' + $(if ($null -ne $pmin) { '{0:C0}' -f $pmin } else { 'none' }) + ', max ' + $(if ($null -ne $pmax) { '{0:C0}' -f $pmax } else { 'none' })
    }

    $ad = @(7, 14, 30, 60, 120)
    $aopts = @('Last 7 days', 'Last 14 days', 'Last 30 days', 'Last 60 days', 'Last 4 months (120 days)')
    $a = Ask-Choice 'Posted within' $aopts 'Custom (type max = days, up to 120)'
    if ($a -lt $ad.Count) { $age = $ad[$a]; $alabel = $aopts[$a] }
    else { do { $age = Parse-Minutes (Read-Host 'max = (days)') } while (-not $age -or $age -gt 120); $alabel = "Last $age days" }

    $titles = Pick-Titles $prep $sug

    $settings = [ordered]@{ zip = $g.zip; city = $g.city; state = $g.state; lat = $g.lat; lon = $g.lon; commute_min = $cmin; commute_max = $cmax
        remote_only = $ronly; remote_ok = $rok; pay_min = $pmin; pay_max = $pmax; max_age_days = $age; min_chance = 60; min_score = 50
        titles = @($titles); resume_name = (Split-Path -Leaf $file); commute_label = $clabel; pay_label = $plabel; age_label = $alabel }
    Write-Utf8 (Join-Path $work 'settings.json') ($settings | ConvertTo-Json -Depth 6)

    Head 'Cost check'
    if ((Py @($cli, 'estimate', $work)) -ne 0) { Fail 'the search plan could not be built' }
    $est = Read-Json (Join-Path $work 'estimate.json')
    if ($null -ne $est.used -and ($est.used + $est.usd) -gt $est.cap) { Say "Some searches will be skipped to stay under `$$($est.cap) this Apify month (resets $($est.resets))." 'Yellow' }
    if (-not (Yes 'Run the search now')) { Say 'Stopped before searching; nothing was spent.'; return }

    $dir = Find-OutDir
    $name = 'Job Hunt ' + (Get-Date -Format 'yyyy-MM-dd') + ' at ' + (Get-Date -Format 'HH-mm'); $md = Join-Path $dir "$name.md"; $n = 2
    while (Test-Path $md) { $md = Join-Path $dir "$name ($n).md"; $n++ }
    Head 'Searching (a few minutes)'
    if ((Py @($cli, 'run', $work, $md)) -ne 0) { Fail 'the search stopped (see the error above)' }
    Say ''; Say "Saved: $md" 'Green'
    if (Yes 'Open it now') { Invoke-Item $md }
}

$Files = @{}
$Files['jobhunt_cli.py'] = @'
#!/usr/bin/env python3
"""JOB HUNT for PowerShell (the user 2026-12-29): the engine behind JobHunt.ps1.
Everything is fixed math and fixed rules, except ONE optional step: Claude (through the user's own Claude Code login, no
API key) reads the resume and suggests job titles; the user picks, and every suggestion must pass the engine's title rule.

  python jobhunt_cli.py check    <resume> <work dir>   is it a resume? (fixed rules)       -> work/check.json (+ resume.txt)
  python jobhunt_cli.py prepare  <work dir>            resume facts + research titles      -> work/prepare.json
  python jobhunt_cli.py suggest  <work dir>            Claude's title picks, rule-checked  -> work/suggest.json
  python jobhunt_cli.py geo      <zip> <work dir>      ZIP -> town and map point           -> work/geo.json
  python jobhunt_cli.py estimate <work dir>            searches + Apify cost for settings  -> work/estimate.json
  python jobhunt_cli.py run      <work dir> <md file>  search, score, write the list       -> work/result.json + the .md
  python jobhunt_cli.py selftest                       offline checks
The work dir holds settings.json (written by JobHunt.ps1). Keys come from the environment: APIFY_TOKEN, USAJOBS_KEY, USAJOBS_EMAIL."""
import datetime as dt, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
CMD, ARGS = (sys.argv[1] if len(sys.argv) > 1 else ""), sys.argv[2:]
sys.path.insert(0, str(HERE))
STATES = ("al ak az ar ca co ct de fl ga hi id il in ia ks ky la me md ma mi mn ms mo mt ne nv nh nj nm ny nc nd oh ok or pa ri sc sd "
          "tn tx ut vt va wa wv wi wy dc").split()
SITES = ["linkedin", "dice", "handshake", "glassdoor"]          # the measured top 5 = these 4 + USAJOBS (SITE_SCORES.json)

def out(work, name, data):
    Path(work, name).write_text(json.dumps(data, indent=1, ensure_ascii=False, default=str), encoding="utf-8")

def engine(work):
    """Import the engine with this run's folder (its overrides, profile and titles). Must come after overrides.json is written."""
    os.environ["JOBHUNT_RUN_DIR"] = str(Path(work).resolve())
    sys.argv = [sys.argv[0], "--dry-run"]                        # importing scan.py never writes anything
    import scan, model, titles, layer4, layer2                   # noqa: E401
    return scan, model, titles, layer4, layer2

# ---- 1. is it a resume? (fixed rules, no AI) -----------------------------------------------------------------------------
OK_EXT = {".pdf", ".docx", ".txt", ".md", ".html", ".htm"}
EMAIL = re.compile(r"[\w.+-]+@[\w-]+\.[\w.]+")
PHONE = re.compile(r"(?:\+?1[\s.-]?)?\(?\d{3}\)?[\s.-]?\d{3}[\s.-]?\d{4}\b")
HEADS = {"experience": r"(work |professional |relevant )?experience|employment( history)?|work history",
         "education": r"education", "skills": r"(technical |core )?skills|skills summary|technical proficiencies",
         "certifications": r"certifications?|licen[sc]es?( (and|&) certifications?)?", "summary": r"(professional )?summary|profile|objective",
         "projects": r"projects?"}
HEAD_RX = {k: re.compile(rf"^\s*(?:{v})\s*:?\s*$", re.I | re.M) for k, v in HEADS.items()}

def text_of(path):
    """PDF / Word .docx / HTML / text -> plain text (the same reader the engine's resume_facts.py uses)."""
    import html, zipfile
    p = Path(path); suf = p.suffix.lower()
    if suf == ".pdf":
        import pypdf
        return "\n".join(pg.extract_text() or "" for pg in pypdf.PdfReader(str(p)).pages)
    if suf == ".docx":
        xml = zipfile.ZipFile(str(p)).read("word/document.xml").decode("utf-8", "ignore")
        return html.unescape(re.sub(r"<[^>]+>", "", re.sub(r"</w:p>", "\n", xml)))
    t = p.read_text(encoding="utf-8", errors="ignore")
    return html.unescape(re.sub(r"<[^>]+>", "\n", t)) if suf in (".html", ".htm") else t

def judge(text):
    """-> (resume?, reason, signals). A resume = 100-2,500 words, an email or phone number, at least 2 resume section
    headings on their own line, and at least one year. Any rule missed = not a resume; the reason names it."""
    words = len(re.findall(r"[A-Za-z]{2,}", text))
    heads = sorted(k for k, rx in HEAD_RX.items() if rx.search(text))
    years = len(re.findall(r"\b(?:19[5-9]\d|20[0-4]\d)\b", text))
    contact = bool(EMAIL.search(text) or PHONE.search(text))
    fails = ([f"only {words} words (a resume has at least 100)"] if words < 100 else []) + \
            ([f"{words} words (a resume has at most 2,500)"] if words > 2500 else []) + \
            ([] if contact else ["no email address or phone number"]) + \
            ([] if len(heads) >= 2 else [f"{len(heads)} resume section heading(s) found; needs 2 of Experience, Education, Skills, Certifications, Summary, Projects"]) + \
            ([] if years else ["no dates (years) anywhere"])
    return not fails, "; ".join(fails) or "looks like a resume", {"words": words, "headings": heads, "years_named": years, "contact": contact}

def check(resume, work):
    p = Path(resume); res = {"ok": False, "file": p.name}
    if not p.is_file(): res["reason"] = "file not found"
    elif p.suffix.lower() not in OK_EXT: res["reason"] = f"'{p.suffix or 'no extension'}' is not a resume file type (PDF, Word .docx or text)"
    elif p.stat().st_size > 5_000_000: res["reason"] = "over 5 MB (a resume is far smaller)"
    else:
        try: text = text_of(p)
        except Exception as e: text, res["reason"] = None, f"the file could not be read ({type(e).__name__})"
        if text is not None:
            res["ok"], res["reason"], res["signals"] = judge(text)
            if res["ok"]: Path(work, "resume.txt").write_text(text, encoding="utf-8")
    out(work, "check.json", res)
    print(("Resume check PASSED: " if res["ok"] else "FAILED: not a resume - ") + res["reason"])
    return 0 if res["ok"] else 1

# ---- 2. resume facts + the research-built titles (no AI) -----------------------------------------------------------------
def prepare(work):
    scan, model, titles, _, _ = engine(work)
    import resume_facts
    f = resume_facts.facts(Path(work, "resume.txt").read_text(encoding="utf-8"), {})
    prof = {**f, "_what": "Resume facts (resume_facts.py; every value cites its resume line in evidence).", "_read": dt.date.today().isoformat()}
    out(work, "profile.json", prof)
    tl = titles.build(prof)
    out(work, "titles_all.json", tl)
    summary = {k: prof.get(k) for k in ("years_it_experience", "certs_have", "certs_in_progress", "degree", "degree_done_date", "home")}
    out(work, "prepare.json", {"facts": summary, "titles": [{"title": t["title"], "keyword": t["keyword"]} for t in tl["titles"]]})
    print(f"Resume facts read: {summary['years_it_experience']} yrs IT experience, certs {', '.join(summary['certs_have'] or []) or 'none'}"
          f"{' (in progress: ' + ', '.join(summary['certs_in_progress']) + ')' if summary['certs_in_progress'] else ''}; {len(tl['titles'])} titles built from it")
    return 0

# ---- 3. Claude's title suggestions (the only AI step; the user chooses, the title rule filters) ---------------------------
PROMPT = """You match a resume to job titles. Read the RESUME below. List up to 10 job titles this person has a realistic chance of
being hired for now, judged only from what the resume shows: degree and its date, certifications held or in progress, years
and kind of work experience, and skills. Best fit first. Cybersecurity and IT jobs only. Entry or early-career level only:
never Senior, Lead, Principal, Staff, Manager, Director, Architect, Officer, Intern or Internship. For each title give up to
4 other names employers use for the same job. Reply with JSON only, no other text:
{"titles":[{"title":"...","why":"one short line naming the resume facts it rests on","similar":["...","..."]}]}"""

def parse_suggestions(raw, title_ok):
    """Claude's reply -> ([{title, why, similar}], [dropped]). Only titles and names that pass the engine's title rule stay."""
    m = re.search(r"\{.*\}", raw or "", re.S)
    data = json.loads(m.group(0)) if m else {}
    keep, dropped, seen = [], [], set()
    for x in (data.get("titles") or [])[:10]:
        t = re.sub(r"\s+", " ", str(x.get("title") or "")).strip()[:80]
        if not t or t.lower() in seen: continue
        if not title_ok(t): dropped.append(t); continue
        seen.add(t.lower())
        sim = [s for s in (re.sub(r"\s+", " ", str(s)).strip()[:80] for s in (x.get("similar") or [])[:4]) if s and title_ok(s) and s.lower() not in seen]
        keep.append({"title": t, "why": str(x.get("why") or "")[:160], "similar": sim})
    return keep, dropped

def suggest(work):
    scan, *_ = engine(work)
    exe = shutil.which("claude"); res = {"ai": False, "titles": [], "dropped": []}
    if not exe: res["note"] = "Claude Code is not installed, so the titles come from the research list only"
    else:
        text = Path(work, "resume.txt").read_text(encoding="utf-8")[:20000]
        with tempfile.TemporaryDirectory() as tmp:            # an empty folder: Claude sees nothing but this prompt
            try:
                r = subprocess.run([exe, "-p", "Follow the instructions in the input.", "--output-format", "json", "--model", "sonnet", "--max-turns", "1"],
                                   input=PROMPT + "\n\nRESUME:\n" + text, capture_output=True, text=True, encoding="utf-8", cwd=tmp, timeout=300,
                                   env={k: v for k, v in os.environ.items() if k not in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN")})  # account login, never API billing
                reply = json.loads(r.stdout or "{}")
                if reply.get("is_error") or r.returncode:
                    msg = str(reply.get("result") or r.stderr or r.stdout)[:200]
                    res["note"] = ("Claude Code is not logged in (run: claude, then log in)" if re.search(r"log ?in|api key|auth", msg, re.I)
                                   else f"Claude did not answer ({msg.strip()})")
                else:
                    res["titles"], res["dropped"] = parse_suggestions(reply.get("result"), scan.title_ok); res["ai"] = bool(res["titles"])
                    res["note"] = f"{len(res['titles'])} titles suggested by Claude from your resume" + \
                                  (f"; {len(res['dropped'])} dropped by the title rule ({', '.join(res['dropped'][:3])})" if res["dropped"] else "")
            except (subprocess.TimeoutExpired, OSError, ValueError) as e:
                res["note"] = f"Claude could not be reached ({type(e).__name__})"
    out(work, "suggest.json", res); print(res["note"])
    return 0

# ---- 4. ZIP -> town ----------------------------------------------------------------------------------------------------
def geo(z, work):
    import zipcodes
    rows = [r for r in (zipcodes.matching(z) if re.fullmatch(r"\d{5}", z or "") else []) if r.get("lat")]
    res = ({"ok": True, "zip": z, "city": rows[0]["city"].title(), "state": rows[0]["state"], "lat": float(rows[0]["lat"]), "lon": float(rows[0]["long"])}
           if rows else {"ok": False, "reason": "not a US ZIP code"})
    out(work, "geo.json", res); print(f"ZIP {z}: {res['city']}, {res['state']}" if res["ok"] else f"ZIP {z}: {res['reason']}")
    return 0 if res["ok"] else 1

# ---- 5. settings -> the run's overrides + titles --------------------------------------------------------------------------
def overrides(s, base_include):
    """settings.json -> overrides.json for the engine (pure arithmetic; model.py holds the drive-time constants)."""
    import model
    town = f"{s['city']}, {s['state']}"; full = {v: k.title() for k, v in _STATE_NAMES().items()}.get(s["state"].lower(), s["state"])
    cmax = 0 if s.get("remote_only") else int(s["commute_max"]); miles = model.miles_for_minutes(max(cmax, 10))
    pick = lambda opts: next((o for o in opts if o >= miles), opts[-1])   # noqa: E731
    custom = [t["title"] for t in s["titles"] if t.get("custom")]
    ov = {"origin": [s["lat"], s["lon"]], "geocode": True, "soft_limits": True, "commute_minutes": {}, "max_commute_minutes": max(cmax, 1),
          "remote_ok": bool(s.get("remote_ok") or s.get("remote_only")), "remote_only": bool(s.get("remote_only")),
          "preferences": {"max_commute_minutes": max(cmax, 1), "min_commute_minutes": s.get("commute_min") or None, "pay_min": s.get("pay_min"),
                          "pay_max": s.get("pay_max"), "max_posting_age_days": int(s["max_age_days"]), "require_requirements_section": True},
          "model": {"commute": {"max_minutes": max(cmax, 1)}},
          "layer1": {"areas": [town], "allowed_states": STATES},
          "layer4": {"sites": SITES, "linkedin": {"distance": pick([10, 25, 50, 100])},
                     "dice": {"center": town, "radius_miles": miles, "per_query": 5, "per_query_remote": 3},
                     "glassdoor": {"center": town, "radius": pick([5, 10, 15, 25, 50, 100])}},
          "layer2": {"queries": ([] if s.get("remote_only") else [{"LocationName": f"{s['city']}, {full}", "Radius": miles, "JobCategoryCode": "2210"}])
                                + ([{"JobCategoryCode": "2210", "RemoteIndicator": "True"}] if s.get("remote_ok") or s.get("remote_only") else [])}}
    if custom: ov["include"] = base_include + [re.escape(t.lower()).replace("\\ ", " ") for t in custom]   # a typed title counts as an IT title
    return ov

def _STATE_NAMES():
    names = ("alabama alaska arizona arkansas california colorado connecticut delaware florida georgia hawaii idaho illinois indiana iowa kansas "
             "kentucky louisiana maine maryland massachusetts michigan minnesota mississippi missouri montana nebraska nevada new~hampshire "
             "new~jersey new~mexico new~york north~carolina north~dakota ohio oklahoma oregon pennsylvania rhode~island south~carolina "
             "south~dakota tennessee texas utah vermont virginia washington west~virginia wisconsin wyoming district~of~columbia").split()
    return {n.replace("~", " "): a for n, a in zip(names, STATES)}

def search_names(s, all_titles, titles_mod, title_ok):
    """Each chosen title + the other names for the same job: Claude's 'similar' names (rule-checked) and, mechanically, every
    research title with the same search keyword (e.g. Help Desk Technician -> IT Support Specialist, Desktop Support...)."""
    fam = {}
    for t in all_titles: fam.setdefault(t["keyword"], []).append(t["title"])
    names, seen = [], set()
    def add(n, src):
        if n and n.lower() not in seen and (title_ok(n) or src == "typed by you"):
            seen.add(n.lower()); names.append({"title": n, "keyword": titles_mod.keyword(n), "level": 0, "sources": [src]})
    for t in s["titles"]: add(t["title"], "typed by you" if t.get("custom") else "chosen")
    n_chosen = len(names)
    for t in s["titles"]:
        for x in t.get("similar") or []: add(x, f"other name for {t['title']} (Claude)")
        for x in fam.get(titles_mod.keyword(t["title"]), []): add(x, f"other name for {t['title']} (same job family)")
    return names, n_chosen

def setup_run(work):
    s = json.loads(Path(work, "settings.json").read_text(encoding="utf-8"))
    base = json.loads((HERE / "criteria.json").read_text(encoding="utf-8"))["include"]
    out(work, "overrides.json", overrides(s, base))
    scan, model, titles, layer4, layer2 = engine(work)
    allt = json.loads(Path(work, "titles_all.json").read_text(encoding="utf-8"))["titles"]
    names, n_chosen = search_names(s, allt, titles, scan.title_ok)
    packed = titles.pack(names)
    out(work, "titles.json", packed); scan.TITLES = layer4.T = packed      # the engine read titles before they existed
    return s, scan, layer4, layer2, names, n_chosen

def estimate(work):
    s, scan, layer4, layer2, names, n_chosen = setup_run(work)
    runs = layer4.plan("full"); usd = round(sum(layer4.cost(r[0], r[2]) for r in runs), 2)
    try: used, end = layer4.usage(); used = round(used, 2)
    except Exception as e: used, end = None, str(e)[:120]
    res = {"searches": len(runs), "usd": usd, "used": used, "cap": layer4.L4["monthly_cap_usd"], "resets": end,
           "names": len(names), "chosen": n_chosen, "usajobs": layer2.enabled()}
    out(work, "estimate.json", res)
    print(f"{n_chosen} titles + {len(names) - n_chosen} other names for the same jobs -> {len(runs)} job-site searches"
          + (" + USAJOBS (free)" if res["usajobs"] else "") + f", about ${usd:.2f} of Apify credit"
          + (f" (${used:.2f} of ${res['cap']:.2f} used this month)" if used is not None else f" (Apify usage unknown: {end})"))
    return 0

# ---- 6. the run -> the Markdown list ----------------------------------------------------------------------------------------
PLAIN = {"title": "title not in the job list", "commute": "too far / location unknown", "state": "location not readable",
         "seen before": "seen before", "expired": "expired or closed", "no description (requirements can't be read)": "no description"}

def cell(x): return str(x if x is not None else "").replace("|", "/").replace("\n", " ").strip()
def url(u): return str(u or "").replace(" ", "%20").replace("(", "%28").replace(")", "%29").replace("|", "%7C")

def write_md(path, s, jobs, raw, why, n_names, n_chosen, used_note):
    mc, ms = s.get("min_chance", 60), s.get("min_score", 50)
    jobs = sorted(jobs, key=lambda j: (-j["score"], -j["chance"]))
    shown = [j for j in jobs if j["chance"] > mc and j["score"] > ms]
    now = dt.datetime.now()
    L = [f"# Job Hunt - {now:%A, %B} {now.day}, {now:%Y, %I:%M %p}", "",
         f"**Resume:** {cell(s.get('resume_name'))} | **From:** ZIP {s['zip']} ({s['city']}, {s['state']}) | **Commute:** {s['commute_label']} | "
         f"**Pay:** {s['pay_label']} | **Posted within:** {s['age_label']} | **Remote jobs:** {'only' if s.get('remote_only') else 'included' if s.get('remote_ok') else 'not included'}",
         f"**Titles searched:** {n_chosen} you chose + {n_names - n_chosen} other names for the same jobs", "",
         f"**{len(shown)} jobs** have Chance above {mc} and Score above {ms} (from {len(jobs)} that passed the rules, out of {raw} search results). "
         "Best first. Every number is fixed math; no AI scored anything.", "",
         "| # | Job title | Chance | Score | Commute | Pay | Posted | Required met | Path | Link |", "|---|---|---|---|---|---|---|---|---|---|"]
    for i, j in enumerate(shown, 1):
        soft = " ".join(j.get("soft") or [])
        com = "remote (100)" if not j["commute"] else f"{j['commute']} min, {j['onsite_days']} d/wk ({j['commute_score']}" + \
              (", over your max" if "over your maximum" in soft else "") + ")"
        pay = j["pay_text"].replace(" (est. BLS)", " est.") + f" ({j['pay_score']}" + (", under your min" if "pay under" in soft else "") + ")"
        age = f"{(dt.date.today() - j['posted']).days} d ago" if isinstance(j.get("posted"), dt.date) else "date unknown"
        req = re.match(r"Required (\d+/\d+)", j.get("met") or "")
        L.append(f"| {i} | {cell(j['title'])} - {cell(j['company'])} - {cell(j['location'])} | {j['chance']} | {j['score']} | {cell(com)} | "
                 f"{cell(pay)} | {age} | {req.group(1) if req else 'none listed'} | {j['path']} | [Open listing]({url(j['link'])}) |")
    if not shown: L.append("| | No job cleared both bars this time. | | | | | | | | |")
    below = len(jobs) - len(shown); zero = sum(1 for j in jobs if j["chance"] == 0)
    L += ["", "**How to read it**",
          "- **Chance** (0-100) = how likely the job is still open (half-life 39 days, SHRM) x how much of its REQUIRED list your resume meets "
          "(x0.5 per missing item; years short on a curve; 0 if it requires something you don't have, like a clearance). It is not a hire probability.",
          "- **Score** (1-100) = 0.5 x Chance + 0.2 x Pay + 0.15 x Path + 0.15 x Commute. Higher pay and a shorter commute score higher. A job farther than "
          "your commute max or paying under your pay min is not removed: that part just scores lower.",
          "- **Commute** = estimated drive minutes (map distance x 1.3 for roads at 55 mph + 5 min) and days on site; (score). **Pay** = posted pay, "
          "or ~ the BLS 10th-percentile estimate for that job type; (score = share of IT jobs that pay less). **Path** = how much the job builds "
          "security skills (0-100).", "",
          f"**Left out:** {below} jobs scored at or below the bars ({zero} of them need something your resume doesn't show). "
          + "Before scoring: " + ", ".join(f"{PLAIN.get(k, k)} {v}" for k, v in sorted(why.items(), key=lambda kv: -kv[1])[:8]) + ".",
          "", f"*{used_note}*"]
    Path(path).write_text("\n".join(L) + "\n", encoding="utf-8")
    return shown

def run(work, md):
    s, scan, layer4, layer2, names, n_chosen = setup_run(work)
    os.environ["JOBHUNT_PROGRESS"] = "1"
    st = {"seen_ids": {}}
    if int(s["max_age_days"]) <= 7: st["l4"] = {"last_ok": dt.date.today().isoformat()}   # a 7-day limit: search the last week only
    jobs, why, notes, raw = [], {}, [], 0
    try:
        j4, w4, n4 = layer4.fetch(st, "weekly" if st.get("l4") else "full"); jobs += j4; notes += n4
        for k, v in w4.items(): why[k] = why.get(k, 0) + v
    except layer4.Stop as e:
        out(work, "result.json", {"ok": False, "error": str(e)}); print(f"ERROR: {e}"); return 2
    if layer2.enabled():
        print("  searching USAJOBS (federal jobs, free)...", flush=True)
        try:
            j2, w2 = layer2.fetch(st, "full")[:2]; jobs += j2
            for k, v in w2.items(): why[k] = why.get(k, 0) + v
        except Exception as e: notes.append(f"USAJOBS failed ({type(e).__name__}: {str(e)[:100]})")
    raw = len(st["seen_ids"])
    best = {}
    for j in jobs:                                               # the same job on two sites: keep the higher score
        k = (re.sub(r"\W+", " ", j["company"].lower()).strip(), re.sub(r"\W+", " ", j["title"].lower()).strip())
        if k not in best or j["score"] > best[k]["score"]: best[k] = j
    try: used, _ = layer4.usage(); used_note = f"Apify: ${used:.2f} of ${layer4.L4['monthly_cap_usd']:.2f} used this month."
    except Exception: used_note = "Apify usage could not be read."
    shown = write_md(md, s, list(best.values()), raw, why, len(names), n_chosen, used_note)
    res = {"ok": True, "shown": len(shown), "passed": len(best), "raw": raw, "md": str(md), "notes": notes}
    out(work, "result.json", res)
    print(f"Done: {len(shown)} jobs listed (Chance > {s.get('min_chance', 60)} and Score > {s.get('min_score', 50)}) "
          f"from {len(best)} that passed the rules, out of {raw} results.")
    return 0

# ---- self-test (offline) -------------------------------------------------------------------------------------------------
def selftest():
    ok = lambda c, m: print(("PASS " if c else "FAIL ") + m) or c          # noqa: E731
    resume = ("Alex Rivera\nalex.rivera@example.com | Springfield, IL\nSUMMARY\nIT support technician.\n"
              "EXPERIENCE\nIT Support Technician, Acme Corp, Jan 2023 - Present\n- Resolved 40 tickets a week in ServiceNow; Active Directory, "
              "Windows 11, Microsoft 365\nEDUCATION\nB.S. Information Technology, Example State University, May 2022\nCERTIFICATIONS\n"
              "CompTIA A+ (2023); CompTIA Network+ (2024)\nSKILLS\nWindows, Linux, networking, TCP/IP, PowerShell, Splunk basics\n" + "Helped users daily. " * 30)
    a, why_a, sig = judge(resume)
    b, why_b, _ = judge("Grocery list\nmilk eggs bread\n" + "apples " * 200)
    c, why_c, _ = judge("Dear hiring manager,\nI am writing to apply. Contact me at alex.rivera@example.com.\n" + "I am a great fit for this role. " * 40 + "\n2026")
    res = [ok(a and sig["headings"] == ["certifications", "education", "experience", "skills", "summary"], f"a resume passes the fixed rules ({why_a}, {sig['headings']})"),
           ok(not b and "email" in why_b and "heading" in why_b, f"a grocery list fails ({why_b[:60]}...)"),
           ok(not c and "heading" in why_c, "a cover letter fails (no resume section headings)")]
    fake = 'Sure:\n```json\n{"titles":[{"title":"SOC Analyst I","why":"A+ and Network+","similar":["Security Operations Center Analyst","Senior SOC Analyst"]},' \
           '{"title":"IT Security Manager","why":"x","similar":[]},{"title":"Help Desk Technician","why":"2 yrs support","similar":["Service Desk Analyst"]}]}\n```'
    rule = lambda t: bool(re.search(r"soc\b|security operations|help desk|service desk", t, re.I)) and not re.search(r"senior|manager", t, re.I)  # noqa: E731
    keep, dropped = parse_suggestions(fake, rule)
    res.append(ok([k["title"] for k in keep] == ["SOC Analyst I", "Help Desk Technician"] and dropped == ["IT Security Manager"]
                  and keep[0]["similar"] == ["Security Operations Center Analyst"], "Claude's picks are filtered by the title rule (manager / senior names dropped)"))
    s = {"zip": "62701", "city": "Springfield", "state": "IL", "lat": 39.80, "lon": -89.65, "commute_min": 5, "commute_max": 60, "remote_ok": True,
         "pay_min": 50000, "pay_max": None, "max_age_days": 120, "titles": [{"title": "Help Desk Technician"}, {"title": "Data Analyst", "custom": True}]}
    ov = overrides(s, ["help desk"])
    res.append(ok(ov["layer4"]["dice"]["radius_miles"] == 39 and ov["layer4"]["glassdoor"]["radius"] == 50 and ov["layer4"]["linkedin"]["distance"] == 50
                  and ov["layer2"]["queries"][0]["LocationName"] == "Springfield, Illinois" and ov["soft_limits"] and ov["include"] == ["help desk", "data analyst"],
                  "settings -> overrides: 60 min = 39-mile radius, nearest site radius at or above it, typed title counts as a job title"))
    ro = overrides(dict(s, remote_only=True), [])
    res.append(ok(ro["remote_only"] and ro["layer2"]["queries"] == [{"JobCategoryCode": "2210", "RemoteIndicator": "True"}], "Remote only: no area searches"))
    import types
    tm = types.SimpleNamespace(keyword=lambda t: "help desk" if re.search("help desk|desktop|support", t, re.I) else t.lower())
    allt = [{"title": "Help Desk Technician", "keyword": "help desk"}, {"title": "Desktop Support Technician", "keyword": "help desk"},
            {"title": "SOC Analyst", "keyword": "SOC"}]
    names, n = search_names({"titles": [{"title": "Help Desk Technician", "similar": ["Service Desk Analyst"]}]}, allt, tm, lambda t: True)
    res.append(ok(n == 1 and [x["title"] for x in names] == ["Help Desk Technician", "Service Desk Analyst", "Desktop Support Technician"],
                  "one chosen title also searches its other names (Claude's + same job family)"))
    today = dt.date.today()
    mk = lambda t, ch, sc: dict(title=t, company="Acme", location="Springfield, IL", chance=ch, score=sc, commute=20, onsite_days=5, commute_score=78,  # noqa: E731
                                pay_text="$70,000", pay_score=30, posted=today - dt.timedelta(days=10), met="Required 2/3 met", path=80, link="https://x.example/a b", soft=[])
    tmp = Path(tempfile.mkdtemp()); md = tmp / "t.md"
    shown = write_md(md, dict(s, resume_name="r.pdf", commute_label="5m - 1H", pay_label="Any pay", age_label="4 months"),
                     [mk("A", 83, 71.2), mk("B", 60, 70), mk("C", 90, 50),
                      dict(mk("D", 61, 50.1), soft=["commute over your maximum", "pay under your minimum: Pay x0.85"], pay_text="~$42,560 (est. BLS)", pay_score=3)], 40, {"title": 30}, 3, 1, "Apify: $1.00 of $4.50")
    txt = md.read_text(encoding="utf-8")
    res.append(ok([j["title"] for j in shown] == ["A", "D"] and "| 1 | A - Acme - Springfield, IL | 83 | 71.2 | 20 min, 5 d/wk (78) | $70,000 (30) | 10 d ago | 2/3 | 80 | [Open listing](https://x.example/a%20b) |" in txt
                  and "| 2 | D - Acme - Springfield, IL | 61 | 50.1 | 20 min, 5 d/wk (78, over your max) | ~$42,560 est. (3, under your min) |" in txt,
                  "the list shows only Chance > 60 and Score > 50, with every metric's data per job"))
    print("ALL PASS" if all(res) else "SELFTEST FAILED"); return 0 if all(res) else 1

if __name__ == "__main__":
    fn = {"check": lambda: check(ARGS[0], ARGS[1]), "prepare": lambda: prepare(ARGS[0]), "suggest": lambda: suggest(ARGS[0]),
          "geo": lambda: geo(ARGS[0], ARGS[1]), "estimate": lambda: estimate(ARGS[0]), "run": lambda: run(ARGS[0], ARGS[1]), "selftest": selftest}
    if CMD not in fn: sys.exit(__doc__)
    sys.exit(fn[CMD]())
'@
$Files['scan.py'] = @'
#!/usr/bin/env python3
"""JOB HUNT ENGINE (the user 2026-11-19). The shared scorer + Notion writer for every layer (README.md). The direct reading of
employers' Workday / Oracle feeds below (companies.json) is NOT used (bot protection, README "Not used"). It keeps security / IT
jobs within 90 minutes of the home town, scores each one with the user's point system (criteria.json + profile.json) and adds every NEW
job to the Notion database "Jobs sector" (bottom of "To-Do List And Phases"), best score first. No Claude, no tokens.

Start / stop: the engine runs only while projects/job-hunt/RUNNING exists ("/job-hunt start" creates it, "/job-hunt stop"
deletes it). GitHub Actions checks every 2 hours (.github/workflows/job-scan.yml).

Points (0-100 each): 0.5 Chance + 0.2 Pay + 0.15 Path + 0.15 Commute. THE MATH IS IN model.py (the user 2026-11-20); every
constant is in criteria.json "model" with its source. requirements() reads the posting's REQUIRED section into items:
met / missing (Stretch) / after a cert the user is studying for / deal-breaker (Not yet). No judged points anywhere.
  fit      Notion "Fit": Qualifies now / Stretch / After Security+ / After Network+ / Not yet
  met      Notion "Met": required items met of total, what is missing, preferred met of total

  python projects/job-hunt/scan.py --dry-run    scan + score + LATEST.md, no Notion, no seen.json
  python projects/job-hunt/scan.py              same + add new jobs to Notion (env NOTION_TOKEN; database id in notion.json)
"""
import concurrent.futures as cf, datetime as dt, html, json, os, re, sys, time, urllib.parse, urllib.request
from pathlib import Path

import safe

HERE = Path(__file__).resolve().parent
# JOBHUNT_RUN_DIR to its own folder (its resume facts, titles, results, optional overrides.json) and never touches the engine's files.
RUN = Path(os.environ["JOBHUNT_RUN_DIR"]).resolve() if os.environ.get("JOBHUNT_RUN_DIR") else HERE
C = json.load(open(HERE / "criteria.json", encoding="utf-8"))
_PF = next((d / "profile.json" for d in (RUN, HERE) if (d / "profile.json").exists()), None)
P = json.load(open(_PF, encoding="utf-8")) if _PF else {}         # none yet: the PowerShell tool writes it from the chosen resume
def _merge(a, b):
    for k, v in b.items():
        if isinstance(v, dict) and isinstance(a.get(k), dict): _merge(a[k], v)
        else: a[k] = v
OVERRIDES = json.load(open(RUN / "overrides.json", encoding="utf-8")) if (RUN / "overrides.json").exists() else {}
_merge(C, {k: v for k, v in OVERRIDES.items() if not k.startswith("_")})
if "max_commute_minutes" in OVERRIDES: C.setdefault("preferences", {})["max_commute_minutes"] = OVERRIDES["max_commute_minutes"]   # a comb's commute limit wins
TITLES = json.load(open(RUN / "titles.json", encoding="utf-8")) if (RUN / "titles.json").exists() else None
sys.path.insert(0, str(HERE)); import model                       # noqa: E402  the scoring math
model.M = C["model"]; model.compile_terms()
CO = json.load(open(HERE / "companies.json"))["companies"] if (HERE / "companies.json").exists() else []   # the PowerShell tool ships without it
SEEN_F = HERE / "seen.json"; SEEN = json.load(open(SEEN_F)) if SEEN_F.exists() else {}
DRY = "--dry-run" in sys.argv
UA = {"User-Agent": "Mozilla/5.0", "Accept": "application/json", "Content-Type": "application/json", "Accept-Language": "en-US"}
STATS = {"fail": 0}
GAP = 1.0                                   # seconds between requests to the same job-system server
rx = lambda pats: re.compile("|".join(pats), re.I)
INC, EXC = rx(C["include"]), rx(C["exclude"])
TRACKS = {k: (rx(v["match"]), v) for k, v in C["tracks"].items()}
CM = C["commute_minutes"]; TODAY = dt.date.today(); W = C["weights"]

def http(url, body=None, tries=4):
    """Polite fetch: browser-like headers; on 429 (too many requests) or a network error wait 5s, 15s, 40s and retry."""
    for i in range(tries):
        try:
            req = urllib.request.Request(url, data=json.dumps(body).encode() if body is not None else None, headers=UA,
                                         method="POST" if body is not None else "GET")
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.loads(r.read().decode())
        except Exception as e:
            STATS["fail"] += 1
            if i == tries - 1: return None
            time.sleep((5, 15, 40)[i] if "429" in str(e) else 2)

def title_ok(t): return bool(INC.search(t)) and not EXC.search(t)   # THE GOAL's category + level gate (titles.py uses it too)
def track(t): return next(((k, v) for k, (r, v) in TRACKS.items() if r.search(t)), ("Other", {}))
FIN_NAMES = rx(C["employer_filter"]["financial_names"]); FIN_TEXT = rx(C["employer_filter"]["financial_text"])
def clean(s):
    """HTML -> text, keeping one line per bullet / paragraph (the requirement check reads line by line)."""
    s = re.sub(r"(?i)<\s*(br|/p|/li|li|/div|/h\d|/tr)\b[^>]*>", "\n", s or "")
    s = html.unescape(re.sub(r"<[^>]+>", " ", s))
    return re.sub(r"[ \t\r\f\v]+", " ", re.sub(r"\s*\n\s*", "\n", s)).strip()

STATE_ABBR = dict(zip(
    "alabama alaska arizona arkansas california colorado connecticut delaware florida georgia hawaii idaho illinois indiana iowa "
    "kansas kentucky louisiana maine maryland massachusetts michigan minnesota mississippi missouri montana nebraska nevada "
    "new_hampshire new_jersey new_mexico new_york north_carolina north_dakota ohio oklahoma oregon pennsylvania rhode_island "
    "south_carolina south_dakota tennessee texas utah vermont virginia washington west_virginia wisconsin wyoming "
    "district_of_columbia".replace("_", "~").split(),
    "al ak az ar ca co ct de fl ga hi id il in ia ks ky la me md ma mi mn ms mo mt ne nv nh nj nm ny nc nd oh ok or pa ri sc sd tn tx "
    "ut vt va wa wv wi wy dc".split()))
STATE_ABBR = {k.replace("~", " "): v for k, v in STATE_ABBR.items()}          # "new jersey" -> "nj", every state + DC
ORIGIN = tuple(C.get("origin") or (39.6068, -75.8333))
_GEO = {}

def drive_estimate(lat, lon):
    """Minutes from home (ORIGIN) estimated from the map distance: straight line x 1.3 for roads, at 55 mph, + 5 minutes."""
    import math
    la1, lo1, la2, lo2 = map(math.radians, (ORIGIN[0], ORIGIN[1], float(lat), float(lon)))
    miles = 3958.8 * 2 * math.asin(math.sqrt(math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2))
    return model.drive_minutes(miles)

def place_coords(loc):
    """"City, ST" -> (lat, lon) = the mean of that town's ZIP centres (the zipcodes package, US Postal data); None when the
    package is missing or the town is unknown. Only runs that set "geocode" use it (the PowerShell tool)."""
    m = re.match(r"\s*([^,]+),\s*([A-Za-z .]+?)\s*(?:\d{5})?\s*$", loc or "")
    if not m: return None
    city, st = m.group(1).strip().lower(), m.group(2).strip().lower(); st = STATE_ABBR.get(st, st)
    key = (city, st)
    if key not in _GEO:
        try:
            import zipcodes
            z = [r for r in zipcodes.filter_by(city=m.group(1).strip().title(), state=st.upper()) if r.get("lat")]
            _GEO[key] = (sum(float(r["lat"]) for r in z) / len(z), sum(float(r["long"]) for r in z) / len(z)) if z else None
        except Exception:
            _GEO[key] = None
    return _GEO[key]

def commute2(locs, remote, coords=()):
    """-> (minutes or None, label or None, estimated?). The commute table first (full state names count too: "Springfield,
    Illinois" = "springfield, il"); a town not in the table is estimated from its map location when the posting gives one
    (kept only within the table's 90-minute limit); then US remote."""
    best = None
    for l in locs:
        ll = (l or "").lower()
        for full, ab in STATE_ABBR.items(): ll = re.sub(rf",\s*{full}\b", f", {ab}", ll)
        for city, m in CM.items():
            if city in ll and (best is None or m < best): best = m
    limit = (C.get("preferences") or {}).get("max_commute_minutes") or C.get("max_commute_minutes") or max(CM.values(), default=90)
    if C.get("soft_limits"): limit = float("inf")                # PowerShell tool: past the limit = a lower Commute score, never dropped
    if C.get("remote_only"): limit = -1                             # only US remote jobs count
    if not coords and C.get("geocode"): coords = [g for g in (place_coords(l) for l in locs) if g]
    if best is not None: return (best, None, False) if best <= limit else (None, None, False)
    for c in coords or ():
        try: m = drive_estimate(c[0], c[1])
        except (TypeError, ValueError, IndexError): continue
        if m <= limit and (best is None or m < best): best = m
    if best is not None: return best, None, True
    if remote and C.get("remote_ok") and any(re.search(r"united states|\busa?\b|remote", (l or ""), re.I) for l in locs):
        return 0, "US remote", False
    return None, None, False

def commute(locs, remote, coords=()):
    m, label, _ = commute2(locs, remote, coords); return m, label

def posted_date(s):
    s = (s or "").lower()
    if "today" in s: return TODAY
    if "yesterday" in s: return TODAY - dt.timedelta(days=1)
    m = re.search(r"(\d+)\+? days? ago", s)
    return TODAY - dt.timedelta(days=int(m.group(1))) if m else None

def pay_from(text):
    t = text.replace("–", "-").replace("—", "-")
    for a, b in re.findall(r"\$?\s?(\d{1,3}(?:,\d{3})+|\d+(?:\.\d+)?)\s*(?:k\b)?\s*(?:-|to)\s*\$?\s?(\d{1,3}(?:,\d{3})+|\d+(?:\.\d+)?)", t):
        lo, hi = float(a.replace(",", "")), float(b.replace(",", ""))
        if 15 <= lo <= 150 and 15 <= hi <= 150 and re.search(r"hour|hourly|/hr", t, re.I): lo, hi = lo * 2080, hi * 2080
        if 25000 <= lo <= 400000 and lo <= hi <= 450000: return (lo + hi) / 2
    return None

# Splits a posting into pieces (lines, sentences, bullets) and labels each one required / preferred / other from the
# headings above it ("Qualifications" = required, "Preferred" = preferred, "Responsibilities" / "Benefits" = other) and its
# own words ("required", "must" vs "preferred", "a plus"). Text before any heading counts only when it says "required" or
CERT_RX = {n: re.compile(r, re.I) for n, r in {
    "A+": r"\ba\+|comptia a plus", "ITIL": r"\bitil\b", "Network+": r"\bnetwork\s?\+|\bnet\+|network plus",
    "Security+": r"\bsecurity\s?\+|\bsec\+|security plus", "CySA+": r"\bcysa\b\+?", "PenTest+": r"\bpentest\s?\+",
    "Linux+": r"\blinux\s?\+", "CASP+/SecurityX": r"\bcasp\b\+?|\bsecurityx\b", "CCNA": r"\bccna\b", "CCNP": r"\bccnp\b",
    "CISSP": r"\bcissp\b", "CISA": r"\bcisa\b(?=[^\n.;]*(certif|auditor))|certified information systems auditor",
    "CISM": r"\bcism\b", "SSCP": r"\bsscp\b", "CEH": r"\bceh\b|certified ethical hacker",
    "GIAC": r"\bgiac\b|\bgsec\b|\bgcih\b|\bgcia\b|\bgpen\b", "OSCP": r"\boscp\b", "AWS cert": r"\baws certified\b",
    "Azure cert": r"\b(az|sc)-\d{3}\b", "Microsoft cert": r"\bmcsa\b|\bmcse\b|\bmd-102\b|\bms-102\b"}.items()}
PIECES = re.compile(r"\n+|(?<=[.;!?])\s+|\s*[•·▪●◦]\s*|(?=\b(?:preferred|desired|minimum|basic|required) (?:qualifications|skills|requirements|experience)\b)", re.I)
HEAD_PREF = re.compile(r"^\W*(preferred|desired|desirable|additional|bonus|nice[- ]to[- ]have)\b", re.I)
HEAD_OTHER = re.compile(r"^\W*(key responsibilities|responsibilities|what you('ll| will) do|duties|essential (duties|functions)|job (summary|description)|"
                        r"about (us|the (role|team|company|job|position))|benefits|perks|compensation|pay (range|transparency)|salary|"
                        r"equal (opportunity|employment)|eeo|our (company|culture|benefits|mission))\b", re.I)
HEAD_REQ = re.compile(r"^\W*((minimum|basic|required|key|essential|must[- ]have)\s+)?(qualifications|requirements|what you('ll| will)? (need|bring)|"
                      r"who you are|what we('re| are) looking for|skills (and|&) (experience|qualifications)|education|experience|you have)\b", re.I)
PREF_W = re.compile(r"\b(preferred|preference|(is|are|be|considered) a (big )?plus|desired|desirable|nice to have|bonus|ideally|advantageous|beneficial)\b", re.I)
REQ_W = re.compile(r"\b(required|requires?|requirement|must|minimum|at least|mandatory|necessary)\b", re.I)
DEG = re.compile(r"bachelor|baccalaureate|\bb\.?s\.? (degree|in)\b|\bb\.?a\.? (degree|in)\b|\b(four|4)[- ]year (college |university )?degree|"
                 r"undergraduate degree|college degree|associate'?s? degree|\bdegree (in|required)\b", re.I)
MASTER = re.compile(r"master'?s (degree|in)\b|\bm\.?s\.? in\b|\bmba\b|graduate degree", re.I)
STUDENT_OK = re.compile(r"pursuing|currently enrolled|enrolled in|working toward|expected graduation|anticipated graduation|recent graduate|"
                        r"(soon to|will) (graduate|complete)|in progress|graduating", re.I)
EQUIV = re.compile(r"or equivalent|substitut|equivalent (work |professional |military )?experience|in lieu of|combination of (education|experience)|"
                   r"or (relevant|related|comparable) (work )?experience", re.I)
LATER = re.compile(r"within \d+ (days|weeks|months)|(after|of|upon|from) (hire|start|employment|onboarding|date of hire)|"
                   r"(able|ability|willing(ness)?) to obtain|obtain(ed)? (within|by|after)", re.I)
ALTS = re.compile(r"\bor\b|one of|any of|such as|e\.g\.|equivalent|similar|following", re.I)
DOD = re.compile(r"\bia([tm])\s*(level\s*)?(iii|ii|i|1|2|3)\b|\b8570\b|\b8140\b", re.I)
YEARS = re.compile(r"(\d{1,2})\s*\+?\s*(?:(?:-|–|—|to)\s*\d{1,2}\s*)?(?:or more\s*)?(?:years?|yrs?)\b", re.I)
YEARS_NOT = re.compile(r"\bago\b|founded|history|served|serving|anniversary|in business|of service|tenure|\bold\b|warranty|retention|record", re.I)
ALT_YEARS = re.compile(r"\bor\b[^.;\n]{0,40}?(\d{1,2})\s*\+?\s*(?:-\s*\d{1,2}\s*)?years?", re.I)
REQ_SIGNS = re.compile(r"\byears?\b|degree|diploma|bachelor|certif|experience|qualification|requirement|clearance|skills", re.I)
DEG_OR_MASTER = re.compile(r"(bachelor'?s?|\bb\.?s\.?|\bb\.?a\.?|undergraduate)[^.;\n]{0,40}?\bor\b[^.;\n]{0,15}?(master'?s?|\bm\.?s\.?|graduate)", re.I)
LEVEL2 = re.compile(r"\bii\b|\blevel (2|ii)\b|\btier (2|ii)\b|\bintermediate\b", re.I)
CLR_WORD = re.compile(r"clearance|ts/sci", re.I)
CLR_LEVEL = re.compile(r"\b(top secret|ts/sci|secret|public trust)\b", re.I)
CLR_ANY = re.compile(r"(secret|top secret|ts/sci|security) clearance|clearance required|clearance is required", re.I)
CLR_ACTIVE = re.compile(r"\b(active|current|existing)\s+(\w+\s+){0,3}clearance|clearance\s+(is\s+)?required\s+(at|prior to|before)\s+(start|hire)", re.I)
CLR_LATER = re.compile(r"(able|ability|eligib\w*|willing(ness)?)\s+to\s+(obtain|get|be granted)|obtain and maintain|sponsor\w*\s+(\w+\s+){0,2}clearance|clearance\s+sponsor|grants it after|clearance\s+eligib\w*|eligib\w*\s+(for\s+)?(a\s+)?(\w+\s+){0,2}clearance", re.I)

def requirements(text):
    """The posting's REQUIRED section as items (F), each with the posting's own words as evidence.
    -> dict(met, missing, after, deal: lists of (label, ready_tag); units = missing items; years_req / years_pref: years asked;
    alt_years: years offered instead of a degree; quotes: label -> the posting's sentence; pref_met / pref_miss)."""
    have, prog = set(P["certs_have"]), set(P["certs_in_progress"])
    degree_done = TODAY >= dt.date.fromisoformat(P["degree_done_date"])
    out = dict(met=[], missing=[], after=[], deal=[], units=0, pref_met=[], pref_miss=[], years_req=[], years_pref=[], alt_years=[],
               seen=False, quotes={}, year_quotes={}, clearance=None); done = set()
    piece_now = [""]
    def add(key, kind, label, tag=None, units=0):
        if key in done: return
        done.add(key); out[kind].append((label, tag)); out["units"] += units
        out["quotes"][label] = re.sub(r"\s+", " ", piece_now[0]).strip()[:160]
    def pref(key, met, label):
        if key in done: return
        done.add(key); out["pref_met" if met else "pref_miss"].append(label)
    mode = "body"
    pieces = [x for x in PIECES.split(text or "") if x and x.strip()]
    for idx, piece in enumerate(pieces):
        piece_now[0] = piece
        if HEAD_PREF.search(piece): mode = "pref"
        elif HEAD_OTHER.search(piece): mode = "other"
        elif HEAD_REQ.search(piece): mode = "req"
        m = "pref" if PREF_W.search(piece) and not REQ_W.search(piece) else "req" if REQ_W.search(piece) else mode
        if m == "req" or REQ_SIGNS.search(piece): out["seen"] = True            # the text does state requirements somewhere
        bach = (DEG.search(piece) and not MASTER.search(piece)) or DEG_OR_MASTER.search(piece)   # a bachelor's-level degree line ("BS or MS" included)
        alt = ALT_YEARS.search(piece) if bach else None   # "bachelor's or N years"
        if m != "other" and not YEARS_NOT.search(piece):          # years: required / body text = required, preferred = preferred
            ys = [int(a) for a in YEARS.findall(piece) if int(a) <= 15]
            if alt and int(alt.group(1)) in ys: ys.remove(int(alt.group(1)))     # the degree's alternative is not a separate requirement
            if alt and not degree_done and m != "pref":           # "degree + 5 yrs, or 7 yrs without": no degree yet = the no-degree path
                ys = []; out["alt_years"].append(int(alt.group(1))); out["year_quotes"].setdefault(int(alt.group(1)), re.sub(r"\s+", " ", piece).strip()[:160])
            if m != "pref":
                for y_ in ys: out["year_quotes"].setdefault(y_, re.sub(r"\s+", " ", piece).strip()[:160])
            out["years_pref" if m == "pref" else "years_req"] += ys
        # clearance: only a sentence that names a clearance level or says it is required (never a duty line)
        if m != "other" and m != "pref" and CLR_WORD.search(piece) and (CLR_LEVEL.search(piece) or REQ_W.search(piece) or m == "req"):
            win = piece + " " + (pieces[idx + 1] if idx + 1 < len(pieces) else "")
            kind = "active" if CLR_ACTIVE.search(piece) else "later" if CLR_LATER.search(win) else "required"
            rank = {"active": 3, "required": 2, "later": 1}
            if not out["clearance"] or rank[kind] > rank[out["clearance"][0]]:
                out["clearance"] = (kind, re.sub(r"\s+", " ", piece).strip()[:160])
        if m == "pref":
            for n, r in CERT_RX.items():
                if r.search(piece): pref("p:" + n, n in have, n)
            if bach: pref("p:degree", degree_done, "bachelor's degree")
            continue
        if m != "req": continue
        if bach:
            if degree_done: add("degree", "met", "bachelor's degree")
            elif STUDENT_OK.search(piece): add("degree", "met", "degree in progress accepted")
            elif alt:
                n = int(alt.group(1))
                if n <= P.get("years_it_experience", 0): add("degree", "met", f"degree or {n} yrs experience")
                else: add("degree", "missing", f"degree or {n} yrs experience (years curve)")
            elif EQUIV.search(piece): add("degree", "missing", "degree or equivalent experience (no years stated)", units=1)
            else: add("degree", "deal", "bachelor's degree required", "After degree (Feb 2027)")
        if MASTER.search(piece) and not DEG_OR_MASTER.search(piece):
            if EQUIV.search(piece): add("master", "missing", "master's or equivalent", units=1)
            else: add("master", "deal", "master's degree required", "Needs master's")
        found = [n for n, r in CERT_RX.items() if r.search(piece)]
        later = LATER.search(piece)
        if len(found) > 1 and ALTS.search(piece):
            if any(n in have for n in found): add("cert:" + "/".join(found), "met", f"one of {', '.join(found)} (you have {next(n for n in found if n in have)})")
            elif later: add("cert:" + "/".join(found), "met", f"one of {', '.join(found)} after hire")
            elif any(n in prog for n in found):
                n = "Security+" if "Security+" in found else next(n for n in found if n in prog)
                add(n, "after", n, f"After {n}")
            else: add("cert:" + "/".join(found), "deal", f"one of {', '.join(found)} required", "Needs other cert")
        else:
            for n in found:
                if n in have: add(n, "met", n)
                elif later: add(n, "met", f"{n} after hire")
                elif n in prog: add(n, "after", n, f"After {n}")
                else: add(n, "deal", f"{n} required", "Needs other cert")
        d = DOD.search(piece)
        if d:
            lvl = (d.group(3) or "").lower(); lvl = {"1": "i", "2": "ii", "3": "iii"}.get(lvl, lvl)
            kind = (d.group(1) or "").lower()
            if kind == "t" and lvl == "i": add("dod", "met" if "A+" in have else "after", "DoD IAT I cert (A+)", None if "A+" in have else "After Security+")
            elif lvl == "iii" or (kind == "m" and lvl == "ii"): add("dod", "deal", "DoD 8570/8140 senior cert level", "Needs other cert")
            elif "Security+" in have: add("dod", "met", "DoD cert (Security+)")
            elif later: add("dod", "met", "DoD cert (Security+) after hire")
            elif "Security+" in prog: add("Security+", "after", "Security+", "After Security+")
            else: add("dod", "deal", "DoD 8570/8140 cert", "Needs other cert")
    return out

def opm(rq, g):
    """Federal grade rule (S: OPM qualification standard for GS-2210, criteria model.chance.opm_source)."""
    degree_done = TODAY >= dt.date.fromisoformat(P["degree_done_date"])
    if g <= 4: rq["met"].append((f"OPM GS-{g}: college years", None))
    elif not degree_done: rq["deal"].append((f"OPM GS-{g}: a bachelor's or 3 yrs experience", "After degree (Feb 2027)"))
    elif g == 5: rq["met"].append(("OPM GS-5: bachelor's", None))
    elif g <= 7:
        if (P.get("gpa") or 0) >= 3.0: rq["met"].append(("OPM GS-7: Superior Academic Achievement (GPA 3.0+)", None))
        else: rq["missing"].append(("OPM GS-7: 1 yr specialized experience or GPA 3.0+", None)); rq["units"] += 1
    elif g <= 9: rq["missing"].append(("OPM GS-9: 1 yr at GS-7 or a master's", None)); rq["units"] += 1
    else: rq["deal"].append((f"GS-{g}: above GS-9", "Needs other cert"))

def score(job):
    """Fit, Met, Chance, Pay, Path, Commute and Score for one posting - the formulas in model.py, nothing judged.
    job["outside_major"] = True when the posting names no security or IT skill at all: the goal never lists it."""
    job = safe.posting(job)                                  # strangers wrote this: safe.py
    text, t = job["text"], job["title"]
    tname, _ = track(t)
    rq = requirements(text)
    have_y = P.get("years_it_experience", 0); gap = 0
    if rq["years_req"]:
        y = min(rq["years_req"]); job["years"] = y; gap = y - have_y
        if gap <= 0: rq["met"].append((f"{y} yrs experience", None))
        else:
            lab = f"{y}+ yrs experience asked (you have {have_y}): x{model.years_factor(gap):.2f}"
            rq["missing"].append((lab, None)); rq["quotes"][lab] = rq["year_quotes"].get(y, "")
    else:
        if rq["years_pref"]:
            y = min(rq["years_pref"]); job["years"] = y
            (rq["pref_met"] if y <= have_y else rq["pref_miss"]).append(f"{y}+ yrs preferred")
        why_impl = "title says level II / intermediate" if LEVEL2.search(t) else \
                   "pay above the local median for the job type" if model.pay_implies_experience(job.get("pay"), tname) else None
        if why_impl and not rq["alt_years"]: rq["missing"].append((f"experience implied ({why_impl})", None)); rq["units"] += 1
    if rq["alt_years"]:
        ya = min(rq["alt_years"]); ga = ya - have_y
        if ga > gap:
            gap = ga; lab = f"{ya}+ yrs experience without the degree (you have {have_y}): x{model.years_factor(gap):.2f}"
            rq["missing"] = [x for x in rq["missing"] if "yrs experience asked" not in x[0]] + [(lab, None)]; rq["quotes"][lab] = rq["year_quotes"].get(ya, "")
    if not rq["seen"] and job.get("gs_low") is None:              # no requirements in the text we got: unknown, not met (A)
        rq["missing"].append(("requirements not in the posting text (open the link to check; assumed 1 missing)", None)); rq["units"] += 1
    # clearance (F) + the resume's profile
    if rq["clearance"]:
        kind, q = rq["clearance"]
        if kind == "active": rq["deal"].append(("active clearance required", "Needs active clearance")); rq["quotes"]["active clearance required"] = q
        elif kind == "later" and P.get("can_obtain_clearance"): rq["met"].append(("clearance granted after hire", None))
        else: rq["deal"].append(("clearance required", "Needs active clearance")); rq["quotes"]["clearance required"] = q
    if job.get("gs_low") is not None: opm(rq, job["gs_low"])
    paths = job.get("hiring_paths") or []
    if paths and "public" not in paths and "graduates" in paths and TODAY < dt.date.fromisoformat(P["degree_done_date"]):
        rq["deal"].append(("Recent Graduates path: degree must be finished", "After degree (Feb 2027)"))
    # Fit group
    after = [l for l, _ in rq["after"]]
    fit = "Not yet" if rq["deal"] else (f"After {'Security+' if 'Security+' in after else after[0]}" if after else
                                        "Stretch" if rq["units"] or gap > 0 else "Qualifies now")
    tags = sorted({tg for _, tg in rq["deal"] + rq["after"] if tg}) or ["Apply now"]
    # the four scores
    age = (TODAY - job["posted"]).days if job.get("posted") else None
    ch = model.chance_with_years(age, rq["units"], bool(rq["deal"]), gap)
    pay = job.get("pay"); job["pay_est"] = not pay
    if not pay: pay = model.pay_estimate(tname)
    ps = model.pay_score(pay)
    financial = bool(job.get("financial") or FIN_NAMES.search(job.get("company", "")) or FIN_TEXT.search(text[:2000]))
    path, s, i, o = model.path_score(t + "\n" + text, financial)
    job["outside_major"] = s + i == 0                              # THE GOAL: no security or IT skill named = not the major
    days, dkind = model.onsite_days(t + "\n" + text + "\n" + job.get("location", ""), job["commute"])
    cs = model.commute_score(job["commute"], days)
    total = min(100.0, max(1.0, round(W["chance"] * ch + W["pay"] * ps + W["path"] * path + W["commute"] * cs, 1)))   # the 1-100 scale
    pf = C.get("preferences") or {}; ex = []
    if C.get("soft_limits"):
        lo = pf.get("pay_min")
        f = pay / lo if lo and pay < lo else 1.0                   # commute are better and already score higher on their own
        if f < 1: ps = round(ps * f); job["soft"] = job.get("soft", []) + [f"pay under your minimum: Pay x{f:.2f}"]
        if job["commute"] and job["commute"] > (pf.get("max_commute_minutes") or 1e9): job["soft"] = job.get("soft", []) + ["commute over your maximum"]
        total = min(100.0, max(1.0, round(W["chance"] * ch + W["pay"] * ps + W["path"] * path + W["commute"] * cs, 1)))
        pf = {k: v for k, v in pf.items() if k not in ("pay_min", "pay_max", "min_commute_minutes")}
    if pf.get("max_posting_age_days") is not None and age is not None and age > pf["max_posting_age_days"]:
        ex.append(f"posted {age} days ago (limit {pf['max_posting_age_days']})")
    if pf.get("require_requirements_section") and not rq.get("seen"): ex.append("no identifiable qualifications / requirements section")
    if pf.get("pay_min") is not None and pay < pf["pay_min"]: ex.append(f"pay {'~' if job['pay_est'] else ''}${pay:,.0f} under the ${pf['pay_min']:,} floor")
    job["excluded"] = "; ".join(ex) or None
    qt = lambda l: (f' ["{rq["quotes"][l]}"]' if rq["quotes"].get(l) else "")
    n_req = len(rq["met"]) + len(rq["missing"]) + len(rq["after"]) + len(rq["deal"])
    met = (f"Required {len(rq['met'])}/{n_req} met" + (f" ({'; '.join(l for l, _ in rq['met'])})" if rq["met"] else "")) if n_req else "No required items found"
    if rq["missing"]: met += " · missing: " + "; ".join(l + qt(l) for l, _ in rq["missing"])
    if rq["after"]: met += " · after: " + ", ".join(after)
    if rq["deal"]: met += " · deal-breaker: " + "; ".join(l + qt(l) for l, _ in rq["deal"])
    npref = len(rq["pref_met"]) + len(rq["pref_miss"])
    if npref: met += f" · preferred {len(rq['pref_met'])}/{npref} met"
    op = model.open_prob(age)
    why = [f"open {op:.0%} ({'posted ' + str(age) + ' d ago' if age is not None else 'date unknown, 14 d assumed'}; median fill 39 d)"]
    if rq["units"] and not rq["deal"]: why.append(f"x0.5 per missing item ({rq['units']})")
    if gap > 0 and not rq["deal"]: why.append(f"years curve x{model.years_factor(gap):.2f} ({gap} yrs short)")
    why.append(f"pay {'~' if job['pay_est'] else ''}${pay:,.0f} beats {ps}% of local IT pay")
    why.append(f"path: {s} security, {i} IT, {o} off-major skills" + (", financial +10" if financial else ""))
    why.append(f"on site {days} d/wk" + (" (assumed)" if dkind == "A" else "") if job["commute"] else "remote")
    why += job.get("why_extra", [])
    odds = model.calibrated(fit, ch, CALIB)
    job.update(track=tname, fit=fit, met=met, ready=tags, chance=ch, pay_score=ps, path=path, commute_score=cs, score=total,
               why=", ".join(why), financial=financial, onsite_days=days, years_gap=gap,
               odds=(f"{odds}% interview (measured)" if odds is not None else "not measured yet"),
               pay_text=(f"${pay:,.0f}" if not job["pay_est"] else f"~${pay:,.0f} (est. BLS)"))
    return job

CALIB = json.load(open(RUN / "calib.json")) if (RUN / "calib.json").exists() else {}   # measured from THIS resume's own outcomes

# ---------- feeds ----------
def wd_search(c, q, off):
    api = f"https://{c['tenant']}.{c['wd']}.myworkdayjobs.com/wday/cxs/{c['tenant']}/{c['site']}"
    d = http(f"{api}/jobs", {"appliedFacets": {}, "limit": 20, "offset": off, "searchText": q}) or {}
    return [(c, p) for p in d.get("jobPostings") or [] if p.get("externalPath") and title_ok(p.get("title", ""))]

def wd_detail(c, p):
    base = f"https://{c['tenant']}.{c['wd']}.myworkdayjobs.com"; api = f"{base}/wday/cxs/{c['tenant']}/{c['site']}"
    info = (http(api + p["externalPath"]) or {}).get("jobPostingInfo", {})
    locs = [info.get("location") or p.get("locationsText", "")] + list(info.get("additionalLocations") or [])
    country = ((info.get("jobRequisitionLocation") or {}).get("country") or {}).get("descriptor", "")
    remote = "remote" in ((info.get("remoteType") or "") + " ".join(l or "" for l in locs)).lower()
    text = clean(info.get("jobDescription", ""))
    mins, label = commute(locs + [country], remote)
    if mins is None: return None
    return dict(company=c["name"], title=p["title"], location=label or "; ".join(l for l in locs if l)[:150], commute=mins,
                link=f"{base}/en-US/{c['site']}{p['externalPath']}", posted=posted_date(p.get("postedOn")),
                pay=pay_from(text), text=text[:6000], key=f"{c['name']}|{p['externalPath']}")

def or_search(c, q, off):
    url = (f"https://{c['host']}/hcmRestApi/resources/latest/recruitingCEJobRequisitions?onlyData=true"
           f"&expand=requisitionList.secondaryLocations&finder=findReqs;siteNumber={c['site']},limit=25,offset={off},"
           f"keyword={urllib.parse.quote(chr(34) + q + chr(34))},sortBy=POSTING_DATES_DESC")
    d = http(url) or {}
    reqs = (d.get("items") or [{}])[0].get("requisitionList") or []
    return [(c, r) for r in reqs if title_ok(r.get("Title", ""))]

def or_detail(c, r):
    jid = str(r.get("Id"))
    locs = [r.get("PrimaryLocation", "")] + [s.get("Name", "") for s in (r.get("secondaryLocations") or [])]
    remote = "remote" in (r.get("WorkplaceType") or "").lower()
    mins, label = commute(locs, remote)
    if mins is None: return None
    d = http(f"https://{c['host']}/hcmRestApi/resources/latest/recruitingCEJobRequisitionDetails?expand=all&onlyData=true"
             f"&finder=ById;Id=%22{jid}%22,siteNumber={c['site']}") or {}
    it = (d.get("items") or [{}])[0]
    text = clean(" ".join(it.get(k) or "" for k in ("ExternalDescriptionStr", "ExternalQualificationsStr", "ExternalResponsibilitiesStr")))
    pd_ = r.get("PostedDate")
    return dict(company=c["name"], title=r.get("Title", ""), location=label or "; ".join(l for l in locs if l)[:150], commute=mins,
                link=f"https://{c['host']}/hcmUI/CandidateExperience/en/sites/{c['site']}/job/{jid}",
                posted=dt.date.fromisoformat(pd_[:10]) if pd_ else None, pay=pay_from(text), text=text[:6000], key=f"{c['name']}|{jid}")

def cluster(c): return c["wd"] if c["type"] == "workday" else c["host"]

def scan():
    """One worker per job-system server (Workday wd1/wd3/wd5/wd12, Oracle): requests to the same server go one at a time,
    GAP seconds apart, so no server ever sees a burst; different servers run side by side."""
    kw = TITLES["site_keywords"] if TITLES else ["security", "cyber", "help desk"]      # resume-built (titles.py), never career services
    qs = kw[:5] if "--quick" in sys.argv else kw
    groups = {}
    for c in CO:
        for q in qs: groups.setdefault(cluster(c), []).append((c, q))
    def run_group(items):
        cands = {}
        for c, q in items:
            for c2, p in (wd_search(c, q, 0) if c["type"] == "workday" else or_search(c, q, 0)):
                cands.setdefault(f"{c2['name']}|{p.get('externalPath') or p.get('Id')}", (c2, p))
            time.sleep(GAP)
        jobs = []
        for c, p in cands.values():
            j = (wd_detail if c["type"] == "workday" else or_detail)(c, p)
            if j: jobs.append(j)
            time.sleep(GAP)
        return cands, jobs
    allc, alljobs = {}, []
    with cf.ThreadPoolExecutor(len(groups)) as ex:
        for cands, jobs in ex.map(run_group, groups.values()):
            allc.update(cands); alljobs += jobs
    return [score(j) for j in alljobs], len(allc)

# ---------- Notion ----------
def notion_add(job, token, db):
    pay = job["pay_text"]
    props = {"Name": {"title": [{"text": {"content": job["title"][:200]}}]},
             "Done": {"checkbox": False}, "Score": {"number": job["score"]},
             "Company": {"select": {"name": job["company"][:100]}}, "Track": {"select": {"name": job["track"]}},
             "Pay": {"rich_text": [{"text": {"content": pay}}]}, "Chance": {"number": job["chance"]},
             "Path": {"number": job["path"]}, "Commute (min)": {"number": job["commute"]},
             "Why": {"rich_text": [{"text": {"content": job["why"][:1900]}}]},
             "Location": {"rich_text": [{"text": {"content": job["location"][:1900]}}]},
             "Link": {"url": job["link"]}, "Found": {"date": {"start": TODAY.isoformat()}},
             "Ready": {"multi_select": [{"name": t} for t in job.get("ready", ["Apply now"])]},
             "Fit": {"select": {"name": job["fit"]}}, "Met": {"rich_text": [{"text": {"content": job["met"][:1900]}}]},
             "Odds": {"rich_text": [{"text": {"content": job["odds"]}}]},
             "Open": {"select": {"name": "Open"}}, "Source": {"select": {"name": job.get("source", "Layer 1 Google for Jobs")}}}
    if job.get("posted"): props["Posted"] = {"date": {"start": job["posted"].isoformat()}}
    req = urllib.request.Request("https://api.notion.com/v1/pages", method="POST",
                                 data=json.dumps({"parent": {"database_id": db}, "properties": props}).encode(),
                                 headers={"Authorization": f"Bearer {token}", "Notion-Version": "2022-06-28", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r: return r.status

def main():
    if not DRY and not (HERE / "RUNNING").exists():
        print("job hunt is STOPPED (no projects/job-hunt/RUNNING): nothing to do"); return
    t0 = time.time(); jobs, ncand = scan()
    jobs = [j for j in jobs if not j.get("excluded") and not j.get("outside_major")]
    jobs.sort(key=lambda j: j["score"], reverse=True)
    new = [j for j in jobs if j["key"] not in SEEN]
    md = [f"# Job hunt {TODAY}: {len(jobs)} jobs in range ({len(new)} new), from {ncand} title matches at {len(CO)} employers, {time.time()-t0:.0f}s, {STATS['fail']} retried requests", "",
          "| Score | Pay | Chance | Path | Commute | Company | Title | Why |", "|---|---|---|---|---|---|---|---|"]
    for j in jobs:
        pay = j["pay_text"]
        md.append(f"| {j['score']} | {pay} | {j['chance']} | {j['path']} | {'remote' if j['commute']==0 else str(j['commute'])+' min'} | {j['company']} | [{j['title']}]({j['link']}) | {j['why']} |")
    (HERE / "LATEST.md").write_text("\n".join(md) + "\n")
    (HERE / "latest.json").write_text(json.dumps([{k: (v.isoformat() if isinstance(v, dt.date) else v) for k, v in j.items() if k != "text"} for j in jobs], indent=0))
    print(md[0])
    if DRY:
        for j in jobs[:30]: print(f"  {j['score']:5} c{j['chance']:3} {j['company'][:18]:18} {j['title'][:55]:55} {j['location'][:28]}")
        return
    token = os.environ.get("NOTION_TOKEN"); db = os.environ.get("NOTION_DB_ID") or json.load(open(HERE / "notion.json")).get("database_id")
    if not token: sys.exit("NOTION_TOKEN missing: add the GitHub secret (README.md)")
    added = 0
    for j in new[:100]:
        try: notion_add(j, token, db); SEEN[j["key"]] = TODAY.isoformat(); added += 1
        except Exception as e: print(f"   ! Notion add failed for {j['title'][:50]}: {e}")
        time.sleep(0.35)
    json.dump(SEEN, open(SEEN_F, "w"), indent=0, sort_keys=True)
    print(f"added {added} new jobs to Notion")

if __name__ == "__main__":
    main()
'@
$Files['model.py'] = @'
#!/usr/bin/env python3
"""THE SCORING MATH (the user 2026-11-20: "make the percent chance as mathematical as you can, along with every other percent").
Pure functions, no network. Every constant lives in criteria.json "model" with its kind: F = read from the posting,
S = published source (cited there), M = measured from the user's own applications, A = assumption (labelled; replaced by M
once measured), Y = the user's own preference.

  Chance  = 100 x Open x h^missing        (0 when any deal-breaker)
            Open = 0.5^(age / median days to fill)     median 39 days (S: SHRM 2026)
            h = 0.5 per unmet required item (A, until calibrate.py has 20 outcomes per Fit group)
  Pay     = 100 x share of IT jobs nationwide paying less (S: BLS OEWS May 2025, national)
  Path    = 100 x (S + 0.5 I) / (S + I + O) + 10 for a financial employer (security / IT / off-major skill words; Y weights)
  Commute = 100 x (1 - minutes x on-site days / (90 x 5)); remote 100
  Score   = 0.5 Chance + 0.2 Pay + 0.15 Path + 0.15 Commute   (weights Y)
"""
import json, math, re
from pathlib import Path

HERE = Path(__file__).resolve().parent
M = json.load(open(HERE / "criteria.json", encoding="utf-8"))["model"]
PCTS = (("p10", .10), ("p25", .25), ("p50", .50), ("p75", .75), ("p90", .90))

def open_prob(age_days):
    """Chance the job is still open at this age: half-life = the median days to fill (exponential survival)."""
    a = M["chance"]["unknown_age_days"] if age_days is None else max(0, age_days)
    return 0.5 ** (a / M["chance"]["median_days_to_fill"])

def chance(age_days, missing, deal):
    return 0 if deal else round(100 * open_prob(age_days) * M["chance"]["halving_per_missing_item"] ** missing)

def occ_cdf(x, o):
    """Share of one occupation's local jobs paying below x: linear between the published percentiles, tails at the end slopes."""
    pts = [(o[k], q) for k, q in PCTS]
    if x <= pts[0][0]:
        slope = (pts[1][1] - pts[0][1]) / (pts[1][0] - pts[0][0]); return max(0.0, pts[0][1] - (pts[0][0] - x) * slope)
    if x >= pts[-1][0]:
        slope = (pts[-1][1] - pts[-2][1]) / (pts[-1][0] - pts[-2][0]); return min(1.0, pts[-1][1] + (x - pts[-1][0]) * slope)
    for (x0, q0), (x1, q1) in zip(pts, pts[1:]):
        if x0 <= x <= x1: return q0 + (x - x0) / (x1 - x0) * (q1 - q0)

def pay_score(pay):
    occ, mix = M["pay"]["occupations"], M["pay"]["mixture"]
    tot = sum(occ[c]["employment"] for c in mix)
    return round(100 * sum(occ[c]["employment"] * occ_cdf(pay, occ[c]) for c in mix) / tot)

def occupation(track_name): return M["pay"]["occupations"][M["track_occupation"].get(track_name, M["track_occupation"]["Other"])]
def pay_estimate(track_name): return occupation(track_name)[M["pay"]["estimate_percentile"]]
def pay_implies_experience(pay, track_name): return pay is not None and pay > occupation(track_name)[M["pay"]["implied_experience_above"]]

def years_factor(gap):
    """Required years the user does not have (the user 2026-11-20: 'three isn't a deal-breaker, the 5-6 range I don't have'):
    a logistic curve, 1 at no gap, 50% at `years_midpoint`, steepness `years_steepness` (both Y until measured).
    gap 1 -> 0.99, 2 -> 0.97, 3 -> 0.88, 4 -> 0.66, 5 -> 0.34, 6 -> 0.12, 7 -> 0.04."""
    if gap <= 0: return 1.0
    m, s = M["chance"]["years_midpoint"], M["chance"]["years_steepness"]
    f = lambda g: 1 / (1 + math.exp((g - m) / s))
    return f(gap) / f(0)

def chance_with_years(age_days, missing, deal, years_gap):
    return 0 if deal else round(100 * open_prob(age_days) * M["chance"]["halving_per_missing_item"] ** missing * years_factor(years_gap))

_RX = {}
def compile_terms():
    _RX.clear(); _RX.update({k: {n: re.compile(r, re.I) for n, r in M["path"][k].items()} for k in ("security_terms", "it_terms", "off_terms")})
compile_terms()
def path_score(text, financial):
    """-> (score, S, I, O): distinct skill words of each kind the posting names."""
    s, i, o = (sum(1 for r in _RX[k].values() if r.search(text or "")) for k in ("security_terms", "it_terms", "off_terms"))
    p = M["path"]
    base = p["none_found"] if s + i + o == 0 else 100 * (s + p["it_weight"] * i) / (s + i + o)
    return min(100, round(base + (p["finance_bonus"] if financial else 0))), s, i, o

DAYS = re.compile(r"(\d)\s*(?:days?|x)\s*(?:a|per|/|each)?\s*week[^.\n]{0,40}?(?:office|on[- ]?site|in[- ]person)"
                  r"|(?:office|on[- ]?site|in[- ]person)[^.\n]{0,40}?(\d)\s*days?\s*(?:a|per|/|each)\s*week"
                  r"|(\d)\s*days?\s*(?:on[- ]?site|in[- ]office|in the office|in[- ]person)\s*(?:a|per|/|each)\s*week", re.I)
def onsite_days(text, minutes):
    """-> (days, kind). Remote = 0 (F); a stated number of office days (F); 'hybrid' unstated = 3 (A); nothing said = 5 (A)."""
    if minutes == 0: return 0, "F"
    m = DAYS.search(text or "")
    if m:
        d = int(m.group(1) or m.group(2) or m.group(3))
        if 1 <= d <= 5: return d, "F"
    if re.search(r"\bhybrid\b", text or "", re.I): return M["commute"]["hybrid_unstated_days"], "A"
    return M["commute"]["full_week_days"], "A"

def commute_score(minutes, days):
    if minutes == 0: return 100
    c = M["commute"]
    return round(max(0, min(100, 100 * (1 - minutes * days / (c["max_minutes"] * c["full_week_days"])))))

def calibrated(fit, chance_value, calib):
    """Measured interview odds for this job (M), or None until the Fit group has enough outcomes.
    Rate = (interviews + 1) / (applications + 2) (Beta(1,1) posterior mean), scaled by this job's Chance vs the group's average."""
    g = (calib or {}).get(fit)
    if not g or g["n"] < M["chance"]["calibration_min_outcomes"] or not g.get("avg_chance"): return None
    rate = (g["k"] + 1) / (g["n"] + 2)
    return round(min(1.0, rate * chance_value / g["avg_chance"]) * 100, 1)

ROAD, MPH, FIXED_MIN = 1.3, 55, 5                   # A: straight line x 1.3 for roads, at 55 mph, + 5 minutes (checked vs the commute table)
def drive_minutes(miles): return round(miles * ROAD / MPH * 60 + FIXED_MIN)
def miles_for_minutes(m):
    """The inverse: the straight-line search radius (miles) that a commute limit in minutes allows (at least 5)."""
    return max(5, round((m - FIXED_MIN) * MPH / 60 / ROAD))
'@
$Files['safe.py'] = @'
#!/usr/bin/env python3
"""The fence between a job posting and the user's list (2026-12-26). Strangers write postings, and a program and a Claude session handle them. So:
  - only an https link to a normal public website gets into the list, never a login in the address, a bare number or an inside address;
  - signs nobody can see are removed, and every field becomes one line of limited length;
  - a posting that gives orders to AI programs is marked "talks to AI programs, read it yourself"; with such an order in its title or company it is dropped;
  - the Monday run may commit its own state files and nothing else.

  python3 projects/job-hunt/safe.py commit "<message>"     commits the state files; refuses when anything else in the repo was changed
"""
import ipaddress, re, subprocess, sys, urllib.parse
from pathlib import Path

HERE = Path(__file__).resolve().parent
STATE = ("listed.json", "l1_state.json", "l1_log.md", "l1_recheck.json")      # what a Monday run commits
PASSING = ("l1_new.json", "l1_created.txt")                                     # written on the way, stays here
UNSEEN = re.compile("[\x00-\x08\x0b-\x1f\x7f\u00ad\u061c\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff\ufff9-\ufffb\U000e0000-\U000e007f]")
ORDERS = re.compile(r"(?i)\b(?:ignore|disregard|forget|override)\b.{0,30}\b(?:previous|prior|above|earlier|system|your)\b.{0,20}\b(?:instruction|prompt|rule|order|message)s?"
                    r"|\b(?:if|when) you(?: are|'re) an? (?:ai|llm|language model|bot|chatbot|automated)\b|\b(?:ai|llm)s? (?:agents?|assistants?|models?) (?:must|should|reading|processing)\b"
                    r"|\bsystem prompt\b|<\|?(?:system|im_start|assistant)\b|\bnew instructions?:")
NOTE = "talks to AI programs, read it yourself"

def text(s): return UNSEEN.sub("", str(s or ""))
def line(s, most=300): return " ".join(text(s).split())[:most]
def orders(s): return bool(ORDERS.search(" ".join(text(s).split())))

def link(u):
    """The address when it leads to a normal public website, else ''. http becomes https."""
    u = text(u).strip()
    if len(u) > 2000 or re.search(r"[\s<>\"'\\`]", u): return ""
    try:
        p = urllib.parse.urlsplit(u); host, port = (p.hostname or "").rstrip("."), p.port
    except ValueError: return ""
    if p.scheme.lower() not in ("http", "https") or p.username or p.password or port not in (None, 80, 443): return ""
    if not re.fullmatch(r"(?=.{4,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}", host): return ""      # letters at the end: no bare number
    if host.endswith((".local", ".internal", ".localhost", ".lan", ".home", ".arpa")): return ""
    try: ipaddress.ip_address(host); return ""
    except ValueError: return urllib.parse.urlunsplit(("https", host, p.path, p.query, p.fragment))

def posting(job):
    """Cleans one posting before it is scored; job['unsafe'] names the reason why it must not be listed."""
    job = dict(job, title=line(job.get("title"), 200), company=line(job.get("company"), 100), location=line(job.get("location")), text=text(job.get("text")))
    was, job["link"] = job.get("link"), link(job.get("link"))
    job["unsafe"] = "title or company gives orders to AI programs" if orders(f"{job['title']} | {job['company']}") else "no safe link" if was and not job["link"] else ""
    if orders(job["text"]): job["why_extra"] = [NOTE] + list(job.get("why_extra") or [])
    return job

def row(p):
    """The last look at what goes to Notion: every text one clean line."""
    return {k: line(v, 1900) if isinstance(v, str) and k != "Link" else [line(x, 100) for x in v] if isinstance(v, list) else v for k, v in p.items()}

def commit(message):
    git = lambda *a: subprocess.run(["git", "-C", str(HERE), *a], capture_output=True, text=True)  # noqa: E731
    top = Path(git("rev-parse", "--show-toplevel").stdout.strip()); mine, passing = ({(HERE / n).relative_to(top).as_posix() for n in names} for names in (STATE, PASSING))
    changed = [l[3:].strip('"') for l in git("status", "--porcelain", "--no-renames", "--untracked-files=all").stdout.splitlines() if l]
    other, changed = [c for c in changed if c not in mine | passing], [c for c in changed if c in mine]
    if other: print("STOPPED, nothing committed. This run may only change its own state files, but these changed too: " + ", ".join(other[:10])); return 1
    if not changed: print("nothing to commit"); return 0
    git("add", "-A", "--", *[str(top / c) for c in changed]); r = git("commit", "-m", message)
    print((r.stdout or r.stderr).strip().splitlines()[0] if (r.stdout or r.stderr).strip() else "committed"); return r.returncode

if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "commit": sys.exit(commit(sys.argv[2]))
    sys.exit(__doc__)
'@
$Files['layer4.py'] = @'
#!/usr/bin/env python3
"""JOB HUNT LAYER 4 (the user 2026-12-28): LinkedIn, Dice, Handshake and employers' own career pages through Apify scrapers.
It replaces JSearch ("we aren't using JS anymore") and runs inside the same Monday pass as Layer 2 / USAJOBS
(`layer1.py run` calls fetch()). Together these are the user's final 5 sites (SITES_DECISION_2026-12-28.md).

  - The scrapers run on Apify's servers and read PUBLIC pages with no login: the user's own accounts (LinkedIn, Dice,
    Handshake) and browser are never touched. Handshake = its public job pages only.
  - Career pages = jobo.world's index of employer career sites (Workday, Greenhouse, Oracle, iCIMS, ...): the employer's
    own posting and link. Its USAJOBS copies are dropped (Layer 2 reads USAJOBS itself).
  - Every job is scored from its FULL description, where its requirements are (scan.requirements reads them). A result
    without a description is never scored: it is dropped as "no description".
  - Budget: Apify FREE plan, $5 a month. Before each scraper run the real usage meter is read; a run that could pass
    criteria.json layer4.monthly_cap_usd is not started, and every run carries its own charge cap (maxTotalChargeUsd).
  - Searches come from the resume (titles.json): LinkedIn = every title group x every area + remote; Dice, Handshake and
    career pages = every site keyword around the areas + remote. Monday = the last 7 days; first pass or a gap > 8 days = the last month.

Key: the network secret for api.apify.com (Authorization: Bearer); the proxy adds it. This script sends a placeholder
(APIFY_TOKEN in the environment overrides it, e.g. on the user's PC).

"""
import concurrent.futures as cf, datetime as dt, json, os, re, sys, time, urllib.error, urllib.request

if __name__ == "__main__":
    CMD = sys.argv[1] if len(sys.argv) > 1 else ""
    sys.argv = [sys.argv[0], "--dry-run"]                   # importing scan.py must never write Notion or seen.json
import scan  # noqa: E402

C = scan.C; L4 = C["layer4"]; L1 = C["layer1"]; EF = C["employer_filter"]
_TF = scan.HERE / "titles.json"                                 # a comb / PowerShell run: that resume's titles (set after import)
T = scan.TITLES or (json.load(open(_TF, encoding="utf-8")) if _TF.exists() else {"titles": [], "layer1_groups": [], "remote_groups": [], "site_keywords": []})
HOST = "https://api.apify.com/v2"
SOURCE = "Layer 4 job sites (Apify)"
SITES = tuple(L4.get("sites") or ("linkedin", "dice", "handshake", "glassdoor"))
NAME = {"linkedin": "LinkedIn", "dice": "Dice", "handshake": "Handshake", "glassdoor": "Glassdoor", "careers": "Career pages"}
ID = {"linkedin": ("li", "id"), "dice": ("dice", "jobId"), "handshake": ("hs", "id"), "glassdoor": ("gd", "id"), "careers": ("co", "id")}
DESC = {"linkedin": "description", "dice": "description", "handshake": "descriptionText", "glassdoor": "description", "careers": "description"}
STATES = {s.lower() for s in L1["allowed_states"]}
FULL = {ab: full.title() for full, ab in scan.STATE_ABBR.items()}          # "il" -> "Illinois"
METRO = {}
STAFF, FIN = scan.rx(EF["staffing"]), scan.rx(EF["financial_names"])
STAFF_ATS = {"jobdiva", "bullhorn", "ceipal", "jobadder", "crelate"}         # recruiting-agency systems
FED_REPOST = re.compile(r"^us gov", re.I)                                    # Handshake's USAJOBS reposts
SEC_KW = re.compile(r"cyber|secur|soc\b|threat|incident|vulnerab|penetration|forensic", re.I)
TODAY = scan.TODAY

class Stop(Exception): pass
class Busy(Exception): pass                                   # free plan: at most 5 runs / 16 GB at once -> wait, never "credit used up"

def enabled(): return bool(L4.get("on"))
def jid_of(site, it): p, f = ID[site]; return f"{p}:{it.get(f)}"

def api(method, path, body=None, timeout=90):
    req = urllib.request.Request(HOST + path, method=method, data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": "Bearer " + os.environ.get("APIFY_TOKEN", "placeholder"),
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r: return json.loads(r.read().decode() or "null")
    except urllib.error.HTTPError as e:
        try: msg = str((json.loads(e.read().decode() or "{}").get("error") or {}).get("message", ""))
        except (ValueError, AttributeError): msg = ""
        if e.code in (401, 403): raise Stop(f"Apify refused the key (HTTP {e.code}): check the api.apify.com network secret")
        if e.code == 402 and re.search(r"concurren|memory|at the same time|running", msg, re.I): raise Busy(msg[:160])
        if e.code == 402: raise Stop(f"Apify credit used up for this month (HTTP 402: {msg[:120]}): the next cycle starts it again")
        raise Stop(f"Apify HTTP {e.code} on {path.split('?')[0]}")
    except (urllib.error.URLError, TimeoutError) as e:
        raise Stop(f"Apify not reachable ({e})")

def usage():
    """Apify's own meter: dollars used in this billing cycle, and the cycle's end."""
    d = (api("GET", "/users/me/limits") or {}).get("data") or {}
    return float((d.get("current") or {}).get("monthlyUsageUsd") or 0), ((d.get("monthlyUsageCycle") or {}).get("endAt") or "")[:10]

def run_actor(actor, inp, max_usd):
    """Start one scraper run with its own charge cap, wait for it (15 min at most), return its results."""
    for wait in range(40):                                    # busy account (another run going): retry for up to 10 minutes
        try: run = (api("POST", f"/acts/{actor}/runs?maxTotalChargeUsd={max_usd:.3f}&waitForFinish=60", inp) or {}).get("data") or {}; break
        except Busy:
            if wait == 39: raise Stop(f"{actor}: Apify stayed busy for 10 minutes (too many runs at once)")
            time.sleep(15)
    t0 = time.time()
    while run.get("status") in ("READY", "RUNNING", "TIMING-OUT", "ABORTING") and time.time() - t0 < 900:
        run = (api("GET", f"/actor-runs/{run['id']}?waitForFinish=60") or {}).get("data") or run
    if not run.get("defaultDatasetId"): raise Stop(f"{actor}: the run did not start")
    items = api("GET", f"/datasets/{run['defaultDatasetId']}/items?clean=true&format=json", timeout=120) or []
    return items if isinstance(items, list) else []

_RUN_ACTOR = run_actor                                         # the real one, kept for the self-test

# ---- the searches -------------------------------------------------------------------------------------------------------
def plan(mode):
    """[(site, actor input, results at most, remote search?)] for this pass: only the sites in criteria layer4.sites, and the
    remote searches only when remote jobs count (remote_ok)."""
    areas = [[x.strip() for x in a.split(",")] for a in L1["areas"]]
    full_areas = [f"{c}, {FULL.get(ab.lower(), ab)}" for c, ab in areas]
    kw = T["site_keywords"]; sec = [k for k in kw if SEC_KW.search(k)][:5]; groups = T["layer1_groups"]
    rem = bool(C.get("remote_ok")); runs = []
    if C.get("remote_only"): full_areas, groups_area = [], []      # PowerShell "Remote only": no area searches
    else: groups_area = groups
    if "linkedin" in SITES:
        li = L4["linkedin"]; dp = li["date_posted"][mode]
        near = [{"key": "distance", "value": str(li["distance"])}] if li.get("distance") else []
        for loc in full_areas:
            for g in groups_area:
                runs.append(("linkedin", dict({"keywords": g, "location": loc + ", United States", "datePosted": dp, "limit": li["limit"]},
                                              **({"urlParam": near} if near else {})), li["limit"], False))
        for i in T["remote_groups"] if rem else []:
            runs.append(("linkedin", {"keywords": groups[i], "location": "United States", "datePosted": dp,
                                      "limit": li["limit_remote"], "urlParam": [{"key": "f_WT", "value": "2"}]}, li["limit_remote"], True))
    if "dice" in SITES:
        di = L4["dice"]; pw = di["posted"][mode]
        if groups_area:
            runs.append(("dice", {"searchQueries": kw, "location": di["center"], "radiusMiles": di["radius_miles"], "postedWithinDays": pw,
                                  "maxResultsPerQuery": di["per_query"], "fetchDescription": True}, len(kw) * di["per_query"], False))
        if rem:
            runs.append(("dice", {"searchQueries": kw, "location": "", "remoteOnly": True, "postedWithinDays": pw,
                                  "maxResultsPerQuery": di["per_query_remote"], "fetchDescription": True}, len(kw) * di["per_query_remote"], True))
    if "handshake" in SITES and groups_area:
        hs = L4["handshake"]
        runs.append(("handshake", {"discoveryMethod": "search", "search": {"keywords": kw, "locations": L1["areas"]}, "includeRemote": rem,
                                   "countries": ["United States"], "postedWithinDays": hs["posted_days"][mode], "maxDiscoveryItems": hs["max_items"]},
                     hs["max_items"], False))
    if "glassdoor" in SITES:                                         # takes OR searches: one run per title group
        gd = L4["glassdoor"]; days = gd["days_old"][mode]
        for g in groups_area:
            runs.append(("glassdoor", {"keywords": g, "location": gd["center"], "radius": str(gd["radius"]), "daysOld": days,
                                       "sortBy": "relevant_desc", "limit": gd["limit"]}, gd["limit"], False))
        for i in T["remote_groups"] if rem else []:
            runs.append(("glassdoor", {"keywords": groups[i], "location": "United States", "remoteWorkType": True, "daysOld": days,
                                       "sortBy": "relevant_desc", "limit": gd["limit_remote"]}, gd["limit_remote"], True))
    if "careers" in SITES:
        co = L4["careers"]
        base = {"ai_search": False, "search_description": False, "posted_after": co["posted_after"][mode], "description_format": "markdown"}
        for i in range(0, len(kw), 5):                               # the feed takes 5 keywords a run
            runs.append(("careers", dict(base, queries=kw[i:i + 5], locations=full_areas, page_size=co["page_size"]), co["page_size"], False))
        if rem:
            runs.append(("careers", dict(base, queries=sec, locations=["United States"], work_models=["remote"], page_size=co["page_size_remote"]),
                         co["page_size_remote"], True))
    return runs

def cost(site, n): return n * L4["usd_per_1000"][site] / 1000 + L4["usd_per_start"][site]

# ---- one result -> one scored job -------------------------------------------------------------------------------------
def _place(loc):
    """A location string -> ([it, if in an allowed state], [])"""
    parts = [p.strip().lower() for p in (loc or "").split(",") if p.strip()]
    if any(p in STATES or scan.STATE_ABBR.get(p) in STATES for p in parts): return [loc], []
    if len(parts) == 1:                                            # LinkedIn metro names: "Greater <city>"
        for k, v in METRO.items():
            if k in (loc or "").lower(): return [v], []
    return [], []

def _where(locs):
    """[{city, region, latitude, longitude}] -> (["City, ST" in an allowed state], [their map points])"""
    names, coords = [], []
    for l in locs or []:
        if not isinstance(l, dict): continue
        reg = str(l.get("region") or "").strip().lower(); ab = scan.STATE_ABBR.get(reg, reg)
        if reg in STATES or ab in STATES:
            names.append(f"{l.get('city') or ''}, {ab.upper()}".strip(", "))
            if l.get("latitude") is not None: coords.append((l["latitude"], l.get("longitude")))
    return names, coords

def _date(s):
    try: return dt.date.fromisoformat(str(s or "")[:10])
    except ValueError: return None

def _applicants(s):
    s = str(s or ""); m = re.search(r"first (\d+)", s)
    return f"under {m.group(1)} applicants on LinkedIn" if m else (f"{s.strip()} on LinkedIn" if re.search(r"\d", s) else "")

def _pay(lo, hi, period, text):
    try:
        lo, hi = float(lo or hi or 0), float(hi or lo or 0)
        if lo:
            per = str(period or "").lower()
            mult = 2080 if "hour" in per or (not per and hi < 500) else 52 if "week" in per else 12 if "month" in per else 1
            v = (lo + hi) / 2 * mult
            if 25000 <= v <= 450000: return v
    except (TypeError, ValueError):
        pass
    return scan.pay_from(text)

def _read(site, it, remote_search):
    """Site fields -> the common fields, or a drop reason (str)."""
    g = it.get
    if site == "linkedin":
        text = str(g("description") or ""); names, coords = _place(g("location"))
        return dict(title=g("title"), emp=g("companyName"), link=g("url"), text=text, remote=remote_search, names=names, coords=coords,
                    posted=_date(g("postedDate")), pay=_pay(None, None, None, str(g("salary") or "") + "\n" + text),
                    kinds=[g("contractType")], extra=[x for x in [_applicants(g("applicationsCount"))] if x] + ["via LinkedIn"])
    if site == "dice":
        if g("isExpired"): return "expired"
        text = str(g("description") or ""); names, coords = _place(g("location")); kinds = list(g("employmentTypes") or [])
        return dict(title=g("title"), emp=g("company"), link=g("jobUrl"), text=text, names=names, coords=coords,
                    remote=bool(g("isRemote")) and "Remote" in (g("workplaceTypes") or ["Remote"]), posted=_date(g("postedDate")),
                    pay=_pay(g("salaryMin"), g("salaryMax"), g("salaryPeriod"), text), kinds=kinds,
                    extra=["via Dice"] + (["third-party (staffing / C2C) posting"] if any("third party" in str(k).lower() for k in kinds) else []))
    if site == "handshake":
        emp = (g("employer") or {}).get("name") or ""
        if FED_REPOST.search(emp): return "federal repost (Layer 2 reads USAJOBS itself)"
        if g("postingExpiresAt") and str(g("postingExpiresAt"))[:10] < TODAY.isoformat(): return "expired"
        text = str(g("descriptionText") or ""); names, coords = _where(g("locations")); cp = g("compensation") or {}
        return dict(title=g("title"), emp=emp, link=g("url"), text=text, names=names, coords=coords,
                    remote="remote" in [str(w).lower() for w in g("workplace") or []], posted=_date(g("postedAt")),
                    pay=_pay(cp.get("minAmount"), cp.get("maxAmount"), cp.get("cadence"), text), kinds=list(g("employmentTypes") or []),
                    extra=["via Handshake (public page; apply with your Handshake login)"])
    if site == "glassdoor":
        loc = (g("location") or {}).get("name") or ""; text = scan.clean(str(g("description") or "")); cp = g("pay") or {}
        names, coords = _place(loc); age = g("ageInDays")
        return dict(title=g("title"), emp=((g("employer") or {}).get("name") or "").strip(), link=g("url") or g("seoUrl"), text=text,
                    names=names, coords=coords, remote=remote_search or loc.lower() in ("remote", "united states"),
                    posted=TODAY - dt.timedelta(days=int(age)) if isinstance(age, (int, float)) else None,
                    pay=_pay(cp.get("min"), cp.get("max"), cp.get("period"), text), kinds=[],
                    extra=["via Glassdoor"] + (["Easy Apply on Glassdoor"] if g("easyApply") else []))
    src = str(g("source") or "").lower()                             # careers
    if src == "usajobs": return "federal repost (Layer 2 reads USAJOBS itself)"
    if g("valid_through") and str(g("valid_through"))[:10] < TODAY.isoformat(): return "expired"
    text = str(g("description") or ""); names, coords = _where(g("locations")); cp = g("compensation") or {}
    return dict(title=g("title"), emp=(g("company") or {}).get("name") or "", link=g("listing_url") or g("apply_url"), text=text,
                names=names, coords=coords, remote=str(g("workplace_type") or "").lower() == "remote", posted=_date(g("date_posted")),
                pay=_pay(cp.get("min"), cp.get("max"), cp.get("period"), text), kinds=[g("employment_type")],
                extra=[f"via the employer's own career site ({src or 'ATS'})"] + (["staffing agency posting"] if src in STAFF_ATS else []))

def to_job(site, it, remote_search=False):
    """One scraper result -> (scored job, None) or (None, drop reason)."""
    r = _read(site, it, remote_search)
    if isinstance(r, str): return None, r
    title, emp, text = r["title"] or "", r["emp"] or "", r["text"]
    if not scan.title_ok(title): return None, "title"
    if len(text.strip()) < L4["min_description_chars"]: return None, "no description (requirements can't be read)"
    if not r["remote"] and not r["names"]: return None, "state"
    mins, label, est = scan.commute2(r["names"] + (["United States remote"] if r["remote"] else []), r["remote"], r["coords"])
    if mins is None: return None, "commute"
    job = scan.score(dict(company=emp, title=title, location=label or (r["names"] or ["US remote"])[0], commute=mins, link=r["link"] or "",
                          posted=r["posted"], pay=r["pay"], text=text, key=f"{emp}|{jid_of(site, it)}", financial=bool(FIN.search(emp))))
    if job["outside_major"]: return None, "outside the cybersecurity major (no security or IT skill named)"
    if job["excluded"]: return None, "your limits: " + re.sub(r"\d[\d,]*", "N", job["excluded"])
    if job["unsafe"] or not job["link"]: return None, job["unsafe"] or "no safe link"
    k2 = {"contract": "contract job", "part-time": "part-time", "part time": "part-time", "internship": "internship", "temporary": "temporary"}
    extra = r["extra"] + sorted({v for k in r["kinds"] for kk, v in k2.items() if kk in str(k or "").lower()})
    if STAFF.search(emp) and "staffing agency posting" not in extra: extra.append("staffing agency posting")
    if est: extra.append("commute estimated from the map")
    job["why"] = ", ".join(x for x in [job["why"]] + extra if x)
    job.update(source=SOURCE, job_id=jid_of(site, it), site=site, req_found=bool(scan.requirements(text).get("seen")))
    return job, None

# ---- the pass ---------------------------------------------------------------------------------------------------------
def fetch(state, mode="weekly"):
    """Every planned search inside the budget -> (new scored jobs, {drop reason: count}, [notes]).
    Raises Stop only when Apify refuses the key or the credit is gone; one failed search is a note, never the whole pass."""
    st = state.setdefault("l4", {})
    last = st.get("last_ok")
    if mode != "full" and (not last or (TODAY - dt.date.fromisoformat(last)).days > 8): mode = "full"   # first pass / missed Monday
    used, cycle_end = usage(); cap = L4["monthly_cap_usd"]
    runs, notes, skipped = [], [], 0
    for r in plan(mode):
        c = cost(r[0], r[2])
        if used + c > cap: skipped += 1; continue
        used += c; runs.append(r)
    if skipped: notes.append(f"Layer 4: {skipped} searches skipped to stay under ${cap:.2f} this Apify month (resets after {cycle_end})")
    jobs, why, seen_run, fails = [], {}, set(), []
    got = {s: 0 for s in SITES}; kept = {s: 0 for s in SITES}
    def one(r): return r, run_actor(L4[r[0]]["actor"], r[1], cost(r[0], r[2]) * 1.25 + 0.01)
    with cf.ThreadPoolExecutor(L4["parallel_runs"]) as ex:
        for fut in cf.as_completed([ex.submit(one, r) for r in runs]):
            try: r, items = fut.result()
            except Stop as e:
                if "refused the key" in str(e) or "credit used up" in str(e): raise
                fails.append(str(e)); continue
            got[r[0]] += len(items)
            if os.environ.get("JOBHUNT_PROGRESS"): print(f"  {sum(got.values())} results so far ({NAME[r[0]]} search done)", flush=True)
            for it in items:
                jid = jid_of(r[0], it)
                if jid in seen_run: continue
                seen_run.add(jid)
                if jid in state["seen_ids"] and os.environ.get("JOBHUNT_RECOMB") != "1": why["seen before"] = why.get("seen before", 0) + 1; continue
                state["seen_ids"][jid] = TODAY.isoformat()
                job, reason = to_job(r[0], it, r[3])
                if not job: why[reason] = why.get(reason, 0) + 1; continue
                jobs.append(job); kept[r[0]] += 1
    if fails: notes.append(f"Layer 4: {len(fails)} of {len(runs)} searches failed ({fails[0]})")
    req = sum(j["req_found"] for j in jobs)
    notes.append(f"Layer 4 ({mode}): {len(runs)} searches; " + ", ".join(f"{NAME[s]} {got[s]} results / {kept[s]} kept" for s in SITES)
                 + f"; all {len(jobs)} kept jobs scored from a full description, requirements found in {req}; Apify ~${used:.2f} of ${cap:.2f}")
    if not fails or len(fails) < len(runs): st["last_ok"] = TODAY.isoformat()
    st["usd_estimate"] = round(used, 3)
    return jobs, why, notes


# ---- self-test ----------------------------------------------------------------------------------------------------------

if __name__ == "__main__":
    fn = {}.get(CMD)
    if not fn: sys.exit(__doc__)
    sys.exit(fn())
'@
$Files['layer2.py'] = @'
#!/usr/bin/env python3
"""JOB HUNT LAYER 2 (the user 2026-11-19): USAJOBS, the official federal jobs API. It runs inside the same daily cloud task as
Layer 1 (`layer1.py run` calls fetch()) under the same /job-hunt start | stop. It is skipped, with a log line, until
USAJOBS_EMAIL is set.

Kept: open to the public or to Recent Graduates (HiringPath "public" / "graduates"), GS-9 or below, not past its closing date, within the commute limit (or remote),
and a title in the criteria. Pay, grade, closing date and requirements come from the posting itself.
Grades above GS-9 are not kept; the OPM qualification rule for the grade is applied in scan.score() (the user 2026-11-20).
Hiring paths kept: public + Recent Graduates. Any agency.
A federal clearance is granted by the agency after the tentative offer, so it counts as obtainable after hire (-10).

Key: the network secret for data.usajobs.gov (header Authorization-Key); the proxy adds it. This script sends a placeholder.
USAJOBS's rules: the User-Agent header carries the email the key was issued to. That is env USAJOBS_EMAIL, set in the cloud
environment's settings and never in git. USAJOBS_KEY in the environment overrides the placeholder, e.g. on the user's PC.

"""
import datetime as dt, json, os, re, sys, urllib.error, urllib.parse, urllib.request

if __name__ == "__main__":
    CMD = sys.argv[1] if len(sys.argv) > 1 else ""
    sys.argv = [sys.argv[0], "--dry-run"]                   # importing scan.py must never write Notion or seen.json
import scan  # noqa: E402

C = scan.C; L2 = C["layer2"]; EF = C["employer_filter"]
HOST = "data.usajobs.gov"
FED_FIN = scan.rx(EF["federal_financial"] + EF["financial_names"])
STATES = {s.lower() for s in C["layer1"]["allowed_states"]}
MUST = ("PositionTitle", "PositionURI", "OrganizationName")
TODAY = scan.TODAY

class Stop(Exception): pass

def enabled(): return bool(os.environ.get("USAJOBS_EMAIL"))

def api(params):
    url = f"https://{HOST}/api/search?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"Host": HOST, "User-Agent": os.environ.get("USAJOBS_EMAIL", ""),
                                               "Authorization-Key": os.environ.get("USAJOBS_KEY") or "set-by-proxy"})
    try:
        with urllib.request.urlopen(req, timeout=45) as r: return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        if e.code in (401, 403): raise Stop(f"USAJOBS refused the request (HTTP {e.code}): the key or the email is missing or does not match")
        if e.code == 429: raise Stop("USAJOBS rate limit (HTTP 429): stopping, never retrying around it")
        raise Stop(f"USAJOBS HTTP {e.code}: {e.read()[:300]!r}")
    except urllib.error.URLError as e:
        raise Stop(f"could not reach USAJOBS: {e.reason}")

def _items(r):
    items = ((r or {}).get("SearchResult") or {}).get("SearchResultItems") if isinstance(r, dict) else None
    if items is None: raise Stop(f"unexpected response shape (no SearchResult.SearchResultItems): {str(r)[:200]}")
    if items:
        d0 = items[0].get("MatchedObjectDescriptor") or {}
        miss = [k for k in MUST if k not in d0]
        if miss: raise Stop(f"API field names changed: missing {miss}; fields seen: {sorted(d0)[:40]}. Update layer2.py")
    return items

def to_job(it):
    """One USAJOBS result -> a scored job dict, or (None, reason)."""
    d = it.get("MatchedObjectDescriptor") or {}
    det = ((d.get("UserArea") or {}).get("Details")) or {}
    title, org, dept = d.get("PositionTitle", ""), d.get("OrganizationName", ""), d.get("DepartmentName", "")
    if not scan.title_ok(title): return None, "title"
    paths = [str(p).lower() for p in (det.get("HiringPath") or [])]
    if paths and not set(paths) & set(L2["hiring_paths"]): return None, "not open to the public or recent grads"
    try: gs_low = int(str(det.get("LowGrade")).strip())
    except (TypeError, ValueError): gs_low = None
    if gs_low is not None and gs_low > L2["max_grade"]: return None, f"grade above GS-{L2['max_grade']}"
    close = str(d.get("ApplicationCloseDate") or "")[:10]
    if close and close < TODAY.isoformat(): return None, "closed"
    locs = d.get("PositionLocation") or []
    remote = str(det.get("RemoteIndicator")).lower() == "true"
    near = [l for l in locs if str(l.get("CountrySubDivisionCode", "")).lower() in STATES]
    if not remote and not near: return None, "state"
    names = [str(l.get("LocationName") or l.get("CityName") or "") for l in (near or locs)]
    coords = [(l.get("Latitude"), l.get("Longitude")) for l in (near or locs) if l.get("Latitude") is not None]
    mins, label, est = scan.commute2(names + (["United States remote"] if remote else []), remote, coords)
    if mins is None: return None, "commute"
    where = " ".join(names) + " " + str(d.get("PositionLocationDisplay", ""))
    sec = "federal financial regulator" if FED_FIN.search(f"{org} {dept}") else None   # label only
    duties = det.get("MajorDuties") or []
    duties = duties if isinstance(duties, list) else [str(duties)]
    text = "\n".join(["Responsibilities"] + [f"• {x}" for x in duties]
                     + ["Qualifications", str(d.get("QualificationSummary") or ""),
                        "Requirements", str(det.get("Requirements") or ""), "Education", str(det.get("Education") or "")])
    sc = str(det.get("SecurityClearance") or "")
    if sc and not re.search(r"not (required|applicable)|^none$|^other$", sc, re.I):
        text += f"\nRequirements\nSecurity clearance: {sc}. Federal positions: the agency grants it after the tentative offer (able to obtain)."
    rem = (d.get("PositionRemuneration") or [{}])[0]
    pay = None
    try:
        lo, hi = float(rem.get("MinimumRange") or 0), float(rem.get("MaximumRange") or rem.get("MinimumRange") or 0)
        mult = 2080 if str(rem.get("RateIntervalCode", "")).upper() in ("PH", "PER HOUR") else 1
        v = (lo + hi) / 2 * mult
        pay = v if 25000 <= v <= 450000 else None
    except (TypeError, ValueError):
        pass
    extra = [f"GS-{gs_low}"] if gs_low is not None else []
    if "graduates" in paths: extra.append("Recent Graduates hiring path")
    posted = None
    try: posted = dt.date.fromisoformat(str(d.get("PublicationStartDate") or "")[:10])
    except ValueError: pass
    company = org if org else dept
    job = scan.score(dict(company=company, title=title, location=label or "; ".join(names)[:150], commute=mins,
                          link=d.get("PositionURI", ""), posted=posted, pay=pay, text=text, key=f"{company}|{d.get('PositionID')}",
                          gs_low=gs_low, hiring_paths=paths, financial=sec == "federal financial regulator", why_extra=extra))
    if job["unsafe"]: return None, job["unsafe"]
    if job["excluded"]: return None, "your limits: " + job["excluded"].split(" (")[0].split(" $")[0]
    sched = " ".join(str(x.get("Name", "")) for x in (d.get("PositionSchedule") or []) + (d.get("PositionOfferingType") or []) if isinstance(x, dict))
    kinds = [k for k in ("Part-Time", "Temporary", "Term", "Intermittent") if k.lower() in sched.lower()]
    job["why"] = ", ".join(x for x in [job["why"]] + ([f"commute estimated from the map ({mins} min)"] if est else []) + [x for x in [sec] if x] + ["official USAJOBS posting"]
                           + kinds + ([f"closes {close}"] if close else []) if x)
    job.update(source="Layer 2 official feed", closes=close)
    return job, None

def fetch(state, mode="weekly"):
    """All Layer 2 searches -> (new scored jobs, {drop reason: count}). Full sweep = every open job, every page;
    Monday = posted in the last 7 days. Marks every result seen in state['seen_ids']."""
    jobs, why, seen_run = [], {}, set()
    dp = L2["date_posted"].get(mode)
    if dp and state.get("l2_last_ok"):                              # last pass failed or was skipped: look back to the last good one
        gap = (TODAY - dt.date.fromisoformat(state["l2_last_ok"])).days + 1
        dp = min(60, max(dp, gap))
    elif dp and not state.get("l2_last_ok"): dp = None              # never ran before: read every open job
    for q in L2["queries"]:
        for page in range(1, 11):
            params = dict(q, ResultsPerPage=L2["results_per_page"], Page=page)   # hiring paths filtered in to_job (public + graduates)
            if dp: params["DatePosted"] = dp
            items = _items(api(params))
            for it in items:
                d = it.get("MatchedObjectDescriptor") or {}
                jid = "usa:" + str(it.get("MatchedObjectId") or d.get("PositionID"))
                if jid in seen_run: continue
                seen_run.add(jid)
                if jid in state["seen_ids"] and os.environ.get("JOBHUNT_RECOMB") != "1": why["seen before"] = why.get("seen before", 0) + 1; continue
                state["seen_ids"][jid] = TODAY.isoformat()
                job, reason = to_job(it)
                if not job: why[reason] = why.get(reason, 0) + 1; continue
                job["job_id"] = jid; jobs.append(job)
            if len(items) < L2["results_per_page"]: break
    state["l2_last_ok"] = TODAY.isoformat()                          # set only when every search finished
    return jobs, why




if __name__ == "__main__":
    fn = {}.get(CMD)
    if not fn: sys.exit(__doc__)
    sys.exit(fn())
'@
$Files['resume_facts.py'] = @'
#!/usr/bin/env python3
"""RESUME -> FACTS (the user 2026-11-20). Reads a resume (.pdf / .html / .md / .txt / .docx) and writes the facts the scoring
and the title list use, each with the resume line it came from (so nothing is decided by Claude):
  certs_have / certs_in_progress   cert names as in scan.py CERT_RX; a line saying "in progress / expected / pursuing /
                                   studying / scheduled" = in progress, otherwise held
  degree / degree_done_date        the degree line; "Expected <Month> <Year>" = the last day of that month (not done yet),
                                   a past year with no "expected" = done; no degree line = none
  years_it_experience              months in WORK EXPERIENCE roles whose title is an IT / cyber title (scan.title_ok
                                   category words), / 12, rounded down; other jobs count 0
  job_titles_held                  the role titles in WORK EXPERIENCE
  clearance                        an active / current Secret / Top Secret / TS-SCI line
  home                             the first "City, ST" line
  gpa                              "GPA 3.x"
Kept from the existing profile when the resume cannot say: can_obtain_clearance (an eligibility fact, not on resumes; a new
person's run assumes true, labelled).
  python projects/job-hunt/resume_facts.py <resume file> [--out profile.json]   (default out: <run folder>/profile.json)"""
import calendar, datetime as dt, html as H, json, re, sys, zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
args = [a for a in sys.argv[1:]]
sys.argv = [sys.argv[0], "--dry-run"]
sys.path.insert(0, str(HERE))
import scan                                                     # noqa: E402

MONTHS = {m.lower(): i for i, m in enumerate(calendar.month_abbr) if m} | {m.lower(): i for i, m in enumerate(calendar.month_name) if m}
DATE = r"(?:(%s)\.?\s+)?(\d{4})" % "|".join(sorted(MONTHS, key=len, reverse=True))
RANGE = re.compile(DATE + r"\s*(?:-|–|—|to)\s*(?:" + DATE + r"|(present|current|now))", re.I)
HEADS = re.compile(r"^\s*(education|certifications?|technical skills|skills|security knowledge|work experience|experience|employment|"
                   r"projects|summary|objective|additional|volunteer|awards|leadership)\s*$", re.I)
PROG = re.compile(r"in progress|expected|pursuing|studying|scheduled|in-progress|anticipated", re.I)

def text_of(path):
    p = Path(path); suf = p.suffix.lower()
    if suf == ".pdf":
        import pypdf
        return "\n".join(pg.extract_text() or "" for pg in pypdf.PdfReader(str(p)).pages)
    if suf in (".html", ".htm"): return scan.clean(p.read_text(encoding="utf-8", errors="ignore"))
    if suf == ".docx":
        xml = zipfile.ZipFile(str(p)).read("word/document.xml").decode("utf-8", "ignore")
        return H.unescape(re.sub(r"<[^>]+>", "", re.sub(r"</w:p>", "\n", xml)))
    return p.read_text(encoding="utf-8", errors="ignore")

def month_end(y, m): return dt.date(y, m, calendar.monthrange(y, m)[1])

def facts(text, prior=None):
    prior = prior or {}
    lines = [re.sub(r"\s+", " ", l).strip() for l in text.splitlines() if l.strip()]
    ev, f = {}, {}
    have, prog = [], []
    segs = [(seg, l) for l in lines for seg in re.split(r"[;|•·]|,(?![^()]*\))", l) if seg.strip()]   # "A+ (2024); Security+ (in progress)" = 2 facts
    for name, r in scan.CERT_RX.items():
        for seg, l in segs:
            if r.search(seg):
                (prog if PROG.search(seg) else have).append(name); ev[f"cert {name}"] = l; break
    f["certs_have"], f["certs_in_progress"] = sorted(set(have)), sorted(set(prog) - set(have))
    deg = next((l for l in lines if re.search(r"bachelor|b\.s\.|b\.a\.|associate of|associate's|master of|master's|\bm\.s\.", l, re.I)
                and not re.search(r"preferred|required", l, re.I)), "")
    f["degree"] = deg; ev["degree"] = deg
    m = re.search(r"expected\s+" + DATE, deg, re.I) if deg else None
    if m:
        mon = MONTHS.get((m.group(1) or "dec").lower(), 12); f["degree_done_date"] = month_end(int(m.group(2)), mon).isoformat()
    elif deg and re.search(r"(19|20)\d{2}", deg):
        f["degree_done_date"] = dt.date(int(re.findall(r"(?:19|20)\d{2}", deg)[-1]), 1, 1).isoformat()
    else: f["degree_done_date"] = "2099-12-31" if not deg else dt.date.today().isoformat()
    # work experience: each date range line = one role; the title is the text before the dates (or the line above)
    sec, roles = None, []
    for i, l in enumerate(lines):
        h = HEADS.match(l)
        if h: sec = h.group(1).lower(); continue
        if sec not in ("work experience", "experience", "employment"): continue
        r = RANGE.search(l)
        if not r: continue
        title = l[:r.start()].strip(" ,|-–") or (lines[i - 1] if i else "")
        title = re.split(r"\s*(?:,|\||\s[-–—]\s|\bat\b)\s*", title)[0].strip() or title   # "Title, Company" -> "Title"
        title = re.sub(r"\((part-time|full-time|contract|remote|intern)\)", "", title, flags=re.I).strip()
        y1, m1 = int(r.group(2)), MONTHS.get((r.group(1) or "jan").lower(), 1)
        if r.group(5): end = dt.date.today()
        else: end = dt.date(int(r.group(4)), MONTHS.get((r.group(3) or "dec").lower(), 12), 1)
        months = max(0, (end.year - y1) * 12 + end.month - m1 + 1)
        it = bool(scan.INC.search(title))
        roles.append({"title": title, "months": months, "it_role": it, "line": l})
    f["job_titles_held"] = [x["title"] for x in roles]
    f["years_it_experience"] = sum(x["months"] for x in roles if x["it_role"]) // 12
    ev["experience"] = [f"{x['title']}: {x['months']} months, {'IT role (counted)' if x['it_role'] else 'not an IT title (0)'}" for x in roles]
    clr = next((l for l in lines if re.search(r"(active|current)\s+(\w+\s+){0,2}(secret|top secret|ts/sci)", l, re.I)), "")
    f["clearance"] = bool(clr); ev["clearance"] = clr or "no active clearance line"
    home = next((l for l in lines[:6] if re.search(r"[A-Z][a-zA-Z .]+,\s*[A-Z]{2}\b", l)), "")
    hm = re.search(r"([A-Z][a-zA-Z .]+,\s*[A-Z]{2})\b", home)
    f["home"] = hm.group(1).strip() if hm else ""; ev["home"] = f["home"]
    g = next((re.search(r"gpa[:\s]*([0-4]\.\d+)", l, re.I) for l in lines if re.search(r"gpa[:\s]*[0-4]\.\d", l, re.I)), None)
    f["gpa"] = float(g.group(1)) if g else prior.get("gpa")
    f["can_obtain_clearance"] = prior.get("can_obtain_clearance", True)
    if "can_obtain_clearance" not in prior: ev["can_obtain_clearance"] = "A: not on a resume, assumed eligible (US citizen, clean record)"
    f["evidence"] = ev
    return f

if __name__ == "__main__":
    if not args: sys.exit(__doc__)
    src = args[0]
    out = Path(args[args.index("--out") + 1]) if "--out" in args else scan.RUN / "profile.json"
    prior = json.load(open(out, encoding="utf-8")) if out.exists() else {}
    f = facts(text_of(src), prior)
    keep = {k: v for k, v in prior.items() if k.startswith("_") or k in ("strengths",)}
    prof = {**keep, **f, "_what": "Resume facts used by the chance score and the title list (resume_facts.py; every value cites its resume line in evidence).",
            "_source": str(Path(src).resolve().relative_to(HERE.parent.parent)) if HERE.parent.parent in Path(src).resolve().parents else Path(src).name,
            "_read": dt.date.today().isoformat()}
    json.dump(prof, open(out, "w", encoding="utf-8"), indent=1, ensure_ascii=False)
    print(json.dumps({k: v for k, v in prof.items() if not k.startswith("_") and k != "evidence"}, ensure_ascii=False))
    for k, v in f["evidence"].items(): print(f"  {k}: {v}")
'@
$Files['titles.py'] = @'
#!/usr/bin/env python3
"""THE TITLE LIST, built from a RESUME by research (the user 2026-11-20: never the career-services list).
Reads the resume facts (profile.json in the run folder) and title_sources.json, and writes titles.json:
  1. every CyberSeek career-pathway title that fits THE GOAL's major (the 4 IT-path feeder roles + every starting- and
     mid-level cybersecurity role);
  2. the roles each certification on the resume (held or in progress) names on its own page;
  3. the roles the resume's degree program names, when the degree matches;
  4. the job titles the resume itself holds.
Then THE GOAL'S GATE, the same rule for every resume: a title is kept only when scan.title_ok() passes it (an IT / cyber
category word, no senior / manager / director / intern word). Every kept title lists where it came from; every dropped one
says why. Nothing is added or removed by judgment.
Also writes the Layer 1 search groups (titles OR-ed, 6 a search) and the Layer 3 site keywords (one short keyword per title,
distinct), so every title is searched on every layer.
  python projects/job-hunt/titles.py            (folder = JOBHUNT_RUN_DIR or projects/job-hunt)
  python projects/job-hunt/titles.py --show     print the list"""
import datetime as dt, json, os, re, sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.argv = [sys.argv[0], "--dry-run"] + sys.argv[1:]
sys.path.insert(0, str(HERE))
import scan                                                     # noqa: E402
SRC = json.load(open(HERE / "title_sources.json", encoding="utf-8"))
GROUP = 6
# one short site-search keyword per title: the first rule that matches (ordered most specific first)
KEYWORDS = [(r"penetration|pen ?test", "penetration"), (r"vulnerab", "vulnerability"), (r"forensic", "forensics"),
            (r"threat", "threat"), (r"incident", "incident response"), (r"\bsoc\b|security operations", "SOC"),
            (r"cyber", "cyber"), (r"information (systems )?security|infosec", "information security"),
            (r"identity|\biam\b|access management", "identity"), (r"audit", "IT audit"), (r"complian", "compliance"),
            (r"security", "security"), (r"network", "network"), (r"linux", "linux"),
            (r"system(s)? administrator|sysadmin", "systems administrator"), (r"cloud", "cloud"),
            (r"site reliability", "site reliability"), (r"systems engineer", "systems engineer"), (r"systems analyst", "systems analyst"),
            (r"help ?desk", "help desk"), (r"desktop support", "desktop support"), (r"technical support|it support|it specialist", "IT support")]

def norm(t): return re.sub(r"\s+", " ", t.strip())

def build(profile):
    cand = {}                                                     # title -> sources
    def add(t, s): cand.setdefault(norm(t), []).append(s)
    for role, titles in SRC["goal_roles"]["roles"].items():
        for t in titles: add(t, f"CyberSeek: {role}")
    for c in profile.get("certs_have", []) + profile.get("certs_in_progress", []):
        for t in SRC["cert_roles"].get(c, {}).get("roles", []): add(t, f"CompTIA {c} page")
    for name, d in SRC["degree_roles"].items():
        if name != "_what" and re.search(d["match"], profile.get("degree", ""), re.I):
            for t in d["roles"]: add(t, f"degree program page ({name})")
    for t in profile.get("job_titles_held", []): add(t, "held on the resume")
    def level(srcs):
        """Best-chance first (the user 2026-11-20): 1 = held on the resume; 2 = CyberSeek feeder / starting-level role or a role
        the resume's cert page names; 3 = CyberSeek mid-level or the degree page (those name engineer / architect jobs)."""
        lv = []
        for x in srcs:
            if x == "held on the resume": lv.append(1)
            elif x.startswith("CompTIA") or "(feeder)" in x or "(starting)" in x: lv.append(2)
            else: lv.append(3)
        return min(lv)
    kept, dropped = [], []
    for t, srcs in sorted(cand.items(), key=lambda kv: (level(kv[1]), kv[0])):
        if not scan.INC.search(t): dropped.append({"title": t, "why": "not an IT / cyber title (goal category)", "sources": srcs})
        elif scan.EXC.search(t): dropped.append({"title": t, "why": "senior / manager / director / intern word (goal level)", "sources": srcs})
        else:
            kept.append({"title": t, "keyword": keyword(t), "level": level(srcs), "sources": srcs})
    return dict(pack(kept), built=dt.date.today().isoformat(), dropped=dropped,
                **{"from": "resume facts (profile.json) + title_sources.json, never the career-services list"})

def keyword(t): return next((k for r, k in KEYWORDS if re.search(r, t, re.I)), t.lower())

def pack(kept):
    """Titles -> the searches: OR groups of 6 titles, which groups also search remote (security words), one keyword per title."""
    groups = [" OR ".join(f'"{x["title"]}"' for x in kept[i:i + GROUP]) for i in range(0, len(kept), GROUP)]
    sec = re.compile(r"cyber|security|soc\b|threat|incident|vulnerab|penetration|forensic|identity|audit", re.I)
    return {"titles": kept, "layer1_groups": groups, "remote_groups": [i for i, g in enumerate(groups) if sec.search(g)],
            "site_keywords": list(dict.fromkeys(x["keyword"] for x in kept))}

if __name__ == "__main__":
    prof = scan.P
    out = build(prof)
    json.dump(out, open(scan.RUN / "titles.json", "w", encoding="utf-8"), indent=1, ensure_ascii=False)
    print(f"{len(out['titles'])} titles kept, {len(out['dropped'])} dropped -> {scan.RUN / 'titles.json'}; "
          f"{len(out['layer1_groups'])} Layer 1 groups ({len(out['remote_groups'])} also remote), {len(out['site_keywords'])} site keywords")
    if "--show" in sys.argv:
        for x in out["titles"]: print(f"  + L{x['level']} {x['title']:42} [{x['keyword']}]  {'; '.join(x['sources'])}")
        for x in out["dropped"]: print(f"  - {x['title']:42} {x['why']}")
'@
$Files['title_sources.json'] = @'
{
 "_what": "RESEARCH the job-title lists are built from (the user 2026-11-20: 'never the career-services list; a research-based look at the resume, a very broad list of every job that matches it and fits the goal'). titles.py turns a resume's facts into titles.json with these rules only. Each list is copied from the named page on the date shown; nothing is added by judgment.",
 "goal_roles": {
  "_what": "THE GOAL'S MAJOR (Cybersecurity): the CyberSeek cybersecurity career pathway roles that fit it = the four IT-path FEEDER roles (the user 2026-11-20: 'security + IT path jobs') + every STARTING-level and MID-level role. Advanced-level roles (manager / engineer / architect) are left out because CyberSeek classes them by experience the goal's resume does not have; Financial and Risk Analysis is left out (finance, not the major).",
  "source": "CyberSeek Cybersecurity Career Pathway (CompTIA / Lightcast / NICE), https://www.cyberseek.org/pathway.html, 'Common Job Titles' per role, read 2026-11-20",
  "roles": {
   "IT Support (feeder)": ["IT Specialist", "IT Support Specialist", "Desktop Support Technician", "Help Desk Technician", "Technical Support Specialist"],
   "Networking (feeder)": ["Network Engineer", "Systems Administrator", "Automation Engineer", "Network Administrator", "Linux System Administrator"],
   "Security Intelligence (feeder)": ["Intelligence Analyst", "Security Analyst", "Special Agent", "IT Security Analyst", "SOC Analyst"],
   "Systems Engineering (feeder)": ["Systems Engineer", "Business Systems Analyst", "Systems Analyst", "Site Reliability Engineer", "Cloud Engineer"],
   "Cybersecurity Specialist (starting)": ["Cybersecurity Specialist", "Information Security Specialist", "Cybersecurity Analyst", "Cybersecurity Intern", "Cybersecurity Associate"],
   "Cyber Crime Analyst (starting)": ["Cyber Threat Intelligence Analyst", "Cyber Threat Analyst", "Threat Intelligence Analyst", "Director of Consulting Services", "Digital Forensics Analyst"],
   "Incident & Intrusion Analyst (starting)": ["Cyber Threat Hunter", "Incident Response Analyst", "Incident Manager", "Cybersecurity Incident Response Analyst", "Major Incident Manager"],
   "IT Auditor (starting)": ["IT Auditor", "Auditor", "Travel Occupational Therapist", "Audit Supervisor", "Travel Speech Language Pathologist"],
   "Cybersecurity Analyst (mid)": ["Cybersecurity Analyst", "Information Security Analyst", "Information Systems Security Officer", "Subject Matter Expert", "IT Security Analyst"],
   "Penetration & Vulnerability Tester (mid)": ["Penetration Tester", "Vulnerability Management Analyst", "Vulnerability Analyst", "Vulnerability Researcher", "Security Consultant"]
  }
 },
 "cert_roles": {
  "_what": "Roles each certification's own page names (CompTIA, read 2026-11-20). A cert on the resume (held or in progress) adds its roles.",
  "A+": {"source": "https://www.comptia.org/certifications/a (DoD 8140 approved work roles; 'roles like IT support specialist and help desk technician')", "roles": ["Technical Support Specialist", "System Administrator", "Cyber Defense Infrastructure Support Specialist", "IT Support Specialist", "Help Desk Technician"]},
  "Network+": {"source": "https://www.comptia.org/certifications/network (NICE and DoD 8140 work roles)", "roles": ["Technical Support Specialist", "Network Operations Specialist", "System Administrator"]},
  "Security+": {"source": "https://www.comptia.org/certifications/security (job role cards)", "roles": ["Security Analyst", "Security Engineer", "Systems Administrator"]},
  "CySA+": {"source": "https://www.comptia.org/certifications/cybersecurity-analyst (job role card)", "roles": ["Security Analyst"]}
 },
 "degree_roles": {
  "_what": "Roles the degree program's own page names. A matching degree on the resume (finished or in progress) adds them.",
  "cybersecurity": {"match": "cyber ?security|information assurance|information security", "source": "CyberSeek Cybersecurity Career Pathway, https://www.cyberseek.org/pathway.html (Cybersecurity Analyst, Penetration & Vulnerability Tester, Cybersecurity Engineer, Cybersecurity Architect) and the NICE Framework (NIST SP 800-181, 2017) work role Vulnerability Assessment Analyst", "roles": ["Cybersecurity Analyst", "Cybersecurity Engineer", "Vulnerability Assessment Analyst", "Cybersecurity Architect", "Penetration Tester"]}
 }
}
'@
$Files['criteria.json'] = @'
{
 "preferences": {
  "max_commute_minutes": 90,
  "pay_min": null,
  "pay_max": null,
  "max_posting_age_days": 120,
  "require_requirements_section": true
 },
 "weights": {
  "pay": 0.2,
  "chance": 0.5,
  "path": 0.15,
  "commute": 0.15
 },
 "pay_scale": {
  "zero_at": 40000,
  "full_at": 110000
 },
 "include": [
  "soc\\b",
  "security operations",
  "incident response",
  "cyber",
  "information security",
  "it security",
  "security analyst",
  "security specialist",
  "security technician",
  "identity",
  "\\biam\\b",
  "access management",
  "access governance",
  "vulnerability",
  "threat",
  "detection",
  "it compliance",
  "security compliance",
  "technology compliance",
  "cyber compliance",
  "it audit",
  "technology audit",
  "it auditor",
  "systems? administrator",
  "it administrator",
  "network (support|technician|operations|security)",
  "\\bnoc\\b",
  "service desk",
  "help ?desk",
  "it support",
  "technology support",
  "desktop support",
  "end user",
  "technical support",
  "deskside",
  "\\bit specialist\\b",
  "information technology specialist",
  "infosec",
  "technology analyst",
  "\\bit analyst",
  "it specialist",
  "systems analyst",
  "technical analyst",
  "information assurance",
  "application support",
  "technology associate",
  "apprentice",
  "technology development program",
  "early career",
  "\\bgrc\\b",
  "it technician",
  "computer technician",
  "data center technician",
  "forensic",
  "penetration",
  "pen ?test",
  "security engineer",
  "security consultant",
  "network (administrator|engineer)",
  "cloud engineer",
  "systems? engineer",
  "site reliability",
  "information systems security",
  "linux"
 ],
 "exclude": [
  "senior",
  "\\bsr\\.?\\b",
  "\\blead\\b",
  "principal",
  "director",
  "\\bvp\\b",
  "vice president",
  "manager",
  "head of",
  "executive",
  "architect",
  "\\bstaff\\b",
  "\\bavp\\b",
  "\\biii\\b",
  "\\biv\\b",
  "\\bintern\\b",
  "internship",
  "summer analyst",
  "expert",
  "officer",
  "supervisory",
  "supervis"
 ],
 "commute_minutes": {},
 "remote_ok": true,
 "tracks": {
  "SOC / Incident Response": {
   "match": [
    "soc\\b",
    "security operations",
    "incident response",
    "threat",
    "detection"
   ]
  },
  "IAM": {
   "match": [
    "identity",
    "\\biam\\b",
    "access management",
    "access governance"
   ]
  },
  "Vulnerability": {
   "match": [
    "vulnerability"
   ]
  },
  "Network Security": {
   "match": [
    "network security"
   ]
  },
  "Security Analyst": {
   "match": [
    "cyber",
    "information security",
    "it security",
    "security analyst",
    "security specialist",
    "security technician",
    "infosec",
    "\\(inf ?sec\\)"
   ]
  },
  "Compliance / IT Audit": {
   "match": [
    "compliance",
    "audit"
   ]
  },
  "Systems Administrator": {
   "match": [
    "systems? administrator",
    "it administrator",
    "sysadmin"
   ]
  },
  "Network / NOC": {
   "match": [
    "network",
    "\\bnoc\\b"
   ]
  },
  "IT Analyst": {
   "match": [
    "technology analyst",
    "\\bit analyst",
    "it specialist",
    "systems analyst",
    "technical analyst",
    "information assurance",
    "application support",
    "technology associate",
    "apprentice",
    "technology development program",
    "early career",
    "\\bgrc\\b"
   ]
  },
  "IT Support": {
   "match": [
    "service desk",
    "help ?desk",
    "it support",
    "technology support",
    "desktop support",
    "end user",
    "technical support",
    "deskside",
    "custspt",
    "customer support"
   ]
  }
 },
 "layer1": {
  "jsearch": false,
  "monthly_budget": 180,
  "recheck_budget": 20,
  "date_posted": {
   "full": "month",
   "weekly": "week"
  },
  "allowed_states": [
   "AL",
   "AK",
   "AZ",
   "AR",
   "CA",
   "CO",
   "CT",
   "DE",
   "FL",
   "GA",
   "HI",
   "ID",
   "IL",
   "IN",
   "IA",
   "KS",
   "KY",
   "LA",
   "ME",
   "MD",
   "MA",
   "MI",
   "MN",
   "MS",
   "MO",
   "MT",
   "NE",
   "NV",
   "NH",
   "NJ",
   "NM",
   "NY",
   "NC",
   "ND",
   "OH",
   "OK",
   "OR",
   "PA",
   "RI",
   "SC",
   "SD",
   "TN",
   "TX",
   "UT",
   "VT",
   "VA",
   "WA",
   "WV",
   "WI",
   "WY",
   "DC"
  ],
  "title_groups": [
   "\"SOC analyst\" OR \"security operations center analyst\" OR \"security operations analyst\" OR \"incident response analyst\"",
   "\"cybersecurity analyst\" OR \"information security analyst\" OR \"IT security specialist\" OR \"cybersecurity technician\" OR \"network security technician\"",
   "\"identity and access management analyst\" OR \"vulnerability management analyst\" OR \"vulnerability analyst\"",
   "\"IT compliance analyst\" OR \"security compliance analyst\" OR \"IT auditor\" OR \"IT audit associate\"",
   "\"systems administrator\" OR \"IT administrator\" OR \"network support technician\" OR \"network technician\" OR \"NOC technician\"",
   "\"IT support specialist\" OR \"desktop support technician\" OR \"help desk\"",
   "\"technology analyst\" OR \"IT analyst\" OR \"IT specialist\" OR \"information assurance analyst\" OR \"IT apprentice\" OR \"technology development program\""
  ],
  "areas": [],
  "remote_groups": [
   1,
   5
  ],
  "max_pages": 2,
  "job_requirements": null
 },
 "employer_filter": {
  "financial_names": [
   "bank",
   "bancorp",
   "financial",
   "credit union",
   "insurance",
   "investment|investors",
   "capital one",
   "trust\\b",
   "securities",
   "asset management",
   "wealth",
   "mortgage",
   "payments?\\b",
   "fintech",
   "federal reserve",
   "jpmorgan",
   "chase",
   "citi\\b",
   "citigroup",
   "barclays",
   "vanguard",
   "\\bsei\\b",
   "t\\. ?rowe",
   "m&t",
   "wsfs",
   "fulton",
   "lincoln financial",
   "chubb",
   "sallie mae",
   "\\bpnc\\b",
   "\\btd\\b",
   "wells fargo",
   "morgan stanley",
   "discover (financial|bank)|discover\\b(?!y)",
   "\\bally\\b",
   "santander",
   "truist",
   "citizens (bank|financial)",
   "bny",
   "state street",
   "fidelity",
   "nationwide (insurance|mutual|financial)",
   "prudential",
   "metlife",
   "travelers",
   "navy federal",
   "susquehanna",
   "\\bsig\\b",
   "visa\\b",
   "mastercard",
   "american express",
   "amex",
   "paypal",
   "fiserv",
   "jack henry",
   "\\bfis\\b",
   "nasdaq",
   "\\bcme\\b"
  ],
  "financial_text": [
   "\\bbank(ing)? (holding|institution)",
   "financial institution",
   "financial services (firm|company|organization|industry)",
   "credit union",
   "fintech",
   "insurance (company|carrier|provider)",
   "asset management firm",
   "investment (management|firm|bank)",
   "payments company",
   "community bank",
   "regional bank",
   "global bank"
  ],
  "staffing": [
   "robert half",
   "teksystems",
   "insight global",
   "apex systems",
   "randstad",
   "kforce",
   "adecco",
   "modis",
   "akkodis",
   "aerotek",
   "cybercoders",
   "motion recruitment",
   "beacon hill",
   "experis",
   "manpower",
   "kelly services",
   "collabera",
   "judge group"
  ],
  "federal_financial": [
   "federal deposit insurance",
   "\\bfdic\\b",
   "comptroller of the currency",
   "\\bocc\\b",
   "securities and exchange",
   "treasury",
   "internal revenue",
   "\\birs\\b",
   "fiscal service",
   "consumer financial protection",
   "federal housing finance",
   "national credit union",
   "commodity futures",
   "federal reserve",
   "u\\.s\\. mint|united states mint",
   "engraving and printing",
   "farm credit",
   "federal retirement thrift",
   "pension benefit guaranty",
   "export-import bank",
   "financial crimes enforcement|fincen"
  ]
 },
 "layer4": {
  "on": true,
  "monthly_cap_usd": 4.5,
  "usd_per_1000": {
   "linkedin": 0.4,
   "dice": 0.96,
   "handshake": 0.05,
   "careers": 4.0,
   "glassdoor": 0.4
  },
  "usd_per_start": {
   "linkedin": 0.001,
   "dice": 0.001,
   "handshake": 0.005,
   "careers": 0.0001,
   "glassdoor": 0.001
  },
  "min_description_chars": 300,
  "parallel_runs": 4,
  "linkedin": {
   "actor": "valig~linkedin-jobs-scraper",
   "limit": 20,
   "limit_remote": 20,
   "date_posted": {
    "full": "r2592000",
    "weekly": "r604800"
   }
  },
  "dice": {
   "actor": "solidcode~dice-scraper",
   "center": "",
   "radius_miles": 75,
   "per_query": 10,
   "per_query_remote": 6,
   "posted": {
    "full": "",
    "weekly": "SEVEN"
   }
  },
  "handshake": {
   "actor": "maximedupre~handshake-jobs-scraper",
   "max_items": 200,
   "posted_days": {
    "full": 30,
    "weekly": 30
   }
  },
  "careers": {
   "actor": "jobo.world~ats-jobs-api",
   "page_size": 15,
   "page_size_remote": 10,
   "posted_after": {
    "full": "30 days ago",
    "weekly": "7 days ago"
   }
  },
  "sites": [
   "linkedin",
   "dice",
   "handshake",
   "glassdoor"
  ],
  "glassdoor": {
   "actor": "valig~glassdoor-jobs-scraper",
   "center": "",
   "radius": 50,
   "limit": 20,
   "limit_remote": 10,
   "days_old": {
    "full": 30,
    "weekly": 7
   }
  }
 },
 "layer2": {
  "date_posted": {
   "full": null,
   "weekly": 7
  },
  "results_per_page": 500,
  "queries": [],
  "max_grade": 9,
  "hiring_paths": [
   "public",
   "graduates"
  ]
 },
 "model": {
  "chance": {
   "median_days_to_fill": 39,
   "median_days_to_fill_kind": "S",
   "median_days_to_fill_source": "SHRM 2026 Recruiting Executives Benchmarking data brief: 'Time-to-fill has decreased to a median of 39 calendar days for nonexecutive positions' (shrm.org/topics-tools/research/recruiting-benchmarking, read 2026-11-20)",
   "unknown_age_days": 14,
   "unknown_age_kind": "A (posting date not given)",
   "halving_per_missing_item": 0.5,
   "halving_kind": "A until calibrate.py has 20 outcomes per Fit group (no public source measures how often a missing requirement is waived)",
   "deal_breakers": [
    "active clearance",
    "bachelor's required with no 'or equivalent' / 'or N years' / students-accepted wording (until the resume's degree date)",
    "master's required",
    "a required cert that is not held or in progress (Security+ / Network+ in progress = After <cert>, never a deal-breaker)",
    "DoD 8570/8140 IAT III / IAM II+",
    "federal: OPM grade rule unmet (GS-5+ needs a bachelor's or 3 yrs), grade above GS-9",
    "Recent Graduates hiring path before the degree is finished"
   ],
   "deal_breakers_kind": "Y (the user 2026-11-20) applied to F (the posting's REQUIRED section). Required YEARS are never a deal-breaker (years curve).",
   "implied_experience": "no required years stated but the title says II / Tier 2 / Level 2 / Intermediate, or the posted pay is above the local MEDIAN (p50) for the job type (S: entry-level pay sits at the bottom of the local range) -> one missing item",
   "opm_source": "OPM qualification standard, Administrative and Management positions (covers GS-2210 IT Management): GS-5 = 4-year course of study leading to a bachelor's or 3 years general experience; GS-7 = 1 year specialized at GS-5 or Superior Academic Achievement; GS-9 = master's or 1 year specialized at GS-7",
   "calibration_min_outcomes": 20,
   "unknown_requirements": "the posting text names no requirements at all (a short snippet) -> one missing item (A), Met says to open the link",
   "years_midpoint": 4.5,
   "years_steepness": 0.75,
   "years_kind": "Y (the user 2026-11-20: '3+ years is not a deal-breaker, the knowledge matters; the length should matter once I get into the 5-6 range'): gap 1 -> x0.99, 2 -> 0.97, 3 -> 0.88, 4 -> 0.66, 5 -> 0.34, 6 -> 0.12, 7 -> 0.04; replaced by M once calibrate.py has outcomes"
  },
  "pay": {
   "source": "BLS Occupational Employment and Wage Statistics (OEWS) May 2025, national (all of the US), series OEUN0000000000000<code><01|11-15>, pulled from api.bls.gov 2026-12-29",
   "kind": "S",
   "occupations": {
    "151212": {
     "name": "Information Security Analysts",
     "employment": 190650,
     "p10": 75090,
     "p25": 97810,
     "p50": 129180,
     "p75": 163500,
     "p90": 199850
    },
    "151232": {
     "name": "Computer User Support Specialists",
     "employment": 717190,
     "p10": 40980,
     "p25": 49000,
     "p50": 61860,
     "p75": 79040,
     "p90": 100540
    },
    "151231": {
     "name": "Computer Network Support Specialists",
     "employment": 146190,
     "p10": 47120,
     "p25": 58240,
     "p50": 76220,
     "p75": 98750,
     "p90": 127780
    },
    "151244": {
     "name": "Network and Computer Systems Administrators",
     "employment": 314340,
     "p10": 62640,
     "p25": 78010,
     "p50": 99130,
     "p75": 126640,
     "p90": 155050
    },
    "132011": {
     "name": "Accountants and Auditors",
     "employment": 1449500,
     "p10": 56020,
     "p25": 67020,
     "p50": 83680,
     "p75": 109810,
     "p90": 144090
    },
    "151211": {
     "name": "Computer Systems Analysts",
     "employment": 519530,
     "p10": 67340,
     "p25": 82860,
     "p50": 105850,
     "p75": 134110,
     "p90": 167710
    },
    "151299": {
     "name": "Computer Occupations, All Other",
     "employment": 435370,
     "p10": 55940,
     "p25": 79370,
     "p50": 116580,
     "p75": 157500,
     "p90": 188470
    }
   },
   "mixture": [
    "151212",
    "151232",
    "151231",
    "151244",
    "151211",
    "151299"
   ],
   "estimate_percentile": "p10",
   "estimate_kind": "S (an entry-level posting with no pay shown is estimated at its job type's local 10th percentile)",
   "implied_experience_above": "p50"
  },
  "track_occupation": {
   "SOC / Incident Response": "151212",
   "IAM": "151212",
   "Vulnerability": "151212",
   "Network Security": "151212",
   "Security Analyst": "151212",
   "Compliance / IT Audit": "132011",
   "Systems Administrator": "151244",
   "Network / NOC": "151231",
   "IT Support": "151232",
   "IT Analyst": "151211",
   "Other": "151299"
  },
  "path": {
   "it_weight": 0.5,
   "it_weight_kind": "Y (a skill in the major but not security counts half toward the security-engineer path)",
   "finance_bonus": 10,
   "finance_bonus_kind": "Y (the user 2026-11-20: any employer counts; a financial employer is a small Path bonus, the user's long-term target is finance security)",
   "none_found": 50,
   "none_found_kind": "A (no skill words found: neutral)",
   "security_terms": {
    "security": "\\bsecurity\\b",
    "cyber": "cyber",
    "firewall": "firewall",
    "SIEM": "\\bsiem\\b|splunk|sentinel|qradar",
    "incident response": "incident (response|handling)",
    "vulnerability": "vulnerab",
    "patching": "\\bpatch",
    "IAM": "\\biam\\b|identity|access (control|management|governance)",
    "MFA": "\\bmfa\\b|multi-?factor",
    "encryption": "encrypt|cryptograph|\\bpki\\b",
    "forensics": "forensic",
    "threat": "threat",
    "malware": "malware|ransomware|phishing",
    "endpoint protection": "\\bedr\\b|endpoint (protection|detection|security)|antivirus|anti-virus|crowdstrike|defender",
    "IDS/IPS": "\\bids\\b|\\bips\\b|intrusion",
    "penetration testing": "penetration|pen ?test",
    "risk": "\\brisk",
    "compliance": "complian",
    "NIST/ISO/CIS": "\\bnist\\b|iso ?27001|\\bcis\\b|\\bstig\\b|\\brmf\\b",
    "audit": "\\baudit",
    "hardening": "harden",
    "zero trust": "zero trust|least privilege",
    "logs": "log (analysis|review|monitor)|event log|syslog",
    "DLP": "\\bdlp\\b|data loss",
    "SOC": "\\bsoc\\b|security operations",
    "scanning tools": "nessus|qualys|tenable|nmap|wireshark",
    "DoD cyber": "8570|8140|\\bia(t|m)\\b"
   },
   "it_terms": {
    "Windows": "windows",
    "Linux": "linux|unix",
    "macOS": "mac ?os",
    "Active Directory": "active directory|group policy",
    "Microsoft 365": "office 365|microsoft 365|\\bo365\\b|exchange",
    "cloud": "\\bcloud|\\baws\\b|azure",
    "virtualization": "vmware|virtual|hyper-v",
    "servers": "\\bserver",
    "networking": "\\bnetwork",
    "TCP/IP": "tcp/ip|\\bdns\\b|\\bdhcp\\b|subnet",
    "routers/switches": "router|switch|vlan",
    "wireless": "wireless|wi-?fi",
    "VPN": "\\bvpn\\b",
    "troubleshooting": "troubleshoot",
    "hardware": "hardware|desktop|laptop|peripheral",
    "printers": "printer",
    "mobile devices": "mobile device|iphone|android",
    "imaging": "imaging|sccm|intune|endpoint manag",
    "ticketing": "ticket|servicenow|remedy|jira",
    "backup": "backup",
    "scripting": "script|powershell|python|bash",
    "SQL/databases": "\\bsql\\b|database",
    "ITIL": "\\bitil\\b",
    "operating systems": "operating system",
    "IT support": "help ?desk|service desk|technical support|it support|desktop support"
   },
   "off_terms": {
    "audio-visual": "audio[- ]?visual|\\bvtc\\b|video teleconferenc",
    "cabling": "cabling|cable pull",
    "physical labor": "forklift|warehouse|lift (up to )?\\d+ ?(lb|pound)",
    "sales": "\\bsales\\b|quota",
    "retail/cash": "retail|cash handling",
    "driving": "driver'?s licen[cs]e",
    "non-IT engineering": "mechanical engineer|electrical engineer|civil engineer|\\bcad\\b|solidworks|\\bplc\\b|propulsion|machining"
   }
  },
  "commute": {
   "max_minutes": 90,
   "full_week_days": 5,
   "hybrid_unstated_days": 3
  },
  "fit_groups": [
   "Qualifies now",
   "Stretch",
   "After Security+",
   "After Network+",
   "Not yet"
  ]
 }
}
'@

try { Main }
catch { if ("$_" -ne 'stop') { Write-Host "ERROR: $_" -ForegroundColor Red } }
finally {
    foreach ($v in 'APIFY_TOKEN', 'USAJOBS_KEY', 'USAJOBS_EMAIL') { Remove-Item "Env:$v" -ErrorAction SilentlyContinue }
    if ($Script:Work -and (Test-Path $Script:Work)) { Remove-Item -Recurse -Force $Script:Work -ErrorAction SilentlyContinue }   # the resume text never stays behind
}
