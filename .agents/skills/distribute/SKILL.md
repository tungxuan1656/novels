---
name: distribute
description: Build, sign, and upload an iOS Release IPA to Diawi via Fastlane for novels or abook. Use when the user asks to distribute a build, build and upload an IPA, or invokes `distribute`.
---

# Distribute iOS Build (Diawi)

Build the selected app's iOS `Release` archive, export a signed IPA, and upload it to Diawi using `fastlane/Fastfile` and `scripts/distribute.sh`.

## Supported apps

| App | Project | Scheme / target | Bundle ID | App key |
| --- | --- | --- | --- | --- |
| `novels` ("Truyện") | `apps/novels.xcodeproj` | `novels` | `com.tungxuan.novels` | `novels` (default) |
| `abook` ("Sách") | `apps/abook.xcodeproj` | `abook` | `com.tungxuan.abook` | `abook` |

## Rules

- **Never read, print, or `source` `.env` or any secret/token.** Fastlane loads `.env` automatically (`DIAWI_TOKEN`). Follow `SECURITY.md`.
- Do not modify code, bump versions, or switch branches unless the user explicitly asked for it.
- When the user does not name an app, infer it from context (which app they are working on) or ask; do not distribute the wrong app.

## Workflow

1. **Check context (read-only):**
   ```bash
   git branch --show-current && git status -s
   ```
   Read `MARKETING_VERSION` from the selected app's `project.pbxproj` (`apps/novels.xcodeproj` or `apps/abook.xcodeproj`) if you want to include the version in the final summary.

2. **Run Fastlane distribute for the selected app:**
   ```bash
   ./scripts/distribute.sh novels
   ./scripts/distribute.sh abook
   ```
   Or invoke Fastlane directly with Bundler:
   ```bash
   bundle exec fastlane ios distribute app:abook
   # equivalent: APP=abook bundle exec fastlane ios distribute
   ```
   - Use `NotificationTimeoutSeconds: 600` (archiving + Diawi upload typically takes ~2–4 minutes).
   - `scripts/distribute.sh` runs `bundle exec fastlane` against the committed `Gemfile.lock` (installing gems into `vendor/bundle/` on first run); system `fastlane` is not used.
   - Optional overrides: `export_method:...`, `output_name:...`, `path:...` (for example `./scripts/distribute.sh abook output_name:abook-prerelease.ipa`). `distribute` uploads the exact path Gym returns; standalone `upload` applies Gym's naming rules (`output_name:review-build` resolves to `review-build.ipa`, `output_name:review-build.IPA` to `review-build.IPA.ipa`).
   - Passing `path:<ipa>` skips the build and uploads that existing IPA. Relative paths resolve from the repo root (e.g. `path:build/ios/abook/app-release.ipa`), not from `fastlane/`.
   - Before uploading, the lane reads the IPA ZIP by exact path (no wildcard matching), requires exactly one app-level `Payload/<App>.app/Info.plist` even when ZIP entries share the same name, and aborts if `CFBundleIdentifier` does not match the selected app (`com.tungxuan.novels` or `com.tungxuan.abook`).
   - IPA paths containing spaces, commas, semicolons, quotes, or brackets are supported (multipart filename is quoted for curl).
   - The app is selected only by the first argument to `scripts/distribute.sh` (or by `app:` / `APP` when calling Fastlane directly); the wrapper rejects extra `app:...` arguments.
   - Default output: `build/ios/<app>/app-release.ipa` (per-app build dir, logs, and archive).
   - `abook` needs the prebuilt pi-mobile bundle (`engines/pi-mobile/dist/{engine.js,index.html,quickjs.wasm}`); the lane fails early with the build command if it is missing.

3. **Return the install links:**
   Extract `Diawi link:` and `Diawi QR:` from the Fastlane output/log and report:
   - App, branch & version (`MARKETING_VERSION`)
   - Diawi install link
   - Diawi QR link

4. **On failure:**
   Stop and report the exact error (missing `DIAWI_TOKEN`, code signing/provisioning error, build failure, missing pi-mobile bundle, IPA bundle ID mismatch, or Diawi status error). Do not retry blindly or work around secret/permission blocks.
