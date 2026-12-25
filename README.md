# Edge Speed

[![CI](https://github.com/aashishvanand/speed-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/aashishvanand/speed-ios/actions/workflows/ci.yml)

A native internet speed test for iPhone, iPad, Apple TV and Mac, built on the
public [speed.cloudflare.com](https://speed.cloudflare.com) endpoints. It
measures download, upload, idle and loaded latency, and jitter, then grades the
connection for streaming, gaming and video calls using Cloudflare's published
scoring.

> **Unofficial.** This is an independent project. It is not affiliated with,
> endorsed by, or supported by Cloudflare, Inc. "Cloudflare" is a trademark of
> Cloudflare, Inc.

## Features

- **Fixed-duration phases.** Idle latency, then download and upload with
  latency measured under load. A full or single connection run takes
  the same time on any link; a light one can end sooner.
- **Live graph.** Throughput is sampled every 200 ms and drawn as the test runs.
- **Network quality.** Video streaming, online gaming and video chatting are
  graded with the same thresholds speed.cloudflare.com uses.
- **Clear failures.** Offline, data not allowed, captive portal, rate limited
  and dropped connection are each reported as such, never as a 0 Mbps result.
- **Data-aware.** A test starts on its own only on an unmetered connection
  without Low Data Mode, and automatic starts can be turned off entirely
  (Options → Start Tests Automatically). Each result shows how much data the
  run used. A tap always works.
- **Test types.** Options → Test Type has Full, Light (at most 25 MB each way,
  also offered when the network is metered) and Single Connection (what one
  download or stream gets).
- **Both directions at once.** Options → Also Test Both Directions at Once adds
  8 s of downloading and uploading together, and reports the latency meanwhile.
  Home links often struggle most then, as in a video call during a backup. Off
  by default, because it adds time and data.
- **IPv4 and IPv6.** Each result shows which one the test used. Options →
  Compare IPv4 and IPv6 Latency measures the idle latency over both, side by
  side. Off by default. The comparison isn't kept in History.
- **Local history.** The last 200 results, stored on the device only, with a
  chart of speed and loaded latency over time, filters by connection, network
  and test type, and an optional name for each result.
- **Widget and control.** On iPhone, iPad and Mac, a widget shows the last result,
  and a Control Center or Lock Screen button opens the app and starts a test,
  with the same metered-network warning as a tap.
- **Accessible.** VoiceOver labels and announcements, Dynamic Type up to the
  largest accessibility sizes, and Reduce Motion.

## How it measures

The engine follows the protocol of speed.cloudflare.com and its open-source
engine, [cloudflare/speedtest](https://github.com/cloudflare/speedtest).

| Measurement | Request | Method |
|---|---|---|
| Latency | `GET /__down?bytes=0` | Request start to response start, minus the server time the edge reports in `Server-Timing`. Connection setup isn't counted. |
| Download | `GET /__down?bytes=N` | 6 parallel workers for 8 s. Bytes are counted as they arrive and never buffered. |
| Upload | `POST /__up` | 6 parallel workers for 8 s, counted from send progress. Bodies start at 16 KB and grow with the link, because the system counts a large body as sent before a slow link has carried it. |
| Loaded latency | `GET /__down?bytes=0` | Probed throughout each transfer phase. |
| Metadata | `/meta`, `/cdn-cgi/trace`, `/locations` | Data center, ISP and map location. Fetched alongside the test, never blocking it. |

- **Headline numbers.** Throughput is sampled every 200 ms, and the first 20% of
  each phase (at least 1 s) is dropped as TCP ramp-up. Download is the 90th
  percentile of the remaining samples. Upload is their average, because the
  system reports sent bytes in bursts and a percentile would pick out the bursts
  or the gaps. On a steady link, the average and the percentile agree. On one
  whose rate swings, download can read near the top of the swing: a 5 Mbps
  average with regular 0.3 s gaps measured 7.2 Mbps. speed.cloudflare.com reports
  a 90th percentile over per-request measurements for both, so results can differ.
- **Light test.** The workers share a budget of 25 MB per phase and take from it
  before each request, so requests in flight can't add up to more. A dropped
  request, or any upload, is charged in full. The phase ends
  when the budget is spent or after 8 s. When the budget ends it, upload is all
  bytes over the whole time, and download is never less than that, because so
  short a phase may have no steady part.
  Above roughly 25 Mbps, ramp-up is a larger share of the test, so results can
  read lower. Latency probes and metadata add a little on top.
- **Single connection.** The same test with one worker instead of 6. Each worker
  has its own HTTP/1.1 connection.
- **Both directions at once.** The optional last phase splits the usual workers,
  3 downloading and 3 uploading for 8 s (one each in a single connection test),
  so latency probes don't queue behind extra connections. It reports latency
  only, and its data counts towards the data used. The bufferbloat grade and the
  note on video calls use it when it's the worst of the three; the quality grades
  don't, so they stay comparable with speed.cloudflare.com and with runs without
  it. A light test skips it, to stay within its limit. If either
  direction is refused or dropped and hasn't recovered by the end, the result keeps its speeds and shows this
  latency as not measured.
- **IPv4 and IPv6 latency.** The system picks the version for a normal request,
  so the comparison opens one connection for each that allows only that version.
  After the idle-latency probes, it sends 6 probes on each, taking turns, and
  reports the medians. The whole step ends within about 4 s. A version that
  can't connect shows as not available, and the test carries on. The version the
  test itself used comes from the address in `/cdn-cgi/trace`.
- **Jitter.** The mean absolute difference between consecutive idle-latency
  samples.
- **Quality grades.** A direct port of the AIM scoring tables in
  `cloudflare/speedtest`. When a metric the tables need wasn't measured, no
  grade is shown rather than a guessed one.
- **Error pages are never counted.** A response's status is checked when its
  headers arrive. A non-2xx body is cancelled before any of it counts as
  throughput.

### Limitations

- Packet loss isn't measured. Cloudflare measures it over WebRTC through a TURN
  server, which this app doesn't use. The scoring treats it as 0, which is also
  what Cloudflare's engine does when it's unavailable.
- One server per run: the data center Cloudflare's anycast routing picks.
- The IPv4/IPv6 comparison covers idle latency only, not speed.

## Architecture

```
App/
  Shared/            SwiftUI views used by every platform
  CFSpeed/           iOS and iPadOS app
  CFSpeed-tvOS/      tvOS app
  CFSpeed-macOS/     macOS app (sandboxed, outgoing network only)
  Widgets/           Last-result widget and the control, for iOS and macOS
  CFSpeedWidgets*/   Info.plist and entitlements of the two widget extensions
Packages/CFSpeedKit/ The engine, as a Swift package with no dependencies
project.yml          XcodeGen spec; the .xcodeproj is generated from it (committed for Xcode Cloud; rerun xcodegen after editing)
```

Key types in `CFSpeedKit`:

- **`SpeedTestRunner`** runs the phases in order and publishes live state to the
  UI. It is `@MainActor` and `@Observable`. Each run has an ID, so a cancelled
  or superseded run can never write over a newer one.
- **`CloudflareClient`** wraps the endpoints. It uses an ephemeral session with
  no cache, cookies or credentials, so no request is answered from local state.
- **`TransferDelegate` and `ByteCounter`** count bytes straight from URLSession
  delegate callbacks into a lock-protected counter. An actor would need a task
  per callback, thousands per second, all competing with the sampling clock.
- **`HistoryStore`** keeps results in SwiftData, local only, with CloudKit
  explicitly disabled, pruned to the newest 200. The store stays in the app's own
  container: SwiftData would otherwise move to the app group's, leaving existing
  history behind.
- **`LatestResult`** is the copy of the newest result the widget reads, a small
  file in the app group. The app rewrites it after every change to History.

The package builds in the Swift 6 language mode with complete data-race
checking, as do all three apps.

## Requirements

- Xcode 27 or later
- iOS, iPadOS, tvOS and macOS 26 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Getting started

```bash
brew install xcodegen
xcodegen generate
open CFSpeed.xcodeproj
```

To run on a device, set your own team, bundle IDs and app group in
`project.yml`, and the same app group in `LatestResult.appGroup`. The app group
(`group.me.aashishvanand.speed`) has to be registered to the team and enabled
for the app and the widget extension, or a signed build, such as one for a device
or TestFlight, can fail to sign. An unsigned simulator build runs without it, but
its widget stays empty.

## Testing

The engine tests run against an in-process fake of speed.cloudflare.com (a
`URLProtocol` stub), so they're fast and send no network traffic:

```bash
cd Packages/CFSpeedKit
swift test
```

One integration test runs a real (shortened) test against speed.cloudflare.com.
It's skipped unless you opt in:

```bash
CF_SPEEDTEST_LIVE=1 swift test --filter SpeedTestRunnerIntegrationTests
```

UI tests (from the `CFSpeedUITests` / `CFSpeedTVUITests` / `CFSpeedMacUITests`
targets) cover the accessibility tree, landscape, Dynamic Type,
swipe-to-delete, the History chart, filters and names, and — with the simulated remote — tvOS focus scrolling and the
long-press delete menu, plus the same accessibility tree and History sheet on
the Mac. They run in the Debug demo scenes, so they too send no network
traffic. Run them locally against a booted simulator (and the Mac):

```bash
xcodebuild test -project CFSpeed.xcodeproj -scheme CFSpeed \
  -destination 'platform=iOS Simulator,name=iPhone 17e'
xcodebuild test -project CFSpeed.xcodeproj -scheme CFSpeed-tvOS \
  -destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)'
xcodebuild test -project CFSpeed.xcodeproj -scheme CFSpeed-macOS \
  -destination 'platform=macOS'
```

Xcode Cloud runs the engine tests before every release archive
(`ci_scripts/ci_pre_xcodebuild.sh`), and a failure stops the build. The GitHub
Actions workflow, which runs the engine tests on macOS, iOS and tvOS and builds
all three apps, runs on pull requests to `dev` and `testflight` (except
docs-only ones), and manually from the Actions tab.

## Localization

The UI is English-only for now, with `App/Shared/Localizable.xcstrings` (shared
by all three app targets) as the hook for translations. It already holds every
static UI string. The status-line strings and the engine's failure titles are
composed at runtime and stay English until a second language is added. Refresh
the catalog after adding or changing UI strings:

```bash
xcodebuild -exportLocalizations -project CFSpeed.xcodeproj \
  -localizationPath <somewhere-temporary> -exportLanguage en
```

## Branches and releases

- `dev`: day-to-day work. Pull requests run GitHub Actions CI.
- `testflight`: release branch. Xcode Cloud archives the iOS, tvOS and macOS
  apps from each push and uploads them to TestFlight. To ship a build, open
  a pull request from `dev` into `testflight`
  (`gh pr create --base testflight --head dev`) and merge it. The pull request
  runs GitHub Actions CI across all platforms, and Xcode Cloud runs the engine
  tests before archiving.
  A direct `git push origin dev:testflight` is rejected after the first
  merge, because `testflight` then has merge commits that `dev` lacks.

Xcode Cloud doesn't run XcodeGen itself, so `ci_scripts/ci_post_clone.sh`
generates `CFSpeed.xcodeproj` before it builds, with a pinned XcodeGen release
whose SHA-256 is checked before it runs. The GitHub workflow uses the same script.

The version and build number for all three apps are `MARKETING_VERSION` and
`CURRENT_PROJECT_VERSION` in `project.yml`. Raise the build number for each
TestFlight upload and add an entry to [CHANGELOG.md](CHANGELOG.md).

## Privacy

The app has no analytics, no tracking and no account. Measurement traffic goes
only to speed.cloudflare.com; the server map is drawn by Apple Maps. Test
history stays on the device. See the [privacy policy](https://speed-ios-website.aashishvanand.workers.dev/privacy)
and [terms of use](https://speed-ios-website.aashishvanand.workers.dev/terms). The site is
a Cloudflare Worker, and its source is in the private `speed-website` repository.

## Publishing

`AppStore/README.md` (local only, gitignored) has the store listing,
privacy-label and review answers.
`scripts/generate-icons.swift` draws every app icon, and
`scripts/take-screenshots.sh` captures store screenshots from a Debug-only
demo mode (`-demo result|download|both|details|history`) with sample data.

## Acknowledgments

- [cloudflare/speedtest](https://github.com/cloudflare/speedtest), for the
  measurement protocol and quality scoring.
- [cloudflare-speed-cli](https://github.com/kavehtehrani/cloudflare-speed-cli),
  which inspired the engine's structure.

## License

[MIT](LICENSE)
