param(
    [string]$Token = "",
    [string]$RepoName = "muse-register-ios",
    [string]$WorkDir = "$env:USERPROFILE\Desktop\muse-auto-register\ios-app",
    [string]$OutDir = "$env:USERPROFILE\Desktop",
    [int]$WaitMinutes = 25
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

if ([string]::IsNullOrWhiteSpace($Token)) {
    Write-Host "需要 GitHub Personal Access Token (classic, 必须勾选 repo + workflow)" -ForegroundColor Yellow
    Write-Host "创建地址: https://github.com/settings/tokens/new?scopes=repo,workflow" -ForegroundColor Yellow
    $Token = Read-Host "粘贴 Token"
    if ([string]::IsNullOrWhiteSpace($Token)) { throw "Token 为空" }
}
$Token = $Token.Trim()

$Api = "https://api.github.com"
$Headers = @{
    Authorization          = "Bearer $Token"
    Accept                 = "application/vnd.github+json"
    "X-GitHub-Api-Version" = "2022-11-28"
    "User-Agent"           = "muse-build"
}

function Step($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }
function Info($msg) { Write-Host "    $msg" }

function Invoke-GH {
    param(
        [string]$Uri,
        [string]$Method = "Get",
        $Body = $null
    )
    $p = @{ Uri = $Uri; Headers = $Headers; Method = $Method }
    if ($null -ne $Body) {
        $json = $Body | ConvertTo-Json -Depth 20 -Compress
        $p.Body = [Text.Encoding]::UTF8.GetBytes($json)
        $p.ContentType = "application/json; charset=utf-8"
    }
    try {
        return Invoke-RestMethod @p
    } catch {
        $resp = $_.Exception.Response
        if ($null -ne $resp) {
            try {
                $sr = New-Object IO.StreamReader($resp.GetResponseStream())
                $txt = $sr.ReadToEnd()
                $sr.Close()
                throw ("HTTP {0} {1} -> {2}" -f [int]$resp.StatusCode, $Uri, $txt)
            } catch {
                throw
            }
        }
        throw
    }
}

function Get-StatusCode {
    param([scriptblock]$Action)
    try { & $Action; return 200 } catch {
        $r = $_.Exception.Response
        if ($null -ne $r) { return [int]$r.StatusCode }
        return -1
    }
}

if (-not (Test-Path $WorkDir)) { throw "WorkDir not found: $WorkDir" }
$WorkDir = (Resolve-Path $WorkDir).Path

# ---------------------------------------------------------------- 1
Step "1/6 validate token"
$me = Invoke-GH -Uri "$Api/user"
$owner = $me.login
Info "owner = $owner"

$scopeRaw = $null
try {
    $probe = Invoke-WebRequest -Uri "$Api/user" -Headers $Headers -Method Get -UseBasicParsing
    $scopeRaw = $probe.Headers["X-OAuth-Scopes"]
} catch { }
if ($scopeRaw) { Info "token scopes = $scopeRaw" } else { Info "token scopes = (fine-grained, 未暴露)" }
if ($scopeRaw -and ($scopeRaw -notmatch "workflow")) {
    throw "Token 缺少 workflow 权限。请到 https://github.com/settings/tokens 重新生成，勾选 repo + workflow。"
}

# ---------------------------------------------------------------- 2
Step "2/6 create or reuse repo $RepoName"
$repoUri = "$Api/repos/$owner/$RepoName"
$code = Get-StatusCode { Invoke-GH -Uri $repoUri }
if ($code -eq 404) {
    $repo = Invoke-GH -Uri "$Api/user/repos" -Method Post -Body @{
        name      = $RepoName
        private   = $false
        auto_init = $false
    }
    Info "created: $($repo.full_name)"
} else {
    Info "exists: $owner/$RepoName (跳过创建)"
}

# ---------------------------------------------------------------- 3
Step "3/6 push sources (纯 REST API，不需要 git)"
$entries = @()
$rootLen = $WorkDir.TrimEnd('\').Length + 1
Get-ChildItem -Path $WorkDir -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($rootLen).Replace('\', '/')
    if ($rel -like '.git/*') { return }
    if ($rel -eq '.DS_Store') { return }
    $entries += [pscustomobject]@{ Full = $_.FullName; Rel = $rel; Len = $_.Length }
}
if ($entries.Count -eq 0) { throw "WorkDir 内没有文件: $WorkDir" }
$totalKb = [math]::Round((($entries | Measure-Object -Property Len -Sum).Sum) / 1KB, 1)
Info ("files = {0}, total = {1} KB" -f $entries.Count, $totalKb)

$baseTree = $null
$parents = @()
$refCode = Get-StatusCode { Invoke-GH -Uri "$repoUri/git/ref/heads/main" }
$haveBranch = ($refCode -eq 200)
if ($haveBranch) {
    $refObj = Invoke-GH -Uri "$repoUri/git/ref/heads/main"
    $baseCommitSha = $refObj.object.sha
    $parents = @($baseCommitSha)
    $baseCommit = Invoke-GH -Uri "$repoUri/git/commits/$baseCommitSha"
    $baseTree = $baseCommit.tree.sha
    Info "existing branch main @ $($baseCommitSha.Substring(0,7))，增量覆盖"
} else {
    # 空仓库时 Git Data API 会返回 409 "Git Repository is empty."，
    # 必须先用 Contents API 落一个文件生成首个提交/首条分支。
    Info "空仓库 -> 先用 Contents API 引导首个提交"
    $seed = $entries | Where-Object { $_.Rel -eq "README.md" } | Select-Object -First 1
    if ($null -eq $seed) { $seed = $entries[0] }
    $seedB64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($seed.Full))
    Invoke-GH -Uri "$repoUri/contents/$($seed.Rel)" -Method Put -Body @{
        message = "bootstrap: seed $($seed.Rel)"
        content = $seedB64
        branch  = "main"
    } | Out-Null
    Info "seed ok: $($seed.Rel)"
    $refObj = Invoke-GH -Uri "$repoUri/git/ref/heads/main"
    $parents = @($refObj.object.sha)
    $baseCommit = Invoke-GH -Uri "$repoUri/git/commits/$($refObj.object.sha)"
    $baseTree = $baseCommit.tree.sha
    Info "main @ $($refObj.object.sha.Substring(0,7))"
}

$treeItems = @()
$i = 0
foreach ($e in $entries) {
    $i++
    $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($e.Full))
    $blob = Invoke-GH -Uri "$repoUri/git/blobs" -Method Post -Body @{
        content  = $b64
        encoding = "base64"
    }
    $treeItems += @{
        path = $e.Rel
        mode = "100644"
        type = "blob"
        sha  = $blob.sha
    }
    Info ("[{0}/{1}] {2}  {3} B" -f $i, $entries.Count, $e.Rel, $e.Len)
}

$treeBody = @{ tree = $treeItems }
if ($baseTree) { $treeBody.base_tree = $baseTree }
$newTree = Invoke-GH -Uri "$repoUri/git/trees" -Method Post -Body $treeBody
Info "tree = $($newTree.sha)"

$commitBody = @{
    message = "build: muse register ios ($(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))"
    tree    = $newTree.sha
    parents = $parents
}
$newCommit = Invoke-GH -Uri "$repoUri/git/commits" -Method Post -Body $commitBody
Info "commit = $($newCommit.sha)"

try {
    Invoke-GH -Uri "$repoUri/git/refs/heads/main" -Method Patch -Body @{
        sha   = $newCommit.sha
        force = $true
    } | Out-Null
    Info "refs/heads/main 已更新 -> $($newCommit.sha.Substring(0,7))"
} catch {
    Invoke-GH -Uri "$repoUri/git/refs" -Method Post -Body @{
        ref = "refs/heads/main"
        sha = $newCommit.sha
    } | Out-Null
    Info "refs/heads/main 已创建 -> $($newCommit.sha.Substring(0,7))"
}

# ---------------------------------------------------------------- 4
Step "4/6 dispatch workflow"
$dispatched = $false
for ($attempt = 1; $attempt -le 12; $attempt++) {
    try {
        Invoke-GH -Uri "$repoUri/actions/workflows/build-ipa.yml/dispatches" -Method Post -Body @{ ref = "main" }
        $dispatched = $true
        Info "dispatched (attempt $attempt)"
        break
    } catch {
        Info "attempt $attempt -> $($_.Exception.Message)"
        Start-Sleep -Seconds 6
    }
}
if (-not $dispatched) { throw "workflow_dispatch 失败，检查 .github/workflows/build-ipa.yml 是否在 main 上" }

# ---------------------------------------------------------------- 5
Step "5/6 wait for build (max $WaitMinutes min)"
$runId = $null
$deadline = (Get-Date).AddMinutes($WaitMinutes)
$last = ""
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 10
    $runs = Invoke-GH -Uri "$repoUri/actions/runs?per_page=10"
    $run = $runs.workflow_runs | Where-Object { $_.name -eq "Build MuseRegister IPA" } | Sort-Object created_at -Descending | Select-Object -First 1
    if ($null -eq $run) {
        if ($last -ne "waiting") { Info "等待 run 出现..."; $last = "waiting" }
        continue
    }
    $runId = $run.id
    $line = "run=$runId status=$($run.status) conclusion=$($run.conclusion)"
    if ($line -ne $last) { Info $line; $last = $line }
    if ($run.status -eq "completed") {
        if ($run.conclusion -ne "success") {
            Write-Host ""
            Write-Host "BUILD FAILED" -ForegroundColor Red
            Write-Host "日志: https://github.com/$owner/$RepoName/actions/runs/$runId"
            exit 1
        }
        break
    }
}
if ($null -eq $runId) { throw "没有找到 workflow run" }
if ($last -notmatch "completed") { throw "等待超时（$WaitMinutes 分钟）。构建可能仍在跑: https://github.com/$owner/$RepoName/actions/runs/$runId" }

# ---------------------------------------------------------------- 6
Step "6/6 download ipa"
$arts = Invoke-GH -Uri "$repoUri/actions/runs/$runId/artifacts"
$art = $arts.artifacts | Where-Object { $_.name -eq "MuseRegisterIOS-ipa" } | Select-Object -First 1
if ($null -eq $art) { throw "artifact 未找到（可能已过期）" }

$zipPath = Join-Path $OutDir "MuseRegisterIOS-artifact.zip"
$extract = Join-Path $OutDir "ipa-build"
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
if (Test-Path $extract) { Remove-Item $extract -Recurse -Force }

curl.exe -sSL -H "Authorization: Bearer $Token" -H "Accept: application/vnd.github+json" -o $zipPath $art.archive_download_url
if (-not (Test-Path $zipPath)) { throw "下载失败" }
if ((Get-Item $zipPath).Length -lt 1024) { throw "下载失败：文件过小，可能是 302 未跟随" }

Expand-Archive -Path $zipPath -DestinationPath $extract -Force
$ipa = Get-ChildItem -Path $extract -Filter *.ipa -Recurse | Select-Object -First 1
if ($null -eq $ipa) { throw "artifact 内没有 .ipa" }

$final = Join-Path $OutDir "MuseRegisterIOS.ipa"
Copy-Item $ipa.FullName $final -Force
$sizeMb = [math]::Round((Get-Item $final).Length / 1MB, 2)

Write-Host ""
Write-Host "IPA READY: $final" -ForegroundColor Green
Write-Host "SIZE: $sizeMb MB"
Write-Host "RUN: https://github.com/$owner/$RepoName/actions/runs/$runId"
