# 权限与安装（0.5.3）

安装包将应用安装到 `/Applications/Mole.app`；ZIP 仍可拖拽安装。首次打开显示集中权限设置，之后可通过「设置与关于 → 权限」或应用菜单的「权限设置…」重新打开。完成状态按应用位置记忆；将测试副本移入「应用程序」后会重新显示引导，避免沿用对旧副本的授权判断。

## 启动完整访问

0.5.0 起默认使用完整访问模式。每次启动时，在开始操作前显示 root 管理员输入框；认证后检查真实 UID 0，再开放会话。既有的「完成设置」记录不会跳过新运行所需的管理员认证。没有完成 root 认证时不提供普通「完成」按钮，Esc 也不会把它记为成功；普通权限需要明确选择「基础模式」。密码是当前管理员账户的 Mac 登录密码，不是另一个 root 账户的密码。

授权后自动请求 Finder 许可；文件访问检查未就绪时打开完全磁盘访问设置。完全磁盘访问及应用管理需要用户在 macOS 设置中确认。应用不会自动打开这些开关，也不把 root 认证当成已经获得所有 TCC 隐私权限。Info.plist 同时声明应用管理、其他应用数据和系统管理用途。

各页面中的独立管理员开关已移除。清理扫描及执行、卸载预览/执行、项目产物、安装包、维护复用同一会话。只读磁盘分析使用固定的 root 分析入口；一般应用进程、配置编辑、用户废纸篓及桌面交互仍保留用户身份。手动锁定后需要重新授权，退出后会话结束。基础模式不会保留活动的管理员会话。基本应用列表及信息补全以普通用户身份读取。

## 系统隐私授权

- 完全磁盘访问：打开对应系统设置，添加并开启当前 Mole。页面显示真实应用路径并可在 Finder 中定位，避免给错误的构建副本授权。设置后按系统要求重新打开应用。
- 访问检查：只读打开当前用户的 TCC 数据库和已存在的 Mail/Messages/Safari 目录，不读取其中内容。新系统缺少旧数据库位置时使用目录回退；已知位置被拒绝则保持未就绪。这不是系统 FDA 的公开查询 API，不能把路径不存在当成已授权。扫描仍独立检查读取错误和完整性。
- 应用管理：跳转系统的应用管理设置，授权卸载其他应用。macOS 没有公开的无副作用权限查询/请求接口，因此页面不声称已经获得该权限。
- Finder 自动化：用户在设置页点击后，通过 `AEDeterminePermissionToAutomateTarget` 请求控制 Finder 的许可，不执行移动或删除。这个权限只为原有废纸篓回退流程准备。

应用不会修改 TCC 数据库，也不能替代系统同意界面。权限检查不读取文件内容，在用户点击检查或完整授权后运行，后续回到应用才重新检查。初始化只读取后台服务及会话状态。

## 本次运行的管理员会话

0.5.3 不再启动定时 sudo 保活。私有终端在闲置时阻塞等待实际请求；如果 macOS 的授权时间戳已过期，下一次操作会停止并要求重新认证。退出会等待会话和正在执行的工作进程结束，读取完中断证据后才清理临时输出。

`AdministratorSession` 启动内置 `process-group --session-tty` 和 `gui-admin-session.sh`，建立独立的控制终端。密码经 stdin 进入 `/usr/bin/sudo -S -v`，Shell 变量使用后取消，不写入参数、环境、日志或请求文件。认证成功后密码不再用于后续任务。

主进程经私有管道发送 UUID；参数放在应用私有 0700 目录中的 0600 文件，以 NUL 分隔，避免 Shell 拼接和特殊字符解释。会话只接受扫描、维护、批量卸载和 Touch ID 的既有桥接入口。每个任务启动独立可取消的进程组，同时继承同一控制终端。上游仍以用户身份运行，只有原有 sudo 调用获得管理员能力。

维持认证的进程每 30 秒检查 sudo 凭据；发出 READY 前以及每项任务开始前，额外执行非交互 `sudo id -u` 并要求结果为 0。验证失败发送 EXPIRED 并关闭会话。`gui_configure_auth` 在会话模式只接受已有认证，不读取密码。结束单项操作不会结束整个会话；取消或超时停止该任务组并保留中断输出。已授权的 Engine 操作自动复用会话，调用方仍可显式选择普通模式。

`clean-run` 可以接收原 `safe_sudo_remove` 已验证的单项候选；执行时仍绑定所选身份、物理父路径和目标身份，并重新运行原有保护规则。`safe_sudo_find_delete` 的广域基路径和工具管理任务不会成为可删除目标，未授权的特权候选也不会进入可选清单。

## root 只读磁盘分析

`analyze-read` 必须来自活动管理员会话，只接受 `fresh` / `cached` 和一个可选绝对目录。它固定执行内置 `analyze-go --gui-analyze`，不接受 trash、Shell 或任意可执行文件。保持调用用户的 HOME，避免概览转到 root 的主目录。输出通过应用私有 0600 FIFO 实时传递，单帧最多 4 MiB，不累积整个扫描文件。

GUI 模式完全禁用磁盘缓存访问器，包括原有进度缓存读取和强制刷新的缓存失效路径。这样 root 只读扫描不会在用户 HOME 下创建 root 属主的缓存或改写原 CLI 缓存。取消会结束当前扫描，等待任务组退出后再接受下一项操作；退出和失效也会关闭会话。

锁定、退出和启动认证取消都会关闭输入、结束会话，并对该私有终端执行 `sudo -k`。不会采用外部终端中的 sudo 缓存。维护预览不会为了预览而新建会话；正式执行只在确实选择管理员模式且无可复用授权时请求密码。批量任务共享同一会话。

## 跨启动的后台维护助手

正式签名构建包含 `MolePrivilegedHelper`、`MolePrivilegeClient` 和 `Contents/Library/LaunchDaemons/app.liubai.desktop.maintenance.plist`。启用按钮通过 `SMAppService` 注册，macOS 需要管理员在「登录项与扩展」中批准。助手使用 Mach service 按需启动，没有登录自启 UI。

XPC 两端均设置系统强制执行的代码签名要求：Apple 证书链、同一 TeamIdentifier、固定应用/客户端/助手 identifier，拒绝带 `get-task-allow` 的连接。控制端口只接受 Mole 界面，命令端口只接受签名客户端。界面建立连接后取得绑定当前用户的随机临时能力令牌，退出或断开连接后撤销；命令客户端自身不构成管理员授权。助手必须以 root 运行。它不信任请求中的 UID，权限修复只能针对连接方的有效 UID。没有稳定 Apple 签名的构建不允许注册服务，助手自身也会拒绝启动。

长期助手只接受以下精确命令（可用完整路径或命令名，但执行路径由助手固定）：

| 内置工具 | 唯一允许的参数 |
| --- | --- |
| `/usr/bin/dscacheutil` | `-flushcache` |
| `/usr/bin/killall` | `-HUP mDNSResponder` |
| `/sbin/route` | `-n flush` |
| `/usr/sbin/arp` | `-a -d` |
| `/usr/sbin/diskutil` | `resetUserPermissions / <连接用户 UID>` |
| `/usr/bin/mdutil` | `-E /` |
| `/usr/sbin/periodic` | `daily weekly monthly` |
| `/usr/bin/sfltool` | `dumpbtm` |
| `/usr/sbin/lsof` | `-F pu -p 1` |

应用仍运行原有维护 Shell；适配器只把其中上述 sudo 调用转成 XPC 请求。文件删除、用户偏好设置、数据库操作和结果记录保持在用户进程。未知命令与参数一律拒绝，不提供通用 root Shell，也不接收删除路径或任意环境。每个工具有明确超时，连接断开或超时停止它发起的进程。输出最多保留 stdout/stderr 各最后 128 KB。

`launch_agents_cleanup` 可能卸载用户选择之外的系统服务，因此整批包含它的维护使用本次运行会话；应用卸载、普通清理扫描和 Touch ID 配置也使用该会话。后台助手的范围在权限页明确说明，不宣称一次批准即可执行任意管理员操作。用户可在应用权限页停用服务，或在系统设置中撤销批准。

## 构建与验证范围

`scripts/build-app.py --sign-identity <Apple 身份>` 对应用及所有内置可执行文件统一签名，并设置 `MolePersistentHelperAvailable`。默认临时签名设置该值为 false。`--installer` 只生成安装包，不执行安装，不注册服务。

会话测试替换隔离副本中的 sudo 程序，实际运行生产控制终端、root UID 校验、请求循环、取消、超时、FIFO 与全局复用。清理测试调用原有保护函数，并保留测试模式对真实 sudo 删除的硬拒绝。root 读入口的参数约束也有独立回归。真实分析器测试验证用户 HOME 和测试文件不被创建或改写。

自动验证不使用真实管理员密码、不执行机器上的维护或卸载。当前实际 UI 检查停在 root 输入框，真实认证和系统隐私开关由用户在本机完成。长期助手的 Apple 签名/root XPC 验证仍需要证书环境，本地临时签名版本禁用该助手。

平台依据：Apple [文件系统权限机制](https://developer.apple.com/forums/thread/678819)、[SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)、[XPC 签名要求](https://developer.apple.com/documentation/foundation/nsxpcconnection/setcodesigningrequirement(_:))。

用途声明依据：Apple [应用管理](https://developer.apple.com/documentation/bundleresources/information-property-list/nsappbundlesusagedescription)、[其他应用数据](https://developer.apple.com/documentation/bundleresources/information-property-list/nsappdatausagedescription)、[系统管理](https://developer.apple.com/documentation/bundleresources/information-property-list/nssystemadministrationusagedescription)。
