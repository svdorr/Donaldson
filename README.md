# Donaldson PC Refresh Master

## Version 10

Use Windows PowerShell 5.1 on an approved domain workstation with RSAT Active Directory, Configuration Manager console and delegated AD, SCCM and WMI read permissions. Version 8 remains unchanged.

```powershell
.\PC_Refresh_Master_v10.ps1 -PreflightOnly
.\PC_Refresh_Master_v10.ps1
.\PC_Refresh_Master_v10.ps1 -RequiredOperatorGroup 'YOUR-APPROVED-AD-GROUP'
```

Replace the example group with your actual approved AD security group; supply it for both preflight and normal runs if required. Run under the intended approved account; elevation alone does not switch identities. Keep CoreSoftware.txt and CollectionExclusions.txt beside the script. See [AUTHENTICATION.md](AUTHENTICATION.md) for security model and validation checklist. Do not commit employee reports or credential caches. Test before production use.
