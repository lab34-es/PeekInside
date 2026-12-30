# PeekInside

> Discover what operations, files, subprocesses, connections and network traffic MacOs processes are handling.

PeekInside is a security forensics tool for MacOS. It makes use of Endpoint Security, Network Extension, System Extensions, XPC and [mitmproxy](https://www.mitmproxy.org/) so you can see exactly what processes are doing.

![PeekInside Actions showing a demo server opening, reading, and closing site.css alongside a preview of the stylesheet](docs/images/peekinside-actions.png)

![PeekInside Traffic showing local HTTP requests and the response headers and HTML for GET /index.html](docs/images/peekinside-traffic.png)

*The demo server logged its own Read events. Live capture shows file opens and closes when enabled.*

> Please note Network Extension's granularity depends on the application being signed with an Apple's paid developer account. This prevents non-signed compilations of PeekInside from being acurate while showing "Connections" (netstat-like outpout). Other features work.

## Build and open PeekInside

On macOS 14 or later with Xcode installed, open Terminal in the project folder and run

```sh
./build.sh && open builds/
```

In the Finder window that opens, double-click the **PeekInside** app with the highest build number in parentheses.

## macOS APIs

| API or framework | How PeekInside uses it |
| --- | --- |
| SwiftUI and AppKit | Display the process list, timeline, and native tables. |
| Darwin (`libproc`) | List processes, identify their parents, and sample open sockets with `proc_listallpids`, `proc_pidinfo`, and `proc_pidfdinfo`. |
| Endpoint Security | Read process and file events through Apple’s [`/usr/bin/eslogger` tool](https://keith.github.io/xcode-man-pages/eslogger.1.html). |
| Authorization Services | Ask for administrator approval to start capture. The launcher uses the deprecated `AuthorizationExecuteWithPrivileges` function. |
| Network Extension, System Extensions, and XPC | In [specially signed builds](docs/guide.md#optional-network-extension), activate an `NEFilterDataProvider` and send connection details to the app. |

See the [full guide](docs/guide.md) for file previews, permissions, exports, troubleshooting, and development.
