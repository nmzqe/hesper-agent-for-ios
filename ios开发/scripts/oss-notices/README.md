# 开源声明的生成脚本（问题清单第 114 条）

App 里"设置 → 开源声明"用的 `Wenxia/Resources/OpenSourceNotices/`（`notices.json` + 每项一个文件夹）由这几个脚本生成。2026-10-30 第一次生成。
以后加库、升级库，要重新跑一遍，再按 `check-licenses-online` 的规矩核对。

先建一个空的下载目录 `D`（下载的东西都是外来数据，只读不跑），按顺序跑，脚本一律用 `python3 -I`：

1. `1-fetch.py D Wenxia/Resources/JSLibraries`：从 npm 官方下载 11 个 JS 库，核对注册表的校验值，确认 App 里的文件和官方包里的逐字节相同（先把 `D/meta/<名字>.json` 下好：`curl https://registry.npmjs.org/<名字>`）。
2. `2-paths.py D`：从各库官方包里的 source map（docx 从打包文件里的路径注释）找出打包进去的小库。
3. `3-resolve.py D`：定小库的版本。docx、mathjs、jszip 用发布时官方仓库的 package-lock.json，pdf-lib 用包里自带的 yarn.lock，chart.js 用 source map 路径里的版本；exceljs 4.4.0 没有锁定文件，按依赖范围推定（发布日以前、符合范围的最高版本），页面上会写明是推定的。锁定文件先下到 `D/lock/`。
4. `4-texts.py D`：下载每个小库的官方包，核对校验值，取出许可证、NOTICE 等文件；包里没有的取 README 里写许可证的那一节。
5. `5-build.py D <输出目录>`：生成清单和文件夹。Swift 库（`D/swift/`：swift-markdown、swift-cmark，2.0 起加了 SSH 用的 swift-nio-ssh、swift-nio、swift-crypto、swift-atomics、swift-collections）、Emscripten 和 musl（`D/emscripten/`）的原文按脚本里写的地址从官方仓库下载。
6. `6-js-341.py D <输出目录> [Wenxia/Resources/JSLibraries]`（第 341 条，2026-12-14）：补上画图、游戏用的 three、d3、matter-js、qrcode-generator，打 three 用的 esbuild，和 d3 打包进去的 32 个小库（版本按 d3 v7.9.2 标签的 pnpm-lock.yaml）。跑完 5 再跑，已有的同名项先拿掉再加。要先下的两份原文写在脚本开头。three 新版只发 ES 模块：用 esbuild 把官方包里的 `build/three.core.js`、`build/three.module.js`、`examples/jsm/controls/OrbitControls.js` 原样打成一个带全局 `THREE` 的文件（`--bundle --format=iife --global-name=THREE --minify --legal-comments=inline --target=safari16`，入口两行：`export * from 'three'` 和导出 OrbitControls），文件头写着怎么打的；其他三个是官方包里现成的文件，脚本核对逐字节相同。

规则（用户 10-30 定："有要求的就写 没有要求或者注明的就不管"）：只收许可证要求附声明的。公有领域（SQLite，以及 Emscripten 里的 dlmalloc）、Apache-2.0 带 LLVM 例外的编译器运行库（compiler-rt）不列。
