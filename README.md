# release-tools

Shared release workflows and scripts for Alboria's launchers. Each launcher repository (the Azura
launcher today, more products later) calls them with its own names: product, runtime repository,
archive names, download prefix and secrets.

They do three things:

1. **Build and publish a kit**: the player kit of a game runtime (a private runtime repository),
   built on each platform from any ref and published to the download host with its version file
   and a tag in the runtime repository.
2. **Publish a launcher to a channel**: a launcher the caller built goes to the `release` channel
   (every player) or the `testing` channel (invited testers).
3. **Pin a kit** (also to promote a test build): an already published kit goes into a launcher's
   `kit.toml` after each archive is checked against its SHA-256, without building anything.

This repository is public on purpose: the workflows run in the callers' public repositories, whose
runners cost no Actions minutes, and everything they print is public. So the kit build's output
never reaches the logs (compiler messages quote the runtime's source; only its error lines are
printed when it fails), no secret is ever printed, and nothing here names more than the
repositories, buckets and addresses the launchers already publish.

## Versions and channels

| Version | What it is | Channel |
| --- | --- | --- |
| `x.y.z` | A release, and the first kit of that release | `release` |
| `x.y.z-N` (N from 2) | A later kit attempt of the release `x.y.z` | (kits only) |
| `x.y.z-test.N` (N from 1) | A test build of the coming release `x.y.z` (a launcher), or a kit built for test builds | `testing` |

`x.y.z-test.N` sorts above the previous release and below `x.y.z`, so a tester's launcher moves on
to `x.y.z` by itself once it is released.

A test launcher's number and its kit's are counted apart. The launcher's N is one more than the
highest test build of `x.y.z` published in the channel (next-test-version.yml), so every test build
gets a new one. Its kit is built only when the runtime has moved: a test build whose runtime
revision already has a kit reuses that kit (publish-kit.yml, `reused: true`), whatever its version.
So launcher `0.7.5-test.3` may bundle kit `0.7.5-test.2`; kit.toml always says which. A test build's notes are the CHANGELOG section of
`x.y.z` (the changelog has no section per test build).

Paths on the download host (`downloads_url`, the bucket `r2_bucket`), with Azura's names:

| What | Release | Testing |
| --- | --- | --- |
| Manifest | `<manifest_prefix>/latest.json` (`launcher-updates/latest.json`) | `<manifest_prefix>/testing/latest.json` |
| Launcher files | `<files_prefix><version>/` (`launcher-v0.7.5/`) | the same (`launcher-v0.7.5-test.2/`) |
| Fixed-name installers | `<installers_prefix>/` (`latest/`) | none |
| Kits | `<kits_prefix>/<revision>/<archive_prefix>-<platform>.tar.gz` | the same |
| Kit version files | `<kits_prefix>/versions/<kit version>.toml` | the same |

Nothing published is ever replaced: not a kit archive, not a version file, not a tag. A kit is
named by its revision, so one runtime commit has one kit whatever the channel.

Each product keeps its own folder on the download host, so two products' versions never meet
(`kits/versions/0.1.0.toml` of one would otherwise be the other's). Azura keeps the paths it had
before this repository (`kits`, `launcher-updates`, `launcher-v`); every later product passes its own
folder as the prefixes, such as `ghost/kits`, `ghost/launcher-updates` and `ghost/launcher-v`.

## Calling a workflow

Every workflow is a reusable workflow (`workflow_call`). Call it at the full commit of one of this
repository's releases (`v1.2.0`...), with the release in a comment, and pass the same commit as
`tools_ref`, so the scripts the workflow runs are the ones of that same commit. Never call it at a
tag or a branch: they can move, and the workflows get the caller's secrets. A change here then
reaches a product only when its launcher repository moves to the new commit, never in the middle of
a release. `gh api repos/Alboria-Studio/release-tools/commits/v1.2.0 -q .sha` prints a release's
commit. A release that changes or removes an input or an output raises the major version.

`scripts/check-action-pins.sh` checks all this in a launcher repository (its own actions too): copy
it there and run it in its tests.

```yaml
jobs:
  kit:
    uses: Alboria-Studio/release-tools/.github/workflows/publish-kit.yml@<commit> # v1.2.0
    with:
      tools_ref: <commit>
      # ...
```

Every workflow asks for `contents: read` only; pushes and tags use the tokens the caller passes.
Secrets are passed one by one (not `secrets: inherit`), so each workflow gets only what it needs.

## Workflows

### publish-kit.yml: build and publish a kit

Resolves `ref` of the runtime repository to one commit, checks whether that commit already has a
kit, picks the kit version, builds the kit on each platform (the runtime's own kit build,
with `KIT_VERSION` set), uploads each archive, checks them all (revision and version inside each
`kit/kit.json`), publishes the version file and tags the runtime's commit
`<tag_prefix><kit version>`.

The kit version is `kit_version` when given (it must be of that `kind` and release and not taken
yet), otherwise the first one not taken: `kind: release` gives `x.y.z`, `x.y.z-2`, `x.y.z-3`...;
`kind: test` gives `x.y.z-test.1`, `x.y.z-test.2`... A version is taken once its version file is
published or its tag exists.

When the commit already has a published kit:

- `kind: test` builds nothing and reuses it: the outputs are that kit's version (whatever its kind,
  such as `0.7.5-test.2` or `0.7.5`) with `reused: true`. A test build that changes only the
  launcher, and a run done again after its kit was published, both work this way. With
  `kit_version` given, it must be that kit's version.
- `kind: release` fails, as it always has. A release kit is the one a release's pull request is
  checked with, and its version names that release's attempt: when the commit already has a kit
  (a test build's, say), that kit is promoted with pin-kit.yml instead, which is the same kit under
  the version it was published with.

With `keep_symbols: true`, each platform's `<kit_output_dir>/<platform>/symbols`, what the
studio needs to read the crash reports of that kit's players, is kept in the runtime repository,
which must be private: as `<archive_prefix>-symbols-<revision>-<platform>.tar.gz` in the draft release
`<tag_prefix>symbols-<kit version>` (`kit-symbols-0.7.5`, `kit-symbols-0.7.5-test.2`). It goes up
before the platform's kit, and the job fails when it cannot be kept, so no kit is published without
it. A draft is seen only by who can write to the repository, makes no tag and is never the latest
release; leave it as a draft. The symbols never become a run's artifact nor reach the download host.
Nothing deletes the drafts: that is done by hand, when nobody plays the kit any more. With
`publish: false` no symbols are kept. A reused kit keeps the draft it was published with, and has
none if it was published without `keep_symbols`. Without `keep_symbols`, a kit whose build left a
`symbols` folder is not published, as its symbols would be lost.

A kit published in part (some platforms' archives, or the archives without their version file)
fails either way: it is finished or fixed by hand.

| Input | Default | What |
| --- | --- | --- |
| `runtime_repository` | (required) | The runtime repository, such as `Alboria-Studio/Azura` |
| `ref` | `main` | The runtime's branch, tag or commit to build |
| `launcher_version` | (required) | The release the kit is for, `x.y.z` (also for a test kit) |
| `kind` | `release` | `release` or `test` |
| `kit_version` | empty | An exact kit version to publish instead of the first free one |
| `archive_prefix` | (required) | Archives are `<archive_prefix>-<platform>.tar.gz` (Azura: `azura-kit`) |
| `publish` | `true` | `false` builds, checks and packs the kits and drops them: no upload, no version file and no tag |
| `platforms` | `["mac-arm64", "linux-amd64", "win-amd64"]` | JSON array of the platforms to build |
| `kit_build_command` | `scripts/build-kit.sh` | The kit build, run in bash from the runtime's root |
| `kit_output_dir` | `runtime/out/kit` | Where the build leaves `<platform>/kit`, from the runtime's root |
| `kit_extra_files` | `LICENSE THIRD_PARTY_NOTICES.md` | Files of the runtime's root copied into each kit |
| `keep_symbols` | `false` | `true` keeps each kit's symbols in a draft release of the runtime repository (its kit build must leave them) |
| `linux_toolchain_image` | empty | The public image the `linux-amd64` kit builds in (required with that platform) |
| `sdk_repository` | `rexglue/rexglue-sdk` | The SDK's source (tag `v<sdk_version>`) and prebuilt releases |
| `sdk_version` | (required) | The SDK version, such as `0.10.0` |
| `mac_runner` | `macos-latest` | The `mac-arm64` runner (pass `${{ vars.MAC_RUNNER \|\| 'macos-latest' }}`) |
| `downloads_url` | `https://updates.alboria.org` | The download host |
| `kits_prefix` | `kits` | The kits' folder on the download host |
| `tag_prefix` | `kit-` | The runtime's kit tags |
| `r2_bucket` | (required) | The bucket behind the download host |
| `r2_endpoint` | (required) | The bucket's S3-compatible endpoint (not a secret) |
| `tools_ref` | `main` | This repository's ref whose scripts run |

| Secret | What |
| --- | --- |
| `RUNTIME_TOKEN` | Fine-grained token, Contents: read and write on the runtime repository (clone, tag, symbols) |
| `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` | R2 API token with Object Read & Write on the bucket only |

| Output | What |
| --- | --- |
| `kit_version` | The kit version published |
| `revision` | The kit's revision (the commit's first 7 characters) |
| `commit` | The runtime commit the kit was built from |
| `reused` | `true` when a test kit was reused instead of built (`kit_version` is the reused kit's), `false` otherwise |

The runtime's kit build must write `<kit_output_dir>/<platform>/kit/kit.json` with `revision` (the
commit's first 7 characters, ending in `-modified` for a modified checkout, which is never
published) and `version` (from `KIT_VERSION`). The SDK steps follow rexglue's layout:
`sdk/rexglue-<version>-src` and `sdk/rexglue-<version>-<platform>` in the runtime's checkout.

### pin-kit.yml: pin a published kit (and promote a test build)

Downloads `<kits_prefix>/versions/<kit_version>.toml`, checks that it is for that version and lists
every platform of `platforms`, checks every archive it lists against its SHA-256, writes its lines
into `kit_toml` (keeping the file's comment header) on `branch`, commits
`Pin the player kit <kit version> (<revision>)` and pushes with `PUSH_TOKEN` (a push with the run's
own token would not start the release pull request's checks). Nothing is built. Pinning
`0.7.5-test.2` on `release-0.7.5` promotes that test kit; the launcher keeps its version.

A promotion can name the tested launcher instead of its kit: with `launcher_build: 0.7.5-test.3`,
the kit is the one in `<files_prefix>0.7.5-test.3/kit.toml`, the record publish-launcher.yml
published beside that launcher (`kit_toml`). It fails when that file is missing (a launcher
published without it: give `kit_version` instead), or when its revision or hashes differ from the
kit's version file. The recorded kit may be of an earlier release: a test build that reused kit
`0.7.4` because the runtime did not move is promoted with `0.7.4`, the kit that was tested. With
`kit_version`, the default branch comes from the kit version's own release. Exactly one of `kit_version` and `launcher_build` is given.

| Input | Default | What |
| --- | --- | --- |
| `kit_version` | empty | The kit to pin: `x.y.z`, `x.y.z-N` or `x.y.z-test.N` |
| `launcher_build` | empty | Or a published launcher (`x.y.z` or `x.y.z-test.N`) whose recorded kit to pin |
| `files_prefix` | `launcher-v` | A launcher version's folder, for `launcher_build` |
| `branch` | `release-<x.y.z of the kit version or launcher build>` | The launcher branch to push to |
| `kit_toml` | `kit.toml` | The file to write |
| `archive_prefix` | (required) | As in publish-kit |
| `platforms` | the three platforms | JSON array of the platforms the kit must have |
| `downloads_url`, `kits_prefix`, `tools_ref` | as above | |

Secret `PUSH_TOKEN`: fine-grained token, Contents: read and write on the launcher repository.
Outputs: `kit_version` (the kit pinned, also with `launcher_build`), `revision`, `branch`,
`changed` (`false` when `kit.toml` already pinned that kit). The commit and the run's summary add
`of launcher <launcher_build>` when the launcher was named.

### next-test-version.yml: the next test build's version

Outputs `version` (`x.y.z-test.N`) and `number` (N) for the coming release `launcher_version`: one
more than the highest N of `x.y.z` that the testing manifest names or whose folder
`<files_prefix>x.y.z-test.N/` has files in the bucket (a publish that stopped before its manifest
still counts), so an N is never used twice. It fails when `x.y.z` is already released (the release
manifest names it, or `<files_prefix>x.y.z/` has files). Kit versions play no part.

| Input | Default | What |
| --- | --- | --- |
| `launcher_version` | (required) | The coming release, `x.y.z` |
| `manifest_prefix` | (required) | The product's manifest folder (Azura: `launcher-updates`) |
| `files_prefix` | `launcher-v` | A version's folder is `<files_prefix><version>` |
| `downloads_url`, `r2_bucket`, `r2_endpoint`, `tools_ref` | as above | |

Secrets `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` (the folders are listed in the bucket: the
download host cannot list them; reading is enough). Two test builds of one product must not run
at once (a concurrency group in the caller), or both would pick the same N.

### find-kit.yml: a release's latest published kit

Outputs the last kit version of `kind` (`release` or `test`) for `launcher_version` whose version
file is published (`kit_version`, empty when none) and `published` (`true`/`false`). Inputs
`launcher_version`, `kind`, `downloads_url`, `kits_prefix`, `tools_ref`. No secrets.

### channel-status.yml: is a launcher version published on its channel

Outputs `status` (`released` when the channel's manifest has `version`, `new` otherwise) and
`channel`. A new version without its CHANGELOG notes fails, before anything is built for it; a
download host that cannot be read fails too, never passing for a new version. Inputs `version`,
`manifest_prefix` (required), `changelog` (`CHANGELOG.md`), `ref` (the launcher ref whose CHANGELOG
is read; empty for the run's), `downloads_url`, `tools_ref`. No secrets.

### publish-launcher.yml: publish a built launcher to its channel

Downloads the caller's artifacts (`artifact_pattern`, merged into `dist/`), and publishes
`dist/<version>/` to the channel of `version`: every file but `*.json` and `*.sig` under
`<files_prefix><version>/`, on the release channel the installers (`*.dmg`, `*.AppImage`,
`*-setup.exe`) again under `<installers_prefix>/` without the version in their names, then the
manifest, merged from the platforms' `latest-<platform>.json` entries with the version, its notes
and its date. Publishing the same version again adds the platforms of that run, keeping the ones
already published and the first date.

With `kit_toml` or `kit_toml_artifact`, the launcher's kit record goes up with its files, before
the manifest: it says
which kit each published launcher carries, and pin-kit.yml's `launcher_build` reads it. It must
name a kit version. It is never replaced: publishing the version again with the same file leaves
it, and with a different one fails before anything is uploaded.

The record's artifact is downloaded into a folder of the publish job's own, never into `dist/`.
Its name must not match `artifact_pattern` (with the default `launcher-*`, name it such as
`kit-toml`): the workflow fails before downloading anything when it does, since the launchers'
download would merge it into `dist/` too. Giving both `kit_toml` and `kit_toml_artifact` fails as
well, and so does an artifact that holds anything but the one file `kit.toml`.

| Input | Default | What |
| --- | --- | --- |
| `version` | (required) | `x.y.z` (release channel) or `x.y.z-test.N` (testing channel) |
| `manifest_prefix` | (required) | The product's manifest folder (Azura: `launcher-updates`) |
| `files_prefix` | `launcher-v` | A version's folder is `<files_prefix><version>` |
| `installers_prefix` | `latest` | The release channel's fixed-name installers; empty for none |
| `changelog` | `CHANGELOG.md` | The CHANGELOG with the notes |
| `kit_toml` | empty | The kit.toml the launcher was built with, as a path in the caller's checkout (release builds), published as `<files_prefix><version>/kit.toml`; empty for none |
| `kit_toml_artifact` | empty | Or the name of an artifact of the caller's run holding exactly one file, `kit.toml` (builds whose kit.toml is not committed); at most one of the two |
| `artifact_pattern` | `launcher-*` | The artifacts holding each platform's `<version>/` folder |
| `legacy_releases_repo` | empty | Release channel only: a GitHub repository whose release also gets the manifest (Azura: `Alboria-Studio/azura-releases`) |
| `legacy_release_tag` | empty | That release's tag (Azura: `launcher-updates`) |
| `downloads_url`, `r2_bucket`, `r2_endpoint`, `tools_ref` | as above | |

Secrets: `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`; `RELEASES_TOKEN` only with
`legacy_releases_repo` (a fine-grained token that can write that repository's releases). Outputs:
`channel`, `manifest_url`.

Each platform's artifact holds `<version>/` with its downloads and update archives, each update
archive's `.sig`, and `latest-<updater platform>.json`:

```json
{ "darwin-aarch64": { "signature": "<the .sig's contents>", "url": "<downloads_url>/<files_prefix><version>/<archive>" } }
```

### publish-handover.yml: publish a launcher's hand-over signal

The signal a macOS launcher reads to offer the move to the Alboria app (alboria-notes,
`alboria-app/azura-handover.md`, section 2): `<manifest_prefix>/handover.json` with its signature
`handover.json.sig` beside it. The caller gives the JSON whole (`signal`). The run checks it against
the contract (`format` 1; an open `app` names a 10-character `team_id` and an `installer`; no
`sera` object and no unknown field) and, when it opens the hand-over, downloads the installer and
checks its size and SHA-256. The installer's address and every redirect on the way must stay on
`downloads_url`. The SHA-256 the run computed goes in the run's summary, also when it does not
match. The checked file is then signed with the updater's key (`tauri signer sign`, at the
caller's `tauri_cli_version`) and kept as the run's artifact `handover-signal`. Without `dry_run`,
the signature goes up first, then the signal. `{"format":1}` closes the hand-over.

`dry_run` is on by default. The job runs only on the self-hosted runner labelled `azura-mac` (the
studio's Mac, registered for that one job by Azura-Launcher's `scripts/mac-runner.sh <run URL>`,
run as soon as the run starts), never on a hosted machine.

| Input | Default | What |
| --- | --- | --- |
| `signal` | (required) | The signal's JSON, whole |
| `dry_run` | `true` | Check and sign only; upload nothing |
| `manifest_prefix` | (required) | The product's manifest folder (Azura: `launcher-updates`) |
| `tauri_cli_version` | (required) | The `@tauri-apps/cli` whose signer signs |
| `downloads_url`, `r2_bucket`, `r2_endpoint`, `tools_ref` | as above | |

Secrets: `TAURI_SIGNING_PRIVATE_KEY` and `TAURI_SIGNING_PRIVATE_KEY_PASSWORD` (the updater's key);
`R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY` for the upload. Output: `sha256`.

## Example: Azura

The kit for a release, then its pin (what Azura's Pin kit does by hand on `release-<version>`):

```yaml
jobs:
  publish:
    uses: Alboria-Studio/release-tools/.github/workflows/publish-kit.yml@<commit> # v1.2.0
    with:
      tools_ref: <commit>
      runtime_repository: Alboria-Studio/Azura
      launcher_version: ${{ needs.request.outputs.version }}
      archive_prefix: azura-kit
      linux_toolchain_image: ghcr.io/alboria-studio/azura-toolchain@sha256:<digest> # jammy-2
      sdk_version: 0.10.0
      mac_runner: ${{ vars.MAC_RUNNER || 'macos-latest' }}
      r2_bucket: azura-updates
      r2_endpoint: https://<account>.r2.cloudflarestorage.com
    secrets:
      RUNTIME_TOKEN: ${{ secrets.AZURA_RELEASE_TOKEN }}
      R2_ACCESS_KEY_ID: ${{ secrets.R2_ACCESS_KEY_ID }}
      R2_SECRET_ACCESS_KEY: ${{ secrets.R2_SECRET_ACCESS_KEY }}

  pin:
    needs: publish
    uses: Alboria-Studio/release-tools/.github/workflows/pin-kit.yml@<commit> # v1.2.0
    with:
      tools_ref: <commit>
      kit_version: ${{ needs.publish.outputs.kit_version }}
      archive_prefix: azura-kit
    secrets:
      PUSH_TOKEN: ${{ secrets.AZURA_RELEASE_TOKEN }}
```

A test build: next-test-version.yml gives the launcher's version, and the same `publish-kit.yml`
call with `kind: test` and `ref: release-0.7.5` gives its kit (built, or reused when the runtime's
release branch has not moved) to pin into the test build's kit.toml:

```yaml
jobs:
  version:
    uses: Alboria-Studio/release-tools/.github/workflows/next-test-version.yml@<commit> # v1.2.0
    with:
      tools_ref: <commit>
      launcher_version: 0.7.5
      manifest_prefix: launcher-updates
      r2_bucket: azura-updates
      r2_endpoint: https://<account>.r2.cloudflarestorage.com
    secrets:
      R2_ACCESS_KEY_ID: ${{ secrets.R2_ACCESS_KEY_ID }}
      R2_SECRET_ACCESS_KEY: ${{ secrets.R2_SECRET_ACCESS_KEY }}

  kit:
    uses: Alboria-Studio/release-tools/.github/workflows/publish-kit.yml@<commit> # v1.2.0
    with:
      kind: test
      ref: release-0.7.5
      launcher_version: 0.7.5
      # ...as for a release kit
```

The launchers (`needs.version.outputs.version`, with the kit `needs.kit.outputs.kit_version`) are
then published with:

```yaml
  publish:
    needs: [version, launcher]
    if: ${{ !cancelled() && needs.version.outputs.publish == 'true' }}
    uses: Alboria-Studio/release-tools/.github/workflows/publish-launcher.yml@<commit> # v1.2.0
    with:
      tools_ref: <commit>
      version: ${{ needs.version.outputs.version }}
      manifest_prefix: launcher-updates
      # Release channel only: the copy launchers older than 0.6.9 read.
      legacy_releases_repo: ${{ needs.version.outputs.channel == 'release' && 'Alboria-Studio/azura-releases' || '' }}
      legacy_release_tag: ${{ needs.version.outputs.channel == 'release' && 'launcher-updates' || '' }}
      r2_bucket: azura-updates
      r2_endpoint: https://<account>.r2.cloudflarestorage.com
    secrets:
      R2_ACCESS_KEY_ID: ${{ secrets.R2_ACCESS_KEY_ID }}
      R2_SECRET_ACCESS_KEY: ${{ secrets.R2_SECRET_ACCESS_KEY }}
      RELEASES_TOKEN: ${{ secrets.RELEASES_TOKEN }}
```

## Scripts

The workflows run these from a checkout of this repository; they also run by hand. Each one's
header says its usage and environment.

| Script | What |
| --- | --- |
| `scripts/lib.sh` | Sourced by the others: version forms, channel paths, CHANGELOG notes, download host reads, R2 uploads with retries |
| `scripts/kit-version.sh` | `pick` the next kit version, find the `latest` published one, the kit `published` for a revision, name a kit version's `release` |
| `scripts/next-test-version.sh` | The next test build's version from the channel's manifest and the bucket's folders |
| `scripts/upload-kit.sh` | Upload one kit archive, never over a published one |
| `scripts/kit-symbols.sh` | Keep a kit's symbols in a draft release of the private runtime repository |
| `scripts/kit-version-file.sh` | Check every published archive of a kit and write its version file |
| `scripts/pin-kit.sh` | Check a published kit against its hashes and write it into a kit.toml |
| `scripts/publish-launcher.sh` | `status` of a launcher version on its channel, and `publish` a built launcher to it |
| `scripts/check-action-pins.sh` | Check that every action and image a repository's workflows use is pinned to a commit or digest |
| `scripts/publish-handover.sh` | `check` a hand-over signal and its installer, and `upload` it with its signature |

## Tests

```sh
tests/run.sh
shellcheck scripts/*.sh tests/*.sh
actionlint
```

The tests need bash (3.2 or later), curl, python3, node and tar, and nothing else: the download
host is a local HTTP server, and the AWS CLI (uploads and folder listings) and gh are stand-ins (`tests/helpers.sh`). The Tests
workflow runs them on Linux and macOS on every push to main, with shellcheck
and actionlint, and those of `scripts/kit-symbols.sh` on Windows too.

### Updating the pinned actions

Every action and image the workflows use is pinned to a full commit (or digest), with its version
in a comment: a tag can be moved to other code, a commit cannot. `tests/run.sh` fails on one that is
not (`scripts/check-action-pins.sh`). To move one to a newer release:

```bash
gh api repos/actions/checkout/releases/latest -q .tag_name              # the newest release
gh api repos/actions/checkout/commits/v7.0.1 -q .sha                    # its commit
gh api repos/actions/checkout/compare/main...<commit> -q .status        # identical or behind
scripts/check-action-pins.sh
```

Read what changed first (the repository's releases and the comparison between the two commits); a
release only a few days old can wait, since a stolen one is usually found in that time. The third
command compares with the action's default branch: `identical` or `behind` means the commit is part
of it, while anything else may be a commit of somebody's fork, which GitHub also serves under the
original's name.

actionlint is an image, pinned by the digest that `docker buildx imagetools inspect
rhysd/actionlint:<version>` prints. The callers get the new pins when they move to the commit of
this repository's next release.

## License

MIT (`LICENSE`).
