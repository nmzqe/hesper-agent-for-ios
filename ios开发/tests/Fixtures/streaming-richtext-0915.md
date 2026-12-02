好的，下面给出一份**尽量多类型的富文本测试样本文档**。它包含标题、段落、强调、颜色、表格、列表、任务列表、代码块、引用、链接、图片占位、HTML、Math、Mermaid、脚注、多语言、特殊符号、压力测试等多种类型，适合做渲染测试。

---

# 🧪 富文本类型测试文档

> 这是一份用于测试富文本渲染能力的大杂烩文档。  
> 你可以重点检查：标题层级、表格对齐、代码高亮、嵌套列表、引用块、HTML 标签、公式、脚注、任务列表、图片占位、多语言排版等。

## 📚 目录

1. 基础文本格式
2. 链接与引用
3. 图片与媒体占位
4. 列表与任务清单
5. 表格类型测试
6. 代码与语法高亮
7. 引用与提示块
8. 数学公式
9. Mermaid 图表
10. HTML 与样式
11. 脚注与术语表
12. 多语言与特殊符号
13. 嵌套富文本压力测试
14. JSON / YAML / XML / CSV 样例
15. 其他长文本测试

---

## 1️⃣ 基础文本格式

### 1.1 标题层级

#### 四级标题示例
这是四级标题，用于继续下探文档层级。

##### 五级标题示例
五级标题适合用于附录、细节说明。

###### 六级标题示例
六级标题适合用于很细的分类或测试。

### 1.2 普通强调样式

- **粗体文本**：强调重点。
- *斜体文本*：用于术语、书名、轻声说明。
- ***粗斜体***：同时加粗和斜体。
- ~~删除线文本~~：用于修正、废弃说明。
- 等宽文本：`inline code`
- 上标示例：E = mc<sup>2</sup>
- 下标示例：H<sub>2</sub>O
- 高亮示例：<mark>这是一段高亮文本</mark>
- 下划线示例：<u>带下划线的文本</u>
- 小字示例：<small>这是一段小号文本。</small>

### 1.3 颜色与外观样式

以下颜色使用 HTML 标签表示，部分 Markdown 渲染器可能不显示：

- <span style="color:red">红色文本</span>
- <span style="color:orange">橙色文本</span>
- <span style="color:#1a73e8">蓝色文本</span>
- <span style="color:green">绿色文本</span>
- <span style="color:purple">紫色文本</span>
- <span style="background:#fff3cd;color:#856404;padding:2px 6px;border-radius:4px">黄色提示块样式文本</span>
- <span style="font-weight:bold;color:#d63384">粗体彩色文本</span>
- <span style="font-style:italic;color:#0d6efd">斜体彩色文本</span>

### 1.4 标点与排版示例

中文全角标点：，。！？；：（）【】《》“”‘’……——

英文半角标点：,.!?;:()[]{}"'"...-

混合标点：Hello, world! 你好，世界？OK.

排版符号：© ™ ® § ¶ † ‡ • · — – ‰ ‑ ¤

数字与单位：3.14159、1,000,000、20%、50℃、3.5kg、100km/h、1920×1080

---

## 2️⃣ 链接与引用

### 2.1 链接类型

- 普通链接：[示例网站](https://example.com)
- 带标题链接：[GitHub](https://github.com "GitHub 官网")
- 邮箱链接：[mailto 示例](mailto:test@example.com)
- 自动链接：<https://example.org>
- 锚点链接：[跳转到第 5 节](#表格类型测试)
- 锚点链接：[回到目录](#目录)
- 内部文档链接：[打开 README.md](./README.md)
- 文件下载链接：[下载示例文件](./demo.zip)
- 引用式链接：[OpenAI 文档][openai-docs]

### 2.2 引用式链接定义

[openai-docs]: https://platform.openai.com/docs

### 2.3 链接安全测试

下面是一些可能影响解析的链接文本：

- [链接中含有空格](https://example.com/page%20with%20space)
- [链接中含有问号](https://example.com/?q=1&r=2)
- [链接中含有井号](https://example.com/#anchor)
- [链接中含有反斜杠](https://example.com/a\\b)
- [链接中含有括号](https://example.com/(test))

---

## 3️⃣ 图片与媒体占位

### 3.1 Markdown 图片

![测试图片占位](https://via.placeholder.com/640x240.png "这是测试图片")

### 3.2 HTML 图片

<img src="https://via.placeholder.com/320x160.png" alt="HTML 图片占位" width="320" height="160" style="border-radius:8px;margin:4px;">

### 3.3 图片组

<table>
  <tr>
    <td align="center">
      <img src="https://via.placeholder.com/120x90.png" alt="图片 A" width="120"><br>
      图 A
    </td>
    <td align="center">
      <img src="https://via.placeholder.com/120x90.png" alt="图片 B" width="120"><br>
      图 B
    </td>
    <td align="center">
      <img src="https://via.placeholder.com/120x90.png" alt="图片 C" width="120"><br>
      图 C
    </td>
  </tr>
</table>

### 3.4 媒体占位

#### 视频占位
```html
<video controls width="640">
  <source src="sample.mp4" type="video/mp4">
  您的浏览器不支持 HTML5 视频。
</video>
```

#### 音频占位
```html
<audio controls>
  <source src="sample.mp3" type="audio/mpeg">
  您的浏览器不支持 HTML5 音频。
</audio>
```

#### 嵌入页面占位
```html
<iframe src="https://example.com" width="640" height="320" title="示例页面"></iframe>
```

---

## 4️⃣ 列表与任务清单

### 4.1 无序列表

- 第一项
- 第二项
  - 第二项的子项 A
  - 第二项的子项 B
    - 深层子项 1
    - 深层子项 2
- 第三项

### 4.2 有序列表

1. 初始化
2. 编译
3. 运行
4. 测试
5. 部署

### 4.3 自定义起始序号

10. 第一步
11. 第二步
12. 第三步

### 4.4 混合列表

- 前端
  - React
    - Next.js
    - Vite
  - Vue
- 后端
  1. Node.js
  2. Go
  3. Python
     - FastAPI
     - Flask
- DevOps
  - Docker
    - Kubernetes
  - CI/CD

### 4.5 任务列表

- [x] 已完成：标题样式
- [x] 已完成：表格测试
- [ ] 待完成：HTML 兼容测试
- [ ] 待完成：公式渲染测试
  - [x] 已完成：行内公式
  - [ ] 待完成：块级公式

### 4.6 定义列表样式

<dl>
  <dt>Markdown</dt>
  <dd>轻量级标记语言。</dd>
  <dt>HTML</dt>
  <dd>用于网页结构描述的语言。</dd>
  <dt>LaTeX</dt>
  <dd>常用于数学公式和学术排版。</dd>
</dl>

### 4.7 时间线

<ul>
  <li><strong>2026-09-15</strong>：开始富文本渲染测试。</li>
  <li><strong>2026-09-16</strong>：补充表格、代码、图片、链接样例。</li>
  <li><strong>2026-09-17</strong>：测试 HTML、LaTeX、Mermaid 兼容性。</li>
  <li><strong>2026-09-18</strong>：输出最终测试报告。</li>
</ul>

---

## 5️⃣ 表格类型测试

### 5.1 基础表格

| 类型 | 示例 | 说明 |
|---|---|---|
| 文本 | `Markdown` | 轻量文档 |
| 链接 | [Example](https://example.com) | 可跳转 |
| 强调 | **粗体** / *斜体* | 样式测试 |
| 图片 | ![小图标](https://via.placeholder.com/24x24.png) | 图片嵌入 |

### 5.2 对齐表格

| 左对齐 | 居中 | 右对齐 |
|:---|:---:|---:|
| aaaaaaa | bbbbbbb | ccccccc |
| 1 | 22 | 333 |
| 左 | 中 | 右 |

###
