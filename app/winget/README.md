# winget

Manifests for listing the Windows app in [winget](https://github.com/microsoft/winget-pkgs) as
`JakeGaylor.MarketLedger`, laid out as winget-pkgs lays them out (`manifests/j/JakeGaylor/MarketLedger/<version>/`).
The installer is the unsigned per-user NSIS build from `release.sh` (`InstallerType: nullsoft`, so
winget passes `/S` for a silent install).

Nothing here is submitted automatically.

## First submission (by hand, from Jake's GitHub account)

First check the version's own URL serves the build the manifest names (the server copied 0.4.3 there
when versioned downloads shipped; the etag is its sha256):

```
curl -sI https://goblin.trading/downloads/app/0.4.3/MarketLedger-Setup.exe | grep -i etag
# etag: "999ab7dbefe1dce32d32060b3a395ad0abe5b5755267ea4c52570711b3aab287"
```

On Windows, with [wingetcreate](https://github.com/microsoft/winget-create) (`winget install wingetcreate`):

```
winget validate --manifest app\winget\manifests\j\JakeGaylor\MarketLedger\0.4.3
winget settings --enable LocalManifestFiles     (once, as admin)
winget install --manifest app\winget\manifests\j\JakeGaylor\MarketLedger\0.4.3
wingetcreate submit --token <GitHub PAT, public_repo scope> app\winget\manifests\j\JakeGaylor\MarketLedger\0.4.3
```

`wingetcreate submit` forks microsoft/winget-pkgs to your account and opens the PR. Or, without
Windows: fork microsoft/winget-pkgs on GitHub, copy the version folder to the same path in the fork,
and open a PR. Microsoft's pipeline then installs it in a VM and scans it; a moderator merges it.

## Each release

`release.sh --publish` writes the new version's manifests to `dist/winget/` (the newest folder here
with the new version and installer hash). Copy that folder in here, commit it, and open the
winget-pkgs PR as above. Where wingetcreate is installed (Windows), it also prepares the update
with `wingetcreate update` (without `--submit`).

The manifests point at the version's own URL, `https://goblin.trading/downloads/app/<version>/MarketLedger-Setup.exe`.
The server keeps every published build there for good (`release_versions`), alongside the latest at
`/downloads/app/MarketLedger-Setup.exe`, so a merged manifest's hash keeps matching. Publishing the
same version again replaces its copy, so submit a version's manifests only once that build is final.
