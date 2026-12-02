# PC Refresh Script Master v8
# Includes CoreSoftware.txt filtering and CollectionExclusions.txt filtering
# SCCM Site: GCM
# SCCM Server: gdcpwcmpri01.amer.dci.corp

Set-StrictMode -Version Latest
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

function New-CredentialFile {
    param([string]$EnvFile)

    $ShortUserName=(Read-Host 'Enter your Donaldson username').Trim()
    $UserName="$ShortUserName@donaldson.com"
    $SecurePassword=Read-Host "Enter password for $UserName" -AsSecureString
    $EncryptedPassword=$SecurePassword | ConvertFrom-SecureString

@"
UserName=$UserName
Password=$EncryptedPassword
"@ | Set-Content $EnvFile
}

function Get-StoredCredential {
    $ScriptFolder=Split-Path -Path $PSCommandPath -Parent
    if([string]::IsNullOrWhiteSpace($ScriptFolder)){ $ScriptFolder=(Get-Location).Path }

    $EnvFile=Join-Path $ScriptFolder '.env'

    if(-not(Test-Path $EnvFile)){
        New-CredentialFile -EnvFile $EnvFile
    }

    $Data=@{}

    foreach($Line in Get-Content $EnvFile){
        if([string]::IsNullOrWhiteSpace($Line)){ continue }
        $Key,$Value = $Line -split '=',2
        $Data[$Key] = $Value
    }

    $SecurePassword = $Data['Password'] | ConvertTo-SecureString

    New-Object System.Management.Automation.PSCredential(
        $Data['UserName'],
        $SecurePassword
    )
}

function Test-ADCredential {
    param([pscredential]$Credential)

    try {
        $Entry = New-Object System.DirectoryServices.DirectoryEntry('', $Credential.UserName, $Credential.GetNetworkCredential().Password)
        $null = $Entry.NativeObject
        $true
    }
    catch {
        $false
    }
}

function Get-ValidatedCredential {
    $ScriptFolder=Split-Path -Path $PSCommandPath -Parent
    if([string]::IsNullOrWhiteSpace($ScriptFolder)){ $ScriptFolder=(Get-Location).Path }

    $EnvFile=Join-Path $ScriptFolder '.env'

    $Credential=Get-StoredCredential

    while(-not(Test-ADCredential $Credential)){
        Write-Host 'Credentials failed validation. Re-enter credentials.' -ForegroundColor Yellow
        New-CredentialFile -EnvFile $EnvFile
        $Credential=Get-StoredCredential
    }

    $Credential
}

function Get-RefreshInformation {
    $ScriptFolder=Split-Path -Path $PSCommandPath -Parent
    if([string]::IsNullOrWhiteSpace($ScriptFolder)){ $ScriptFolder=(Get-Location).Path }

    $EmployeeUserName=(Read-Host 'Enter Employee Username').Trim()
    $OldComputerName=(Read-Host 'Enter Old Computer Name').Trim()
    $NewComputerName=(Read-Host 'Enter New Computer Name').Trim()

    $LogFile=Join-Path $ScriptFolder ("$EmployeeUserName-$(Get-Date -Format 'MMddyyyy-HHmmss').txt")

@"
Employee Username : $EmployeeUserName
Old Computer Name : $OldComputerName
New Computer Name : $NewComputerName
Created           : $(Get-Date)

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

    $ScriptFolder = Split-Path -Path $PSCommandPath -Parent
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

        $Rules=Get-CMDeviceCollectionDirectMembershipRule -CollectionId $Collection.CollectionID -ErrorAction SilentlyContinue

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

    $Direct=foreach($DN in $User.MemberOf){ Get-ADGroup $DN }
    $Effective=Get-ADGroup -LDAPFilter "(member:1.2.840.113556.1.4.1941:=$($User.DistinguishedName))"
    $Nested=$Effective | Where-Object {$_.Name -notin $Direct.Name}

    Write-Log '===== ACTIVE DIRECTORY DIRECT GROUP MEMBERSHIPS ====='
    $Direct | Sort-Object Name -Unique | ForEach-Object { Write-Log "DIRECT: $($_.Name)" }

    Write-Log '===== ACTIVE DIRECTORY NESTED GROUP MEMBERSHIPS ====='
    $Nested | Sort-Object Name -Unique | ForEach-Object { Write-Log "NESTED: $($_.Name)" }
}

function Get-SCCMInstalledSoftware {

    $SiteCode='GCM'
    $SiteServer='gdcpwcmpri01.amer.dci.corp'

    $ScriptFolder=Split-Path -Path $PSCommandPath -Parent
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
    $Credential=Get-ValidatedCredential
    $RefreshInfo=Get-RefreshInformation
    Get-SCCMDeviceDetails -ComputerName $RefreshInfo.OldComputerName
    Get-SCCMCollectionMemberships
    Get-EmployeeADGroupMemberships -UserName $RefreshInfo.EmployeeUserName
    Get-SCCMInstalledSoftware
    Write-Log 'Initialization complete.'
    Write-Host 'Initialization complete.' -ForegroundColor Green
}

Main
