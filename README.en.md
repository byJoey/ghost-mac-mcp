# GhostMac

[简体中文](README.md) · English

[Download for Mac](https://github.com/byJoey/ghost-mac-mcp/releases/latest/download/ghost-mac-mcp-macos-arm64.tar.gz) · [Install the Chrome extension](#install-the-chrome-extension)

Keep typing in one window while your MCP client fills a form in another. GhostMac sends clicks, text and scrolling to a specific macOS window without moving your mouse by default. You can also move that window to a virtual display.

This test window received the itinerary on a secondary display. The label in the top right shows the current action.

![GhostMac typing a Tokyo itinerary into a background text window](docs/images/note-en.png)

## Install with your AI agent

The release is for **Apple Silicon Macs running macOS 14 or later**. Paste this into a client that can run commands on your Mac:

```text
Install GhostMac for my MCP client. First check that this Mac runs macOS 14 or newer on Apple Silicon.
Download ghost-mac-mcp-macos-arm64.tar.gz and its matching .sha256 file from https://github.com/byJoey/ghost-mac-mcp/releases/latest. Use the release binary, not the source archive. Do not build from source. Verify SHA-256 before extracting to ~/Applications/GhostMac. Back up any existing installation first.
Register the absolute path to the extracted ghost-mac-mcp executable as ghost-mac. Keep all other MCP settings. Start the server and call check_permissions. Tell me which permissions are missing.
If I want Chrome control, run the same executable with --install-chrome-host, give me the absolute path to chrome-extension, and walk me through loading that folder in Chrome using the README. Once I load it, verify chrome_extension_connected.
```

If the agent installed the server, desktop setup is complete. For browser control, go to [Install the Chrome extension](#install-the-chrome-extension).

## Install manually

1. Download `ghost-mac-mcp-macos-arm64.tar.gz` and `ghost-mac-mcp-macos-arm64.tar.gz.sha256` from [GitHub Releases](https://github.com/byJoey/ghost-mac-mcp/releases/latest). Skip the source archives.
2. For a first installation, run these commands in Terminal with both files in Downloads. Extraction stops if the checksum fails or the destination already exists. For an existing installation see [Update and uninstall](#update-and-uninstall).

```bash
cd "$HOME/Downloads" &&
shasum -a 256 -c ghost-mac-mcp-macos-arm64.tar.gz.sha256 &&
mkdir -p "$HOME/Applications" &&
mkdir "$HOME/Applications/GhostMac" &&
tar -xzf ghost-mac-mcp-macos-arm64.tar.gz -C "$HOME/Applications/GhostMac" &&
printf '%s\n' "$HOME/Applications/GhostMac/ghost-mac-mcp"
```

3. Replace `command` with the path printed by Terminal. If your config already has `mcpServers`, add just the `ghost-mac` entry.

```json
{
  "mcpServers": {
    "ghost-mac": {
      "command": "/Users/yourname/Applications/GhostMac/ghost-mac-mcp"
    }
  }
}
```

4. Restart your client and call `check_permissions`. In System Settings > Privacy & Security, grant Accessibility for desktop input and Screen Recording for screenshots to the terminal or MCP client that launches GhostMac.

The menu, descriptions for all 24 tools and errors follow the first preferred macOS language. To override it, add `"env": {"GHOSTMAC_LANG": "en"}` alongside `command`, or use `zh` for Chinese. The Chrome extension follows the browser's language and includes English, Simplified Chinese and Traditional Chinese.

## Install the Chrome extension

The extension comes in the archive. Use Chrome 120 or later. Load it in the profile you want your MCP client to access. Connect one profile at a time.

### 1. Register the native host

Skip this step if your agent already did it. Otherwise run:

```bash
"$HOME/Applications/GhostMac/ghost-mac-mcp" --install-chrome-host
```

The command prints **Installed** and a path ending in `com.ghostmac.bridge.json`. That JSON file is not the folder you load in Chrome.

### 2. Turn on Developer mode

Enter `chrome://extensions` in the address bar. Turn on **Developer mode** at the top right, then click **Load unpacked** at the top left.

![Chrome's Extensions page with Developer mode enabled and Load unpacked visible](docs/images/install-en.png)

### 3. Choose the chrome-extension folder

Press `Command + Shift + G` in the file picker, paste the path below, press Return and click **Select**. If you installed elsewhere, paste the actual path your agent gave you.

```text
~/Applications/GhostMac/chrome-extension
```

Select **the folder containing `manifest.json`**, not the archive, the parent folder or an individual file. Chrome will show a GhostMac Bridge card. Keep the folder in place after installation.

### 4. Check the connection

Click the puzzle piece in the Chrome toolbar and open **GhostMac Bridge**. Look for the green **Connected** indicator. An empty task list is normal at first.

<p>
  <img src="docs/images/card-en.png" width="384" alt="GhostMac Bridge 1.0.0 enabled on Chrome's Extensions page">
  <img src="docs/images/connected-en.png" width="288" alt="Connected GhostMac Bridge with no grouped tabs yet">
</p>

Try this in your MCP client:

```text
Use GhostMac's chrome_name_session to name this task “Test extension”. Use chrome_open_tab to open https://example.com/ in the background, then read its title using the returned tab_id. Keep my current tab active.
```

You should get `Example Domain` and a new tab group named **Test extension**. `check_permissions` should also return `chrome_extension_connected: true`.

**Not connected?** Give the host up to 30 seconds and click **Reconnect**. Check that step 1 used the same executable as your client's `command`. Click the reload icon on the GhostMac card in `chrome://extensions`. Separately compiled binaries can have different signing hashes even at the same version.

## How Chrome groups tabs

The optional Chrome extension groups background tabs by task. In this example, six test tabs are split between flights, hotels and airport trains. Click **Pause** to stop further writes.

<p>
  <img src="docs/images/tasks-en.png" width="320" alt="Six test tabs in three task groups: flights, hotels and trains">
  <img src="docs/images/paused-en.png" width="320" alt="The extension paused in dark mode with a Resume button">
</p>

Call `chrome_name_session` once before opening tabs for each new task. Supply a short, descriptive `name`. New tabs for that task share a group in the same window, even across sites. Starting another task creates a separate group even when the titles match. Reading or editing an existing tab leaves its group unchanged.

- `chrome_open_tab` opens in the background by default. Pass `group_name` to override the task name for one page. If neither is set, the group uses the hostname, without the URL path, search terms or page text.
- Pass `grouped: false` to skip grouping. Call `chrome_name_session` with `{}` to go back to grouping by site.
- The popup closes only the listed GhostMac tabs. It leaves your own tabs, pinned tabs, tabs moved out of their original group and groups you renamed alone.

The extension can see titles and URLs of tabs in this Chrome profile, not just task groups. It can also read, click and fill permitted HTTP and HTTPS pages. Results go to your local MCP client over Chrome Native Messaging. The client may send them to your chosen model provider. Only use a client you trust.

Pass a `tab_id` from `chrome_list_tabs` to click, fill, run scripts or close tabs. `chrome_eval` is disabled by default. Set `GHOSTMAC_ALLOW_EVAL=1` to enable it. A site's Content Security Policy can still block it.

## Upload files in a background tab

To add a cover image to a draft, tell your agent which file to use and which site should receive it. GhostMac can select it in a background tab without opening the system file picker or enabling remote debugging. **Some sites upload immediately on selection**, even before you click Submit.

Call `chrome_read_page` to check the URL and find the input in `file_inputs`. This includes file inputs hidden behind custom buttons. Skip the button and pass the returned `tab_id`, `document_id` and the input's `selector` to `chrome_upload`, for example:

```json
{
  "tab_id": 7,
  "document_id": "replace-with-the-document-id-you-just-read",
  "selector": "#cover",
  "paths": ["/Users/yourname/Pictures/cover.jpg"]
}
```

Use absolute paths to the local files you specified. Select up to 16 files totaling at most 512 MiB. For more than one file, check that the input has `multiple: true`. This works with `input[type=file]` in the main document. Folders, symbolic links and drop zones without a file input are not supported.

`ok: true` means the page received the selection. The tool does not click Submit. Check the site's progress indicator or receipt for upload completion. Pausing, reloading the page or replacing a file during transfer discards data that has not reached the page yet. Read the page again before starting a new upload.

## Update and uninstall

- Move your windows off the virtual display, quit clients running GhostMac, disable the extension and back up the old folder. Extract the new release to the same path, register the native host again, reload the extension and restart your client. If upgrading from 0.2.x, remove the old extension and load the new one as described above.
- To stop browser access, disable the extension at `chrome://extensions`. Pausing stops writes but still allows reads.
- To uninstall, remove the extension, run `"$HOME/Applications/GhostMac/ghost-mac-mcp" --uninstall-chrome-host`, remove the `ghost-mac` entry from your client and delete the installation directory.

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

## Tools

| Tools | Use |
| --- | --- |
| `check_permissions`, `list_windows` | Inspect permissions, pause and connection status, window IDs, PIDs and bounds. |
| `screenshot_window`, `computer_actions` | Capture a single window and act on its pixels. |
| `click_window`, `scroll_window` | Use logical window points, or screen points with `relative: false`. The standalone scroll tool uses lines, positive up. |
| `type_text`, `press_key` | Send text or a shortcut to an app or PID. Include `window_id` if the process has multiple windows. |
| `get_ui_elements`, `ax_press`, `ax_set_value`, `click_menu` | Inspect Accessibility controls, press a unique match, edit a text field or follow an exact menu path such as `View > Scientific`. |
| `virtual_display_create`, `move_window`, `virtual_display_destroy` | Create a software display, move a window and check its reported position, then remove the display. |
| `chrome_name_session`, `chrome_list_tabs`, `chrome_open_tab`, `chrome_close_tab` | Name a task and list, open or close Chrome tabs. |
| `chrome_read_page`, `chrome_click`, `chrome_fill`, `chrome_eval` | Inspect a page, click by unique CSS selector or exact visible text, fill a field or run optional page JavaScript. |
| `chrome_upload` | Select local files in a background tab, including hidden and multiple file inputs. |

`click_window` uses process-directed events for native apps and a single Accessibility action for Electron or Chromium in `auto` mode. There is no automatic physical mouse fallback. Use `delivery: "hid"` only if you intend to move the physical cursor briefly. The exact window must be frontmost and the click point unobstructed. `computer_actions` never requests HID and rejects Chromium drag and double-click steps.

## Pause and recovery

**Pause Control** in the menu bar stops further input from that server, including queued writes and virtual display changes. Resuming does not replay those writes. You can still inspect windows and tabs. The Chrome popup also has a separate **Pause** switch for browser writes. Neither switch undoes events already sent. If you run several MCP clients, each server has its own menu bar item.

The server accepts newline-delimited JSON requests up to 1 MiB. The local process streams file contents in chunks, outside the MCP request. It queues up to 16 outstanding tool calls and runs one at a time. Closing stdin drains accepted requests and exits. Use `notifications/cancelled` to cancel a queued call or a transfer before it reaches the page. After a Chrome timeout, inspect the tab before retrying.

## Tests and limits

For development, run `Scripts/test-swift.sh` and `node --test Tests/Chrome/*.test.js`. Node is only needed for extension tests. The server has no external Swift packages.

After a release build, run `python3 Tests/Desktop/smoke.py` on a Mac with the permissions above and a separate secondary display for a desktop check. It opens a temporary AppKit window on the GhostMac display or a secondary monitor, sends input only to that window and compares the events it received with the requested coordinates and text.

On Apple Silicon with macOS 26.7.3 and Swift 6.3.1, an AppKit test window received background clicks at the requested coordinates, a drag, scrolling, Unicode text and key events. Accessibility presses and field writes were read back. Moving that window onto a 1280 × 800 virtual display and removing the display were checked against WindowServer. Chrome 159 was tested in a separate profile with local pages, including pause and grouped-tab cleanup. A local server verified filenames and SHA-256 hashes after a multi-file upload. The active tab stayed put and no file picker opened.

- Some apps ignore background keyboard or mouse events. An event being posted does not prove the application acted on it. Check the returned screenshot or read the Accessibility tree.
- Minimized windows and Stage Manager thumbnails may not have a usable frame. A screenshot may be blank or time out.
- Window routing and virtual displays use private macOS interfaces, including `SkyLight`, `CGEventSetWindowLocation`, event field 51, `_AXUIElementGetWindow` and `CGVirtualDisplay`. System updates can change them. This build has not been tested on Intel, macOS 14 or macOS 15 desktops.

## License

[MIT + NO CLAUDE (MITNC-1.0)](LICENSE): MIT-style permissive terms for everyone except Anthropic, PBC.
