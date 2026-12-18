# Task: ABook Post-v1 Feature Backlog (Extensions, TTS, Translation & Feedback)

- **Status:** todo
- **Owner:** unassigned (awaiting owner prioritization before starting any item)
- **Depends on:** `task-abook-settings-and-display-names.md` (done at `ff57b88`)
- **Canonical docs:** [overview.md](../docs/abook/product/overview.md), [ai-study-agent.md](../docs/abook/product/ai-study-agent.md), [navigation-and-screens.md](../docs/abook/design/navigation-and-screens.md), [pi-mobile-engine.md](../docs/abook/contracts/pi-mobile-engine.md)

## Scope (Planned Ideas — Split Into Separate Tasks/PRs When Approved)

1. **Build-Time `pi-mobile` Extensions:**
   - Decide which `pi` extensions to vendor/bundle at build time inside `engines/pi-mobile/` (keeping runtime free of dynamic internet code downloads / `esbuild-wasm`).
2. **Text-to-Speech (`Text-to-Speech` row in `SettingsView`):**
   - Replace the `"Sắp ra mắt"` placeholder with offline/configurable reading audio for EPUB/PDF.
3. **Translation (`Dịch thuật` row in `SettingsView`):**
   - Replace the `"Sắp ra mắt"` placeholder with book/passage translation settings and flow.
4. **GitHub Feedback Link (`Góp ý & Phản hồi` row in `SettingsView`):**
   - Replace the `"Sắp ra mắt"` placeholder with a link to the repository's GitHub Issues / feedback page.
5. **Optional Reading Chrome Polish:**
   - Revisit tap-to-toggle reading toolbar chrome only if current always-visible compact controls feel intrusive during real-device reading.

## Acceptance Criteria

- Split each approved item into its own focused task/PR with explicit acceptance criteria before implementation.
- Do not start implementation on any item in this backlog without explicit owner approval.

## Next Action

Wait for owner to pick which follow-up item to scope and build next.
