# ghost-mac-mcp

A Swift MCP server for macOS with no third-party packages. It controls desktop apps without moving your physical mouse cursor or raising background windows.

## How it works

- Sends mouse, scroll, and keyboard events directly to a target process with `CGEventPostToPid`, paired with Accessibility actions `AXPress`, `AXValue`, and `AXMenuBar`.
- Injects synthetic key-window focus records through `SkyLight` `SLPSPostEventRecordTo` so background windows can receive input without taking foreground focus.
- Captures individual windows with `ScreenCaptureKit` instead of full-screen screenshots.
- Exposes a menu bar status item alongside two click-through overlays: a virtual cursor with click ripples, and a frosted badge pinned to the top-right corner of the controlled window.
- Creates an optional software virtual monitor through `CGVirtualDisplay` and moves target windows onto it with `SLSMoveWindow`.

## Requirements

- `Package.swift` targets macOS 14 or newer. Testing so far only covers Apple Silicon on macOS 26.7.3.
- Xcode or Command Line Tools with Swift 6 to build from source.
- Accessibility and Screen Recording permissions granted to your MCP host app or terminal.

## Build

```bash
git clone https://github.com/byJoey/ghost-mac-mcp.git
cd ghost-mac-mcp
swift build -c release
```

The compiled binary is written to `.build/release/ghost-mac-mcp`.

## MCP configuration

```json
{
  "mcpServers": {
    "ghost-mac": {
      "command": "/path/to/ghost-mac-mcp/.build/release/ghost-mac-mcp"
    }
  }
}
```

When the MCP client closes `stdin`, the process exits and removes its menu bar item and overlays.

## Tools

| Tool | Purpose |
| --- | --- |
| `check_permissions` | Return Accessibility, Screen Recording, pause state, SkyLight status, and virtual display info |
| `list_windows` | List visible and background windows with `window_id`, `pid`, bounds, and `on_screen` state |
| `screenshot_window` | Capture a single window and return coordinate mapping |
| `click_window` | Send left or right mouse clicks to window-relative or screen coordinates |
| `scroll_window` | Send scroll wheel deltas to a target window |
| `type_text` | Send Unicode text to a target process |
| `press_key` | Send key combos such as `cmd+a`, `Return`, or `Down` to a target process |
| `get_ui_elements` | Traverse an app's Accessibility tree with depth and node caps |
| `ax_press` | Trigger `AXPress` on a matched UI element |
| `ax_set_value` | Write text directly to an editable `AXTextField` or `AXTextArea` |
| `click_menu` | Trigger localized menu bar paths such as `View > Scientific` |
| `virtual_display_create` | Create a software virtual monitor |
| `virtual_display_destroy` | Destroy the active software virtual monitor |
| `move_window` | Move a window to target coordinates or onto the active virtual display |

## Menu bar controls

Clicking the menu bar icon displays the active app, the last tool call, and toggles for Pause Control, Show Virtual Cursor, Show Window Control Badge, Virtual Display, and Quit.

Enabling Pause Control blocks mouse, keyboard, Accessibility actions, and `move_window` until resumed. It does not block `virtual_display_create` or `virtual_display_destroy`. Menu text switches between English and Chinese based on the system locale.

## Tested scope and known limits

Tested on Apple Silicon with macOS 26.7.3 and Swift 6.3.1:

- Verified `check_permissions`, `list_windows`, `screenshot_window`, `click_window`, `scroll_window`, `ax_press`, `click_menu`, and `get_ui_elements` on Calculator, Mail, and Antigravity.
- Verified `ax_set_value` and `type_text` with synthetic focus against an off-screen TextEdit window and read the text back.
- Verified `virtual_display_create`, `move_window`, and `virtual_display_destroy`.

Not tested yet:

- `press_key` across different target apps
- Intel Macs, macOS 14, and macOS 15
- Focus suppression across Chromium and Electron apps

Known limits:

- Minimized windows and windows tucked into the Stage Manager sidebar stop compositing frames, so `ScreenCaptureKit` returns blank frames or times out. Accessibility reads and actions still work on those windows.
- Unfocused SwiftUI Calculator dropped `CGEventPostToPid` keyboard events during testing, while off-screen TextEdit accepted them with synthetic focus. Use `ax_set_value` for text fields where supported.
- Depends on private or deprecated macOS interfaces: `SLSMainConnectionID`, `SLPSPostEventRecordTo`, `SLSMoveWindow`, `GetProcessForPID`, `CGVirtualDisplay`, and undocumented `CGEventField` values 91 and 92. macOS updates can break these symbols, and binaries using them cannot be distributed on the Mac App Store.

## License

MIT
