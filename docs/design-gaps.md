# DuoDeck: implementation gaps (version 2, against the design branch)

The target is `project/` as rewritten under the family rules (native controls only, system semantic colours, one tint, system green `Toggle`, account through auth.megawebs.com, no empty views). This list is verified against the worktree `2026-CODEX-DuoDeck-design`, branch `design/target-system-2026-11` at `ab63d68` (five commits from `main@fb0f3f6`: iOS foundation `4756015`, iOS cosmetic `c2f4fe0`, iOS page layouts `5f1faa9`, Mac host style and plan sections `910f594`, and Web flat ground and opaque cards `ab63d68`; clean worktree). Because prior shifts occur between commits, line numbers are given only where stable at `ab63d68`; otherwise the symbol is named. Version 1 is kept beside this file as `implementation-gaps.v1.md`.

Size: S under an hour, M a few hours, L a day or more. **59 gaps (57 remaining + 2 done in `910f594`/`ab63d68`: M1, W1): 35 S, 15 M, 8 L, and 1 folded into another (M3 in A2).** "New" marks a capability the code does not have.

## Suggested order

1. **Undo the custom look the branch added (R1 to R13).** Small, mechanical, and it unblocks everything else.
2. **Native controls where the code draws its own (N1 to N10).**
3. **No empty views and first-run (E1 to E10).**
4. **Duo halves and thumb reach (D1 to D7).**
5. **Account and multi-user (A1 to A9).**
6. **Mac (M1 to M5), web (W1 to W5).**

## R. Revert to the system (the branch went the other way)

| # | System file | The design specifies | Code today (branch) | Change | Platform | Size |
| --- | --- | --- | --- | --- | --- | --- |
| R1 | tokens.json colours; README Color | System semantic colours only; no DuoDeck text, border or status palette | `Assets.xcassets/DuoDeckText`, `DuoDeckText2`, `DuoDeckMuted`, `DuoDeckBorderControl`, `DuoDeckOk`, `DuoDeckWarn`, `DuoDeckDanger` colour sets and their `Palette` members | Delete the seven colour sets; `Palette.text = .primary`, `muted = .secondary`; status = `.green`, `.orange`, `.red` (with a word or symbol) | iOS | M |
| R2 | README principles 3, 4 | The session follows light and dark; only the letterbox is black | `DesignSystem.swift` `SessionDark` / `sessionDark()` / `appAppearance()`; `Palette.deck`, `deckRaised`, `key`, `keyEdge`, `onDeck…` used across `StreamScreen.swift`, `PortraitStreamScreen.swift`, `TrackpadView.swift`, `FloatingKeyboard.swift` | Remove the modifiers and the fixed dark colours; deck ground `Color(.systemGroupedBackground)`, caps and trackpad `Color(.secondarySystemGroupedBackground)` | iOS | M |
| R3 | components/KeyRow, FloatingKeyboard | A latched modifier is a toggled system button (tint) | `Palette.armed` / `onArmed` amber on latched caps (`PortraitStreamScreen.swift` `KeyRow`, quick chips; `StreamScreen.swift` quick caps; `FloatingKeyboard.swift:416-434`) | Make each modifier `Toggle(isOn:).toggleStyle(.button)`; delete `armed` | iOS | M |
| R4 | components/Trackpad | No armed colour; the hint changes | `TrackpadView.swift:46-66` armed fill and 2 pt amber stroke | Keep the state and the hint text; drop the stroke; tint fill at most | iOS | S |
| R5 | components/KeyRow, DeckBar | No outlines on keys, bar buttons, chips, trackpad | `DesignSystem.swift:84` `keyOutline(radius:color:)` and its call sites (`StreamScreen.swift:2148-2149` and others) | Remove | iOS | S |
| R6 | tokens.json radius | The family's radii (7, 10, 16, 26, capsule), and concentric corners where SwiftUI offers them | `DesignSystem.swift:21-31` `Radius` 8/12/16/20/24 | Change values; prefer `ConcentricRectangle` / system shapes; never set a radius on a system control | iOS | S |
| R7 | tokens.json opacity | Pressed and disabled are the system's | `DesignSystem.swift:34-38` `Opacity.pressed 0.55`, `disabled 0.4` applied to custom styles | Delete with the custom styles (N1 to N3); keep only `clear` 0.58 | iOS | S |
| R8 | components/TextField | The pairing code is one system `TextField` (number pad, one-time-code, monospaced digits) | `DesignComponents.swift:121-206` `CodeField` (three drawn wells) used by `AddMacCard.swift` and `PairingOverlay.swift` | Delete `CodeField`; restore the field with prompt "0000 0000 0000"; keep auto-submit at 12 digits | iOS | S |
| R9 | components/StatusBadge | A capsule on a system fill | `DesignComponents.swift:76` `PlanBadge` custom colours | `Text` in `Capsule` with `.tint` / `Color(.tertiarySystemFill)` | iOS | S |
| R10 | components/GroupedList | Glyph tile 29, system look | `DesignComponents.swift:100` `GlyphTile` 32 with custom radius | Use `Label` with the system's icon style, or a 29 pt tile | iOS | S |
| R11 | README Type | System font only | Any `.system(size:design: .rounded)` left (`BackScreen.swift` titles and zoom value) | Use Dynamic Type styles | iOS | S |
| R12 | components/BackScreen | No animated gradient; black, system type | `BackScreen.swift:180-336` gradient and radial backdrops at 20 fps; touch sparks `:661-755` | Remove the backdrops and sparks | iOS | M |
| R13 | components/Toggle; native-routes.md | System switches (`Toggle`) stay untinted (`systemGreen`, SwiftUI default); never tint a `Toggle` or an outer container holding switches | `.tint(Palette.accent)` / `.tint(DuoDeckHostStyle.accent)` on outer views and forms (`ContentView.swift:42, 651, 1151, 1222`, `StreamScreen.swift:3064`, `HostSettingsPanel.swift:144`, `PortraitStreamScreen.swift:1465, 1815`, `PairingOverlay.swift:98`; Mac `HomeWindow.swift:82`, `SettingsPanes.swift:37`, `PairDeviceWindow.swift:217`) tints ON switches violet | Scope `.tint` only to controls that carry app accent (prominent buttons, links) or prevent switch tint inheritance so `Toggle` stays `systemGreen` | iOS, Mac | S |

## N. Native controls in place of drawn ones

| # | System file | The design specifies | Code today (branch) | Change | Platform | Size |
| --- | --- | --- | --- | --- | --- | --- |
| N1 | components/GlassButton | `Button` + `.glassProminent` / `.glass` (bordered before iOS 26) | `DesignSystem.swift:96` `prominentAction()` and hand-built buttons: `AddMacCard.swift` `LinkConfirmation` Pair (filled rounded rect), `TourOverlay.swift` Next/Skip, `StreamScreen.swift` recovery buttons | Replace each with a system button style; delete `prominentAction()` | iOS | M |
| N2 | components/DeckBar | Bar buttons are system buttons with a vertical `Label`; open = selected (tinted) | `StreamScreen.swift` `BarButton` (drawn rounded rect, `controlOpen`) and `PortraitStreamScreen.swift` `barButton` / `StreamControlLabel` | One `BarButton` built on `Button` + `.buttonStyle(.bordered)` / `.borderedProminent` when open, in a `GlassEffectContainer` when floating | iOS | M |
| N3 | components/KeyRow, ShortcutRow, ControlDeck | Caps and chips are `Button(.bordered)`; pressed is the system's | `HeldCapStyle`, `FloatingKeyStyle`, drawn caps and chips | Replace the styles; keep auto-repeat on hold | iOS | M |
| N4 | components/Callout | A `Section` row with a `Label` | `DesignComponents.swift:13` `Callout` custom card | Draw as a list row; tone by symbol and the system's colours | iOS | S |
| N5 | components/ContentUnavailable | `ContentUnavailableView` everywhere | Drawn empty/locked/recovery layouts: `LockedMacShade`, control-deck empty text, Apps empty already uses it | Use `ContentUnavailableView` (with actions) for locked, no apps, empty deck | iOS | S |
| N6 | components/ChoiceDialog | `.confirmationDialog` for Sign Out, Delete Account…, Forget, Reset | Only "Reset control preferences?" uses it (`PortraitStreamScreen.swift`); Forget and Sign out act at once | Add dialogs | iOS, Mac | S |
| N7 | components/FloatingKeyboard, TourCard, ClipboardChip, DeckBar | System glass on what floats | `DesignSystem.swift:74` `floatingGlass(in:)` exists | Keep; make sure it is `.glassEffect` on iOS 26+ with no extra stroke, fill or shadow painted on top | iOS | S |
| N8 | components/SegmentedControl, Toggle, Slider, Menu | System controls untouched: `Toggle` stays `systemGreen` (R13), neutral `SegmentedControl`, neutral `Menu` checkmarks | Container `.tint` overrides `Toggle` to violet (R13); verify `Picker(.segmented)`, `Slider`, `Menu` checkmarks have no custom tint or track (`TextScaleControl` ruler is drawn) | Fix `R13`; keep `TextScaleControl` ruler as content with `Slider`-style track and white knob | iOS | S |
| N9 | components/MacRow | A system list row with `Label`, detail and disclosure | Branch has a native Macs list; rows still carry custom tile and ring | Use `NavigationLink`/`Button` rows; selection via `List(selection:)` on wide layouts | iOS | S |
| N10 | components/Sheet | System sheets with detents; SignIn `.medium, .large` | Sheets use `[.large]` only | Add detents where the content is short | iOS | S |

## E. No empty views (usability pass)

| # | System file | The design specifies | Code today (branch) | Change | Platform | Size |
| --- | --- | --- | --- | --- | --- | --- |
| E1 | components/SourcePicker, StreamScreen | Connected with nothing streaming: the stage offers "Pick a window", Desktop and the open apps | `StreamScreen.swift` `contentArea`: `Color.black` plus the video view; with `StreamSource.none` the pane is black and nothing explains it. **New** view, **new strings** "Pick a window", "{Mac} is connected. Choose what to show here." | Add `SourcePicker` over the pane when `client.active == .none` and no capture issue; feed it from the app catalog `AppDrawer` already uses | iOS | M |
| E2 | components/Stage | "Starting the picture…" until the first frame | Black until a frame or until `VideoRecoveryShade` (only when `captureIssue` is set and not `.decoding`). **New string** | Show a `ProgressView` state while a source is chosen and no frame has arrived | iOS | S |
| E3 | components/IdlePane, MacsScreen (open) | The trailing half before a Mac is open: set-up steps, or the last Mac with its last picture and Connect | `ContentView.swift` `ConnectScreen` clamps to `leadingPage`; the other half of the open Duo is empty. `SavedMacs.swift:33` `lastConnectedAt` and the saved preview JPEG (`ConnectionList.swift:260`) exist. **New** view; **new string** "Last used" | Build `IdlePane` with kinds steps / ready / connecting / unreachable; show it in the trailing column | iOS | L |
| E4 | components/MacsScreen (first launch) | Set-up steps and Get DuoDeck Host in Macs itself; Add Mac prominent while empty | Steps are behind "Set up your Mac" (`setupHelp`); empty state shows text and two buttons | Inline the three steps under the looking line when there are no Macs | iOS | S |
| E5 | components/MacsScreen | The last Mac first, under "Last used" | Sections are groups then "Available Macs" | Sort by `lastConnectedAt`; add the section | iOS | S |
| E6 | components/IdlePane, AwayScreen | Connecting and no-answer are states on the Mac's page with Cancel / Connect; reminder "Your Mac must remain awake with DuoDeck Host running." | Only `client.status` text in a card; no Cancel while dialing | Surface `RemoteCopy.dialFailure` and the connecting line in `IdlePane`; add Cancel | iOS | M |
| E7 | components/ControlDeck | Empty deck: the sentence and an Edit button | Sentence only ("Choose Edit to add…"); Edit is in a menu | Add the button | iOS | S |
| E8 | components/HostHomeWindow | Ready with paired devices: what to do on the device, how this Mac appears, the devices list, Pair device | `HomeWindow.swift:286` `WaitingStage` is one line ("Open DuoDeck on your {device}.") in a window of at least 820 × 540 | Add the appears-as line and the devices list to the stage when the sidebar is not yet shown | Mac | S |
| E9 | components/SourcePicker | The tour starts with the first picture, not on a black pane | `TourPolicy` starts on connection | Gate the tour on the first frame | iOS | S |
| E10 | components/WebSiteScreen | The iPhone card links to the App Store when the app is public | `index.html` download card links to GitHub source; `DuoDeckLinks.appStoreText` exists | Swap the link once the listing is live (release decision) | Web | S |

## D. Duo halves and thumb reach

| # | System file | The design specifies | Code today (branch) | Change | Platform | Size |
| --- | --- | --- | --- | --- | --- | --- |
| D1 | layouts.md "Thumb reach"; StreamScreen (open) | Open Duo deck page, bottom-up: bar, keys, [shortcuts], trackpad above | Branch added page layouts for the open Duo; verify order: the bar is drawn first (top) | Anchor the stack to the bottom with the bar last | iOS | M |
| D2 | layouts.md "Two halves" | Laptop: read above, touch below, for Macs, pairing, sign-in and settings | `ConnectLayout` limits content to `roomAboveFold`; lower half unused outside a session | Split each of these screens into an upper and lower group around `fold.horizontalBand` | iOS | L |
| D3 | components/Sheet | On the inner display Settings and Apps are panes (deck page / lower half), not sheets | `.sheet` in every pose (`StreamScreen.swift` settings and drawer) | Host them in the layout when `DuoPosture.onInnerDisplay` | iOS | L |
| D4 | layouts.md "Rules for the fold" | What was open stays open across fold, unfold and rotate | Layout is re-chosen from size and hinge inside one `StreamScreen`, so the session survives; panel state (`settingsOpen`, `drawerOpen`, floating keyboard position) is per layout branch | Hoist panel state to `StreamScreen`; re-clamp the floating keyboard to its new page; test all four transitions | iOS | M |
| D5 | layouts.md | Each half pads 20 pt toward the fold | Panes use `paneInset` 8 and bar paddings | Add the clearance on the fold side | iOS | S |
| D6 | components/FloatingKeyboard | Opens on the deck page or lower half; clamped to its page | `FloatingKeyboard.clamp` pushes off the band; default centre of the whole screen | Default from the pose | iOS | S |
| D7 | components/StreamScreen (rotated), SettingsScreen | Outer display on its side: Settings and Apps as trailing cards | Full sheets | Trailing overlay card in `.outerLandscape` | iOS | M |

## A. Account and multi-user

| # | System file | The design specifies | Code today | Change | Platform | Size |
| --- | --- | --- | --- | --- | --- | --- |
| A1 | components/SignInScreen | **New** page: reasons, Sign in with Megawebs, Continue Without an Account; shown at the moment of need | Sign-in is a button in the account card/section (`ContentView.swift`, `HostSettingsPanel.swift:124-145`, branch `AccountSection`); `StreamClient+Remote.swift:243-278` runs `ASWebAuthenticationSession`. **New strings:** "Your plan on every device", "Your Macs on every device", "Your Mac signs in by itself" and their details, "Continue Without an Account" | Build the sheet; present it from gated rows | iOS, Mac | M |
| A2 | components/AccountSection | **New** rows: name, Macs and devices, Switch Account…, Delete Account…; identical on iPhone and Mac | iOS: email, badge, Refresh, Sign out. Mac `OverviewPane.swift:109-160` (`910f594`): email, `PlanBadge`, Refresh, Sign Out, `"Account & Plan"` + separate `"DuoDeck Pro"` section | One shared `"Account"` row set; `/v1/me` already returns the user; needs devices and delete endpoints on auth.megawebs.com | iOS, Mac, service | L |
| A3 | README Account | **New:** per-account saved Macs, groups, control decks and settings; signing out returns to the local set | `SavedMacs`, decks and `@AppStorage` settings are device-wide | Namespace stores by user id with a local default; migrate on first sign-in | iOS | L |
| A4 | README Account | **New:** saved Macs sync to the account's other devices | Not present | Sync the saved-Mac records (never keys) through the account service; re-pair per device | iOS, service | L |
| A5 | components/ProPlans | The gate: a DuoDeck Pro row badge with a lock on gated settings; opens SignInScreen or plan rows | `AuthSync.swift:85` `hasFeature` never called; branch `ProSection` lists features | Product decision; then wrap Remote access, Virtual display, Send audio | iOS, Mac | L |
| A6 | components/ProPlans | Plan rows as list rows with a checkmark; prices from the store; no purchase while `purchasesEnabled` is false | Not present | StoreKit 2 / RevenueCat when enabled | iOS, Mac | L |
| A7 | components/AccountSection | Sign Out confirms; handoff signs the Mac in and out with the phone | Handoff exists (`pushAuthHandoffToConnectedMacIfNeeded`, Mac `AppModel`); no confirmation | Add the dialog (N6) | iOS, Mac | S |
| A8 | components/AccountSection | Header "Account"; signed-out title "Not signed in" (**new string**) | `"Account & Plan"` / `"Megawebs account"` (`ContentView.swift`, `HostSettingsPanel.swift`, Mac `OverviewPane.swift`) | Rename | iOS, Mac | S |
| A9 | components/WebSiteScreen | The website's sign-in is the same service and words | `index.html` `<megawebs-auth-bar>`, "Sign in to check tier" | Keep; align the button to "Sign in with Megawebs" | Web | S |

## M. Mac host

| # | System file | The design specifies | Code today (branch `ab63d68`) | Change | Platform | Size |
| --- | --- | --- | --- | --- | --- | --- |
| M1 | README Color | One tint, #c4b5fd in dark; every other colour semantic | **Done for tint/PlanBadge in `910f594`:** `StatusCard.swift:8` uses `#C4B5FD`, `PlanBadge` uses `DuoDeckHostStyle.accentSoft`; note `DuoDeckHostStyle.ok/warn/danger/muted` (`StatusCard.swift:16-19`) hardcode hex instead of semantic system colours | Keep `#C4B5FD` and `PlanBadge`; swap custom hex status helpers for system semantic colours | Mac | S |
| M2 | components/MacWindow | Standard controls only; one `.glassProminent` button per window | `HomeWindow.swift:440` already; outer `.tint(DuoDeckHostStyle.accent)` at `HomeWindow.swift:82`, `SettingsPanes.swift:37`, `PairDeviceWindow.swift:217` tints `Toggle`s violet (R13) | Keep `Form`, `Toggle(.switch)`, `Picker`; drop switch tinting (R13) | Mac | S |
| M3 | components/AccountSection | Same section as iPhone | `OverviewPane.swift:109-160` (`910f594`) | With A2 | Mac | (in A2) |
| M4 | components/PairingCode | Expired code: faded QR, the reason, New Code prominent | `PairDeviceWindow.swift:520-522` replaces the QR with a glyph | Keep the faded code | Mac | S |
| M5 | components/MenuBarMenu | A fresh install matches a named quality | `HostConfig.swift:106-124` defaults match no preset ("Custom") | Default to Balanced values | Mac | S |

## W. Web

| # | System file | The design specifies | Code today (branch `ab63d68`) | Change | Platform | Size |
| --- | --- | --- | --- | --- | --- | --- |
| W1 | components/WebSiteScreen | Flat system grounds; no radial glow | **Done in `ab63d68`:** `body`, `.mac-canvas` (`#000000`), and `.phone-frame` (`#0f121c`) radial glows removed from `apps/web/public/styles.css` | Verified clean at `ab63d68` | Web | S |
| W2 | components/WebCard | Opaque cards, system radius 26, no hover lift, no unrequested shadows | **Mostly done in `ab63d68`:** `--bg-card` is opaque (`#ffffff` / `#151822`), `.glass-panel` blur and `.btn:hover` lift and `.bento-card` shadow removed; `--radius: 20px` and `.btn` `--shadow-sm` remain | Align `--radius` to 26 (`radius-lg`) and drop content shadows | Web | S |
| W3 | components/GlassButton | Buttons imitate the system's: tint fill with on-tint, or glass with a tinted label | `styles.css:259-263` fixed `#6d28d9` / `#ffffff`; `:1145-1146` white on `var(--accent)` in dark (`.mw-pro-pill`) | Use `--accent` / `--accent-ink` | Web | S |
| W4 | components/WebSiteScreen (preview) | The preview uses the session parts as designed (system key look, tinted toggled key) | `styles.css:607-700` custom dark-deck styling | Restyle | Web | M |
| W5 | tokens.json | The website's variables use the system values | `styles.css:11-62` `--bg #f7f8fa`, `--text #0b0d12`, `--muted #565e70`… | Map to the system colours; keep Instrument Sans (website only) | Web | M |

## New strings (not in the code today)

"Pick a window" · "{Mac} is connected. Choose what to show here." · "Starting the picture…" · "Last used" · "Not signed in" · "Your plan on every device" / "DuoDeck Pro follows your account." · "Your Macs on every device" / "Saved Macs sync to your other iPhone or iPad." · "Your Mac signs in by itself" / "Signing in here signs in the connected Mac." · "Continue Without an Account" · "Plan" · "Macs and devices" · "Switch Account…" · "Delete Account…" and its footer · "Sign out of DuoDeck on this iPhone and on {Mac}?" · "Delete this account? Your plan and synced Macs are removed from every device." · "Dragging · lift to drop" (trackpad hint, from version 1).

## Kept from the branch

Space constants (`DesignSystem.swift:8-17`), the native Macs list, the Duo page layouts for a session, `floatingGlass(in:)`, `GlassGroup`, sentence-case headers, the tour copy alignment.

## Features in code and their page

Unchanged from version 1 (`implementation-gaps.v1.md`, last table), with these renames: Button → GlassButton, IconButton → GlassIconButton, CodeField → TextField, AccountCard → AccountSection, ProGate → ProPlans, HostSettingsScreen → SettingsScreen; and these additions: IdlePane, SourcePicker, ChoiceDialog, SignInScreen.
