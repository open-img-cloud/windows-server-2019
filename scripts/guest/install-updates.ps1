# Installs the updates listed in config/updates.txt (copied to the root of
# the OIC_SETUP CD), in order: download from the Microsoft Update Catalog,
# sha256 check, DISM. Packer reboots after this script.
# Input (environment): OIC_INSTALL_UPDATES.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

if ($env:OIC_INSTALL_UPDATES -ne 'true') {
    Write-Host 'Updates disabled, nothing to install'
    exit 0
}

$list = Get-PSDrive -PSProvider FileSystem |
    ForEach-Object { Join-Path $_.Root 'updates.txt' } |
    Where-Object { Test-Path $_ } |
    Select-Object -First 1
if (-not $list) { throw 'updates.txt not found on any drive (OIC_SETUP CD missing?)' }

$work = Join-Path $env:SystemRoot 'Temp\oic-updates'
foreach ($line in Get-Content $list) {
    if (-not $line.Trim() -or $line.StartsWith('#')) { continue }
    $sha256, $url = $line.Trim() -split '\s+'
    $name = ($url -split '/')[-1]
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $msu = Join-Path $work $name

    Write-Host "Downloading $name"
    (New-Object System.Net.WebClient).DownloadFile($url, $msu)
    $hash = (Get-FileHash -Path $msu -Algorithm SHA256).Hash
    if ($hash -ne $sha256) { throw "$name checksum mismatch: got $hash" }

    # wusa.exe is refused in a WinRM session: extract the package for DISM.
    & expand.exe '-F:*.cab' $msu $work | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "expand $name failed with exit code $LASTEXITCODE" }
    Remove-Item -Path $msu -Force
    # The servicing stack update (SSU-*.cab) goes before the cumulative update;
    # WSUSSCAN.cab is only metadata.
    $cabs = @(Get-ChildItem -Path $work -Filter '*.cab' |
        Where-Object { $_.Name -ne 'WSUSSCAN.cab' } |
        Sort-Object -Property @{ Expression = { $_.Name -notlike 'SSU-*' } }, Name)
    if (-not $cabs) { throw "no package found in $name" }
    foreach ($cab in $cabs) {
        Write-Host "Installing $($cab.Name)"
        & dism.exe /Online /Add-Package "/PackagePath:$($cab.FullName)" /NoRestart /Quiet
        # 3010: success, reboot required.
        if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 3010) {
            throw "$($cab.Name) failed with exit code $LASTEXITCODE, see $env:SystemRoot\Logs\DISM\dism.log"
        }
        Write-Host "$($cab.Name) installed (exit code $LASTEXITCODE)"
    }
    Remove-Item -Path $work -Recurse -Force
}
exit 0
