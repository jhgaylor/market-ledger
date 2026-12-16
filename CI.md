# CI

`.github/workflows/ci.yml` runs on every push and every pull request, with no secrets, as three jobs
in parallel. A push that breaks the app or the addon shows red before anyone can release it. The
whole run is meant to finish in under five minutes.

This repository is the public mirror of `wow-market` (site + addon + app): `app/publish-source.sh`
rsyncs `app/` and `addon/` here at each release and overwrites README.md and LICENSE. Everything CI
needs lives outside those paths (`.github/`, `.luacheckrc`, this file), so it survives every sync.
The site's checks can't run here, because the site isn't here: see "What's not checked here".

## The jobs

### `app (linux + windows)`, ubuntu-latest

The same checks as the "checks" section of `app/release.sh` and `app/build/test.Dockerfile`, in `app/`:

| step | command | catches |
|---|---|---|
| gofmt | `gofmt -l .` must print nothing | unformatted files (release.sh refuses them) |
| vet | `go vet ./...` and `GOOS=windows go vet ./...` | vet findings on the Linux and Windows build tags (`platform_windows.go` uses the registry) |
| test | `go test -race -count=1 ./...` | the tests in `config`, `outcome`, `preview`, `strip`, `sync`, `update`, with the race detector |
| build | `GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath ./...` | the Windows release build, which is cgo-free, minus go-winres's version resource (`*.syso`), which only decorates the exe |

Go comes from `actions/setup-go` with the version in `app/go.mod` and the module cache keyed on
`app/go.sum`.

### `app (mac, cgo)`, macos-latest

The menu bar is `fyne.io/systray`, which on macOS is cgo. With `CGO_ENABLED=0` the package doesn't
even compile (`undefined: nativeLoop`, `registerSystray`, ...), so a cross-build from Linux would vet
nothing of the Mac side. This job does what `release.sh` does on a Mac before it signs:

| step | command |
|---|---|
| vet | `go vet ./...` (darwin tags: `platform_darwin.go`) |
| test | `go test -race -count=1 ./...` (`platform_darwin_test.go` only runs here) |
| build | `CGO_ENABLED=1 GOARCH=arm64 go build -trimpath ./...` and `CGO_ENABLED=1 GOARCH=amd64 CC="clang -arch x86_64" go build -trimpath ./...`, the two halves of the universal binary |

Not covered: signing, notarization, the `.app` bundle, the NSIS installer. Those stay in `release.sh`.

### `addon (luac 5.1 + luacheck)`, ubuntu-latest

`.github/scripts/addon-check.sh`, which works from the TOC out, the way WoW loads an addon:

1. **Every file `addon/MarketLedger/MarketLedger.toc` lists must exist.** A listed-but-missing file
   fails. An unlisted file is never loaded by WoW, so it isn't checked either. One exception:
   `Data\Feed.lua` is written by the companion app at run time (the guild's merged prices) and is
   excluded from this mirror by `publish-source.sh`, so it may be absent; it is checked when present.
2. **`luac5.1 -p` on each listed `.lua` file.** WoW's Lua is 5.1; the script refuses a `luac` that
   isn't, because 5.2+ accepts `goto`, `//` and other syntax that would fail in the game.
3. **`luacheck` on the same files** with the repo root's `.luacheckrc`: `std = "lua51"`, and every
   global the addon reads declared (WoW's API and UI globals, Auctionator, `MARKETLEDGER_FEED`),
   with the few it writes (`MARKETLEDGER_DB`, the slash command) as writable. An undeclared global, a
   typo, an unused or shadowed variable fails. Two defaults are turned off: `max_line_length` (the
   addon wraps lines by eye at 110 to 130 columns) and `unused_args` (handlers take the signature WoW,
   Auctionator or `table.sort` give them). A few named exceptions for current code are listed per
   file at the bottom of `.luacheckrc`, each with its reason; drop a line when the code it names
   changes.

`lua5.1` and `lua-check` come from Ubuntu's signed packages (apt), so nothing is downloaded by hand.

## Running the same checks locally

App (Go 1.26, from `app/go.mod`):

```sh
cd app
test -z "$(gofmt -l .)" || gofmt -l .
go vet ./... && GOOS=windows go vet ./...
go test -race -count=1 ./...
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath ./...
# on a Mac only:
go build -trimpath ./...
```

Or, without Go installed, the container that `release.sh` describes: `docker build -f app/build/test.Dockerfile app`.

Addon:

```sh
# Debian/Ubuntu                      # macOS
sudo apt-get install lua5.1 lua-check      brew install lua@5.1 luacheck
.github/scripts/addon-check.sh
```

`LUAC=` and `LUACHECK=` point the script at other binaries (for instance luarocks' `luacheck`, or
a `luac` built from the Lua 5.1.5 source: it must report `Lua 5.1`). To see only luacheck's view:
`luacheck --config .luacheckrc addon/MarketLedger`.

When the addon starts using a new WoW API, add it to `read_globals` in `.luacheckrc`; luacheck
names the undeclared global and the line.

## What's not checked here

- **The site** (`wow-market/site`): its typecheck and tests. They have to be added in `wow-market`'s
  own workflow (below), as a fourth job beside these three. Issue #3 stays open for that.
- **Mac signing, notarization, the Windows installer**: `release.sh`, on Jake's Mac.
- **`Data/Feed.lua`**: generated; absent from this mirror.

## Porting to Forgejo Actions in `wow-market`

Forgejo Actions runs GitHub-style workflows with small differences. To take this CI into `wow-market`:

1. Copy `.github/workflows/ci.yml` to **`.forgejo/workflows/ci.yml`**, `.github/scripts/addon-check.sh`
   to the same relative path (or `.forgejo/scripts/`, and fix the path in the workflow) and
   `.luacheckrc` to the repo root. In `wow-market`, `addon/MarketLedger/` is the source, so the
   `.luacheckrc` could also live there; keeping it at the root means one config for both repos.
2. **Runner labels.** `runs-on: ubuntu-latest` must match a label of a registered `forgejo-runner`.
   The runner's `config.yml` maps labels to images, for instance
   `ubuntu-latest:docker://node:20-bookworm` (the common default) or
   `ubuntu-latest:docker://ghcr.io/catthehacker/ubuntu:act-22.04` (closer to GitHub's image, with
   `sudo`). Inside the plain `node` image you are root and there is no `sudo`: change the apt step to
   `apt-get update && apt-get install -y lua5.1 lua-check`, or keep `sudo` with the catthehacker image.
3. **Actions.** `actions/checkout@v5` and `actions/setup-go@v6` resolve to Forgejo's mirrors at
   `https://code.forgejo.org/actions/...` by default (the runner's `DEFAULT_ACTIONS_URL`), so the
   `uses:` lines work unchanged. If the mirror lacks a version, pin to one it has (`@v4`, `@v5`).
   `setup-go`'s module cache uses the actions cache API; enable it in the runner config (`cache:
   enabled: true`) or it silently runs without a cache (each run then downloads modules, about 20s).
4. **The Mac job.** There is no hosted macOS runner on Forgejo. Either register Jake's Mac as a
   runner with a `macos` label (`forgejo-runner register`, label `macos:host`) and set
   `runs-on: macos` on the `app-mac` job, or drop that job in `wow-market` and keep relying on
   `release.sh`, which runs the same vet, tests and builds on the Mac before every release.
5. **Dedupe.** The `if: github.event_name == 'push' || ...head.repo.full_name != github.repository`
   lines skip the duplicate `pull_request` run for branches of the same repo. Forgejo exposes the same
   `github.*` context (and `forgejo.*` as an alias), so they work as written.
6. **The site job** (new there): `runs-on: ubuntu-latest`, `actions/setup-node` with the version
   from `site/package.json` or `.nvmrc`, `npm ci`, then the site's typecheck and test scripts, in
   `site/`. Keep it beside the other three so one red check covers all of it.
7. Once the private GitHub repo exists instead, the same file goes back under `.github/workflows/`
   unchanged.
