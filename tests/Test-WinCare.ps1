# 仅操作本次测试创建的临时目录。无需联网或安装 Pester。
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
foreach ($scriptFile in Get-ChildItem -LiteralPath $repo -Filter '*.ps1' -File -Recurse) {
    $tokens = $errorsFound = $null
    [void][Management.Automation.Language.Parser]::ParseFile($scriptFile.FullName, [ref]$tokens, [ref]$errorsFound)
    if ($errorsFound.Count) { throw "$($scriptFile.Name): $($errorsFound[0].Message)" }
}
. (Join-Path $repo 'src\Cleanup.ps1')
. (Join-Path $repo 'src\Toolbox.ps1')
. (Join-Path $repo 'src\Inspect.ps1')

function Assert-CareTest([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "测试失败 $Message" }
}
function Get-CareRunning { $script:mockRunning }
function Start-Process { throw '测试禁止启动外部应用。' }
$script:mockRunning = @()
$overview = @(Get-CareOverview)
Assert-CareTest ($overview.Count -eq 1) '检查结果必须为单个对象'
foreach ($property in 'Computer','Power','Disks','Processes','Startup','Services') {
    Assert-CareTest ($overview[0].PSObject.Properties.Name -contains $property) "缺少属性 $property"
}

$tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$testRoot = Join-Path $tempParent ('wc-' + [guid]::NewGuid().ToString('N'))
$appRoot = Join-Path $testRoot 'mock'
function New-CareFixture([string]$Relative, [int]$Days = 14) {
    $target = [IO.Path]::GetFullPath((Join-Path $appRoot $Relative))
    if (-not $target.StartsWith($appRoot+'\',[StringComparison]::OrdinalIgnoreCase)) { throw '测试目录不符' }
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    [IO.File]::WriteAllText($target,'sample')
    [IO.File]::SetLastWriteTimeUtc($target,[DateTime]::UtcNow.AddDays(-$Days))
    return $target
}
if ((Test-Path -LiteralPath $testRoot) -or -not (Test-CareDirectory $tempParent)) { throw '测试目录不可用' }
[void][IO.Directory]::CreateDirectory($testRoot)
try {
    $web = 'Google\Chrome\User Data\Default\Cache\Cache_Data'
    $cache = New-CareFixture "$web\data_0" 2
    $remove = @(
        New-CareFixture 'Temp\old.tmp'
        New-CareFixture 'CrashDumps\test.exe.123.dmp'
        New-CareFixture 'JianyingPro\User Data\Log\old.log'
        New-CareFixture 'Microsoft\Edge\User Data\Default\Code Cache\js\1234567890abcdef_0' 2
        New-CareFixture 'Steam\htmlcache\Default\Cache\Cache_Data\index-dir\the-real-index' 2
    )
    $keep = @(
        New-CareFixture 'Temp\today.tmp' 2
        New-CareFixture 'Temp\sub\old.tmp'
        New-CareFixture 'Temp\notes.txt'
        New-CareFixture 'Temp\work.log'
        New-CareFixture 'JianyingPro\User Data\Log\draft.json'
        New-CareFixture 'JianyingPro\User Data\Projects\draft.log'
        New-CareFixture "$web\Cookies"
        New-CareFixture "$web\data_1" 0
        New-CareFixture 'Downloads\outside.tmp'
    )
    $readOnlyFile = New-CareFixture 'Temp\locked.tmp'
    [IO.File]::SetAttributes($readOnlyFile,[IO.FileAttributes]::ReadOnly)
    $changed = New-CareFixture 'Temp\changed.tmp'
    $inUse = New-CareFixture 'Temp\in-use.tmp'
    $script:mockRunning = @('chrome')
    $busyPlan = @(Get-CarePlan -LocalRoot $appRoot)
    $blocked = $busyPlan | Where-Object Key -eq 'chrome'
    Assert-CareTest ($blocked.Files.Count -eq 0 -and $blocked.State -match '运行中') '扫描时排除忙碌程序'
    $script:mockRunning = @()
    $plan = @(Get-CarePlan -LocalRoot $appRoot)
    $rows = @($plan | Where-Object { $_.Files.Count })
    $sum = ($rows | Measure-Object -Property Bytes -Sum).Sum
    Assert-CareTest ($sum -eq 48) '只应入选八个各六字节的文件'
    $rejected = $false
    try { Invoke-CareCleanup -LocalRoot $appRoot -Plan $plan -Confirmation 'clean' | Out-Null }
    catch { $rejected = $_.Exception.Message -match '未确认' }
    Assert-CareTest ($rejected -and [IO.File]::Exists($remove[0])) '确认语必须严格匹配'
    Invoke-CareCleanup -LocalRoot $appRoot -Plan $plan -Confirmation CLEAN -WhatIf | Out-Null
    Assert-CareTest (@($remove | Where-Object { -not [IO.File]::Exists($_) }).Count -eq 0) '预演不删除'

    $extra = New-CareFixture 'Temp\later.tmp'
    [IO.File]::SetLastWriteTimeUtc($changed,[datetime]::UtcNow.AddDays(-12))
    $tempRow = $plan | Where-Object Key -eq 'temp'
    $outside = Get-Item -LiteralPath $keep[-1]
    foreach ($invalid in '..\Downloads\outside.tmp','../Downloads/outside.tmp',$outside.FullName,'sub\old.tmp') {
        $tempRow.Files.Add([pscustomobject]@{ Relative=$invalid; Size=$outside.Length; Stamp=$outside.LastWriteTimeUtc.Ticks })
    }
    $script:mockRunning = @('chrome')
    $handle = [IO.File]::Open($inUse,'Open','Read','None')
    try { $result = @(Invoke-CareCleanup -LocalRoot $appRoot -Plan $plan -Confirmation CLEAN -Confirm:$false) }
    finally { $handle.Dispose() }
    Assert-CareTest ((($result | Measure-Object Deleted -Sum).Sum -eq 5) -and
        (($result | Measure-Object Bytes -Sum).Sum -eq 30)) '清理统计不符'
    foreach ($file in $remove) { Assert-CareTest (-not [IO.File]::Exists($file)) '符合规则的文件应清除' }
    foreach ($file in ($keep + @($changed,$cache,$extra,$inUse,$readOnlyFile))) {
        Assert-CareTest ([IO.File]::Exists($file)) '受保护或已变化的文件必须保留'
    }
    $script:mockRunning = @()
    $again = @(Get-CarePlan -LocalRoot $appRoot)
    Assert-CareTest ((($again | Measure-Object Bytes -Sum).Sum -eq 24)) '重扫仅剩四个候选文件'

    $fake = New-CareFixture 'Box\图吧工具箱202608\tools\硬盘工具\WizTree\WizTree.exe'
    $null = New-CareFixture 'Box\图吧工具箱202608\other.exe'
    $box = Join-Path $appRoot 'Box'
    $tools = @(Get-CareToolbox -ToolboxRoot $box)
    Assert-CareTest ($tools.Count -eq 1 -and $tools[0].Path -eq $fake -and $tools[0].Name -eq 'WizTree') '解析白名单工具'
    Assert-CareTest (-not (Get-CareLocalToolPath "$box\..\Box" -Directory)) '拒绝工具路径穿越'
    Assert-CareTest (-not (Get-CareLocalToolPath '\\invalid\share\tool.exe')) '拒绝网络工具路径'
    Write-Host "WinCare tests passed (PowerShell $($PSVersionTable.PSVersion))."
} finally {
    $real = (Get-Item -LiteralPath $testRoot -Force).FullName
    if ($real -ne $testRoot -or [IO.Path]::GetDirectoryName($real) -ne $tempParent -or
        [IO.Path]::GetFileName($real) -notmatch '^wc-[a-f0-9]{32}$' -or -not (Test-CareDirectory $real) -or
        (Get-ChildItem -LiteralPath $real -Recurse -Force -Attributes ReparsePoint)) { throw '测试目录异常，已取消移除。' }
    Remove-Item -LiteralPath $real -Recurse -Force -ErrorAction Stop
}
