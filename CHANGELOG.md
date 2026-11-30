# Changelog

Each entry is one TestFlight build of the iOS, tvOS and macOS apps, labelled
`version (build)` as set by `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`
in `project.yml`. Version 1.0 hasn't shipped to the App Store yet, so its
store "What's New" text stays "First release."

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
