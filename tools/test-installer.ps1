param(
    [string]$SetupPath = '', [string]$ExpectedDllPath = '', [switch]$RequireSigned,
    [switch]$TestFirewallRules,
    [string]$InnoCompiler = (Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Inno Setup 6\ISCC.exe')
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
$version = (Get-Content -LiteralPath (Join-Path $repoRoot 'buildspec.json') -Raw | ConvertFrom-Json).version
if (-not $SetupPath) { $SetupPath = Join-Path $repoRoot "dist\vban-stream-$version-windows-x64-setup.exe" }
$runtime = Join-Path $repoRoot '.deps\obs-runtime-32.2.1'
$expectedDll = Join-Path $repoRoot 'build_x64\RelWithDebInfo\obs-vban-audio.dll'
if ($ExpectedDllPath) { $expectedDll = [IO.Path]::GetFullPath($ExpectedDllPath) }
if (-not (Test-Path -LiteralPath $SetupPath)) { throw 'Build the installer first.' }
if (-not (Test-Path -LiteralPath (Join-Path $runtime 'bin\64bit\obs64.exe'))) { throw 'The isolated OBS 32.2.1 test runtime is required.' }
$testRoot = Join-Path $repoRoot ('build_installer\test-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$regKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{CBB7B1A9-2B1D-4AA5-8494-82CBA4EA194C}_is1'
if (Test-Path -LiteralPath $regKey) { throw 'Existing current-user installer registration found; refusing to change it during tests.' }
$checks = 0
function Assert-Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $script:checks++
}
function Assert-Signed([string]$Path) {
    $signature = Get-AuthenticodeSignature -LiteralPath $Path
    Assert-Check ($signature.Status -eq 'Valid') "Invalid signature: $Path"
    Assert-Check ($null -ne $signature.TimeStamperCertificate) "Missing timestamp: $Path"
    Assert-Check ($signature.SignerCertificate.Thumbprint -eq $script:expectedSigner) "Unexpected signer: $Path"
}
if ($RequireSigned) {
    $script:expectedSigner = (Get-AuthenticodeSignature -LiteralPath $expectedDll).SignerCertificate.Thumbprint
    Assert-Check (-not [string]::IsNullOrWhiteSpace($script:expectedSigner)) 'Reference DLL must be signed.'
    Assert-Signed $expectedDll
    Assert-Signed $SetupPath
}
if ($TestFirewallRules) {
    & $InnoCompiler /Q ("/O" + $testRoot) (Join-Path $repoRoot 'tests\installer-firewall.iss')
    if ($LASTEXITCODE -ne 0) { throw 'Could not compile firewall tests.' }
    $log = Join-Path $testRoot 'firewall-checks.log'
    $process = Start-Process -FilePath (Join-Path $testRoot 'firewall-checks.exe') -ArgumentList @(
        '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART',('/LOG="' + $log + '"')
    ) -WindowStyle Hidden -PassThru -Wait
    Assert-Check ($process.ExitCode -eq 0 -and (Select-String -LiteralPath $log -SimpleMatch 'PASS: Firewall checks complete' -Quiet)) "Firewall checks failed: $log"
}
function Run-Setup([string]$Mode, [string]$Root, [string]$Label, [bool]$ExpectSuccess, [string]$Port = '', [string]$OutPort = '') {
    $log = Join-Path $testRoot "$Label.log"
    $installerArguments = @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/SP-','/CURRENTUSER',"/MODE=$Mode",('/OBSROOT="' + $Root + '"'),('/LOG="' + $log + '"'))
    if ($Port) { $installerArguments += "/FIREWALLPORT=$Port" }
    if ($OutPort) { $installerArguments += "/FIREWALLOUTPORT=$OutPort" }
    $process = Start-Process -FilePath $SetupPath -ArgumentList $installerArguments -WindowStyle Hidden -PassThru
    if (-not $process.WaitForExit(45000)) { throw "Installer timed out. Process $($process.Id), log: $log" }
    if ($ExpectSuccess) {
        Assert-Check ($process.ExitCode -eq 0) "Installer failed ($($process.ExitCode)): $log"
        if ($TestFirewallRules) {
            Assert-Check (Select-String -LiteralPath $log -SimpleMatch 'Windows Firewall unchanged (option not selected).' -Quiet) "Firewall should be opt-in: $log"
        }
    } else {
        Assert-Check ($process.ExitCode -ne 0) "Invalid install unexpectedly succeeded: $Label"
    }
}
function Run-Uninstall([string]$Root, [string]$Label, [bool]$ExpectSuccess) {
    $resolvedRoot = [IO.Path]::GetFullPath($Root)
    if (-not $resolvedRoot.StartsWith([IO.Path]::GetFullPath($testRoot) + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Uninstall target is outside this isolated test run.'
    }
    $uninstaller = Join-Path $resolvedRoot 'data\obs-plugins\obs-vban-audio\unins000.exe'
    $log = Join-Path $testRoot "$Label.log"
    $process = Start-Process -FilePath $uninstaller -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART',('/LOG="' + $log + '"')) -WindowStyle Hidden -PassThru
    if (-not $process.WaitForExit(45000)) { throw "Uninstaller timed out: $log" }
    Assert-Check (($process.ExitCode -eq 0) -eq $ExpectSuccess) "Unexpected uninstaller result $($process.ExitCode): $log"
}
function Make-Fixture([string]$Name) {
    $root = Join-Path $testRoot $Name
    foreach ($relative in @('bin\64bit','data\obs-studio','obs-plugins\64bit','config\obs-studio\basic\scenes')) {
        New-Item -ItemType Directory -Path (Join-Path $root $relative) -Force | Out-Null
    }
    foreach ($file in @('obs64.exe','obs.dll')) {
        Copy-Item -LiteralPath (Join-Path $runtime "bin\64bit\$file") -Destination (Join-Path $root "bin\64bit\$file")
    }
    [IO.File]::WriteAllText((Join-Path $root 'config\obs-studio\basic\scenes\keep.json'), '{"keep":"scenes"}')
    [IO.File]::WriteAllText((Join-Path $root 'obs-plugins\64bit\another-plugin.dll'), 'unrelated plugin')
    [IO.File]::WriteAllText((Join-Path $root 'data\obs-studio\keep.txt'), 'OBS core data')
    return $root
}
$invalid = Join-Path $testRoot 'Not OBS'
New-Item -ItemType Directory -Path $invalid | Out-Null
Run-Setup portable $invalid 'reject-non-obs' $false
Assert-Check (-not (Test-Path -LiteralPath (Join-Path $invalid 'obs-plugins'))) 'Invalid folder was modified.'
$fixture = Make-Fixture 'Wrong architecture'
Copy-Item -LiteralPath $SetupPath -Destination (Join-Path $fixture 'bin\64bit\obs64.exe') -Force
Run-Setup portable $fixture 'reject-non-x64' $false
Run-Setup typo $invalid 'reject-unknown-mode' $false
foreach ($mode in @('portable','standard')) {
    $root = Make-Fixture "$mode OBS with spaces"
    $dll = Join-Path $root 'obs-plugins\64bit\obs-vban-audio.dll'
    $dataDir = Join-Path $root 'data\obs-plugins\obs-vban-audio'
    Run-Setup $mode (Join-Path $root 'bin\64bit') "$mode-reject-bin-folder" $false
    if ($TestFirewallRules) {
        $adminError = 'Windows Firewall setup requires administrator approval.'
        foreach ($case in @(
            @{ Label='invalid-port'; In='65536'; Out=''; Error='Incoming UDP ports must be whole numbers from 1 to 65535.' }
            @{ Label='reversed-in'; In='6990-6980'; Out=''; Error='Incoming From port must be less than or equal to To port.' }
            @{ Label='invalid-out'; In=''; Out='6980-'; Error='Outgoing UDP ports must be whole numbers from 1 to 65535.' }
            @{ Label='reversed-out'; In='6980-6990'; Out='7000-6980'; Error='Outgoing From port must be less than or equal to To port.' }
            @{ Label='require-admin'; In='6980'; Out=''; Error=$adminError }
            @{ Label='require-admin-out'; In=''; Out='6982-6983'; Error=$adminError }
            @{ Label='require-admin-both'; In='6980-6990'; Out='7100-7100'; Error=$adminError }
        )) {
            $label = "$mode-$($case.Label)"
            Run-Setup $mode $root $label $false $case.In $case.Out
            Assert-Check (Select-String -LiteralPath (Join-Path $testRoot "$label.log") -SimpleMatch $case.Error -Quiet) "Unexpected validation result for $label"
        }
        Assert-Check (-not (Test-Path -LiteralPath $dll)) 'Rejected firewall options installed the DLL.'
    }
    Run-Setup $mode $root "$mode-install" $true
    try {
        Assert-Check ((Get-FileHash -LiteralPath $dll).Hash -eq (Get-FileHash -LiteralPath $expectedDll).Hash) "$mode DLL differs from tested release."
        foreach ($asset in @('locale\en-US.ini','vban-audio.png','LICENSE.txt','VBAN-INSTALL.txt','unins000.exe')) {
            Assert-Check (Test-Path -LiteralPath (Join-Path $dataDir $asset)) "$mode missing $asset"
        }
        if ($RequireSigned) {
            Assert-Signed $dll
            Assert-Signed (Join-Path $dataDir 'unins000.exe')
            Copy-Item -LiteralPath (Join-Path $dataDir 'unins000.exe') -Destination (Join-Path $testRoot "$mode-signed-uninstaller.exe")
        }
        Assert-Check ((Test-Path -LiteralPath $regKey) -eq ($mode -eq 'standard')) "$mode uninstall registration is incorrect."
        if ($mode -eq 'standard') {
            Assert-Check ((Get-ItemProperty -LiteralPath $regKey).InstallLocation.TrimEnd('\') -eq $root) 'Wrong registered uninstall target.'
        }
        [IO.File]::WriteAllText((Join-Path $dataDir 'user-added.txt'), 'keep custom file')
        Run-Setup $mode $root "$mode-update" $true
        Assert-Check ((Get-FileHash -LiteralPath $dll).Hash -eq (Get-FileHash -LiteralPath $expectedDll).Hash) "$mode update changed payload."
        Assert-Check ((Get-ChildItem -LiteralPath $dataDir -Filter 'unins*.exe').Count -eq 1) 'Update created duplicate uninstallers.'
        if ($mode -eq 'portable') {
            $moved = Join-Path $testRoot 'Moved portable OBS'
            Copy-Item -LiteralPath $root -Destination $moved -Recurse
            Run-Uninstall $moved 'reject-moved-uninstaller' $false
            Assert-Check (Test-Path -LiteralPath $dll) 'Moved uninstaller changed original installation.'
            Run-Setup portable $moved 'moved-portable-reinstall' $true
            Run-Uninstall $moved 'moved-portable-uninstall' $true
            Assert-Check (Test-Path -LiteralPath $dll) 'Reinstalled moved copy removed files from the original OBS folder.'
            Assert-Check (-not (Test-Path -LiteralPath (Join-Path $moved 'obs-plugins\64bit\obs-vban-audio.dll'))) 'Moved portable uninstall left its own DLL.'
        }
    } finally {
        if (Test-Path -LiteralPath (Join-Path $dataDir 'unins000.exe')) {
            Run-Uninstall $root "$mode-uninstall" $true
        }
    }
    Assert-Check (-not (Test-Path -LiteralPath $dll)) "$mode uninstall left the plugin DLL."
    Assert-Check (-not (Test-Path -LiteralPath (Join-Path $dataDir 'locale\en-US.ini'))) "$mode uninstall left the installed locale."
    Assert-Check ((Get-Content -LiteralPath (Join-Path $dataDir 'user-added.txt') -Raw) -eq 'keep custom file') 'Uninstall removed a file it did not install.'
    Assert-Check ((Get-Content -LiteralPath (Join-Path $root 'config\obs-studio\basic\scenes\keep.json') -Raw) -eq '{"keep":"scenes"}') 'Scenes changed.'
    Assert-Check ((Get-Content -LiteralPath (Join-Path $root 'obs-plugins\64bit\another-plugin.dll') -Raw) -eq 'unrelated plugin') 'Unrelated plugin changed.'
    Assert-Check ((Get-Content -LiteralPath (Join-Path $root 'data\obs-studio\keep.txt') -Raw) -eq 'OBS core data') 'OBS data changed.'
    Assert-Check ((Get-FileHash -LiteralPath (Join-Path $root 'bin\64bit\obs64.exe')).Hash -eq (Get-FileHash -LiteralPath (Join-Path $runtime 'bin\64bit\obs64.exe')).Hash) 'OBS executable changed.'
    Assert-Check (-not (Test-Path -LiteralPath $regKey)) 'Uninstall registration was not cleaned up.'
}
Write-Output "PASS: $checks installer checks. Logs: $testRoot"
