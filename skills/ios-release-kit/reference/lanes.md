# Lane reference

Arguments are **environment variables placed before the command**, not
fastlane's `key:value` syntax:

```bash
VERSION=1.2.0 WHATS_NEW="Fixed the thing" fastlane new_version
```

Anything missing fails immediately with the exact line to add, rather than
surfacing later as a confusing Apple error.

## Read-only — safe to run any time

| Lane | Args | Does |
|---|---|---|
| `verify` | — | Proves the API key works. Lists the team's apps and prints the Team ID. The first thing to run when anything looks wrong. |
| `release_status` | — | Version states, attached build, current review submission. |
| `tf_state` | — | TestFlight groups, testers, unexpired builds; each external group's public link, cap and tester count; each build's expiry date. |
| `build_status` | — | Processing and TestFlight state of recent uploads. |
| `asc_check` | `STRICT=1` to fail | Pre-submission guard: version state, both screenshot sets, Guideline 3.1.2 subscription metadata. |
| `pull_metadata` | — | Pulls the live listing into `fastlane/metadata/`. Writes locally, changes nothing at Apple. |

## Setup — run once per app

| Lane | Args | Does |
|---|---|---|
| `create_app` | — | Registers the bundle id. Cannot create the app record itself: Apple has no API for it. Reports which half is done. |
| `signing_cert` | — | Creates the Apple Distribution certificate if the account has none. |
| `setup_internal` | `TESTER_EMAIL=` | Creates the internal TestFlight group and adds a tester. Defaults to `IRK_CONTACT_EMAIL`. Idempotent. |
| `ensure_internal_group` | — | Same job for `IRK_CONTACT_EMAIL` (required). Raw ASC calls; offline test: `ruby test/ensure_internal_group_test.rb` (Ruby 3+). |

## Build and distribute

| Lane | Args | Does |
|---|---|---|
| `beta_internal` | `CHANGELOG=` | Builds, signs, uploads to TestFlight internal testers. No Beta App Review, no 24-hour wait — this is the fast path to getting it on their phone. |
| `ensure_public_group` | `IRK_EXTERNAL_GROUPS` (default `Public Beta`), `IRK_PUBLIC_LINK_LIMIT` (default 1000) | Creates the external group if missing, turns on its public link with the cap and feedback, patches only what differs, prints the link. Never touches an internal group. If Apple refuses the link before a build is approved, it says so; run it again after Beta App Review. Offline test: `ruby test/public_beta_test.rb`. **Outward-facing: confirm first.** |
| `beta_info` | `fastlane/beta/description.txt`, optional `fastlane/beta/review-note.txt`, `IRK_BETA_FEEDBACK_EMAIL`, `IRK_BETA_PRIVACY_URL`, optional `IRK_BETA_MARKETING_URL`, `IRK_CONTACT_*` | Sets the en-US TestFlight test information and the Beta App Review contact and note. Writes only what differs; never blanks a field. |
| `public_beta` | `BUILD=` (required), `CHANGELOG=` (required, What to Test) | Sends the one build named to the external group: What to Test, add to group, submit to Beta App Review. Never "the latest". Idempotent. **Outward-facing: confirm first.** |
| `close_public_beta` | — | Turns the public link off. Testers keep their installed build until it expires (90 days from upload). |

`beta_internal` regenerates the xcodegen project first if `IRK_USES_XCODEGEN` is
set, and exports with manual signing when `IRK_EXPORT_PROFILE` names a profile.

## Version and submission

| Lane | Args | Does |
|---|---|---|
| `new_version` | `VERSION=` `WHATS_NEW=` `ASC_SHARED_LOCATION=` `ASC_DATING_AND_RELATIONSHIPS=` | Creates or reuses an editable version. With the two age env vars (`true`/`false`, the app's approved answer) it fills Apple's 2027 age questions if empty; Apple only allows that edit while a version is in preparation. `submit` and `submit_with_iaps` do the same before the gate. No env: left empty, and the gate stops the submit from 2027-01-12. |
| `attach_build` | `BUILD=` | Attaches an uploaded build to the editable version. |
| `set_release_type` | `RELEASE_TYPE=` | `AFTER_APPROVAL` (default), `MANUAL`, or `SCHEDULED`. |
| `submit` | — | Runs the appstore-doctor pre-submit gate (below), then submits for review via reviewSubmissions, after setting the age-rating `socialMedia` fields if missing (env `ASC_SOCIAL_MEDIA=true|false`, default false; the gate fails first if they are unanswered, so the default is never applied silently). **Outward-facing: confirm first.** |
| `resubmit` | `BUILD=` | Cancels a stuck submission and reattaches. Retries, because cancelling does not free the version immediately. |

## Metadata and assets

| Lane | Args | Does |
|---|---|---|
| `push_metadata` | — | Pushes `fastlane/metadata/` to the editable version. Submits nothing. |
| `upload_shots` | `IRK_SHOTS_DIR=` | Replaces **both** iPhone screenshot sets. Validates pixel dimensions from each PNG header before uploading anything. |
| `stage` | — | Support URL and App Review contact details. Requires `IRK_CONTACT_PHONE`. |
| `set_privacy_policy` | `URL=` | Privacy policy URL on every locale. Separate from `stage` because it lives on a different resource. |
| `open_territories` | — | Makes the app available in every App Store territory. Creates the record if absent, reports and exits if it exists. |

## Ordering

A first release, once the manual gates in `manual-steps.md` are cleared:

```bash
fastlane verify                                    # key works
fastlane signing_cert                              # certificate exists
fastlane create_app                                # bundle id registered
CHANGELOG="First build" fastlane beta_internal     # on their phone via TestFlight
```

Stop there if TestFlight was the goal. To go on to the App Store:

```bash
VERSION=1.0.0 WHATS_NEW="Initial release" fastlane new_version
BUILD=<number> fastlane attach_build
fastlane push_metadata
IRK_SHOTS_DIR=./shots fastlane upload_shots
fastlane stage
URL=https://example.com/privacy fastlane set_privacy_policy
fastlane open_territories
fastlane asc_check                                 # read the output before continuing
fastlane submit                                    # confirm with the user first
```

## Things a lane will refuse to do

These are guards, not bugs. When one fires, the message is the answer.

- `upload_shots` refuses the **entire** upload if any screenshot is the wrong
  size, rather than updating one set and leaving the other stale.
- `new_version` will not touch a version that is not editable.
- `open_territories` will not modify an existing availability record. There is no
  PATCH for it, so it reports what exists rather than pretending it changed
  something.
- `stage` refuses without `IRK_CONTACT_PHONE`. Apple requires a review contact
  phone number and there is no sensible default.
- Any missing `IRK_*` variable fails with the exact line to add to the Fastfile.

## Pre-submit gate

`submit`, `submit_with_iaps` and `resubmit_rejected` run
`appstore-doctor --presubmit` before anything is submitted, and stop on a FAIL
with every fix listed at once: a first-of-its-kind product left out of the
submission, an agreement or contract error, an unanswered age-rating question,
a locale with no privacy policy URL, a required screenshot size missing, no
build attached. A name and subtitle sharing a word is a warning. With `DRY=1`
(`submit_with_iaps`) the result is printed and the lane does not stop.

The gate also stops, DRY or not, when it cannot tell that the check ran: output
that is not JSON, a report with no findings, or a non-zero exit with no FAIL
row ("the gate did not run cleanly"). A check the doctor skipped is printed as
NOT CHECKED and counted in the success line. The gate line names the doctor
clone's commit. Offline test: `ruby test/presubmit_verdict_test.rb`.

| Env | Meaning |
|---|---|
| `APPSTORE_DOCTOR` | Full command, e.g. `appstore-doctor` |
| `APPSTORE_DOCTOR_DIR` | A clone of Bkessing/appstore-doctor (run with `python3 -m`, needs `cryptography`) |
| `APPSTORE_DOCTOR_PROJECT` | The app folder the gate reads for the privacy manifest against the events the code sends. Default: the folder above `fastlane/`. `none` leaves that line out |
| `SKIP_DOCTOR=1` | Skip the gate. For a doctor bug blocking a good submit only; report that it was skipped |

With neither set, `appstore-doctor` must be on PATH or the lane refuses to submit. On Brandon's Mac the
doctor is a clone of Bkessing/appstore-doctor at `$HQ_MAC_HOME/repos/appstore-doctor`;
the refusal names that path. Pull it first (`git pull --ff-only`): a stale
clone passes quietly, it just lacks the newer checks.

App folders: the default above is right for an app whose `fastlane/` sits in
the app's own folder. Sneaker Drop Empire ships from `game/`, and its repo
root holds a leftover second source tree with its own `fastlane/`: run the
lanes from `game/fastlane`, or set `APPSTORE_DOCTOR_PROJECT=<repo>/game`, so the
privacy check reads the shipped app and not the leftover.
