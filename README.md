# ghost-mac-mcp

简体中文 · [English](README.en.md)

GhostMac 让 AI 在 Mac 上操作指定窗口。你可以继续用鼠标，让它在后台填写表单、点菜单，做完再截一张图检查结果。要操作 Chrome 标签页，可以加装配套扩展，不用开远程调试端口。

**从 0.2.x 升级**：先移除旧的 GhostMac Bridge 扩展。新版已停用 WebSocket，按下面的「连接 Chrome」安装本机服务和新扩展。更新程序后，重启使用 GhostMac 的 MCP 客户端。

## 让 AI 帮你安装

把这段话发给能在本机执行命令的 AI：

```text
把 https://github.com/byJoey/ghost-mac-mcp.git 克隆到 ~/ghost-mac-mcp，进入目录执行 swift build -c release。把编译出的 .build/release/ghost-mac-mcp 的绝对路径写进我的 MCP 客户端，服务名用 ghost-mac，保留其他配置。启动后调用 check_permissions，告诉我还缺什么权限。如果我要控制 Chrome，再用同一份程序执行 --install-chrome-host，把 chrome-extension 目录的完整路径发给我。
```

## 手动安装

需要 macOS 14 或更高版本。Apple 芯片的 Mac 可以直接下载 [最新发行包](https://github.com/byJoey/ghost-mac-mcp/releases/latest) 里的 `ghost-mac-mcp-macos-arm64.tar.gz`。解压到一个固定目录，里面有主程序 `ghost-mac-mcp`、`chrome-extension` 和中英文说明。

自己编译的话，先安装带 Swift 6 的 Xcode 或 Command Line Tools，然后执行：

```bash
git clone https://github.com/byJoey/ghost-mac-mcp.git
cd ghost-mac-mcp
swift build -c release
```

把下面的 `ghost-mac` 加到客户端的 `mcpServers` 里。`command` 要填程序的**绝对路径**。用发行包就指向解压出来的程序，用源码编译就指向 `.build/release/ghost-mac-mcp`。

```json
{
  "mcpServers": {
    "ghost-mac": {
      "command": "/Users/你的用户名/ghost-mac-mcp/.build/release/ghost-mac-mcp"
    }
  }
}
```

重启客户端，调用 `check_permissions`。桌面操作需要「辅助功能」，截图需要「屏幕与系统录音」。打开「系统设置」里的「隐私与安全性」，给启动 GhostMac 的客户端或终端授权。只给你信任的客户端接入桌面控制。

菜单栏、工具说明和报错默认跟随 macOS 的首选语言。要单独指定中文，在 `command` 同级加上 `"env": {"GHOSTMAC_LANG": "zh"}`，英文用 `en`。Chrome 扩展跟随浏览器的界面语言，支持简体中文、繁体中文和英文。切换语言不用改工具名和参数名。

## 放到虚拟副屏上操作

1. 调用 `virtual_display_create`。默认创建 1440 × 900 的虚拟副屏，也可以在菜单栏点「虚拟副屏」。
2. 用 `list_windows` 找到目标窗口，记下 `window_id` 和原来的 `x`、`y`。
3. 调用 `move_window`，传入这个 `window_id` 和 `"to_virtual_display": true`。确认返回的坐标，再截图操作。
4. 用完后，把原来的 `x`、`y` 传给 `move_window` 移回窗口，再在同一个 MCP 会话里调用 `virtual_display_destroy`。

程序坞在底部时，虚拟副屏放在已有屏幕上方，下沿贴住已有屏幕。程序坞在左侧或右侧时，副屏放到相反的一侧。GhostMac 不改程序坞偏好，也不把它锁在某一块实体屏上。显示器布局变化时，macOS 仍可能把程序坞移到另一块实体屏。

副屏上的窗口只接受后台操作，不能用 `focus: true` 或 `delivery: "hid"`。如果没有足够长的空闲边缘，试试更小的副屏。窗口太大时先缩小窗口。开启镜像或已有另一个 GhostMac 副屏时，不会再创建一块。

## 看截图连续操作

先用 `list_windows` 找窗口。多个窗口同名时，直接指定 `window_id`。调用 `screenshot_window` 后会得到一张 JPEG 和一个 `capture_id`。

下面的例子点击输入框，输入「你好」，等 250 毫秒再回图。把 `capture_id` 和坐标换成你刚拿到的值，在同一个会话里调用 `computer_actions`。坐标从截图左上角开始算，直接填截图上的像素，不用自己换算 Retina 倍率。

```json
{
  "capture_id": "替换成上一次截图返回的 ID",
  "actions": [
    {"type": "click", "x": 200, "y": 224},
    {"type": "type", "text": "你好"},
    {"type": "wait", "ms": 250}
  ]
}
```

| 动作 | 参数 |
| --- | --- |
| `click` | `x`、`y`。`button` 默认左键 `left`，右键用 `right` |
| `double_click`、`move` | `x`、`y`，分别是双击和移动 |
| `drag` | `path` 包含 2 到 64 个坐标点，每个点都要有 `x` 和 `y` |
| `scroll` | `x`、`y` 是落点。`scroll_x`、`scroll_y` 是滚动像素数，正数向右、向下 |
| `keypress` | `keys`，例如 `["cmd", "a"]` 或 `["Return"]` |
| `type` | `text`，要输入的文字 |
| `wait` | `ms`，默认 500 毫秒，单次最多 2000 毫秒 |
| `screenshot` | 只能放在最后，也可以省略。成功后自动回图 |

每批最多 12 步，累计等待不超过 5 秒，输入文本不超过 2048 个 UTF-16 代码单元。程序先检查整批参数，再执行第一步。中途失败时，`completed_actions` 表示已经发出的步骤数。先看窗口实际状态，别把整批原样重发。

只有最近一张截图的 ID 可用，120 秒后过期，开始执行时就会用掉。重新截图、调用其他写入工具或暂停操控都会让旧 ID 失效。每一步都会核对窗口归属、位置和大小，但同一个窗口里的页面可能已经变了。遇到跳转或确认付款等操作，分开执行，先看新画面再继续。

## 连接 Chrome

需要 Google Chrome 120 或更高版本。扩展可以读取和修改安装它的用户配置里的 HTTP 和 HTTPS 页面。一次只能连接一个 Chrome 用户配置。

1. 在解压目录运行 `./ghost-mac-mcp --install-chrome-host`。如果是源码编译，在仓库里运行 `.build/release/ghost-mac-mcp --install-chrome-host`。
2. 打开 `chrome://extensions`，开启右上角的「开发者模式」，点「加载已解压的扩展程序」，选择同一版本的 `chrome-extension` 目录。
3. 点开「GhostMac 桥接器」。看到「已连接」后，调用 `check_permissions`，核对 `chrome_extension_connected` 是否为 `true`。

Chrome 会启动本机服务。服务检查 Chrome 的签名和扩展来源，再通过当前用户的 Unix 套接字与 MCP 客户端通信，双方核对用户 ID 和程序签名哈希。能以你的身份运行同一份程序的本地进程也能调用这些工具。

首次启动时，扩展最多等 30 秒。连接断开后会自动重试，也可以点「重新连接」。重连只恢复通信，不会重发之前的点击、填表或关页指令。

如果更新后连不上，先检查各客户端和 Chrome 本机服务是不是用的**同一份可执行文件**。即使版本号一样，分别编译的两份程序也可能无法互认。路径变了就重新执行安装命令，再重新加载扩展。卸载时先移除扩展，再用同一份程序运行 `--uninstall-chrome-host`。

`chrome_open_tab` 默认在后台打开网页，放进名为 `AI` 的标签组。传 `grouped: false` 可以不分组。弹窗里的「关闭这些标签页」只关闭本次浏览器会话中由 GhostMac 新建、仍在原组且没有固定的标签页。你自己开的标签页，即使用 GhostMac 改过内容，也不会因为组名相同被一起关掉。

点击、填表、执行脚本或关页时，都要明确传入 `chrome_list_tabs` 返回的 `tab_id`。`chrome_eval` 默认关闭，需要时给 MCP 服务设置 `GHOSTMAC_ALLOW_EVAL=1`。网页自身的内容安全策略也可能禁止执行脚本。

## 工具速查

| 工具 | 用途 |
| --- | --- |
| `check_permissions`、`list_windows` | 检查权限、暂停状态和 Chrome 连接，查看窗口 ID、进程号、位置和大小 |
| `screenshot_window`、`computer_actions` | 截取单个窗口，按截图像素执行一批动作，再返回新截图 |
| `click_window`、`scroll_window` | 单独点击或滚动。默认用窗口内的逻辑坐标，`relative: false` 改用屏幕坐标。单独滚动以行为单位，正数向上 |
| `type_text`、`press_key` | 向应用或指定进程输入文字、发送快捷键。同一进程有多个窗口时要给 `window_id` |
| `get_ui_elements`、`ax_press`、`ax_set_value`、`click_menu` | 读取辅助功能控件、点击、填写文本框，或按完整菜单路径操作 |
| `virtual_display_create`、`move_window`、`virtual_display_destroy` | 创建虚拟副屏、移动窗口、关闭副屏 |
| `chrome_list_tabs`、`chrome_open_tab`、`chrome_close_tab` | 列出、打开和关闭 Chrome 标签页 |
| `chrome_read_page`、`chrome_click`、`chrome_fill`、`chrome_eval` | 读取网页、按唯一选择器或准确文字点击、填表、执行脚本 |

`click_window` 默认的 `auto` 模式向原生应用定向发送事件。对 Electron 和 Chromium 应用，它会尝试一次辅助功能点击，失败不会改用物理鼠标。只有明确指定 `delivery: "hid"` 才会短暂移动鼠标，此时目标窗口必须在最前面，落点不能被遮住。`computer_actions` 不使用 HID，也不支持在 Chromium 窗口里拖拽或双击。

## 暂停和恢复

点菜单栏的「暂停操控」，当前服务会停止后续输入、队列中的写入和副屏变更。暂停时仍可查看窗口和标签页。点「恢复操控」不会重放之前的写入。多个客户端各有自己的菜单栏图标，Chrome 扩展也有独立的暂停开关。已经发给应用的事件不能撤销。

服务通过标准输入逐行读取 JSON，单条上限 1 MiB。最多同时接收 16 个未完成的工具调用，按顺序执行。可以用 `notifications/cancelled` 取消还在排队的请求。关闭标准输入后，服务处理完已接收的请求再退出。

## 测试与限制

```bash
Scripts/test-swift.sh
node --test Tests/Chrome/*.test.js
```

主程序不依赖第三方 Swift 包。Node 只用于扩展测试。编译发行版后，在有独立副屏和所需权限的 Mac 上运行 `python3 Tests/Desktop/smoke.py`。脚本在副屏创建临时窗口，核对窗口收到的点击坐标、拖动、滚动和输入内容，结束后关闭测试窗口。

实测环境为 Apple 芯片、macOS 26.7.3、Swift 6.3.1 和 Chrome 159。后台输入、辅助功能读写、虚拟副屏移窗和回收都在本机验证过。Chrome 使用独立用户配置和本地测试页，验证了暂停及标签页清理。

- 部分应用会忽略后台按键或鼠标事件。发出事件不代表页面已经响应，请查看回图或读取控件确认。
- 窗口最小化或被台前调度收进侧栏后，截图可能变成缩略图、空白或超时。
- 窗口定位与虚拟副屏用到了 `SkyLight`、`CGEventSetWindowLocation`、事件字段 51、`_AXUIElementGetWindow` 和 `CGVirtualDisplay`。系统升级可能影响这些接口。尚未在 Intel Mac、macOS 14 和 macOS 15 的桌面上实测。

## 许可证

[MIT](LICENSE)
