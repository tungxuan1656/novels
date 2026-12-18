# Task: ABook & Novels Display Names, OpenAI-Compatible Provider Config & Settings Redesign (PR #58–#63)

- **Status:** done
- **Owner:** agent
- **Merged PRs:** `#58` (`77f9713`), `#59` (`2128419`), `#60` (`9e6a014`), `#61` (`c39d67b`), `#62` (`5fa2d52`), `#63` (`ff57b88`)
- **Depends on:** PR 4 (`task-abook-ai-study-ui.md`)
- **Canonical docs:** [overview.md](../docs/abook/product/overview.md), [ai-study-agent.md](../docs/abook/product/ai-study-agent.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [local-data.md](../docs/abook/contracts/local-data.md)

## Scope

1. **App Display Names (`#58`):**
   - Set iOS & macOS display names to **`Truyện`** (`apps/novels`) and **`Sách`** (`apps/abook`).
2. **Unified OpenAI-Compatible Provider Config & Thinking / Effort (`#58`, `#59`, `#61`):**
   - Implemented `AIProviderURLResolver` (standard `/v1` normalization and `Use exact request URL` mode), `AIProviderProbeService` (`GET /models` fetch, connection test with `max_completion_tokens` fallback, credential redaction), and `AIThinkingLevel` (`off`..`xhigh`) wired into `engines/pi-mobile`.
   - Simplified templates to **OpenAI** and **Custom** only, with user-editable provider names (supporting multiple accounts/keys) and **no pre-populated default models** (plus one-time cleanup in `SettingsStore` removing the legacy 3-model OpenAI seed from prior installs).
3. **General Settings Hub & Dedicated Provider Detail Screen (`#59`, `#60`, `#61`, `#62`, `#63`):**
   - Replaced flat AI Settings modal with `SettingsView` (`Cài đặt`): headerless primary section (`Cấu hình AI`, `Text-to-Speech` coming soon, `Dịch thuật` coming soon, `Cấu hình học tập`), `Khác` section (`Góp ý & Phản hồi` coming soon, `Giới thiệu`), and app display name/version footer.
   - Rebuilt `AIConfigurationView` with top cascading **Nhà cung cấp → Mô hình đang dùng → Mức suy luận** (model and effort hidden when no providers exist), `NavigationLink` provider rows with swipe-to-delete, and direct **`+ Thêm nhà cung cấp`** pushing `AIProviderDetailView`.
   - Moved provider editing to native inset-grouped `AIProviderDetailView` (`OpenAI | Custom` segmented picker, borderless Form inputs, Keychain API key with eye toggle, connection test, `/models` fetch, collapsible models list, and dedicated pure-red delete section).

## Acceptance Criteria

- [x] `novels` displays as `"Truyện"` and `abook` displays as `"Sách"` on iOS/iPadOS/macOS (`TestHostTests`).
- [x] Only `OpenAI` and `Custom` presets exist with empty default models (`models: []`), and legacy seeded OpenAI defaults are stripped on load without touching fetched models (`AISettingsAndPresetsTests`).
- [x] Multiple providers can be renamed freely with distinct Keychain API keys (never stored in `UserDefaults`).
- [x] `GET /models`, `Test Connection`, `Use exact request URL`, and `Thinking / Effort` work end-to-end against loopback mock server and Node `pi-mobile` tests (`AIProviderConfigAndProbeTests`, `engines/pi-mobile/test/`).
- [x] `SettingsView` → `AIConfigurationView` → `AIProviderDetailView` and `StudySettingsView` / `AboutView` build cleanly on iPhone, iPad, and macOS with zero SwiftFormat/SwiftLint violations.

## Verification Evidence

- Full `./init.sh` (all apps — `novels` + `abook`, format, strict lint 0 violations across 230 files, iOS/iPadOS/macOS builds, 12/12 `pi-mobile` Node tests, `novelsTests`, `abookTests`) passed across `#58`–`#63` (latest at `ff57b88`).
- Coverage limits unchanged: signed real-device Keychain, live cloud/LAN Ollama-vLLM, signed Finder/"Open With", and minimum-OS `26.0` runtime remain manual checks.

## Next Action

Closed (`done`). Post-v1 follow-ups are tracked in [task-abook-post-v1-roadmap.md](task-abook-post-v1-roadmap.md).
