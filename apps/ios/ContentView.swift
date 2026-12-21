import SwiftUI
import Network
import StreamProtocol

struct ContentView: View {
    @StateObject private var client = StreamClient()
    /// Tells the host what this device sees, once a second while connected. Also covers the DEBUG
    /// harness's `-DuoDeckLive 1` session, which runs on this same client.
    @StateObject private var statsReporter = ClientStatsReporter()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        root.onAppear { statsReporter.attach(to: client) }
            // This window's sound: a scene in the background is not heard, though another keeps the app
            // active (inactive is still on screen: Control Center over it, a headless simulator).
            .onChange(of: scenePhase, initial: true) { _, phase in client.sound.setSceneForeground(phase != .background) }
    }

    @ViewBuilder private var root: some View {
        #if DEBUG
        if let spec = LayoutHarness.Spec.fromLaunchArguments {
            // The harness gets the app's own client so `-DuoDeckLive 1` can put a real session inside
            // the fake screen; without that argument it never touches it.
            LayoutHarness(spec: spec, live: client)
        } else {
            app
        }
        #else
        app
        #endif
    }

    /// The session (`macs/‹mac›/session`), a full-screen cover over Macs (A1): opened at the tap on a
    /// Mac's row or Connect, and by a session that comes up by itself (after a pairing, the automatic
    /// reconnect). Only the session closes it (its Macs button): a lost link stays in the cover, whose
    /// stage says Reconnecting… and then Did Not Answer.
    @State private var sessionOpen = false

    private var app: some View {
        ConnectScreen(client: client, sessionShown: sessionOpen, openSession: { sessionOpen = true })
            .fullScreenCover(isPresented: $sessionOpen) {
                StreamScreen(client: client)
            }
            .onChange(of: client.connected) { _, now in if now { sessionOpen = true } }
            // The one tint (D6): containers set none, so every switch stays system green.
            .tint(Color.accentColor)
            // The iPhone Duo's back screen: off, a copy of the Mac, or a trackpad behind the device.
            .modifier(BackScreenHost(client: client))
            // Tells MacMenuHub which window shows this session: the iPad's menu bar shows its menus while
            // it is the app's one window.
            .background(WindowSessionObserver(client: client))
            .onAppear {
                #if DEBUG
                SecondWindow.openFromLaunchArgument()   // -DuoDeckSecondWindow 1
                #endif
                client.startBrowsing()
                client.startRemote()                 // saved Macs without a key are cleared; DEBUG pairing arguments
                client.restoreMegawebsAccount()
                #if DEBUG
                client.connectFromLaunchArgument()   // -DuoDeckConnect host:port, for the off-Bonjour test hosts
                Self.orientFromLaunchArgument()      // -DuoDeckOrientation landscape|portrait
                #endif
                if client.connected { sessionOpen = true }
            }
            // duodeck://pair from the Camera, Messages or `xcrun simctl openurl`: a confirmation first.
            .onOpenURL { client.handleOpenURL($0) }
    }

    #if DEBUG
    /// `-DuoDeckOrientation landscape|portrait`: the normal app asks its window scene for that
    /// orientation at launch, so a phone simulator shows the real layout sideways, its safe areas
    /// included, with no hand on the simulator (the harness's fake screen has no insets).
    private static func orientFromLaunchArgument() {
        guard let raw = UserDefaults.standard.string(forKey: "DuoDeckOrientation") else { return }
        let mask: UIInterfaceOrientationMask = raw == "portrait" ? .portrait : .landscapeRight
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                print("orientation: \(raw) refused: \(error.localizedDescription)")
            }
        }
    }
    #endif
}

#if DEBUG

// MARK: - Layout harness (DEBUG only)

/// Renders `StreamScreen` at an exact point size so an iPad simulator can stand in for the iPhone
/// Duo's screens — 951×669 for the inner display sideways (open flat, or the book pose), 669×951
/// upright (open flat, or the laptop pose), 466×678 and 678×466 for the cover (the first guesses,
/// 1000×710, 710×1000, 500×710 and 710×500, still work as before).
///
/// Only a launch argument turns it on. The whole contract:
///
/// * `-DuoDeckLayout 1000x710` — required; the fake screen's size in points. At the Duo's four sizes
///   (951x669, 669x951, 466x678, 678x466) the fake screen has the safe area that display gives DuoDeck
///   (DuoPosture.displayInsets: the home indicator's 34 at the bottom; on the inner display the
///   status bar's strip, 84 pt at the right sideways and 82 at the top upright, but on the stream
///   screen upright with `-DuoDeckHinge half` or `flat`, which hides it; on the cover the camera's
///   84 pt strip, at the right upright and the left on its side); every other size has none, as
///   before. `-DuoDeckSafeArea T,L,B,R` sets it (`none` for none).
/// * `-DuoDeckHinge closed|half|flat` — stands in for the Duo's hinge (iOS 27.1's `onHingeChange`) and
///   its fold (the `.division` reserved region): `half` the fold in the way, 40 pt across the middle
///   of the fake screen's longer side (the book pose sideways, the laptop pose upright); `flat` the
///   same fold, open flat; `closed` none, as on the cover. Without it the harness knows no hinge,
///   on the Duo's simulator too, and every layout is what the size alone gives, as before.
/// * `-DuoDeckDrawer 1` — start with the app drawer open. This, `-DuoDeckScaleOpen 1` and `-DuoDeckSettings 1`
///   also work in a live session (the normal app with `-DuoDeckConnect`, and `-DuoDeckLive 1`), where each
///   opens 1.5 s after the stream screen shows, once the Desktop has started (StreamScreen); the Aa
///   ruler only while a window streams, so never over a synthetic host's Desktop.
///   `-DuoDeckDrawerSearch <text>`: the open drawer searches for that text with the keyboard up for its
///   field (in a live session the real keyboard), so a photo shows what the keyboard leaves in view.
/// * `-DuoDeckScaleOpen 1` — start with the Aa slider unfolded (as while a finger holds it), where Aa
///   can be used: while a window streams (`-DuoDeckActive desktop` or `none`: Aa dimmed, no ruler;
///   TextScale.selectable); `-DuoDeckScale 1.5` sets the scale it opens at (none, or 0.25, Off's place: Off).
///   `-DuoDeckScaleScript '<s> <scale|off>[; …]'`, in a live session, sets Aa's value s seconds in as the
///   ruler's release does, whatever streams (a synthetic host streams only its Desktop): the console's
///   `viewport: …` lines, and the host's `win.fitOff` in its `[1s]` lines for a scale then Off (issue #179).
/// * `-DuoDeckWindowMenu 1` — open the first thumbnail's traffic lights and keep them open.
/// * `-DuoDeckKeyboard 1` — start with the software keyboard shown: in the mock only the Keyboard
///   button lights (a real keyboard upsets the fake screen); under `-DuoDeckLive 1` and in the normal
///   app (with `-DuoDeckConnect`) the input view takes first responder half a second after the stream
///   screen shows, so the keyboard really comes up. A simulator shows it only while UIKit there
///   counts no hardware keyboard: a fresh one (Tests/keyrig's keys make it count one for good).
/// * `-DuoDeckKeyboardToggle <s>[,<s>…]` — at each of these seconds after the stream screen shows, the
///   keyboard toggles as the Keyboard button does (the Settings panel put away, then the input
///   view's first responder toggled): a stand-in for a tap, since no gate drives the UI. In the
///   normal app too, and in the mock (where a real keyboard then upsets the fake screen).
/// * `-DuoDeckHardwareKeyboard 1|0` — a hardware keyboard is attached, or not, for this run, whatever
///   GameController says (HardwareKeyboardMonitor; docs/hardware-keyboard-plan.md). A simulator's
///   GameController always counts the simulator's own keyboard, so without it the stream's input view
///   takes the keyboard by itself there (an empty input view: nothing drawn). The console says
///   "keyboard: …" for what the rule does, and "hwkey: usage 41 down via pressesBegan: to the Mac"
///   (or `keyCommand`) for every hardware key the input view sees.
/// * `-DuoDeckKeyProbe 1` — GameController's keyboard handler prints every key it sees as well
///   ("hwkey: usage 41 down via GameController"), beside UIKit's channels.
/// * `-DuoDeckEscViaCommand 1` — the input view hands a hardware Esc on from pressesBegan, as a device
///   that keeps it from there would, so its Esc key commands take it (UIKit's own dispatch).
/// * `-DuoDeckTurnAt <s>[,<s>…]` — at each of these seconds after the stream screen shows, the scene is
///   asked for the other orientation, a turn mid-session (an iPhone's; iPadOS's windowing refuses).
/// * `-DuoDeckInputTest 1` — with `-DuoDeckConnect` on this Mac's loopback (127.0.0.1, ::1, [::1] or
///   localhost), once per launch, in the portrait key row's and trackpad's own code: the key row
///   taps cmd, esc, shift and ctrl through its caps' action 1.0, 1.4, 1.8 and 2.0 s after it shows
///   (⌘esc goes out; shift and ctrl stay latched), then the trackpad checks that a touch at its
///   centre lands on it and strokes 60 pt right and 40 down (2.6 s), taps with shift and ctrl held
///   around the click (3.2 s) and scrolls five 8 pt steps (3.8 s); in every layout, the stream's
///   input view sends Esc and ⇧Esc through its key command's own action (4.4 s, only while it holds
///   the keyboard), a trackpad's two-finger scroll of 40 pt down with its coast (5 s) and a wheel's
///   30 pt up (7.2 s). Each event goes out as the
///   controls send it, and the console says what ran ("input test: …"). A synthetic host counts
///   what it gets as `in.dry` and posts nothing; a real host (DuoDeck.app, DuoDeckHost without
///   `--synthetic`) posts it on this Mac, and the test does not check which it reached: point it
///   only at a synthetic host, or put a relay that drops kind 8 (input) in front of the host.
/// * `-DuoDeckActive none` — start with nothing streaming (also `desktop`, or a window ID like `104`).
///   The mock otherwise starts on Code's window, as the boards draw it.
/// * `-DuoDeckIdiom pad` — draw a screen taller than wide and narrower than 600 pt as an iPad draws
///   such a window (the compact halves), not as a phone does (`DuoLayout.phoneArrangement`), so an
///   iPhone simulator can photograph it; `phone` the other way round. Also in the normal app.
/// * `-DuoDeckLive 1` — host the app's *real* `StreamClient` in the frame instead of the mock, so the
///   simulator can connect to a Mac over Bonjour at a Duo size. Not connected yet shows the normal
///   connect screen inside the frame. Without it nothing touches the network, exactly as before.
/// * `-DuoDeckHUD 1` — not a harness argument, but it combines with these: the fps / frame age / RTT
///   readout on the display view (see `DiagnosticsHUDView`). It works with or without the harness.
/// * `-DuoDeckConnect 127.0.0.1:PORT` — connect straight to that address, in the normal app and under
///   `-DuoDeckLive 1`. The synthetic test hosts (`DuoDeckHost --synthetic`, the bare `DuoDeckMenuBar
///   --synthetic`) stay off Bonjour, so this is how the simulator reaches them.
/// * `-DuoDeckMoveTest 1` — with `-DuoDeckConnect`: that session counts as a direct (AWDL) one, and a
///   second later the same address is listed as the Mac's network row, so the move to the network
///   runs for real (a second connection shows the same host in its first window list and takes the
///   session over once the fence is down; the host logs a second "Client connected" and the first
///   "Client left", and streams on). `refused` lists port 1 instead: each try is given up after
///   5 s and the session stays direct. `other:PORT` lists that port of the same address under the
///   same name: another synthetic host there is refused at its first window list (another launch)
///   and not tried again while it stays listed; the first host's own port, with `-DuoDeckConnect`
///   going through a proxy that delays each direction, moves once the fence has waited out the
///   proxy's round trip. `to:HOST:PORT` lists that address under the same name, read as
///   `-DuoDeckConnect`'s is (`to:[::1]:P` works too): the same host reached another way, so the
///   Settings panel's route word changes at the hand-over (from `127.0.0.1`, none, to this Mac's
///   `fe80::…%en0`, "Wi-Fi"). The console says what happened
///   ("discovery: …", "move to the network …", "session: …" for the route;
///   `xcrun simctl launch --console-pty`).
/// * `-DuoDeckWiredTest HOST:PORT` — a "Wired" row's dial goes to the cable first and falls back to
///   the row as listed; this puts that fallback under test. `-DuoDeckConnect`'s dial, any network
///   row's (each counts as Wired) and a move's under `-DuoDeckMoveTest` go to HOST:PORT first, with
///   the address they would have dialled as the fallback: `192.0.2.1:9` (never answers) gives way
///   after 2.5 s, `127.0.0.1:1` (nothing listens) at once, and the session comes up on the
///   address as before ("wired dial … dialing unconstrained" on the console).
/// * `-DuoDeckPathTest '<spec>'` — with `-DuoDeckConnect`: the session's Mac is listed as a network row
///   whose interfaces change on cue, so the session follows the best path for real
///   (`StreamClient.followBestPath`). The spec: `wifi=HOST:PORT cable=HOST:PORT` (where a dial to
///   the row's Wi-Fi and to its cable goes), then events `SECONDS:WHAT` from the first `.ready`:
///   `+cable` (the row gains anpi0), `-cable` (it loses it, and a session on the cable is reported
///   unsatisfied, as iOS reports a pulled cable), `cut` (it loses it, and a session on the cable is
///   closed at once), `close` (the session's connection closed at once, the row as it is: the Mac
///   evicting the device), `-row` (it loses it, nothing more), `mute` (pongs stop counting),
///   `-wifi`, `+wifi`. A `cable=` that never answers (`192.0.2.1:9`), refuses (`127.0.0.1:1`) or
///   is another synthetic host fails each move to the cable (tried less often each time, and
///   another host's listing not again). `direct` counts the session as one over AWDL, so the row
///   is where the move from AWDL takes it. With the iPad on this Mac's cable, this Mac's own
///   `fe80::…%en14` reads "Wired" and `fe80::…%en0` "Wi-Fi": `-DuoDeckConnect fe80::…%en0:PORT
///   -DuoDeckPathTest 'wifi=fe80::…%en0:PORT cable=fe80::…%en14:PORT 3:+cable'` moves the session to
///   the cable 2 s after the cable is listed, and the host logs "Client connected: …%en14" and
///   "Client left: …%en0". The console says what happened ("path: …").
/// * `-DuoDeckSettings 1` — start with the Settings panel open (a real Mac's state under `-DuoDeckLive 1`).
/// * `-DuoDeckSettingsEnd 1` — with `-DuoDeckSettings 1`: the panel's rows start scrolled to their end,
///   so a photo of a short screen shows the last groups (Direct Wireless, Away from home, This
///   iPad, Take the Tour). `-DuoDeckSettingsScroll gestures` starts them at the This iPad group
///   instead (its switches and rows, which the footnotes under them push out of the end's view on a
///   short screen), `-DuoDeckSettingsScroll sound` at the Send Audio row, `-DuoDeckSettingsScroll mute` at
///   the Mute row under Send Audio, `-DuoDeckSettingsScroll reverse` at its Reverse Scrolling switch, and
///   `-DuoDeckSettingsScroll hold` at its Hold to Show Window Controls stepper.
///   `-DuoDeckSettingsScroll clipboard` at the clipboard's Paste row (it and the group's footnote, which
///   a short screen's `gestures` leaves under the two switches above them).
/// * `-DuoDeckSettingsCase <case>` — what the mock Mac's settings look like: `default` (DuoDeck.app),
///   `cli`, `software`, `custom`, `vdproblem`, `vdstream`, `legacy`, `pending`, `timeout`,
///   `direct`, `directlink` (connected over it), `nodirect` (a host without it), `wired` or
///   `noroute`; and for the Away from home group, away from home: `remote` (through Tailscale,
///   48 ms, saved: "Paired"), `remoteinternet` or `remoteslow` (the slow-link callout); at home:
///   `remotepair` (over a plain door, not saved: Pair This iPad…), `remoteoff` (the footnote only)
///   or `noremote` (no kind 18: no group); pairing at home, a session over TLS: `paired`
///   (saved: "Paired", Remote Access on), `pairedoff` (the same with Remote Access off) or
///   `openpair` (not saved, on a Mac that lets any device in, Remote Access off: Pair This iPad…);
///   away from home and the link (docs/remote-bundle-plan.md): `away` (the away quality runs:
///   "Away: Low · Standard"), `awaymixed` (a device at home keeps the home quality), `awayhome` (at
///   home: the footnote says what runs away), `linkbehind` (the callout and its button), `linkmixed`
///   (the callout without one), `linklow` ("even at Low") and `linkstalled` (no callout: stalled is
///   the Mac's alone) (see `MockCatalog.SettingsCase`). The mock answers a pick after 0.35 s. The
///   session's route, the readout's last word: Wi-Fi, except `directlink` (Direct), `wired`
///   (Wired), `noroute` (none, as a connection whose path says nothing), and `remote`,
///   `remoteinternet`, `remoteslow` and the away and link cases but `awayhome` (none: the route line
///   under it says how instead).
/// * `-DuoDeckLinkLine behind` — the mock Mac reports this connection's link behind, whatever the
///   settings case: the stream screen's line shows (the panel closed; with it open, the callout).
/// * `-DuoDeck.trackpadGestures 0` — not a harness argument either: this device's switch for
///   three-finger gestures (the Settings panel's last group, This iPad) off for one run, in the
///   normal app too. The mock Mac takes gestures (`WindowList.gestures` 1) in every settings case
///   but `legacy`, whose group then says to update DuoDeck on the Mac.
/// * `-DuoDeck.thumbnailHold 0.3` — not a harness argument either: how long a window's thumbnail is held
///   before its lights show and it can be dragged (ThumbnailHold, issue #113; the Settings panel's This
///   iPad group, 0.2 to 3 s, 0.5 s unless changed) held at 0.3 s for one run, in the normal app too (the
///   stepper's changes are saved for the next run; this one keeps 0.3). The console says
///   "thumbnails: hold 0.3 s" when a bar's thumbnails first read it and at each change.
/// * `-DuoDeck.shareClipboard 0` — not a harness argument either: this device's Share Clipboard (the
///   Settings panel's This iPad group) off for one run, in the normal app too. The mock Mac shares its
///   clipboard (`WindowList.clipboard` 1) in every settings case but `legacy`, whose group then has no
///   clipboard rows. `-DuoDeckClipboardChip 1` offers the clipboard's chip over the mock's stream (as
///   after a copy on this device; it stays), and `-DuoDeckClipboardNote sent|long|notsent|pasted` shows a
///   Paste's note in its place and under the group's Paste (`pasted`: "Pasted on ‹Mac›.", the note
///   after ⌘V; docs/clipboard-plan.md).
/// * `-DuoDeckMacLocked 1|2|unlocking` — the mock Mac's screen is locked (1) or it is switched to another
///   user (2) (docs/locked-mac-plan.md): its list has no windows, apps or clipboard and says `locked` (and
///   `offConsole` for 2), its placeholder streams as the Desktop, the cover over the stream says why
///   (`LockedMac.title` and `detail`), and the Apps drawer and the Settings panel's header show the line
///   ("Mac mini is locked. Unlock it to see its windows."); `unlocking` shows the cover's "Unlocking…". A
///   live session against a locked test host (DUODECK_TEST_LOCKED=1, or DUODECK_TEST_LOCKED_FILE holding 1 or
///   2) shows the same.
/// * `-DuoDeck.pasteRightAway 0` — not a harness argument either: this device's Paste on ‹Mac› Right Away
///   (the This iPad group, under Share Clipboard) off for one run, in the normal app too: a Paste's
///   receipt then presses no ⌘V on the Mac, and the chip, the note and the group's footnote say what
///   they said before paste right away ("Then press ⌘V there."). `-DuoDeckPasteDelay <s>` (DEBUG) sends
///   that ⌘V s seconds after the receipt instead of ClipboardPolicy.pasteDelay (0: right behind it),
///   for the race between it and the Mac's write of the text (docs/clipboard-plan.md, "Paste right
///   away").
/// * `-DuoDeck.largerPicture 1` — not a harness argument either: this device's Larger Picture switch
///   (the Settings panel's This iPhone group; docs/larger-picture-plan.md) on for one run, in the
///   normal app too. A phone held upright then has, while a window streams, no thumbnails, the
///   picture's room down to the keyboard's estimated top less the rows (PhonePortraitLayout), and the
///   Menus button in row 1; with the Desktop or nothing streaming (`-DuoDeckActive desktop|none` in the
///   mock, whose default is a window) the usual arrangement, and the console's `larger picture: the
///   switch on, the Desktop streams: the standard arrangement` says so.
///   `-DuoDeckVideoSize 848x844` gives the mock's frame another shape (2800x1800 otherwise), so the
///   pane at the top of that room can be drawn as a window the Mac fitted to it, or a taller one.
///   `-DuoDeckLargerPictureToggle <s>[,<s>…]` switches it at those seconds after the stream screen
///   shows, as the Settings panel's switch does (saved; leave out `-DuoDeck.largerPicture`, which would
///   hold it), so a live run shows the one new viewport each switch sends.
/// * `-DuoDeckAXDump <s>` — `s` seconds after the stream screen shows, the console lists its
///   accessibility elements in the order the accessibility tree hands them to VoiceOver ("ax: 1
///   Open the app list (33,463 55×50)"). SwiftUI builds that tree only for an assistive technology:
///   on a private simulator, `xcrun simctl spawn UDID defaults write com.apple.Accessibility
///   ApplicationAccessibilityEnabled -bool true` first. In the mock and the normal app.
/// * `-DuoDeckVoiceOver 1` — the Settings panel acts as if VoiceOver were on: the This iPad group's
///   footnote says VoiceOver keeps three fingers and its rows do the gestures instead (they are
///   accessibility actions whether or not it is on).
/// * `-DuoDeckScanOverlay 1` — the stream screen under Pair This iPad…'s overlay (a drawn viewfinder).
///   `-DuoDeckOverlayLine asking|shown|openonmac|locked|noanswer`: the line under its title over a
///   session at home that speaks TLS, as the Mac's answer to the overlay's ask sets it
///   (DiscoveryPolicy.overlayLine; the mock never asks). Under `-DuoDeckLive 1` the overlay opens over
///   the live session as soon as it connects, and asks its Mac as Pair This iPad… does.
/// * `-DuoDeckNoAutoDesktop 1` — (also in the normal app) the device never picks the Desktop by
///   itself: a live gate's session streams nothing, so no host encodes while it runs.
/// * `-DuoDeckMacMenu <case>` — the mock Mac's menus (docs/menu-bar-plan.md §7.8; see
///   `MockCatalog.MenuCase`): `code` (the default: VS Code's ten, File with shortcuts, sections, a ✓,
///   a disabled item and Open Recent ▸, Code › Settings ▸ Themes ▸ three deep, View › Appearance
///   with a mixed mark), `blender` (Blender and Window), `long` (a Window menu of 300 windows, and a
///   History of 600: 500 rows and "100 more on the Mac"), `stale` (every menu disabled under "Code
///   isn’t responding."), `noaccess` (the Accessibility note, no menus), `none` (no Menus button),
///   `slow` (each menu answered after 1.5 s, UIKit's placeholder meanwhile), `timeout` (never
///   answered: "Mac mini didn’t answer. Open the menu again." after 4 s) or `refuse` (every choice
///   refused). The mock answers a menu and a choice 0.2 s after it is asked. Ignored with
///   `-DuoDeckLive 1`, whose session has the Mac's own menus.
/// * `-DuoDeckMenusOpen 1` — the Menus button's pull-down opens after launch, as a tap opens it
///   (`performPrimaryAction`, iOS 17.4); `-DuoDeckMenusOpen 'File'` or `'Code/Settings'` opens it on
///   that menu's own items instead, each level fetched on the way as a tap on it would fetch it;
///   `-DuoDeckMenusAt <s>` opens it `s` seconds after the button shows (not 0.8), and
///   `-DuoDeckMenusCloseAfter <s>` dismisses it `s` seconds later, as a tap outside it would.
///   `-DuoDeckMenuPress 'File/Save'` chooses that item once the first top level is in, as a tap would
///   (the menus on the way fetched, the kind 25 sent). Both run once per launch, in the normal app
///   and under `-DuoDeckLive 1` too, but only on the mock's menus or the test app's: against a
///   synthetic host started with DUODECK_TEST_MENU_PID, dialled by `-DuoDeckConnect` to a loopback
///   address, whose window list gives no version and whose top level is menufixture's
///   (`-DuoDeckMenuPress 'Probe/Set Label A'`; `StreamClient.menuHarnessRefusal`). Against anything
///   else they print "refused" and open and choose nothing: on a real Mac a choice would be made in
///   whatever app it streams. A headless run cannot tap; these stand in for the taps.
/// * The iPad's menu bar (iPadOS 26), in the normal app too: `-DuoDeckMenuBarLayout perMenu|replace|one`
///   (where the Mac's menus go, the plan's Q1, for one run), `-DuoDeckMenuDump 1` (the main menu's
///   root after each build, on the console), `-DuoDeckMenuBuildTwice 1` (the insertion made twice in
///   one build: the second inserts nothing), `-DuoDeckMenuNoView 1` (View removed before the
///   insertion) and `-DuoDeckSecondWindow 1` (a second window opens 2 s after launch: with two, the bar
///   gets none of the Mac's menus). The console's "menus: …" and "menubar: …" lines say what
///   happened.
/// * `-DuoDeckPointer <state>` — the pointer sprite in one of docs/pointer-visibility-plan.md's states,
///   over the mock's 2800×1800 frame, drawn as a dim rectangle so a photo shows where the frame is
///   (the mock never streams): `mac@0.40,0.30` (the Mac has the pointer, over the stream: its arrow
///   in every layout), `device@0.62,0.55` (this device's trackpad: its arrow in portrait only),
///   `hidden` (the Mac has it, off the stream: none) or `pencil@0.50,0.50` (this device's Pencil:
///   none, unless `-DuoDeckPencilPointer 1`, Q2's flip, draws it in every layout). Ignored with
///   `-DuoDeckLive 1`, whose session shows the real thing.
/// * `-DuoDeckZoom 'S@X,Y[; T S@X,Y …]'` — the picture's pinch zoom (StreamZoom, issue #65), in the mock
///   and live, and in the normal app: at T seconds (1 without one) one pinch step of factor S about that
///   fraction of the picture's pane (its middle without one), then the lift's settle: `2.5@0.3,0.4; 3
///   0.1` zooms in, then pinches all the way out. The console's "harness: -DuoDeckZoom …" line gives the
///   zoom.
/// * `-DuoDeckInputScript '<t> <step>; …'` — with `-DuoDeckLive 1` only: input for the simulator gates,
///   which have no finger (`InputScript`): `t` is seconds since the session's first window list, and
///   a step is `down`, `pad DX,DY`, `lift`, `click` or `padscroll DX,DY` on the portrait pad, `tap
///   X,Y` (a frame fraction) or `drag DX,DY` on the stream, `key USAGE` (a hardware key), `type TEXT`
///   (the on-screen keyboard's typing) or `row USAGE` (a key of the portrait key row), `esc [MODS]`,
///   `scroll DX,DY`, `wheel DX,DY`, `keyboard
///   attach|detach` or `orient landscape|portrait` (InputScript has them all). The console says
///   "input script: …" at each.
///   It runs only when the session was dialled by `-DuoDeckConnect` to a loopback address and the
///   host's first window list has no version
///   (DuoDeck.app's always has, and would post the input to this Mac): else "input script: refused:
///   …" and nothing is sent. Point it only at `--synthetic` hosts.
/// * `-DuoDeckSettingsScript '<t> <step>; …'` — the Settings panel's controls for the simulator gates,
///   in the normal app too: `set K=V[,K=V]` (a control's change), `suggestion` (the link
///   callout's button), `paste TEXT` (the clipboard's Paste with TEXT, as the system's Paste control
///   hands it over, and with Paste on ‹Mac› Right Away on the ⌘V after its receipt) or `disconnect`
///   (the panel's Disconnect: with tiles on, the fresh keyframe first), `t` seconds after the
///   session's first window list, under `-DuoDeckInputScript`'s guard (a session dialled to a loopback
///   address whose host sends no version: never DuoDeck.app).
///   The console says "settings script: …" (`SettingsScript`).
/// * `-DuoDeckMoveHomeTest to:HOST:PORT|refused|other:PORT` — with `-DuoDeckDialSaved 1`: a second after the
///   remote session's first window list, its saved Mac is listed as a network row with its Mac ID
///   (named "‹Mac› (home test)", so DuoDeck.app's own row on this Mac never hides it) at a home door that
///   speaks TLS, so the move home runs for real against `DuoDeckHost --synthetic --remote --pairing`
///   with DUODECK_TEST_REMOTE_ORIGIN=vpn (one identity for both doors, DUODECK_TEST_REMOTE_DIR), dialed
///   pinned to the saved Mac's key, never plain: `to:` the host's home door, `refused` port 1 of the
///   remote session's host (each try fails), `other:` another synthetic host (another launch, or
///   another key). `-DuoDeckDialSaved remotely` dials the first saved Mac as Connect Remotely does (a
///   session that never moves home). The console says "remote: …".
/// * `-DuoDeckConnectCase <case>` — show the connect screen instead, in a discovery state: `looking`,
///   `hint` (nothing listed: the hint and Search Nearby), `nearby` (a Wi-Fi row and Direct
///   rows), `methods` (a row ending in each word: Wired, Wi-Fi, none, Direct, and long names) or
///   `denied` (Local Network access denied: the status says what to do, no hint); `update` (a Mac
///   refused this version: "Update DuoDeck on your iPad to keep using Mac mini. It needs version 1.2
///   or later." as the status line above a Wi‑Fi row, and "Update DuoDeck in the App Store" under it
///   when `-DuoDeckAppStoreURL https://apps.apple.com/app/id000000000` gives the link an address) or
///   `notice` (a goodbye reason this build does not know: the Mac's two-line message, no link);
///   or remote access's: `remote` (Remote rows), `addmac`, `addcode`, `addcodeerror`, `pairing`,
///   `remotedial`, `remotefail` (with `-DuoDeckRemoteFailure vpnoff|timeout|timeoutip|refused|dns|
///   wrongmac|revoked|notduodeck|gaveup|quit|removed|remoteoff`), `camera` (refused) or
///   `externalpair` (an outside link's confirmation); or pairing at home's
///   (docs/home-pairing-plan.md §7.9): `homerows` (a saved Wi-Fi row, "Not paired", an unpaired
///   "Wired" over the cable, a Wired row through a USB Ethernet adapter reading "Not paired", an
///   open door's row reading "Not paired", "Update DuoDeck", and long names), `homeasking` (a tap's ask: "Pairing with Mac mini…", the row
///   lit), `homecard` (the home card, scanning), `homecode` (its typed path), `homecodeerror` (a
///   wrong code), `homelocked`, `homeopenonmac`, `homerevoked`, `homecabledone`, `homeolder` (a tap
///   on an "Update DuoDeck" row) or `pairingrequired`; or `asleep` (issue #69: a saved Mac's row stays
///   listed and the automatic reconnect's dials of it have not connected: "Mac mini isn’t answering.
///   It may be asleep. DuoDeck keeps trying, or tap it to try now."); or `tiles` (issue #116: the Macs as
///   tiles, six of them in Home, Work and Other: the Mac mini twice, its Wired row taken for it by its
///   name and its Remote row, showing its one picture (ConnectionList.tileMac), two more saved Macs with
///   a picture each, and two with the placeholder, the Office iMac (not saved) and the Mac mini (2) (no
///   picture kept); the mock's groups unless `-DuoDeck.macGroups` gives others, and its pictures 208×132
///   unless `-DuoDeckVideoSize WxH` gives them that shape, 320 pt wide as a session's end keeps them).
///   Ignored with `-DuoDeckLive 1`. The
///   mock never browses; Search Nearby and a row's tap only change what it shows (see
///   `MockCatalog.ConnectCase`).
/// * `-DuoDeckBrowserFail N` — in the normal app and under `-DuoDeckLive 1`: each of the first N network
///   browsers is reported failed with kDNSServiceErr_DefunctConnection (-65569) half a second after it
///   starts, as iOS reports a suspended app's, so the browser is made again after 1, 2, 4… s
///   (DiscoveryPolicy.rebuildBrowser): the simulator's browsers use the Mac's own mDNSResponder, which
///   never makes an app's connection defunct. The console says what happened ("browser: …"; the return
///   from the background makes the network browser again too, and the nearby one if it runs, "browser:
///   rebuilt … (back from the background)"), and the automatic reconnect its dials ("reconnect: …").
/// * `-DuoDeckLayerFail <s>[,<s>…]` — in the normal app and under `-DuoDeckLive 1`: at each of these seconds
///   after the launch's first picture, a frame that cannot decode goes onto the display layer, so the
///   picture's recovery runs for real (issue #101): the layer's own notification, the flush, the one
///   ask for a keyframe (kind 44, KeyframeRecovery; a repeat within 10 s waits 4, 8, 16, then 32 s
///   from the last ask, "the ask waits N s for the spacing") and the Mac's keyframe. The console says what happened
///   ("display: the picture was interrupted …", "keyframe: … asked the Mac for a keyframe", "display:
///   the picture is back, N ms after it was interrupted"), and the host "Keyframe for ‹device›: its
///   picture was interrupted." A synthetic host with `DUODECK_TEST_STILL_AFTER=<s>` stands in for a
///   still window, whose picture comes back only through that ask; with `DUODECK_TEST_KEYFRAME_IGNORE=<n>`
///   it ignores the first n asks, as a Mac from before kind 44 ignores every one, and the device asks
///   again once its keyframe is overdue ("keyframe: no keyframe 4.0 s after the last ask; asked
///   again").
/// * `-DuoDeckKeyframeLost <n>` — with `-DuoDeckLayerFail`: the first n keyframes that end a wait after an
///   interruption are thrown away by the layer's flush, as though the layer still read failed when they
///   came (as it can while another app holds the decoder): the console's "flushed with the keyframe it
///   waited for", the picture counted back and lost again, and the next ask a repeat's 4 s later.
/// * Pairing at home, in the normal app and under `-DuoDeckLive 1` (§7.9): `-DuoDeckServiceType
///   _duodecktest._tcp` (the browsers look for that type: a test host registered with
///   DUODECK_TEST_SERVICE_TYPE is a real row, and no real Mac is; the Debug build's Info.plist
///   declares it); `-DuoDeckHomeDoor paired|open|plain` (what a `-DuoDeckConnect` address counts as: an
///   address has no TXT record; `paired` is the one saved Mac when exactly one is saved, else an
///   unsaved Mac whose door asks for pairing); `-DuoDeckForgetHomeTLS 1` (dial an older DuoDeck.app
///   plainly again); `-DuoDeckCableTest 1` (this device's path counts as the USB cable for the ask);
///   and for the gates, which drive no UI: `-DuoDeckTapRow <name prefix>` (taps that row once, as soon
///   as it is listed), `-DuoDeckHomeCode <digits>` and `-DuoDeckHomeLink <duodeck://pair…>` (typed into, or
///   scanned by, the home card once the Mac shows its code), `-DuoDeckOverlayCode <digits>` (Pair This
///   iPad… with that code, once, over a session at home over TLS).
/// * Real pairing, in the normal app and under `-DuoDeckLive 1` (not the mock): `-DuoDeckPairURL
///   '<duodeck://pair…>'` pairs with that link at launch, without the confirmation, at the link's own
///   addresses only, as Add a Mac… does (a link with none, a home-only one, pairs nothing): a
///   confirmed link tries the home rows first, which the gates reach with `-DuoDeckTapRow` and
///   `-DuoDeckHomeLink` above; `-DuoDeckPairCode
///   <12 digits> -DuoDeckPairAddress host:port` the typed path; `-DuoDeckDialSaved 1` dials the first
///   saved Mac as a tap on its Remote row would; `-DuoDeckForgetMacs 1` clears the saved Macs and
///   this device's key; `-DuoDeckDeviceKeySE 1` makes and uses a Secure Enclave device key under its
///   own tag (R0-a: a real device only, the simulator has no Secure Enclave);
///   `-DuoDeck.savedMacs '<JSON>'` seeds the saved Macs for one run (never written; `'[]'` empties);
///   `-DuoDeckRemoteRoute vpn|internet` makes a remote session to a test host on loopback count as
///   one through Tailscale or over the internet (the 60 fps request, the slow-link callout), and
///   `-DuoDeckScreenFPS 120` makes the simulator's screen count as a 120 Hz one (also in the mock).
/// * `-DuoDeck.directWirelessMacs '("Mac mini")'` — not a harness argument either: the device's saved
///   memory of Macs seen with Direct Wireless on, which a launch argument sets for one run (`'()'`
///   empties it), in the normal app and under `-DuoDeckLive 1`. Unlike `-DuoDeck.savedMacs`, what the
///   run learns is still saved.
/// * `-DuoDeck.connectionStyle tiles|list` and `-DuoDeck.macGroups '{"HOMEPAIRING6":"Home"}'` — not harness
///   arguments either: the connect screen's arrangement and the saved Macs' groups (ConnectionList),
///   by Mac ID, for one run, in the mock, under `-DuoDeckLive 1` and in the normal app. Without either, and
///   with nothing stored, the arrangement is tiles, the default since 2026-10-27
///   (ConnectionList.defaultStyle); `-DuoDeck.connectionStyle list` shows the list as main did by default.
///   `-DuoDeck.macGroups` writes nothing back (`'{}'` empties). A launch argument outranks what the app
///   saves, so under `-DuoDeck.connectionStyle` the switch beside the title changes nothing until the next
///   run: to try the switch, write the default instead (with DuoDeck not running, `plutil -replace
///   DuoDeck.connectionStyle -string list "$(xcrun simctl get_app_container <udid> com.agentsai.duodeck
///   data)/Library/Preferences/com.agentsai.duodeck.plist"`; a `simctl spawn … defaults write` never reaches
///   the app), or let `-DuoDeckStyleToggleAt <s>[,<s>…]` toggle it at
///   those seconds after the connect screen shows, as the switch does (it stores the choice; the
///   console says "connect: tiles → list at 4.0 s, …", and "connect: tiles (DuoDeck.connectionStyle unset)"
///   as each connect screen shows). With tiles, a saved Mac's session that ends keeps its picture in
///   Library/Caches/DuoDeckPreviews (none is taken while the list shows, which hides the kept ones and keeps
///   their files until tiles come back: ConnectionList.previewPlan, StreamClient.syncPreviews): the session's
///   last keyframe, decoded (KeyframePicture), never a snapshot of the screen, and Disconnect asks the
///   Mac for a fresh one first (kind 44, every Mac) and waits up to 300 ms for it; the console's `tiles:`
///   lines say what came of it.
/// * Versions, in the normal app too: `-DuoDeckHelloVersion <v>` is the version this device's hello
///   (kind 23) gives, for a host's device floor under test (`DUODECK_TEST_MIN_DEVICE_VERSION`);
///   `-DuoDeckAppStoreURL <https url>` is the App Store link's address while DuoDeckLinks has none.
/// * The first-run tour (TourPolicy, TourOverlay), in the mock, under `-DuoDeckLive 1` and in the
///   normal app. Without one of these no Debug build ever shows it by itself, so every other photo
///   and live test looks as it did; Release and TestFlight builds always follow its rule.
///   `-DuoDeckTourState fresh|landscape|done|skipped|saved` turns the automatic tour on: `fresh` is
///   nothing seen, `landscape` the sideways steps seen (an upright size shows the laptop card),
///   `done` all of it, `skipped` Skip tapped, each for this run only and never written; `saved`
///   reads and writes `DuoDeck.tourSeen`, `DuoDeck.tourSkipped` and `DuoDeck.tourVersion`, as a Release build
///   does: a memory of an older tour version, or of none, is cleared once and stored with this one
///   (TourPolicy.upgraded, the console's "tour: memory of … cleared"). Without `saved` no Debug build
///   writes `DuoDeck.tourVersion`, so none uses up the tour's showing once more that a TestFlight or
///   App Store build gives. In the mock the picture counts from launch. Each card's rows, and what
///   they looked at (TourFeatures), are a "tour: card …" line. `-DuoDeckTour
///   touch|bar|sharing|settings|laptop` starts the tour
///   at that step as Take the Tour shows it (every step of the layout, from that one; a step the
///   layout lacks starts at the first), with no beat, at the first picture. Stand-ins for what the
///   gates may not do: `-DuoDeckTourPress next@S|skip@S` presses Next (Done on the last card) S
///   seconds after each card appears, or Skip once; `-DuoDeckTourActivityAt S` is a touch S seconds
///   after the picture of the app run's first session (the automatic reconnect's session after
///   it gets none); `-DuoDeckTakeTourAt S` opens the Settings panel S seconds after the picture and
///   presses its Take the Tour a second later; `-DuoDeckTourVoiceOver 1` gives the run and its words
///   as under VoiceOver. The console says what happened ("tour: …").
/// * `-DuoDeckOrientation landscape|portrait` — the normal app only: asks the window scene for that
///   orientation at launch (a phone simulator sideways, with its real safe areas). The Duo's inner
///   display refuses it (UISceneErrorDomain 101): fold and turn its simulator with Tests/duorig.
/// * The Mac's sound (docs/audio-plan.md §7.8): the Settings panel's two switches, Send Audio (the
///   Mac's, for every device) and Mute right under it (this device's own). In the mock: `-DuoDeckSound
///   on|muted` makes the mock Mac send its sound and this device play it or have it muted (Mute off or
///   on; the mock plays nothing), and `-DuoDeckSettingsCase sound|soundoff|soundnote|nosound` the Send
///   Audio row on, off, on with the Mac's note (why no sound comes), or a Mac without sound (the row
///   disabled, "Update DuoDeck…", no Mute). In the normal app and under `-DuoDeckLive 1`: `-DuoDeckSoundSink
///   manual|device` (the engine renders offline and opens no output device, the simulator's default
///   in every build, or it plays to the output; `device` in the simulator plays through the Mac's
///   speakers: never in a gate), `-DuoDeckSoundVolume 0` (the player's volume, a second guard),
///   `-DuoDeckSoundToggle <s>[,<s>…]` (Mute flipped at those seconds after the stream screen shows, as
///   a tap on the switch would) and `-DuoDeckSoundSwitchAt <s>` (Mute on, then off a second later);
///   `-DuoDeckSettingsScript`'s `set sendAudio=1` is the Send Audio switch. The console's "audio: …"
///   lines say what happened: the format, the engine and its latencies, a line a second while sound
///   plays (how far it trails the picture, the need, late packets, the error, frames added and
///   dropped, jumps, duplicates), and in manual rendering where each click of a synthetic host's test
///   tone was heard, against where it was placed and when it was due.
///
/// A fake screen too wide for the simulator but fitting on its side (1133×744 on an iPad Pro 13"
/// held upright) is drawn a quarter turn clockwise: rotate the screenshot back
/// (`sips -r 270 shot.png`). Touches follow the rotation. One that fits neither way (the Duo's
/// 710×1000 on an iPhone) is drawn scaled down to fit, upright or turned, whichever is larger
/// (`Fit`); only the drawing shrinks, the stream screen still lays out at the fake size, and the
/// console says so ("harness: 710x1000 drawn at 0.62"). A fake screen that reaches into the
/// simulator's own safe area (a phone's whole container on that phone: 440x894 on an iPhone 18 Pro
/// Max, 402x812 on an 18 Pro) passes the stream screen the simulator's bottom inset, which it
/// ignores, so the trackpad runs past the fake screen's bottom edge: photograph such a size on a
/// larger simulator, or in the normal app.
///
/// Console lines for the gates, in the harness and the normal app alike: `viewport: 386×241 pt,
/// scale off, 60 fps` for each viewport the stream screen sends the Mac (StreamScreen); on a phone
/// held upright `trackpad: 412×389 pt, vertical span 257.5 pt` whenever the pad or its span changes,
/// and `keyboard: up, 320 pt tall, its top at 574 pt in the stream screen; the key row ends 10 pt
/// above it, …` each time the software keyboard moves (PortraitStreamScreen).
///
/// Launch arguments land in `NSArgumentDomain`, which is not persisted, so a normal launch is
/// exactly the app it was before. None of this is built in Release.
///
/// The fake screen is a fixed frame centred on black with a 1 pt #333 ring so its bounds are
/// visible in a screenshot. The ring sits *outside* the frame, so the interior is exactly W×H.
/// The container ignores the safe area, and since the frame is centred and smaller than the
/// device's safe area, the iPad's own insets never reach `StreamScreen`: the fake screen behaves
/// like a device screen with zero insets.
struct LayoutHarness: View {
    struct Spec {
        let size: CGSize
        let drawerOpen: Bool
        let keyboardShown: Bool
        let scaleOpen: Bool
        let textScale: Double?
        let live: Bool
        /// What the mock should be streaming. Ignored when `live`.
        let mockActive: StreamSource
        let settingsOpen: Bool
        /// The mock Mac's settings. Ignored when `live`.
        let settingsCase: MockCatalog.SettingsCase
        /// The connect screen in a discovery state, instead of the stream screen. Ignored when `live`.
        let connectCase: MockCatalog.ConnectCase?
        /// The stream screen under the pairing overlay.
        let scanOverlay: Bool
        /// The mock Mac's menus. Ignored when `live`, whose session has the Mac's own.
        let macMenu: MockCatalog.MenuCase
        /// The mock's pointer state (`-DuoDeckPointer`), and Q2's flip (`-DuoDeckPencilPointer 1`). Ignored
        /// when `live`.
        let pointer: String?
        let pencilPointer: Bool
        /// The Duo's hinge stand-in (`-DuoDeckHinge`), nil for none; the fake screen's safe area.
        let hinge: DuoPosture.Hinge?
        let insets: EdgeInsets?

        /// What the screens read of the hinge here: the stand-in, or nothing (never the device's:
        /// without `-DuoDeckHinge`, a stand-in of no hinge and no fold, so that the Duo simulator's own
        /// fold, which DuoPosture.read goes by before a hinge is reported, never reaches the screen).
        var duoEnvironment: DuoEnvironment {
            guard let hinge else { return DuoEnvironment(hinge: .unknown, source: .standIn(nil)) }
            return DuoEnvironment(hinge: hinge, source: .standIn(hinge == .closed ? nil : DuoPosture.standInFold(size)))
        }

        static var fromLaunchArguments: Spec? {
            let defaults = UserDefaults.standard
            guard let raw = defaults.string(forKey: "DuoDeckLayout") else { return nil }
            let parts = raw.lowercased().split(separator: "x")
            guard parts.count == 2,
                  let width = Double(parts[0]), let height = Double(parts[1]),
                  width > 0, height > 0 else { return nil }
            return Spec(size: CGSize(width: width, height: height),
                        drawerOpen: defaults.bool(forKey: "DuoDeckDrawer"),
                        keyboardShown: defaults.bool(forKey: "DuoDeckKeyboard"),
                        scaleOpen: defaults.bool(forKey: "DuoDeckScaleOpen"),
                        textScale: defaults.double(forKey: "DuoDeckScale") > 0 ? TextScale.scale(at: defaults.double(forKey: "DuoDeckScale")) : nil,
                        live: defaults.bool(forKey: "DuoDeckLive"),
                        mockActive: mockActive(defaults.string(forKey: "DuoDeckActive")),
                        settingsOpen: defaults.bool(forKey: "DuoDeckSettings"),
                        settingsCase: MockCatalog.SettingsCase(rawValue: defaults.string(forKey: "DuoDeckSettingsCase") ?? "") ?? .default,
                        connectCase: MockCatalog.ConnectCase(rawValue: defaults.string(forKey: "DuoDeckConnectCase") ?? ""),
                        scanOverlay: defaults.bool(forKey: "DuoDeckScanOverlay"),
                        macMenu: MockCatalog.MenuCase(rawValue: defaults.string(forKey: "DuoDeckMacMenu") ?? "") ?? .code,
                        pointer: defaults.string(forKey: "DuoDeckPointer"),
                        pencilPointer: defaults.bool(forKey: "DuoDeckPencilPointer"),
                        hinge: DuoPosture.hinge(argument: defaults.string(forKey: "DuoDeckHinge")),
                        insets: insets(defaults.string(forKey: "DuoDeckSafeArea"), size: CGSize(width: width, height: height),
                                       streamScreen: defaults.bool(forKey: "DuoDeckLive")
                                           || MockCatalog.ConnectCase(rawValue: defaults.string(forKey: "DuoDeckConnectCase") ?? "") == nil,
                                       hinge: DuoPosture.hinge(argument: defaults.string(forKey: "DuoDeckHinge"))))
        }

        /// `-DuoDeckSafeArea T,L,B,R` (or `none`), else the Duo's display's own at its four sizes, with
        /// the status bar as this build shows it there: hidden on the stream screen with a hinge
        /// open, every pose (DuoPosture.hidesStatusBar), shown on every other screen and the cover.
        private static func insets(_ raw: String?, size: CGSize, streamScreen: Bool, hinge: DuoPosture.Hinge?) -> EdgeInsets? {
            if let raw {
                let n = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                guard n.count == 4 else { return nil }
                return EdgeInsets(top: n[0], leading: n[1], bottom: n[2], trailing: n[3])
            }
            let hidden = streamScreen && DuoPosture.hidesStatusBar(DuoPosture(hinge: hinge ?? .unknown).pose(size))
            return DuoPosture.displayInsets(size, statusBarHidden: hidden)
                .map { EdgeInsets(top: $0.top, leading: $0.leading, bottom: $0.bottom, trailing: $0.trailing) }
        }

        private static func mockActive(_ raw: String?) -> StreamSource {
            switch raw?.lowercased() {
            case "none": return .none
            case "desktop": return .desktop
            case let value?: return UInt32(value).map { StreamSource.window($0) } ?? .window(102)
            case nil: return .window(102)
            }
        }
    }

    let spec: Spec
    /// The app's real client, used only when `-DuoDeckLive 1` was passed.
    @ObservedObject var live: StreamClient
    @StateObject private var mock: StreamClient

    init(spec: Spec, live: StreamClient) {
        self.spec = spec
        self.live = live
        _mock = StateObject(wrappedValue: spec.connectCase.map(MockCatalog.connectClient)
                                ?? MockCatalog.client(active: spec.mockActive, settings: spec.settingsCase,
                                                      menus: spec.live ? nil : spec.macMenu,
                                                      pointer: spec.pointer, pencilPointer: spec.pencilPointer))
    }

    var body: some View {
        GeometryReader { geo in
            let fit = Fit(screen: spec.size, room: geo.size)
            ZStack {
                Color.black
                insetScreen
                    .environment(\.duoEnvironment, spec.duoEnvironment)
                    .frame(width: spec.size.width, height: spec.size.height)
                    .coordinateSpace(.named(DuoPosture.displaySpace))
                    .clipped()
                    .padding(1)
                    .background(Color(red: 0.2, green: 0.2, blue: 0.2))
                    .rotationEffect(.degrees(fit.turned ? 90 : 0))
                    // Only the drawing shrinks: the stream screen still lays out at the fake size.
                    .scaleEffect(fit.scale)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onAppear {
                if fit.scale < 1 {
                    print("harness: \(Int(spec.size.width))x\(Int(spec.size.height)) drawn at "
                          + String(format: "%.2f", fit.scale) + (fit.turned ? ", turned" : ""))
                }
            }
        }
        .ignoresSafeArea()
        .statusBar(hidden: true)
        .task {
            // DEBUG-only visual fixture. Exercise the same overlay as a live activity packet.
            guard !spec.live, UserDefaults.standard.bool(forKey: "DuoDeckAutomationPreview") else { return }
            for target in [0.32, 0.53, 0.67] {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                mock.receiveAutomationActivity(AutomationActivity(action: .click, x: target, y: 0.48))
            }
        }
        // The iPad's menu bar follows the client this frame shows, as the app's does.
        .background(WindowSessionObserver(client: spec.live ? live : mock))
        .onAppear {
            SecondWindow.openFromLaunchArgument()   // -DuoDeckSecondWindow 1
            if spec.live {
                live.startBrowsing()
                live.startRemote()
                live.connectFromLaunchArgument()
            }
        }
    }

    /// How the fake screen goes on the simulator's: as it is when it fits, a quarter turn when it
    /// fits only on its side, and otherwise scaled down, upright or turned, whichever is larger (the
    /// Duo's and the iPad's sizes on an iPhone simulator). The ring is counted in the scaled case.
    struct Fit: Equatable {
        let turned: Bool
        let scale: CGFloat
        init(screen: CGSize, room: CGSize) {
            if screen.width <= room.width && screen.height <= room.height {
                turned = false; scale = 1
            } else if screen.height <= room.width && screen.width <= room.height {
                turned = true; scale = 1
            } else {
                let w = screen.width + 2, h = screen.height + 2
                let upright = min(room.width / w, room.height / h)
                let onItsSide = min(room.width / h, room.height / w)
                turned = onItsSide > upright
                scale = max(0.01, max(upright, onItsSide))
            }
        }
    }

    /// The fake screen with the safe area it stands for: what the simulator's own already gives it
    /// where they overlap (the Duo's simulator at the display's size), and the rest added.
    @ViewBuilder private var insetScreen: some View {
        if let want = spec.insets {
            GeometryReader { g in
                let have = g.safeAreaInsets
                screen.safeAreaPadding(EdgeInsets(top: max(0, want.top - have.top), leading: max(0, want.leading - have.leading),
                                                  bottom: max(0, want.bottom - have.bottom),
                                                  trailing: max(0, want.trailing - have.trailing)))
                    // Black under the insets too, as the app's own root is (ContentView's `app`).
                    .background(Color.black)
            }
        } else {
            screen
        }
    }

    @ViewBuilder private var screen: some View {
        if spec.live {
            ZStack {
                Color.black
                if live.connected {
                    StreamScreen(client: live,
                                 drawerOpen: spec.drawerOpen,
                                 keyboardShown: spec.keyboardShown,
                                 scaleOpen: spec.scaleOpen, textScale: spec.textScale,
                                 settingsOpen: spec.settingsOpen,
                                 pairingOverlay: spec.scanOverlay, scannerOverride: spec.scanOverlay ? .placeholder : nil)
                } else {
                    ConnectScreen(client: live)
                }
            }
        } else if let c = spec.connectCase {
            let options = MockCatalog.connectScreenOptions(c)
            ZStack {
                Color.black
                ConnectScreen(client: mock, adding: options.adding, typed: options.typed, scannerOverride: options.scanner)
            }
        } else {
            StreamScreen(client: mock,
                         drawerOpen: spec.drawerOpen,
                         keyboardShown: spec.keyboardShown,
                         scaleOpen: spec.scaleOpen, textScale: spec.textScale,
                         settingsOpen: spec.settingsOpen,
                         pairingOverlay: spec.scanOverlay, scannerOverride: .placeholder)
        }
    }
}

/// `-DuoDeckInputScript '<t> <step>; …'` (with `-DuoDeckLive 1`): input for the simulator gates of
/// docs/pointer-visibility-plan.md (S2–S5), which cannot put a finger on the simulator. `t` is
/// seconds since the session's first window list; a step is
/// * `down` — a finger lands on the portrait pad: a stroke starts, its cursor from the anchor;
/// * `pad DX,DY` — that finger moves DX, DY points (a stroke starts first if none is down);
/// * `lift` — it comes up;
/// * `click` — a tap on the pad: a click where its cursor is;
/// * `padscroll DX,DY` — two fingers on the pad: a scroll of DX, DY points in five steps, lifted at
///   600 pt/s (so it coasts), through the pad's own scroll path (Reverse Scrolling turns it around);
/// * `tap X,Y` — a finger's tap on the stream at that fraction of the frame (where the picture's zoom
///   shows it);
/// * `touch X,Y` — a finger's tap at that fraction of the picture's pane on screen, whatever the zoom
///   shows there; the console says where in the frame it went out (StreamZoom);
/// * `pinch FACTOR[@X,Y]` — two fingers 60 pt apart about that fraction of the pane (its middle without
///   one) moving to FACTOR times that apart, then lifted, through the stroke rule's own path (who owns
///   the stroke, the pinch, the settle at the lift: StreamZoom.Stroke); the console gives the zoom after;
/// * `drag DX,DY` — a finger dragged over the stream: a scroll of DX, DY points in five steps at the
///   picture's middle, lifted at 600 pt/s (so it coasts), through the finger pan's scroll path
///   (Reverse Scrolling turns it around);
/// * `key USAGE` — a hardware key (a HID usage), down and up: this device's pointer hides;
/// * `type TEXT` — the on-screen keyboard's typing: TEXT (one word) handed to the input view as the
///   keyboard hands it its keys (`insertText`), typed text for the Mac;
/// * `row USAGE` — a key of the portrait key row: what the sprite shows stays;
/// * `gesture NAME[,FINGERS]` — a three-finger (or four-finger) gesture a surface decided, through
///   `StreamClient.sendGesture` as a surface's decision goes (the switch, the Mac's `gestures`, the
///   Desktop first while a window streams): swipeUp, swipeDown, swipeLeft, swipeRight, pinch or
///   spread; the console says whether it went ("input script: t=… gesture swipeUp: sent");
/// * `esc [MODS]` — Esc through the stream's key command, as UIKit hands it the command, with MODS
///   (`shift+command` and the like), only while the input view takes Esc (it holds the keyboard and no
///   EscapeKey is on screen in its window); the console says whether it went;
/// * `scroll DX,DY` — the iPad's trackpad: a two-finger scroll of DX, DY points in five steps, lifted at
///   600 pt/s (so it coasts), through the scroll path its recognizer takes (iPadOS's own Natural
///   Scrolling has set its direction: Reverse Scrolling leaves it);
/// * `wheel DX,DY` — a mouse's wheel: the same steps as plain deltas, no gesture, no coast (and, as a
///   trackpad's, never turned around);
/// * `keyboard attach|detach` — a hardware keyboard attaching or going, as GameController says it;
/// * `orient landscape|portrait` — the scene asked for that orientation (an iPhone's).
/// The pad and the overlay register themselves as they join a window, and each step calls their
/// own methods, so the feed, the anchor and the sprite get what a finger would give them. The
/// console prints "input script: t=… <step>" as each runs. Once per launch.
///
/// Only against a test host on this Mac (`refusal`): the steps send real input, and DuoDeck.app, whose
/// home door admits loopback, would post it, clicking, typing and moving the Mac's real pointer. So
/// the session must have been dialled to a loopback address, and its first window list must carry
/// no `hostVersion` (DuoDeck.app always sends one; DuoDeckHost and the bare DuoDeckMenuBar never do). The
/// gates start only `--synthetic` hosts, which post nothing; DuoDeckHost or the bare DuoDeckMenuBar without
/// `--synthetic` would post the input, so never point a script at one.
enum InputScript {
    enum Step: Equatable, CustomStringConvertible {
        case down, pad(dx: Double, dy: Double), lift, click, padScroll(dx: Double, dy: Double)
        case tap(x: Double, y: Double), drag(dx: Double, dy: Double), key(UInt16), type(String), row(UInt16)
        case touch(x: Double, y: Double), pinch(factor: Double, x: Double, y: Double)
        case gesture(TrackpadGestures.Gesture, fingers: Int)
        case esc(modifiers: String), scroll(dx: Double, dy: Double), wheel(dx: Double, dy: Double)
        case keyboard(attached: Bool), orient(String)

        var description: String {
            switch self {
            case .down: return "down"
            case .pad(let dx, let dy): return "pad \(dx),\(dy)"
            case .lift: return "lift"
            case .click: return "click"
            case .padScroll(let dx, let dy): return "padscroll \(dx),\(dy)"
            case .tap(let x, let y): return "tap \(x),\(y)"
            case .touch(let x, let y): return "touch \(x),\(y)"
            case .pinch(let factor, let x, let y): return "pinch \(factor)@\(x),\(y)"
            case .drag(let dx, let dy): return "drag \(dx),\(dy)"
            case .key(let usage): return "key \(usage)"
            case .type(let text): return "type \(text)"
            case .row(let usage): return "row \(usage)"
            case .gesture(let g, let fingers): return "gesture \(g.rawValue)" + (fingers == 3 ? "" : ",\(fingers)")
            case .esc(let modifiers): return "esc" + (modifiers.isEmpty ? "" : " \(modifiers)")
            case .scroll(let dx, let dy): return "scroll \(dx),\(dy)"
            case .wheel(let dx, let dy): return "wheel \(dx),\(dy)"
            case .keyboard(let attached): return "keyboard \(attached ? "attach" : "detach")"
            case .orient(let orientation): return "orient \(orientation)"
            }
        }

        /// `esc`'s modifiers, "shift+command" and the like, as the key command's flags; nil when a name
        /// does not read.
        static func flags(_ names: String) -> UIKeyModifierFlags? {
            var flags = UIKeyModifierFlags()
            for name in names.split(separator: "+") where !name.isEmpty {
                switch name {
                case "shift": flags.insert(.shift)
                case "control", "ctrl": flags.insert(.control)
                case "option", "opt": flags.insert(.alternate)
                case "command", "cmd": flags.insert(.command)
                default: return nil
                }
            }
            return flags
        }
    }

    /// The portrait pad and the stream's overlay now in a window (TrackpadSurface, InputOverlayView).
    static weak var pad: TrackpadSurface?
    static weak var overlay: InputOverlayView?
    private static var started = false

    /// The steps of a script, in its order; nil when a step does not read.
    static func parse(_ text: String) -> [(at: Double, step: Step)]? {
        var steps: [(at: Double, step: Step)] = []
        for item in text.split(separator: ";") {
            let words = item.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count >= 2, let at = Double(words[0]), at.isFinite, at >= 0 else { return nil }
            let pair = words.count == 3 ? words[2].split(separator: ",").compactMap { Double($0) } : []
            let step: Step
            switch (words[1], words.count) {
            case ("down", 2): step = .down
            case ("lift", 2): step = .lift
            case ("click", 2): step = .click
            case ("pad", 3) where pair.count == 2: step = .pad(dx: pair[0], dy: pair[1])
            case ("padscroll", 3) where pair.count == 2: step = .padScroll(dx: pair[0], dy: pair[1])
            case ("tap", 3) where pair.count == 2: step = .tap(x: pair[0], y: pair[1])
            case ("touch", 3) where pair.count == 2: step = .touch(x: pair[0], y: pair[1])
            case ("pinch", 3):
                let parts = words[2].split(separator: "@")
                guard parts.count <= 2, let factor = Double(parts[0]), factor > 0 else { return nil }
                let xy = parts.count == 2 ? parts[1].split(separator: ",").compactMap { Double($0) } : [0.5, 0.5]
                guard xy.count == 2 else { return nil }
                step = .pinch(factor: factor, x: xy[0], y: xy[1])
            case ("drag", 3) where pair.count == 2: step = .drag(dx: pair[0], dy: pair[1])
            case ("key", 3): guard let usage = UInt16(words[2]) else { return nil }; step = .key(usage)
            case ("type", 3): step = .type(words[2])
            case ("row", 3): guard let usage = UInt16(words[2]) else { return nil }; step = .row(usage)
            case ("gesture", 3):
                let parts = words[2].split(separator: ",").map(String.init)
                guard let g = TrackpadGestures.Gesture(rawValue: parts[0]), parts.count <= 2 else { return nil }
                let fingers = parts.count == 2 ? Int(parts[1]) : 3
                guard let fingers, fingers == 3 || fingers == 4 else { return nil }
                step = .gesture(g, fingers: fingers)
            case ("esc", 2): step = .esc(modifiers: "")
            case ("esc", 3): guard Step.flags(words[2]) != nil else { return nil }; step = .esc(modifiers: words[2])
            case ("scroll", 3) where pair.count == 2: step = .scroll(dx: pair[0], dy: pair[1])
            case ("wheel", 3) where pair.count == 2: step = .wheel(dx: pair[0], dy: pair[1])
            case ("keyboard", 3) where words[2] == "attach" || words[2] == "detach": step = .keyboard(attached: words[2] == "attach")
            case ("orient", 3) where words[2] == "landscape" || words[2] == "portrait": step = .orient(words[2])
            default: return nil
            }
            steps.append((at, step))
        }
        return steps
    }

    /// Why the script must not run against this session, or nil when it may: it runs only when the
    /// session was dialled to a loopback address (`-DuoDeckConnect 127.0.0.1:PORT`, `::1:PORT`,
    /// `[::1]:PORT` or `localhost:PORT`; a Bonjour row, a saved Mac or any other address never is)
    /// and the host's first window list carries no `hostVersion`, which DuoDeck.app always sends.
    /// (UserDefaults drops `[::1]:PORT`, a launch argument that starts like a property list but is
    /// not one; StreamClient.init puts it back from the command line.)
    static func refusal(endpoint: NWEndpoint?, hostVersion: String?) -> String? {
        guard let endpoint, isLoopback(endpoint) else {
            return "the session was not dialled to a loopback address (-DuoDeckConnect 127.0.0.1:PORT)"
        }
        if let hostVersion { return "the host says it is DuoDeck \(hostVersion), which posts input to this Mac" }
        return nil
    }

    /// An address on this Mac's loopback: 127.0.0.0/8, ::1 (also as an IPv4-mapped address), or
    /// the name localhost.
    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback || address.asIPv4?.isLoopback == true
        case .name(let name, _): return name.lowercased() == "localhost"
        @unknown default: return false
        }
    }

    /// The session's first window list is in (StreamClient): the script starts, once per launch,
    /// if `refusal` lets it.
    static func sessionListed(_ client: StreamClient) {
        let defaults = UserDefaults.standard
        guard !started, defaults.bool(forKey: "DuoDeckLive"), let text = defaults.string(forKey: "DuoDeckInputScript") else { return }
        started = true
        if let why = refusal(endpoint: client.connection?.endpoint, hostVersion: client.hostVersion) {
            print("input script: refused: \(why)")
            return
        }
        guard let steps = parse(text) else {
            print("input script: cannot read it: \(text)")
            return
        }
        print("input script: \(steps.count) steps")
        for (at, step) in steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak client] in
                guard let client else { return }
                run(step, at: at, client: client)
            }
        }
    }

    private static func run(_ step: Step, at: Double, client: StreamClient) {
        var done = true
        switch step {
        case .down: if let pad { pad.scriptDown() } else { done = false }
        case .pad(let dx, let dy): if let pad { pad.scriptMove(dx: dx, dy: dy) } else { done = false }
        case .lift: if let pad { pad.scriptLift() } else { done = false }
        case .click: if let pad { pad.scriptClick() } else { done = false }
        case .padScroll(let dx, let dy): if let pad { pad.scriptScroll(dx: dx, dy: dy) } else { done = false }
        case .tap(let x, let y): if let overlay { overlay.scriptTap(x: x, y: y) } else { done = false }
        case .touch(let x, let y):
            guard let overlay else { done = false; break }
            let went = overlay.scriptTouch(x: x, y: y)
            print(String(format: "input script: t=%.2f ", at) + "\(step): "
                  + (went.map { String(format: "went out at (%.4f, %.4f) of the frame", $0.x, $0.y) } ?? "the letterbox, or no picture: nothing sent")
                  + ", the zoom " + StreamScreen.zoomLine(overlay.zoom))
            return
        case .pinch(let factor, let x, let y):
            guard let overlay else { done = false; break }
            let zoom = overlay.scriptPinch(factor: factor, x: x, y: y)
            print(String(format: "input script: t=%.2f ", at) + "\(step): the zoom " + StreamScreen.zoomLine(zoom))
            return
        case .drag(let dx, let dy): if let overlay { overlay.scriptScroll(dx: dx, dy: dy, from: .finger) } else { done = false }
        case .key(let usage): if let overlay { overlay.scriptKey(usage) } else { done = false }
        case .type(let text): if let overlay { overlay.scriptType(text) } else { done = false }
        case .row(let usage):
            client.sendFromKeyRow(.key(hidUsage: usage, down: true, modifiers: 0))
            client.sendFromKeyRow(.key(hidUsage: usage, down: false, modifiers: 0))
        case .gesture(let g, let fingers):
            let went = client.sendGesture(g, fingers: fingers)
            print(String(format: "input script: t=%.2f ", at) + "\(step): " + (went ? "sent" : "not sent (the switch is off, or the Mac takes none)"))
            return
        case .esc(let names):
            let taken = overlay?.scriptEscape(Step.flags(names) ?? []) ?? false
            print(String(format: "input script: t=%.2f ", at) + "\(step): "
                  + (taken ? "the stream's key command sent it" : "not the stream's (it does not hold the keyboard, or an EscapeKey is on screen in its window)"))
            return
        case .scroll(let dx, let dy): if let overlay { overlay.scriptScroll(dx: dx, dy: dy, from: .trackpad) } else { done = false }
        case .wheel(let dx, let dy): if let overlay { overlay.scriptScroll(dx: dx, dy: dy, from: .wheel) } else { done = false }
        case .keyboard(let attached): HardwareKeyboardMonitor.shared.scriptSet(attached: attached)
        case .orient(let orientation):
            let mask: UIInterfaceOrientationMask = orientation == "portrait" ? .portrait : .landscapeRight
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { error in
                    print("input script: orient \(orientation) refused: \(error.localizedDescription)")
                }
            }
        }
        print(String(format: "input script: t=%.2f ", at) + (done ? "\(step)" : "\(step): nothing to take it in this layout"))
    }
}

/// `-DuoDeckSettingsScript '<t> <step>; …'`: the Settings panel's controls for the simulator gates, which
/// have no finger (docs/remote-bundle-plan.md S3): `t` is seconds since the session's first window
/// list; a step is `set K=V[,K=V]` (maxFPS, bitrate, captureScale, prioritizeSpeed, virtualDisplay,
/// sendAudio: a control's change, through `changeSettings` as the panel sends it), `suggestion` (the link
/// callout's button: the Mac's suggestion as the panel offers it, or nothing when it offers none),
/// `paste TEXT` (the clipboard's Paste, as the system's Paste control hands TEXT over, through
/// `sendClipboard`, the receipt, the ⌘V after it while Paste on ‹Mac› Right Away is on, and the note
/// included: docs/clipboard-plan.md) or `disconnect` (the panel's Disconnect, through `disconnect`:
/// with tiles on, the tile's fresh keyframe first). The console says "settings script: …" at each.
/// It runs in the normal app too, under InputScript's
/// guard: only a session dialled to a loopback address (a remote dial's winner through a relay
/// counts) whose host's first window list has no version, so never DuoDeck.app's settings.
enum SettingsScript {
    private static var started = false

    static func sessionListed(_ client: StreamClient) {
        guard !started, let text = UserDefaults.standard.string(forKey: "DuoDeckSettingsScript") else { return }
        started = true
        if let why = InputScript.refusal(endpoint: client.connection?.endpoint, hostVersion: client.hostVersion) {
            print("settings script: refused: \(why)")
            return
        }
        for item in text.split(separator: ";") {
            let words = item.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count >= 2, let at = Double(words[0]), at >= 0 else { print("settings script: cannot read \(item)"); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak client] in
                guard let client else { return }
                run(Array(words.dropFirst()), at: at, client: client)
            }
        }
    }

    private static func run(_ words: [String], at: Double, client: StreamClient) {
        let when = String(format: "settings script: t=%.2f ", at)
        switch words[0] {
        case "suggestion":
            let host = client.settings.host
            guard let callout = AwayCopy.callout(link: host?.link, away: host?.away, mac: client.macName), let button = callout.button else {
                print(when + "suggestion: the panel offers none now")
                return
            }
            print(when + "suggestion: the callout's button, “\(button.title)”")
            client.changeSettings(button.change)
        case "disconnect":
            // The panel's Disconnect, as its button calls it: with tiles on, the fresh keyframe first
            // (ConnectionList.freshPicture), then the session's end and the tile's picture.
            print(when + "disconnect")
            client.disconnect()
        case "paste" where words.count >= 2:
            // The Settings group's Paste (or the chip's), as the system's Paste control hands over
            // what it read: the rest of the step is the text (docs/clipboard-plan.md, the receipt).
            let text = words.dropFirst().joined(separator: " ")
            print(when + "paste \(text.utf8.count) bytes")
            client.sendClipboard([text])
        case "set" where words.count == 2:
            var change = HostSettingsChange()
            for pair in words[1].split(separator: ",") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                let on = ["1", "true", "on"].contains(kv[1])
                switch kv[0] {
                case "maxFPS": change.maxFPS = Int(kv[1])
                case "bitrate": change.bitrate = Int(kv[1])
                case "captureScale": change.captureScale = Double(kv[1])
                case "prioritizeSpeed": change.prioritizeSpeed = on
                case "virtualDisplay": change.virtualDisplay = on
                case "sendAudio": change.sendAudio = on
                default: print(when + "no setting \(kv[0])")
                }
            }
            print(when + "set \(words[1])")
            client.changeSettings(change)
        default:
            print(when + "cannot read \(words.joined(separator: " "))")
        }
    }
}
#endif


// MARK: - Macs (route `macs`, MacsScreen)

/// Macs: the app's root and only top-level screen. One list holding only Macs: every saved Mac, most
/// recently used first (a section per group once there are groups), with Offline when it is not
/// found; then Nearby, Macs found that are not paired. A tap on a saved Mac opens its session at once
/// (the cover, ContentView); a tap on a nearby one opens Add Mac titled "Pair ‹name›". Settings
/// (gear) and Add Mac (plus) are in the bar; searching runs by itself and on pull-to-refresh.
///
/// Columns by width alone (layouts.md rule 1): under 700 pt one column; from 700 pt with a regular
/// width class the system split view (list 380, the last Mac's detail); on the open Duo in landscape
/// two panes split at the fold with a 20 pt gutter. Upright, the open Duo is one column whose saved
/// Macs end above the fold and whose Connect to ‹last Mac› and Nearby start below it.
struct ConnectScreen: View {
    @ObservedObject var client: StreamClient
    /// The session cover is up (ContentView): the outside link's alert is then the session's.
    var sessionShown = false
    /// Opens the session cover; nil in the DEBUG harness, where StreamScreen takes this one's place.
    var openSession: (() -> Void)?
    let scannerOverride: CodeScanner.Mode?

    /// The sheet (or, on the open Duo in landscape, the trailing pane): Add Mac or Settings.
    enum Panel: Identifiable, Equatable {
        case add(home: String?)
        case settings
        var id: String {
            switch self {
            case .add(let home): return "add:\(home ?? "")"
            case .settings: return "settings"
            }
        }
    }

    @State private var panel: Panel?
    @State private var addTyped: Bool
    @State private var settingsPath: [SettingsRoute] = []
    /// The network's first seconds: the Looking callout, and no word on saved Macs not yet seen.
    @State private var searchingAtLaunch = true
    @State private var editMode: EditMode = .inactive
    @State private var selection = Set<String>()
    @State private var forgetTarget: String?
    @State private var forgetSelected = false
    @State private var renameTarget: String?
    @State private var renameText = ""
    @State private var newGroupFor: String?
    @State private var newGroupName = ""
    @State private var renameGroupTarget: String?
    @State private var renameGroupText = ""
    @State private var removeGroupTarget: String?
    @State private var updateNotice: String?
    /// The upright Duo's one list (B8): each row's place with the list scrolled to its top, in the
    /// screen's space, and the scroll offset now. The FoldSpacer goes before the first row that would
    /// rest on the fold gutter, and moves with the rows when the list scrolls.
    @State private var foldRows: [String: ClosedRange<CGFloat>] = [:]
    @State private var foldScroll: CGFloat = 0
    @State private var foldSpacer: (before: String, height: CGFloat)? = nil
    @State private var foldY: CGFloat? = nil
    @Environment(\.duoEnvironment) private var duoEnvironment
    @Environment(\.horizontalSizeClass) private var widthClass

    init(client: StreamClient, adding: Bool = false, typed: Bool = false, scannerOverride: CodeScanner.Mode? = nil,
         sessionShown: Bool = false, openSession: (() -> Void)? = nil) {
        self.client = client
        self.scannerOverride = scannerOverride
        self.sessionShown = sessionShown
        self.openSession = openSession
        let home = client.homeAsk.flatMap { $0.phase == .shown ? $0.name : nil }
        _panel = State(initialValue: home.map { Panel.add(home: $0) } ?? (adding ? Panel.add(home: nil) : nil))
        _addTyped = State(initialValue: typed)
    }

    private var scannerMode: CodeScanner.Mode { scannerOverride ?? CodeScanner.currentMode }
    private var scannerUsable: Bool { scannerOverride != nil || CodeScanner.isSupported }
    private var editing: Bool { editMode.isEditing }

    /// How the screen is arranged (layouts.md rule 1–3).
    private enum Arrangement: Equatable {
        case one
        /// iPad, and any window 700 pt wide with a regular width class: the system split view.
        case split
        /// The open Duo in landscape: the fold's middle, in the screen's space.
        case panes(foldX: CGFloat)
        /// The open or half-open Duo upright: the fold's middle, and the room under its gutter.
        case upright(foldY: CGFloat, below: CGFloat)
    }

    private func arrangement(_ geo: GeometryProxy) -> Arrangement {
        let posture = DuoPosture.read(geo, duoEnvironment)
        let pose = posture.pose(geo.size)
        let fold = posture.fold ?? DuoPosture.standInFold(geo.size)
        switch pose {
        case .book, .flatLandscape:
            return .panes(foldX: fold.midX)
        case .laptop, .flatPortrait:
            return .upright(foldY: fold.midY, below: max(0, geo.size.height + geo.safeAreaInsets.bottom - fold.midY - Self.gutter / 2))
        default:
            return geo.size.width >= 700 && widthClass == .regular ? .split : .one
        }
    }

    /// The fold gutter (layouts.md rule 3).
    private static let gutter: CGFloat = 20

    var body: some View {
        GeometryReader { geo in
            let layout = arrangement(geo)
            Group {
                switch layout {
                case .panes(let foldX):
                    HStack(spacing: 0) {
                        NavigationStack { macsList(twoColumns: true) }
                            .frame(width: max(0, foldX - Self.gutter / 2))
                        Color.clear.frame(width: Self.gutter)
                        trailingPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                case .split:
                    NavigationSplitView {
                        macsList(twoColumns: true)
                            .navigationSplitViewColumnWidth(380)
                    } detail: {
                        detail
                    }
                    .navigationSplitViewStyle(.balanced)
                case .upright(let foldY, _):
                    NavigationStack { uprightList(foldY: foldY) }
                case .one:
                    NavigationStack { macsList(twoColumns: false) }
                }
            }
            .coordinateSpace(.named(Self.space))
            .sheet(item: sheetBinding(panes: isPanes(layout))) { panel in
                sheetContent(panel)
                    .presentationDetents(detents(layout))
                    .presentationDragIndicator(.visible)
            }
            .alert(linkTitle, isPresented: Binding(get: { client.pendingLink != nil && !sessionShown && !isPanes(layout) },
                                                   set: { _ in })) {
                Button("Pair") { confirmLink() }
                Button("Cancel", role: .cancel) { client.cancelPendingLink() }
            } message: {
                Text("Only pair with a code your own Mac shows.")
            }
            .duoLog(DuoPosture.read(geo, duoEnvironment), size: geo.size, screen: "macs")
        }
        .ignoresSafeArea(.keyboard)
        .foldSafeAlert("Rename Mac", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { if let id = renameTarget { client.rename(id, to: renameText) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The name shown in DuoDeck on this \(StreamClient.deviceWord).")
        }
        .background {
            Color.clear
                .foldSafeAlert("New Group", isPresented: Binding(get: { newGroupFor != nil }, set: { if !$0 { newGroupFor = nil } })) {
                    TextField("Name", text: $newGroupName)
                    Button("Move") { if let id = newGroupFor { client.setGroup(newGroupName, for: id) } }
                        .disabled(ConnectionList.cleanGroup(newGroupName) == nil)
                    Button("Cancel", role: .cancel) {}
                }
            Color.clear
                .foldSafeAlert("Rename Group", isPresented: Binding(get: { renameGroupTarget != nil }, set: { if !$0 { renameGroupTarget = nil } })) {
                    TextField("Name", text: $renameGroupText)
                    Button("Rename") { if let old = renameGroupTarget { renameGroup(old, to: renameGroupText) } }
                        .disabled(ConnectionList.cleanGroup(renameGroupText) == nil)
                    Button("Cancel", role: .cancel) {}
                }
            Color.clear
                .foldSafeAlert("Update DuoDeck Host", isPresented: Binding(get: { updateNotice != nil }, set: { if !$0 { updateNotice = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(updateNotice ?? "")
                }
        }
        .onChange(of: client.pairing) { _, phase in
            // Paired over Macs: the sheet closes and the session opens (AddMacScreen, Behaviour).
            guard case .paired = phase, case .add = panel else { return }
            panel = nil
            openSession?()
        }
        .onChange(of: client.homeAsk) { _, ask in
            // A Mac a tap asked shows its code: Add Mac for it, on Enter Code (B14).
            if let ask, ask.phase == .shown, panel != .add(home: ask.name) {
                addTyped = true
                panel = .add(home: ask.name)
            }
        }
        .onAppear {
            // The last picture of each saved Mac, for the detail column (E1 keeps syncPreviews).
            client.syncPreviews(to: ConnectionList.defaultStyle)
        }
        .task {
            // Searching runs by itself (B2): nearby too when nothing was found in the first seconds.
            try? await Task.sleep(for: .seconds(DiscoveryPolicy.networkFirst))
            searchingAtLaunch = false
            if !client.macs.contains(where: { $0.route != .remote }) { client.searchNearby() }
        }
    }

    private static let space = "macs"

    private func isPanes(_ layout: Arrangement) -> Bool {
        if case .panes = layout { return true }
        return false
    }

    private func detents(_ layout: Arrangement) -> Set<PresentationDetent> {
        // Upright on the Duo a sheet rises to the fold and no higher (layouts.md rule 5).
        if case .upright(_, let below) = layout, below > 200 { return [.height(below)] }
        return [.large]
    }

    /// The sheet, except on the open Duo in landscape, where the panel is the trailing pane.
    private func sheetBinding(panes: Bool) -> Binding<Panel?> {
        guard !panes else { return .constant(nil) }
        return Binding(get: { panel }, set: { next in
            if next == nil, case .add = panel { cancelAdd() }
            panel = next
        })
    }

    @ViewBuilder private func sheetContent(_ panel: Panel) -> some View {
        switch panel {
        case .add(let home):
            AddMacView(client: client, home: home, scannerMode: scannerMode, typed: addTyped || !scannerUsable,
                       close: { cancelAdd(); self.panel = nil })
        case .settings:
            SettingsView(client: client, path: $settingsPath, close: { self.panel = nil })
        }
    }

    /// The open Duo's trailing pane: the outside link's question, the panel, or the last Mac.
    @ViewBuilder private var trailingPane: some View {
        if let link = client.pendingLink, !sessionShown {
            NavigationStack {
                ContentUnavailableView {
                    Label(linkQuestion(link), systemImage: "qrcode.viewfinder")
                } description: {
                    Text("Only pair with a code your own Mac shows.")
                } actions: {
                    Button("Pair") { confirmLink() }
                        .systemGlass(prominent: true)
                        .controlSize(.large)
                }
                .navigationTitle("Pair Mac")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { client.cancelPendingLink() }
                    }
                }
            }
        } else if let panel {
            sheetContent(panel)
        } else {
            detail
        }
    }

    // MARK: The list

    /// A saved Mac's row as the list shows it.
    struct Entry: Identifiable, Equatable {
        let id: String
        let mac: FoundMac
        let name: String
        let lastUsed: Date?
    }

    /// Every saved Mac, most recently used first: its row as found, else a row of it from memory
    /// (Offline; a tap dials its saved addresses, as a Remote row does).
    private var savedEntries: [Entry] {
        var seen = Set<String>()
        var out: [Entry] = []
        for mac in client.macs {
            guard let id = mac.savedID, client.savedMac(id) != nil, seen.insert(id).inserted else { continue }
            out.append(Entry(id: id, mac: mac, name: client.displayName(id), lastUsed: client.savedMac(id)?.lastConnectedAt))
        }
        for saved in client.savedMacs where !seen.contains(saved.macID) {
            var row = FoundMac(name: client.displayName(saved.macID), endpoint: nil, route: .remote, macID: saved.macID)
            row.looking = searchingAtLaunch
            out.append(Entry(id: saved.macID, mac: row, name: client.displayName(saved.macID), lastUsed: saved.lastConnectedAt))
        }
        func key(_ e: Entry) -> Date { e.lastUsed ?? client.savedMac(e.id)?.pairedAt ?? .distantPast }
        return out.sorted { key($0) > key($1) }
    }

    /// Macs found on the network or directly that are not paired.
    private var nearby: [FoundMac] {
        client.macs.filter { mac in mac.route != .remote && mac.savedID.flatMap { client.savedMac($0) } == nil }
    }

    private var lookingShown: Bool { searchingAtLaunch && !client.macs.contains { !$0.looking } }
    private var localNetworkOff: Bool { client.localNetworkDenied || client.status == StreamClient.allowLocalNetwork }

    private func macsList(twoColumns: Bool) -> some View {
        let entries = savedEntries
        let showsEmptyState = entries.isEmpty && nearby.isEmpty
        let first = entries.first?.id
        let rowSelection: Binding<Set<String>> = editing ? $selection
            : .constant(twoColumns ? Set([first].compactMap { $0 }) : [])
        return List(selection: rowSelection) {
            callouts
            savedSections(entries)
            if !editing {
                nearbySection
                if showsEmptyState { emptyState(actions: true, text: true) }
            }
        }
        .listStyle(.insetGrouped)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
        .refreshable { await refresh() }
        .modifier(MacsBar(large: true, editing: editing, hasMacs: !entries.isEmpty,
                          settings: { panel = .settings }, add: { openAdd(home: nil) },
                          edit: { selection = []; editMode = .active }, done: { editMode = .inactive },
                          forgetCount: selection.count, forget: { forgetSelected = true }))
        .environment(\.editMode, $editMode)
        .foldSafeConfirmationDialog(selection.count == 1 ? "Forget \(name(of: selection.first))?" : "Forget \(selection.count) Macs?",
                            isPresented: $forgetSelected, titleVisibility: .visible) {
            Button(selection.count == 1 ? "Forget \(name(of: selection.first))" : "Forget \(selection.count) Macs", role: .destructive) {
                for id in selection { client.forget(id) }
                selection = []
                editMode = .inactive
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will need a new code from the Mac to connect again.")
        }
    }

    /// The open or half-open Duo upright (B8): the saved Macs end above the fold; below the gutter,
    /// Connect to ‹last Mac› in thumb reach, then Nearby. With no Mac, the empty state's text is
    /// above the gutter and its buttons below (layouts.md rule 8).
    private func uprightList(foldY: CGFloat) -> some View {
        let entries = savedEntries
        let showsEmptyState = entries.isEmpty && nearby.isEmpty
        // One column at full height (layouts.md rule 3): saved Macs, then below the gutter Connect to
        // the last Mac and Nearby; the FoldSpacer keeps every row off the gutter at rest.
        return List(selection: editing ? $selection : .constant([])) {
            callouts
            savedSections(entries)
            if showsEmptyState, !editing { emptyState(actions: false, text: true) }
            if let last = entries.first, !editing {
                Section {
                    foldSpacerRow(before: "connect")
                    Button { tap(last.mac) } label: {
                        Text("Connect to \(last.name)").frame(maxWidth: .infinity)
                    }
                    .systemGlass(prominent: true)
                    .controlSize(.large)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .foldMeasured("connect", onFold: true, report: reportFoldRow)
                }
            }
            if showsEmptyState, !editing { emptyState(actions: true, text: false) }
            if !editing { nearbySection }
        }
        .listStyle(.insetGrouped)
        .environment(\.defaultMinListRowHeight, 0)
        .modifier(FoldScrollReader(offset: $foldScroll))
        .background(Color(.systemGroupedBackground))
        .onChange(of: foldY, initial: true) { _, now in
            self.foldY = now
            placeFoldSpacer()
        }
        .onDisappear { self.foldY = nil; foldSpacer = nil }
        .refreshable { await refresh() }
        .modifier(MacsBar(large: true, editing: editing, hasMacs: !entries.isEmpty,
                          settings: { panel = .settings }, add: { openAdd(home: nil) },
                          edit: { selection = []; editMode = .active }, done: { editMode = .inactive },
                          forgetCount: selection.count, forget: { forgetSelected = true }))
        .environment(\.editMode, $editMode)
        .foldSafeConfirmationDialog("Forget \(selection.count) Macs?", isPresented: $forgetSelected, titleVisibility: .visible) {
            Button("Forget \(selection.count) Macs", role: .destructive) {
                for id in selection { client.forget(id) }
                selection = []
                editMode = .inactive
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will need a new code from the Mac to connect again.")
        }
    }

    /// The FoldSpacer row (layouts.md rule 3): gutter-high or more, clear, before the row it keeps off
    /// the fold; nothing else.
    @ViewBuilder private func foldSpacerRow(before key: String) -> some View {
        if let spacer = foldSpacer, spacer.before == key, foldY != nil {
            Color.clear
                .frame(height: spacer.height)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .accessibilityHidden(true)
                .selectionDisabled()
        }
    }

    /// A row's frame now, in the screen's space: kept as its place at rest (scrolled to the top and
    /// without the spacer), so the spacer never moves the row it was placed for.
    private func reportFoldRow(_ key: String, _ frame: CGRect) {
        var top = frame.minY + foldScroll
        if let spacer = foldSpacer, isAfterSpacer(key, spacer.before) { top -= spacer.height }
        let rest = top...(top + frame.height)
        if foldRows[key] != rest {
            foldRows[key] = rest
            placeFoldSpacer()
        }
    }

    /// Whether `key` comes at or after `spacerKey` in the list's order.
    private func isAfterSpacer(_ key: String, _ spacerKey: String) -> Bool {
        let order = foldOrder
        guard let a = order.firstIndex(of: key), let b = order.firstIndex(of: spacerKey) else { return false }
        return a >= b
    }

    /// The measured rows in the list's order: the saved Macs, then Connect.
    private var foldOrder: [String] { savedEntries.map(\.id) + ["connect"] }

    /// The first row that would rest on the gutter gets the spacer before it; Connect to the last Mac
    /// always starts below the gutter.
    private func placeFoldSpacer() {
        guard let foldY else { foldSpacer = nil; return }
        let top = foldY - Self.gutter / 2, bottom = foldY + Self.gutter / 2
        for key in foldOrder {
            guard let rest = foldRows[key] else { continue }
            if (rest.upperBound > top && rest.lowerBound < bottom) || (key == "connect" && rest.lowerBound < bottom) {
                let height = (bottom - rest.lowerBound + 2).rounded(.up)
                if foldSpacer?.before != key || foldSpacer?.height != height { foldSpacer = (key, height) }
                return
            }
        }
        if foldSpacer != nil { foldSpacer = nil }
    }

    private func name(of id: String?) -> String {
        id.map { client.displayName($0) } ?? "this Mac"
    }

    /// Looking (B3), Local Network off (B9), and a notice the Mac or the store sent.
    @ViewBuilder private var callouts: some View {
        if lookingShown {
            Section { Callout(tone: .info, title: "Looking for your Macs…", loading: true) }
        }
        if localNetworkOff {
            Section {
                Callout(tone: .warning, title: "Local Network access is off", text: "DuoDeck needs it to find Macs on your Wi-Fi.") {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
        }
        if let notice = client.notice {
            Section {
                Callout(tone: .warning, title: notice.text) {
                    if notice.storeLink, let url = DuoDeckLinks.appStore {
                        Link("Update DuoDeck", destination: url)
                    }
                }
            }
        }
    }

    @ViewBuilder private func savedSections(_ entries: [Entry]) -> some View {
        let sections = ConnectionList.sections(for: entries, macID: { $0.id }, groups: client.macGroups)
        ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
            Section {
                ForEach(section.items) { entry in savedRow(entry) }
            } header: {
                if let title = section.title { groupHeader(title) }
            }
        }
    }

    @ViewBuilder private func groupHeader(_ title: String) -> some View {
        if title == ConnectionList.otherTitle {
            Text(title)
        } else {
            // B7: a group's header has a menu: Rename Group, Remove Group (asks).
            Menu {
                Button("Rename Group…", systemImage: "pencil") { renameGroupText = title; renameGroupTarget = title }
                Button("Remove Group", systemImage: "folder.badge.minus", role: .destructive) { removeGroupTarget = title }
            } label: {
                HStack(spacing: Space.s1) {
                    Text(title)
                    Image(systemName: "chevron.down").imageScale(.small)
                }
            }
            .textCase(nil)
            .foldSafeConfirmationDialog("Remove “\(title)”?", isPresented: Binding(get: { removeGroupTarget == title },
                                                                         set: { if !$0 { removeGroupTarget = nil } }),
                                titleVisibility: .visible) {
                Button("Remove Group", role: .destructive) {
                    for (id, group) in client.macGroups where group == title { client.setGroup(nil, for: id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its Macs stay, without a group.")
            }
        }
    }

    @ViewBuilder private func savedRow(_ entry: Entry) -> some View {
        foldSpacerRow(before: entry.id)
        savedRowItself(entry).foldMeasured(entry.id, onFold: foldY != nil, report: reportFoldRow)
    }

    private func savedRowItself(_ entry: Entry) -> some View {
        let shown = MacRow.Word(entry.mac)
        return MacRow(name: entry.name, desktop: MacRow.isDesktop(entry.mac.name), word: shown,
                      picture: client.macPreviews[entry.id]) { tap(entry.mac) }
            .tag(entry.id)
            .contextMenu { menu(for: entry) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Forget", systemImage: "trash", role: .destructive) { forgetTarget = entry.id }
            }
            // Anchored to its row: a popover from the row on iPad and in the row's pane on the Duo (C13).
            .foldSafeConfirmationDialog("Forget \(entry.name)?", isPresented: Binding(get: { forgetTarget == entry.id },
                                                                            set: { if !$0 { forgetTarget = nil } }),
                                titleVisibility: .visible) {
                Button("Forget \(entry.name)", role: .destructive) { client.forget(entry.id) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You will need a new code from the Mac to connect again.")
            }
    }

    /// Long-press: Connect, Rename, Move to Group, Forget (B5).
    @ViewBuilder private func menu(for entry: Entry) -> some View {
        Button("Connect", systemImage: "play") { tap(entry.mac) }
        Button("Rename", systemImage: "pencil") { renameText = entry.name; renameTarget = entry.id }
        Menu {
            groupPicker(entry.id)
            Divider()
            Button("New Group…", systemImage: "folder.badge.plus") { newGroupName = ""; newGroupFor = entry.id }
        } label: {
            Label("Move to Group", systemImage: "folder")
        }
        Divider()
        Button("Forget", systemImage: "trash", role: .destructive) { forgetTarget = entry.id }
    }

    private func groupPicker(_ id: String) -> some View {
        Picker("Group", selection: Binding(get: { ConnectionList.cleanGroup(client.macGroups[id]) },
                                           set: { client.setGroup($0, for: id) })) {
            Text("None").tag(String?.none)
            ForEach(ConnectionList.availableGroups(in: client.macGroups), id: \.self) { group in
                Text(group).tag(String?.some(group))
            }
        }
    }

    @ViewBuilder private var nearbySection: some View {
        let found = nearby
        if !found.isEmpty {
            Section {
                ForEach(found) { mac in
                    MacRow(name: mac.name, desktop: MacRow.isDesktop(mac.name), word: MacRow.Word(mac)) { tap(mac) }
                }
            } header: {
                Text("Nearby")
            } footer: {
                Text("Tap a nearby Mac to pair it.")
            }
        }
    }

    /// No Macs Yet (B1): Add Mac (prominent, large) and the download link for the Mac.
    @ViewBuilder private func emptyState(actions: Bool, text: Bool) -> some View {
        Section {
            if text {
                ContentUnavailableView {
                    Label("No Macs Yet", systemImage: "laptopcomputer")
                } description: {
                    Text("Install DuoDeck Host on your Mac, then add it here.")
                } actions: {
                    if actions { emptyActions }
                }
            } else if actions {
                VStack(spacing: Space.s3) { emptyActions }
                    .frame(maxWidth: .infinity)
            }
        }
        .listRowBackground(Color.clear)
    }

    @ViewBuilder private var emptyActions: some View {
        Button { openAdd(home: nil) } label: { Text("Add Mac") }
            .systemGlass(prominent: true)
            .controlSize(.large)
        ShareLink(item: DuoDeckLinks.download) {
            Label("Send Download Link to Your Mac", systemImage: "square.and.arrow.up")
        }
    }

    // MARK: The detail column (B8)

    private var detail: some View {
        let entry = savedEntries.first
        return MacDetail(client: client, entry: entry, picture: entry.flatMap { client.macPreviews[$0.id] },
                         word: entry.map { MacRow.Word($0.mac).text ?? "" }, groupPicker: { AnyView(groupPicker($0)) },
                         connect: { if let entry { tap(entry.mac) } })
    }

    // MARK: Actions

    /// A row's tap, on every layout. A saved Mac: its session opens at once, on Connecting (MacRow).
    /// A Mac that shows a code first: Add Mac titled "Pair ‹name›", on Enter Code (B14), while the
    /// tap asks the Mac for its code. A Mac whose DuoDeck Host is too old: says so.
    private func tap(_ mac: FoundMac) {
        guard !editing else { return }
        switch mac.homeWord {
        case .notPaired where mac.route != .remote:
            addTyped = true
            panel = .add(home: mac.name)
            client.connect(to: mac)
        case .updateDuoDeck where mac.route != .remote:
            client.connect(to: mac)
            updateNotice = DiscoveryPolicy.updateDuoDeckStatus(mac: mac.name)
        default:
            client.connect(to: mac)
            openSession?()
        }
    }

    private func openAdd(home: String?) {
        client.cancelHomeAsk()
        client.pairing = .idle
        addTyped = home != nil || !scannerUsable
        panel = .add(home: home)
    }

    private func cancelAdd() {
        client.cancelHomeAsk()
        client.cancelPairing()
    }

    private func confirmLink() {
        // Over Macs: Add Mac in its Pairing… state; success opens the session (native-routes.md).
        addTyped = !scannerUsable
        panel = .add(home: nil)
        client.confirmPendingLink()
    }

    private var linkTitle: String { client.pendingLink.map(linkQuestion) ?? "" }

    private func linkQuestion(_ link: PairLink) -> String {
        "Pair with \(link.name) at \(link.addresses.first?.text ?? "its address")?"
    }

    private func renameGroup(_ old: String, to name: String) {
        guard let clean = ConnectionList.cleanGroup(name) else { return }
        for (id, group) in client.macGroups where group == old { client.setGroup(clean, for: id) }
    }

    private func refresh() async {
        client.searchNearby()
        try? await Task.sleep(for: .seconds(1.5))
    }
}

// MARK: - Macs pieces

/// The Macs bar (A3): a large title, inline on a landscape iPhone (the system's); leading Settings,
/// trailing Add Mac, neither prominent. Edit is in the title's menu; in Edit mode, Done and Forget.
private struct MacsBar: ViewModifier {
    let large: Bool
    let editing: Bool
    let hasMacs: Bool
    let settings: () -> Void
    let add: () -> Void
    let edit: () -> Void
    let done: () -> Void
    let forgetCount: Int
    let forget: () -> Void
    @Environment(\.verticalSizeClass) private var heightClass

    func body(content: Content) -> some View {
        content
            .navigationTitle("Macs")
            .navigationBarTitleDisplayMode(large && heightClass != .compact ? .large : .inline)
            .toolbarTitleMenu {
                Button("Settings", systemImage: "gearshape", action: settings)
                if hasMacs {
                    Divider()
                    Button("Edit", systemImage: "checkmark.circle", action: edit)
                }
            }
            .toolbar {
                if editing {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: done)
                    }
                    ToolbarItem(placement: .bottomBar) {
                        Button("Forget", role: .destructive, action: forget)
                            .disabled(forgetCount == 0)
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: add) { Label("Add Mac", systemImage: "plus") }
                            .accessibilityHint("Scan or enter a pairing code from your Mac.")
                    }
                }
            }
    }
}

/// One Mac in the Macs list (C10, MacRow): a `Button` row with the Mac's symbol, its name, and one
/// word with a status dot. No chevron: the row connects. No spinner, "Connecting…" or "Did not
/// answer", ever: the session's stage says those.
struct MacRow: View {
    /// The word under the name, and the dot's colour.
    struct Word: Equatable {
        enum Tone { case ready, off, attention }
        let text: String?
        let tone: Tone

        init(text: String?, tone: Tone) { self.text = text; self.tone = tone }

        /// Wired, Wi‑Fi, Direct (green); Offline, Not paired (grey); Update DuoDeck Host (orange). A
        /// saved Mac not yet seen in the network's first seconds has no word.
        init(_ mac: FoundMac) {
            if mac.route == .remote {
                self.init(text: mac.looking ? nil : "Offline", tone: .off)
                return
            }
            switch mac.homeWord {
            case .method(let method): self.init(text: method?.word, tone: .ready)
            case .notPaired, .openDoor: self.init(text: "Not paired", tone: .off)
            case .pairsOverCable: self.init(text: DiscoveryPolicy.Method.wired.word, tone: .ready)
            case .updateDuoDeck: self.init(text: "Update DuoDeck Host", tone: .attention)
            }
        }

        var color: Color {
            switch tone {
            case .ready: return .green
            case .off: return .secondary
            case .attention: return .orange
            }
        }
    }

    let name: String
    let desktop: Bool
    let word: Word
    var picture: UIImage? = nil
    let action: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var dot: CGFloat = 8

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s3) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if let text = word.text {
                            HStack(spacing: Space.s1) {
                                Circle().fill(word.color).frame(width: dot, height: dot)
                                Text(text)
                            }
                            .font(.subheadline)
                            .foregroundStyle(word.tone == .attention ? Color.orange : Color.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: desktop ? "desktopcomputer" : "laptopcomputer")
                }
                Spacer(minLength: Space.s1)
                if let picture {
                    Image(uiImage: picture)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 56, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(word.text.map { "\(name), \($0)" } ?? name)
        .accessibilityAddTraits(.isButton)
    }

    /// A desktop Mac by its name (iMac, Mac mini, Mac Studio, Mac Pro), else a notebook.
    static func isDesktop(_ name: String) -> Bool {
        ["imac", "mini", "studio", "mac pro"].contains { name.localizedCaseInsensitiveContains($0) }
            && !name.localizedCaseInsensitiveContains("book")
    }
}

/// The detail column on two columns (B8): always the Mac used last, the first row: its last picture,
/// Connect (the same action as its row), Connection, Last Used and Group. No Add Mac here. With no
/// Macs, Pair Your Mac. Capped at 520 pt and centred.
private struct MacDetail: View {
    @ObservedObject var client: StreamClient
    let entry: ConnectScreen.Entry?
    let picture: UIImage?
    let word: String?
    let groupPicker: (String) -> AnyView
    let connect: () -> Void

    var body: some View {
        NavigationStack {
            if let entry {
                List {
                    Section {
                        if let picture {
                            Image(uiImage: picture)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                // The picture's radius (D2: 7 for the picture and thumbnails).
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .accessibilityLabel("The last picture of \(entry.name)")
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets())
                        }
                        Button(action: connect) { Text("Connect").frame(maxWidth: .infinity) }
                            .systemGlass(prominent: true)
                            .controlSize(.large)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: Space.s3, leading: 0, bottom: 0, trailing: 0))
                    }
                    Section {
                        LabeledContent("Connection", value: word?.isEmpty == false ? word! : "Offline")
                        LabeledContent("Last Used") {
                            if let date = entry.lastUsed {
                                Text(date, format: .dateTime.weekday(.abbreviated).hour().minute())
                            } else {
                                Text("Never")
                            }
                        }
                        groupPicker(entry.id)
                            .pickerStyle(.menu)
                    }
                }
                .listStyle(.insetGrouped)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
                .background(Color(.systemGroupedBackground))
                .navigationTitle(entry.name)
                .navigationBarTitleDisplayMode(.inline)
            } else {
                ContentUnavailableView {
                    Label("Pair Your Mac", systemImage: "qrcode.viewfinder")
                } description: {
                    Text("On your Mac, open DuoDeck Host and choose Pair iPhone or iPad. Then tap Add Mac here.")
                }
            }
        }
    }
}

extension View {
    /// The system's button styles (C1): `.glassProminent` / `.glass` from iOS 26, bordered before. No
    /// tint of its own: the app's root sets the one tint.
    @ViewBuilder func systemGlass(prominent: Bool) -> some View {
        if #available(iOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) } else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) } else { buttonStyle(.bordered) }
        }
    }
}


// MARK: - The fold on the upright Duo

private extension View {
    /// Reports a list row's frame in the Macs screen's space while the upright Duo's list is shown.
    func foldMeasured(_ key: String, onFold: Bool, report: @escaping (String, CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("macs")) }) { frame in
            if onFold { report(key, frame) }
        }
    }
}

/// How far the upright list is scrolled from its top (iOS 18; the Duo's posture needs iOS 27.1).
private struct FoldScrollReader: ViewModifier {
    @Binding var offset: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { _, now in
                offset = now
            }
        } else {
            content
        }
    }
}
