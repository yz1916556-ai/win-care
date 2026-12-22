# 固定的相对目录。没有可传入任意删除路径的命令行参数。
function Get-CareRules {
    @(
        @{ Key='chrome'; Label='Chrome 网页缓存'; Sub='Google\Chrome\User Data\Default\Cache\Cache_Data'; Busy=@('chrome'); Mode='Web'; Days=1 }
        @{ Key='edge'; Label='Edge 网页缓存'; Sub='Microsoft\Edge\User Data\Default\Cache\Cache_Data'; Busy=@('msedge'); Mode='Web'; Days=1 }
        @{ Key='steam'; Label='Steam 网页缓存'; Sub='Steam\htmlcache\Default\Cache\Cache_Data'; Busy=@('steam','steamwebhelper'); Mode='Web'; Days=1 }
        @{ Key='chrome-code'; Label='Chrome 代码缓存'; Sub='Google\Chrome\User Data\Default\Code Cache'; Busy=@('chrome'); Mode='Code'; Days=1 }
        @{ Key='edge-code'; Label='Edge 代码缓存'; Sub='Microsoft\Edge\User Data\Default\Code Cache'; Busy=@('msedge'); Mode='Code'; Days=1 }
        @{ Key='temp'; Label='用户临时目录旧文件'; Sub='Temp'; Busy=@(); Mode='Temp'; Days=7 }
        @{ Key='logs'; Label='剪映旧日志'; Sub='JianyingPro\User Data\Log'; Busy=@('JianyingPro','Jianying','VEAppTray'); Mode='Log'; Days=7 }
        @{ Key='dumps'; Label='应用崩溃转储'; Sub='CrashDumps'; Busy=@(); Mode='Dump'; Days=7 }
    )
}

function Test-CareDirectory([string]$Path) {
    # 任何一级是链接、网络共享或挂载点，都放弃这个分支。
    if ($Path -notmatch '^[A-Za-z]:\\' -or $Path.Substring(2).Contains(':')) { return $false }
    try {
        $item = [IO.DirectoryInfo]::new($Path)
        while ($null -ne $item) {
            if (-not $item.Exists -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
            $item = $item.Parent
        }
        return $true
    } catch { return $false }
}

function Test-CareName([string]$Mode, [string]$Relative) {
    switch ($Mode) {
        'Web'  { return $Relative -match '^(?:[a-f0-9]{16}_(?:0|1|s)|f_[a-f0-9]{6,}|data_[0-3]|index|index-dir\\the-real-index)$' }
        'Code' { return $Relative -match '^(?:js|wasm)\\(?:[a-f0-9]{16}_(?:0|1|s)|index|index-dir\\the-real-index)$' }
        'Temp' { return $Relative -match '^(?:[^\\]+\.tmp|dd_vcredist_(?:amd64|x86|arm64)_\d{14}(?:_00[01]_vcRuntime(?:Minimum|Additional)_(?:x86|x64|arm64))?\.log)$' }
        'Dump' { return $Relative -match '^[^\\]+\.dmp$' }
        'Log'  { return $Relative -match '^(?:[^\\]+\.log|alog\\(?:log|cache)\\[^\\]+\.alog\.(?:hot|cache)|mssdk_log\\ParfaitLog\\ready\\\d+\\\d+\\\d+(?:_\d+){3,})$' }
    }
    return $false
}

function Get-CareRunning {
    Get-Process -ErrorAction Stop | Select-Object -ExpandProperty ProcessName -Unique
}

function Get-CarePlan {
    param([Parameter(Mandatory)][string]$LocalRoot, [string[]]$Running = @(Get-CareRunning))
    if (-not (Test-CareDirectory $LocalRoot)) { throw '无法安全访问本机用户应用目录。' }
    foreach ($rule in Get-CareRules) {
        $dir = [IO.Path]::Combine($LocalRoot,$rule.Sub)
        $found = [Collections.Generic.List[object]]::new()
        $bytes = 0L
        $state = '可清理'
        $cutoff = [datetime]::UtcNow.AddDays(-$rule.Days)
        if (@($rule.Busy | Where-Object { $Running -contains $_ }).Count) {
            $state = '应用运行中，跳过'
        } elseif (-not (Test-CareDirectory $dir)) {
            $state = '目录不存在或不可用'
        } else {
            $queue = [Collections.Generic.Stack[string]]::new()
            $queue.Push($dir)
            while ($queue.Count) {
                $current = $queue.Pop()
                try {
                    foreach ($file in [IO.DirectoryInfo]::new($current).EnumerateFileSystemInfos()) {
                        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                        $rel = $file.FullName.Substring($dir.Length + 1)
                        if ($file -is [IO.DirectoryInfo]) {
                            # 只下探已知的缓存结构，不遍历 Temp 或剪映草稿。
                            if (($rule.Mode -eq 'Code' -and $rel -match '^(js|wasm)(\\index-dir)?$') -or
                                ($rule.Mode -eq 'Web' -and $rel -eq 'index-dir') -or
                                ($rule.Mode -eq 'Log' -and $rel -match '^(alog(\\(log|cache))?|mssdk_log(\\ParfaitLog(\\ready(\\\d+(\\\d+)?)?)?)?)$')) {
                                $queue.Push($file.FullName)
                            }
                            continue
                        }
                        if (($file.Attributes -band [IO.FileAttributes]'ReadOnly,System,Offline') -or
                            $file.LastWriteTimeUtc -ge $cutoff -or -not (Test-CareName $rule.Mode $rel)) { continue }
                        $found.Add([pscustomobject]@{ Relative=$rel; Size=$file.Length; Stamp=$file.LastWriteTimeUtc.Ticks })
                        $bytes += $file.Length
                    }
                } catch { $state = '扫描不完整，跳过' }
            }
            if ($state -ne '可清理') { $found.Clear(); $bytes = 0L }
            elseif (-not $found.Count) { $state = '无符合条件的文件' }
        }
        [pscustomobject]@{ Key=$rule.Key; Label=$rule.Label; Days=$rule.Days; State=$state; Files=$found; Bytes=$bytes }
    }
}

function Invoke-CareCleanup {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$LocalRoot,
        [Parameter(Mandatory)][object[]]$Plan,
        [Parameter(Mandatory)][string]$Confirmation
    )
    if ($Confirmation -cne 'CLEAN') { throw '未确认清理。' }
    if (-not (Test-CareDirectory $LocalRoot)) { throw '用户目录不可用。' }
    $rules = Get-CareRules
    foreach ($row in $Plan) {
        $rule = @($rules | Where-Object { $_.Key -ceq $row.Key })
        if ($rule.Count -ne 1 -or $row.State -ne '可清理' -or -not $row.Files.Count) { continue }
        $rule = $rule[0]
        $root = [IO.Path]::Combine($LocalRoot,$rule.Sub)
        $cutoff = [datetime]::UtcNow.AddDays(-$rule.Days)
        $count = 0
        $removedBytes = 0L
        $running = @(Get-CareRunning)
        $busy = @($rule.Busy | Where-Object { $running -contains $_ }).Count -gt 0
        if (-not $busy -and $PSCmdlet.ShouldProcess($rule.Label,'永久删除已预览的旧文件')) {
            foreach ($entry in $row.Files) {
                try {
                    $relative = [string]$entry.Relative
                    if ($relative -match '[:/]|(^|\\)\.\.?(\\|$)' -or -not (Test-CareName $rule.Mode $relative)) { continue }
                    $path = [IO.Path]::GetFullPath([IO.Path]::Combine($root,$relative))
                    if (-not $path.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)) { continue }
                    $file = [IO.FileInfo]::new($path)
                    if (-not (Test-CareDirectory $file.DirectoryName)) { continue }
                    if (-not $file.Exists -or $file.Attributes -band [IO.FileAttributes]'ReadOnly,ReparsePoint,System,Offline' -or
                        $file.LastWriteTimeUtc -ge $cutoff -or $file.LastWriteTimeUtc.Ticks -ne $entry.Stamp -or
                        $file.Length -ne $entry.Size) { continue }
                    # 先确认文件没有被占用，再逐个删除。永远不递归删除目录。
                    $handle = [IO.File]::Open($path,'Open','Read','None')
                    $handle.Dispose()
                    Remove-Item -LiteralPath $path -ErrorAction Stop
                    if (-not [IO.File]::Exists($path)) { $count++; $removedBytes += $entry.Size }
                } catch { continue }
            }
        }
        [pscustomobject]@{ Label=$rule.Label; Deleted=$count; Skipped=$row.Files.Count-$count; Bytes=$removedBytes; Busy=$busy }
    }
}
