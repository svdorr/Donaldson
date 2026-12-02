# PC Refresh Script Master v10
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
$Global:SCCMDevice = $null
$Global:SCCMResourceID = $null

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
        $Device = Get-CMDevice -Name $ComputerName -Fast
        if (-not $Device) { throw "Device not found or not visible: $ComputerName" }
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

function Get-SCCMDeviceDetails {
    param([string]$ComputerName)

    Initialize-SCCMConnection

    $Device=Get-CMDevice -Name $ComputerName -Fast

    if(-not $Device){
        throw "Computer $ComputerName not found in SCCM."
    }

    $Global:SCCMDevice=$Device
    $Global:SCCMResourceID=$Device.ResourceID

    Write-Log '===== SCCM DEVICE DETAILS ====='
    Write-Log "Computer Name: $ComputerName"
    Write-Log "ResourceID: $($Device.ResourceID)"
    Write-Log "Client Version: $($Device.ClientVersion)"
}

function Get-SCCMCollectionMemberships {

    $CollectionExclusionFile = Join-Path $ScriptFolder 'CollectionExclusions.txt'

    $Patterns = @()

    if(Test-Path $CollectionExclusionFile){
        $Patterns = Get-Content $CollectionExclusionFile | Where-Object {
            -not [string]::IsNullOrWhiteSpace($_) -and
            -not $_.Trim().StartsWith('#')
        }
    }

    $EffectiveCollections = Get-CMResultantCollection -ResourceId $Global:SCCMResourceID | Sort-Object Name

    $EffectiveIncluded=@()
    $EffectiveExcluded=@()

    foreach($Collection in $EffectiveCollections){

        $Exclude=$false
        foreach($Pattern in $Patterns){
            if($Collection.Name -like $Pattern){
                $Exclude=$true
                break
            }
        }

        if($Exclude){
            $EffectiveExcluded += $Collection
        }
        else{
            $EffectiveIncluded += $Collection
        }
    }

    Write-Log '===== SCCM EFFECTIVE COLLECTION MEMBERSHIPS ====='
    $EffectiveIncluded | ForEach-Object { Write-Log "EFFECTIVE: $($_.Name)" }

    $DirectIncluded=@()
    $DirectExcluded=@()

    foreach($Collection in Get-CMDeviceCollection){

        $Rules=Get-CMDeviceCollectionDirectMembershipRule -CollectionId $Collection.CollectionID -ErrorAction Stop

        $IsDirect=$false

        foreach($Rule in $Rules){
            if($Rule.ResourceID -eq $Global:SCCMResourceID){
                $IsDirect=$true
                break
            }
        }

        if(-not $IsDirect){ continue }

        $Exclude=$false

        foreach($Pattern in $Patterns){
            if($Collection.Name -like $Pattern){
                $Exclude=$true
                break
            }
        }

        if($Exclude){
            $DirectExcluded += $Collection
        }
        else{
            $DirectIncluded += $Collection
        }
    }

    Write-Log '===== SCCM DIRECT COLLECTION MEMBERSHIPS ====='
    $DirectIncluded | Sort-Object Name -Unique | ForEach-Object { Write-Log "DIRECT: $($_.Name)" }

    Write-Log '===== SCCM COLLECTION SUMMARY ====='
    Write-Log "Effective Included Count: $($EffectiveIncluded.Count)"
    Write-Log "Effective Excluded Count: $($EffectiveExcluded.Count)"
    Write-Log "Direct Included Count: $($DirectIncluded.Count)"
    Write-Log "Direct Excluded Count: $($DirectExcluded.Count)"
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

function Get-SCCMInstalledSoftware {

    $SiteCode='GCM'
    $SiteServer='gdcpwcmpri01.amer.dci.corp'

    $CoreSoftwareFile=Join-Path $ScriptFolder 'CoreSoftware.txt'

    $Patterns=@()

    if(Test-Path $CoreSoftwareFile){
        $Patterns=Get-Content $CoreSoftwareFile | Where-Object {
            -not [string]::IsNullOrWhiteSpace($_) -and
            -not $_.Trim().StartsWith('#')
        }
    }

    $Software32=Get-WmiObject -Namespace "root\SMS\site_$SiteCode" -ComputerName $SiteServer -Query "SELECT * FROM SMS_G_System_ADD_REMOVE_PROGRAMS WHERE ResourceID='$($Global:SCCMResourceID)'"
    $Software64=Get-WmiObject -Namespace "root\SMS\site_$SiteCode" -ComputerName $SiteServer -Query "SELECT * FROM SMS_G_System_ADD_REMOVE_PROGRAMS_64 WHERE ResourceID='$($Global:SCCMResourceID)'"

    $AllSoftware=@($Software32)+@($Software64) | Where-Object {$_.DisplayName} | Sort-Object DisplayName -Unique

    $Excluded=@()
    $Review=@()

    foreach($App in $AllSoftware){
        $IsCore=$false

        foreach($Pattern in $Patterns){
            if($App.DisplayName -like $Pattern){
                $IsCore=$true
                break
            }
        }

        if($IsCore){ $Excluded += $App }
        else { $Review += $App }
    }

    Write-Log '===== SCCM SOFTWARE SUMMARY ====='
    Write-Log "Total Software Count: $($AllSoftware.Count)"
    Write-Log "Excluded Core Software Count: $($Excluded.Count)"
    Write-Log "Review Software Count: $($Review.Count)"

    Write-Log '===== NON-STANDARD SOFTWARE REQUIRING REVIEW ====='

    foreach($App in ($Review | Sort-Object DisplayName)){
        Write-Log "SOFTWARE: $($App.DisplayName) | VERSION: $($App.Version) | PUBLISHER: $($App.Publisher)"
    }
}

function Main {
    Initialize-ExecutionIdentity
    $RefreshInfo=Get-RefreshInformation
    Test-OperationalAccess -ComputerName $RefreshInfo.OldComputerName -EmployeeUserName $RefreshInfo.EmployeeUserName
    if ($PreflightOnly) {
        Write-Host 'Preflight complete; inventory collection skipped.' -ForegroundColor Green
        return
    }
    Get-SCCMDeviceDetails -ComputerName $RefreshInfo.OldComputerName
    Get-SCCMCollectionMemberships
    Get-EmployeeADGroupMemberships -UserName $RefreshInfo.EmployeeUserName
    Get-SCCMInstalledSoftware
    Write-Log 'Initialization complete.'
    Write-Host 'Initialization complete.' -ForegroundColor Green
}

$OriginalLocation = Get-Location
try { Main }
catch {
    $Failure = $_
    try { Write-Log "FAILED: $($Failure.Exception.Message)" } catch { Write-Warning 'Unable to write failure to refresh log.' }
    throw $Failure
}
finally { Set-Location -LiteralPath $OriginalLocation.Path }
