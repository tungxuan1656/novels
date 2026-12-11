---
name: distribute
description: Build, sign, and upload an iOS Release IPA to Diawi via Fastlane. Use when the user asks to distribute a build, build and upload an IPA, or invokes `distribute`.
---

# Distribute iOS Build (Diawi)

Build the iOS `Release` archive, export a signed IPA, and upload it to Diawi using `fastlane/Fastfile`.

## Rules

- **Never read, print, or `source` `.env` or any secret/token.** Fastlane loads `.env` automatically (`DIAWI_TOKEN`). Follow `SECURITY.md`.
- Do not modify code, bump versions, or switch branches unless the user explicitly asked for it.

## Workflow

1. **Check context (read-only):**
   ```bash
   git branch --show-current && git status -s
   ```
   Read `MARKETING_VERSION` from `apps/novels.xcodeproj/project.pbxproj` if you want to include the version in the final summary.

2. **Run Fastlane distribute:**
   ```bash
   fastlane ios distribute
   ```
   - Use `NotificationTimeoutSeconds: 600` (archiving + Diawi upload typically takes ~2–4 minutes).
   - Do not use `bundle exec fastlane` unless Bundler gems are installed; system `fastlane` (`/opt/homebrew/bin/fastlane`) works directly in this repo.
   - Optional overrides supported by `fastlane/Fastfile`: `export_method:...`, `output_name:...`, `path:...`.

3. **Return the install links:**
   Extract `Diawi link:` and `Diawi QR:` from the Fastlane output/log and report:
   - Branch & version (`MARKETING_VERSION`)
   - Diawi install link
   - Diawi QR link

4. **On failure:**
   Stop and report the exact error (missing `DIAWI_TOKEN`, code signing/provisioning error, build failure, or Diawi status error). Do not retry blindly or work around secret/permission blocks.
