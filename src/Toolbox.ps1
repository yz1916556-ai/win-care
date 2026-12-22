# 只识别固定本地磁盘上的已知布局。拒绝网络路径、目录联接和文件链接。
function Get-CareLocalToolPath([string]$Path, [switch]$Directory) {
    if ($Path -notmatch '^[A-Za-z]:\\[^:/\x00-\x1f]+$' -or $Path -match '[. ](?:\\|$)') { return }
    try {
        $current = $Path.Substring(0, 3)
        if ([IO.DriveInfo]::new($current).DriveType -ne 'Fixed') { return }
        $parts = $Path.Substring(3).TrimEnd('\').Split('\')
        foreach ($part in $parts) {
            if (-not $part) { return }
            $current = [IO.Path]::Combine($current, $part)
            $entry = Get-Item -LiteralPath $current -Force -ErrorAction Stop
            if ($entry.FullName -ne $current -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return }
        }
        if ($entry.PSIsContainer -eq $Directory.IsPresent -and -not $entry.LinkType) { return $entry.FullName }
    } catch { return }
}

function Get-CareToolbox {
    param([string]$ToolboxRoot)
    if ($PSBoundParameters.ContainsKey('ToolboxRoot')) {
        $roots = @($ToolboxRoot)
    } else {
        $roots = @()
        foreach ($key in 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node') {
            $uninstall = "$key\Microsoft\Windows\CurrentVersion\Uninstall\*"
            $roots += @(Get-ItemProperty -Path $uninstall -Name DisplayName,InstallLocation -ErrorAction SilentlyContinue |
                Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -match '^图吧工具箱\s*20\d{4}$' -and $_.PSObject.Properties['InstallLocation'] } |
                ForEach-Object { $_.InstallLocation })
        }
        foreach ($base in $env:SystemDrive, 'D:', $env:ProgramFiles, [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')) {
            if ($base) { $roots += "$base\图吧工具箱" }
        }
    }

    $folders = foreach ($root in ($roots | Select-Object -Unique)) {
        $folder = Get-CareLocalToolPath -Path $root -Directory
        if (-not $folder) { continue }
        $folder
        Get-ChildItem -LiteralPath $folder -Directory -Filter '图吧工具箱20*' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '^图吧工具箱20\d{4}$' } |
            Sort-Object -Property Name -Descending | ForEach-Object { $_.FullName }
    }
    $commands = [ordered]@{
        'WizTree'          = @('tools\硬盘工具\WizTree\WizTree.exe', '查看大文件和目录占用')
        'SpaceSniffer'     = @('tools\硬盘工具\SpaceSniffer\SpaceSniffer.exe', '用面积图浏览磁盘空间')
        'Dism++'           = @('tools\其他工具\Dism++\Dism++x64.exe', '检查空间回收和启动项，先预览再操作')
        'Process Explorer' = @('tools\其他工具\procexp\procexp64.exe', '查看后台进程、CPU 和内存占用')
        'CrystalDiskInfo'  = @('tools\硬盘工具\CrystalDiskInfo\DiskInfo64S.exe', '检查磁盘健康状态和温度')
        '图吧工具箱'       = @('图吧工具箱2026.exe', '查看硬件信息及其他工具')
    }
    if (-not [Environment]::Is64BitOperatingSystem) {
        $commands['Dism++'][0] = 'tools\其他工具\Dism++\Dism++x86.exe'
        $commands['Process Explorer'][0] = 'tools\其他工具\procexp\procexp.exe'
        $commands['CrystalDiskInfo'][0] = 'tools\硬盘工具\CrystalDiskInfo\DiskInfo32S.exe'
    } elseif ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'ARM64') {
        $commands['Dism++'][0] = 'tools\其他工具\Dism++\Dism++ARM64.exe'
    }
    $folders = @($folders | Select-Object -Unique)
    foreach ($name in $commands.Keys) {
        foreach ($folder in $folders) {
            $exe = Get-CareLocalToolPath -Path ([IO.Path]::Combine($folder, $commands[$name][0]))
            if ($exe) {
                [pscustomobject]@{ Name = $name; Path = $exe; Description = $commands[$name][1] }
                break
            }
        }
    }
}

function Show-CareToolbox {
    param([string]$ToolboxRoot)
    $tools = @(Get-CareToolbox @PSBoundParameters)
    if (-not $tools.Count) { Write-Host '未找到匹配的图吧工具。可指定安装目录或查看官网。' }
    for ($i = 0; $i -lt $tools.Count; $i++) {
        Write-Host ('[{0}] {1}  {2}' -f ($i + 1), $tools[$i].Name, $tools[$i].Description)
    }
    $answer = Read-Host '[D] 打开官网下载页  [回车] 返回  请选择'
    if ($answer -eq 'D') {
        Start-Process -FilePath 'https://www.tbtool.cn/download/' -ErrorAction Stop
        return
    }
    if ($answer -notmatch '^[1-6]$' -or [int]$answer -gt $tools.Count) { return }
    $tool = $tools[[int]$answer - 1]
    Write-Host $tool.Path
    Write-Host '仅核对安装路径，未验证发布者。请确认来源可信。工具内的更改独立生效。'
    if ((Read-Host '输入 Y 打开该工具，其他键返回') -ne 'Y') { return }
    $exe = Get-CareLocalToolPath -Path $tool.Path
    if (-not $exe) { Write-Warning '文件不可用或路径已改变，已取消。'; return }
    Start-Process -FilePath $exe -WorkingDirectory ([IO.Path]::GetDirectoryName($exe)) -WindowStyle Normal -ErrorAction Stop
}
