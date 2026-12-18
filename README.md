# ghost-mac-mcp

A Swift MCP server for macOS with no third-party packages. It controls desktop apps without moving your physical mouse cursor or raising background windows, and includes a Manifest V3 Chrome extension for background tab control without remote debugging prompts.

## Install with your AI agent

Copy and paste this prompt into your AI coding agent:

```text
Clone https://github.com/byJoey/ghost-mac-mcp.git to ~/ghost-mac-mcp, run `swift build -c release`, register ~/ghost-mac-mcp/.build/release/ghost-mac-mcp as an MCP server named `ghost-mac` in my MCP client config, and give me the path to ~/ghost-mac-mcp/chrome-extension so I can load it in chrome://extensions if I want Chrome tab control.
```

## How it works

- Sends mouse, scroll, and keyboard events directly to a target process with `CGEventPostToPid`, paired with Accessibility actions `AXPress`, `AXValue`, and `AXMenuBar`. For Electron and CEF windows that ignore `CGEventPostToPid`, `click_window` enables Chromium Accessibility and triggers `AXPress` or `AXShowMenu` in the background, falling back to a cursor-restoring HID click only when the window is frontmost.
- Injects synthetic key-window focus records through `SkyLight` `SLPSPostEventRecordTo` so background windows can receive input without taking foreground focus.
- Captures individual windows with `ScreenCaptureKit` instead of full-screen screenshots.
- Exposes a menu bar status item alongside two click-through overlays that follow macOS Light and Dark appearance: a virtual cursor with click ripples (shown only when the target app is frontmost), and a frosted badge pinned to the top-right corner of the controlled window.
- Creates an optional software virtual monitor through `CGVirtualDisplay` and moves target windows onto it with `SLSMoveWindow`.
- Runs a loopback WebSocket server on `127.0.0.1:18765` using `Network.framework` so the bundled Manifest V3 Chrome extension can read and interact with background Chrome tabs through `chrome.tabs` and `chrome.scripting`.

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

## Chrome extension setup

To control tabs in your main Chrome profile without remote debugging prompts or debugging banners:

1. Open `chrome://extensions` in Google Chrome.
2. Enable Developer mode in the top-right corner.
3. Click Load unpacked and select the `chrome-extension/` folder from this repository.

The extension connects automatically to `ws://127.0.0.1:18765` whenever `ghost-mac-mcp` is running. Tabs opened or mutated by the agent are automatically placed into a blue Chrome tab group named `AI` unless they already belong to another user group. The popup shows connection status, includes a Pause toggle, and provides a button to close all tabs in the `AI` group.

## Tools

| Tool | Purpose |
| --- | --- |
| `check_permissions` | Return Accessibility, Screen Recording, pause state, SkyLight status, virtual display info, and Chrome extension status |
| `list_windows` | List visible and background windows with `window_id`, `pid`, bounds, and `on_screen` state |
| `screenshot_window` | Capture a single window and return coordinate mapping |
| `click_window` | Send left or right mouse clicks to window-relative or screen coordinates; `delivery` selects `auto`, `pid`, `ax`, or `hid` |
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
| `chrome_list_tabs` | List open Chrome tabs |
| `chrome_open_tab` | Open a URL in Chrome, in the background by default |
| `chrome_close_tab` | Close a Chrome tab by `tab_id` |
| `chrome_read_page` | Read title, URL, text, and interactive selectors from a Chrome tab |
| `chrome_click` | Click an element in a Chrome tab by CSS selector or visible text |
| `chrome_fill` | Fill an input or textarea in a Chrome tab and dispatch `input` and `change` events |
| `chrome_eval` | Execute JavaScript in a Chrome tab and return the result |

## Menu bar controls

Clicking the menu bar icon displays the active app, the last tool call, and toggles for Pause Control, Show Virtual Cursor, Show Window Control Badge, Virtual Display, and Quit.

Enabling Pause Control blocks mouse, keyboard, Accessibility actions, and `move_window` until resumed. It does not block `virtual_display_create` or `virtual_display_destroy`. Menu text switches between English and Chinese based on the system locale.

## Tested scope and known limits

Tested on Apple Silicon with macOS 26.7.3 and Swift 6.3.1:

- Verified `check_permissions`, `list_windows`, `screenshot_window`, `click_window`, `scroll_window`, `ax_press`, `click_menu`, and `get_ui_elements` on Calculator, Mail, and Antigravity.
- Verified background `click_window` (`delivery: "auto"` and `"ax"`) and `get_ui_elements` on Electron apps without raising the window or moving the physical cursor, plus Light and Dark rendering of the window badge overlay.
- Verified `ax_set_value` and `type_text` with synthetic focus against an off-screen TextEdit window and read the text back.
- Verified `virtual_display_create`, `move_window`, and `virtual_display_destroy`.
- Verified the Chrome extension inside Google Chrome: `chrome_list_tabs`, `chrome_open_tab`, `chrome_read_page`, `chrome_click`, `chrome_fill`, and `chrome_close_tab` on GitHub without remote debugging prompts or foreground focus switches.

Not tested yet:

- `press_key` across different target apps
- Intel Macs, macOS 14, and macOS 15
- CEF apps beyond Electron

Known limits:

- `chrome_eval` is blocked by sites with strict Content Security Policy rules that disallow `unsafe-eval`, such as GitHub. Use `chrome_read_page`, `chrome_click`, and `chrome_fill` on those sites.
- Electron background clicks rely on Chromium exposing an `AXPress` or `AXShowMenu` action for the element under the point. Canvas regions and plain text nodes without AX actions cannot be clicked in the background; `auto` mode refuses HID fallback unless the target window is frontmost.

- Minimized windows and windows tucked into the Stage Manager sidebar stop compositing frames, so `ScreenCaptureKit` returns blank frames or times out. Accessibility reads and actions still work on those windows.
- Unfocused SwiftUI Calculator dropped `CGEventPostToPid` keyboard events during testing, while off-screen TextEdit accepted them with synthetic focus. Use `ax_set_value` for text fields where supported.
- Depends on private or deprecated macOS interfaces: `SLSMainConnectionID`, `SLPSPostEventRecordTo`, `SLSMoveWindow`, `GetProcessForPID`, `CGVirtualDisplay`, and undocumented `CGEventField` values 91 and 92. macOS updates can break these symbols, and binaries using them cannot be distributed on the Mac App Store.

## License

MIT
