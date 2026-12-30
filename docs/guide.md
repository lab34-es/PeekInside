# PeekInside guide

A native macOS 14+ process browser built with SwiftUI and AppKit. Open the newest **PeekInside** app in **builds/** to browse the current process list. Search by executable path, name, or PID. The idle list refreshes every three seconds.

- **Actions** shows the selected process’s recorded timeline, newest first. Select a row to read its path and details, or use its context menu to copy the action. The waveform beside a process means it has actions you can inspect, even after it exits.
- Turn on **Include subprocesses** in **Actions** to see events from the selected process and all generations of descendants, including those that have exited. The **Process** column shows each name and PID. Search by either, or choose **Show Process** from a row’s context menu. Events shared by parent and child appear once. The switch starts off and keeps its setting as you navigate.
- **Subprocesses** shows direct children. Click a child’s action count to open its timeline, double-click the row or use its chevron. Click the parent name to move up. The back arrow shows the process and tab it will return to. Click it or press ⌘[.
- **Connections** shows TCP and UDP activity, including listening ports. Its own **Include subprocesses** switch starts on so you can see network activity from helpers without changing the Actions view.
- **Traffic** monitors new outbound HTTP, HTTPS and WebSocket activity across your account using an optional local mitmproxy installation. The table shows the selected process and, by default, its bundled app helpers. Opening the tab leaves inspection off.
- **Open Log** (⌘O) reads JSON Lines from eslogger. Try [the four-generation example](../features/Actions/fixtures/subprocesses.jsonl) and select **zsh** (PID 200). The switch changes its action count from 5 to 16. You can also try [the four-event example](../features/Activity/fixtures/touch.jsonl) and open zsh’s touch child. Neither example requires capture permissions.

## File preview

Select an action with a file path to open a resizable, read-only inspector beside **Actions**. It shows the current contents on this Mac, including when you inspect an exited process or a saved log. The event records a path, so the file may have changed since capture. For renames and links the inspector follows the destination. Directories, devices, pipes and sockets are skipped.

- Files up to 5 MB (5,000,000 bytes) open automatically. For a larger file, choose **Open Preview** or **Cancel**. Approval applies to that selection and file version. Refreshing or selecting the file again asks for fresh approval.
- **Automatic** checks the file’s contents regardless of its name or extension. It recognizes PDFs, UTF-8, common UTF-16 and UTF-32 logs with or without a byte order mark, and Western text in Windows-1252. Logs can contain occasional damaged bytes or control characters and still open as text. Other binary files appear as hexadecimal bytes and ASCII.
- PDFs open inside the inspector. Use the page arrows, zoom buttons and **Fit to Width** to read the document. For a locked PDF, enter the password and choose **Unlock PDF**. The app does not save the password. If the file is incomplete, refresh the preview after writing finishes or choose **View Hex**.
- Use the format menu beside the file size to choose **Automatic**, **Text** or **Hex**. Changing formats returns to the start of the file. Selecting a different action restores **Automatic**.
- Text previews have line numbers, a line and column indicator, line wrapping, selection, copy and Find. Use the page arrows for very large text files and longer binary files. Find searches the current page.
- If the file is missing or unreadable, the inspector explains why. Use **Check Again** or the refresh button after restoring it. The app reads files with your current permissions and doesn't save their contents in the recording.

## Connections

Open **Connections** to begin observing the Mac’s visible sockets. The local build needs no developer account, administrator prompt or eslogger session for this view. The app samples about once per second, including while you browse other tabs. Live eslogger capture also starts observation. Use the pause button on the tab or **File → Pause Connection Observation** to pause it.

- **Selected** shows the current process and any included descendants. **All Processes** shows every observed owner. Click a process in the sidebar to return to its connections. The network icon and count identify processes with history. Use the filter beside the sidebar search to show only those processes.
- The time beside **Socket snapshots** shows when the last sample finished. Use **Refresh Now** to take another sample. If a selection has no sockets, **Show All Connections** offers a direct way to see activity elsewhere.
- Use **Active** for ongoing connections, **Closed** for observed closures, and **Listening** for TCP listeners and bound UDP ports. **External** shows bindings beyond loopback. A firewall or router can still prevent access.
- Search by IP, port, process, PID, protocol, direction or observed hostname. Click a row for timestamps, endpoint details and the source. Double-click a descendant's connection to open its process.
- **Likely in** and **Likely out** are estimates based on a matching TCP listener in the process. Inherited sockets and listeners that close early can make these estimates wrong. **Unknown** means the direction was unavailable. **Last seen** means observation was interrupted. Short flows may occur between samples, and macOS can limit access to protected processes.
- **Save Connections…** exports the current scope to a local SQLite file with an `.esconnections` extension. The saved scope includes rows hidden by search or status filters. **Open Log…** reopens the archive offline. Ordinary eslogger JSON Lines files do not contain this history. Starting another capture or returning to current processes replaces the session.

The app retains up to 50,000 closed connection records plus the current observations in memory. Connection metadata may reveal sensitive addresses, paths and hostnames. Connections does not collect packet payloads or issue DNS lookups. The connection history is written to disk only on export.

## Traffic inspection

1. Install [mitmproxy](https://mitmproxy.org/downloads/) with macOS [local capture](https://docs.mitmproxy.org/stable/concepts/modes/#local-capture) support. On Apple silicon, use `brew install --cask mitmproxy`. PeekInside looks for `mitmdump` in `/opt/homebrew/bin`, `/usr/local/bin` and `/Applications/mitmproxy.app/Contents/MacOS`. The app and ordinary connection tracking work without it.
2. Select a running app you control. Choose **Traffic → Set Up Traffic…** and **Generate CA**, or import a [development CA](https://docs.mitmproxy.org/stable/concepts/certificates/) with its matching unencrypted RSA private key in one PEM. Generated certificates last 90 days. The local signing key lives in a private directory under `~/Library/Application Support/PeekInside/Traffic`. Keep `mitmproxy-ca.pem` private.
3. Use **Show Certificate** to select the public `mitmproxy-ca-cert.pem` for your test client's trust store. Prefer trust scoped to the test client. **Open in Keychain Access…** lets you review broader trust manually. Verify the SHA-256 fingerprint first. Refresh shows the basic macOS trust check. Individual clients can apply different policies. Add pinned or incompatible hostnames to **Exclude hosts** before starting. Exclusions include subdomains. Connections may fail if the client rejects the certificate.
4. Use a test account where you’re authorized to inspect traffic from all running apps. To retain body previews for one app, select its process and enable **Retain body previews**. Choose **Monitor All Processes** to begin account-wide inspection. Approve mitmproxy's own Network Extension if prompted. This is separate from the optional Connections provider. PeekInside does not change system proxy settings or automatically install trust. To correlate traffic with recorded actions, start the eslogger recording first.
5. Trigger a new request in the app. Select a row to inspect timing, TLS, headers and body previews. Use **Stop Traffic** from any tab. Opening a log, replacing or stopping a recording, or closing the window also stops inspection. Remove any trust you added from your client or Keychain Access after testing. **Remove…** deletes the local CA files only.

**Viewing traffic.** Select any process to see its retained requests, including those captured before you selected it. Switching selections or exiting an app leaves monitoring running. The table, details, search, request count and export follow the same selection.

**Chrome and other apps with helpers.** Select the main app and leave **Include app helpers** on. This includes descendants running from inside that app’s bundle. The **Process** column identifies the actual owner. Right-click a request and choose **Show Process** to open its helper, or turn the switch off to see only the selected process. Body previews stay tied to the exact process chosen during setup.

**Scope and limits.** PeekInside updates the capture list from process snapshots. It includes accessible, running processes owned by the current account except PeekInside and its proxy. Short-lived helpers and connections opened before enrollment can be missed. The add-on uses the local redirector's stream PID and the app's process instance ID. It skips unidentifiable activity. The stream interface depends on mitmproxy internals, so check compatibility after upgrades. Previously opened sockets, unsupported protocols and pinned traffic may have only connection metadata.

**Headers and bodies.** Text shows decoded content for Brotli (`br`), gzip, deflate and Zstandard (`zstd`) with mitmproxy 12.3.2. Hex shows the original bytes. Sizes reflect the original payload. For each message with previews enabled, the app retains up to 16 KiB of original bytes and, for supported compressed bodies, up to 16 KiB of decoded content. Each preview indicates its own truncation. Unsupported or corrupt encodings still have a Hex preview. Streamed messages may lack a body or size.

**Missing bodies.** Check the request method and status in **Overview**. HEAD responses and statuses such as 204 and 304 carry no body. A 304 confirms a cached copy. Reload without cache to request a new copy. For nonempty messages, enable **Retain body previews** before starting the capture.

**Privacy.** The proxy processes decrypted traffic even when previews are off. The add-on strips URL queries and fragments. Request and response headers include vendor-specific fields and repeated values by default. A notice identifies omissions if a message reaches the 32 KiB header budget. The add-on masks recognized credential headers and most cookie values. Custom headers, paths and body previews may still contain secrets. Review exports before sharing.

**Retention and export.** PeekInside keeps the latest 500 transactions across all processes in memory. **Export** writes retained requests for the selected process and any included helpers to JSON, including any previews and rows hidden by search or protocol filters. After stopping, choose **Clear All…** to discard all processes’ traffic history.

Run `/usr/bin/python3 -B features/Traffic/proxy/test_traffic.py` for offline add-on tests. With mitmdump installed, run `mitmdump --no-server --set confdir="$(mktemp -d)" -s features/Traffic/proxy/check_codecs.py` to check the bundled codecs against synthetic responses. Swift tests use temporary CAs and a stand-in proxy without changing trust or intercepting network traffic.

## Recording

1. Choose a capture scope from the menu beside **Start Capture**. The default records process lifecycle events, signals, and common file changes. File opens and closes are optional because they can produce high traffic.
2. Press ⌘R and approve the macOS administrator prompt. If macOS denies Full Disk Access, the app opens a setup guide. You can also find it under **Help → Set Up Full Disk Access…** or in the capture menu.
3. In the guide, click **Open System Settings** and choose **Privacy & Security → Full Disk Access**. Turn on the copy whose build number matches the name shown in step 2 of the guide. If the app is missing, use **Show in Finder** to locate it, or use **Copy Path**, click **+** in Settings, press ⇧⌘G, and paste the path.
4. Choose **Quit & Reopen** if prompted, then start a capture again. Otherwise click **Retry Capture**. Press ⌘R to stop. The last session remains in memory until you open a log, start a new capture, return to current processes, or quit.

Full Disk Access gives the app access to all files on your Mac. Review [Apple’s explanation of the permission](https://support.apple.com/en-us/149699) before enabling it. **Not Now** returns to the current session without recording. Each numbered app has its own bundle identifier and needs a separate grant.

Capture is system-wide. Selecting a process filters the display. The initial snapshot shows current parent relationships. Historical actions and exited children are available only from a recording. A stopped session shows the last observed state. In a saved file, an absent exit event does not establish that the process is still running.

The app requests authorization directly through macOS and streams events from /usr/bin/eslogger. The app uses a single bidirectional channel and distinguishes startup diagnostics from event data. The app installs no daemon, handles no passwords, and writes no capture file. Paths and command arguments may be sensitive. The index omits execution environments. The [eslogger manual](https://keith.github.io/xcode-man-pages/eslogger.1.html) documents the permissions and the limitations of its changing JSON format.

### If access is already enabled

The administrator prompt and Full Disk Access are separate checks. An explicit `ES_NEW_CLIENT_RESULT_ERR_NOT_PERMITTED` means macOS denied Endpoint Security access. Use **Review Access…** to locate the running copy. Add the exact numbered copy with **+**, then quit and reopen that copy. Older builds can stay installed. The app leaves the denial visible after a retry so you can continue browsing. A timeout or an empty stream has a separate diagnostic.

Action history stays in memory and belongs to a specific process instance, even if macOS reuses its PID. Each process can retain up to 50,000 recent actions, with a shared limit of 200,000 rows. When the shared limit is reached, the longest timelines give up their oldest rows first. Each retained process with recorded actions keeps at least its most recent one. Action counts show available rows. When some actions have expired, the status bar shows the retained and recorded totals for the selection. Above 12,000 processes, the index drops 1,000 older records, preferring to retain parents. Malformed lines and records over 4 MiB count as skipped.

## Development

Open Package.swift in Xcode, or use the following commands with the Xcode command line tools. Each run of `./build.sh` creates a separate app under `builds/`, for example `PeekInside 1.6.1 (10).app` followed by `PeekInside 1.6.1 (11).app`. The app name, version, and local bundle identifier distinguish each copy. Keep `builds/.numbers` to avoid recycling build numbers after deleting old apps. A plain SwiftPM build compiles the executables.

The script signs locally by default. To use an existing Apple Development or Developer ID signing identity, set `CODE_SIGN_IDENTITY` when running the script. No third-party packages are required.

```sh
./build.sh
open builds/
swift test
./scripts/check-boundaries
```

The local capture launcher uses the legacy macOS Authorization Services function `AuthorizationExecuteWithPrivileges`. It only accepts one of three built-in event scopes and runs a fixed supervisor with the system recorder. Apple has deprecated this API. A distributed product should use a signed service with its own authorization policy.

### Optional Network Extension

The default build compiles the provider separately and packages the local socket observer. A provisioned build embeds the macOS system extension. It uses `NEFilterDataProvider` to allow every socket flow immediately, request closure reports and forward metadata to the app through a code-signing-restricted XPC connection. The socket inventory supplies listening ports and already-open connections. Missing events or a disconnected provider can limit the history.

For a signed build, set `CODE_SIGN_IDENTITY`, `NETWORK_APP_PROFILE` and `NETWORK_EXTENSION_PROFILE` before running `./build.sh`. Both profile variables are local paths to matching macOS provisioning profiles for explicit IDs. The extension ID must begin with the app ID and a dot. Both profiles need the [Network Extensions content filter capability](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.networkextension). The app also needs System Extension installation. The app group used by the Mach service is `TEAMID.APP_BUNDLE_ID`. Signed builds use the stable IDs in their profiles and retain numbered file names.

Follow [Apple’s deployment requirements](https://developer.apple.com/documentation/technotes/tn3134-network-extension-provider-deployment) for your signing type, including notarization for direct distribution. Place the signed app in Applications, open **Connections → ⓘ → Enable Network Extension**, then approve the macOS prompts. **Disable Network Extension** turns off this app's filter. Pausing observation disconnects the reader while leaving the filter configured. [Apple’s installation guide](https://developer.apple.com/documentation/systemextensions/installing-system-extensions-and-drivers) describes the activation checks.

## Feature architecture

This Swift adaptation follows [Lauren Tan’s description of Dune](https://mwolf.dev/library/live-poteto-creator-of-pstack-on-shipping-1-000-s-of-pr-s-a-month-at-spacex/live-poteto-creator-of-pstack-on-shipping-1-000-s-of-pr-s-a-month-at-spacex). Each feature owns its behavior, UI, and tests where applicable. Package.swift discovers host, native, ui, and tests directories under each feature and gives them separate Swift targets. The build checks compiler-parsed imports, including scoped imports.

| Directory | Responsibility |
| --- | --- |
| features/ProcessList | Running process snapshots, sidebar search and selection |
| features/ProcessDetails | Selected executable, identity and parent link |
| features/Actions | Single-process and recursive timelines, search, details and copying |
| features/FilePreview | File eligibility, approval, paging, decoding, numbered text, hex and PDFKit previews |
| features/Connections | Socket snapshots, Network Extension provider, XPC transport, history, SQLite archives and native table |
| features/Traffic | Account-wide proxy lifecycle, development certificates, mitmdump add-on and per-process traffic views |
| features/Subprocesses | Child table and drill-down controls |
| features/LiveCapture | Capture scope, authorization and stream lifecycle |
| features/FullDiskAccess | Native setup guide, System Settings shortcut and app location |
| features/LogImport | File selection and chunked reads |
| features/Activity | Shared event decoding, process identity, ancestry and history |
| packages/Contracts | Typed records and snapshots shared across boundaries |
| packages/NativeUI | Shared native controls |
| app/host | Session commands, cancellation and publication of snapshots |
| app/client | Window, commands, navigation and composition of feature views |

To add a feature, create a directory under features with a Swift-compatible name. Put each applicable layer in its own subdirectory. A native C target is available only to its own host target. Feature UI consumes projections and emits commands through callbacks. Wire these in app/client and compose host work in app/host. The build rejects direct imports between features and imports of host modules from feature UI.
