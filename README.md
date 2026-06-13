# iDRAC Controller

A macOS menu bar app for remotely **powering on** and **off** a Dell server via the iDRAC **Redfish** API.

## Features

- Menu bar icon (no Dock icon).
- **Power On** the server (`ResetType=On`).
- **Power Off** the server — hard power cut (`ResetType=ForceOff`).
- Reads and displays the current power state (`On` / `Off`).
- **Virtual Console Preview** — live screen thumbnail of the server
  (iDRAC7/8 via session login, iDRAC9 via OEM Redfish).
- Password stored securely in the **Keychain** (never in plaintext).
- Handles iDRAC's self-signed TLS certificate.

## Requirements

- macOS 13+
- Xcode / Swift 5.9+
- iDRAC with the Redfish API enabled (iDRAC 7/8 and newer)

## Build and run

### Ready-to-run `.app`

```bash
./build_app.sh
open "iDRAC Controller.app"
```

### Development mode

```bash
swift run
```

## Usage

1. After launching, click the menu bar icon (📟 `server.rack`).
2. Expand **Connection settings** and enter:
   - **iDRAC address** — e.g. `192.168.1.120` (host only, without `https://`),
   - **Username** — e.g. `root`,
   - **Password**.
3. Click **Save and connect**. The current power state will appear.
4. Use the **Power On** / **Power Off** buttons and **Refresh status**.

## How it works

### Power control & status (Redfish)

- Status: `GET https://<host>/redfish/v1/Systems/System.Embedded.1` → `PowerState` field.
- Action: `POST https://<host>/redfish/v1/Systems/System.Embedded.1/Actions/ComputerSystem.Reset`
  with body `{"ResetType": "On"}` or `{"ResetType": "ForceOff"}`.
- Auth: HTTP Basic Auth.

### Screen preview

- **iDRAC7/8**: form login at `/data/login`, the `ST2` token is sent as a header,
  a capture is triggered via `/data?get=consolepreview[...]`, and the image is
  downloaded from `/capconsole/scapture0.png`.
- **iDRAC9**: OEM Redfish action
  `.../DellLCService.ExportServerScreenShot` with `{"FileType": "Preview"}`,
  returning a base64-encoded PNG.

The preview requires an **iDRAC Enterprise/Datacenter** license; with an Express
license it may be unavailable.

## Security notes

- The app accepts iDRAC's self-signed certificate (typical for these devices),
  but only for the host configured in the settings.
- **Power Off** performs a hard power cut (`ForceOff`) — the operating system is
  not shut down gracefully.
