#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Scan','Menu','Tools')][string]$Mode = 'Scan',
    [string]$ToolboxRoot
)
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw 'WinCare 需要 Windows。' }
. "$PSScriptRoot\src\Cleanup.ps1"
. "$PSScriptRoot\src\Inspect.ps1"
. "$PSScriptRoot\src\Toolbox.ps1"
$toolArgs = @{}
if ($ToolboxRoot) { $toolArgs.ToolboxRoot = $ToolboxRoot }
$base = [Environment]::GetFolderPath('LocalApplicationData')

function Show-CarePlan($Rows) {
    $num = 0
    $Rows | ForEach-Object {
        $num++
        [pscustomobject]@{
            '编号'=$num; '项目'=$_.Label; '早于'="$($_.Days) 天"; '文件数'=$_.Files.Count
            '大小 MiB'=[math]::Round($_.Bytes / 1MB,1); '状态'=$_.State
        }
    } | Format-Table -AutoSize | Out-Host
    Write-Host ('预计可清理 {0:N1} MiB，按文件长度估算。' -f (($Rows | Measure-Object Bytes -Sum).Sum / 1MB)) -ForegroundColor Cyan
}

function Show-CareSnapshot {
    Write-Host 'WinCare  /  本机只读检查' -ForegroundColor Cyan
    $info = Get-CareOverview
    Write-Host $info.Computer
    Write-Host $info.Power
    if ($info.Power -match 'Silent|静音') { Write-Host '当前为静音模式。插电游戏时可在厂商控制中心比较性能模式的帧率、温度和风扇噪声。' }
    foreach ($disk in $info.Disks) {
        Write-Host ('{0}  可用 {1:N1} / {2:N1} GB' -f $disk.Drive,$disk.FreeGB,$disk.SizeGB)
    }
    Write-Host '内存占用较高的进程组（工作集可能包含共享内存）' -ForegroundColor Cyan
    $info.Processes | Format-Table Name,Count,MB -AutoSize | Out-Host
    Write-Host '常见启动位置与历史记录' -ForegroundColor Cyan
    $info.Startup | Format-Table Name,Scope,Status -AutoSize | Out-Host
    Write-Host '部分第三方自动服务及当前状态' -ForegroundColor Cyan
    $info.Services | Format-Table Name,State -AutoSize | Out-Host
    Write-Host '优先在应用内关闭不需要的开机启动或关闭窗口后驻留。先保留安全软件、驱动和更新服务。'
    $names = @(Get-CareToolbox @toolArgs | ForEach-Object { $_.Name })
    if ($names.Count) { Write-Host ('已识别图吧工具  ' + ($names -join ' / ')) }
    else { Write-Host '未找到图吧工具，仍可使用本机检查和清理。' }
    Write-Host '扫描应用缓存和旧日志…' -ForegroundColor Cyan
    $rows = @(Get-CarePlan -LocalRoot $base)
    Show-CarePlan $rows
    Write-Host '本轮检查没有删除文件或更改设置。'
}

function Start-CareSelection {
    $rows = @(Get-CarePlan -LocalRoot $base)
    Show-CarePlan $rows
    if (-not @($rows | Where-Object { $_.Files.Count }).Count) { return }
    $answer = Read-Host '输入要清理的编号，可用逗号分隔。回车取消'
    if (-not $answer) { return }
    if ($answer -notmatch '^\s*[1-8](\s*[,，]\s*[1-8])*\s*$') { Write-Warning '编号无效，未清理。'; return }
    $numbers = @($answer -split '[,，]' | ForEach-Object { [int]$_ } | Sort-Object -Unique)
    $picked = @(foreach ($n in $numbers) {
        $row = $rows[$n-1]
        if ($row.Files.Count) { $row }
    })
    if (-not $picked.Count) { Write-Host '选中的项目没有可清理文件。'; return }
    foreach ($row in $picked) {
        Write-Host (' · {0}    {1} 个文件    {2:N1} MiB' -f $row.Label,$row.Files.Count,($row.Bytes/1MB))
    }
    Write-Host '以下操作会永久删除以上文件，无法从回收站恢复。缓存会重新生成，删除日志和转储会减少排错信息。' -ForegroundColor Yellow
    $confirm = Read-Host '输入大写 CLEAN 确认，其他输入取消'
    if ($confirm -cne 'CLEAN') { Write-Host '已取消。'; return }
    $result = @(Invoke-CareCleanup -LocalRoot $base -Plan $picked -Confirmation $confirm)
    $result | Format-Table Label,Deleted,Skipped,@{N='MiB';E={[math]::Round($_.Bytes/1MB,1)}} -AutoSize | Out-Host
    Write-Host ('已删除 {0} 个文件，合计 {1:N1} MiB。文件被占用、已变化或权限不足时会跳过。' -f
        ($result | Measure-Object Deleted -Sum).Sum,(($result | Measure-Object Bytes -Sum).Sum / 1MB)) -ForegroundColor Green
    Write-Host '重新扫描后的结果'
    Show-CarePlan @(Get-CarePlan -LocalRoot $base)
}

if ($Mode -eq 'Tools') { Show-CareToolbox @toolArgs; return }
Show-CareSnapshot
if ($Mode -eq 'Scan') { return }
while ($true) {
    Write-Host ''
    Write-Host '[1] 重新检查   [2] 选择清理   [3] 图吧工具箱   [4] 开机自启' -ForegroundColor Cyan
    Write-Host '[5] 任务管理器 [6] 电源设置   [7] 存储设置     [0] 退出' -ForegroundColor Cyan
    $choice = Read-Host '请选择'
    if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { break }
    try {
        switch ($choice) {
            '1' { Show-CareSnapshot }
            '2' { Start-CareSelection }
            '3' { Show-CareToolbox @toolArgs }
            '4' { Start-Process 'ms-settings:startupapps' }
            '5' { Start-Process -FilePath "$env:SystemRoot\System32\Taskmgr.exe" -WindowStyle Normal }
            '6' { Start-Process 'ms-settings:powersleep' }
            '7' { Start-Process 'ms-settings:storagesense' }
            default { Write-Host '请输入菜单中的编号。' }
        }
    } catch { Write-Warning $_.Exception.Message }
}
