# 1-click build IPA tu Windows qua GitHub Actions (macOS runner).
#   - Kiem tra Git LFS (libiPhone-lib.a / libil2cpp.a)
#   - Commit + push thay doi (neu co)
#   - Chay workflow "Build iOS IPA", theo doi truc tiep tung buoc
#   - Thanh cong: tai .ipa ve dist\ ; That bai: in loi xcodebuild + tai log ve dist\
#
# Cach dung: nhap dup build-ipa.bat, hoac:
#   powershell -ExecutionPolicy Bypass -File ios-build\build-ipa.ps1 [-Method unsigned|signed] [-NoCommit] [-Message "..."]
param(
    [ValidateSet('unsigned', 'signed')]
    [string]$Method = 'unsigned',
    [switch]$NoCommit,
    [string]$Message = '',
    [string]$AppName = '',      # (tuy chon) ten app hien tren iPhone
    [string]$BundleId = '',     # (tuy chon) vd com.huongvps.nro
    [string]$AppVersion = '',   # (tuy chon) vd 1.2.0
    [int]$PollSeconds = 15
)

try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch {}
$ErrorActionPreference = 'Continue'   # git/gh ghi tien do ra stderr: khong coi la loi, tu kiem tra exit code
$Workflow = 'ios-ipa.yml'
$Root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Dist = Join-Path $Root 'dist'
Set-Location $Root

function Write-Step($t) { Write-Host ""; Write-Host "==> $t" -ForegroundColor Cyan }
function Write-Ok($t) { Write-Host "    [OK] $t" -ForegroundColor Green }
function Write-Warn2($t) { Write-Host "    [!] $t" -ForegroundColor Yellow }
function Stop-WithError($t) { Write-Host ""; Write-Host "LOI: $t" -ForegroundColor Red; exit 1 }

# Chay lenh ngoai, tra ve stdout (string[]); nem loi neu exit code != 0 (tru khi -AllowFail).
function Invoke-Tool {
    param([string]$Exe, [string[]]$ToolArgs, [switch]$AllowFail)
    $out = & $Exe @ToolArgs 2>&1
    $code = $LASTEXITCODE
    $lines = @($out | ForEach-Object { "$_" })
    if ($code -ne 0 -and -not $AllowFail) {
        Stop-WithError ("'{0} {1}' that bai (exit {2}):`n{3}" -f $Exe, ($ToolArgs -join ' '), $code, ($lines -join "`n"))
    }
    return $lines
}

# ---------------------------------------------------------------- 1. cong cu
Write-Step "Kiem tra cong cu"
$git = (Get-Command git -ErrorAction SilentlyContinue).Source
if (-not $git) { Stop-WithError "chua cai Git. Tai tai https://git-scm.com/download/win" }

$gh = (Get-Command gh -ErrorAction SilentlyContinue).Source
if (-not $gh) {
    foreach ($p in @("$env:ProgramFiles\GitHub CLI\gh.exe", "${env:ProgramFiles(x86)}\GitHub CLI\gh.exe", "$env:LOCALAPPDATA\Programs\GitHub CLI\gh.exe")) {
        if ($p -and (Test-Path $p)) { $gh = $p; break }
    }
}
if (-not $gh) { Stop-WithError "chua cai GitHub CLI. Chay: winget install --id GitHub.cli -e  (roi mo lai cua so)" }

& $gh auth status *> $null
if ($LASTEXITCODE -ne 0) { Stop-WithError "GitHub CLI chua dang nhap. Chay: `"$gh`" auth login" }

$lfsVer = Invoke-Tool $git @('lfs', 'version') -AllowFail
if (-not ($lfsVer -join '') -or ($lfsVer -join '') -notmatch 'git-lfs') { Stop-WithError "chua cai Git LFS. Chay: git lfs install" }
Invoke-Tool $git @('lfs', 'install', '--local') -AllowFail | Out-Null   # dam bao hook pre-push day file LFS

# Ten nhanh: symbolic-ref chay ca khi nhanh chua co commit nao (repo vua git init), con rev-parse HEAD thi loi.
$branch = "$(@(Invoke-Tool $git @('symbolic-ref', '--short', '-q', 'HEAD') -AllowFail)[0])".Trim()
if (-not $branch) { $branch = "$(@(Invoke-Tool $git @('branch', '--show-current') -AllowFail)[0])".Trim() }
if (-not $branch) {
    & $git rev-parse --verify -q HEAD *> $null
    if ($LASTEXITCODE -eq 0) { Stop-WithError "repo dang o trang thai 'detached HEAD'. Chay: git checkout main (hoac ten nhanh cua ban) roi chay lai." }
    $branch = 'main'
}
& $git rev-parse --verify -q HEAD *> $null
$unborn = ($LASTEXITCODE -ne 0)   # chua co commit nao
$remoteUrl = @(Invoke-Tool $git @('remote', 'get-url', 'origin'))[0].Trim()
if ($remoteUrl -notmatch 'github\.com[:/](.+?)(\.git)?$') { Stop-WithError "remote origin khong phai GitHub: $remoteUrl" }
$Repo = $Matches[1]
Write-Ok ("git, gh, git-lfs san sang | repo $Repo | nhanh $branch" + $(if ($unborn) { ' (chua co commit)' } else { '' }) + " | che do $Method")

# ---------------------------------------------------------------- 2. Git LFS
Write-Step "Kiem tra thu vien Unity luu bang Git LFS"
$tracked = Invoke-Tool $git @('lfs', 'ls-files', '--name-only')
foreach ($lib in @('Libraries/libiPhone-lib.a', 'Libraries/libil2cpp.a')) {
    $full = Join-Path $Root $lib
    if (-not (Test-Path $full)) { Stop-WithError "thieu $lib (copy lai tu ban export Xcode cua Unity)." }
    $fs = [IO.File]::OpenRead($full)
    try { $buf = New-Object byte[] 8; [void]$fs.Read($buf, 0, 8) } finally { $fs.Close() }
    if ([Text.Encoding]::ASCII.GetString($buf) -ne '!<arch>' + "`n") {
        Stop-WithError "$lib chi la LFS pointer, chua co file that. Chay: git lfs pull"
    }
    $isTracked = ($tracked -contains $lib)
    $isStaged = @(Invoke-Tool $git @('ls-files', '--', $lib)).Count -gt 0
    if (-not $isTracked -and $isStaged) {
        Stop-WithError "$lib da commit truc tiep (khong qua LFS) -> GitHub tu choi file >100MB. Kiem tra .gitattributes."
    }
    $attr = @(Invoke-Tool $git @('check-attr', 'filter', '--', $lib))[0]
    if ($attr -notmatch 'filter: lfs') { Stop-WithError "$lib khong duoc .gitattributes dua vao LFS (can: $lib filter=lfs diff=lfs merge=lfs -text)" }
    $mb = [math]::Round((Get-Item $full).Length / 1MB, 1)
    Write-Ok "$lib ($mb MB) - LFS"
}

# ---------------------------------------------------------------- 3. commit + push
Write-Step "Dong bo len GitHub"
Invoke-Tool $git @('fetch', '--quiet', 'origin', $branch) -AllowFail | Out-Null
& $git rev-parse --verify -q "refs/remotes/origin/$branch" *> $null
$remoteHasBranch = ($LASTEXITCODE -eq 0)
if ($unborn -and $remoteHasBranch) {
    # Repo GitHub da co lich su (vd tao kem README) ma may nay vua git init: noi nhanh vao lich su do.
    # 'git reset' (mixed) chi doi HEAD + index, KHONG dong vao file tren dia -> moi khac biet thanh thay doi se commit.
    Invoke-Tool $git @('reset', '-q', "origin/$branch") | Out-Null
    # File chi co tren GitHub (README, LICENSE...) -> lay ve thay vi commit xoa chung. Khong ghi de file nao co san.
    $onlyRemote = @(Invoke-Tool $git @('ls-files', '--deleted') -AllowFail | Where-Object { $_ -and $_.Trim() })
    if ($onlyRemote.Count -gt 0) { Invoke-Tool $git (@('checkout', '--') + $onlyRemote) -AllowFail | Out-Null }
    $unborn = $false
    Write-Ok "noi nhanh $branch vao lich su co san tren GitHub (file tren may giu nguyen)"
}
$changes = Invoke-Tool $git @('status', '--porcelain')
$changes = @($changes | Where-Object { $_ -and $_.Trim() })
if ($unborn -and $changes.Count -eq 0) { Stop-WithError "repo chua co commit nao va thu muc khong co file nao de commit." }
if ($unborn -and $NoCommit) { Write-Warn2 "repo chua co commit nao -> bo qua -NoCommit, tao commit dau tien." }
if ($changes.Count -gt 0) {
    if ($NoCommit -and -not $unborn) {
        Write-Warn2 "co $($changes.Count) thay doi chua commit, bo qua vi -NoCommit (workflow build ban da push)."
    } else {
        Write-Host "    Thay doi se duoc commit:" -ForegroundColor Gray
        $changes | Select-Object -First 25 | ForEach-Object { Write-Host "      $_" -ForegroundColor Gray }
        if ($changes.Count -gt 25) { Write-Host "      ... va $($changes.Count - 25) file khac" -ForegroundColor Gray }
        if (-not $Message) { $Message = $(if ($unborn) { "Initial commit: Unity Xcode export" } else { "Build IPA " + (Get-Date -Format 'yyyy-MM-dd HH:mm') }) }
        Invoke-Tool $git @('add', '-A') | Out-Null
        Invoke-Tool $git @('commit', '-q', '-m', $Message) | Out-Null
        Write-Ok "da commit: $Message"
    }
}
if ($remoteHasBranch) {
    $behind = "$(@(Invoke-Tool $git @('rev-list', '--count', "HEAD..origin/$branch") -AllowFail)[0])".Trim()
    if ($behind -match '^\d+$' -and [int]$behind -gt 0) {
        Stop-WithError "nhanh $branch dang thieu $behind commit tu GitHub. Chay 'git pull' (xu ly xung dot neu co) roi chay lai."
    }
    $ahead = "$(@(Invoke-Tool $git @('rev-list', '--count', "origin/$branch..HEAD") -AllowFail)[0])".Trim()
} else {
    $ahead = 'new'   # nhanh chua co tren GitHub -> push lan dau
}
if (-not ($ahead -match '^\d+$') -or [int]$ahead -gt 0) {
    Write-Host "    Dang push (file LFS lon co the mat vai phut)..." -ForegroundColor Gray
    & $git push -u origin $branch
    if ($LASTEXITCODE -ne 0) { Stop-WithError "git push that bai (xem thong bao o tren)." }
    Write-Ok "da push"
} else {
    Write-Ok "GitHub da co ban moi nhat"
}
$headSha = @(Invoke-Tool $git @('rev-parse', 'HEAD'))[0].Trim()

# Xac nhan file LFS da nam tren GitHub (tranh workflow tai ve pointer).
$missing = Invoke-Tool $git @('lfs', 'push', '--dry-run', 'origin', $branch) -AllowFail
$missing = @($missing | Where-Object { $_ -match 'push ' })
if ($missing.Count -gt 0) {
    Write-Warn2 "con $($missing.Count) file LFS chua len GitHub, dang day..."
    & $git lfs push origin $branch
    if ($LASTEXITCODE -ne 0) { Stop-WithError "git lfs push that bai." }
}
Write-Ok "file LFS da co tren GitHub"

# ---------------------------------------------------------------- 4. chay workflow
Write-Step "Chay workflow Build iOS IPA ($Method) cho commit $($headSha.Substring(0,7))"
$startUtc = (Get-Date).ToUniversalTime().AddSeconds(-5)
$wfArgs = @('workflow', 'run', $Workflow, '-R', $Repo, '--ref', $branch, '-f', "method=$Method")
if ($AppName) { $wfArgs += @('-f', "app_name=$AppName"); Write-Ok "ten app: $AppName" }
if ($BundleId) {
    if ($BundleId -notmatch '^[A-Za-z0-9.-]+$') { Stop-WithError "Bundle ID khong hop le: $BundleId (chi chu, so, dau cham, gach ngang)" }
    $wfArgs += @('-f', "bundle_id=$BundleId"); Write-Ok "bundle id: $BundleId"
}
if ($AppVersion) {
    if ($AppVersion -notmatch '^\d+(\.\d+){0,2}$') { Stop-WithError "Version khong hop le: $AppVersion (vd 1.2.0)" }
    $wfArgs += @('-f', "app_version=$AppVersion"); Write-Ok "version: $AppVersion"
}
# Repo moi push lan dau: GitHub can vai giay de nhan workflow -> thu lai.
for ($try = 1; $try -le 6; $try++) {
    $wfOut = Invoke-Tool $gh $wfArgs -AllowFail
    if ($LASTEXITCODE -eq 0) { break }
    if ($try -eq 6) { Stop-WithError ("khong chay duoc workflow:`n" + ($wfOut -join "`n")) }
    Write-Warn2 "GitHub chua san sang workflow, thu lai sau 10 giay ($try/5)..."
    Start-Sleep -Seconds 10
}

$runId = $null
for ($i = 0; $i -lt 30 -and -not $runId; $i++) {
    Start-Sleep -Seconds 3
    $json = @(Invoke-Tool $gh @('run', 'list', '-R', $Repo, '--workflow', $Workflow, '--branch', $branch, '--event', 'workflow_dispatch', '-L', '10', '--json', 'databaseId,createdAt,headSha')) -join "`n"
    foreach ($r in ($json | ConvertFrom-Json)) {
        if ($r.headSha -eq $headSha -and ([datetime]$r.createdAt).ToUniversalTime() -ge $startUtc) { $runId = $r.databaseId; break }
    }
}
if (-not $runId) { Stop-WithError "da gui lenh chay nhung khong tim thay run moi. Xem: https://github.com/$Repo/actions" }
$runUrl = "https://github.com/$Repo/actions/runs/$runId"
Write-Ok "run $runId  $runUrl"

# ---------------------------------------------------------------- 5. theo doi
Write-Step "Dang theo doi (cap nhat moi $PollSeconds giay, build thuong mat 6-10 phut; Ctrl+C de thoat, run van chay tiep)"
$seen = @{}
$t0 = Get-Date
$run = $null
while ($true) {
    $raw = Invoke-Tool $gh @('run', 'view', "$runId", '-R', $Repo, '--json', 'status,conclusion,jobs') -AllowFail
    try { $run = ($raw -join "`n") | ConvertFrom-Json } catch { Start-Sleep -Seconds $PollSeconds; continue }
    $elapsed = '{0:mm\:ss}' -f ((Get-Date) - $t0)
    foreach ($job in $run.jobs) {
        foreach ($s in $job.steps) {
            $state = "$($s.status)/$($s.conclusion)"
            if ($seen[$s.name] -ne $state) {
                $seen[$s.name] = $state
                if ($s.status -eq 'completed') {
                    $color = switch ($s.conclusion) { 'success' { 'Green' } 'skipped' { 'DarkGray' } default { 'Red' } }
                    Write-Host ("    [{0}] {1,-10} {2}" -f $elapsed, $s.conclusion, $s.name) -ForegroundColor $color
                } elseif ($s.status -eq 'in_progress') {
                    Write-Host ("    [{0}] {1,-10} {2}" -f $elapsed, 'dang chay', $s.name) -ForegroundColor Gray
                }
            }
        }
    }
    if ($run.status -eq 'completed') { break }
    Start-Sleep -Seconds $PollSeconds
}

New-Item -ItemType Directory -Force -Path $Dist | Out-Null

# ---------------------------------------------------------------- 6a. that bai
if ($run.conclusion -ne 'success') {
    Write-Host ""
    Write-Host "BUILD THAT BAI ($($run.conclusion))  $runUrl" -ForegroundColor Red
    $log = Invoke-Tool $gh @('run', 'view', "$runId", '-R', $Repo, '--log-failed') -AllowFail
    $logFile = Join-Path $Dist "run-$runId-failed.log"
    $log | Set-Content -Path $logFile -Encoding UTF8
    $clean = $log | ForEach-Object { ($_ -split "`t", 3)[-1] -replace '^\d{4}-\d\d-\d\dT[\d:.]+Z ', '' }
    $errs = @($clean | Where-Object { $_ -match 'error:|LOI:|::error::|BUILD FAILED|The following build commands failed|fatal' })
    Write-Host "----- Loi chinh -----" -ForegroundColor Yellow
    if ($errs.Count -gt 0) { $errs | Select-Object -Last 40 | ForEach-Object { Write-Host "  $_" } }
    else { $clean | Select-Object -Last 40 | ForEach-Object { Write-Host "  $_" } }
    Write-Host "---------------------" -ForegroundColor Yellow
    & $gh run download $runId -R $Repo -n build-log -D (Join-Path $Dist "run-$runId-build-log") *> $null
    Write-Host "Log loi: $logFile"
    if (Test-Path (Join-Path $Dist "run-$runId-build-log")) { Write-Host "Log xcodebuild day du: $(Join-Path $Dist "run-$runId-build-log\xcodebuild.log")" }
    exit 1
}

# ---------------------------------------------------------------- 6b. tai .ipa
Write-Step "Tai .ipa ve dist\"
$tmp = Join-Path $Dist "_run-$runId"
if (Test-Path $tmp) { Remove-Item -Recurse -Force $tmp }
Invoke-Tool $gh @('run', 'download', "$runId", '-R', $Repo, '-n', 'ipa', '-D', $tmp) | Out-Null
$ipa = Get-ChildItem -Path $tmp -Recurse -Filter *.ipa | Select-Object -First 1
if (-not $ipa) { Stop-WithError "artifact 'ipa' khong co file .ipa ($runUrl)" }
$appName = 'app'
$nameFile = Get-ChildItem -Path $tmp -Recurse -Filter app-name.txt | Select-Object -First 1
if ($nameFile) { $appName = (Get-Content $nameFile.FullName -TotalCount 1).Trim() }
$stamp = Get-Date -Format 'yyyyMMdd-HHmm'
$named = Join-Path $Dist "$appName-$Method-$stamp.ipa"
Copy-Item $ipa.FullName $named -Force
Copy-Item $ipa.FullName (Join-Path $Dist 'app.ipa') -Force
Remove-Item -Recurse -Force $tmp

# Kiem tra nhanh: .ipa la zip co Payload/<app>.app/
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead($named)
try { $hasApp = @($zip.Entries | Where-Object { $_.FullName -match '^Payload/[^/]+\.app/Info\.plist$' }).Count -gt 0 } finally { $zip.Dispose() }
if (-not $hasApp) { Write-Warn2 "file .ipa khong co Payload/*.app/Info.plist - kiem tra lai." }

$mb = [math]::Round((Get-Item $named).Length / 1MB, 1)
Write-Host ""
Write-Host "XONG! ($Method, $mb MB, $('{0:mm\:ss}' -f ((Get-Date) - $t0)))" -ForegroundColor Green
Write-Host "  $named"
Write-Host "  $(Join-Path $Dist 'app.ipa')"
if ($Method -eq 'unsigned') { Write-Host "  Cai bang Sideloadly / AltStore (tu ky bang Apple ID) hoac TrollStore." -ForegroundColor Gray }
exit 0
