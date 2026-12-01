# open-design image pipeline (FranP-code fork)

Publishes `ghcr.io/franp-code/open-design` for every stable upstream OpenDesign release
(`nexu-io/open-design`, tags `open-design-vX.Y.Z`), with the fork's folder-picker patch on top.

This branch (`image`, the fork's default branch) holds **only** the pipeline. The other branches
(`main`, `devbox-*`, `server-folder-browser`) are mirrors of upstream code and their upstream
workflows must never run here.

| path | what |
| --- | --- |
| `.github/workflows/image.yml` | the only workflow: schedule (daily 05:17 UTC) + `workflow_dispatch` |
| `scripts/prepare-tree.sh` | reuse or create the patched branch `devbox-<ver>` |
| `scripts/resolve-conflicts.py` | "keep both sides" conflict resolver (copy of the devbox nightly's) |
| `docker/Dockerfile` | fork layer on top of upstream's `deploy/Dockerfile` |
| `docker/entrypoint.sh` | installs/refreshes Claude Code on the data volume, then starts the daemon |
| `scripts/smoke.sh`, `smoke/` | pre-push smoke test |

## How a release flows

1. Resolve the newest non-prerelease, non-draft upstream release (or the `tag` input).
2. `ghcr.io/franp-code/open-design:<version>` already exists and `force` is off: finish as a no-op.
3. `prepare-tree.sh`: reuse `devbox-<version>` from the fork, or create it from the upstream tag by
   cherry-picking the patch commits of the newest existing `devbox-*` branch (the commits not in its
   base tag). Conflicts that are "keep both sides" are resolved by `resolve-conflicts.py`, anything
   else fails the run. A new branch is pushed to the fork over SSH.
4. Build upstream's `deploy/Dockerfile` (linux/amd64, native), then `docker/Dockerfile` on top.
5. `scripts/smoke.sh` against the built image. Failure means nothing is pushed.
6. Push `:<version>`, then `:latest` (same digest; only when the release is the newest stable).

`:latest` therefore only ever moves to a release that passed the smoke test.

## Image contents

- Upstream's daemon + web (node:24-alpine, user `open-design`, data in `/app/.od`, port 7456).
- opencode (`opencode-ai`, MIT), HyperFrames (`hyperframes`, Apache-2.0), Chromium, ffmpeg/ffprobe:
  latest npm versions at build time.
- **No Claude Code** (proprietary). `docker/entrypoint.sh` installs `@anthropic-ai/claude-code` from npm into
  `$OD_DATA_DIR/claude-code` (on the volume, on `PATH`) at first start and refreshes it on every start.
  If npm is unreachable the existing copy is used; the daemon always starts.
  Knobs: `OD_CLAUDE_CODE_AUTOINSTALL=0`, `OD_CLAUDE_CODE_VERSION`, `OD_CLAUDE_CODE_INSTALL_TIMEOUT`.
- Heap `--max-old-space-size=2048` (override with `NODE_OPTIONS`).
- Video env defaults: `OD_HYPERFRAMES_BIN`, `HYPERFRAMES_BROWSER_PATH`, `HYPERFRAMES_NO_TELEMETRY`,
  `DO_NOT_TRACK`, `HYPERFRAMES_NO_UPDATE_CHECK`, `HYPERFRAMES_SKIP_SKILLS`.
- No secrets. Set `OD_API_TOKEN` (required with `OD_BIND_HOST=0.0.0.0`) and LLM endpoints/keys at run time.

## Why we build from source and not `ghcr.io/nexu-io/od`

Upstream's image has no agent CLIs/browser, lacks the fork patch, and its 0.27.2 publish failed:
the multi-arch build died in `pnpm store prune` (`EFAULT: bad address in system call argument`) after
~17 minutes under emulation. We build amd64 natively, so that path does not hit it.

## Branch push (deploy key)

`GITHUB_TOKEN` cannot push commits that touch `.github/workflows/` (upstream tags do), so the run
pushes new `devbox-*` branches with a repository **deploy key with write access**, stored as the Actions
secret `DEPLOY_KEY` (public half under Settings → Deploy keys, "od-image-ci"). To rotate: create a new
ed25519 key, add it as a deploy key, `gh secret set DEPLOY_KEY < key`, delete the old deploy key.

## Keepalive

GitHub disables scheduled workflows after 60 days without repository activity. Every run (a) calls the
"enable workflow" API for itself and (b) when the last push is older than 30 days pushes an empty commit to
the `keepalive` branch (force-updated), which counts as activity.

## Upstream workflows

None may run here. The default branch is `image`, and the upstream workflow files on other branches are
disabled through the API (`gh api repos/FranP-code/open-design/actions/workflows`). Check with
`gh run list -R FranP-code/open-design`.

## Manual run

```
gh workflow run image.yml -R FranP-code/open-design -f tag=open-design-v0.27.2 -f force=true
gh workflow run image.yml -R FranP-code/open-design -f tag=open-design-v0.27.1 \
   -f push_image=false -f patch_branch=cipatch-test-0.27.1     # dry run of the cherry-pick path
```
