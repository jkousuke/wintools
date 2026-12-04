<#
.SYNOPSIS
    Sysinternals ツールの差分アップデートスクリプト（HTMLパース方式・安定化版 v4.1）
.DESCRIPTION
    live.sysinternals.com のディレクトリリスティングをHTMLパースしてファイルリストを取得し、
    ローカルとの差分（新規・更新）のみをダウンロードします。
.NOTES
    Author: K.Fukai
    Version: 1.0
    Date: 2024-08-18
.HOW_TO_EXECUTE
    powershell.exe -ExecutionPolicy Bypass -File "C:\USB\SysinternalsSuite\_UPDATE_Sysinternals.ps1"
#>

# --- 設定 ---
$LocalTargetPath = "C:\USB\SysinternalsSuite"
$RemoteBaseUrl   = "https://live.sysinternals.com"
$LogFile         = Join-Path $LocalTargetPath "_UPDATE_log_$(Get-Date -Format 'yyyyMMdd_HHmmss').csv"

# --- 初期化 ---
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Results = [System.Collections.Generic.List[PSObject]]::new()

# ブラウザ偽装用ヘッダー（サーバー側のBotブロック回避）
$BrowserUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

# 対象拡張子
$TargetExtPattern = '\.(exe|sys|dll|chm|cnt|hlp)$'

Write-Host "[$(Get-Date -Format 'HH:mm:ss')] 処理を開始します。" -ForegroundColor Cyan

# --- ステップ1: リモートファイルリストの取得 (HTMLパース) ---
Write-Host "リモートリストを取得中 ($RemoteBaseUrl)..." -NoNewline
$RemoteFiles = @()

try {
    # User-Agentを指定してHTMLを取得
    $Response = Invoke-WebRequest -Uri $RemoteBaseUrl -UseBasicParsing -TimeoutSec 30 -UserAgent $BrowserUserAgent
    
    # 【修正点1】シングルクォート文字列内のシングルクォートは '' と2つ続ける
    # 【修正点2】$Matches は自動変数と競合するため $RegexMatches に変更
    $RegexMatches = [regex]::Matches($Response.Content, 'href=["'']([^"'']+)["'']', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    
    $RemoteFiles = $RegexMatches | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -match $TargetExtPattern } | Sort-Object -Unique
    
    if ($RemoteFiles.Count -eq 0) {
        throw "ファイルリストが抽出できませんでした。サーバー側の仕様変更の可能性があります。"
    }
    
    Write-Host " 完了 ($($RemoteFiles.Count) ファイル検出)" -ForegroundColor Green
} catch {
    Write-Error "リスト取得失敗: $($_.Exception.Message)"
    exit 1
}

# --- ステップ2: 差分同期処理 ---
if (-not (Test-Path $LocalTargetPath)) {
    New-Item -Path $LocalTargetPath -ItemType Directory -Force | Out-Null
}

$TotalCount = $RemoteFiles.Count
$CurrentCount = 0

foreach ($RemoteFileName in $RemoteFiles) {
    $CurrentCount++
    $Percent = [math]::Round(($CurrentCount / $TotalCount) * 100, 1)
    Write-Progress -Activity "Syncing Tools..." -Status $RemoteFileName -PercentComplete $Percent

    $LocalFilePath = Join-Path $LocalTargetPath $RemoteFileName
    $RemoteUrl     = "$RemoteBaseUrl/$RemoteFileName"
    
    $Status = "Unknown"
    $RemoteTimeStr = "N/A"
    $LocalTimeStr = "N/A"

    if (-not (Test-Path $LocalFilePath)) {
        # --- ケースA: ローカルに存在しない（新規） ---
        $Status = "New"
        Write-Host "  [NEW] $RemoteFileName" -ForegroundColor Magenta
        
        try {
            Invoke-WebRequest -Uri $RemoteUrl -OutFile $LocalFilePath -UseBasicParsing -UserAgent $BrowserUserAgent -ErrorAction Stop
            $LocalTimeStr = (Get-Item $LocalFilePath).LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
        } catch {
            $Status = "DownloadFailed"
            Write-Warning "  DL失敗: $RemoteFileName"
        }
    } else {
        # --- ケースB: ローカルに存在する（更新チェック） ---
        $LocalFile = Get-Item $LocalFilePath
        $LocalTimeStr = $LocalFile.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")

        try {
            # HTTP HEAD リクエストでタイムスタンプのみ取得
            $WebRequest = [System.Net.WebRequest]::Create($RemoteUrl)
            $WebRequest.Method = "HEAD"
            $WebRequest.UserAgent = $BrowserUserAgent
            $WebRequest.Timeout = 5000
            
            $WebResponse = $WebRequest.GetResponse()
            $LastModStr = $WebResponse.Headers["Last-Modified"]
            $WebResponse.Close()

            if ($LastModStr) {
                $RemoteTime = [datetime]::Parse($LastModStr).ToUniversalTime()
                $RemoteTimeStr = $RemoteTime.ToString("yyyy-MM-dd HH:mm:ss")
                $LocalTimeUtc = $LocalFile.LastWriteTime.ToUniversalTime()

                if ($RemoteTime -gt $LocalTimeUtc) {
                    $Status = "Updated"
                    Write-Host "  [UPDATE] $RemoteFileName" -ForegroundColor Yellow
                    Invoke-WebRequest -Uri $RemoteUrl -OutFile $LocalFilePath -UseBasicParsing -UserAgent $BrowserUserAgent -ErrorAction Stop
                } else {
                    $Status = "UpToDate"
                }
            }
        } catch {
            $Status = "Error"
            Write-Warning "  チェック失敗: $RemoteFileName"
        }
    }

    # 結果格納
    $Results.Add([PSCustomObject]@{
        FileName   = $RemoteFileName
        Status     = $Status
        LocalTime  = $LocalTimeStr
        RemoteTime = $RemoteTimeStr
        CheckedAt  = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    })
}

Write-Progress -Activity "Syncing Tools..." -Completed

# --- ステップ3: 結果サマリーとログ出力 ---
$Summary = $Results | Group-Object Status | Select-Object Name, Count

Write-Host "`n--- 処理結果サマリー ---" -ForegroundColor Green
$Summary | Format-Table -AutoSize

# CSVログ出力
try {
    $Results | Export-Csv -Path $LogFile -NoTypeInformation -Encoding UTF8
    Write-Host "詳細ログ: $LogFile" -ForegroundColor Cyan
} catch {
    Write-Warning "ログ保存失敗"
}
