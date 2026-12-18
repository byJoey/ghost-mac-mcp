# ghost-mac-mcp

[简体中文](README.md) · English

GhostMac is a Swift MCP server for macOS. It can capture a background window, send input to it and return a fresh screenshot. The optional Chrome extension works with individual tabs. Neither component needs a remote debugging port.

**Upgrading from 0.2.x?** Remove the old GhostMac Bridge extension and restart every MCP client using GhostMac. The old WebSocket bridge is gone. Follow the Chrome setup below to install the native host and load the new extension.

## Install with your AI agent

```text
Clone https://github.com/byJoey/ghost-mac-mcp.git to ~/ghost-mac-mcp, run `swift build -c release`, and register the absolute path to ~/ghost-mac-mcp/.build/release/ghost-mac-mcp as an MCP server named ghost-mac. Keep my other MCP settings. If I ask for Chrome control, run the same binary with --install-chrome-host and show me the path to chrome-extension/ for Load unpacked.
```

## Install manually

Use macOS 14 or newer. The release archive includes the Apple Silicon executable and extension. Extract it to a permanent directory. If you prefer to build from source, install Swift 6 with Xcode or Command Line Tools and run:

```bash
git clone https://github.com/byJoey/ghost-mac-mcp.git
cd ghost-mac-mcp
swift build -c release
```

Set `command` to the absolute path of your executable. Use the same build for all MCP clients and the Chrome host.

```json
{
  "mcpServers": {
    "ghost-mac": {
      "command": "/path/to/ghost-mac-mcp/.build/release/ghost-mac-mcp"
    }
  }
}
```

Restart your MCP client and call `check_permissions`. Grant Accessibility for desktop control and Screen Recording for screenshots in System Settings > Privacy & Security. Depending on how you launch the server, the entry may be your terminal or MCP host. Only enable this server for clients you trust with your desktop.

## Interface language

Menus, tool descriptions and GhostMac messages follow the first preferred macOS language. To override it for one MCP client, set `GHOSTMAC_LANG` to `zh` or `en` in that server's environment and restart it. The Chrome extension follows the Chrome interface language and includes Simplified Chinese, Traditional Chinese and English. Tool names and JSON keys stay the same.

## Use a virtual display

Call `virtual_display_create`, then pass `window_id` and `to_virtual_display: true` to `move_window`. GhostMac checks that the window fits before moving it. When you finish, move the window back with `x` and `y`, then call `virtual_display_destroy` in the same MCP session.

With a bottom Dock, GhostMac puts the virtual display above an existing display so the bottom edge is not exposed. A left or right Dock uses the opposite side. If the layout cannot fit the virtual display, reduce its size. Mirroring and a second simultaneous GhostMac display are not supported. GhostMac checks that the Dock is off the virtual display before moving a window there. It does not pin the Dock to a specific physical monitor. macOS may move it between your physical screens when the layout changes.

Windows on the virtual display reject `focus: true` and `delivery: "hid"`. If an app needs physical input, return the window to a physical screen first.

## Work from a screenshot

1. Call `list_windows` and choose a `window_id`. A name or title that matches several windows is not enough.
2. Call `screenshot_window` with that ID. It returns a JPEG, a `capture_id` and the scale for `click_window`.
3. Pass the `capture_id` to `computer_actions` in the same MCP session. Use **pixels in the returned image**, starting at the top left. This example clicks a text field and types into it. Replace the coordinates and ID with values from your screenshot.

```json
{
  "capture_id": "replace-with-the-latest-capture-id",
  "actions": [
    {"type": "click", "x": 200, "y": 224},
    {"type": "type", "text": "Hello"},
    {"type": "wait", "ms": 250}
  ]
}
```

A successful batch returns the next screenshot and a new ID. Only the latest frame is valid. Its ID expires after 120 seconds and is consumed when execution starts. A new screenshot, another write tool or a pause invalidates it. A batch checks the owner, window ID and bounds before each step. It cannot tell whether page content changed inside an unchanged window. Use separate batches for navigation, confirmation dialogs and actions you cannot undo.

| Action | Parameters |
| --- | --- |
| `click` | `x`, `y`, optional `button` of `left` or `right` |
| `double_click`, `move` | `x`, `y` |
| `drag` | `path` with 2 to 64 points, each containing `x` and `y` |
| `scroll` | `x`, `y`, `scroll_x`, `scroll_y` in pixels. Positive values scroll right and down. |
| `keypress` | `keys`, for example `["cmd", "a"]` or `["Return"]` |
| `type` | `text` |
| `wait` | `ms`, 500 by default, up to 2000 |
| `screenshot` | Optional final step. The batch always captures a fresh frame on success. |

Each batch accepts up to 12 actions, 5 seconds of waits and 2048 UTF-16 code units of text. Invalid steps are rejected before any input. On a runtime error, `completed_actions` counts the steps already dispatched. Some input may have reached the app even if the last step failed. Inspect a new screenshot instead of repeating the batch.

## Chrome setup

Use Google Chrome 120 or newer. The extension can read and change HTTP and HTTPS pages in the profile where you load it. Use one profile at a time.

1. Run `.build/release/ghost-mac-mcp --install-chrome-host` from the source directory, or `./ghost-mac-mcp --install-chrome-host` from the extracted archive. This registers the current executable in Chrome's per-user `NativeMessagingHosts` directory.
2. Open `chrome://extensions`, enable Developer mode and choose **Load unpacked**. Select `chrome-extension/` from the same build.
3. Check that the extension popup says **Connected** and `check_permissions` returns `chrome_extension_connected: true`. Reload the extension after replacing the binary. If the path changes, rerun the install command first.

The extension allows up to 30 seconds for startup. It reconnects automatically after a disconnect, or you can click **Reconnect**. Reconnecting never replays earlier commands.

Chrome starts the native host. The host checks the Chrome parent and extension origin. MCP clients communicate with it over a per-user Unix socket and check the peer's user ID and code signing hash. This protects the browser channel from unrelated processes, but anyone able to run the same local executable as you can use its MCP tools.

`chrome_open_tab` groups new tabs under **AI** by default. Pass `grouped: false` to leave a new tab ungrouped. Editing a pre-existing tab never adds it to the cleanup list. **Close grouped GhostMac tabs** only targets tabs created in this browser session that are still in their original group and not pinned. A group name alone does not establish ownership.

For page writes and closing tabs, pass an explicit `tab_id` from `chrome_list_tabs`. `chrome_eval` is disabled unless the MCP client starts GhostMac with `GHOSTMAC_ALLOW_EVAL=1`. Sites may block it through Content Security Policy. To uninstall, remove the extension and run the same executable with `--uninstall-chrome-host`.

## Tools

| Tools | Use |
| --- | --- |
| `check_permissions`, `list_windows` | Inspect permissions, pause and connection status, window IDs, PIDs and bounds. |
| `screenshot_window`, `computer_actions` | Capture a single window and act on its pixels. |
| `click_window`, `scroll_window` | Use logical window points, or screen points with `relative: false`. The standalone scroll tool uses lines, positive up. |
| `type_text`, `press_key` | Send text or a shortcut to an app or PID. Include `window_id` if the process has multiple windows. |
| `get_ui_elements`, `ax_press`, `ax_set_value`, `click_menu` | Inspect Accessibility controls, press a unique match, edit a text field or follow an exact menu path such as `View > Scientific`. |
| `virtual_display_create`, `move_window`, `virtual_display_destroy` | Create a software display, move a window and check its reported position, then remove the display. |
| `chrome_list_tabs`, `chrome_open_tab`, `chrome_close_tab` | List, open or close Chrome tabs. |
| `chrome_read_page`, `chrome_click`, `chrome_fill`, `chrome_eval` | Inspect a page, click by unique CSS selector or exact visible text, fill a field or run optional page JavaScript. |

`click_window` uses process-directed events for native apps and a single Accessibility action for Electron or Chromium in `auto` mode. There is no automatic physical mouse fallback. Use `delivery: "hid"` only if you intend to move the physical cursor briefly. The exact window must be frontmost and the click point unobstructed. `computer_actions` never requests HID and rejects Chromium drag and double-click steps.

## Pause and recovery

**Pause Control** in the menu bar stops further input from that server, including queued writes and virtual display changes. Resuming does not replay those writes. You can still inspect windows and tabs. The Chrome popup also has a separate **Pause** switch for browser writes. Neither switch undoes events already sent. If you run several MCP clients, each server has its own menu bar item.

The server accepts newline-delimited JSON requests up to 1 MiB. It queues up to 16 outstanding tool calls and runs one at a time. Closing stdin drains accepted requests and exits. Cancel a queued call with `notifications/cancelled`. After a Chrome timeout, inspect the tab before retrying.

## Tests and limits

Run `Scripts/test-swift.sh` and `node --test Tests/Chrome/*.test.js`. Node is only needed for extension tests. The server has no external Swift packages.

After a release build, run `python3 Tests/Desktop/smoke.py` on a Mac with the permissions above and a separate secondary display for a desktop check. It opens a temporary AppKit window on the GhostMac display or a secondary monitor, sends input only to that window and compares the events it received with the requested coordinates and text.

On Apple Silicon with macOS 26.7.3 and Swift 6.3.1, an AppKit test window received background clicks at the requested coordinates, a drag, scrolling, Unicode text and key events. Accessibility presses and field writes were read back. Moving that window onto a 1280 × 800 virtual display and removing the display were checked against WindowServer. Chrome 159 was tested in a separate profile with local pages, including pause and grouped-tab cleanup.

- Some apps ignore background keyboard or mouse events. An event being posted does not prove the application acted on it. Check the returned screenshot or read the Accessibility tree.
- Minimized windows and Stage Manager thumbnails may not have a usable frame. A screenshot may be blank or time out.
- Window routing and virtual displays use private macOS interfaces, including `SkyLight`, `CGEventSetWindowLocation`, event field 51, `_AXUIElementGetWindow` and `CGVirtualDisplay`. System updates can change them. This build has not been tested on Intel, macOS 14 or macOS 15 desktops.

## License

MIT
