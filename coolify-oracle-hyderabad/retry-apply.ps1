$terraformCmd = Get-Command terraform -ErrorAction SilentlyContinue
if ($terraformCmd) {
    $terraformExe = $terraformCmd.Source
} else {
    $terraformExe = "C:\Soft\Terraform\terraform_1.17.1_windows_amd64\terraform.exe"
}
$attempt = 1

# Prevent Windows from going to sleep while this script is running
try {
    Add-Type -TypeDefinition @"
    using System;
    using System.Runtime.InteropServices;
    public class KeepAwake {
        [DllImport("kernel32.dll", CharSet = CharSet.Auto, SetLastError = true)]
        public static extern uint SetThreadExecutionState(uint esFlags);
        public const uint ES_CONTINUOUS = 0x80000000;
        public const uint ES_SYSTEM_REQUIRED = 0x00000001;
    }
"@ -ErrorAction SilentlyContinue
    [KeepAwake]::SetThreadExecutionState([KeepAwake]::ES_CONTINUOUS -bor [KeepAwake]::ES_SYSTEM_REQUIRED) | Out-Null
    Write-Host "[OK] Windows sleep prevention active (system will stay awake while retrying)." -ForegroundColor Green
} catch {
    Write-Warning "Could not register sleep prevention. Please ensure your Windows Sleep settings are set to 'Never'."
}

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " Starting OCI Capacity Retry Loop for Coolify Server" -ForegroundColor Cyan
Write-Host " Target: 2 OCPUs, 12 GB RAM, 200 GB Storage (Hyderabad)" -ForegroundColor Cyan
Write-Host " Press Ctrl+C at any time to stop." -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

while ($true) {
    $time = Get-Date -Format 'HH:mm:ss'
    Write-Host "`n[$time] Attempt #$attempt : Requesting instance from OCI..." -ForegroundColor Cyan

    # Using -lock=false avoids local Windows file-locking conflicts with editors/antivirus
    & $terraformExe apply -auto-approve -lock=false
    
    if ($LASTEXITCODE -eq 0) {
        Write-Host "`n==========================================================" -ForegroundColor Green
        Write-Host " SUCCESS! Coolify instance provisioned successfully!" -ForegroundColor Green
        Write-Host "==========================================================" -ForegroundColor Green
        [console]::beep(1000, 1000)
        [console]::beep(1500, 1000)
        break
    }

    Write-Host "Attempt #$attempt failed. Waiting 60 seconds before retrying..." -ForegroundColor Yellow
    Start-Sleep -Seconds 60
    $attempt++
}
