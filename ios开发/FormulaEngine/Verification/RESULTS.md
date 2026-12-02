# 公式源码替换验证记录

> 2026-09-11 续修：正式 package macOS/iOS 测试增至 47 项；手机原文 146 条公式的 584 次模式/颜色绘制通过，实际 App 两类公式入口 146/146。修复 prime+上标、闭合曲面积分、公式内文本粗体/斜体和行间距语义。相关六条公式明暗图已查看。最新证据见 [本轮记录](<旧项目根目录>/问匣/ios开发/tests/results/20260911-formula-scroll-followup/RESULTS.md)，下文 9 月 9 日记录保留为历史。

日期：2026-09-09。范围：ios开发/ 与相关文档、根 workspace。已完成开发版源码替换；尚未完成 SwiftMath 全量视觉对照和真机交互验收。

## 本轮验证

| 验证 | 实际结果 |
| --- | --- |
| 正式 package macOS 测试 | 42 tests，0 failures |
| 正式 package iOS 26.5 模拟器测试 | 42 tests，0 failures，TEST SUCCEEDED |
| 76 条正常样本 × 两种排版 × 黑/白前景 | 304 次绘制通过；有墨迹，四边透明 |
| 8 条非法样本 × 两种排版 | 16 次均拒绝 |
| App Simulator Debug，Xcode 26.6 | BUILD SUCCEEDED |
| App iPhoneOS Release，Xcode 27 beta，无签名 | BUILD SUCCEEDED |
| 源码接入与依赖 | candidate Sources/Tests/Package/Verification 已复核；三个锁文件均无 SwiftMath |
| 视觉观感 | 生成 152 张单式图与 8 张明暗拼图；工具未显示图像，未完成视觉审核 |
| 真机与真实交互 | 已按用户要求安装并启动 Release 开发测试包；用户真机测试待进行，未主动调用模型接口 |

新增测试检查主题白字真实 RGB、透明像素、颜色继承、组合数括号与上下限尺寸、边缘裁切、phantom、转义文本、Unicode 命令边界、字体映射、矩阵 cell、字号/像素预算、关系/函数/负号间距、直接 AST 深度保护、伸缩括号和 brace 标注。Parser 子 agent 的 17 项测试覆盖 dbinom/tbinom、not、符号类别、boldsymbol、textcolor、颜色字面量、array/subarray/alignedat 参数与空列。测试不能替代视觉及整条消息交互验收。

## 完整备份

[本次替换前源码清单](<旧项目根目录>/问匣/backups/20260909-225913-before-reviewed-formula-source-replacement/manifest.json)：130 文件，6,046,785 bytes，SHA-256 全部通过。覆盖完整当前 iOS 源码、资源、工程、脚本、测试和相关文档；排除缓存、临时构建、历史备份。替换前逐文件核对正式文件没有变化。

[旧 SwiftMath 入口源码备份](<旧项目根目录>/问匣/backups/20260909-021428-before-native-formula-replacement/manifest.json) 继续保留。中间快照位于 backups/20260909-184119-before-formula-replacement-confirmation-source。

[本次相对旧备份的变更清单](replacement-manifest.json) 记录新增/修改文件与校验和。恢复时从选定备份还原文件，再处理此次新增且备份不含的 FormulaEngine 文件；不可把旧 SwiftMath 桥接与新模型混用。

## 可复现命令

工作目录：<旧项目根目录>/问匣/ios开发/FormulaEngine。

~~~sh
swift test --scratch-path <旧项目根目录>/问匣/tmp/formula-replacement-review/production-package-build
xcodebuild -scheme WenxiaFormula -destination 'platform=iOS Simulator,id=7FBD2F2E-2235-4B51-8330-ECCD243E1B8F' -derivedDataPath <旧项目根目录>/问匣/tmp/formula-replacement-review/production-ios-tests -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
bash Verification/verify.sh <旧项目根目录>/问匣/tmp/formula-replacement-review/gallery-final
~~~

App 构建工作目录：<旧项目根目录>/问匣。

~~~sh
xcodebuild -project ios开发/Wenxia.xcodeproj -scheme Wenxia -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath tmp/formula-replacement-review/app-debug CODE_SIGNING_ALLOWED=NO build
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer xcodebuild -project ios开发/Wenxia.xcodeproj -scheme Wenxia -configuration Release -destination 'generic/platform=iOS' -derivedDataPath tmp/formula-replacement-review/app-release CODE_SIGNING_ALLOWED=NO build
~~~

## 证据与边界

- [macOS 测试日志](<旧项目根目录>/问匣/tmp/formula-replacement-review/production-package-tests.log)
- [iOS 测试日志](<旧项目根目录>/问匣/tmp/formula-replacement-review/production-ios-tests.log)
- [Simulator Debug 构建日志](<旧项目根目录>/问匣/tmp/formula-replacement-review/app-debug.log)
- [iPhoneOS Release 构建日志](<旧项目根目录>/问匣/tmp/formula-replacement-review/app-release.log)
- [明暗预览第一页](<旧项目根目录>/问匣/tmp/formula-replacement-review/gallery-final/gallery-01.png)（同目录 01～08 页）
- [152 条尺寸/基线记录](<旧项目根目录>/问匣/tmp/formula-replacement-review/gallery-final/report.json)

构建中的既有 ConversationDatabase Sendable 警告未在本轮扩展修改。没有读取真实凭据、调用模型接口或修改 ios发布/、安卓开发/。图像工具不可见是本轮未取得视觉证据的原因；不能把像素边缘通过或生成 PNG 写成排版全面正确。剩余兼容与产品任务见《公式解析》§23.6。

## 真机安装记录（2026-09-09T23:49:35+08:00）

用户明确要求安装供测试。使用 Xcode 27 beta 对同一源码进行 Release 签名构建，BUILD SUCCEEDED，codesign 校验通过。已成功覆盖安装到 <设备名>（iPhone 14 Pro Max）并启动 local.wenxia.app，显示名“开发测试”。没有卸载 App 或清除数据，也没有为安装再次修改 Swift 源码。

安装前重新核验两个完整源码备份：旧引擎 116 文件、最新备份 130 文件的 SHA-256 全部通过；当前文件与替换清单一致。正式源码、工程、三个依赖锁文件及最终 App 的资源/符号检查均未发现 SwiftMath 和旧兼容层。新 parser 中 colorbox/fcolorbox 的语法识别属于自有引擎功能，不是旧库残留。

[安装记录](<旧项目根目录>/问匣/ios开发/FormulaEngine/Verification/device-installation.json)；[签名构建日志](<旧项目根目录>/问匣/tmp/formula-replacement-review/device-release-build.log)。安装和启动成功不等于所有公式与交互已经验收；最终视觉和真实操作由此次手机测试确认。
