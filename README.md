# GhostMac

简体中文 · [English](README.en.md)

[下载 Mac 版](https://github.com/byJoey/ghost-mac-mcp/releases/latest/download/ghost-mac-mcp-macos-arm64.tar.gz) · [安装 Chrome 扩展](#安装-chrome-扩展)

你在 Mac 上写东西，AI 在另一个窗口填表。GhostMac 通过 MCP 把点击、输入和滚动送到指定窗口，默认不移动你的鼠标。想把工作窗口挪出视线，可以给它开一块虚拟副屏。

下面是 GhostMac 在副屏的测试窗口里输入行程清单时的画面。右上角会显示它正在做什么。

![GhostMac 在副屏的文本窗口中输入东京行程，右上角显示输入文字](docs/images/note-zh.png)

## 让 AI 帮你安装

适用于 **Apple 芯片的 Mac，macOS 14 或更高版本**。把下面这段话发给能在本机执行命令的 AI：

```text
请给我的 MCP 客户端安装 GhostMac。先确认这台 Mac 是 Apple 芯片，系统为 macOS 14 或更高版本。
从 https://github.com/byJoey/ghost-mac-mcp/releases/latest 下载正式发行包 ghost-mac-mcp-macos-arm64.tar.gz 和同名 .sha256 校验文件。不要下载源码，不要编译。校验 SHA-256 一致后再解压到 ~/Applications/GhostMac，已有安装先备份。
把解压出的 ghost-mac-mcp 的绝对路径写入客户端，服务名用 ghost-mac，保留其他 MCP 配置。启动后调用 check_permissions，告诉我还缺哪些权限。
如果我要操作 Chrome，请用同一份程序执行 --install-chrome-host，给我 chrome-extension 文件夹的绝对路径，按 README 带我在 Chrome 里手动加载。等我加载好，再检查 chrome_extension_connected。
```

已经让 AI 装好主程序？只操作桌面的话，到这里就可以用了。要操作浏览器，接着看[安装 Chrome 扩展](#安装-chrome-扩展)。

## 自己安装

1. 从 [GitHub Releases](https://github.com/byJoey/ghost-mac-mcp/releases/latest) 下载 `ghost-mac-mcp-macos-arm64.tar.gz` 和 `ghost-mac-mcp-macos-arm64.tar.gz.sha256`。不要选 `Source code`。
2. 假设两个文件都在「下载」文件夹，首次安装在终端执行下面的命令。校验失败就停，不会解压。已有 `GhostMac` 目录时，先按[升级说明](#更新和卸载)备份。

```bash
cd "$HOME/Downloads" &&
shasum -a 256 -c ghost-mac-mcp-macos-arm64.tar.gz.sha256 &&
mkdir -p "$HOME/Applications" &&
mkdir "$HOME/Applications/GhostMac" &&
tar -xzf ghost-mac-mcp-macos-arm64.tar.gz -C "$HOME/Applications/GhostMac" &&
printf '%s\n' "$HOME/Applications/GhostMac/ghost-mac-mcp"
```

3. 复制终端最后输出的路径，替换下面的 `command`。如果已有 `mcpServers`，只添加里面的 `ghost-mac`。

```json
{
  "mcpServers": {
    "ghost-mac": {
      "command": "/Users/你的用户名/Applications/GhostMac/ghost-mac-mcp"
    }
  }
}
```

4. 重启 MCP 客户端，调用 `check_permissions`。打开「系统设置」里的「隐私与安全性」，给启动 GhostMac 的客户端或终端授予所需权限。桌面操作用「辅助功能」，截图用「屏幕与系统录音」。

菜单栏、24 个工具的说明和报错跟随 macOS 首选语言。要指定中文，在 `command` 同级加上 `"env": {"GHOSTMAC_LANG": "zh"}`，英文用 `en`。Chrome 扩展跟随浏览器语言，支持简体中文、繁体中文和英文。

## 安装 Chrome 扩展

扩展已经放在发行包里，不用去商店搜索。需要 Google Chrome 120 或更高版本。只在你想让 MCP 客户端访问的 Chrome 用户配置里安装，一次连接一个配置。

### 1. 注册本机服务

如果 AI 已经执行过这一步，直接看下一步。手动安装请在终端执行：

```bash
"$HOME/Applications/GhostMac/ghost-mac-mcp" --install-chrome-host
```

看到「已安装」和一个以 `com.ghostmac.bridge.json` 结尾的路径，就可以去 Chrome 了。**这个 JSON 文件不是下一步要选的扩展目录。**

### 2. 开启开发者模式

把 `chrome://extensions` 粘贴到 Chrome 地址栏，按回车。打开右上角的「开发者模式」，再点左上角的「加载未打包的扩展程序」。有些版本叫「加载已解压的扩展程序」。

![Chrome 扩展程序页右上角的开发者模式和左上角的加载按钮](docs/images/install-zh.png)

### 3. 选中 chrome-extension 文件夹

在文件选择窗口按 `Command + Shift + G`，粘贴下面的路径，按回车，再点「选择」。如果你安装在别处，粘贴 AI 给出的实际路径。

```text
~/Applications/GhostMac/chrome-extension
```

选的是**包含 `manifest.json` 的整个文件夹**。不要选压缩包、上一级 `GhostMac` 目录或单个文件。安装成功后，扩展列表里会多出「GhostMac 桥接器」卡片。不要把这个文件夹移走。

### 4. 确认已连接

点 Chrome 工具栏上的拼图图标，打开「GhostMac 桥接器」。右上角应显示绿色的「已连接」。下方暂无任务是正常的。

<p>
  <img src="docs/images/card-zh.png" width="384" alt="扩展程序列表中的 GhostMac 桥接器 1.0.0，开关已打开">
  <img src="docs/images/connected-zh.png" width="288" alt="GhostMac 桥接器已连接，尚未创建任务">
</p>

让 AI 试一次：

```text
用 GhostMac 的 chrome_name_session 给本次任务取名“检查扩展”，再用 chrome_open_tab 在后台打开 https://example.com/。用返回的 tab_id 读取页面标题，不要切换我正在看的标签页。
```

应该能读到 `Example Domain`，Chrome 里会多出「检查扩展」这一组。也可以调用 `check_permissions`，确认 `chrome_extension_connected` 是 `true`。

**连不上时**，先等 30 秒，再点「重新连接」。如果还没连上，确认第 1 步运行的程序和 MCP 客户端的 `command` 指向同一份文件，然后在 `chrome://extensions` 点 GhostMac 卡片上的重新加载按钮。分别编译的程序即使版本号相同，签名哈希也可能不同。

## Chrome 怎样分组

接上 Chrome 后，你可以让它分头查机票、酒店和机场交通。下面是用六张测试页实测的扩展弹窗。三个任务各有自己的标签组，点「暂停操控」就能拦住后续写入。

<p>
  <img src="docs/images/tasks-zh.png" width="320" alt="GhostMac 已连接，机票、酒店和机场交通分成三组，共六页">
  <img src="docs/images/paused-zh.png" width="320" alt="深色模式下已暂停操控，可点恢复操控">
</p>

每个新任务开始前，先调用 `chrome_name_session`，用简短的 `name` 说明在做什么。同一任务在同一窗口里打开多个网站，会共用一组。另起任务时再调用一次，即使名字相同也不会合并。对已有标签页执行读取或填表，不会改变它的分组。

- `chrome_open_tab` 默认在后台开页。`group_name` 可以单独指定这一页的组名。没给任务名和组名时用网站域名，不显示网址路径、搜索词或网页正文。
- 不需要分组时传 `grouped: false`。用空参数 `{}` 调用 `chrome_name_session` 可以恢复按站点分组。
- 弹窗底部的关闭按钮只清理其中列出的 GhostMac 标签页。你自己开的页、已经固定或移出原组的页会留下。手动改名的组也不再归 GhostMac 清理。

扩展能查看当前 Chrome 配置中的标签页标题和网址，不限于任务组。对允许访问的 HTTP 和 HTTPS 网页，它还能读取页面内容、点击和填表。结果通过 Chrome 原生通信交给本机 MCP 客户端，客户端可能把内容发给你选用的模型服务。只接入你信任的客户端。

点击、填表、执行脚本或关页时，要传入 `chrome_list_tabs` 返回的 `tab_id`。`chrome_eval` 默认关闭，可通过 `GHOSTMAC_ALLOW_EVAL=1` 启用。网站自身的内容安全策略仍可能禁止执行脚本。

## 在后台上传文件

比如要给草稿加一张封面，告诉 AI 用哪张图、放到哪个网站。GhostMac 可以直接把文件交给后台标签页，不弹出系统选文件窗口，也不用开远程调试。**有些网站选好文件就开始上传**，即使还没点「提交」。

先用 `chrome_read_page` 确认网址，找到 `file_inputs` 里的上传框。网站把文件框藏在按钮后面也能读到，不用点按钮。把返回的 `tab_id`、`document_id` 和对应的 `selector` 填入 `chrome_upload`，例如：

```json
{
  "tab_id": 7,
  "document_id": "替换成刚读到的文档 ID",
  "selector": "#cover",
  "paths": ["/Users/你的用户名/Pictures/封面.jpg"]
}
```

`paths` 只填你指定的本地文件绝对路径。一次最多 16 个文件，合计不超过 512 MiB。选多个文件时，先看上传框的 `multiple` 是否为 `true`。支持主文档里的 `input[type=file]`，不支持文件夹、符号链接或只有拖放区的页面。

返回 `ok: true` 表示网页收到了文件，工具不会替你点提交。上传是否完成，接着看网站的进度或回执。传到一半暂停、刷新页面或更换文件，GhostMac 会丢弃还没交给网页的内容。恢复后要重新读取页面并发起上传。

## 更新和卸载

- 更新前，先把虚拟副屏上的窗口移回原处，退出使用 GhostMac 的 MCP 客户端，停用扩展，备份旧目录。把新发行包解压在原路径，再注册本机服务、重新加载扩展并启动客户端。从 0.2.x 升级时请移除旧扩展，按上面的步骤重新加载。
- 只想停止浏览器访问，在 `chrome://extensions` 停用扩展。暂停操控只拦写入，仍允许读取。
- 卸载时，先移除扩展，再运行 `"$HOME/Applications/GhostMac/ghost-mac-mcp" --uninstall-chrome-host`，移除客户端里的 `ghost-mac` 配置，最后删除安装目录。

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

## 工具速查

| 工具 | 用途 |
| --- | --- |
| `check_permissions`、`list_windows` | 检查权限、暂停状态和 Chrome 连接，查看窗口 ID、进程号、位置和大小 |
| `screenshot_window`、`computer_actions` | 截取单个窗口，按截图像素执行一批动作，再返回新截图 |
| `click_window`、`scroll_window` | 单独点击或滚动。默认用窗口内的逻辑坐标，`relative: false` 改用屏幕坐标。单独滚动以行为单位，正数向上 |
| `type_text`、`press_key` | 向应用或指定进程输入文字、发送快捷键。同一进程有多个窗口时要给 `window_id` |
| `get_ui_elements`、`ax_press`、`ax_set_value`、`click_menu` | 读取辅助功能控件、点击、填写文本框，或按完整菜单路径操作 |
| `virtual_display_create`、`move_window`、`virtual_display_destroy` | 创建虚拟副屏、移动窗口、关闭副屏 |
| `chrome_name_session`、`chrome_list_tabs`、`chrome_open_tab`、`chrome_close_tab` | 命名任务，列出、打开和关闭 Chrome 标签页 |
| `chrome_read_page`、`chrome_click`、`chrome_fill`、`chrome_eval` | 读取网页、按唯一选择器或准确文字点击、填表、执行脚本 |
| `chrome_upload` | 给后台标签页的文件框选择本地文件，支持隐藏的文件框和多选 |

`click_window` 默认的 `auto` 模式向原生应用定向发送事件。对 Electron 和 Chromium 应用，它会尝试一次辅助功能点击，失败不会改用物理鼠标。只有明确指定 `delivery: "hid"` 才会短暂移动鼠标，此时目标窗口必须在最前面，落点不能被遮住。`computer_actions` 不使用 HID，也不支持在 Chromium 窗口里拖拽或双击。

## 暂停和恢复

点菜单栏的「暂停操控」，当前服务会停止后续输入、队列中的写入和副屏变更。暂停时仍可查看窗口和标签页。点「恢复操控」不会重放之前的写入。多个客户端各有自己的菜单栏图标，Chrome 扩展也有独立的暂停开关。已经发给应用的事件不能撤销。

服务通过标准输入逐行读取 JSON，单条上限 1 MiB。上传的文件由本机程序分块发送，不用把内容写进请求。最多同时接收 16 个未完成的工具调用，按顺序执行。可以用 `notifications/cancelled` 取消排队的请求，或中断还没交给网页的文件传输。关闭标准输入后，服务处理完已接收的请求再退出。

## 测试与限制

以下命令供开发者在源码仓库运行，安装发行包无需执行。

```bash
Scripts/test-swift.sh
node --test Tests/Chrome/*.test.js
```

主程序不依赖第三方 Swift 包。Node 只用于扩展测试。编译发行版后，在有独立副屏和所需权限的 Mac 上运行 `python3 Tests/Desktop/smoke.py`。脚本在副屏创建临时窗口，核对窗口收到的点击坐标、拖动、滚动和输入内容，结束后关闭测试窗口。

实测环境为 Apple 芯片、macOS 26.7.3、Swift 6.3.1 和 Chrome 159。后台输入、辅助功能读写、虚拟副屏移窗和回收都在本机验证过。Chrome 使用独立用户配置和本地测试页，验证了暂停及标签页清理。后台多选上传时，接收端核对了文件名和 SHA-256，前台标签没变，没弹出选文件窗口。

- 部分应用会忽略后台按键或鼠标事件。发出事件不代表页面已经响应，请查看回图或读取控件确认。
- 窗口最小化或被台前调度收进侧栏后，截图可能变成缩略图、空白或超时。
- 窗口定位与虚拟副屏用到了 `SkyLight`、`CGEventSetWindowLocation`、事件字段 51、`_AXUIElementGetWindow` 和 `CGVirtualDisplay`。系统升级可能影响这些接口。尚未在 Intel Mac、macOS 14 和 macOS 15 的桌面上实测。

## 许可证

[MIT + NO CLAUDE (MITNC-1.0)](LICENSE)：对除 Anthropic 及其模型与爬虫以外的所有人按 MIT 条款开放。
