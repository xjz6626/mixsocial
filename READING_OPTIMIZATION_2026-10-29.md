# 2026-10-29 搜索与缓存续读优化

本轮在上一轮真机记录基础上继续处理搜索误报空结果、筛选时序和重启后内容替换。原有工作区修改全部保留，没有提交、推送或发布。

## 行为变化

| 场景 | 原行为与证据 | 本轮行为 |
| --- | --- | --- |
| 小红书搜索刚打开 | 官网初始 HTML 的 `search.state=auto`、`feeds=[]`、`hasMore=true`、`firstEnterSearchPage=true`。原解析器立即将其转成空列表且 `hasMore=false`，终止等待。新增回归先复现该失败。 | 专用搜索解析器等待查询对应的页面就绪；初始化、加载中和旧查询的列表不会被当作最终结果。 |
| 官网要求登录 | 官网搜索组件会先检查登录，未登录则打开登录框；原解析器仍可能返回零结果。新增回归先复现缺少登录错误标记。 | 检测可见登录框并返回明确的登录要求，经现有错误分类展示。隐藏的登录框不阻止正常结果。 |
| 筛选控件尚未出现 | 页面完成回调后立即寻找筛选入口，控件稍晚挂载就会被判失败。 | 非默认筛选先等待初始搜索状态；对筛选入口和面板进行有界等待，打开一次后不重复触发开关。 |
| 搜索确实为空或失败 | 之前未区分网页占位、真实空结果和失败状态。 | 明确结束或官网空结果视图才返回空列表；失败状态转成错误；已就绪的正常结果和后续分页继续使用既有映射。 |
| 重启继续阅读 | 恢复缓存后立即刷新，推荐请求完成时替换了正在看的内容。新增启动回归先复现缓存列表被 `recommend` 新列表覆盖。 | 缓存存在且保存位置大于零时先保留原列表；用户主动刷新再获取新推荐。没有缓存或保存位置在顶部时仍自动刷新。 |
| 读完缓存内容 | 缓存没有网页分页游标，原列表尾部只显示“已经到底了”。 | 展示“已读完上次保留的内容”和“刷新获取新内容”，点击回顶并刷新。首页/搜索往返仍保留缓存阅读位置。 |

恢复缓存时移除了插在列表顶部的临时更新说明，避免这条额外内容改变恢复后的卡片布局。缓存长度、屏幕尺寸和媒体解码布局仍会影响像素级恢复，不承诺跨不同布局恢复到完全相同坐标。

## 官网证据

本轮通过公开网页读取了以下内容，未读取账号凭据或调用真实账号写接口：

- [Flutter 搜索页](https://www.xiaohongshu.com/search_result?keyword=Flutter&source=web_explore_feed)：初始搜索状态如上；页面 CSS 包含 `.search-empty-wrapper`。
- [搜索组件公开脚本](https://fe-static.xhscdn.com/formula-static/xhs-pc-web/public/resource/js/async/Search.6e28756e.js)：挂载后先等待用户状态，未登录则打开登录框并返回，已登录才触发搜索。

这证明原解析逻辑存在误判，但不能据此断言上一轮手机上的所有小红书失败都只有这一个原因。真实登录态、官网控件版本、网络与平台验证仍需真机复测。

## 修改范围

- `mobile/lib/src/xhs_scripts.dart`：增加带查询身份、加载/空结果/登录状态检查的搜索解析器。
- `mobile/lib/src/xhs_web_source.dart`：接入搜索解析器，等待筛选入口，将脚本错误标记转为固定错误消息。
- `mobile/lib/src/app.dart`、`app_controller.dart`：启动时根据缓存与保存位置决定续读或刷新；会话变化后不再执行过期的启动决定。
- `mobile/lib/src/home_screen.dart`：缓存列表底部的主动刷新入口。
- `mobile/test/xhs_scripts_test.dart`、`xhs_web_source_test.dart`、`home_navigation_test.dart`：本轮新增 9 项回归。
- `mobile/pubspec.yaml` / `pubspec.lock`：已锁定的 `webview_flutter_platform_interface 2.15.1` 改为显式测试依赖，用于模拟 WebView；没有升级运行时包版本。

## 实际验证

1. 初始两个测试文件：17 项通过、3 项失败，分别为 SSR 空列表误判、登录要求丢失、启动覆盖缓存。修复后原两文件 20 项通过。
2. 增加正常结果、真实空结果、失败、旧查询、隐藏登录框、筛选时序和无缓存启动覆盖后，首次四文件检查 37 项通过，1 项因测试清理时试图将 WebView 平台重置为 null 失败；业务断言通过。按插件非空约束修复测试清理。
3. 最终 `flutter analyze --no-pub`：无问题。
4. 最终 `flutter test --no-pub --reporter expanded`：**342 项全部通过**。
5. `git diff --check`：通过。
6. Release APK 构建成功（Gradle 31.6 秒），v2 签名、包名、版本、ARM64/x86_64 校验通过。

本轮未修改 Go 或 Android 原生源码；沿用上一轮已通过 Go test/vet/build 并在真机确认的双架构 AAR，不重复执行无关检查。

```bash
# mobile/ 中执行
/Users/huakaifugui/.local/share/flutter/bin/flutter pub get --offline
/Users/huakaifugui/.local/share/flutter/bin/flutter test --no-pub test/xhs_scripts_test.dart test/home_navigation_test.dart --reporter expanded
/Users/huakaifugui/.local/share/flutter/bin/flutter test --no-pub test/xhs_web_source_test.dart test/xhs_scripts_test.dart test/home_navigation_test.dart test/manual_refresh_test.dart --reporter expanded
/Users/huakaifugui/.local/share/flutter/bin/flutter analyze --no-pub
/Users/huakaifugui/.local/share/flutter/bin/flutter test --no-pub --reporter expanded
/Users/huakaifugui/.local/share/flutter/bin/flutter build apk --release --no-pub --target-platform android-arm64,android-x64

# 根目录中执行；构建/校验通过子进程环境指定原有 JDK 17 与 Android SDK
bash mobile/scripts/verify_android_apk.sh
git diff --check
/opt/homebrew/share/android-commandlinetools/platform-tools/adb devices
```

全量 analyze/测试日志：`/Users/huakaifugui/.local/share/opencode/tool-output/tool_185b7cc38001WnTjFIBcmJc1jS`。
构建/校验日志位于 `/var/folders/wb/mflq7j712bnbjqyzcb2sppvr0000gn/T/opencode/`，前缀 `mixsocial-reading-`。

## 最新安装包

| 项目 | 结果 |
| --- | --- |
| 文件 | `mobile/build/app/outputs/flutter-apk/app-release.apk` |
| 版本 | `0.3.1+4`，`com.xjz.mixsocial` |
| 架构/大小 | ARM64 / x86_64，约 74.3 MB |
| 签名 | 本机 Android Debug 预览签名，v2 校验通过 |
| APK SHA-256 | `34395f03d58e598762673541bf67f5351b720bf2f74e93b0074b85cde39db9c9` |
| 复用 AAR SHA-256 | `7c4cf1b6536c7bdbbd299549ce019f9582144ddf3281a10c9261dc017ae5ac9e` |

`app-release.apk.sha256` 已同步。当前 APK 文件已替换上一轮实测产物，手机是否已安装不能仅凭版本号判断。

## 真机状态与后续验证

本轮多次 `adb devices` 均只有标题，没有连接设备，因此本轮新包尚未安装、没有新增真机通过记录。上一轮已安装与实测的包摘要为 `53707f3270e8ab50a39e65a31eb692505fbe19438080eef46038b68a4ae09c9c`，详见[上一轮实测报告](OPENCODE_CONTINUATION_2026-10-28.md)。

重新连接后重点复测：

- 小红书默认搜索与“最新”筛选，确认正常数据、真实空结果或登录/验证要求的实际表现。
- 首页读到非顶部后退出重启，确认原内容保留；点击列表末尾刷新，再确认新内容正常加载。
- 知乎搜索仍有上一轮失败记录，当前没有新的接口/账号证据，不将其标记为修复。
- 持续看图后的内存趋势仍待真机分析；本轮没有将缓存续读行为改进描述为已测量的内存降幅。
