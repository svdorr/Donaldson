# Donaldson PC Refresh Master

## Version 11

Use Windows PowerShell 5.1 on an approved domain workstation with RSAT Active Directory, Configuration Manager console and delegated AD, SCCM and WMI read permissions. Versions 8 and 10 remain unchanged.

```powershell
.\PC_Refresh_Master_v11.ps1 -PreflightOnly
.\PC_Refresh_Master_v11.ps1
.\PC_Refresh_Master_v11.ps1 -RequiredOperatorGroup 'YOUR-APPROVED-AD-GROUP'
```

Replace the example group with your actual approved AD security group; supply it for both preflight and normal runs if required. Run under the intended approved account; elevation alone does not switch identities. Keep CoreSoftware.txt and CollectionExclusions.txt beside the script. See [AUTHENTICATION.md](AUTHENTICATION.md) for security model and validation checklist. Do not commit employee reports or credential caches. Test before production use.

## Workstation comparison

Enter the employee username, old computer and new computer. Both devices must exist uniquely in SCCM. The script collects effective and direct device collections and 32/64-bit software inventory for both, plus employee AD groups once. It scans direct collection rules once for both devices. The report lists old-only effective collections, direct collections and non-core software, applying the existing exclusion files to both sides. Collection matching uses collection ID; software matching uses case-insensitive trimmed display name, irrespective of version or publisher. Multiple old versions can appear in the missing software details; the summary counts distinct names. A direct membership missing on the new device may still be effective via another rule. No changes are made to SCCM. Empty software inventory is flagged; check inventory freshness and RBAC visibility before acting. Preflight checks both devices. See [AUTHENTICATION.md](AUTHENTICATION.md) for the unchanged integrated authentication model. Runtime testing in the Donaldson environment remains required.
