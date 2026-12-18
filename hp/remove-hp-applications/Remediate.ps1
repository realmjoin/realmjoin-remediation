#=============================================================================================================================
#
# Script Name:         Remediate.ps1
# Description:         Uninstall unwanted HP applications.
# Changelog:           2025-04-16: Release.
#                      2025-04-17: Fix.
#                      2025-04-22: Improved detection method.
#                      2025-01-27: Fixed output, added HP One Agent and uninstall via Registry.
#                      2026-11-10: Added WXP Insights / HP Touchpoint Analytics
#                      2026-11-10: Added registry key to disable HP Services Scan
#                      2026-12-04: Registry (64 + 32 bit) instead of Win32_Product, WXP Insights removal as in HP script.
# References:          https://enterprisesecurity.hp.com/s/article/How-to-uninstall-HP-Wolf-Pro-Security
#                      https://gist.github.com/mark05e/a79221b4245962a477a49eb281d97388
#                      HP WXPInsights-Uninstall-Script.ps1 v1.0.0.3
# Notes:               Uninstall order for HP Wolf Security:
#                       - HP Wolf Security
#                       - HP Wolf Security - Console
#                       - HP Security Update Service
#                      Uninstall order for WXP Insights:
#                       - Disable HP Services Scan (policy + service)
#                       - WXP Insights (setup.exe)
#                       - Core, Analytics, Dependencies (MSI)
#
#=============================================================================================================================

# define Variables
$programNamesToUninstall = @("HP Wolf Security", "HP Wolf Security - Console", "HP Security Update Service", "HP Client Security Manager", "HP Sure Click", "HP Sure Click Security Browser", "HP Sure Sense", "HP Sure Sense Installer", "HP Sure Run Module", "HP JumpStart", "HP Wolf Security Application Support for Sure Sense", "HP Wolf Security Application Support for Windows", "HP Wolf Security Application Support for Chrome*", "HP One Agent")
$programNamesToUninstallReg = @("HP One Agent")

# WXP Insights (from HP WXPInsights-Uninstall-Script.ps1)
$wxpSetupProductCode = "{24CB35EB-F445-4061-8C3A-67D5631996C5}"
$wxpUpgradeCodes = @("{0874E0A0-E65C-4A28-9B61-BD5AE08BAABA}", "{E5FB98E0-0784-44F0-8CEC-95CD4690C43F}", "{7438585D-75B1-47BD-A7D1-546984C7AB89}")  # Core, Analytics, Dependencies
$wxpServices = @("hpsvcsscan", "hptpsmarthealthservice")
$wxpProcessName = "HPTouchpointManagerTray"
$wxpFolders = @("${env:ProgramFiles(x86)}\Hewlett-Packard\HP Touchpoint Manager", "$env:ProgramFiles\HP\HP Touchpoint Analytics Client", "${env:ProgramFiles(x86)}\HP\HP Touchpoint Analytics Client")

$servicesScanRegPaths = @("HKLM:\SOFTWARE\Policies\HP\HP Services Scan", "HKLM:\SOFTWARE\Policies\HP")  # HP documents both paths
$servicesScanRegName = "ServicesScanControl"
$servicesScanRegValue = 1

$uninstalledList = @()
$failedList = @()

# read all uninstall entries (64 and 32 bit registry)
function Get-UninstallEntries {
    foreach ($view in "Registry64", "Registry32") {
        $uninstallKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey("LocalMachine", $view).OpenSubKey("SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall")
        foreach ($keyName in $uninstallKey.GetSubKeyNames()) {
            $key = $uninstallKey.OpenSubKey($keyName)
            [pscustomobject]@{
                KeyName              = $keyName
                DisplayName          = $key.GetValue("DisplayName")
                UninstallString      = $key.GetValue("UninstallString")
                QuietUninstallString = $key.GetValue("QuietUninstallString")
                WindowsInstaller     = $key.GetValue("WindowsInstaller")
            }
        }
    }
}

# uninstall MSI product (0 = ok, 1605 = not installed, 3010 = ok, restart pending)
function Uninstall-Msi {
    param([string]$ProductCode, [string]$Name)
    Write-Host "Starting uninstall: $Name ($ProductCode)"
    $process = Start-Process msiexec.exe -Wait -PassThru -ArgumentList "/x $ProductCode /qn /norestart"
    Write-Host "Uninstall done, exit code: $($process.ExitCode)"
    if ($process.ExitCode -in 0, 1605, 3010) { $script:uninstalledList += $Name }
    else { $script:failedList += "$Name ($($process.ExitCode))" }
}

# uninstallations
try {

    # HP Wolf Security & co. (MSI)
    foreach ($programName in $programNamesToUninstall) {
        Write-Host "Searching for: " $programName
        foreach ($entry in @(Get-UninstallEntries | Where-Object { $_.WindowsInstaller -eq 1 -and $_.DisplayName -like $programName })) {
            Uninstall-Msi -ProductCode $entry.KeyName -Name $entry.DisplayName
        }
    }

    # HP One Agent (QuietUninstallString)
    foreach ($programName in $programNamesToUninstallReg) {
        foreach ($entry in @(Get-UninstallEntries | Where-Object { $_.DisplayName -like "*$programName*" -and $_.QuietUninstallString })) {
            Write-Host "Found in registry: $($entry.DisplayName)"
            Write-Host "Executing QuietUninstallString: $($entry.QuietUninstallString)"
            Start-Process -FilePath "cmd.exe" -ArgumentList "/c $($entry.QuietUninstallString)" -Wait
            Write-Host "Uninstall done."
            $uninstalledList += $entry.DisplayName
        }
    }

    # set HP Services Scan policy (HP: disable HP Services Scan before removing WXP Insights, otherwise it reinstalls WXP)
    foreach ($servicesScanRegPath in $servicesScanRegPaths) {
        $currentValue = (Get-ItemProperty -Path $servicesScanRegPath -Name $servicesScanRegName -ErrorAction SilentlyContinue).$servicesScanRegName
        if ($currentValue -ne $servicesScanRegValue) {
            Write-Host "Setting registry value: $servicesScanRegPath\$servicesScanRegName = $servicesScanRegValue"
            if (-not (Test-Path -Path $servicesScanRegPath)) {
                New-Item -Path $servicesScanRegPath -Force | Out-Null
            }
            New-ItemProperty -Path $servicesScanRegPath -Name $servicesScanRegName -PropertyType DWord -Value $servicesScanRegValue -Force | Out-Null
            Write-Host "Registry value set."
        }
        else {
            Write-Host "Registry value already set: $servicesScanRegPath\$servicesScanRegName = $servicesScanRegValue"
        }
    }

    # WXP Insights: stop tray process, stop and disable services
    Get-Process -Name $wxpProcessName -ErrorAction SilentlyContinue | Stop-Process -Force
    foreach ($serviceName in $wxpServices) {
        if (Get-Service -Name $serviceName -ErrorAction SilentlyContinue) {
            Write-Host "Disabling service: $serviceName"
            Stop-Service -Name $serviceName -Force
            Set-Service -Name $serviceName -StartupType Disabled
        }
    }

    # WXP Insights: uninstall setup.exe first
    foreach ($entry in @(Get-UninstallEntries | Where-Object { $_.KeyName -eq $wxpSetupProductCode -and $_.UninstallString })) {
        if ($entry.UninstallString -match '^\s*"(.+?)"\s*(.*)$') {
            Write-Host "Starting uninstall: $($entry.DisplayName) ($($entry.UninstallString) /silent)"
            Start-Process -FilePath $Matches[1] -ArgumentList "$($Matches[2]) /silent" -Wait
            Write-Host "Uninstall done."
            $uninstalledList += $entry.DisplayName
        }
    }

    # WXP Insights: uninstall remaining MSI products in order Core, Analytics, Dependencies
    Get-Process -Name $wxpProcessName -ErrorAction SilentlyContinue | Stop-Process -Force
    $installer = New-Object -ComObject WindowsInstaller.Installer
    foreach ($upgradeCode in $wxpUpgradeCodes) {
        foreach ($productCode in @($installer.RelatedProducts($upgradeCode))) {
            Uninstall-Msi -ProductCode $productCode -Name "WXP Insights $productCode"
        }
    }

    # WXP Insights: remove leftover folders
    foreach ($folder in $wxpFolders) {
        Remove-Item -Path $folder -Recurse -Force -ErrorAction SilentlyContinue
    }

}
catch {
    # error occured
    $errMsg = $_.Exception.Message
    Write-Host "Error: $errMsg"
    exit 1
}

Write-Host "Uninstalled: $($uninstalledList -join ', ')"
if ($failedList) {
    Write-Host "Failed: $($failedList -join ', ')"
    exit 1
}
exit 0
