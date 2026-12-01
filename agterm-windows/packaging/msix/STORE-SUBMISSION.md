# Microsoft Store submission (agterm-win)

Product **9N0DD68BCXZX** · Publisher **Andriy Gushuley** · Manifest `packaging/msix/AppxManifest.xml`.

## Policy path (Store-compliant)

- **Policy:** 10.6.3 Capabilities  
- **Change:** removed `unvirtualizedResources`; production manifest uses **default** MSIX file/registry virtualization (no `desktop6:*Virtualization` disabled).  
- **Restricted capability in submission:** `runFullTrust` only (text in `store/listing-en-US.md` of the private andriyg76/agterm-win-marketing repository).  
- **Legacy:** `AppxManifest.unvirtualized.xml` and `msix.ps1 -Unvirtualized` are for local/winget parity tests, **not** uploaded to Partner Center.

Resubmit **both** architecture MSIX from `windows-release` without changing identity. Manual smoke: `TESTING-VIRTUALIZED.md`.

## Partner Center fields (copy from `store/listing-en-US.md` in andriyg76/agterm-win-marketing)

| Field | Value |
|-------|--------|
| Privacy policy | https://github.com/andriyg76/agterm-win/blob/windows-port/agterm-windows/PRIVACY.md |
| Website / developer URL | https://github.com/andriyg76/agterm-win |
| Support | Use a **reachable email** in Partner Center |
| Category | Developer tools |
| Min OS | Windows 10 1903 (18362) |

## Ukrainian checklist (Partner Center)

1. Новий submission з MSIX x64 + arm64 з **поточного** `AppxManifest.xml` (без `unvirtualizedResources`).  
2. Restricted capabilities: лише `runFullTrust` — текст з `store/listing-en-US.md` у andriyg76/agterm-win-marketing.  
3. Support **email** у формі.  
4. На другому ПК: WSL + `agtermctl` з `TESTING-VIRTUALIZED.md`.  
5. Очікування: state у `%USERPROFILE%\.local\state\agterm-win`, config у `%USERPROFILE%\.config\agterm` для Store, winget та Inno однаково; старий `%LOCALAPPDATA%\agterm-win` (у Store — перенаправлена копія) переноситься при першому запуску, якщо нові теки порожні.

## Previous reconsideration (archived 2026-11-25)

Earlier denial of `unvirtualizedResources` led to reconsideration text in git history; the product now complies by removing that capability instead of appealing again.