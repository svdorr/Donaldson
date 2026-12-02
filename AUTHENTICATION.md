# Authentication — version 10

Windows integrated authentication (Option A). The current Windows identity and SID are recorded; anonymous, unauthenticated and SYSTEM identities are rejected. The SID must resolve to an enabled AD user. An optional RequiredOperatorGroup parameter checks enabled token membership. No actual approved group was supplied; without the parameter AD ACLs, SCCM RBAC and WMI permissions enforce access.

The script collects target identifiers, creates a refresh report, then probes target AD, SCCM and both remote WMI inventory classes. Failure stops execution. PreflightOnly skips inventory but creates a report. Normal execution retains v8 device, collection, group and software reporting. Individual collection query errors stop execution; empty results may reflect security filtering. Preflight is not proof of all possible permissions.

No passwords or application tokens are requested, stored or decrypted. Windows manages Kerberos/NTLM and access tokens, password rotation and lockout. The script does not enforce a protocol or MFA; enterprise policies must do that. Old .env files are untouched; remove manually if no longer needed. Protect report files with appropriate NTFS ACLs and retention policies. Git ignore rules do not protect previously tracked files.

Test with approved and denied accounts, configured operator group, unavailable AD/SCCM/WMI, empty inventory and representative devices. Compare output with v8 and verify service audit identity, no new .env, and location restoration. No live infrastructure or PowerShell runtime testing was performed.
