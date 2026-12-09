# CLI → GUI 接线范围（0.5.0）

基准是锁定的 Mole 1.53.0 / `2ab192fb59674d12f95b95d46a13b956c50e8b1a`。原始上游快照不变；构建副本应用本地错误报告及选择控制补丁，不增加新的清理目标。

| CLI 既有能力 | GUI 接口 | 复用入口 |
| --- | --- | --- |
| clean / dry-run / external / debug | 只读扫描、勾选、固定清单确认 | `bin/clean.sh: main` 保持 dry-run；精确候选进入原 `safe_remove`，启动授权后的单项特权候选进入原 `safe_sudo_remove` |
| clean --whitelist | 设置 → 清理保护列表 | `load_whitelist` / `save_whitelist_patterns` |
| uninstall、多选、permanent | 应用管理勾选与批量预览、删除模式 | `scan_applications`、`load_applications`、`batch_uninstall_applications`；完整 inventory 保留 |
| optimize 的 21 项任务 | 动态任务目录、单选/多选预览执行 | `lib/optimize/catalog.sh`、`execute_optimization` |
| optimize 的性能诊断 | 系统维护 → 性能诊断（只读） | `run_optimize_diagnostics`，设置原有 dry-run 标记 |
| optimize --whitelist | 设置 → 维护排除列表 | `load_whitelist` / `save_whitelist_patterns` |
| analyze 概览/目录/large_files | 磁盘空间的概览、目录及大文件列表、实时扫描 | 原 `model.Init/Update` + `jsonEntriesFromDirEntries` 的 NDJSON 传输 |
| analyze 预览、Finder、Trash | Quick Look、Finder 定位、勾选移至废纸篓 | 原生 Quick Look 与 Finder；Go 适配器调用原 `validateTrashTarget` / `deleteMultiplePathsCmd` / `invalidateCache` |
| status --watch 及进程告警参数 | 系统状态、暂停/开始、刷新间隔、CPU 阈值和持续时间 | `status-go --watch --interval`，原采集器保持运行 |
| status/analyze/history JSON | 对应页面「复制 JSON」 | 保留原始输出，不重新构造删减后的 JSON |
| history --json --limit | 操作记录 → Mole 引擎日志，1–200 条 | `bin/history.sh --json --limit` |
| purge 的项目分组、多选、近期活动、include-empty | 项目产物 | 原 `clean_project_artifacts`，只替换 `select_purge_categories` 和 GUI 确认回调 |
| purge --paths | 设置 → 项目扫描路径 | `load_purge_config` / `write_purge_config` |
| installer 的识别、多选和删除 | 安装包 | `collect_installers` / `build_installer_delete_plan` / `execute_installer_delete_plan` |
| sudo 授权 | 启动默认完整访问、实际 root UID 检查、全局复用与锁定 | 私有终端复用有效授权；闲置不保活，过期后重新认证；清理、卸载、项目产物、安装包和维护共享。只读分析器通过固定 `analyze-read` 入口运行，不能传递删除模式 |
| touchid status/enable/disable/dry-run | 设置 → sudo 与 Touch ID | `bin/touchid.sh` 的原入口 |
| help/version | 设置 → 引擎帮助/版本 | 内置 `mole --help` / `mole --version` |

## 0.3.0 补齐的交互

- 应用最近使用时间、精确 KB 大小：在 `uninstall_list_apps` 原扫描完成后传回同一份 `apps_data`，不重复扫描；名称/大小/使用时间可升降序，未知使用时间保留为未知并排在末尾。
- 应用查询性能：GUI 的超时监控在子进程退出时被唤醒，仍保留超时、信号、进程组和父进程退出检查。Homebrew 检测仅在一次 GUI 命令内共享 `list --cask` 的结果及原退出码，逐应用验证归属；这些只读探测关闭在线统计和自动更新。卸载后的状态验证不复用发现阶段的列表。完整应用清单、实时同身份应用检查与最终删除保护仍由上游函数执行。
- 应用列表首屏：原生 `apps-native --list` 只提供基本名称与路径，保护正则在构建时由上游原函数导出。大小、使用时间和来源继续由原始扫描补全；初始未知值显示为“—”。后台补全不占用管理员会话，开始卸载检查时取消，过期结果不会覆盖新状态。原生发现不构成删除许可，卸载仍重新进入完整上游发现和保护流程。
- 只读卸载检查：窗口在检查开始时展示，未取得完整计划前使用不可执行的 preparing 状态；取消会停止检查，迟到结果不能重新打开窗口。同一检查窗口取得计划后才允许确认。原 live-find 输出可由原生组件批量解析 plist，逐项重新验证高精度文件身份；读不到、已变化及未知项回到原解析函数。GUI 预览只保留发现阶段的一轮同身份检查，真实卸载仍执行最后一轮复查。
- 分析器以无终端渲染模式驱动原 `model.Init/Update`，通过 NDJSON 传回目录条目、扫描计数、当前路径和结束/失败状态。复用原扫描、缓存、概览探测、Time Machine 快照计数；没有第二套扫描器。
- 界面支持实时大小排序、浏览时固定行顺序、返回后恢复父目录的筛选/选择/滚动位置。强制刷新和 `⌘R` 调用原分析器 `r` 路径，包含缓存失效处理。
- 磁盘条目显示原 `insight/cleanable/last_access` 信息；默认应用打开、批量打开/定位使用原 `safeOpen`，保持 CLI 每次最多 20 项的限制。复制 JSON 保留传输对象中的所有上游字段。
- 性能诊断仅替换交互式弹出建议回调，返回映像来源、挂载点和身份。执行前重读 `hdiutil info`、调用原候选过滤并核对来源与挂载身份，再使用 `opt_diag_detach_candidates`。仍挂载或无法核实时返回未完成，保留原输出。
- purge 增加反选搜索结果、跳过整个项目；只改变所选集合，删除仍由原流程执行。
- 状态刷新间隔可输入正数秒（支持小数），历史条数可选 1–200，卸载/维护/purge/installer 也传递原 `MO_DEBUG`。

## 选择与执行

purge 的原扫描与删除处在同一函数中，依靠局部数组保存扫描根、文件身份、近期活动及保护信息。适配层通过独立 PTY 进入原有选择分支，用 GUI 结果填充选择索引，随后仍执行原函数后半段，保留所有最终保护检查。没有另写一套 purge 扫描器或删除循环。

安装包删除仍由上游的不可变计划执行。GUI 只额外核对展示后的路径身份是否变化，防止相同路径下的新文件被当成旧选择执行。

界面与执行分离造成的预览变化，按以下语义处理：purge/installer/uninstall 精确重匹配选中项；普通 clean 只对勾选且身份未变的文件执行原安全删除。扫描保持只读；经原 `safe_clean` / `safe_remove` 检查的候选可以删除，活动管理员会话中的单项特权候选可以调用原 `safe_sudo_remove`。广域 find/delete 和工具管理任务仍仅供查看。旧的无文件清单 `clean-run` 即使带确认标记也会拒绝。

## 0.3.1 的完整性修复

- 构建补丁将原扫描器的 `ReadDir`、文件元数据与 `du` 失败传给 GUI，覆盖普通目录、深层子目录、折叠目录及概览回退路径。
- JSON 保留 `coverage_checked`、`read_issues`、`read_issue_count`。具体路径最多输出 200 条，总数完整保留；截断时界面保守处理其余项目，不宣称已完整测量。
- GUI 扫描不读取或写入原本只有大小信息的缓存，以免缓存掩盖权限变化或把不完整结果留给 CLI。CLI 未启用该观察器时，原缓存逻辑不变。
- 选中清理的日志只统计实际执行的文件，不把只读复查中的全量候选写成已完成结果。
- 取消/超时保留中断前的有限输出；不提供自动回滚。

## 没有照搬的 CLI 专属部分

- `completion` 和 Raycast/Alfred 终端启动器服务于 shell 安装，GUI 不依赖这些入口。
- `mo update` / `mo remove` 操作的是 CLI 安装目录。将其指向签名 App 内部会破坏应用包；本轮按“不新增功能”的要求不另造 App 更新/卸载体系。
- 终端键位、菜单分页、彩色控制码使用原生控件替代。
- optimize 的性能诊断默认只读；其磁盘映像弹出建议已提供独立预览与确认执行按钮。
- 架构支持、最低 macOS 版本、签名和公证保持本项目现有构建范围。

## 验证范围

Swift/桥接测试包含真实上游在隔离目录中的 purge/installer 执行、选中项限制、保护项保留、变化拒绝、批量卸载映射、全部 21 项维护预览调用、原生日志、配置参数传递、状态流与密码管道。全部维护调用要返回上游定义的结果；探测被测试沙盒拒绝时，保留引擎的 failed 状态，不将它改写为成功。

管理员密码、真实 PAM 修改、现有应用卸载和用户文件清理不在自动验证中执行。
