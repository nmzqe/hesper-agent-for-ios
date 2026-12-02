# 第三方开源组件与致谢 / Third-party notices

Hesper 用到了下面这些开源项目。感谢它们的作者和维护者，没有这些项目就没有这个 App。

Hesper uses the open-source projects listed below. Thanks to their authors and maintainers.

- 每个组件按它自己的许可证使用，不受本仓库的 GPL-3.0 改变。
- 许可证和版权声明原文在 `ios开发/Wenxia/Resources/OpenSourceNotices/`（每个组件一个文件夹）和 `ios开发/Wenxia/Resources/Legal/licenses/`；App 里「设置 → 开源声明」也能看到同一份。
- 这份清单由 `ios开发/Wenxia/Resources/OpenSourceNotices/notices.json`（2026-10-30 更新）生成，共 141 个组件。
- 用到的许可证都是宽松许可证（Apache-2.0、MIT、BSD-2-Clause、BSD-3-Clause、ISC、NCSA、Zlib），按自由软件基金会（FSF）的许可证列表，都能和 GPL-3.0 一起使用。

## 应用程序（2）

App 本体直接用到的 Swift 包。

| 名称 | 版本 | 许可证 | 用途 | 版权 | 原文 |
| --- | --- | --- | --- | --- | --- |
| [swift-markdown](https://github.com/swiftlang/swift-markdown) | 0.8.0 | Apache-2.0 | Markdown 解析 | Copyright (c) 2021 Apple Inc. and the Swift project authors | [LICENSE.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/swift-markdown-0.8.0/LICENSE.txt)、[NOTICE.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/swift-markdown-0.8.0/NOTICE.txt) |
| [swift-cmark（cmark-gfm）](https://github.com/swiftlang/swift-cmark) | 0.8.0 | BSD-2-Clause（部分文件为 MIT） | Markdown 解析 | Copyright (c) 2014, John MacFarlane Copyright (C) 2012 Vicent Martí (C) 2009 Public Software Group e. V., Berlin, Germany. Copyright (c) 2013 Karl Dubost | [COPYING](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/swift-cmark-0.8.0/COPYING) |

## JavaScript 库（11）

App 里内置的 JavaScript 库（在断网沙箱里运行，给 Agent 模式算数据、画图、读写文件用）。

| 名称 | 版本 | 许可证 | 用途 | 版权 | 原文 |
| --- | --- | --- | --- | --- | --- |
| [mathjs](https://www.npmjs.com/package/mathjs/v/15.2.0) | 15.2.0 | Apache-2.0 | 数学计算 | Copyright (C) 2013-2026 Jos de Jong <wjosdejong@gmail.com> | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/mathjs-15.2.0/LICENSE)、[NOTICE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/mathjs-15.2.0/NOTICE) |
| [chart.js](https://www.npmjs.com/package/chart.js/v/4.5.1) | 4.5.1 | MIT | 图表绘制 | Copyright (c) 2014-2024 Chart.js Contributors | [LICENSE.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/chart.js-4.5.1/LICENSE.md) |
| [simple-statistics](https://www.npmjs.com/package/simple-statistics/v/7.12.1) | 7.12.1 | ISC | 统计计算 | Copyright (c) 2014, Tom MacWright | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/simple-statistics-7.12.1/LICENSE) |
| [papaparse](https://www.npmjs.com/package/papaparse/v/5.7.0) | 5.7.0 | MIT | CSV 读写 | Copyright (c) 2015 Matthew Holt | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/papaparse-5.7.0/LICENSE) |
| [exceljs](https://www.npmjs.com/package/exceljs/v/4.4.0) | 4.4.0 | MIT | Excel 文件读写 | Copyright (c) 2014-2019 Guyon Roche | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/exceljs-4.4.0/LICENSE) |
| [docx](https://www.npmjs.com/package/docx/v/9.10.0) | 9.10.0 | MIT | Word 文件生成 | Copyright (c) 2016 Dolan | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/docx-9.10.0/LICENSE) |
| [pptxgenjs](https://www.npmjs.com/package/pptxgenjs/v/4.0.1) | 4.0.1 | MIT | PowerPoint 文件生成 | Copyright (c) 2015-2022 Brent Ely | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/pptxgenjs-4.0.1/LICENSE) |
| [pdf-lib](https://www.npmjs.com/package/pdf-lib/v/1.17.1) | 1.17.1 | MIT | PDF 处理 | Copyright (c) 2019 Andrew Dillon | [LICENSE.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/pdf-lib-1.17.1/LICENSE.md) |
| [jszip](https://www.npmjs.com/package/jszip/v/3.10.1) | 3.10.1 | MIT（原许可为 MIT 或 GPL-3.0-or-later，本应用选用 MIT） | ZIP 文件读写 | Copyright (c) 2009-2016 Stuart Knightley, David Duponchel, Franz Buchinger, António Afonso copyright on the Program, and are irrevocable provided the stated | [LICENSE.markdown](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/jszip-3.10.1/LICENSE.markdown) |
| [sql.js](https://www.npmjs.com/package/sql.js/v/1.14.2) | 1.14.2 | MIT | SQLite 数据库读写 | Copyright (c) 2017 sql.js authors (see AUTHORS) Copyright 2017 Ryusei Yamaguchi | [AUTHORS](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/sql.js-1.14.2/AUTHORS)、[LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/sql.js-1.14.2/LICENSE) |
| [js-yaml](https://www.npmjs.com/package/js-yaml/v/4.3.2) | 4.3.2 | MIT | YAML 读写 | Copyright (C) 2011-2015 by Vitaly Puzrin | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/js-yaml-4.3.2/LICENSE) |

## 编译工具链（2）

编译 sql.js 时带进来的工具链代码。

| 名称 | 版本 | 许可证 | 用途 | 版权 | 原文 |
| --- | --- | --- | --- | --- | --- |
| [Emscripten](https://github.com/emscripten-core/emscripten) | 5.0.0 | MIT 或 NCSA | 随 sql.js 1.14.2 | Copyright (c) 2010-2014 Emscripten authors, see AUTHORS file. Copyright Joyent, Inc. and other Node contributors. All rights reserved. | [AUTHORS](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/emscripten-5.0.0/AUTHORS)、[LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/emscripten-5.0.0/LICENSE) |
| [musl libc](https://musl.libc.org) | 随 Emscripten 5.0.0 | MIT | 随 sql.js 1.14.2 | Copyright © 2005-2020 Rich Felker, et al. Copyright © 1993,2004 Sun Microsystems or Copyright © 2003-2011 David Schultz or Copyright © 2003-2009 Steven G. Kargl or | [COPYRIGHT](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/musl-emscripten-5.0.0/COPYRIGHT) |

## 随附依赖（126）

上面这些 JavaScript 库打包时一起带进来的依赖。

| 名称 | 版本 | 许可证 | 被谁带进来 | 原文 |
| --- | --- | --- | --- | --- |
| [@babel/runtime](https://www.npmjs.com/package/@babel/runtime/v/7.28.6) | 7.28.6 | MIT | mathjs 15.2.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/babel-runtime-7.28.6/LICENSE) |
| [@fast-csv/format](https://www.npmjs.com/package/@fast-csv/format/v/4.3.5) | 4.3.5 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/fast-csv-format-4.3.5/LICENSE) |
| [@fast-csv/parse](https://www.npmjs.com/package/@fast-csv/parse/v/4.3.6) | 4.3.6 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/fast-csv-parse-4.3.6/LICENSE) |
| [@kurkle/color](https://www.npmjs.com/package/@kurkle/color/v/0.3.2) | 0.3.2 | MIT | chart.js 4.5.1 | [LICENSE.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/kurkle-color-0.3.2/LICENSE.md) |
| [@pdf-lib/standard-fonts](https://www.npmjs.com/package/@pdf-lib/standard-fonts/v/1.0.0) | 1.0.0 | MIT | pdf-lib 1.17.1 | [LICENSE.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/pdf-lib-standard-fonts-1.0.0/LICENSE.md) |
| [@pdf-lib/upng](https://www.npmjs.com/package/@pdf-lib/upng/v/1.0.1) | 1.0.1 | MIT | pdf-lib 1.17.1 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/pdf-lib-upng-1.0.1/LICENSE) |
| [asn1.js](https://www.npmjs.com/package/asn1.js/v/5.4.1) | 5.4.1 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/asn1.js-5.4.1/LICENSE) |
| [available-typed-arrays](https://www.npmjs.com/package/available-typed-arrays/v/1.0.7) | 1.0.7 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/available-typed-arrays-1.0.7/LICENSE) |
| [base64-js](https://www.npmjs.com/package/base64-js/v/1.5.1) | 1.5.1 | MIT | docx 9.10.0、exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/base64-js-1.5.1/LICENSE) |
| [bn.js](https://www.npmjs.com/package/bn.js/v/4.12.0) | 4.12.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/bn.js-4.12.0/LICENSE) |
| [brorand](https://www.npmjs.com/package/brorand/v/1.1.0) | 1.1.0 | MIT | exceljs 4.4.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/brorand-1.1.0/README-license-section.txt) |
| [browser-pack](https://www.npmjs.com/package/browser-pack/v/6.1.0) | 6.1.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/browser-pack-6.1.0/LICENSE) |
| [browserify-aes](https://www.npmjs.com/package/browserify-aes/v/1.2.0) | 1.2.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/browserify-aes-1.2.0/LICENSE) |
| [browserify-cipher](https://www.npmjs.com/package/browserify-cipher/v/1.0.1) | 1.0.1 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/browserify-cipher-1.0.1/LICENSE) |
| [browserify-des](https://www.npmjs.com/package/browserify-des/v/1.0.2) | 1.0.2 | MIT | exceljs 4.4.0 | [license](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/browserify-des-1.0.2/license) |
| [browserify-rsa](https://www.npmjs.com/package/browserify-rsa/v/4.1.0) | 4.1.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/browserify-rsa-4.1.0/LICENSE) |
| [browserify-sign](https://www.npmjs.com/package/browserify-sign/v/4.2.1) | 4.2.1 | ISC | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/browserify-sign-4.2.1/LICENSE) |
| [buffer](https://www.npmjs.com/package/buffer/v/5.2.1) | 5.2.1 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/buffer-5.2.1/LICENSE) |
| [buffer](https://www.npmjs.com/package/buffer/v/5.7.1) | 5.7.1 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/buffer-5.7.1/LICENSE) |
| [buffer-xor](https://www.npmjs.com/package/buffer-xor/v/1.0.3) | 1.0.3 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/buffer-xor-1.0.3/LICENSE) |
| [call-bind](https://www.npmjs.com/package/call-bind/v/1.0.8) | 1.0.8 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/call-bind-1.0.8/LICENSE) |
| [call-bind-apply-helpers](https://www.npmjs.com/package/call-bind-apply-helpers/v/1.0.2) | 1.0.2 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/call-bind-apply-helpers-1.0.2/LICENSE) |
| [call-bound](https://www.npmjs.com/package/call-bound/v/1.0.4) | 1.0.4 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/call-bound-1.0.4/LICENSE) |
| [cipher-base](https://www.npmjs.com/package/cipher-base/v/1.0.4) | 1.0.4 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/cipher-base-1.0.4/LICENSE) |
| [complex.js](https://www.npmjs.com/package/complex.js/v/2.4.2) | 2.4.2 | MIT | mathjs 15.2.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/complex.js-2.4.2/LICENSE) |
| [core-js](https://www.npmjs.com/package/core-js/v/3.33.0) | 3.33.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/core-js-3.33.0/LICENSE) |
| [core-util-is](https://www.npmjs.com/package/core-util-is/v/1.0.3) | 1.0.3 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/core-util-is-1.0.3/LICENSE) |
| [create-ecdh](https://www.npmjs.com/package/create-ecdh/v/4.0.4) | 4.0.4 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/create-ecdh-4.0.4/LICENSE) |
| [create-hash](https://www.npmjs.com/package/create-hash/v/1.2.0) | 1.2.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/create-hash-1.2.0/LICENSE) |
| [create-hmac](https://www.npmjs.com/package/create-hmac/v/1.1.7) | 1.1.7 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/create-hmac-1.1.7/LICENSE) |
| [crypto-browserify](https://www.npmjs.com/package/crypto-browserify/v/3.12.0) | 3.12.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/crypto-browserify-3.12.0/LICENSE) |
| [dayjs](https://www.npmjs.com/package/dayjs/v/1.11.10) | 1.11.10 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/dayjs-1.11.10/LICENSE) |
| [decimal.js](https://www.npmjs.com/package/decimal.js/v/10.5.0) | 10.5.0 | MIT | mathjs 15.2.0 | [LICENCE.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/decimal.js-10.5.0/LICENCE.md) |
| [define-data-property](https://www.npmjs.com/package/define-data-property/v/1.1.4) | 1.1.4 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/define-data-property-1.1.4/LICENSE) |
| [des.js](https://www.npmjs.com/package/des.js/v/1.1.0) | 1.1.0 | MIT | exceljs 4.4.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/des.js-1.1.0/README-license-section.txt) |
| [diffie-hellman](https://www.npmjs.com/package/diffie-hellman/v/5.0.3) | 5.0.3 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/diffie-hellman-5.0.3/LICENSE) |
| [dunder-proto](https://www.npmjs.com/package/dunder-proto/v/1.0.1) | 1.0.1 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/dunder-proto-1.0.1/LICENSE) |
| [elliptic](https://www.npmjs.com/package/elliptic/v/6.5.4) | 6.5.4 | MIT | exceljs 4.4.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/elliptic-6.5.4/README-license-section.txt) |
| [es-define-property](https://www.npmjs.com/package/es-define-property/v/1.0.1) | 1.0.1 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/es-define-property-1.0.1/LICENSE) |
| [es-errors](https://www.npmjs.com/package/es-errors/v/1.3.0) | 1.3.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/es-errors-1.3.0/LICENSE) |
| [es-object-atoms](https://www.npmjs.com/package/es-object-atoms/v/1.1.1) | 1.1.1 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/es-object-atoms-1.1.1/LICENSE) |
| [escape-latex](https://www.npmjs.com/package/escape-latex/v/1.2.0) | 1.2.0 | MIT | mathjs 15.2.0 | [LICENSE.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/escape-latex-1.2.0/LICENSE.md) |
| [events](https://www.npmjs.com/package/events/v/2.1.0) | 2.1.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/events-2.1.0/LICENSE) |
| [events](https://www.npmjs.com/package/events/v/3.3.0) | 3.3.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/events-3.3.0/LICENSE) |
| [evp_bytestokey](https://www.npmjs.com/package/evp_bytestokey/v/1.0.3) | 1.0.3 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/evp_bytestokey-1.0.3/LICENSE) |
| [fast-csv](https://www.npmjs.com/package/fast-csv/v/4.3.6) | 4.3.6 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/fast-csv-4.3.6/LICENSE) |
| [for-each](https://www.npmjs.com/package/for-each/v/0.3.5) | 0.3.5 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/for-each-0.3.5/LICENSE) |
| [fraction.js](https://www.npmjs.com/package/fraction.js/v/5.2.2) | 5.2.2 | MIT | mathjs 15.2.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/fraction.js-5.2.2/LICENSE) |
| [function-bind](https://www.npmjs.com/package/function-bind/v/1.1.2) | 1.1.2 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/function-bind-1.1.2/LICENSE) |
| [get-intrinsic](https://www.npmjs.com/package/get-intrinsic/v/1.3.0) | 1.3.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/get-intrinsic-1.3.0/LICENSE) |
| [get-proto](https://www.npmjs.com/package/get-proto/v/1.0.1) | 1.0.1 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/get-proto-1.0.1/LICENSE) |
| [gopd](https://www.npmjs.com/package/gopd/v/1.2.0) | 1.2.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/gopd-1.2.0/LICENSE) |
| [has-property-descriptors](https://www.npmjs.com/package/has-property-descriptors/v/1.0.2) | 1.0.2 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/has-property-descriptors-1.0.2/LICENSE) |
| [has-symbols](https://www.npmjs.com/package/has-symbols/v/1.1.0) | 1.1.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/has-symbols-1.1.0/LICENSE) |
| [has-tostringtag](https://www.npmjs.com/package/has-tostringtag/v/1.0.2) | 1.0.2 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/has-tostringtag-1.0.2/LICENSE) |
| [hash-base](https://www.npmjs.com/package/hash-base/v/3.1.0) | 3.1.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/hash-base-3.1.0/LICENSE) |
| [hash.js](https://www.npmjs.com/package/hash.js/v/1.1.7) | 1.1.7 | MIT | docx 9.10.0、exceljs 4.4.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/hash.js-1.1.7/README-license-section.txt) |
| [hasown](https://www.npmjs.com/package/hasown/v/2.0.2) | 2.0.2 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/hasown-2.0.2/LICENSE) |
| [hmac-drbg](https://www.npmjs.com/package/hmac-drbg/v/1.0.1) | 1.0.1 | MIT | exceljs 4.4.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/hmac-drbg-1.0.1/README-license-section.txt) |
| [ieee754](https://www.npmjs.com/package/ieee754/v/1.2.1) | 1.2.1 | BSD-3-Clause | docx 9.10.0、exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/ieee754-1.2.1/LICENSE) |
| [immediate](https://www.npmjs.com/package/immediate/v/3.0.6) | 3.0.6 | MIT | jszip 3.10.1 | [LICENSE.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/immediate-3.0.6/LICENSE.txt) |
| [inherits](https://www.npmjs.com/package/inherits/v/2.0.3) | 2.0.3 | ISC | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/inherits-2.0.3/LICENSE) |
| [inherits](https://www.npmjs.com/package/inherits/v/2.0.4) | 2.0.4 | ISC | docx 9.10.0、exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/inherits-2.0.4/LICENSE) |
| [is-arguments](https://www.npmjs.com/package/is-arguments/v/1.2.0) | 1.2.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/is-arguments-1.2.0/LICENSE) |
| [is-callable](https://www.npmjs.com/package/is-callable/v/1.2.7) | 1.2.7 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/is-callable-1.2.7/LICENSE) |
| [is-generator-function](https://www.npmjs.com/package/is-generator-function/v/1.0.10) | 1.0.10 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/is-generator-function-1.0.10/LICENSE) |
| [is-typed-array](https://www.npmjs.com/package/is-typed-array/v/1.1.15) | 1.1.15 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/is-typed-array-1.1.15/LICENSE) |
| [isarray](https://www.npmjs.com/package/isarray/v/1.0.0) | 1.0.0 | MIT | exceljs 4.4.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/isarray-1.0.0/README-license-section.txt) |
| [javascript-natural-sort](https://www.npmjs.com/package/javascript-natural-sort/v/0.7.1) | 0.7.1 | MIT | mathjs 15.2.0 | [MIT-License.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/javascript-natural-sort-0.7.1/MIT-License.txt)、[source-header.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/javascript-natural-sort-0.7.1/source-header.txt) |
| [jszip](https://www.npmjs.com/package/jszip/v/3.10.2) | 3.10.2 | MIT（原许可为 MIT 或 GPL-3.0-or-later，本应用选用 MIT） | docx 9.10.0 | [LICENSE.markdown](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/jszip-3.10.2/LICENSE.markdown) |
| [lie](https://www.npmjs.com/package/lie/v/3.3.0) | 3.3.0 | MIT | jszip 3.10.1 | [license.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lie-3.3.0/license.md) |
| [lodash.escaperegexp](https://www.npmjs.com/package/lodash.escaperegexp/v/4.1.2) | 4.1.2 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lodash.escaperegexp-4.1.2/LICENSE) |
| [lodash.groupby](https://www.npmjs.com/package/lodash.groupby/v/4.6.0) | 4.6.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lodash.groupby-4.6.0/LICENSE) |
| [lodash.isboolean](https://www.npmjs.com/package/lodash.isboolean/v/3.0.3) | 3.0.3 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lodash.isboolean-3.0.3/LICENSE) |
| [lodash.isequal](https://www.npmjs.com/package/lodash.isequal/v/4.5.0) | 4.5.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lodash.isequal-4.5.0/LICENSE) |
| [lodash.isfunction](https://www.npmjs.com/package/lodash.isfunction/v/3.0.9) | 3.0.9 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lodash.isfunction-3.0.9/LICENSE) |
| [lodash.isnil](https://www.npmjs.com/package/lodash.isnil/v/4.0.0) | 4.0.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lodash.isnil-4.0.0/LICENSE) |
| [lodash.isundefined](https://www.npmjs.com/package/lodash.isundefined/v/3.0.1) | 3.0.1 | MIT | exceljs 4.4.0 | [LICENSE.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lodash.isundefined-3.0.1/LICENSE.txt) |
| [lodash.uniq](https://www.npmjs.com/package/lodash.uniq/v/4.5.0) | 4.5.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/lodash.uniq-4.5.0/LICENSE) |
| [math-intrinsics](https://www.npmjs.com/package/math-intrinsics/v/1.1.0) | 1.1.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/math-intrinsics-1.1.0/LICENSE) |
| [md5.js](https://www.npmjs.com/package/md5.js/v/1.3.5) | 1.3.5 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/md5.js-1.3.5/LICENSE) |
| [miller-rabin](https://www.npmjs.com/package/miller-rabin/v/4.0.1) | 4.0.1 | MIT | exceljs 4.4.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/miller-rabin-4.0.1/README-license-section.txt) |
| [minimalistic-assert](https://www.npmjs.com/package/minimalistic-assert/v/1.0.1) | 1.0.1 | ISC | docx 9.10.0、exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/minimalistic-assert-1.0.1/LICENSE) |
| [minimalistic-crypto-utils](https://www.npmjs.com/package/minimalistic-crypto-utils/v/1.0.1) | 1.0.1 | MIT | exceljs 4.4.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/minimalistic-crypto-utils-1.0.1/README-license-section.txt) |
| [nanoid](https://www.npmjs.com/package/nanoid/v/6.0.2) | 6.0.2 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/nanoid-6.0.2/LICENSE) |
| [pako](https://www.npmjs.com/package/pako/v/1.0.10) | 1.0.10 | (MIT AND Zlib) | pdf-lib 1.17.1 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/pako-1.0.10/LICENSE) |
| [pako](https://www.npmjs.com/package/pako/v/1.0.11) | 1.0.11 | (MIT AND Zlib) | pdf-lib 1.17.1 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/pako-1.0.11/LICENSE) |
| [pako](https://www.npmjs.com/package/pako/v/1.0.5) | 1.0.5 | (MIT AND Zlib) | jszip 3.10.1 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/pako-1.0.5/LICENSE) |
| [parse-asn1](https://www.npmjs.com/package/parse-asn1/v/5.1.6) | 5.1.6 | ISC | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/parse-asn1-5.1.6/LICENSE) |
| [pbkdf2](https://www.npmjs.com/package/pbkdf2/v/3.1.2) | 3.1.2 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/pbkdf2-3.1.2/LICENSE) |
| [possible-typed-array-names](https://www.npmjs.com/package/possible-typed-array-names/v/1.0.0) | 1.0.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/possible-typed-array-names-1.0.0/LICENSE) |
| [process](https://www.npmjs.com/package/process/v/0.11.10) | 0.11.10 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/process-0.11.10/LICENSE) |
| [process-nextick-args](https://www.npmjs.com/package/process-nextick-args/v/2.0.1) | 2.0.1 | MIT | exceljs 4.4.0 | [license.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/process-nextick-args-2.0.1/license.md) |
| [public-encrypt](https://www.npmjs.com/package/public-encrypt/v/4.0.3) | 4.0.3 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/public-encrypt-4.0.3/LICENSE) |
| [randombytes](https://www.npmjs.com/package/randombytes/v/2.1.0) | 2.1.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/randombytes-2.1.0/LICENSE) |
| [randomfill](https://www.npmjs.com/package/randomfill/v/1.0.4) | 1.0.4 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/randomfill-1.0.4/LICENSE) |
| [readable-stream](https://www.npmjs.com/package/readable-stream/v/2.3.8) | 2.3.8 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/readable-stream-2.3.8/LICENSE) |
| [readable-stream](https://www.npmjs.com/package/readable-stream/v/3.6.2) | 3.6.2 | MIT | docx 9.10.0、exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/readable-stream-3.6.2/LICENSE) |
| [regenerator-runtime](https://www.npmjs.com/package/regenerator-runtime/v/0.13.11) | 0.13.11 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/regenerator-runtime-0.13.11/LICENSE) |
| [ripemd160](https://www.npmjs.com/package/ripemd160/v/2.0.2) | 2.0.2 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/ripemd160-2.0.2/LICENSE) |
| [safe-buffer](https://www.npmjs.com/package/safe-buffer/v/5.1.2) | 5.1.2 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/safe-buffer-5.1.2/LICENSE) |
| [safe-buffer](https://www.npmjs.com/package/safe-buffer/v/5.2.1) | 5.2.1 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/safe-buffer-5.2.1/LICENSE) |
| [safer-buffer](https://www.npmjs.com/package/safer-buffer/v/2.1.2) | 2.1.2 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/safer-buffer-2.1.2/LICENSE) |
| [sax](https://www.npmjs.com/package/sax/v/1.2.4) | 1.2.4 | ISC | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/sax-1.2.4/LICENSE) |
| [saxes](https://www.npmjs.com/package/saxes/v/5.0.1) | 5.0.1 | ISC | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/saxes-5.0.1/LICENSE) |
| [seedrandom](https://www.npmjs.com/package/seedrandom/v/3.0.5) | 3.0.5 | MIT | mathjs 15.2.0 | [README-license-section.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/seedrandom-3.0.5/README-license-section.txt) |
| [set-function-length](https://www.npmjs.com/package/set-function-length/v/1.2.2) | 1.2.2 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/set-function-length-1.2.2/LICENSE) |
| [setimmediate](https://www.npmjs.com/package/setimmediate/v/1.0.5) | 1.0.5 | MIT | jszip 3.10.1 | [LICENSE.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/setimmediate-1.0.5/LICENSE.txt) |
| [sha.js](https://www.npmjs.com/package/sha.js/v/2.4.11) | 2.4.11 | (MIT AND BSD-3-Clause) | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/sha.js-2.4.11/LICENSE) |
| [stream-browserify](https://www.npmjs.com/package/stream-browserify/v/2.0.2) | 2.0.2 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/stream-browserify-2.0.2/LICENSE) |
| [stream-browserify](https://www.npmjs.com/package/stream-browserify/v/3.0.0) | 3.0.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/stream-browserify-3.0.0/LICENSE) |
| [string_decoder](https://www.npmjs.com/package/string_decoder/v/1.1.1) | 1.1.1 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/string_decoder-1.1.1/LICENSE) |
| [string_decoder](https://www.npmjs.com/package/string_decoder/v/1.3.0) | 1.3.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/string_decoder-1.3.0/LICENSE) |
| [timers-browserify](https://www.npmjs.com/package/timers-browserify/v/1.4.2) | 1.4.2 | MIT | exceljs 4.4.0 | [LICENSE.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/timers-browserify-1.4.2/LICENSE.md) |
| [tiny-emitter](https://www.npmjs.com/package/tiny-emitter/v/2.1.0) | 2.1.0 | MIT | mathjs 15.2.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/tiny-emitter-2.1.0/LICENSE) |
| [tslib](https://www.npmjs.com/package/tslib/v/1.11.1) | 1.11.1 | Apache-2.0 | pdf-lib 1.17.1 | [CopyrightNotice.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/tslib-1.11.1/CopyrightNotice.txt)、[LICENSE.txt](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/tslib-1.11.1/LICENSE.txt) |
| [typed-function](https://www.npmjs.com/package/typed-function/v/4.2.1) | 4.2.1 | MIT | mathjs 15.2.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/typed-function-4.2.1/LICENSE) |
| [util](https://www.npmjs.com/package/util/v/0.10.4) | 0.10.4 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/util-0.10.4/LICENSE) |
| [util](https://www.npmjs.com/package/util/v/0.12.5) | 0.12.5 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/util-0.12.5/LICENSE) |
| [util-deprecate](https://www.npmjs.com/package/util-deprecate/v/1.0.2) | 1.0.2 | MIT | docx 9.10.0、exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/util-deprecate-1.0.2/LICENSE) |
| [uuid](https://www.npmjs.com/package/uuid/v/8.3.2) | 8.3.2 | MIT | exceljs 4.4.0 | [LICENSE.md](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/uuid-8.3.2/LICENSE.md) |
| [vite-plugin-node-polyfills](https://www.npmjs.com/package/vite-plugin-node-polyfills/v/0.28.0) | 0.28.0 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/vite-plugin-node-polyfills-0.28.0/LICENSE) |
| [which-typed-array](https://www.npmjs.com/package/which-typed-array/v/1.1.19) | 1.1.19 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/which-typed-array-1.1.19/LICENSE) |
| [xml](https://www.npmjs.com/package/xml/v/1.0.1) | 1.0.1 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/xml-1.0.1/LICENSE) |
| [xml-js](https://www.npmjs.com/package/xml-js/v/1.6.11) | 1.6.11 | MIT | docx 9.10.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/xml-js-1.6.11/LICENSE) |
| [xmlchars](https://www.npmjs.com/package/xmlchars/v/2.2.0) | 2.2.0 | MIT | exceljs 4.4.0 | [LICENSE](ios%E5%BC%80%E5%8F%91/Wenxia/Resources/OpenSourceNotices/xmlchars-2.2.0/LICENSE) |
