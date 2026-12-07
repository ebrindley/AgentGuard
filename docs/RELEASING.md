# Releasing the native app

The `Release app` workflow (`.github/workflows/release-app.yml`) adds the signed
and notarized app to a GitHub release. It does not build or publish the
`agent-guard-<version>.tar.gz`, its `.sha256` or `install.sh`; those come from
`scripts/release.sh` as described in [DEVELOPMENT.md](DEVELOPMENT.md#building-a-release).

For tag `v<V>` it attaches three assets:

- `Agent-Guard-<V>.dmg`, a signed, notarized and stapled disk image holding
  `Agent Guard.app` and a link to `/Applications` to drag it onto. Opened from
  anywhere else, the app moves itself into `/Applications`, or `~/Applications`
  when the account cannot write `/Applications` (see [APP.md](APP.md)).
- `Agent-Guard-<V>.zip`, a `ditto` archive of the signed, notarized and stapled app.
- `Agent-Guard-<V>.zip.sha256`, its checksum in `shasum -a 256` format.

## What the workflow does

1. `verify` resolves the tag to a commit and fails unless all of these hold:
   the commit is in the history of `main`; the `Full validation` workflow has a
   successful run on exactly that commit with `main` as its branch (a push or a
   dispatch); for a release event, the commit is the one the event names; and the
   release exists and has none of the three app assets yet. When a Full
   validation run on that commit is still in progress, `verify` waits for it, for
   up to 95 minutes, so the release can be created as soon as the commit lands.
   It reads each run's state from the run itself, because GitHub's run list can
   show a finished run as in progress for many minutes. Full validation skips
   pushes that change only Markdown or `backlog/`; for a release commit like that,
   run `Full validation` by dispatch on `main` while `main` is at that commit.
2. `build` checks out that commit and runs `scripts/build-app.zsh` with the
   version and `APPLE_TEAM_ID`. It holds no secrets and uploads the unsigned app.
3. `sign` runs in the protected `release` environment, so it waits for the
   owner's approval. It imports the certificate into a temporary keychain, signs
   every nested executable and then the app with the hardened runtime and
   `profiles/opencode/assets/AgentGuard.entitlements`, checks that the Team ID
   matches `APPLE_TEAM_ID`, notarizes, staples, builds the zip and the disk image,
   and notarizes and staples the image. The keychain and the key files are
   removed at the end even when a step fails. This job runs only commands written
   in the workflow file, not repository scripts.
4. `publish` is the only job with write access. It looks the tag up again and stops
   if it no longer points at the verified commit, stops if the release already
   has any of the three assets, uploads them, and fails if any is missing
   afterwards. It never overwrites an asset.
5. `promote` turns a stable release (`v` and numbers only) that is a prerelease
   into the latest release. It leaves any other release as it is, and fails
   instead of making a version older than the current latest release the latest.

The workflow runs when a release is published, or by dispatch with a tag.

## One-time setup

Apple's steps assume a paid Apple Developer Program membership. Several of them
need the Account Holder, which is the owner for an individual membership.

### 1. Developer ID Application certificate

Apple: [Create Developer ID certificates](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/)
and [Create a certificate signing request](https://developer.apple.com/help/account/certificates/create-a-certificate-signing-request).

1. In Keychain Access, choose Keychain Access > Certificate Assistant > Request a
   Certificate from a Certificate Authority. Enter your email address and a name
   for the key, leave CA Email Address empty, choose Saved to disk, and save the
   `.certSigningRequest` file. This also creates the private key in your login
   keychain.
2. At developer.apple.com, open Certificates, Identifiers & Profiles >
   Certificates, add one, choose Developer ID, then Developer ID Application,
   and upload the request file. Apple requires the Account Holder role for this.
3. Download the `.cer` file and double-click it. The certificate appears under
   My Certificates in Keychain Access, paired with its private key.

To use OpenSSL instead of Keychain Access, make the key and request with
`openssl req -new -newkey rsa:2048 -nodes -keyout developer-id.key -out developer-id.certSigningRequest`,
convert the downloaded certificate with `openssl x509 -inform DER`, and bundle it
with `openssl pkcs12 -export`. If `security import` rejects a file made by
OpenSSL 3, add `-legacy` to the export.

### 2. Export the certificate as .p12

1. In Keychain Access, under My Certificates, select the certificate named
   "Developer ID Application: ..." so that its private key comes with it.
2. Choose File > Export Items, pick the Personal Information Exchange (.p12)
   format, and set a password. Use a new random one.
3. Note the Team ID in parentheses in the certificate name. It is ten
   characters of capitals and digits.

### 3. App Store Connect API key for notarization

Apple: [App Store Connect API](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api)
and [Customizing the notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

`notarytool` signs in with an API key (`--key`, `--key-id`, `--issuer`). Team keys
need the issuer ID; the workflow requires it.

1. For an individual membership, the Account Holder first requests API access
   under Users and Access > Integrations in App Store Connect.
2. Under Integrations > App Store Connect API > Team Keys, generate a key with
   the Developer role. The key's name is only a label.
3. Copy the Issuer ID shown above the key list and the Key ID from its row.
4. Download the `AuthKey_<KEY_ID>.p8` file. Apple lets you download it once. If
   you lose it, revoke the key and make a new one.

### 4. The `release` environment

GitHub: [Managing environments for deployment](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments).

1. In the repository, open Settings > Environments > New environment, and name
   it `release`.
2. Turn on Required reviewers and add the owner. Leave Prevent self-review off:
   the owner is the only maintainer and starts the runs, so with it on nobody
   could approve them.
3. Under Deployment branches and tags, choose Selected branches and tags, add a
   rule with ref type Tag and the pattern `v*`. The `sign` job can then run only
   from a `v*` tag, which is where a release run starts.

The tag rule matches a name, not a commit, so on its own it would let a `v*` tag
on any branch reach the secrets. The `verify` job closes that: it requires the
tagged commit to be in the history of `main`, which lands through pull requests
that must pass the fast gate, and to have passed `Full validation` there. The
workflow file that runs for a tag comes from the tagged commit, so it is also
code that went through `main`. The remaining gap is a tag on a commit outside
`main` whose workflow file drops `verify`; it still stops at the owner's approval
of the `sign` job, so before approving, check that the run's commit is the one
you released.

### 5. Secrets and variable

Add these as environment secrets of `release`, so that only the `sign` job can
read them after approval. With the GitHub CLI, pipe the value in so it stays out
of your shell history:

```sh
base64 -i developer-id.p12 | gh secret set DEVELOPER_ID_P12_BASE64 --env release
base64 -i AuthKey_<KEY_ID>.p8 | gh secret set NOTARY_KEY_P8_BASE64 --env release
gh secret set DEVELOPER_ID_P12_PASSWORD --env release
gh secret set NOTARY_KEY_ID --env release
gh secret set NOTARY_ISSUER_ID --env release
```

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | The .p12 file, base64 encoded |
| `DEVELOPER_ID_P12_PASSWORD` | The .p12 password |
| `NOTARY_KEY_P8_BASE64` | The `AuthKey_<KEY_ID>.p8` file, base64 encoded |
| `NOTARY_KEY_ID` | The Key ID |
| `NOTARY_ISSUER_ID` | The Issuer ID |

Add the Team ID as a repository variable, not a secret, because the `build` job
also reads it and it is public in every signed app:

```sh
gh variable set APPLE_TEAM_ID --body <TEAM_ID>
```

Delete the .p12 and .p8 files and any clipboard copy afterwards, or keep them in
a password manager. Apple does not show the .p8 again.

## Running and retrying

Create the release as a prerelease, with the three assets from
`scripts/release.sh`:

```sh
gh release create v<V> dist/agent-guard-<V>.tar.gz dist/agent-guard-<V>.tar.gz.sha256 dist/install.sh \
  --prerelease --target <commit> --title <V> --notes-file <notes>
```

GitHub's `releases/latest`, which the app, `agent-guard update` and the Terminal
install command all follow, skips prereleases. Users are therefore offered the
release only once `promote` has run, after the app is attached. A release
created as a full release becomes the latest at once, before its app exists.

Publishing the release starts the workflow. It can be published while Full
validation is still running on the commit; `verify` waits for the result. Approve
the `sign` job in the run's page when GitHub asks. Notarization usually takes minutes but can take longer; the
job waits up to an hour for each submission.

To run it for an existing tag, dispatch it from that tag, so the run's ref is a
tag the `release` environment accepts:

```sh
gh workflow run release-app.yml --ref v<V> -f tag=v<V>
```

or use Actions > Release app > Run workflow in the web page, choose the tag in
the ref picker and enter it again in the `tag` field. GitHub documents manual runs
at [Manually running a workflow](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow).

To retry a run that failed, use Re-run failed jobs on that run. A rerun after a
failed `promote` runs only `promote`. The workflow never
overwrites a release asset, so a rerun of `publish` after a partial upload stops
at the assets already there. To republish on purpose, delete the three app assets
from the release first, in the release page or with
`gh release delete-asset v<V> <asset name>`, then rerun. A dispatch from the tag uses the
workflow file as it was at that tag. If the failure is in the workflow itself,
the fix is not in the tag, so either release again with a new version, or add a
`main` branch rule to the `release` environment and dispatch from `main`. The
`sign` job then runs `main`'s workflow file against the tag's commit and
still builds and signs only that tag.

When notarization is rejected, the job log prints Apple's log for the
submission. The usual causes are an unsigned nested executable, a missing
timestamp or hardened runtime, or an expired agreement in the Apple Developer
account that the Account Holder has to accept.

To rotate a credential, revoke it at Apple, create the replacement as above, and
replace the secret with `gh secret set`.
