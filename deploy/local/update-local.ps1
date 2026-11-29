<#
deploy/local/update-local.ps1 - bring a Windows development computer up to date:
  1. both projects (MokaCo.HRMS and the sibling mokaco-web-mantine) are switched from GitLab to GitHub and put on
     the latest dev (or the branch given with -Branch);
  2. the local database gets the numbered docs/ scripts it lacks (deploy/check-scripts.sql), applied in number
     order with sqlcmd -I -b, after a backup - the same scripts, in the same order, as the test and live databases.

Run it in PowerShell (it changes nothing before it has shown what it will do and you typed YES):

  powershell -ExecutionPolicy Bypass -File update-local.ps1 -Path D:\Projects\MokaCo.HRMS
  ... -Check            only says what it would do; changes nothing
  ... -SkipGit          only the database
  ... -SkipDatabase     only the code
  ... -Server .\SQLEXPRESS -Database MokaCo_HRMS_Dev     another server or database than appsettings.Local.json names
  ... -SqlUser sa       SQL login instead of Windows authentication (the password is asked, hidden, never stored)
  ... -OtherServer      allow a SQL Server that is not on this computer (a local Docker or virtual machine; never the
                        live or test server)

Download it OUTSIDE the project folder (for example into Downloads) the first time, and close Visual Studio first.
The server and database are found as the API finds them: MokaCo.HRMS.API\appsettings.json, then
appsettings.Development.json, then appsettings.Local.json, then the environment variable ConnectionStrings__MokaCo.

Nothing is ever lost:
  - local changes that were not committed are stashed ("git stash list" shows them; "git stash pop" brings them back);
  - the commit each project was on is kept as a branch before-github-<time>;
  - the old GitLab address stays as the remote "gitlab";
  - the database is backed up (COPY_ONLY) into SQL Server's backup folder before the first script runs.

Database safety (the same rules as deploy/test-env/apply-sql-test.sh): some old scripts start with
"USE MokaCo_HRMS;". When the local database has another name, that line is removed from a temporary copy, a copy
that still points at another database is refused, and every copy first checks it is connected to the right one.
The scripts are read as UTF-8 (-f 65001): without it Windows sqlcmd reads them in the OEM code page and the Arabic
texts in them are stored wrongly.

It never touches any database but the one it names before asking, and refuses a SQL Server that is not on this
computer unless -OtherServer is given.
#>
[CmdletBinding()]
param(
    [string]$Path,
    [string]$Branch = 'dev',
    [string]$Server,
    [string]$Database,
    [string]$SqlUser,
    [switch]$Check,
    [switch]$SkipGit,
    [switch]$SkipDatabase,
    [switch]$OtherServer
)

$ErrorActionPreference = 'Stop'
$ApiUrl = 'https://github.com/bfa-14/MokaCo.HRMS.git'
$WebUrl = 'https://github.com/bfa-14/mokaco-web-mantine.git'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Say([string]$Text)  { Write-Host "==> $Text" -ForegroundColor Cyan }
function Info([string]$Text) { Write-Host "    $Text" }
function Warn([string]$Text) { Write-Host "[!] $Text" -ForegroundColor Yellow }
function Stop-Here([string]$Text) { Write-Host "[x] $Text" -ForegroundColor Red; exit 1 }

# Runs a program and returns its exit code and output lines. Windows PowerShell 5.1 turns a program's error
# output into errors that stop the script when $ErrorActionPreference is Stop, so it is Continue here.
# Only programs are run (never a function or alias of the same name).
function Run([string]$Exe, [string[]]$ArgList) {
    $app = Get-Command $Exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $app) { Stop-Here "$Exe is not installed (or not on the PATH)." }
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $app.Source @ArgList 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $old
    }
    [pscustomobject]@{ Code = $code; Out = @($out) }
}

function Invoke-Git([string]$Dir, [string[]]$ArgList) { Run 'git' (@('-C', $Dir) + $ArgList) }

# GitHub written as SSH (git@github.com:owner/repo) or with a user name (https://user@github.com/...) is still GitHub.
function Normalize-Url([string]$U) {
    $U = $U.Trim() -replace '^(?:ssh://)?git@github\.com[:/]', 'https://github.com/' -replace '^https://[^@/]+@', 'https://'
    ($U.TrimEnd('/') -replace '\.git$', '').ToLowerInvariant()
}
function Same-Url([string]$A, [string]$B) { (Normalize-Url $A) -eq (Normalize-Url $B) }

# ---- where the projects are ---------------------------------------------------------------------------------------
if (-not $Path) {
    # run from inside a checkout (deploy\local\update-local.ps1): its root
    if ($PSScriptRoot -and (Test-Path (Join-Path $PSScriptRoot '..\..\MokaCo.HRMS.slnx'))) {
        $Path = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    } else {
        Stop-Here 'Say where the project is: -Path <folder of MokaCo.HRMS>'
    }
}
if (-not (Test-Path $Path)) { Stop-Here "$Path does not exist." }
$Path = (Resolve-Path $Path).Path
$WebPath = Join-Path (Split-Path -Parent $Path) 'mokaco-web-mantine'
Say "MokaCo.HRMS:        $Path"
Info "mokaco-web-mantine: $WebPath$(if (-not (Test-Path $WebPath)) { ' (not there yet: it will be cloned)' })"
if ($Check) { Info '-Check: nothing will be changed.' }

if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) { Stop-Here 'git is not installed (https://git-scm.com/download/win).' }

# ---- the server and the database the local API uses (read now: the git step may stash a changed appsettings.json) ----
# As the API layers them: appsettings.json, appsettings.Development.json, appsettings.Local.json, then the environment.
# Their // and /* */ comments and trailing commas (which .NET accepts) are removed first: ConvertFrom-Json refuses them.
function Remove-JsonComments([string]$Text) {
    $sb = New-Object Text.StringBuilder
    $i = 0; $inStr = $false
    while ($i -lt $Text.Length) {
        $c = $Text[$i]
        if ($inStr) {
            [void]$sb.Append($c)
            if ($c -eq [char]'\' -and $i + 1 -lt $Text.Length) { [void]$sb.Append($Text[$i + 1]); $i += 2; continue }
            if ($c -eq [char]'"') { $inStr = $false }
            $i++; continue
        }
        if ($c -eq [char]'"') { $inStr = $true; [void]$sb.Append($c); $i++; continue }
        if ($c -eq [char]'/' -and $i + 1 -lt $Text.Length -and $Text[$i + 1] -eq [char]'/') {
            while ($i -lt $Text.Length -and $Text[$i] -ne [char]"`n") { $i++ }
            continue
        }
        if ($c -eq [char]'/' -and $i + 1 -lt $Text.Length -and $Text[$i + 1] -eq [char]'*') {
            $end = $Text.IndexOf('*/', $i + 2)
            if ($end -lt 0) { break }
            $i = $end + 2; continue
        }
        [void]$sb.Append($c); $i++
    }
    [regex]::Replace($sb.ToString(), ',(\s*[}\]])', '$1')
}
$conn = $null; $connSource = $null
foreach ($name in @('appsettings.json', 'appsettings.Development.json', 'appsettings.Local.json')) {
    $file = Join-Path $Path "MokaCo.HRMS.API\$name"
    if (-not (Test-Path $file)) { continue }
    try {
        $v = ((Remove-JsonComments ([IO.File]::ReadAllText($file, [Text.Encoding]::UTF8))) | ConvertFrom-Json).ConnectionStrings.MokaCo
        if ($v) { $conn = $v; $connSource = "MokaCo.HRMS.API\$name" }
    } catch { Warn "could not read MokaCo.HRMS.API\$name ($($_.Exception.Message)): it is skipped" }
}
if ($env:ConnectionStrings__MokaCo) { $conn = $env:ConnectionStrings__MokaCo; $connSource = 'the environment variable ConnectionStrings__MokaCo' }
$connUser = $null
if ($conn) {
    if (-not $Server   -and $conn -match '(?i)(?:^|;)\s*(?:Server|Data Source|Address|Addr)\s*=\s*([^;]+)') { $Server = $Matches[1].Trim() }
    if (-not $Database -and $conn -match '(?i)(?:^|;)\s*(?:Database|Initial Catalog)\s*=\s*([^;]+)')      { $Database = $Matches[1].Trim() }
    if ($conn -match '(?i)(?:^|;)\s*(?:User Id|UID|User)\s*=\s*([^;]+)') { $connUser = $Matches[1].Trim() }
}
if (-not $Server) { $Server = 'localhost' }
if (-not $SqlUser -and $connUser -and $conn -notmatch '(?i)(Integrated Security|Trusted_Connection)\s*=\s*(true|yes|sspi)') { $SqlUser = $connUser }
if ($Server -match '^\s*tcp:') { $Server = $Server -replace '^\s*tcp:', '' }
if (-not $SkipDatabase) { Info "database: $(if ($Database) { $Database } else { '(not named)' }) on $Server (from $(if ($connSource) { $connSource } else { 'the defaults' }); -Server / -Database choose another)" }

# ---- 1. the code --------------------------------------------------------------------------------------------------
function Plan-Repo([string]$Dir, [string]$Url) {
    $p = [ordered]@{ Dir = $Dir; Url = $Url; Exists = (Test-Path (Join-Path $Dir '.git')); Origin = $null; Dirty = @(); Head = $null; HeadName = $null }
    if (-not $p.Exists) {
        if (Test-Path $Dir) { Stop-Here "$Dir exists but is not a git checkout. Move it away first." }
        return [pscustomobject]$p
    }
    $r = Invoke-Git $Dir @('remote', 'get-url', 'origin'); if ($r.Code -eq 0) { $p.Origin = ($r.Out -join '').Trim() }
    $r = Invoke-Git $Dir @('status', '--porcelain'); if ($r.Code -ne 0) { Stop-Here "git status failed in ${Dir}: $($r.Out -join ' ')" }
    $p.Dirty = @($r.Out | Where-Object { $_ -ne '' })
    $r = Invoke-Git $Dir @('rev-parse', 'HEAD'); if ($r.Code -eq 0) { $p.Head = ($r.Out -join '').Trim() }
    $r = Invoke-Git $Dir @('rev-parse', '--abbrev-ref', 'HEAD'); if ($r.Code -eq 0) { $p.HeadName = ($r.Out -join '').Trim() }
    if ($p.Origin -and -not (Same-Url $p.Origin $Url)) {
        if ($PSCommandPath -and $PSCommandPath.StartsWith($Dir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
            Stop-Here "This script is inside $Dir, which is not on GitHub yet: put it outside the project (for example in Downloads) and run it from there."
        }
        $g = Invoke-Git $Dir @('remote', 'get-url', 'gitlab')
        if ($g.Code -eq 0) { Stop-Here "$Dir already has a remote named 'gitlab' and origin is not GitHub ($($p.Origin)). Tell Claude what 'git -C $Dir remote -v' shows." }
    }
    [pscustomobject]$p
}

function Describe-Repo($p) {
    Say $p.Dir
    if (-not $p.Exists) { Info "will be cloned from $($p.Url), branch $Branch"; return }
    if (-not $p.Origin) { Info "no origin: GitHub ($($p.Url)) will be added as origin" }
    elseif (Same-Url $p.Origin $p.Url) { Info "origin is already GitHub" }
    else { Info "origin is $($p.Origin): it will be kept as 'gitlab' and GitHub ($($p.Url)) becomes origin" }
    Info "now on $($p.HeadName) at $(if ($p.Head) { $p.Head.Substring(0, 8) } else { '(no commit)' }); it is kept as branch before-github-$Stamp"
    if ($p.Dirty.Count) { Info "$($p.Dirty.Count) changed file(s) not committed: they will be stashed (git stash list)"; $p.Dirty | Select-Object -First 8 | ForEach-Object { Info "  $_" } }
    Info "then: $Branch = GitHub's $Branch (git checkout -B $Branch origin/$Branch); a local $Branch with commits GitHub lacks is kept as before-github-$Stamp-$Branch"
}

function Update-Repo($p) {
    Say $p.Dir
    if (-not $p.Exists) {
        $r = Run 'git' @('clone', '--branch', $Branch, $p.Url, $p.Dir)
        $r.Out | ForEach-Object { Info $_ }
        if ($r.Code -ne 0) { Stop-Here "git clone failed (above). If GitHub asked you to sign in, sign in and run this again." }
        return
    }
    if (-not $p.Origin) {
        $r = Invoke-Git $p.Dir @('remote', 'add', 'origin', $p.Url); if ($r.Code -ne 0) { Stop-Here ($r.Out -join ' ') }
    } elseif (-not (Same-Url $p.Origin $p.Url)) {
        $r = Invoke-Git $p.Dir @('remote', 'rename', 'origin', 'gitlab'); if ($r.Code -ne 0) { Stop-Here ($r.Out -join ' ') }
        $r = Invoke-Git $p.Dir @('remote', 'add', 'origin', $p.Url); if ($r.Code -ne 0) { Stop-Here ($r.Out -join ' ') }
        Info "origin is now GitHub; the old address is the remote 'gitlab'"
    }
    $r = Invoke-Git $p.Dir @('fetch', 'origin', '--prune')
    if ($r.Code -ne 0) { $r.Out | ForEach-Object { Info $_ }; Stop-Here "git fetch from GitHub failed (above). If it asked you to sign in, sign in and run this again. Nothing else was changed in $($p.Dir)." }
    $r = Invoke-Git $p.Dir @('rev-parse', '--verify', "origin/$Branch")
    if ($r.Code -ne 0) { Stop-Here "GitHub has no branch '$Branch' for $($p.Dir)." }
    if ($p.Head) {
        $r = Invoke-Git $p.Dir @('branch', "before-github-$Stamp", $p.Head); if ($r.Code -ne 0) { Stop-Here ($r.Out -join ' ') }
    }
    if ($p.Dirty.Count) {
        $r = Invoke-Git $p.Dir @('stash', 'push', '--include-untracked', '-m', "before the switch to GitHub $Stamp")
        if ($r.Code -ne 0) { $r.Out | ForEach-Object { Info $_ }; Stop-Here "git stash failed (above). Nothing else was changed in $($p.Dir)." }
        Info "your uncommitted changes are stashed: 'git stash list', 'git stash pop' brings them back"
    }
    # A local $Branch that is not the commit saved above and has commits GitHub's lacks is kept too.
    $o = Invoke-Git $p.Dir @('rev-parse', '--verify', '--quiet', "refs/heads/$Branch")
    if ($o.Code -eq 0) {
        $sha = ($o.Out -join '').Trim()
        if ($sha -ne $p.Head -and (Invoke-Git $p.Dir @('merge-base', '--is-ancestor', $sha, "origin/$Branch")).Code -ne 0) {
            $r = Invoke-Git $p.Dir @('branch', "before-github-$Stamp-$Branch", $sha); if ($r.Code -ne 0) { Stop-Here ($r.Out -join ' ') }
            Info "your old $Branch had commits GitHub does not have: kept as branch before-github-$Stamp-$Branch"
        }
    }
    $r = Invoke-Git $p.Dir @('checkout', '-B', $Branch, "origin/$Branch")
    if ($r.Code -ne 0) {
        $r.Out | ForEach-Object { Info $_ }
        Stop-Here "git checkout failed (above). Close Visual Studio (it can hold files open) and run this again. Nothing is lost: the commit you were on is branch before-github-$Stamp$(if ($p.Dirty.Count) { ', and your uncommitted changes are in git stash list' })."
    }
    $null = Invoke-Git $p.Dir @('branch', "--set-upstream-to=origin/$Branch", $Branch)
    # The other long-lived branch follows GitHub too (its content is left as it is: git pull on it brings it up).
    foreach ($other in @('main', 'dev') | Where-Object { $_ -ne $Branch }) {
        if ((Invoke-Git $p.Dir @('rev-parse', '--verify', '--quiet', "refs/heads/$other")).Code -eq 0 -and
            (Invoke-Git $p.Dir @('rev-parse', '--verify', '--quiet', "refs/remotes/origin/$other")).Code -eq 0) {
            $null = Invoke-Git $p.Dir @('branch', "--set-upstream-to=origin/$other", $other)
        }
    }
    $r = Invoke-Git $p.Dir @('log', '-1', '--format=%h %s')
    Info "now on $Branch at $($r.Out -join '')"
}

if (-not $SkipGit) {
    $repos = @((Plan-Repo $Path $ApiUrl), (Plan-Repo $WebPath $WebUrl))
    if (-not $repos[0].Exists) { Stop-Here "$Path is not a git checkout." }
    $repos | ForEach-Object { Describe-Repo $_ }
    if (-not $Check) {
        Warn 'Close Visual Studio (and any editor holding these folders) before you answer.'
        $answer = Read-Host "Type YES to switch both projects to GitHub's $Branch"
        if ($answer -cne 'YES') { Stop-Here 'Nothing was changed.' }
        $repos | ForEach-Object { Update-Repo $_ }
    } elseif (-not (Same-Url $repos[0].Origin $ApiUrl)) {
        Say 'database: run this again without -Check (the code is not GitHub''s version yet, so its list of scripts is not here)'
        exit 0
    }
}

# ---- 2. the database ----------------------------------------------------------------------------------------------
if ($SkipDatabase) { Say 'database skipped (-SkipDatabase)'; exit 0 }

$checkFile = Join-Path $Path 'deploy\check-scripts.sql'
if (-not (Test-Path $checkFile)) {
    if ($Check -and -not $SkipGit) { Say 'database: run this again without -Check (the code is not on GitHub''s version yet, so the script list is not here)'; exit 0 }
    Stop-Here "$checkFile is missing: the code is not the GitHub version yet (run without -SkipGit)."
}
if (-not (Get-Command sqlcmd -ErrorAction SilentlyContinue)) {
    Stop-Here 'sqlcmd is not installed. Install it (winget install Microsoft.Sqlcmd, or SQL Server Management Studio / the ODBC sqlcmd tools), open a new PowerShell and run this again with -SkipGit.'
}

$sqlBase = @('-S', $Server, '-C', '-b', '-f', '65001')
if ($SqlUser) {
    $sqlBase += @('-U', $SqlUser)
    if (-not $env:SQLCMDPASSWORD) {
        $sec = Read-Host "SQL password for $SqlUser on $Server" -AsSecureString
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        try { $env:SQLCMDPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        $setPassword = $true
    }
} else {
    $sqlBase += @('-E')
}

function Sql([string[]]$ArgList) { Run 'sqlcmd' ($sqlBase + $ArgList) }
function Sql-Value([string]$Query, [string]$Db = 'master') {
    $r = Sql @('-d', $Db, '-h', '-1', '-W', '-Q', "SET NOCOUNT ON; $Query")
    if ($r.Code -ne 0) { return $null }
    (@($r.Out | Where-Object { $_.Trim() -ne '' }) | Select-Object -First 1)
}

# sqlcmd -f 65001 also WRITES UTF-8: read it as UTF-8 so its em dashes and accented letters show as they are.
$oldOutEnc = [Console]::OutputEncoding
try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false) } catch { }
try {
    Say "database on $Server ($(if ($SqlUser) { "SQL login $SqlUser" } else { 'Windows authentication' }))"
    $r = Sql @('-d', 'master', '-Q', 'SET NOCOUNT ON; SELECT 1;')
    if ($r.Code -ne 0) {
        $r.Out | ForEach-Object { Info $_ }
        Stop-Here "SQL Server on '$Server' did not accept the connection (above). Check that it is running, or give -Server (for example .\SQLEXPRESS) and -SqlUser."
    }
    if (-not $Database) {
        $list = Sql @('-d', 'master', '-h', '-1', '-W', '-Q', "SET NOCOUNT ON; SELECT name FROM sys.databases WHERE name LIKE N'MokaCo%' ORDER BY name;")
        Info "MokaCo databases on this server: $(($list.Out | Where-Object { $_.Trim() }) -join ', ')"
        Stop-Here 'Say which one the local API uses: -Database <name> (no appsettings file or ConnectionStrings__MokaCo names one).'
    }
    if ((Sql-Value "SELECT ISNULL(CONVERT(VARCHAR(10), DB_ID(N'$($Database -replace "'", "''")')), 'none');") -eq 'none') {
        Stop-Here "There is no database '$Database' on $Server."
    }
    # Only a database on this computer, unless -OtherServer says another one is the owner's own.
    $machine = Sql-Value "SELECT CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128));"
    if (-not $OtherServer -and $machine -and $machine -ne $env:COMPUTERNAME) {
        Stop-Here "SQL Server '$Server' runs on $machine, not on this computer ($env:COMPUTERNAME). Nothing was changed. If $machine is your own (a local Docker or virtual machine, never the live or test server), run this again with -OtherServer."
    }

    function Check-Scripts {
        $r = Sql @('-d', $Database, '-i', $checkFile)
        if ($r.Code -ne 0) { $r.Out | ForEach-Object { Info $_ }; Stop-Here 'deploy/check-scripts.sql failed (above).' }
        $line = $r.Out | Where-Object { $_ -match '^Missing, in apply order: ' } | Select-Object -First 1
        if (-not $line) { $r.Out | ForEach-Object { Info $_ }; Stop-Here 'Could not read the list of missing scripts (above).' }
        $r.Out | Where-Object { $_ -cmatch 'MISSING|OWNER CHECK' -and $_ -notmatch '^Database:' } | ForEach-Object { Info "  $_" }
        $booking = ($r.Out | Where-Object { $_ -match 'Booking tables of the base: ' } | Select-Object -First 1) -replace '.*Booking tables of the base: ', ''
        $missing = ($line -replace '^Missing, in apply order: ', '').Trim()
        Info "missing, in apply order: $missing"
        [pscustomobject]@{ Missing = $(if ($missing -eq 'none') { @() } else { @($missing -split '\s+' | Where-Object { $_ }) }); Booking = $booking.Trim() }
    }

    Say 'what the database lacks'
    $state = Check-Scripts
    if ($state.Missing.Count -eq 0) { Say 'the database is up to date: nothing to apply'; if ($Check) { Info '-Check: nothing was changed.' }; exit 0 }
    if ($state.Booking -and $state.Booking -notmatch '^present') {
        Stop-Here "the booking tables of the base are missing ($($state.Booking)), so the booking scripts cannot apply. Nothing was changed. Tell Claude."
    }
    foreach ($f in $state.Missing) { if (-not (Test-Path (Join-Path $Path "docs\$f"))) { Stop-Here "docs\$f is not in $Path. Nothing was changed." } }

    # Every copy is made and checked before the first one runs: one refused file stops them all.
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "mokaco-update-$Stamp"
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    $utf8 = New-Object Text.UTF8Encoding($false)
    $dbLit = $Database -replace "'", "''"
    function Make-Copy([string]$File, [int]$N) {
        $text = [IO.File]::ReadAllText((Join-Path $Path "docs\$File"), [Text.Encoding]::UTF8)
        if ($Database -ne 'MokaCo_HRMS') {
            $text = [regex]::Replace($text, '(?im)^[ \t]*USE[ \t]+\[?MokaCo_HRMS\]?[ \t]*;?[ \t]*\r?$', '')
            $bad = [regex]::Matches($text, '(?im)^[ \t]*USE[ \t].*$|\[?MokaCo_HRMS\]?\.\[?[A-Za-z_].*$|^[ \t]*:(connect|r)[ \t].*$')
            if ($bad.Count) { $bad | Select-Object -First 5 | ForEach-Object { Info "  $($_.Value.Trim())" }; Stop-Here "docs\$File still points outside $Database (lines above). Nothing was applied." }
        }
        $head = ":on error exit`r`nIF DB_NAME() <> N'$dbLit' THROW 50000, N'update-local.ps1: not connected to $dbLit. Nothing applied.', 1;`r`nGO`r`n"
        $out = Join-Path $tmp ("{0:D3}_{1}" -f $N, $File)
        [IO.File]::WriteAllText($out, $head + $text, $utf8)
        $out
    }
    $copies = @{}; $i = 0
    foreach ($f in $state.Missing) { $i++; $copies[$f] = Make-Copy $f $i }

    if ($Check) { Info "-Check: these $($state.Missing.Count) script(s) would be applied to $Database after a backup. Nothing was changed."; exit 0 }
    $answer = Read-Host "Type YES to back up $Database on $Server ($machine) and apply these $($state.Missing.Count) script(s)"
    if ($answer -cne 'YES') { Stop-Here 'Nothing was changed in the database.' }

    Say "backing up $Database"
    $dir = Sql-Value "SELECT CAST(ISNULL(SERVERPROPERTY('InstanceDefaultBackupPath'), SERVERPROPERTY('InstanceDefaultDataPath')) AS NVARCHAR(4000));"
    if (-not $dir) { Stop-Here 'Could not find SQL Server''s backup folder. Nothing was changed.' }
    $bak = (Join-Path $dir "${Database}_before_update_$Stamp.bak") -replace "'", "''"
    # COPY_ONLY: the server's own backup chain is not disturbed. No COMPRESSION: Express refuses it.
    $r = Sql @('-d', 'master', '-Q', "BACKUP DATABASE [$($Database -replace ']', ']]')] TO DISK = N'$bak' WITH COPY_ONLY, INIT, CHECKSUM, STATS = 25;")
    if ($r.Code -ne 0) { $r.Out | ForEach-Object { Info $_ }; Stop-Here 'The backup failed (above). Nothing was changed.' }
    $r = Sql @('-d', 'master', '-Q', "RESTORE VERIFYONLY FROM DISK = N'$bak' WITH CHECKSUM;")
    if ($r.Code -ne 0) { $r.Out | ForEach-Object { Info $_ }; Stop-Here 'The backup does not verify (above). Nothing was changed.' }
    Info "backup: $($bak -replace "''", "'")"

    $log = Join-Path $tmp 'sql.log'
    function Apply-List([string[]]$Files) {
        $n = 0
        foreach ($f in $Files) {
            $n++
            Say "[$n/$($Files.Count)] docs\$f"
            if (-not $copies.ContainsKey($f)) { $copies[$f] = Make-Copy $f (100 + $copies.Count) }
            $r = Sql @('-I', '-d', $Database, '-i', $copies[$f])
            $r.Out | ForEach-Object { Info $_ }
            if ($r.Out.Count) { Add-Content -Path $log -Value $r.Out -Encoding UTF8 }
            if ($r.Code -ne 0) {
                Stop-Here "docs\$f failed (the error is just above). Stopped there: the scripts after it were not applied. The backup is $($bak -replace "''", "'"). Send Claude these last lines (the full output is in $log)."
            }
        }
    }
    Apply-List $state.Missing
    $applied = $state.Missing
    Say 'checking again'
    $state = Check-Scripts
    # A script applied above can undo an earlier one it does not list (a repair of 124 or 125 puts back the checks
    # 126 edited): such a script, missing now but not applied in this run, is applied once more (as update-prod.sh).
    if ($state.Missing.Count -and -not ($state.Missing | Where-Object { $applied -contains $_ })) {
        Say "applied above, a later script undid: $($state.Missing -join ' ') - applying it once more"
        Apply-List $state.Missing
        Say 'checking again'
        $state = Check-Scripts
    }
    if ($state.Missing.Count) { Stop-Here "still missing after applying them: $($state.Missing -join ' '). Send Claude the output (the full log is in $log)." }
    Say "$Database is up to date"
    if (Test-Path $log) {
        $owner = @(Select-String -Path $log -Pattern 'OWNER CHECK|PAID TWICE' -CaseSensitive)
        if ($owner.Count) { Say 'the scripts said (read these):'; $owner | ForEach-Object { Info $_.Line } }
    }
} finally {
    if ($setPassword) { Remove-Item Env:SQLCMDPASSWORD -ErrorAction SilentlyContinue }
    try { [Console]::OutputEncoding = $oldOutEnc } catch { }
}

# ---- what comes next ------------------------------------------------------------------------------------------------
Say 'next'
$sdks = $null
if (Get-Command dotnet -ErrorAction SilentlyContinue) { $sdks = Run 'dotnet' @('--list-sdks') }
if (-not $sdks -or $sdks.Code -ne 0 -or -not ($sdks.Out | Where-Object { $_ -match '^10\.' })) {
    Warn 'the API needs the .NET 10 SDK (https://dotnet.microsoft.com/download/dotnet/10.0, or Visual Studio 2026).'
}
if (Test-Path $WebPath) { Info "web: cd `"$WebPath`"; npm install; npm run dev   (starts the API and the website together)" }
Info "API alone: cd `"$Path`"; dotnet run --project MokaCo.HRMS.API"
