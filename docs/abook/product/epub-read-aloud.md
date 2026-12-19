# EPUB Read Aloud - ABook

**Status:** Implemented on the feature branch; signed-device and deployed-service release checks pending. **Confirmed scope:** EPUB only, with VieNeu-TTS as the sole speech provider and an HTTP endpoint on the owner's private Tailscale network or `localhost` for local testing. See the [implementation task](../../../tasks/task-abook-epub-read-aloud.md) for sequencing and device verification.

## 1. Scope and Flow

1. In `Cài đặt` > `Đọc thành tiếng`, enter the VieNeu server URL and an optional API key. Tap `Kiểm tra kết nối`, then select a voice returned by that server.
2. In an EPUB, tap the speaker in the reader header. A dedicated player opens for the currently displayed chapter without replacing the reader or starting audio.
3. Choose a sentence or press `Phát` to start at the first playable sentence. On first playback for that destination, show where the text will be sent and ask for consent.
4. Play in spine order. The sheet title is the book title, and all transcript rows use the reader's font and size. Dim inactive rows and scroll the current row smoothly into the center unless Reduce Motion is enabled. Continue into the next readable chapter on natural completion. Close with the system X to return to the unchanged reader position.

No PDF controls, PDF text extraction, OCR, Apple speech synthesis, 9router, or provider selector. No lock-screen seeking, timers, pitch controls, or persistent audio. Local reading, search, and AI study remain independent of TTS availability.

## 2. Settings and Discovery

Replace the existing TTS placeholder in [`SettingsView`](../../../apps/abook/Features/Settings/SettingsView.swift). Follow the native settings form and Vietnamese string catalog conventions in [Navigation and Screens](../design/navigation-and-screens.md).

| Control or state | Behavior |
|---|---|
| Server URL | Accept HTTP with the exact hostname `localhost` or a literal IPv4 address in `100.64.0.0/10`, an optional port, and optional trailing `/v1`. Require four decimal octets from `0` to `255` without leading zeroes for IPv4; reject alternate numeric forms, IPv6, and all other hostnames. Show the normalized destination. Reject other paths, query strings, fragments, embedded credentials, and unsupported schemes. Do not guess a port or append `/v1` twice. |
| Optional API key | Leave blank for unauthenticated deployments. The draft is masked by default and can be revealed like the AI key field; the saved key is not shown. Store a configured key in Keychain under a TTS-specific, destination-bound identity. Never copy an AI provider key. Require explicit confirmation before first sending the key over HTTP to that destination, including from connection check or voice refresh. A destination or key change resets this confirmation. |
| `Kiểm tra kết nối` | Check `GET /health`, then fetch `GET /v1/voices`. Health alone does not prove that the authenticated API works. Show success only after both checks succeed and the voice response is usable. |
| `Tải lại giọng đọc` | Fetch the voice list again without synthesizing a sample or sending book text. Keep a valid selection when its ID still exists. If a successful refresh no longer contains the selected ID, clear it and ask for a new choice. |
| Voice picker | Show server-provided display names and store the corresponding stable ID. Require an explicit selection; do not choose another voice when the saved one disappears. An empty list is actionable, not a successful setup. |
| Configuration changed | Treat an edited destination or key as a new check context. Cancel superseded requests or ignore their late results. A changed destination cannot inherit the previous voice selection, credential, or permission to send text. |

Persist non-secret configuration in ABook's local settings. Keep discovery results in memory; a saved URL and voice ID remain usable after relaunch without a background fetch. A failed refresh does not erase a saved choice for the same destination. No TTS requests run at app launch, when opening Settings, or when opening the player. If setup is incomplete, show `Cấu hình đọc thành tiếng` from the player instead of making playback requests.

## 3. Reader and Player

- Add the accessible `Đọc thành tiếng` speaker action to the [EPUB reader header](../../../apps/abook/Features/EPUBReading/EPUBReaderView.swift), not PDF or the standalone study-source preview. Enable it only for a ready chapter. When width is limited, keep the speaker and previous/next chapter controls visible and move `Ghi chú & Đánh dấu` and `Cài đặt phông chữ` into one overflow menu. Study shortcuts remain in the reader's bottom bar. Keep existing hit targets and avoid adding header height: the EPUB WebView uses fixed top padding for both text and scroll targets.
- Present a dedicated player from the EPUB reader using native SwiftUI presentation. Keep the reader mounted, and adapt the player to narrow and wide windows. Use the current reading theme, Dynamic Type, and existing localized controls.
- Show book and chapter titles, a scrollable transcript, previous/play-pause/stop/next controls, and a chapter progress bar labeled `12 / 84`. Progress counts playable clips, not elapsed time, sentences, or pages. Playback speed (0.75x to 2x) is applied locally, including to the current clip, without resynthesizing. The first row is the default; v1 does not map scroll percentage to a sentence offset.
- Use weight and visual contrast to distinguish the playing row. Center it when its audio begins. A loading or paused row can show selection without claiming audio is playing. Auto-scroll does not move VoiceOver focus; respect Reduce Motion. A long row can wrap without clipping.
- Selecting a row while idle or paused changes the start point without sending it. Selecting it during active playback replaces the current audio with that row. Previous and next follow the same rule; at the bounds they do not wrap. An explicit selection restarts that row from the beginning.
- Keep transcript selection and progress local to the player. Opening, navigating, or closing it does not commit reading progress, advance Spoiler Guard, or change the reader's search/peek state.

| Player state | Transition or response |
|---|---|
| Preparing content | Extract and split locally outside the UI-critical path. Disable Play until a playable row is available. |
| Empty or unavailable | Explain that there is no readable text in this chapter, or that the chapter could not be loaded. Make no speech request. |
| Ready | Show the selected row. Play checks setup and outbound consent before requesting audio. |
| Loading | Wait for the selected clip. Display `Đang tải câu…` and allow cancellation or changing rows. Do not advance the highlighted playing row before audio starts. |
| Playing | Start the clip and highlight its row. On successful completion, start or load the next row. After the last row, prepare the next readable spine item and keep playing. Show completion only when no readable item remains. |
| Paused | Keep the current selection. Resume a decoded clip from its playback offset; if paused during loading, resume by requesting that same row. |
| Failed | Stay at the failed row. Offer an explicit retry or settings action as appropriate. Do not silently skip text, retry in a loop, or switch providers. |
| Finished | Remain in the player. An explicit Play restarts at the first row unless the user chose another one. |

## 4. Text and Playback Interface

```text
Current EPUB archive revision + spine item
  -> offline text projection
  -> immutable playback input: book title, section title, plain text
  -> sentence splitter -> ordered playback rows
  -> playback session -> VieNeu client -> native audio
                      -> player state and transcript focus
```

| Responsibility | Interface and rules |
|---|---|
| EPUB reader | Resolve the active `importId` and `spineIndex` from the ready reader. Read the prepared HTML from the pinned archive and reuse the `EPUBTextProjection` walker in [`BookSearchService`](../../../apps/abook/Services/BookSearchService.swift), not an AI tool call or a WebView network request. Treat one readable spine item as a chapter in v1; TOC fragments within it do not define separate playback ranges. Discard extraction if that reader source becomes invalid. |
| Plain-text preparation | Preserve reading order, Vietnamese diacritics, and meaningful punctuation. Emit a newline between meaningful block segments (including line breaks, headings and list items), without splitting inline markup. Split first at those boundaries and then into sentences. Split oversized sentences at clause punctuation or whitespace, then at a safe character boundary if necessary. Merge neighboring short clips (at least one has at most 50 UTF-8 bytes) within the same block only when the combined clip fits 180 bytes; keep the original punctuation. Drop empty and punctuation-only rows. Bound input work and clip size with explicit, tested limits; never omit an oversized tail silently. |
| Player | The playback service consumes titles and plain text. The player sheet uses the pinned EPUB source to advance without navigating the reader. A displayed row maps to exactly one speech clip. Give rows stable session-local IDs so identical neighboring sentences remain distinct. |
| VieNeu client | Offer native health, voice discovery, and synthesis operations. Bind each operation to an immutable configuration snapshot and return typed results or actionable errors. Do not depend on a reader, `pi-mobile`, `NetProxy`, or the separate Novels app. |

Add a block-separated projection using the same walker and ignored tags. Keep `EPUBTextProjection.projectPreparedHTML(_:)` unchanged for search, annotation locators, and AI: its flat spacing is part of their offset contract. The player still receives a plain `String`, not HTML or block metadata. v1 does not promise semantic footnote filtering or infer text from images. A future source can supply the same plain-text input without a new player; no source protocol, PDF adapter, or extra playback path is required now.

### Playback Lifetime

- Start playing as soon as the first clip is ready. After explicit Play and consent, synthesize sequentially toward 45 seconds of unplayed audio at the selected speed, including clips from the next readable chapter. Bound queued data to eight clips and 32 MiB including the next response (the currently playing clip is separate). Keep all clips in memory. On pause, seek, stop, or source change, discard the buffer and cancel requests. Drain valid buffered audio before surfacing a prefetch failure. If the next clip failed because the server was unreachable, make one fresh request at handoff; if it fails, stop on that clip and show Retry.
- A speculative failure does not interrupt a playing clip. If the next clip cannot be played, surface the failure when that row is reached and let the user retry. Show a waiting state only if loading lasts at least 350 ms, and resume only while playback is still requested.
- Pause stops further requests and cancels pending lookahead. Resume the same row or decoded clip. Changing rows stops incompatible audio and invalidates incompatible work. Closing the player or leaving the reader cancels the session and releases audio.
- Observe library and settings changes across windows. Invalidate the pinned chapter when that revision is deleted, replaced, or otherwise becomes unavailable; unrelated library events do not interrupt it. Cancel playback when the effective TTS URL, voice, credential, or applicable consent changes. Discard late extraction, responses, and audio callbacks after invalidation. Explicit cancellation is not an error banner.
- Only one player across app windows can own audio and synthesis. Once an explicit Play passes setup and consent, stop and cancel the previous owner before requesting audio. The displaced player keeps its selected row, drops its audio, and can only restart that row with explicit Play. Opening a player or moving an idle selection never takes ownership.
- On iOS/iPadOS, keep playing with the sheet open when switching apps or locking the screen. Once audio starts, publish the book and chapter to iOS Now Playing for Lock Screen and Control Center play/pause. Keep Pause available while buffering, and resume only the same consented source and stop publishing when the player closes, finishes, fails, or loses ownership. The spoken-audio session and audio background mode cover playback; a finite system task bridges a gap while waiting for a clip. If that time expires, pause and cancel pending work. Pause on audio interruptions or headphone disconnection and do not resume automatically. If audio fails to start, stay at the selected row and show Retry.

## 5. VieNeu Wire Contract and Privacy

The [service guide](../../services/vie-neu-tts.md) owns the server API description. The [upstream implementation](https://github.com/pnnbao97/VieNeu-TTS/blob/main/apps/openai_speech.py) is evidence for a smoke test, not proof of the deployed server version.

| Operation | ABook requirement |
|---|---|
| `GET /health` | Resolve at the configured origin root, not `/v1/health`. Use a bounded native request and report an unreachable or unhealthy server. |
| `GET /v1/voices` | Upstream returns `{ "object": "list", "data": [{ "id": "...", "name": "..." }] }`. Confirm the deployed shape. Require a valid ID and display name, ignore unknown fields, and do not invent a roster or silently replace IDs with labels. |
| `POST /v1/audio/speech` | Send JSON with `model: "vieneu-v3-turbo"`, the current row in `input`, the selected ID in `voice`, and initially `response_format: "wav"`. Do not send `speed`, `instructions`, `stream_format`, or unrelated book metadata. No models picker, voice creation, or SSE player in v1. |
| Response handling | Bound response bytes and time, cancel the transport on stop, verify HTTP status and audio, and reject empty or undecodable clips. Handle `401`/`403` as authorization failures, `404` as endpoint mismatch, `400`/`422` as request/configuration failures, and `429`/`5xx`/timeouts as retryable with explicit user action. Do not display raw provider bodies. |

Use a native, non-caching `URLSession` with system proxy inheritance disabled. Before starting a request, require CFNetwork to report a direct-only route for the URL; fail closed for proxies, PAC, or an unknown policy. This check concerns HTTP proxies, not VPN routing or peer identity. Scope requests to the configured destination, send the optional Bearer token only to `/v1/` operations, and block redirects rather than sending book text or keys elsewhere. Use the remote HTTP endpoint only on the owner's connected, trusted tailnet; no public exposure or fallback to another host. For local testing, use `http://localhost:18190/v1` when the server is reachable from the device running the app. The `100.64.0.0/10` check limits accepted addresses, but [that range is shared with carrier networks](https://tailscale.com/kb/1015/100.x-addresses). It does not verify which route the OS uses or authenticate the server. Tailscale encrypts traffic while it traverses the tailnet; HTTP does not provide application-layer TLS.

ABook allows HTTP app-wide at the ATS layer on iOS/iPadOS and macOS (`NSAllowsArbitraryLoads`). The VieNeu client still restricts destinations to `localhost` and canonical IPv4 literals in `100.64.0.0/10`, and still rejects proxies and redirects. The ATS setting does not change EPUB WebView isolation, standard HTTPS certificate validation, or iOS/iPadOS Local Network permissions. Use only the verified private route for remote TTS and keep signed-device transport tests as a release gate.

Before the first keyed request, disclose that the key will go to the configured destination over HTTP. Cancel or dismiss sends no key. Before the first speech request to a destination, separately explain that sentences are sent as playback proceeds over HTTP. Remind users to check the Tailscale network for remote servers. If both confirmations are outstanding at Play, one prompt may cover both disclosures; consenting to a keyed check alone never permits sending book text. Confirm or cancel before any book text is transmitted. Store TTS consent separately from AI consent, keyed to the normalized destination (scheme, host, effective port, and fixed API route). Opening the reader/player, preparing text, checking health, and fetching voices sends no book text. Do not write book text, audio, credentials, or provider response bodies to logs, study transcripts, or disk caches. Follow the repository's [security policy](../../../SECURITY.md); keep EPUB WebView isolation unchanged.

## 6. Acceptance and Verification

| Check | Evidence expected |
|---|---|
| Settings and request contract | Stub health at `/health`, voice discovery at `/v1/voices`, and synthesis at `/v1/audio/speech`. Verify URL normalization, rejection of out-of-range and alternate IPv4 forms, no Bearer token before HTTP confirmation, exact selected voice ID, malformed voice data, stale results, and rejected redirects. |
| Text preparation | Check Vietnamese diacritics, dialogue, abbreviations, repeated sentences, oversized clauses, image-only items, and nested inline markup. Verify headings without punctuation, list items, and explicit line breaks remain separate; search and locator offsets must not change. Verify a TOC fragment does not change where its spine item begins and that limits preserve accepted readable text in order. |
| Player lifecycle | With controllable responses and audio completion, verify no requests before Play/consent, correct row highlight on clip start, bounded sequential buffering, cross-chapter prefetch, pause/resume, timeout and retry, and no stale playback after seek, close, or revision/configuration change. In two windows, only a consented Play transfers ownership; stale requests or completions from the displaced player cannot play or advance. Verify natural completion resets clip progress in the next readable chapter, preserves rate, and stops at the end of the book. Verify stopping during chapter preparation does not synthesize the next clip. |
| No regressions | The PDF reader has no TTS affordance. EPUB reading/search remain offline. At narrow widths the header does not obscure opening text or fragment and search jumps. Opening and closing the player leaves reader scroll position and committed progress unchanged, including during a peek. AI settings and outbound consent do not change. |
| Platform behavior | After implementation run the repository's `./init.sh`. Check narrow iPhone and iPad split layouts, Mac window resizing, VoiceOver, Dynamic Type, Reduce Motion, interruptions, multiwindow takeover, and the actual private network route on signed builds. On iPhone and iPad hardware, switch apps and lock the screen during playback; verify the next clip continues and closing the sheet still stops audio. |

## Release Gates

- **Deployed API:** Confirm `/health`, authenticated and unauthenticated behavior as configured, and the exact voice payload on the target server. Use a fixed synthetic Vietnamese phrase, not a real book passage.
- **Audio compatibility:** Capture one deployed WAV response and play it through `AVAudioPlayer` on the target platforms. Upstream emits a streamed WAV header with unknown RIFF and data lengths. If the deployed response fails to decode, choose a verified bounded normalization or PCM-to-WAV path before release; do not add an untested fallback or depend on guessed sample metadata.
- **Practical limits:** Verify the provisional caps (2 MiB chapter HTML, 256 KiB projected UTF-8 text, 720 UTF-8 bytes per clip input, 8 MiB per WAV, 25 seconds idle and 40 seconds total per request) using representative EPUBs and measured server timings. Over-limit preparation reports failure instead of playing a truncated chapter. Measure time to first audio and inter-clip gaps on the intended connection. Do not claim gapless playback.
- **Transport:** Test the actual endpoint on signed iPhone/iPad and Mac builds. With Tailscale connected, confirm the intended peer and exercise the app's requests through the verified private route. With Tailscale disconnected, verify an actionable connection failure using only synthetic content and no production secrets. With a system HTTP proxy or PAC enabled, verify that requests fail before transmitting any synthetic text or fixture credentials to the proxy. Verify ATS and any Local Network permission behavior separately; device checks do not prove the route on other networks. Do not ship if the intended private deployment cannot meet the stated transport policy.
