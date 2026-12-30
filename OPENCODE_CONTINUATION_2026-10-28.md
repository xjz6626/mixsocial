# 2026-10-28 会话续接与交付记录（含 10-29 真机实测）

后续搜索与缓存续读优化已生成新包，342 项 Flutter 测试通过，当前设备未连接。最新构建信息见 [2026-10-29 后续优化记录](READING_OPTIMIZATION_2026-10-29.md)。本文件保留首轮真机实测及当时安装包的历史证据。

会话：`ses_e7ed77231ffeYUuhAQ1XnzHMHG`。工作区：`/Users/huakaifugui/Workspace/mixsocial`。
本轮开始核对到 HEAD 为 `e55568b`，有 68 个已修改文件、4 个未跟踪文件，均作为已有工作保留。
本轮没有 reset/clean/checkout 覆盖、stash、commit、push、tag 或 release，没有更改全局配置或读取账号凭据。

上一阶段的 **324 项测试与旧 APK** 是历史记录。本轮完成了针对当前源码的审查、缺陷复现与修复，重新运行检查，最终 **333 项 Flutter 测试通过**，并重新构建、校验 AAR 和 APK。

2026-10-29 连接 Pixel 6 Pro 后继续实际操作，验证看图、导航、评论和生命周期，并修复真机发现的贴吧楼中楼预览作者缺失。修复后的 AAR/APK 已重新构建并覆盖安装；手机内 `base.apk` 的 SHA-256 与下方最终产物一致。小红书和知乎搜索仍有未通过的真实数据链路，不能将本次实测理解为全平台功能全部验收。

## 实现审查与本轮修复

| 范围 | 实际复现 | 修复及验证 |
| --- | --- | --- |
| 图片预取与原生回退 | 待完成的预取被查看器复用后，前两个原生候选失败即退出，第三个可用原生候选和无 Referer 回退都未执行。监督方提供的外部复现先重跑失败；仓库内两项回归同样失败。 | `network_media.dart` 将正在进行的缓存项记录为请求对象。正式查看加入预取时登记一次完整加载器；预取失败后，所有查看器共享同一个完整回退 Future。正式加载自身失败不再次启动完整流程。外部复现和仓库回归均通过。 |
| 搜索筛选的阅读位置 | 滚动到 900 后将小红书排序改为“最新”，新筛选仍停在 900，未恢复其独立位置。 | `home_screen.dart` 在应用筛选前记录旧位置，递增导航版本，完成后只恢复仍有效的当前会话。测试验证新筛选从顶部开始、重置后返回原来的 900。 |
| 评论弹窗与目标 | 800×400 横屏中长按子回复，菜单底部溢出 55 像素。 | `detail_screen.dart` 的评论操作菜单使用可滚动内容和安全区域，允许按可用高度展开。回归验证无布局异常，复制引用仍是选中的子回复，且没有发送评论。 |

图片部分还审查了缩放/翻页手势、已知与未知尺寸长图、原生解码预算、尺寸回调和缓存清理；相关既有回归在本轮全量执行中通过。首页检查了来源/频道/关注模式切换、迟到响应、页面销毁和重新创建时的位置恢复。评论检查了回复对象、草稿键、弹窗滚动控制器所有权，以及未完成点赞请求返回主帖后的状态同步。

10-28 续接审查修改的应用源码为：

- `mobile/lib/src/network_media.dart`
- `mobile/lib/src/home_screen.dart`
- `mobile/lib/src/detail_screen.dart`

回归整合到 `mobile/test/media_cache_test.dart`、`mobile/test/home_navigation_test.dart`、`mobile/test/comment_like_test.dart`。共新增 9 项测试：图片 7 项、搜索筛选位置 1 项、横屏评论引用 1 项。

图片测试验证第三候选、无 Referer 回退、两个查看器共享一次完整加载、成功预取复用、普通失败有界结束、接续回退耗尽有界结束、无查看器时预取仍最多两个候选，以及旧请求完成不会覆盖或移除清理后新建的缓存请求。原有缓存复用和清理测试继续通过；`clear` 的代际与 `evict` 的请求身份保护保留。

## 失败、修复与执行结果

| 检查 | 10-28 续接阶段实际结果 |
| --- | --- |
| 监督方提供的外部预取复现 | 修复前失败：只调用前两个候选；修复后 1 项通过。外部文件保持原样。 |
| 初次执行新增回归的三个测试文件 | 24 项通过、4 项失败，分别为第三候选、无 Referer 回退、搜索筛选位置、横屏评论菜单。按失败证据修复。 |
| 修复后的六文件定向回归 | 56 项通过。随后已加入的 `promoted recovery exhausted` 在最终全量检查中通过，未将其计入此前的 56 项。 |
| 首次收尾 analyze | 两条 `curly_braces_in_flow_control_structures`，位于两个测试文件；该次命令停在 analyze，未执行后面的全量测试。补齐括号后重新执行。 |
| 最终 `flutter analyze --no-pub` | `No issues found!` |
| 最终 Flutter 全量测试 | `333: All tests passed!`，包含回退耗尽测试。 |
| Go 全量 test/vet/build | 当时执行并通过，部分测试使用 Go 缓存。10-29 修改 Go 后重新执行，结果见真机章节。 |
| `git diff --check` | 通过。 |
| 双架构 AAR | 本轮重新构建成功。 |
| Release APK | 本轮在最终应用源码确定后重新构建成功，Gradle 记录 38.3 秒；采用可追踪后台进程，没有按 60 秒强杀。 |
| APK 校验 | 签名、包名、版本和 ARM64/x86_64 架构均通过；SHA-256 见下方。 |
| `adb devices` | 10-28 检查时无设备；10-29 已连接并完成安装与实测。 |

监督方在本轮续接过程中观察到两次服务端 API 403，中断位置包括加入测试后、定向回归及 lint 收尾阶段。这些属于会话调用中断，未记为 Flutter/Go 测试失败，也不与模拟图片请求失败混为一谈。中断前的代码与测试均保留并继续完成。

## 执行命令与环境

Flutter 命令在 `mobile/` 执行，Go、AAR 和 APK 校验命令在仓库根目录执行。

```bash
# 监督方提供的外部复现：先失败，修复后用同一命令通过
/Users/huakaifugui/.local/share/flutter/bin/flutter test --no-pub "/Users/huakaifugui/Documents/Codex/2026-10-28/referenced-chatgpt-conversation-this-is-an-2/work/opencode-resume/prefetch_fallback_probe_test.dart" --reporter expanded

# 初次三个文件回归，复现四项失败
/Users/huakaifugui/.local/share/flutter/bin/flutter test --no-pub test/media_cache_test.dart test/home_navigation_test.dart test/comment_like_test.dart --reporter expanded

# 修复后定向回归，56 项通过
/Users/huakaifugui/.local/share/flutter/bin/flutter test --no-pub test/media_cache_test.dart test/media_preview_test.dart test/network_media_test.dart test/home_navigation_test.dart test/comment_like_test.dart test/detail_reading_test.dart --reporter expanded

# 最终静态分析及全量测试
/Users/huakaifugui/.local/share/flutter/bin/flutter analyze --no-pub
/Users/huakaifugui/.local/share/flutter/bin/flutter test --no-pub --reporter expanded

# Go 检查
go test ./...
go vet -buildvcs=false ./...
go build -buildvcs=false ./cmd/mixsocial
git diff --check
```

构建时通过 `env` 为子进程临时设置环境，没有修改全局配置：

| 变量/工具 | 路径 |
| --- | --- |
| `JAVA_HOME` | `/opt/homebrew/Cellar/openjdk@17/17.0.21.0.2/libexec/openjdk.jdk/Contents/Home` |
| `ANDROID_HOME` | `/opt/homebrew/share/android-commandlinetools` |
| `ANDROID_NDK_HOME` | `/opt/homebrew/share/android-commandlinetools/ndk/28.2.13676358` |
| PATH 补充项 | 上述 JDK 的 `bin`、`/Users/huakaifugui/go/bin`、`/Users/huakaifugui/.local/share/flutter/bin` |

```bash
# 根目录；已传入上表环境
bash mobile/scripts/build_go_core.sh

# mobile/；已传入上表环境，后台运行并跟踪日志
/Users/huakaifugui/.local/share/flutter/bin/flutter build apk --release --no-pub --target-platform android-arm64,android-x64

# 根目录；已传入 JDK/Android 环境
bash mobile/scripts/verify_android_apk.sh
/opt/homebrew/share/android-commandlinetools/build-tools/36.0.0/apksigner verify --print-certs mobile/build/app/outputs/flutter-apk/app-release.apk
shasum -a 256 mobile/packages/mixsocial_core/android/libs/mobilecore.aar
/opt/homebrew/share/android-commandlinetools/platform-tools/adb devices

# mobile/build/app/outputs/flutter-apk/
shasum -a 256 -c app-release.apk.sha256
```

本机日志：最终 analyze/全量测试输出为 `/Users/huakaifugui/.local/share/opencode/tool-output/tool_182640217001U8jpqMcrwv7TXf`；10-28 APK 构建日志为 `/var/folders/wb/mflq7j712bnbjqyzcb2sppvr0000gn/T/opencode/mixsocial-continuation-apk-build.log`。10-29 重建日志及截图另已归档，见下方。这些工具临时文件可能被清理，本报告保留命令和结果以便重现。

## 2026-10-29 Pixel 6 Pro 真机实测

设备为 Pixel 6 Pro，Android 16 / API 36，竖屏截图 1440×3120。保留原有应用数据，未清除登录状态。首次 `adb install -r` 的增量安装出现 `INSTALL_PARSE_FAILED_NOT_APK`，随后自动回退到流式安装并成功；修复后使用 `--no-incremental -r`，直接流式安装成功。未执行真实账号点赞、关注、发帖、评论或发送分享。

| 实测项目 | 观察与结果 | 关键截图标签或日志（截图附 XML/PNG） |
| --- | --- | --- |
| 首页真实加载 | 三站均返回数据；最终安装包一次启动为贴吧 12、小红书 32、知乎 6，整批 2831ms。属于本次网络样本，不是性能基准。 | `final-home`、`final-device-logcat.txt` |
| 单图与长图 | 双击、双指放大、放大平移、复原、短拖复位、下拉退出成功；长图可向下阅读，工具栏显隐不移动图片。 | `gallery-double-zoom`、`gallery-pinch-zoomed`、`gallery-short-dismiss`、`long-middle`、`long-chrome-hidden`、`long-bottom` |
| 多图 | 点第二张直接进入 2/2；横滑到 1/2，放大后拖动保持 1/2，复原后可翻到 2/2；点缩略图切回第一张。 | `multi-selected-second`、`multi-first`、`multi-zoom-pan`、`multi-second-again`、`multi-thumbnail-first` |
| 系统保存与分享 | Android 文件保存窗口实际保存 JPEG，Download 中文件大小 130250 bytes；系统分享面板显示图片和目标，未选择目标发送。保存入口实测为文件选择器，不是直接写入相册。 | `image-save-result`、`image-share-result` |
| 首页与搜索位置 | 推荐→热榜→推荐、贴吧 Flutter 搜索→首页→搜索，返回后可见标签、坐标与选中状态一致；XML 比较通过。 | `home-recommend-position` / `home-recommend-restored`、`search-tieba-position` / `search-position-restored` |
| 正文与评论图 | 正文可向下读到评论；评论栏吸顶。点某条评论第二张图片进入独立 2/2 画廊，可翻页并回到原评论位置。 | `detail-comments`、`comments-reading`、`comment-gallery-second`、`comment-gallery-return` |
| 楼中楼 | 5 条回复可就地展开；6 条回复进入弹窗，向上拖动增高并滚动，下拉可关闭，主帖仍在同一楼层。子回复打开的草稿预览显示该回复作者和内容。 | `inline-replies-expanded`、`floor-sheet-open`、`floor-sheet-scrolled`、`floor-child-reply-target`、`floor-sheet-small` |
| 横屏 | 长按评论菜单完整显示，未出现溢出；旋转回竖屏后可见评论文本与坐标一致。测试后恢复原 `free` / `accelerometer_rotation=1` / `user_rotation=0`。 | `comment-actions-landscape`、`comments-rotation-return` |
| 后台与进程重启 | 切后台再回前台，搜索内容和位置一致。强制停止后启动，先展示缓存的非顶部区域，但有约 182 物理像素布局差异，随后推荐请求替换了卡片；未将其记为重启后精确卡片锚点恢复。 | `background-resumed`、`home-before-restart`、`home-after-restart`、`home-restart-settled` |

### 真机发现并修复：楼中楼预览作者缺失

同一贴吧帖子中，未展开的子回复显示“：是量子地平线的0.49…”，回复草稿标题仅为“回复”；就地展开后才出现作者 `truewc`。`decodePostsResponse` 已使用响应用户表补全主评论作者，却没有为 `post.Replies` 做相同处理。

新增 `TestDecodePostsResponseResolvesPreviewReplyAuthors`，先复现 `ID=84` 存在但姓名、头像、主页为空的失败。随后在 `internal/source/tieba/provider.go` 按每条预览回复的作者 ID 查用户表，补齐完整作者；不借用父评论或其他回复的作者。测试同时验证已有内嵌作者、未知作者和回复目标/正文保持正确。

定向测试由失败转为通过，随后 `go test ./...`、`go vet -buildvcs=false ./...`、`go build -buildvcs=false ./cmd/mixsocial`、`gofmt -d` 和 `git diff --check` 通过。此次未改 Dart，沿用已通过的 analyze 和 333 项 Flutter 全量结果，没有重复执行。双架构 AAR 和 APK 再次构建、签名/包名/架构校验通过，APK Gradle 构建记录 19.7 秒。

最终包覆盖安装后重新打开同一帖子，**未展开预览直接显示正确作者**，点回复显示“回复 truewc”和对应子回复正文：证据为 `fixed-comments-preview`、`fixed-reply-target`。该修复已在实际数据上验证，不只依赖模拟测试。

```bash
# 仓库根目录：先失败、修复后用同一命令通过
go test ./internal/source/tieba -run '^TestDecodePostsResponseResolvesPreviewReplyAuthors$' -count=1
go test ./...
go vet -buildvcs=false ./...
go build -buildvcs=false ./cmd/mixsocial
gofmt -d internal/source/tieba/provider.go internal/source/tieba/provider_test.go

# 使用上文相同构建环境和双架构构建命令，随后覆盖安装
/opt/homebrew/share/android-commandlinetools/platform-tools/adb -s 1C141FDEE00BU9 install --no-incremental -r mobile/build/app/outputs/flutter-apk/app-release.apk
/opt/homebrew/share/android-commandlinetools/platform-tools/adb -s 1C141FDEE00BU9 shell am start -n com.xjz.mixsocial/.MainActivity
```

### 未通过项目、日志与内存边界

- 搜索 `Flutter`：贴吧返回 18～19 条；小红书默认筛选返回空，改“最新”显示“平台数据暂时不可用”，重置后仍为空；知乎搜索失败。最终包再次观察到小红书空结果和知乎失败。首页三站有数据，不代表这两条搜索链路可用。检查了小红书导航、筛选和数据等待实现，但未确定根因；没有按猜测修改。小红书不同筛选下的非零滚动恢复仍只有自动化验证。
- 保存的 4 份应用 PID 日志未发现 `FATAL EXCEPTION`、`Unhandled Exception`、`EXCEPTION CAUGHT`、`OutOfMemoryError`、`Fatal signal` 或本包 ANR 标记。该结论仅覆盖日志留存窗口。曾发生测试辅助 `app_process` 输入工具的 NPE，修正为 `InputManagerGlobal` 后双指注入成功；不是 Mixsocial 进程崩溃。其他应用/代理日志不计入本应用结果。
- 设备一度显示系统防误触遮罩，用户解除并解锁后继续测试；不是应用卡死。
- 内存采样见下表。看图后 Graphics 和 PSS 明显增加，样本涉及不同进程、页面与缓存状态；不能据此认定泄漏，也不能宣称持续内存验收通过。

| 采样阶段 | PID | TOTAL PSS (KB) | TOTAL RSS (KB) | Graphics (KB) |
| --- | --- | --- | --- | --- |
| 早期手势测试后 | 24406 | 204016 | 400888 | 10368 |
| 连续看图、评论和旋转后 | 24406 | 576679 | 768628 | 357716 |
| 重启后 | 4899 | 395079 | 589956 | 215112 |
| 最终安装包复测后 | 6244 | 514878 | 712152 | 312908 |

### 证据归档

201 个截图、UI XML、应用 PID 日志、内存快照、构建/校验日志和校验清单已保存在本机归档（122270443 bytes）：

`/Users/huakaifugui/Documents/Codex/2026-10-28/referenced-chatgpt-conversation-this-is-an-2/work/opencode-resume/device-validation-2026-10-29.zip`

归档经 `unzip -tq` 完整性检查通过。文件统一使用 `mixsocial-` 前缀。`mixsocial-device-manifest.json` 记录最终源码、AAR/APK 与手机内安装包的摘要、方向设置复原、4 组 UI 标签/坐标比较结果和应用日志异常标记计数。`mixsocial-device-aar-build.log`、`mixsocial-device-apk-build.log`、`mixsocial-device-verify-build.log` 对应最终构建。临时原件仍在 `/var/folders/wb/mflq7j712bnbjqyzcb2sppvr0000gn/T/opencode/`。

## 首轮真机实测产物（历史）

| 项目 | 结果 |
| --- | --- |
| APK | `mobile/build/app/outputs/flutter-apk/app-release.apk` |
| 版本 | `0.3.1+4`，包名 `com.xjz.mixsocial` |
| 大小/架构 | 74253572 bytes（约 74.3 MB）；`arm64-v8a`、`x86_64` |
| SDK | minSdk 24、targetSdk 36、compileSdk 37 |
| 签名 | APK v2 验证通过；`C=US, O=Android, CN=Android Debug`，用于本机安装预览 |
| APK SHA-256 | `53707f3270e8ab50a39e65a31eb692505fbe19438080eef46038b68a4ae09c9c` |
| AAR | `mobile/packages/mixsocial_core/android/libs/mobilecore.aar`，ARM64/x86_64 |
| AAR SHA-256 | `7c4cf1b6536c7bdbbd299549ce019f9582144ddf3281a10c9261dc017ae5ac9e` |

首轮实测收尾时，校验文件与该 APK 同步且检查通过，手机内 `base.apk` 摘要与该包相同。此后继续进行了搜索与缓存续读优化，当前构建目录及校验文件已更新；上表 `53707f32…` 仅用于核对首轮真机证据，最新文件摘要见文首链接。

## 尚未验收

- 小红书/知乎上述搜索链路、小红书筛选的非零位置恢复、长时间内存趋势尚未通过真机验收。重启后的推荐内容会刷新，不保证精确卡片锚点恢复。
- 以上是本次具体样本的实测；未覆盖每个平台的全部正文和楼中楼子回复图片、GIF/视频或所有系统分享目标。自动化通过不能替代这些真实样本。
- 没有执行真实账号点赞、关注、发帖、评论等写操作；真实账号互动成功率尚未验收。
- TiebaLite 沿用既有功能对照记录，本轮没有重新下载其源码；评论作者等级与 IP 属地没有新增未经验证的映射。

本轮限定范围内没有剩余的自动化测试或构建失败。历史规划未因本轮收尾而被批量标为完成。
