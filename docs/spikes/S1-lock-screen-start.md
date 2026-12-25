# S1: Lock Screen start and a 30-minute background take

**Question.** Can a `ControlWidget` button run `StartMemoIntent: AudioRecordingIntent` from the Lock Screen, start the engine and request an
`Activity<MemoAttributes>`, and does the take then survive 30 minutes of app switching and screen locks? (TDD §4 Start paths; risk in §13.)

**Why it matters.** The whole product is "press a control, talk". If the system refuses a Live Activity start from the background ("Target is not
foreground", reported once), the control must open the app (`openAppWhenRun`) and auto-start: accepted by the PRD, but a different UX.

**Build.** The smallest app that proves it, in a scratch target or branch (not the full R1): `StartMemoIntent`, the control, an `AVAudioEngine` tap
writing 10 s `AVAudioFile` segments, `MemoAttributes` with a `Text(timerInterval:)`, and `Info.plist` `UIBackgroundModes: audio`. Use `apple/project.yml`
as the base; install with `devicectl` (skill `device`).

**Procedure.**
1. From a locked phone press the control. Record whether a Live Activity appears, whether the timer runs, and whether the recording indicator shows.
2. Repeat from Control Center, from the app, and via Siri ("Record with Iris").
3. 30-minute take: lock the phone, switch between apps, take a call-free walk. Count the segment files at the end (expect 180).
4. Stop from the Live Activity button and from the app.

**Decide.** Pass: the intent path works from the Lock Screen. Fail: write the exact error, switch the control to `openAppWhenRun`, and note
the extra tap in the PRD/TDD. Also record: battery drain over the 30 min, whether iOS killed the app, gaps between segment files (timestamps).

**Evidence.** Device model, iOS version, a screen recording, the file listing with sizes, the `Logger` output (`devicectl ... --console`).

## Findings

Run 2026-10-30, iPhone 15 (`iPhone15,4`), iOS 26.6.1, Personal Team, build `5ecd5c9` (master + #49 + the D1b outbox fix), app 1.0 (1). Evidence under `.artifacts/` on the mini (untracked).
Every take the owner recorded reached the server and the phone's outbox ended empty; the two crashes and the early recorder deaths below lost audio inside a take, never a whole take that had a closed segment.

**Verdict: S1 fails on the central question.** The Record control starts nothing; a take started in the app, and everything after the start, works except where the recorder dies (I7).

| Question | Result |
|-|-|
| Record control, Lock Screen (locked) | **Fail.** Pressed 12:42Z with the control visible: no memo, no Iris process (only the `IrisWidgets` extension pid in `devicectl device info processes`), `outbox.json` untouched, no crash log. No Live Activity. |
| Record control, Control Center (unlocked) | **Fail**, same: `d2-1-cc-press.png` is the home screen, no island, no recording dot. Cause not visible headless (no log route, below); the intent file says `perform()` needs the app's `CaptureIntents.handler`, so the likely cause is the intent running in the extension process without it (`StartMemoError.appNotReady`, thrown silently). Fix in Wave 17 I8. |
| Siri "Record with Iris" | **Fail.** Siri opened Spotify (the owner said so in the take's own transcript): there is no `AppShortcutsProvider`, so the intent has no spoken phrase. Proposed fix: an `AppShortcutsProvider` with a phrase using `\(.applicationName)`. |
| Take started in the app | Pass. Lock Screen card: Recording, running timer, `Auto`, the input name, Stop / mic swap / Pause (`d2-1-take-07.png`); compact island: waveform glyph, timer, orange microphone dot (`d2-1-take-02.png`). |
| Island controls | Pause **pass** (`d2-1-island-03.png`: expanded island shows Paused, Stop, mic swap, Resume; audio stops at 18.3 s). Resume **fail** ("engine resume failed", memo `1c193eab`). Stop **pass** (memo `1444a1bd`, 24.9 s). Mic swap not tried (see S2). |
| Stop from the Lock Screen card | Pass: the take survived a lock, the audio during the lock is in the memo, Stop on the card ended it and `complete` followed within a second (memo `14427935`, 28.7 s, 3 segments). |
| Stop in the app and the compact banner | Pass (memo `ddaad4d8`, 5 segments), but see failure 4. |
| Segments upload while the app is in the background | Pass: a memo exists on the server about 10 s after the start, long before the stop. |
| **30-minute take** (started in the app, locked, pocket, apps switched, Airplane Mode 13:55 to 13:57Z) | **Pass.** Memo `53745cb2`: 183 segments (>= the 180 expected), 1856 s of audio (the 1.4 % over the wall clock is AAC encoder priming per file: 183 x ~0.14 s), no silence of 1 s or more in the concatenated file (`ffmpeg silencedetect`), the Iris process id never changed (6402, so iOS did not kill the app; the one `none` in the monitor is the Airplane Mode window when `devicectl` lost the phone), the segments queued while offline went up afterwards and `complete` succeeded with no duplicate. Battery about 69 % before, 65 % eleven minutes after the stop (about 4 pp, under the 10 pp bar). The tailnet came back on its own after Airplane Mode. |

Failures found on the way:
1. **The recorder dies and the UI keeps saying RECORDING (data loss, I7).** Memo `8cffd169`: at about 41 s, as the owner locked the phone with the island expanded, the take screen showed `RECORDING 0:51`, then `1:04`, with the red text "The recorder stopped: engine resume failed" (`d2-1-take-10.png`, `-13.png`); the server has 41.4 s and the transcript stops mid-sentence. Memo `8ba6239b` stopped itself 10 s into a take (1 segment, owner: "the recording stopped and is kind of lost"). Locking is not the trigger on its own: the 30-minute take and `14427935` survived it.
2. **Island Resume fails** (`1c193eab`, `d2-1-island-04.png` "engine resume failed", recording gone after the pause). Resume runs from a `LiveActivityIntent` with the app in the background, where the system refuses to start an audio engine; resume needs to run as an `AudioRecordingIntent` or open the app (hypothesis from the evidence, there is no log to confirm).
3. **Stale "Processing" Live Activities (I8).** Without APNs nothing moves a handed-over activity on, so every finished take left a "Processing, Iris is working on it" card with a timer counting up for hours (`d2-1-take-07.png`: 4:27 and 2:49 next to a 0:41 recording). The system then picked a stale one for the island: the compact and expanded island showed it instead of the running take (`d2-1-take-02.png`, `-03.png`), so the island's Stop / Pause / mic swap were unreachable until the owner dismissed the old cards. Fix: with no APNs token the client follows the memo to `done` itself and ends the activity.
4. **A segment open when the app dies is lost as audio.** A kill, a crash or a recorder failure leaves the open segment as an unfinalised m4a (no `moov` atom; ffprobe: "moov atom not found"), which the next launch's sweep moves to `capture/quarantine/` (Settings shows it under "Set-aside files": 3 files, 166 KB). Three such files exist: the tail of a banner stop that hit a 0x8BADF00D scene-update watchdog (`Iris-2026-10-30-135713.ips`, memo `ddaad4d8`), the tail of the headless kill (`607e6a51`, about 4 s, the owner counted to 29 and the server transcript ends at 24), and the open segment of `8ba6239b`. The "at most the last 10 s" promise holds, but the lost seconds are unreadable. Proposed fix: write segments in a crash-safe container (fragmented MP4, CAF or ADTS) so the sweep can adopt a truncated file, or close the file on any recorder failure.
5. **A crash on engine reconfiguration (I7).** Two aborts, one stack (`Iris-2026-10-30-142452.ips`, `Iris-2026-10-30-143927.ips`): `NSException` from `-[AVAudioNode installTapOnBus:bufferSize:format:block:]` in `AVAudioEngineSegmentRecorder.installTap(on:format:converter:target:sink:)` <- `InputTapEngine.installTap()` <- `EngineStartup.bringUp` <- `installTapAndStartEngine(sink:)` <- `handleConfigurationChange()` <- `observeConfigurationChanges()`. See S2.

Logs: no headless route. `log collect --device*` needs root, `devicectl device sysdiagnose` fails (`DiagnoseError`), `devicectl --console` shows stdout only. What worked, read-only: screenshots (the Lock Screen and island too, but only with the display on: a sleeping phone gives a black frame), `devicectl device info lockState|processes|apps|files`, `device copy from` of `outbox.json`, the quarantine files and the crash reports (`--domain-type systemCrashLogs`), the server memo.

### Control fix (Wave 17 I8)

**Cause (Wave 17 I8, from Apple's docs, fix device-unverified).** `StartMemoIntent` conformed to `AudioRecordingIntent` only. A control's
`AppIntent` is performed in the widget extension unless it conforms to `LiveActivityIntent` (or `AudioPlaybackIntent`,
`ForegroundContinuableIntent`, `openAppWhenRun`): then the system launches the app process (in the background, without opening it) and performs
it there. In the extension the handler (registered by the app's composition root) is `nil`, `perform()` threw `appNotReady` and the control
swallowed it. A Live Activity may also only be started from the background through a `LiveActivityIntent` (otherwise "Target is not foreground").
Not the cause: the intent being compiled into both targets (the supported pattern), the Personal Team (no documented effect on intents,
controls or a local `Activity.request`; it only removes remote Live Activity pushes).

**Fix.** `StartMemoIntent: AudioRecordingIntent, LiveActivityIntent`. No `openAppWhenRun` (deprecated, errors in extensions), no
`supportedModes` (a control overrides it). Handler registration already happens in `CompositionRoot.init`, which `IrisApp` builds at launch, so a
background launch has it before `perform()` runs. If the control still does nothing after this, log `systemContext.currentMode` in `perform()` to
see which process ran it.

**Answered 2026-11-06 (TestFlight 693):** the control starts a take from the Lock Screen (after the unlock) and from Control Center (`device-checklist.md` D1-1, D1-2). A background start through `StartMemoIntent` failed (D1-3); the fix of Issue 212 has no device re-test.

### Re-test after Wave 17 I7/I8/I9/I10 (2026-10-30 evening, build `459a517`, iPhone 15, iOS 26.6.1)

Detail and evidence: `device-checklist.md`, section "Wave 18 D1". **Verdict: S1 is half answered.** Control Center starts a take through the `LiveActivityIntent` fix and opens the app (memo `a66fc402`), which is the PRD's accepted fallback. The Lock Screen control still does nothing, also after the owner unlocks; Apple's rule is that a Lock Screen button is inactive until the device is unlocked, so "start without unlocking" cannot be a pass criterion for a button, and the remaining no-op after unlock is unexplained (no log, see below). Island Resume still fails (`cd6f0e19`: "engine resume failed"), the stale "Processing" activity still outlives its take, and Stop from the History banner no longer hits the watchdog (`3fefefed`). The `ddaad4d8` tail is an unfinalised m4a with no sample table and cannot be recovered with stock tools.

### Lock Screen control (Wave 18 I7, passed on the device 2026-11-06, checklist D1-1)

The re-test left the Lock Screen press silent. Apple's rules (researched 2026-10-31): a control's intent runs in the widget extension, in the background, and only an `OpenIntent` in both targets
makes the system open the app; a Lock Screen button is inactive until unlock, and `authenticationPolicy = .requiresAuthentication` makes the system ask for it before the intent runs. The control now runs
`OpenRecorderIntent: OpenIntent` with that policy (TDD §4 Start paths); `StartMemoIntent` stays for Siri and Shortcuts. Not documented, so the device decides: the screen the person lands on after the unlock
prompt, and whether a background `AudioRecordingIntent` may open the microphone from a locked device. Steps and the headless pass criteria (`intent.perform` with `process=com.jkrumm.iris`): `device-checklist.md` D1-1.
