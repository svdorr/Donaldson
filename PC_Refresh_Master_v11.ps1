# PC Refresh Script Master v11
# Windows integrated authentication; no password cache.
# Includes CoreSoftware.txt filtering and CollectionExclusions.txt filtering
# SCCM Site: GCM
# SCCM Server: gdcpwcmpri01.amer.dci.corp

#Requires -Version 5.1
[CmdletBinding()]
param([string]$RequiredOperatorGroup,[switch]$PreflightOnly)

Set-StrictMode -Version Latest
$ScriptFolder = $PSScriptRoot
$SiteCode = 'GCM'
$SiteServer = 'gdcpwcmpri01.amer.dci.corp'
$Global:ExecutionIdentity = $null
$Global:ExecutionSid = $null
$ErrorActionPreference = 'Stop'

$Global:RefreshLogFile = $null


function Write-Log {
    param([Parameter(Mandatory=$true)][string]$Message)
    if ([string]::IsNullOrWhiteSpace($Global:RefreshLogFile)) { return }
    Add-Content -Path $Global:RefreshLogFile -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') - $Message"
}

function Initialize-SCCMConnection {
    $SiteCode='GCM'
    $SiteServer='gdcpwcmpri01.amer.dci.corp'
    Import-Module (Join-Path $env:SMS_ADMIN_UI_PATH '..\ConfigurationManager.psd1') -Force

    if (-not (Get-PSDrive -Name $SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
        New-PSDrive -Name $SiteCode -PSProvider CMSite -Root $SiteServer | Out-Null
    }

    Set-Location "$SiteCode`:"
}

function Initialize-ExecutionIdentity {
    $Identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        if (-not $Identity.IsAuthenticated -or $Identity.IsAnonymous -or $Identity.IsSystem) {
            throw 'Run under an approved domain user account.'
        }
        $Global:ExecutionIdentity = $Identity.Name
        $Global:ExecutionSid = $Identity.User.Value
        Import-Module ActiveDirectory -ErrorAction Stop
        $Operator = Get-ADUser -Identity $Global:ExecutionSid -Properties Enabled
        if (-not $Operator.Enabled) { throw 'Execution account is disabled.' }
        if ($RequiredOperatorGroup) {
            $Group = Get-ADGroup -Identity $RequiredOperatorGroup
            $Principal = New-Object System.Security.Principal.WindowsPrincipal($Identity)
            if (-not $Principal.IsInRole($Group.SID)) {
                throw "Execution account is not in required security group: $RequiredOperatorGroup"
            }
        } else {
            Write-Warning 'No optional operator group configured; AD, SCCM and WMI permissions enforce access.'
        }
        Write-Host "Execution identity: $Global:ExecutionIdentity"
    }
    finally { $Identity.Dispose() }
}

function Test-OperationalAccess {
    param([string]$ComputerName,[string]$EmployeeUserName)
    try {
        $null = Get-ADUser -Identity $EmployeeUserName -Properties MemberOf,DistinguishedName
        Initialize-SCCMConnection
        $Device = Resolve-SCCMDevice -ComputerName $ComputerName
        $null = Get-CMDeviceCollection | Select-Object -First 1
        $null = Get-CMResultantCollection -ResourceId $Device.ResourceID
        foreach ($Class in @('SMS_G_System_ADD_REMOVE_PROGRAMS','SMS_G_System_ADD_REMOVE_PROGRAMS_64')) {
            $null = Get-WmiObject -Namespace "root\SMS\site_$SiteCode" -ComputerName $SiteServer -Query "SELECT ResourceID FROM $Class WHERE ResourceID='$($Device.ResourceID)'"
        }
        Write-Log "AD, SCCM and WMI preflight passed for $Global:ExecutionIdentity."
    }
    catch { throw "Access preflight failed for $Global:ExecutionIdentity : $($_.Exception.Message)" }
}

function Get-RefreshInformation {

    $EmployeeUserName=(Read-Host 'Enter Employee Username').Trim()
    if ($EmployeeUserName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { throw 'Enter a valid employee sAMAccountName.' }
    $OldComputerName=(Read-Host 'Enter Old Computer Name').Trim()
    $NewComputerName=(Read-Host 'Enter New Computer Name').Trim()
    if (-not $OldComputerName -or -not $NewComputerName) { throw 'Computer names are required.' }
    if ($OldComputerName -ieq $NewComputerName) { throw 'Old and new computers must be different.' }

    $LogFile=Join-Path $ScriptFolder ("$EmployeeUserName-$(Get-Date -Format 'MMddyyyy-HHmmss').txt")

@"
Employee Username : $EmployeeUserName
Old Computer Name : $OldComputerName
New Computer Name : $NewComputerName
Created           : $(Get-Date)
Execution Identity: $Global:ExecutionIdentity
Execution SID     : $Global:ExecutionSid

==================== PC REFRESH LOG ====================
"@ | Set-Content $LogFile

    $Global:RefreshLogFile=$LogFile

    [pscustomobject]@{
        EmployeeUserName=$EmployeeUserName
        OldComputerName=$OldComputerName
        NewComputerName=$NewComputerName
    }
}

function Resolve-SCCMDevice {
    param([string]$ComputerName)
    $Matches = @(Get-CMDevice -Name $ComputerName -Fast | Where-Object { $_.Name -ieq $ComputerName })
    if ($Matches.Count -ne 1) {
        throw "Expected one SCCM device named '$ComputerName'; found $($Matches.Count). Check visibility or duplicate records."
    }
    return $Matches[0]
}

function Get-FilterPatterns {
    param([string]$FileName)
    $Path = Join-Path $ScriptFolder $FileName
    if (Test-Path -LiteralPath $Path) {
        Get-Content -LiteralPath $Path | ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith('#') }
    } else {
        Write-Warning "Filter file missing: $Path. No exclusions applied."
        Write-Log "WARNING: Filter file missing: $Path. No exclusions applied."
    }
}

function Test-ExcludedName {
    param([string]$Name,[string[]]$Patterns)
    foreach ($Pattern in $Patterns) {
        if ($Name -like $Pattern) { return $true }
    }
    return $false
}

function Get-CollectionSnapshot {
    param([object]$Device,[object[]]$Collections,[hashtable]$DirectByResource,[string[]]$Patterns)
    $ResourceID = [int]$Device.ResourceID
    $Effective = @(Get-CMResultantCollection -ResourceId $ResourceID | Sort-Object CollectionID -Unique)
    $Direct = @($DirectByResource[$ResourceID] | Sort-Object CollectionID -Unique)
    $EffectiveIncluded = @($Effective | Where-Object { -not (Test-ExcludedName -Name $_.Name -Patterns $Patterns) })
    $DirectIncluded = @($Direct | Where-Object { -not (Test-ExcludedName -Name $_.Name -Patterns $Patterns) })
    [pscustomobject]@{
        Effective = $EffectiveIncluded
        Direct = $DirectIncluded
        EffectiveExcluded = $Effective.Count - $EffectiveIncluded.Count
        DirectExcluded = $Direct.Count - $DirectIncluded.Count
    }
}

function Get-DirectMembershipIndex {
    param([object[]]$Collections,[int[]]$ResourceIDs)
    $Index = @{}
    foreach ($ID in $ResourceIDs) { $Index[$ID] = New-Object 'System.Collections.Generic.List[object]' }
    foreach ($Collection in $Collections) {
        $Rules = @(Get-CMDeviceCollectionDirectMembershipRule -CollectionId $Collection.CollectionID -ErrorAction Stop)
        foreach ($Rule in $Rules) {
            $ID = [int]$Rule.ResourceID
            if ($Index.ContainsKey($ID)) { $Index[$ID].Add($Collection) }
        }
    }
    return $Index
}

function Get-EmployeeADGroupMemberships {
    param([string]$UserName)

    Import-Module ActiveDirectory

    $User=Get-ADUser -Identity $UserName -Properties MemberOf,DistinguishedName

    $Direct=@(foreach($DN in $User.MemberOf){ Get-ADGroup $DN })
    $EscapedDN = $User.DistinguishedName.Replace('\','\5c').Replace('*','\2a').Replace('(','\28').Replace(')','\29').Replace([string][char]0,'\00')
    $Effective=Get-ADGroup -LDAPFilter "(member:1.2.840.113556.1.4.1941:=$EscapedDN)"
    $Nested=$Effective | Where-Object {$_.Name -notin $(@($Direct | ForEach-Object { $_.Name }))}

    Write-Log '===== ACTIVE DIRECTORY DIRECT GROUP MEMBERSHIPS ====='
    $Direct | Sort-Object Name -Unique | ForEach-Object { Write-Log "DIRECT: $($_.Name)" }

    Write-Log '===== ACTIVE DIRECTORY NESTED GROUP MEMBERSHIPS ====='
    $Nested | Sort-Object Name -Unique | ForEach-Object { Write-Log "NESTED: $($_.Name)" }
}

function Get-SoftwareSnapshot {
    param([int]$ResourceID,[string[]]$Patterns)
    $Software32 = @(Get-WmiObject -Namespace "root\SMS\site_$SiteCode" -ComputerName $SiteServer -Query "SELECT * FROM SMS_G_System_ADD_REMOVE_PROGRAMS WHERE ResourceID='$ResourceID'")
    $Software64 = @(Get-WmiObject -Namespace "root\SMS\site_$SiteCode" -ComputerName $SiteServer -Query "SELECT * FROM SMS_G_System_ADD_REMOVE_PROGRAMS_64 WHERE ResourceID='$ResourceID'")
    $All = @($Software32 + $Software64 | Where-Object { -not [string]::IsNullOrWhiteSpace($_.DisplayName) } |
        Sort-Object DisplayName,Version,Publisher -Unique)
    $Review = @($All | Where-Object { -not (Test-ExcludedName -Name $_.DisplayName -Patterns $Patterns) })
    [pscustomobject]@{ All = $All; Review = $Review; Excluded = $All.Count - $Review.Count }
}

function Write-DeviceSnapshot {
    param([string]$Label,[object]$Device,[object]$Memberships,[object]$Software)
    Write-Log "===== $Label WORKSTATION: $($Device.Name) ====="
    Write-Log "ResourceID: $($Device.ResourceID)"
    Write-Log "Client Version: $($Device.ClientVersion)"
    Write-Log "===== $Label SCCM EFFECTIVE COLLECTION MEMBERSHIPS ====="
    foreach ($Item in @($Memberships.Effective | Sort-Object Name)) { Write-Log "EFFECTIVE: $($Item.Name) | ID: $($Item.CollectionID)" }
    Write-Log "===== $Label SCCM DIRECT COLLECTION MEMBERSHIPS ====="
    foreach ($Item in @($Memberships.Direct | Sort-Object Name)) { Write-Log "DIRECT: $($Item.Name) | ID: $($Item.CollectionID)" }
    Write-Log "Effective Included Count: $($Memberships.Effective.Count)"
    Write-Log "Effective Excluded Count: $($Memberships.EffectiveExcluded)"
    Write-Log "Direct Included Count: $($Memberships.Direct.Count)"
    Write-Log "Direct Excluded Count: $($Memberships.DirectExcluded)"
    Write-Log "===== $Label SCCM SOFTWARE SUMMARY ====="
    Write-Log "Total Software Count: $($Software.All.Count)"
    Write-Log "Excluded Core Software Count: $($Software.Excluded)"
    Write-Log "Review Software Count: $($Software.Review.Count)"
    Write-Log "===== $Label NON-STANDARD SOFTWARE REQUIRING REVIEW ====="
    foreach ($App in $Software.Review) { Write-Log "SOFTWARE: $($App.DisplayName) | VERSION: $($App.Version) | PUBLISHER: $($App.Publisher)" }
    if ($Software.All.Count -eq 0) {
        Write-Warning "$Label workstation has no SCCM software inventory rows. Check inventory freshness before interpreting missing items."
        Write-Log "WARNING: $Label workstation has no SCCM software inventory rows."
    }
}

function Get-MissingCollections {
    param([object[]]$Old,[object[]]$New)
    $NewIDs = @($New | ForEach-Object { $_.CollectionID })
    $Old | Where-Object { $_.CollectionID -notin $NewIDs } | Sort-Object Name
}

function Get-MissingSoftware {
    param([object[]]$Old,[object[]]$New)
    $NewNames = @($New | ForEach-Object { $_.DisplayName.Trim() })
    $Old | Where-Object { $_.DisplayName.Trim() -notin $NewNames } | Sort-Object DisplayName,Version,Publisher
}

function Write-Comparison {
    param([object]$OldDevice,[object]$NewDevice,[object]$OldMemberships,[object]$NewMemberships,[object]$OldSoftware,[object]$NewSoftware)
    $MissingEffective = @(Get-MissingCollections -Old $OldMemberships.Effective -New $NewMemberships.Effective)
    $MissingDirect = @(Get-MissingCollections -Old $OldMemberships.Direct -New $NewMemberships.Direct)
    $MissingSoftware = @(Get-MissingSoftware -Old $OldSoftware.Review -New $NewSoftware.Review)
    $MissingSoftwareNames = @($MissingSoftware | ForEach-Object { $_.DisplayName.Trim() } | Sort-Object -Unique)
    Write-Log "===== COMPARISON: $($OldDevice.Name) -> $($NewDevice.Name) ====="
    Write-Log 'Old-only items after existing collection and core software exclusions.'
    Write-Log '===== MISSING EFFECTIVE SCCM COLLECTIONS ====='
    if ($MissingEffective.Count -eq 0) { Write-Log 'None' }
    foreach ($Item in $MissingEffective) { Write-Log "MISSING EFFECTIVE: $($Item.Name) | ID: $($Item.CollectionID)" }
    Write-Log '===== MISSING DIRECT SCCM COLLECTIONS ====='
    if ($MissingDirect.Count -eq 0) { Write-Log 'None' }
    foreach ($Item in $MissingDirect) { Write-Log "MISSING DIRECT: $($Item.Name) | ID: $($Item.CollectionID)" }
    Write-Log '===== MISSING INSTALLED SOFTWARE ====='
    if ($MissingSoftware.Count -eq 0) { Write-Log 'None' }
    foreach ($App in $MissingSoftware) { Write-Log "MISSING SOFTWARE: $($App.DisplayName) | OLD VERSION: $($App.Version) | PUBLISHER: $($App.Publisher)" }
    Write-Log '===== COMPARISON SUMMARY ====='
    Write-Log "Effective collections: old=$($OldMemberships.Effective.Count) new=$($NewMemberships.Effective.Count) missing=$($MissingEffective.Count)"
    Write-Log "Direct collections: old=$($OldMemberships.Direct.Count) new=$($NewMemberships.Direct.Count) missing=$($MissingDirect.Count)"
    Write-Log "Non-core software entries: old=$($OldSoftware.Review.Count) new=$($NewSoftware.Review.Count)"
    Write-Log "Missing distinct software names: $($MissingSoftwareNames.Count)"
    Write-Log 'Software comparison uses case-insensitive trimmed display names; version differences alone are not missing.'
    Write-Log 'Review inventory freshness and collection evaluation before remediation. Direct and effective lists may overlap.'
    Write-Host "Missing effective collections: $($MissingEffective.Count)" -ForegroundColor Yellow
    Write-Host "Missing direct collections: $($MissingDirect.Count)" -ForegroundColor Yellow
    Write-Host "Missing software names: $($MissingSoftwareNames.Count)" -ForegroundColor Yellow
    Write-Host "Report: $Global:RefreshLogFile"
}

function Main {
    Initialize-ExecutionIdentity
    $RefreshInfo = Get-RefreshInformation
    Test-OperationalAccess -ComputerName $RefreshInfo.OldComputerName -EmployeeUserName $RefreshInfo.EmployeeUserName
    Test-OperationalAccess -ComputerName $RefreshInfo.NewComputerName -EmployeeUserName $RefreshInfo.EmployeeUserName
    $OldDevice = Resolve-SCCMDevice -ComputerName $RefreshInfo.OldComputerName
    $NewDevice = Resolve-SCCMDevice -ComputerName $RefreshInfo.NewComputerName
    if ($OldDevice.ResourceID -eq $NewDevice.ResourceID) { throw 'Both names resolve to the same SCCM resource.' }
    if ($PreflightOnly) {
        Write-Host 'Preflight complete for both workstations; inventory collection skipped.' -ForegroundColor Green
        return
    }
    $CollectionPatterns = @(Get-FilterPatterns -FileName 'CollectionExclusions.txt')
    $SoftwarePatterns = @(Get-FilterPatterns -FileName 'CoreSoftware.txt')
    $Collections = @(Get-CMDeviceCollection)
    if ($Collections.Count -eq 0) { throw 'No SCCM device collections visible; cannot reliably compare membership.' }
    $DirectIndex = Get-DirectMembershipIndex -Collections $Collections -ResourceIDs @([int]$OldDevice.ResourceID,[int]$NewDevice.ResourceID)
    $OldMemberships = Get-CollectionSnapshot -Device $OldDevice -Collections $Collections -DirectByResource $DirectIndex -Patterns $CollectionPatterns
    $NewMemberships = Get-CollectionSnapshot -Device $NewDevice -Collections $Collections -DirectByResource $DirectIndex -Patterns $CollectionPatterns
    $OldSoftware = Get-SoftwareSnapshot -ResourceID $OldDevice.ResourceID -Patterns $SoftwarePatterns
    $NewSoftware = Get-SoftwareSnapshot -ResourceID $NewDevice.ResourceID -Patterns $SoftwarePatterns
    Write-DeviceSnapshot -Label 'OLD' -Device $OldDevice -Memberships $OldMemberships -Software $OldSoftware
    Write-DeviceSnapshot -Label 'NEW' -Device $NewDevice -Memberships $NewMemberships -Software $NewSoftware
    Get-EmployeeADGroupMemberships -UserName $RefreshInfo.EmployeeUserName
    Write-Comparison -OldDevice $OldDevice -NewDevice $NewDevice -OldMemberships $OldMemberships -NewMemberships $NewMemberships -OldSoftware $OldSoftware -NewSoftware $NewSoftware
    Write-Log 'Comparison complete.'
    Write-Host 'Comparison complete.' -ForegroundColor Green
}

$OriginalLocation = Get-Location
try { Main }
catch {
    $Failure = $_
    try { Write-Log "FAILED: $($Failure.Exception.Message)" } catch { Write-Warning 'Unable to write failure to refresh log.' }
    throw $Failure
}
finally { Set-Location -LiteralPath $OriginalLocation.Path }
