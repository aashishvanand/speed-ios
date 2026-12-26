# Changelog

Each entry is one TestFlight build of the iOS, tvOS and macOS apps, labelled
`version (build)` as set by `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`
in `project.yml`. Version 1.0 hasn't shipped to the App Store yet, so its
store "What's New" text stays "First release."

## Unreleased

### Engine

- **Upload speed is the average after ramp-up, not the 90th percentile.** iOS
  reports sent bytes in bursts, so the percentile could read about double the
  real speed, or 0. Uploads saved in History by earlier builds keep their old
  number.
- **Upload works on slow connections.** Uploads now start at 16 KB and grow
  with the link, instead of starting at 5 MB. Below about 10 Mbps the large
  bodies gave a wrong speed or none at all.
- **A test that moves almost no data says so.** It now ends with "Not Enough
  Data" instead of a 0 Mbps result.
- **Cancelling a test right after starting it can't crash the app.** A request
  that was just about to start could be made after the test had closed its
  connection.

### App

- **Widget.** Shows the last result on the Home Screen or the Mac desktop. It
  updates after each test and when History is cleared.
- **Control Center button.** Opens the app and starts a test, from Control
  Center or the Lock Screen. The privacy notice and the metered-network warning
  still come first.
- **Light test.** It moves at most 25 MB each way, for capped plans. Choose it
  under Options → Test Type, or when the app warns about a metered network.
  Very fast connections may read lower than in a full test.
- **Single connection test.** Under Options → Test Type: measures what one
  download or video stream gets, rather than everything the link can carry.
- **Latency with both directions busy.** Options → Also Test Both Directions at
  Once adds 8 s of downloading and uploading together, as when a backup runs
  during a video call. The latency has its own row, counts towards the
  bufferbloat grade when it's the worst, and shows in History, on shared images
  and in a new column at the end of the CSV export. Off by default, because it
  adds time and data. Light tests leave it out.
- **IPv4 and IPv6.** Results show which one the test used. Options → Compare
  IPv4 and IPv6 Latency measures both and shows them side by side; on a network
  with only one, the other shows as not available. Off by default.
- **Results say which kind of test they came from**, on the result screen, in
  History, on shared images, in Shortcuts and in a new `test_type` column in
  the CSV export.
- **The data warning is accurate on fast connections.** A full test uses about
  1 GB each way at 1 Gbps, and more above that; it used to say 1 GB at most.
- **History shows a chart** of download and upload, or loaded latency, over
  time. VoiceOver reads it as one summary with the range and trend.
- **History can be filtered** by connection, network and test type. The filter
  stays on until you change it. Export still includes every result.
- **Results can be named**, such as "Living room". The name shows in History
  and in a new `name` column in the CSV export.
- **Ready for translation.** The status lines, error messages and labels put
  together while the app runs are now in the String Catalog. The CSV export
  and the values Shortcuts returns stay in English. Siri phrases have a catalog
  of their own, and on Apple TV a long title no longer runs under the buttons.
  Nothing changes in English.
- **Cancelling a test brings back the last result** instead of leaving an
  empty screen.
- **Deleting a result from History can be undone** for a few seconds.
- **History export always includes the newest result.** With History open, a
  test that finished once 200 results were stored was missing from the file.
- **Clear All reads correctly** when there is only one result.
- **A result that couldn't be saved shows once in History.** On iOS, tvOS and
  macOS 26 it could briefly appear twice.
- **Going back to an older build no longer loses History.** The older build
  still starts with an empty History, but updating again brings the earlier
  results back beside the ones it recorded.

### Mac

- **A running test keeps the Mac awake** and isn't slowed by App Nap when the
  window is hidden or minimized.

## 1.0 (4) — 2026-12-06

### Apple TV

- **A whole result fits on one screen.** The numbers and Test Again sit on
  the left, Network Quality, Server Location and Latency Measurements on
  the right, so nothing is below the fold.
- **History opens full screen.** It was a narrow card the result screen
  showed through, which overlapped the text; now every row shows download,
  upload, latency and jitter on one line.
- **History and Options show their full names.** They moved from the nav
  bar, which cut them to "Hi…ry" and "O…ns", into the page beside the
  title.

### Mac

- **The window resizes like a browser window.** It can no longer shrink to
  its title bar (minimum 420×612), and once it's wider than 820 pt the
  results move into a second column beside the numbers, as on iPad.
- **Start Test and Test Again are Liquid Glass capsules**, like the cards
  and toolbar buttons, instead of a flat blue push button.

### iPhone

- **The screen stays awake while a test runs**, so a slow test isn't
  cancelled by auto-lock near the end.

### Engine

- **Uploads on fast connections measure higher, closer to the link's real
  speed.** Upload requests now grow toward about one second of transfer
  each (5 MB up to 50 MB), as downloads already did; a fixed 5 MB body let
  per-request overhead understate fast uplinks.
- **Latency probes can't be made to read an unbounded reply**: at most
  16 KB of body is read; the timing is unchanged.

### Privacy and security

- **The privacy manifest declares UserDefaults** (reason `CA92.1`, the
  app's own settings), as App Store upload requires.
- **Exported CSV files are safe to open in a spreadsheet**: a network name
  starting with `=`, `+`, `-` or `@` is written as text, not run as a
  formula.

### TestFlight: what to test

```
- Apple TV: after a test, the whole result should fit on screen with no scrolling. Open History: it should fill the screen with nothing showing through, and the History and Options buttons should read in full.
- Mac: drag the window as small as it goes; the numbers and Test Again should stay visible. Widen it past about 820 pt after a test: the cards should move into a second column beside the numbers.
- iPhone with Auto-Lock at 30 seconds: start a test and don't touch the phone; it should finish without the screen locking, and lock normally afterwards.
- Fast connection (ideally 500 Mbps+ upload): compare upload with speed.cloudflare.com in a browser; it should be closer than in build 3.
- History → Export on iPhone or Mac: the CSV should open cleanly in Numbers or Excel.
```

## 1.0 (3) — 2026-11-30

### Privacy

- **A privacy notice now comes before the first test**, as on
  speed.cloudflare.com: running a test shares your IP address with
  Cloudflare, which estimates your city, country and ISP network from it.
  No test starts, automatically or by tap, until you choose Continue; Not
  Now leaves the app idle. Options → Privacy and Speed Test shows it again.
  On Apple TV, which can't open web pages, the policy addresses are shown as
  text.

### Engine

- **Losing the connection partway through a test now ends it as "Connection
  Lost"**, as speed.cloudflare.com and Speedtest by Ookla do. Before, only a
  phase that moved no bytes at all failed, so a cut partway through finished
  with a result built from the seconds before it. A phase now fails at once
  when the system reports no network path (`NWPathMonitor`), or after 3 s
  without data following a failed request; a single dropped request on a
  working link still finishes. If the path is down because data is turned off
  for the app, it fails as "Data Not Allowed". Ported from the Android app,
  with the same three tests (`ConnectionLossTests`).
- **An upload the server refuses now always ends as "Test Refused"**, never
  as a ~0 Mbps result. A refused request still in flight when the phase ended
  never got its status, so its sent bytes stayed counted and the phase passed
  as a measurement. A phase now fails with the refusal whenever the server
  accepted none of its requests. Ported from the Android app
  (`PhaseVerdictTests`).

### TestFlight: what to test

```
- Delete and reinstall (or a fresh install): the privacy notice should appear before the first test, whether it starts automatically or you tap Start. Not Now should leave the app idle; Continue should start the test.
- Options → Privacy and Speed Test should show the notice again with just Done. Check the policy links open (on Apple TV they appear as text).
- Turn on Airplane Mode or switch off Wi-Fi partway through a test: it should end as "Connection Lost", not show a result.
- Turn off Mobile Data for Edge Speed in Settings and start a test on cellular: it should end as "Data Not Allowed".
```

## 1.0 (2) — 2026-11-25

### Accessibility

- **Increase Contrast:** the quality grades (Great, Good, Average, Poor, Bad)
  now follow the system setting. Light mode uses darker shades and dark mode
  paler ones, all at least 7:1 against their card.
- **VoiceOver on the Mac now reads the numbers.** macOS was dropping the value
  from combined elements, so the download hero, the stat chips and the history
  rows were read without their figures ("Download" instead of "Download, 412
  Mbps"). On the Mac the value is now part of the label.

### Testing

- New Mac UI test target, `CFSpeedMacUITests`, covering the result screen's
  accessibility tree, the map being hidden from VoiceOver, and the History
  sheet. It runs from the `CFSpeed-macOS` scheme.

### TestFlight: what to test

```
- Turn on Increase Contrast (Settings → Accessibility → Display & Text Size on iPhone/iPad, System Settings → Accessibility → Display on Mac) and check the grade colours in light and dark mode.
- On the Mac, turn on VoiceOver and check that the download and upload speeds, the latency and jitter chips, and each History row are read with their numbers.
```

## 1.0 (1) — 2026-11-20

First TestFlight build.

- Speed test against speed.cloudflare.com: download, upload, idle and loaded
  latency, and jitter, with network quality grades for video streaming,
  online gaming and video chatting.
- Live throughput graph, a map of the server location, and your network's ISP.
- History saved on the device, with a detail view per result and CSV export.
- Data use: Start Tests Automatically can be turned off, the result shows how
  much data a run used, and a manual start on a metered connection asks first.
- iPhone, iPad, Apple TV and Mac apps sharing one bundle ID.
- Accessibility: VoiceOver labels throughout, Dynamic Type, Reduce Motion,
  and grade colours that clear 4.5:1 in light mode.
