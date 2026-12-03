# Changelog / 更新日志

## [1.5.0] - 2026-12-03

### Interactive WeChat-Style Screenshot, Full Right-Click Empowerment, Global Proxy & Navigation Streamlining / 微信风截图交互与文字标注全面升级、右键菜单全面放权、全局网络代理与侧边栏重构
- **截图全面升级（参考最新微信截图交互：极速灵敏 + 完整原位文字输入 + 全元素拖拽移动与缩放 + 大尺寸控件）**：
  - **全标注可再次点击拖动与缩放**：放置表情（Emoji）、矩形、椭圆、箭头、直线、文字、序号、画笔、荧光笔或马赛克后，均可随时单击选中并直接拖动移动，或拖拽角点/边缘/端点控制手柄实时缩放、重指方向（按住 `Shift` 吸附 45° 整数角）；支持 `Delete` 删除、方向键 1px / `Shift+方向键` 8px 微调，以及全快照式撤销/重做（`⌘Z` / `⇧⌘Z`）；
  - **放大/缩小截图选区不再锁死**：即使画布上已有标注，依然可直接拖拽截图选区四边与四角自由扩大或缩小裁切范围，已有标注与撤销历史坐标同步重映射保持屏幕视觉位置不变，贴边越界马赛克/模糊精确 1:1 像素对齐零拉伸错位；
  - **彻底修复并重构原位文字标注输入**：主截图画布允许成为焦点窗口（工具栏保持非激活悬浮不抢焦点），点击清晰带框 **`T`** 按钮后在画布单击即刻拉起自动换行的原位多行输入框（完整支持中文输入法 IME 候选框与 `ESC` 优先收起组字、`Return` 提交、`Shift/Option+Return` 换行、双击已有文字二次编辑）；移除冗余系统字体列表与下划线格式项，改为直观的微信风 **小 / 中 / 大 / 超大** 字号预设 + `+/-` 步进与大色点；
  - **极速响应与大尺寸微信风界面**：预热并复用 `ScreenCaptureKit` 缓存（唤醒自动热备）大幅降低截图弹出延迟，画布启用首次点击直达（`acceptsFirstMouse`），实现 0ms 瞬时窗口高亮吸附（同时修复 AX 精细控件探测被自身遮罩遮挡问题）、双击选区快捷复制、仅在存在马赛克时按需裁切底图，并将工具条按钮（`34–40pt`）、图标（`17pt`）、色点（`20pt`）、表情选项（`22pt`）与绿色完成对勾全面放大。
- **访达右键上下文规则精细化与菜单全面放权自定义**：
  - **严格上下文防误显**：右键点击文件夹、文件、多选项目或侧边栏时严格隐藏 **「新建文件」**（仅在文件夹空白处与工具栏菜单显示）；排除名称以 `.png` 结尾的文件夹进入图片 OCR/翻译；混合选中文件与文件夹时仅展示同时兼容两者的外部应用；扩展端改用 POSIX `getpwuid` 解析真实用户家目录（修复沙盒容器路径偏差），扩展端与宿主端同步在系统路径/用户关键目录/卷根保护「彻底删除」「切换隐藏」「隔空投送」；智能区分「复制文件夹名 / 复制文件名」；
  - **全面放权用户自定义**：支持删除并随时恢复任意顶层菜单区块（如移除「常用目录直达」后访达与对应配置卡片同步隐藏）、删除/恢复/自定义重命名任意内置动作、删除/编辑/新建任意文件模板（含内置与自定义模板及一键恢复默认）、编辑常用目录名称/路径与显示时机，以及为自定义脚本动作配置显示时机与一键添加安全预设（ZIP 打包、SHA-256、目录占用 `du -hd 1`、Git 状态、清理 `.DS_Store`），并在选中单个文件夹执行目录类脚本时将 `$OCLIX_DIR` 精准指向所选文件夹；
  - **精简左侧设置文案**：偏好设置侧边栏中的「右键菜单」精简为 **「右键」**。
- **网络代理迁移至「通用」设置并同时接管翻译与一键自动更新**：
  - 将「网络代理（跟随系统 / 直连 / 自定义 HTTP & SOCKS5）」从「翻译」页迁入「偏好设置 → 通用」，旧版配置无缝自动迁移；
  - `UpdateManager` 全部请求（GitHub Releases 版本检查、`.sha256`、`.sig` 与 `.dmg` 下载）统一走用户配置的全局代理，遇到无效代理地址快速报错不盲目重试镜像；代理「测试连接」升级为并发双探针，同时返回 Google 翻译与 GitHub 更新延迟与详细状态；导入外部备份时同时清理自定义代理与自定义更新镜像前缀。
- **精简重复全局快捷键 & 重构侧边栏导航**：
  - 评估并移除已被「悬停取词触发键（自动优先读取已选文本）」与「双击修饰键框选翻译」完全覆盖的 **「划词翻译（`⌥⇧D`）」** 与 **「开关悬停取词（`⌥⇧H`）」** 重复快捷键（旧版 `settings.json` 容错无损解码，CLI / URL Scheme 保持兼容）；
  - **侧边栏结构优化**：**「权限」** 移入偏好设置「通用」下方，**「OCR」** 移入「翻译」下方，导航分组更清晰顺手（工作区：总览 / 历史 / 生词本；偏好设置：通用 / 权限 / 右键 / 翻译 / OCR / 快捷键 / 更新与备份）。

---

## [1.4.3] - 2026-12-03

### Critical Stability Hotfix / 紧急稳定性修复：彻底根治 v1.4.2 设置变更与快捷键高频闪退
- **彻底修复点击「指定文件夹授权」、取消或修改任意快捷键及其他设置后立即闪退（Swift 6 `SIGTRAP`）**：
  - 根因定位：`v1.4.2` 在 `@MainActor` 类 `AppCoordinator` 中使用 `DispatchWorkItem` 在后台串行队列 `settingsIOQueue` 执行防抖落盘时，Swift 6 编译器按词法上下文为非 `@Sendable` 的 `DispatchWorkItem` 闭包注入了主线程执行器断言（`_swift_task_reportUnexpectedExecutor`），导致任意配置修改（如切换磁盘访问模式、清除/录制/重置快捷键、开关悬停翻译等）在 60ms 后触发 `EXC_BREAKPOINT (SIGTRAP)` 闪退；
  - 新增独立的非主线程隔离组件 `DebouncedSettingsPersister`（支持代次防抖合并、后台串行安全写入与退出同步刷盘），并替换 `OclixMain` 内残留的 `DispatchWorkItem` 为结构化 `Task`，彻底消除后台队列上的 `@MainActor` 断言并补充 Swift 6 `@MainActor` 回归单元测试；
  - 同步优化「权限」页切换至「指定文件夹授权」的首次目录选择弹窗（改用原生 `.alert` 并在弹窗关闭后的下一周期拉起 `NSOpenPanel`），以及「快捷键」页录制完成与清除时的状态顺序，杜绝弹窗与键盘监听重入冲突。
- **彻底修复截图期间多次试用快捷键闪退并全面加固全局事件/热键并发安全**：
  - 全量反汇编审计主程序与 `OclixFinderSync` 二进制，消除 Carbon 快捷键回调（`GlobalShortcutManager`）、全部 AppKit 全局事件监听（`HoverLookupMonitor`、`ScrollCaptureController`、`TranslationPopupPanel`）以及 `OclixFinderSync` 主程序设置兜底回调（`NSWorkspace.open`）入口处隐式注入的 Swift 6 主线程隔离断言；
  - **截图快捷键高频重入防抖与生命周期加固**：`CaptureOverlayController` 合并 350ms 内相同截图快捷键的快速连击、切换或重启截图时保留真实前一个活跃应用、为最终输出流程增加 `isFinalizingCapture` 防重复触发锁、忽略已全屏选中时的重复 `Space` 键、严格校验工具栏重排目标面板仍为当前活跃面板，并在退出时通过 `prepareForTeardown()` 同步拆除跟踪区域、输入代理与回调；
  - **ScreenCaptureKit 单飞合并与截图期防打扰**：`ShareableContentCache` 对并发抓屏内容枚举实施单飞复用，避免连续触发截图快捷键时压爆系统 XPC；截图期间跳过激活窗口触发的后台权限探测，并在截图态下触发剪贴板 OCR / 划词翻译快捷键时自动先收起遮罩。

---

## [1.4.2] - 2026-12-03

### Permissions Persistence, Crash Fix, Smart Context Filtering & UI Smoothness / 权限持久化、自定义应用闪退根治、右键智能过滤与界面丝滑度升级
- **彻底解决每次更新后「屏幕录制 / 辅助功能 / 完全磁盘访问」权限失效的根因**：
  - 根因定位：此前开源 Ad-hoc 签名未指定显式 Designated Requirement（DR），macOS 自动将 DR 绑定为当前构建二进制的 `cdhash`，每次更新都会导致 `cdhash` 变化、TCC 授权静默失配（系统设置中虽仍勾选但必须删掉重新添加）；
  - 构建与校验流水线（`scripts/build_app.sh`、`scripts/verify_cask_alignment.sh`）现为 `Oclix.app`、`OclixFinderSync.appex` 与 `cli/oclix` 显式写入固定标识符 DR（`designated => identifier "io.github.6667084.oclix"`），未来版本更新 DR 字节完全一致，权限一次授权长期保留；
  - 权限页新增 **签名标识状态诊断** 与 **「重置旧授权记录」一键迁移按钮**（从 v1.4.1 或更早版本升级后清理一次旧 `cdhash` 记录并重新开启一次即可永久生效）。
- **磁盘访问权限升级为双可选模式**：
  - **完全磁盘访问**：一键前往系统设置直接授权，全盘目录免反复询问，省心直达；
  - **指定文件夹授权**：支持用户自由添加与管理指定授权目录（支持多选并持久化 Bookmark）；首次切换至该模式时主动询问是否立即选择目录，后续在未授权文件夹内触发新建文件、彻底删除、切换隐藏或自定义脚本时自动弹窗询问授权并就地完成操作，兼顾最小权限与便捷性。
- **彻底修复右键「用自定义应用打开」文件（如 TXT 文档）闪退（Swift 6 SIGTRAP）**：
  - 根因定位：`@MainActor FinderActionExecutor` 中向 AppKit Objective-C 回调版 `NSWorkspace.shared.open(_:withApplicationAt:configuration:completionHandler:)` 与 `openApplication(at:configuration:completionHandler:)` 传递 Swift 闭包时，Swift 6 编译器在闭包入口注入主线程执行器断言，而 LaunchServices 在后台队列派发 `_LSFireCompletionHandler`，导致每次成功打开文件后立即触发 `_dispatch_assert_queue_fail` (`SIGTRAP`) 闪退；
  - 全面切换为 Swift 原生结构化并发 `async throws` 重载（`try await NSWorkspace.shared.open(...)` / `openApplication(...)`），同时加固扩展回退逻辑的线程派发，并完善自定义应用添加去重与自动预设识别。
- **访达空白文件夹右键智能过滤外部应用（支持手动覆写）**：
  - 新增 `AppContextCapabilityDetector` 与应用级 `显示时机` 配置（`自动判断 / 文件与文件夹 / 仅选中文件 / 仅文件夹与空白处`）；
  - 在空白文件夹背景或纯文件夹上右键时，自动隐藏无法打开文件夹的纯文件类应用（如 Adobe Photoshop、Figma、Preview、TextEdit、Office、浏览器等），保留终端、IDE、代码编辑器以及 `Info.plist` 声明支持 `public.folder` / `public.directory` 的自定义应用；右键选中文件时正常展示全部已启用应用，并在应用编辑弹窗中支持按需手动覆写。
- **消除界面切换与截图工具条点击卡顿 + 精简 OCR / 翻译工具条按钮为双图标**：
  - **截图工具条精简与防跳动**：将截图工具条中面积过大的彩色文字胶囊「OCR 识别」「识图翻译」精简为两个克制清晰的带色图标按钮（保留悬停提示，契合高频快捷键使用习惯）；按选区上下空间智能锚定二级属性条展开方向，切换不同标注工具时主工具栏位置纹丝不动；将 250+ 系统字体同步枚举重构为一次性缓存的精选常用中英文字体列表，点击「文字」工具毫秒级响应；
  - **主控台与设置页切换全面去卡顿**：移除 `DashboardView` 顶层对 `PermissionManager` / `UpdateManager` 的冗余订阅并改用无闪烁本地选中态同步；`AppCoordinator` 设置落盘与访达同步通知改为后台串行防抖队列（退出时同步刷盘保零丢失）；`TranslationSettingsView` 钥匙串读取移出主线程；`RightClickSettingsView` 的文件存在检测与图标加载移入后台并发缓存并合并刷新；`PermissionManager` 延长非强制检测缓存窗口并避免无变化时的冗余视图重绘；修复 `BackupAndUpdateView` 离开页面时同步修改状态引发的切换卡顿。
- **单实例锁与 IPC 套接字文件描述符防继承加固**：为 `OclixInstanceLock`、`OclixIPCServer` / `OclixIPCClient` 套接字及底层文件探测描述符统一补齐 `O_CLOEXEC` / `FD_CLOEXEC`，防止自定义脚本、插件查询或一键更新重启期间子进程继承实例锁或 IPC 句柄导致新实例无法拉起。

---

## [1.4.1] - 2026-12-03

### Critical Fixes & Stability Hardening / 访达右键全面修复、历史跳动修复与全应用防闪退加固
- **彻底修复访达右键「复制路径」「新建文件」「快捷应用」全部无响应的根因 Bug**：
  - 根因定位：macOS `FIFinderSync` 在通过 XPC 将 `NSMenu` 桥接给 `Finder.app` 时会剥离 `NSMenuItem.representedObject`，仅保留整数 `tag` 与 `action`，导致 `handleMenuAction` 始终提前返回、所有右键动作静默失效；
  - 全面重构 `OclixFinderSync` 为线程安全的单调非零 `tag → payload` 映射表（滚动保留 512 条，防止多次打开菜单互相覆盖），同时完善空白处与选中项的目录/目标路径解析回退逻辑，以及空目标下外部应用的 `openApplication` 启动兜底，所有右键动作（复制文件/文件夹路径、新建全类型文件、用快捷应用打开、常用目录、自定义脚本、OCR/翻译联动）全部即刻恢复生效。
- **完善磁盘与文件夹访问权限体验**：
  - 在 `Info.plist` 补齐 `NSDesktopFolderUsageDescription`、`NSDocumentsFolderUsageDescription`、`NSDownloadsFolderUsageDescription`、`NSRemovableVolumesUsageDescription`、`NSNetworkVolumesUsageDescription` 权限说明；
  - 在「权限」页新增 **完全磁盘访问权限（Full Disk Access）** 实时检测与「打开设置」直达入口；新建文件或切换隐藏属性遇到 `EPERM/EACCES` 时给出明确可操作的权限引导提示。
- **移除右键「新建文件夹」并无损兼容旧配置**：
  - 鉴于 macOS 访达原生已自带新建文件夹功能，完整移除 Oclix 内置「新建文件夹」右键动作与相关本地化文案；
  - 为 `RightClickSettings` 与 `FinderMenuSnapshot` 引入容错解码机制，旧版 `settings.json` 或缓存快照中残留的 `"newFolder"` 会自动平滑剔除，绝不触发配置文件损坏告警。
- **修复历史记录中点击翻译图标界面往上跳动的问题**：
  - 从「历史记录」发起再次翻译时不再向历史列表头部重复插入相同记录（根除 macOS 15 `List`/`NSTableView` 首行插入引起的滚动位置上跳），命中翻译缓存时直接呈现结果卡片免去加载态高度跳变，并优化多引擎加载态高度预估与 `SpeechService.stop()` 冗余状态广播。
- **优化剪贴板图片 OCR 提示文案并彻底隔离 PDF 路径**：
  - 将非图片剪贴板提示更新为 **「剪贴板中未检测到图片」** / **「No image in clipboard」**，同步清理残留的 PDF 文案与 CLI 帮助说明；
  - 读取剪贴板前先检查实际声明的 UTI 类型并移除会光栅化 PDF 的 `NSImage(pasteboard:)` 兜底，强制仅解码 `≥ 3×3` 像素的真实位图图片，杜绝误触发与异常尺寸报错。
- **全应用防闪退深度加固**：
  - **Toast 浮条重构为单例复用持久 `NSPanel`**：彻底消除在 SwiftUI 按钮/悬停回调中同步销毁 `NSPanel`/`NSHostingView` 以及在未挂载窗口时调用 `layoutSubtreeIfNeeded()` 搭配 `.ultraThinMaterial` 引发的剪贴板快捷键/提示期闪退；
  - **全部悬浮窗延迟释放保护**：为翻译浮窗、截图遮罩与工具栏、贴图窗、滚动截图 HUD、OCR 编辑窗与 Apple 翻译桥接窗统一设置 `isReleasedWhenClosed = false` 与 `hidesOnDeactivate = false`，关闭时先 `orderOut(nil)` 并延后至下一主线程 RunLoop 周期释放，根治事件回调栈内的 Use-After-Free 闪退；
  - **后台线程安全重构**：将 `AnnotationRenderer` 的文字/序号/Emoji 绘制全面迁移为线程安全的 `CoreText` + `CGColor`（彻底移除 `Task.detached` 中的 `NSFontManager`/`NSGraphicsContext`/`NSString.draw` 主线程违例），为 `DictionaryService`（`DCSCopyTextDefinition`）增加互斥锁防止并发查词崩溃，截图保存改用线程安全的 `ImageIO`（`CGImageDestination`）编码 PNG，`VisionOCREngine` 文件回退解码移回主线程。

---

## [1.4.0] - 2026-12-03

### Major Upgrades & Bug Fixes / 截图全面升级、右键排序与多项关键修复
- **「统一框选」升级为独立完整的截图工具（标注全集 + UI 自动吸附 + 滚动长截图）**：
  - 菜单与快捷键中的「统一框选」更名为「截图」并独立于 OCR / 翻译模块开关随时可用；选区确认后支持八方向边缘/角落拖拽微调与整体移动；
  - **完整标注工具栏与二级属性条**：新增矩形、椭圆、箭头、直线、**手写笔（自由平滑曲线）**、荧光笔、序号标注（1/2/3…）、**添加文字（调用 macOS 系统全部字体家族、字号调节、下划线开关、颜色、画布原位实时输入）**、**添加表情（内置常用 Emoji 贴纸与缩放）**、**马赛克（真实像素化马赛克 / 高斯模糊 / 不可逆纯色隐私遮盖三种模式）** 以及撤销 / 重做（`⌘Z` / `⇧⌘Z`）；
  - **UI 界面与边框自动吸附**：基于窗口列表与辅助功能控件树检测，悬停超过可配置时长（默认 0.5 秒）自动高亮吸附软件窗口或 UI 控件框，单击左键确认选中，按住拖拽立刻无缝切换自由手动框选；
  - **滚动截图（长截图）**：选区后点击工具栏「滚动截图」进入选区鼠标穿透模式，同时支持**手动滚轮滚动**与**自动模拟滚轮向下滚动**（检测到底部自动停止），通过行特征重叠匹配实时垂直拼接长图并在侧边预览，完成后自动复制到剪贴板并以贴图窗打开（支持保存 / 复制 / OCR / 翻译）。
- **访达右键菜单自定义排序、新增「新建文件夹」与「复制路径」彻底修复**：
  - 新增内置动作 **「新建文件夹」**（无重名冲突原子创建并在访达中选中重命名，旧配置自动迁移补全）；
  - 右键设置新增 **菜单区块顺序**（控制外部应用、新建文件、内置动作、常用目录、自定义脚本等区块先后顺序）以及 **各分组列表内部上移/下移排序**，实时同步至 `OclixFinderSync`；
  - **彻底修复右键「复制完整路径」剪贴板无内容 Bug**：在 `OclixFinderSync` 主线程直接同步写入 `NSPasteboard.general`（0ms 即刻生效，不受宿主 IPC 冷启动或延迟影响），同时严格区分右键对象——**空白区域不再显示「复制路径」**，选中文件夹显示「复制文件夹路径」，选中文件显示「复制文件路径」，混合多选显示「复制完整路径」。
- **一键更新稳定性升级 + 通用 GitHub 更新镜像前缀兜底**：
  - 下载 `.sha256`、`.sig` 与 `.dmg` 时自动按序尝试 **直连 GitHub → 自定义镜像前缀（默认 `https://gh-proxy.com/`）→ 内置备用镜像列表**；自动拦截镜像返回的非 2xx / HTML 错误页并在校验不通过时切换下一源重试；
  - 所有镜像下载产物依旧强制通过本地固定公钥的 **Ed25519 v2 签名清单 + SHA-256 + 挂载后 Mach-O CDHash** 校验，安全性零降级；更新设置新增自定义镜像前缀配置，失败卡片提供「通过镜像下载安装包」兜底入口。
- **长按 `Control` 悬停翻译增加「松键后停留时长」设置（默认 2.0 秒）**：
  - 在「翻译 → 悬停与词典」中新增松键后弹窗停留时长滑块（`0.0 ~ 10.0 秒`，默认 `2.0 秒`）；
  - 松开触发键后卡片保留指定时长，且**鼠标移入翻译卡片内自动暂停倒计时**，方便从容点击「加入生词本」「朗读」「复制」或「置顶」，鼠标移出后再自动关闭。
- **修复「识别剪贴板图片」只识别出文件后缀名 Bug & 全面精简移除 PDF OCR**：
  - 定位并修复在访达复制图片文件时剪贴板优先读到 Finder 附带图标 `.tiff`（图标上印着 `PNG`/`JPG` 后缀）的问题：改为优先检查剪贴板 `fileURL` 直接解码真实图片文件，非图片文件绝不回退读取图标；
  - 全应用（含剪贴板 OCR、菜单栏拖拽、访达右键联动与 CLI）移除高内存开销且易不稳定的 `PDFKit` / PDF OCR 路径，专注高可靠纯图片文字与二维码识别。
- **权限设置体验修复**：
  - 「权限 → 访达扩展」检测到已启用后自动隐藏「启用」按钮，清晰呈现已就绪状态。

---

## [1.3.0] - 2026-12-03

### Critical Fixes & Major Features / 核心故障根治与翻译能力全面升级
- **彻底修复访达右键菜单只显示「启动 Oclix 右键菜单」且点击无反应的根因故障（macOS 15 Apple Silicon）**：
  - **内核签名标志修复**：定位 macOS 15 Apple Silicon 上 XNU `csops(CS_OPS_STATUS)` 会清除 `p_csflags` 中 `CS_ADHOC` 位导致沙盒扩展双向认证恒为拒绝的根因；在 `OclixIPC` 零磁盘内核检验中引入 `CS_OPS_VALIDATION_CATEGORY`（17）并严格排除 `CS_PLATFORM_BINARY` 平台二进制，服务端与客户端均优先采用内核级快速双向校验，客户端父路径校验升级为 fail-closed，单飞 `LazyTrustAnchor` 消除冷启动重复验签；
  - **首击秒出真实菜单 & 唤醒直达设置**：在 `OclixFinderSync.menu(for:)` 中为冷启动加入有界墙钟预算（≤120ms，实测 1–3ms）同步快照拉取，首次右键即可直接显示完整右键菜单而不再闪现「启动 Oclix 右键菜单」；`.openSettings` 升级为幂等动作并允许在右键模块关闭时直达「偏好设置 → 右键菜单」（新增 `oclix://right-click` 回退路由），同时异步落盘 `UserDefaults` 并完善热更新 `.unauthorized` 退出重载；
  - **彻底删除符号链接父目录修复**：`FinderActionExecutor.captureFileIdentity` 对父目录改用 `stat`（与 `open(O_DIRECTORY)` 语义一致，目标文件仍严守 `lstat`/`AT_SYMLINK_NOFOLLOW`），修复 `/tmp`、`/var` 或符号链接目录下删除误报变更的问题。
- **按住 `Control (⌃)` 悬停翻译 + 双击 `Control (⌃⌃)` / 自定义快捷键框选翻译**：
  - **按住 `Ctrl` 悬停单词自动翻译**：默认悬停触发键升级为 `Control (⌃)`（可在「翻译」或「快捷键」自由切换 `Control / Option / Shift / Command / Fn`，兼容 Apple Silicon Globe 键码 `179`），解除此前启用在线引擎时禁用按住跟随的限制，离线/在线/多引擎均支持按住持续悬停翻译；新增 `.otherMouseDown` / `.scrollWheel` 拦截、全局/本地事件时间戳防乱序、缺少辅助功能权限时防 `Ctrl+C`/`Ctrl+Tab` 误触，以及置顶/休眠/切应用时彻底释放 120Hz `.mouseMoved` 监听；
  - **双击 `Ctrl`（或自定义修饰键/常规快捷键）唤起带框选标识的截图翻译**：默认开启双击 `Control (⌃⌃)`（可自定义 `Control / Option / Shift / Command / 关闭`，并与 `⌥⇧T` 等自定义组合键并存）；进入框选翻译时立即显示十字准星（`resetCursorRects`）、跟随光标的「框选翻译」取景角标（智能避让 8x 放大镜）、选区四角取景框与防越界尺寸标注，拖框松手即识别并翻译为目标语言。
- **多翻译引擎同时并发翻译与实时流式对照卡片**：
  - 翻译引擎由单选升级为 **多选并发**，可同时勾选 **Apple 离线、Google、DeepL、OpenAI 兼容** 中的任意多个引擎，通过 `TaskGroup` 并行翻译并流式逐引擎渲染至浮窗（快引擎毫秒级先出、慢引擎就绪自动补齐，单个引擎失败绝不阻断其余引擎，每个引擎卡片均带延迟显示与一键单独复制）；
  - 修复流式阶段占位文案误触持久化/收藏/复制与加载中置顶残留问题，保留同一请求增量刷新时的展开/复制状态，并在启动新翻译时中止上一段未播完的 TTS 朗读；完全兼容 v1.2 旧版 `settings.json` 自动升级。
- **内置网络代理支持（HTTP / SOCKS5 + 一键测速）**：
  - 翻译设置新增「网络代理」区块，支持 **跟随系统 / 直连 / 自定义代理**（支持 `http://127.0.0.1:7890`、`socks5://127.0.0.1:1080`、IPv6 `http://[::1]:7890` 及 `127.0.0.1:7890` 简写，自动绕过 `localhost`/`127.0.0.0/8`/`::1` 本地模型回环地址，内置「测试连接」实时探测延迟，备份导入自动清洗外部自定义代理）；
  - 修复 macOS `URLSession` 默认 `CFNetwork` UA 触发 Google Translate 429 限流的问题，并增强 429 回退端点对多句数组与字典 JSON 响应的完整解析。

---

## [1.2.2] - 2026-12-03

### Fixed & Redesigned / 关键修复与全应用极简重构
- **彻底修复偏好设置标签无法点击（M1 / macOS 15）与窄窗右侧遮挡**：
  - 根因定位：原双层导航在 `.fullSizeContentView` 窗口下使用顶部横向 `ScrollView`，导致 macOS 15 `HostingScrollView` 的 `documentView` 命中区域停留在标题栏下方，视觉绘制的标签按钮完全落在命中区之外；且 7 个横向标签总宽超出窄窗右边界导致最右侧菜单项被裁切。
  - 架构收口：彻底取消二级横向标签栏，将全应用收口为单一扁平原生侧边栏路由 `AppRoute`（工作区：总览 / 历史 / 生词本 / 权限；偏好设置：通用 / 右键菜单 / OCR / 翻译 / 快捷键 / 更新与备份），并采用透明融合标题栏（`.unified`）与最小 `720×500` 自适应窗口尺寸，所有设置项在任意窗口尺寸下均一步直达、零裁切、零标题栏遮挡。
- **Linear / Apple Notes 风格全应用极简与模块化拆分**：
  - 将原 1,426 行 `SettingsView.swift` 与 `OnboardingPermissionView.swift` 拆分为 7 个单一职责独立视图文件（`OverviewView`、`PermissionsView`、`GeneralSettingsView`、`RightClickSettingsView`、`OCRSettingsView`、`TranslationSettingsView`、`ShortcutsSettingsView`、`BackupAndUpdateView`），窗口关闭回调升级为令牌隔离注册（`registerCloseHandler`），彻底消除跨页面草稿清理竞态；
  - 全面移除应用内标语、冗余提示文字、禁用态提示菜单与高噪声彩色徽章，全设置页统一原生 `Form(.grouped)` 质感；生词本顶部导出合并为单一 `导出 ▾` 菜单（TXT / CSV / Anki TSV）；右键列表与模板统一原生 `.checkbox` 勾选样式；权限与运行环境页升级为极简状态圆点 + `LabeledContent` 诊断行，仅在出现冲突或异常时呈现可操作修复项；翻译浮窗移除底部提示词与冗余引擎胶囊；
  - 修复关闭非释放主窗口时快捷键录制本地 `NSEvent` 监听残留风险（抽离独立 `ShortcutCaptureSession` 同步释放）；修复进入翻译设置或修改 Endpoint 后 300ms 防抖回填覆盖用户刚输入 API Key 的竞态与密钥框回车未同步端点草稿问题；补齐窄窗英文 `ViewThatFits` 换行与全控件 VoiceOver 无障碍标签（AX）。

---

## [1.2.1] - 2026-12-03

### Fixed / 修复
- **高并发断链 `accept()` 瞬态错误免疫**：`OclixIPCServer` 将监听队列由 32 扩至 128，并将高并发对端预断链触发的 `ECONNRESET` / `EPROTO` 正确归类为可恢复瞬态错误（不再误判为致命监听异常而停止 IPC 服务），确保低配/高负载机型与持续压测下本地通信服务 100% 稳定。

---

## [1.2.0] - 2026-12-03

### Highlights & Critical Fixes / 重点升级与核心修复（多模型三方向深度审计与实机对抗验证）
- **权限识别、App Sandbox 与访达右键通信彻底根治**：
  - **零磁盘读取内核级沙盒验签**：修复 macOS App Sandbox 拦截 `OclixFinderSync.appex` 读取宿主 `Oclix.app` 文件（`-67014 / -67028`）导致右键菜单无法连接宿主的核心缺陷；改用 XNU 内核 `LOCAL_PEERCRED` + `LOCAL_PEERTOKEN` + `csops_audittoken`（零磁盘 I/O，校验速度提升 50–100 倍），同时保留严格同 UID、签名有效、Bundle ID、CDHash/Team ID 与精确父路径校验；
  - **系统与运行环境实时诊断面板**：权限体检页顶部新增实时环境诊断卡片，自动识别 macOS 版本与 Build、真实 CPU 架构（精准识别 Apple Silicon 原生与 Rosetta 2 转译）、当前安装路径（非 `/Applications` 明确提示）、IPC 本地服务状态（支持一键重启与异常去重库重置）及 `pluginkit` 实际登记的所有扩展路径；
  - **多副本扩展冲突检测与一键修复**：支持精准识别 `pathMismatch`（系统中激活了旧副本或构建目录扩展），点击「清理冲突副本并启用」自动注销旧路径扩展、清理残留扩展进程并重新注册当前应用包，并采用官方 `FIFinderSyncController.showExtensionManagementInterface()` 直达 macOS 15 扩展设置页；
  - **高并发 IPC 稳定性与防断链崩溃**：服务端改用 `O_NONBLOCK` + `DispatchSource` + `listenFD` 继承 `SO_NOSIGPIPE` + 进程级 `SIGPIPE` 免疫，彻底消除瞬时断链触发 `SIGPIPE` 杀进程与析构瞬间 FD 泄漏；引入单调版本号序列化的异步去重持久化防止高并发快照逆序覆盖；通过 `CFRunLoopPerformBlock(..., commonModes)` 防止模态弹窗饿死访达右键请求，并在授权失效时由扩展自退出触发 `pkd` 热重载。
- **UI 规整化、自适应布局与完整编辑交互**：
  - **顶部锚定布局修复**：彻底修复「生词本」与「历史记录」空态及搜索无结果时搜索栏/筛选器/导出按钮横在窗口正中央的布局缺陷，确保工具栏始终紧贴顶部；补充搜索无结果空态、清空历史/恢复默认/清除密钥二次确认弹窗、纯 OCR 长文本展开收起、损坏历史备份查看入口与朗读停止按钮；
  - **窄窗双语零溢出与 SwiftUI 零告警**：为权限体检卡片、右键图标风格与菜单层级选择器加入 `ViewThatFits` 自适应布局，820×540 最小窗口下中/英文均无截断与溢出；消除侧边栏绑定与视图销毁期同步修改 `@Published` 导致的 `Publishing changes from within view updates` 运行时警告；
  - **偏好设置体验全面补齐**：新增独立「模块开关」设置标签页与窗口关闭/侧边栏切换草稿自动落盘；修复导入备份后关闭窗口旧草稿覆盖问题；OpenAI 兼容模式支持编辑自定义 System Prompt 及本地无 Key 模型（如 Ollama）独立保存；快捷键录制支持全局互斥、自动暂停热键冲突、一键清除绑定与 F13–F20/方向键完整支持；右键外部应用与自定义 Shell 均支持二次编辑弹窗与参数语法校验；安装标准 macOS 应用菜单栏（`⌘Z/⇧⌘Z/⌘X/⌘C/⌘V/⌘A/⌘W/⌘M`）。
- **性能与运行速率全方位提速**：
  - **极速冷启动与零数据竞态**：将历史记录、生词本加载、初始应用扫描与系统权限探测全部异步化并采用单飞并发合并（Single-Flight Coalescing），同时使用增量合并队列杜绝冷启动窗口期写入覆盖磁盘数据；
  - **GPU 分层截图框选 & 零空转悬停监听**：截图覆盖层重构为硬件加速图层分离架构，拖拽框选不再重绘 5K 全屏背景；`HoverLookupMonitor` 按需挂载 `.mouseMoved` 监听（空闲 0 唤醒）、修复普通点击污染下次修饰键悬停的问题、补齐休眠/锁屏/安全输入状态自愈，且 `AXUIElement` 划词提取移出主线程并限时 250ms；
  - **流式有界内存多页 PDF OCR & 文本/翻译加速**：多页 PDF 改为有界 3 并发按需流式光栅化（峰值内存从 >1.6GB 降至 ~50MB）并支持实时进度反馈与即时取消穿透；悬停 OCR 采用 `.fast` 优先 + `.accurate` 回退；CJK 文本排版与词典解析采用预编译正则与 O(N) 线性算法（50KB 文本 12ms 完成）；在线翻译复用同源连接池（Keep-Alive / HTTP/2）并支持 3 路并发分块；新增 200 条翻译 LRU 缓存（自动排除缺失语言包兜底结果并在下载语言包或切换配置后即时刷新）。
- **一键自动更新与 CLI 增强**：
  - 更新下载器升级为分块流式 `URLSessionDataDelegate` 与 100ms 节流进度回报，预写入 `.prepared` 事务日志，启动 ACK 等待由 12s 扩至 30s，回滚前确保目录与日志干净清理，支持失败状态一键重试，且长用户路径不再误触发更新回滚；
  - `oclix` CLI 新增 `oclix vocabulary`、`oclix clipboard --lang` 并默认继承用户 OCR 语言/词库/排版配置，`oclix doctor` 同步输出系统已注册的访达扩展路径。

---

## [1.1.0] - 2026-12-02

### Added / 新增
- **一键自动更新并自动重启（One-Click Auto-Update & Auto-Restart）**：
  - 支持启动时自动静默检测（可在通用设置关闭）及菜单栏 / 主控台 / 设置页 / CLI（`oclix update`）/ URL Scheme（`oclix://check-update`）随时手动检测 GitHub Releases，统一任务 ID 与阶段校验隔离防并发/迟到进度覆盖，明确区分「已是最新」「可一键更新」「仅手动下载」与「远端标签/校验错误」；
  - 所有更新网络请求（API、`.sha256`、`.sig`、`.dmg`）统一逐跳校验官方 HTTPS 重定向并强制响应体字节上限（DMG 上限 250 MB），校验流式 SHA-256、**固定公钥 Ed25519 v2 发布者清单签名（`.sig`，同时绑定 DMG 哈希与内部 `Oclix.app` 全架构 CDHash 精确集合）**、Bundle ID、版本号与 `codesign --verify --deep --strict`（Developer ID 签名版强制 Team ID 一致，身份异常按拒绝处理）；
  - 预检目标卷非只读、当前用户可写且支持 `VOL_CAP_INT_RENAME_SWAP`（杜绝以 root 执行用户可写临时脚本）；由**当前已安装的受信任原生二进制（复制至暂存区后二次核验 CDHash）**记录含 `helperPID` 的事务日志后执行单系统调用 `renamex_np(RENAME_SWAP)` 原子替换、持久化扩展注册提醒、自动重启并校验绑定本次事务 ID 与进程路径的健康 ACK；若启动自检超时，完整枚举并终止候选进程后原子回滚至旧版，且正常 `--post-update` 阶段绝不干扰自身暂存与 ACK 目录。
- **新增设置与能力**：OCR 优先识别语言编辑、识别完成提示音开关、外部敏感 URL 自动化开关、右键常用目录与自定义 Shell 菜单层级切换、自定义文件模板删除、钥匙串 API Key 显式保存/清除与读取错误锁定保护、旧版密钥迁移确认条、多二维码编辑窗完整展示与异常 PDF 页提示。

### Security & Bug Fixes / 安全加固与全面缺陷修复（基于四轮 Codex 深度审计）
- **双向内核鉴权 FinderSync IPC 与单实例协调**：
  - 彻底替换沙盒下被拦截的 `DistributedNotificationCenter` `userInfo` 通道，改用扩展沙盒容器内短路径 Unix Domain Socket（`Data/s`）+ 启动时固定多架构 slice 信任锚的**双向 `LOCAL_PEERTOKEN` + `SecCode` + 规范路径 + CDHash/Team ID 校验**（显式区分合法 ad-hoc 与异常缺失 Team ID，右键模块启用且路径超限时报告服务异常）；
  - 加入原子 `O_EXLOCK` 单实例锁、inode 归属检查、并发连接上限、可恢复 `accept` 循环、锁内串行持久化去重（区分处理中/已完成、损坏去重文件失败关闭绝不静默清空）、主线程原子认领（3.0s 内完成，严格短于 5.0s 客户端超时）、无缓存安全启动入口、多文件批量合并 OCR 与带稳定 `requestID` 的幂等认证 URL 转交。
- **破坏性操作、TOCTOU 与命令注入防护**：
  - 彻底删除严格限定仅对明确选中项生效，确认框超过 6 项提供可滚动完整清单；删除时固定父目录描述符 `open(O_DIRECTORY)`，先 `renameat` 至同卷 `0700` 私有隔离目录再 `fstatat` 复核 `(st_dev, st_ino, isSymlink)`，目录删除全程基于文件描述符递归（`openat(O_NOFOLLOW)` + `fdopendir` + `unlinkat`），异常恢复改用禁止覆盖目标的 `renameatx_np(..., RENAME_EXCL)`，根除路径级 TOCTOU 窗口，并拦截系统目录、用户主目录及挂载卷根目录；
  - 外部应用打开前核验应用 Bundle ID；终端模式自定义 Shell 改用固定 `osascript` `on run argv` 与 base64 单行传递，内置「本地静态预览」预设加固为 `/usr/bin/python3 -I --bind 127.0.0.1 --directory` 并自动迁移旧配置；快捷目录打开前校验目标为有效文件夹；子进程统一采用并发排空与超时控制的 `ProcessRunner` 杜绝管道死锁；
  - 新建文件改用 `O_CREAT | O_EXCL` 独占原子创建；补全标准 `blank.pptx`；修复复制路径写入 `NSURL` 的问题。
- **凭据、配置、历史与备份事务防护**：
  - 所有在线翻译 API Key 按规范化域名（Origin）隔离存入 macOS 钥匙串，拒绝带 `user:pass@`、查询参数或片段的 Endpoint URL；迁移使用原子 `SecItemAdd`（`addSecretIfAbsent`）防并发覆盖并保留备份；设置界面在钥匙串读取异常时锁定输入框，仅在用户显式点击「保存密钥 / 清除密钥」时写入或删除，并提供旧版迁移告警确认入口恢复持久化；单元测试使用内存密钥存储彻底隔离生产钥匙串；
  - 配置文件加载前强制校验 schema 结构（截断 `{}` 文件亦识别为损坏），损坏时保留原文件与唯一副本，普通设置改动绝不覆盖原损坏文件；恢复出厂默认需先完成安全副本与写入成功才解除只读保护；备份导入若缩短历史保留期会先展示影响条数并自动备份原历史；
  - 备份导入严格校验版本范围与必需字段、纯设置导入不改写生词本、完整导入保存双文件原始字节支持事务回滚，确认窗展示完整外部应用/快捷目录/自定义模板摘要，导入时自动将在线引擎重置为离线 Apple 翻译并默认停用所有外部应用、快捷目录、非内置模板与 Shell 动作待审阅，同时取消在途 OCR 与翻译任务。
- **隐私遮盖、悬停手势、划词、OCR 与翻译稳定性修复**：
  - 隐私遮盖在 OCR、翻译、贴图、复制与保存全部路径统一使用向外像素对齐的 **100% 不透明实心色块**（零原图衍生像素化纹理，退化区域或渲染失败直接中止）；
  - 悬停取词跟踪物理左右修饰键 `keyCode` 与全部普通按键按下/释放周期，并在监听不完整时禁止在线悬停提交，杜绝慢速组合键或双侧修饰键误上传；划词翻译改为纯辅助功能 `AXUIElement` 权威提取（零剪贴板改写或竞争归属），不支持辅助功能选区的应用自动切至框选识图翻译；
  - 统一菜单栏拖拽、多文件打开、Finder 联动与快捷键全部 OCR/翻译入口的请求 ID 归属（过期任务仅关闭对应请求卡片，绝不误关新卡片）、引擎/Endpoint 策略快照与取消校验；Apple Translation 补齐入口到完成的端到端截止时间与作业绑定；在线翻译阻断跨 Origin HTTP 重定向；DeepL 明确拒绝不支持的语言对并保留长文本分块边界；PDF 单页异常不再丢弃整份文档结果；快捷键注册失败回滚保留原有效快捷键；修复跨屏边界裁剪、菜单栏拖拽、OCR 排序、贴图等比缩放与剪贴板写入错误反馈。
- **发布流水线与工程规范修复**：
  - `.github/workflows/release.yml` 按归一化版本标签串行化、拆分 `prepare-and-build` 与干净 runner 隔离的 `sign-and-publish` 双 Job（构建阶段完全隔离 Ed25519 签名密钥）、API 错误失败关闭、已存在发布严格走不可变 6 资产校验模式；`scripts/verify_cask_alignment.sh` 强制校验 `.sha256` 单行精确文件名、从最终 DMG 重算 SHA-256、验证 Ed25519 v2 清单、只读挂载校验 `Oclix` / `cli/oclix` / `OclixFinderSync` 全架构切片与 Bundle ID/版本号，以及 `Casks/oclix.rb` 双架构 URL 与哈希完全一致。

---

## [1.0.0] - 2026-12-02

### Added / 新增
- **一体化原生 macOS 15+ 架构**：纯 Swift 6 + SwiftUI + AppKit，菜单栏常驻并支持 Dock 图标与主控台窗口切换，中英双语实时热切换。
- **访达右键管理（OclixFinderSync）**：25+ 热门开发/效率应用预设、新建文件模板、常用文件动作、图片/PDF 直出 OCR 与识图翻译联动。
- **截图、标注、贴图与离线 OCR**：ScreenCaptureKit 多屏 HiDPI 框选、统一框选工具条、标注与贴图置顶、Apple Vision 离线识别与智能排版、CLI 与 Raycast 集成。
- **识图与悬停翻译**：框选翻译、单键悬停取词、划词翻译、macOS 15 Apple 离线翻译与本地词典、TTS 朗读、生词本收藏与导出。
- **工程与分发**：可视化权限体检面板、JSON 配置导入导出、Apple Silicon（`arm64`）与通用版（`Universal`）双 DMG 安装包。
