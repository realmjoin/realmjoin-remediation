#=============================================================================================================================
#
# Script Name:         Detect.ps1
# Description:         Detect if unwanted HP applications are installed.
# Changelog:           2025-04-16: Release.
#                      2025-04-17: Fix.
#                      2025-04-22: Improved detection method.
#                      2025-01-27: Fixed output, added HP One Agent and Registry check.
#                      2026-11-10: Added WXP Insights / HP Touchpoint Analytics
#                      2026-11-10: Added registry key to disable HP Services Scan
#                      2026-12-04: Registry (64 + 32 bit) instead of Win32_Product, WXP Insights detection as in HP script.
# References:          HP WXPInsights-Uninstall-Script.ps1 v1.0.0.3
# Notes:               ...
#
#=============================================================================================================================

# define Variables
$programNamesToUninstall = @("HP Wolf Security", "HP Wolf Security - Console", "HP Security Update Service", "HP Client Security Manager", "HP Sure Click", "HP Sure Click Security Browser", "HP Sure Sense", "HP Sure Sense Installer", "HP Sure Run Module", "HP JumpStart", "HP Wolf Security Application Support for Sure Sense", "HP Wolf Security Application Support for Windows", "HP Wolf Security Application Support for Chrome*", "HP One Agent")
$programNamesToUninstallReg = @("HP One Agent")

# WXP Insights (from HP WXPInsights-Uninstall-Script.ps1)
$wxpSetupProductCode = "{24CB35EB-F445-4061-8C3A-67D5631996C5}"
$wxpUpgradeCodes = @("{0874E0A0-E65C-4A28-9B61-BD5AE08BAABA}", "{E5FB98E0-0784-44F0-8CEC-95CD4690C43F}", "{7438585D-75B1-47BD-A7D1-546984C7AB89}")  # Core, Analytics, Dependencies
$wxpServices = @("hpsvcsscan", "hptpsmarthealthservice")

$servicesScanRegPaths = @("HKLM:\SOFTWARE\Policies\HP\HP Services Scan", "HKLM:\SOFTWARE\Policies\HP")  # HP documents both paths
$servicesScanRegName = "ServicesScanControl"
$servicesScanRegValue = 1

$uninstallList = @()
$registryFixRequired = $false

# read all uninstall entries (64 and 32 bit registry)
$registryEntries = foreach ($view in "Registry64", "Registry32") {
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

# check if MSI program exists
foreach ($programName in $programNamesToUninstall) {
    Write-Host "Searching for: " $programName
    foreach ($entry in ($registryEntries | Where-Object { $_.WindowsInstaller -eq 1 -and $_.DisplayName -like $programName })) {
        Write-Host "Found: $($entry.DisplayName) (ID: $($entry.KeyName))"
        $uninstallList += $entry.DisplayName
    }
}

# check if program with QuietUninstallString exists
foreach ($programName in $programNamesToUninstallReg) {
    foreach ($entry in ($registryEntries | Where-Object { $_.DisplayName -like "*$programName*" -and $_.QuietUninstallString })) {
        Write-Host "Found in registry: $($entry.DisplayName)"
        $uninstallList += $entry.DisplayName
    }
}

# check WXP Insights setup
foreach ($entry in ($registryEntries | Where-Object { $_.KeyName -eq $wxpSetupProductCode })) {
    Write-Host "Found WXP Insights setup: $($entry.DisplayName)"
    $uninstallList += $entry.DisplayName
}

# check WXP Insights MSI products
$installer = New-Object -ComObject WindowsInstaller.Installer
foreach ($upgradeCode in $wxpUpgradeCodes) {
    foreach ($productCode in $installer.RelatedProducts($upgradeCode)) {
        Write-Host "Found WXP Insights MSI: $productCode (UpgradeCode: $upgradeCode)"
        $uninstallList += $productCode
    }
}

# check WXP Insights services
foreach ($serviceName in $wxpServices) {
    $service = Get-Service -Name $serviceName -ErrorAction SilentlyContinue
    if ($service -and $service.StartType -ne "Disabled") {
        Write-Host "Service not disabled: $serviceName"
        $uninstallList += "Service $serviceName"
    }
}

# check HP Services Scan policy
foreach ($servicesScanRegPath in $servicesScanRegPaths) {
    $currentValue = (Get-ItemProperty -Path $servicesScanRegPath -Name $servicesScanRegName -ErrorAction SilentlyContinue).$servicesScanRegName
    if ($currentValue -ne $servicesScanRegValue) {
        Write-Host "Registry value missing or wrong: $servicesScanRegPath\$servicesScanRegName (current: $currentValue, expected: $servicesScanRegValue)"
        $registryFixRequired = $true
    }
}

if ($uninstallList -or $registryFixRequired) {
    $messages = @()
    if ($uninstallList) {
        $messages += "Uninstall required: $($uninstallList -join ', ')"
    }
    if ($registryFixRequired) {
        $messages += "Registry fix required: $servicesScanRegName"
    }
    Write-Host ($messages -join " | ")
    exit 1
}
else {
    # no problem detected
    Write-Host "No program found. Registry value correct."
    exit 0
}
