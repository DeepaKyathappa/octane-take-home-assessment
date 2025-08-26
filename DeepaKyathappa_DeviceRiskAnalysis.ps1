<#
.SYNOPSIS
    World-class Device Replacement Report Generator

.DESCRIPTION
    This PowerShell script analyzes OEM, MDM, and EDR exports to identify
    devices requiring replacement or remediation. Criteria include:
        - Warranty expiration (default: 4 years from purchase)
        - Inactive/missing/retired/broken inventory status
        - Missing from MDM
        - Missing from EDR
        - Stale EDR activity (default: > 365 days since last login)

.OUTPUTS
    - devices_risk_report.csv  → Detailed device-level report
    - Console summary          → High-level fleet health snapshot

.NOTES
    Author  : <Deepa Kyathappa>
    Version : 2.0
    Date    : 2024-06-01

.FUTURE IMPROVEMENTS
    - Integrate Dell TechDirect API for live warranty validation
    - Automate quarterly execution (Intune, Task Scheduler, CI/CD pipeline)
    - Export graphical dashboards (Excel/Power BI) for Finance visibility
#>

param (
    [string]$OEMPath = ".\oem.csv",
    [string]$MDMPath = ".\mdm.csv",
    [string]$EDRPath = ".\edr.csv",
    [datetime]$AsOfDate = (Get-Date "2024-06-01"),
    [int]$WarrantyYears = 4,
    [int]$StaleEDR_Days = 365,
    [string[]]$InactiveStatuses = @('missing','retired','broken','inactive','inventory')
)

# --- Logging function with timestamp + readable colors ---
function Log {
    param([string]$Message, [string]$Color = "White")
    Write-Host ("[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $Message) -ForegroundColor $Color
}

function Normalize-Serial($serial) {
    return ($serial -replace '\s','').ToUpper()
}

# --- Load Data ---
Log "Loading CSV files..." Cyan
$oem = Import-Csv $OEMPath
$mdm = Import-Csv $MDMPath
$edr = Import-Csv $EDRPath

# --- Build lookup tables ---
$mdmSerials = @{}
$mdm | ForEach-Object { $serial = Normalize-Serial $_.'Serial number'; if ($serial) { $mdmSerials[$serial] = $true } }

$edrSerials = @{}
$edrLastSeen = @{}
$edr | ForEach-Object {
    $serial = Normalize-Serial $_.'Serial number'
    if ($serial) {
        $edrSerials[$serial] = $true
        try { $edrLastSeen[$serial] = [datetime]$_.'Last login date' } catch { $edrLastSeen[$serial] = $null }
    }
}

# --- Device evaluation ---
$results = @()
foreach ($device in $oem) {
    try {
        $serial      = Normalize-Serial $device.Serial
        $model       = $device.'Device model'
        $status      = ($device.'Inventory status' -replace '\s','').ToLower()
        $purchase    = try { [datetime]$device.'Purchase date' } catch { $null }
        $warrantyExp = $false
        $flags       = @()

        # Warranty check
        if ($purchase) {
            $warrantyEnd = $purchase.AddYears($WarrantyYears)
            if ($AsOfDate -gt $warrantyEnd) {
                $warrantyExp = $true
                $flags += 'Warranty Expired'
            }
        }

        # Inventory inactive/missing
        if ($InactiveStatuses -contains $status) {
            $flags += "Inventory $($device.'Inventory status')"
        }

        # MDM check
        $inMDM = $mdmSerials.ContainsKey($serial)
        if (-not $inMDM) { $flags += 'Not in MDM' }

        # EDR check
        $inEDR = $edrSerials.ContainsKey($serial)
        if (-not $inEDR) { $flags += 'Not in EDR' }

        # EDR stale check
        $lastSeen = $edrLastSeen[$serial]
        if ($inEDR -and $lastSeen) {
            $daysStale = ($AsOfDate - $lastSeen).TotalDays
            if ($daysStale -gt $StaleEDR_Days) { $flags += "EDR Stale ($([int]$daysStale) days)" }
        }

        # Add flagged devices to results
        if ($flags.Count -gt 0) {
            $results += [PSCustomObject]@{
                'Device Name'      = $device.'Device name'
                'Serial'           = $device.Serial
                'Device Model'     = $model
                'Inventory Status' = $device.'Inventory status'
                'Purchase Date'    = $device.'Purchase date'
                'Warranty Expired' = $warrantyExp
                'In MDM'           = $inMDM
                'In EDR'           = $inEDR
                'EDR Last Login'   = if ($lastSeen) { $lastSeen.ToString('yyyy-MM-dd') } else { $null }
                'Flags'            = $flags -join '; '
            }
        }
    } catch {
        Log "Error processing device: $($device.'Device name') → $($_.Exception.Message)" Red
    }
}

# --- Export Report ---
$results | Export-Csv -NoTypeInformation -Path .\devices_risk_report.csv
Log "Detailed device risk report saved to devices_risk_report.csv" Green

# --- Executive-Friendly Summary ---
Log "`n===== Fleet Health Summary =====" Yellow
Write-Host "Total Devices Assessed: $($oem.Count)" -ForegroundColor White
Write-Host "Devices at Risk/Needing Action: $($results.Count)" -ForegroundColor Red

$summary = @{
    'Warranty Expired' = ($results | Where-Object { $_.'Flags' -match 'Warranty Expired' }).Count
    'Inactive/Missing' = ($results | Where-Object { $_.'Flags' -match 'Inventory' }).Count
    'Not in MDM'       = ($results | Where-Object { $_.'Flags' -match 'Not in MDM' }).Count
    'Not in EDR'       = ($results | Where-Object { $_.'Flags' -match 'Not in EDR' }).Count
    'Stale in EDR'     = ($results | Where-Object { $_.'Flags' -match 'Stale' }).Count
}

$summary.GetEnumerator() | Sort-Object Name | ForEach-Object {
    Write-Host ("{0,-20}: {1}" -f $_.Key, $_.Value) -ForegroundColor White
}
Log "=================================" Yellow

# Show sample output (first 10 rows)
Log "`nSample of flagged devices:" Cyan
$results | Select-Object -First 10 | Format-Table | Out-String