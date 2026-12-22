function Get-CareOverview {
    # 本地只读快照。某一项拒绝访问时，其他检查继续运行。
    $ErrorActionPreference = 'Stop'
    $cpu = $gpu = $ram = $plan = $source = $page = '未检测到'
    $drives = @()
    $processes = @()
    $startup = @()
    $services = @()

    function Format-CareLabel([string]$Text) {
        # 自启项名称有时含完整命令、路径或配置文件 ID，不能原样带入报告。
        if ($Text -match '[/\\:\r\n"]|(^|\s)--?\w|@' -or $Text.Length -gt 100) { return '名称已隐藏' }
        if (-not $Text.Trim()) { return '未命名' }
        return ($Text -replace '[_-][a-f0-9]{16,}$', '' -replace '[{]?[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}[}]?', '…')
    }

    function Get-CareStartupRows($Hive, $Scope, $RunPath, $Approval, $Folder) {
        $known = @{}
        $flags = @{}
        $readable = $false
        $runKey = $flagKey = $null
        try {
            if ($Folder) {
                $path = [Environment]::GetFolderPath($Folder)
                if ($path) {
                    foreach ($f in Get-ChildItem -LiteralPath $path -File -Force) {
                        if ($f.Name -ne 'desktop.ini') { $known[$f.Name] = $f.Extension -eq '.exe' }
                    }
                    $readable = $true
                }
            } else {
                $runKey = $Hive.OpenSubKey("Software\$RunPath\Microsoft\Windows\CurrentVersion\Run".Replace('\\','\'))
                if ($runKey) {
                    foreach ($name in $runKey.GetValueNames()) {
                        $known[$name] = $false
                        $command = [string]$runKey.GetValue($name)
                        # 只验证本地可执行文件是否存在，绝不执行注册表内容或访问网络路径。
                        if ($command -match '^\s*"?([a-z]:\\[^"]+?\.exe)(?:"|\s|$)' -and
                            $drives.Drive -contains $Matches[1].Substring(0,2)) {
                            $known[$name] = [IO.File]::Exists($Matches[1])
                        }
                    }
                }
                $readable = $true
            }
        } catch {} finally { if ($runKey) { $runKey.Dispose() } }
        try {
            $flagKey = $Hive.OpenSubKey("Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\$Approval")
            if ($flagKey) {
                foreach ($name in $flagKey.GetValueNames()) {
                    $flag = $flagKey.GetValue($name)
                    if ($flag -is [byte[]] -and $flag.Length -ge 1) { $flags[$name] = $flag[0] }
                }
            }
        } catch {} finally { if ($flagKey) { $flagKey.Dispose() } }
        foreach ($name in @(@($known.Keys) + @($flags.Keys) | Sort-Object -Unique)) {
            $status = if (-not $known.ContainsKey($name)) {
                if ($readable) { '仅有历史记录' }
                elseif ($flags[$name] -eq 3) { '禁用记录，来源未核实' }
                else { '来源未核实' }
            } elseif ($flags[$name] -eq 3) { '已禁用' }
            elseif (-not $known[$name]) { '目标待核实' }
            elseif ($flags[$name] -eq 2) { '已启用' }
            else { '已登记，状态待核实' }
            [pscustomobject]@{ Name = Format-CareLabel $name; Scope = $Scope; Status = $status }
        }
    }

    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        try {
            $cpu = Get-ItemPropertyValue -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -Name ProcessorNameString
        } catch {}
        try {
            Add-Type -AssemblyName Microsoft.VisualBasic
            $memory = [Microsoft.VisualBasic.Devices.ComputerInfo]::new()
            $ram = '总量 {0:N1} GB，可用 {1:N1} GB' -f ($memory.TotalPhysicalMemory / 1GB), ($memory.AvailablePhysicalMemory / 1GB)
        } catch {}
        try {
            $video = Get-ChildItem -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue |
                Where-Object PSChildName -Match '^\d{4}$' | ForEach-Object { $_.GetValue('DriverDesc') } |
                Where-Object { $_ -and $_ -notmatch 'Remote Display|远程显示' } | Sort-Object -Unique
            if ($video) { $gpu = $video -join '、' }
        } catch {}
        try {
            $powerText = & "$env:SystemRoot\System32\powercfg.exe" /getactivescheme 2>$null
            if ("$powerText" -match '\((.+)\)\s*$') { $plan = Format-CareLabel $Matches[1] }
        } catch {}
        try {
            Add-Type -AssemblyName System.Windows.Forms
            switch ([System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus) {
                'Online'  { $source = '外接电源' }
                'Offline' { $source = '电池供电' }
            }
        } catch {}
        try {
            $paging = @(Get-ItemPropertyValue -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' -Name PagingFiles)
            if (-not ($paging -join '').Trim()) { $page = '未配置' }
            elseif ($paging -match '\s+[1-9]\d*(\s+\d+)?\s*$') { $page = '自定义大小' }
            elseif (-not ($paging -notmatch '^[a-z?]:\\pagefile\.sys(?:\s+0\s+0)?$')) { $page = '系统管理大小' }
        } catch {}

        $drives = @(foreach ($disk in [IO.DriveInfo]::GetDrives()) {
            try {
                if ($disk.DriveType -eq 'Fixed' -and $disk.IsReady) {
                    [pscustomobject]@{ Drive = $disk.Name.TrimEnd('\'); FreeGB = [math]::Round($disk.AvailableFreeSpace / 1GB, 1); SizeGB = [math]::Round($disk.TotalSize / 1GB, 1) }
                }
            } catch {}
        })
        $processes = @(Get-Process -ErrorAction SilentlyContinue | Group-Object ProcessName |
            ForEach-Object {
                $total = ($_.Group | Measure-Object WorkingSet64 -Sum -ErrorAction SilentlyContinue).Sum
                [pscustomobject]@{ Name = Format-CareLabel $_.Name; Count = $_.Count; MB = [math]::Round($total / 1MB,1) }
            } | Sort-Object MB -Descending | Select-Object -First 10)

        $cu = [Microsoft.Win32.Registry]::CurrentUser
        $lm = [Microsoft.Win32.Registry]::LocalMachine
        $startup = @(
            Get-CareStartupRows $cu '用户' '' 'Run' ''
            Get-CareStartupRows $lm '系统' '' 'Run' ''
            if ([Environment]::Is64BitOperatingSystem) {
                Get-CareStartupRows $lm '系统 32 位' 'WOW6432Node' 'Run32' ''
            }
            Get-CareStartupRows $cu '用户启动文件夹' '' 'StartupFolder' 'Startup'
            Get-CareStartupRows $lm '公共启动文件夹' '' 'StartupFolder' 'CommonStartup'
        )
        # 仅列出常见第三方服务，不碰服务配置。自动启动和正在运行是不同状态。
        $pattern = '^(ASUS|Armoury|ROG |Steam|NVIDIA|NVDisplay|Razer|Quark|Baidu|Douyin|ToDesk|WeChat|Tencent|Riot|Gacc|LeiGod|Thunder|NetEase|Jianying|Bili|GoogleUpdate|ByteDance|WeGame|vgc$|ACE-|iQiyi|Adobe|TeamViewer|AnyDesk|Dropbox)'
        $states = @{}
        try {
            foreach ($svc in Get-Service -ErrorAction SilentlyContinue) {
                if ($svc.Name -match $pattern) { $states[$svc.Name] = [string]$svc.Status }
            }
        } catch {}
        $key = $null
        try {
            $key = $lm.OpenSubKey('SYSTEM\CurrentControlSet\Services')
            $services = @(foreach ($name in $key.GetSubKeyNames()) {
                if ($name -notmatch $pattern) { continue }
                $entry = $null
                try {
                    $entry = $key.OpenSubKey($name)
                    if ($entry.GetValue('Start') -eq 2 -and ($entry.GetValue('Type') -band 48)) {
                        $state = if ($states[$name]) { $states[$name] } else { '自动，运行状态未知' }
                        [pscustomobject]@{ Name = Format-CareLabel $name; State = $state }
                    }
                } catch {} finally { if ($entry) { $entry.Dispose() } }
            })
        } catch {} finally { if ($key) { $key.Dispose() } }
    }
    [pscustomobject]@{
        Computer = "CPU $cpu ｜ 物理内存 $ram ｜ GPU 驱动记录 $gpu"
        Power = "电源方案 $plan ｜ 供电 $source ｜ 分页文件 $page"
        Disks = $drives
        Processes = $processes
        Startup = $startup
        Services = $services
    }
}
