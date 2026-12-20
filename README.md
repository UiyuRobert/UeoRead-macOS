# UeoRead for macOS

UeoRead 是基于 [NeoRead](https://github.com/cynicalight/NeoRead) 独立开发的 macOS 原生阅读器。**UeoRead PDF** 是可直接安装的本地阅读版，使用 SwiftUI、AppKit、PDFKit 和系统网络框架，支持从 Chrome 收录论文。完整客户端的 Swift 源码也在此仓库，完整客户端所需的独立服务与渲染资源不随安装包分发。

## 下载独立阅读版 · v1.0.2

[下载 DMG 安装包](../../releases/download/v1.0.2/UeoRead-PDF-1.0.2-macOS-universal.dmg) · [下载 ZIP](../../releases/download/v1.0.2/UeoRead-PDF-1.0.2-macOS-universal.zip) · [查看发布说明与校验文件](../../releases/tag/v1.0.2)

适用于 macOS 14 及以上版本。Apple Silicon 和 Intel Mac 使用同一份安装包。打开 DMG 后，将 **UeoRead PDF** 拖入「应用程序」，或解压 ZIP。应用使用本机签名，未经 Apple 公证，macOS 可能阻止首次打开。也可在安装 Xcode 后使用下文的命令自行构建。

| 想做什么 | 在 UeoRead PDF 中操作 |
| --- | --- |
| 打开文档 | 按 ⌘O、拖入 PDF，或在访达中选择「打开方式 → UeoRead PDF」。 |
| 查找正文 | 按 ⌘F 输入文字，按 ⌘G 或 ⇧⌘G 切换匹配项。最多显示前 2,000 处。纯图片扫描件需要先添加文字层。 |
| 跳转 | 从目录或缩略图定位页面，也可以在底部输入页码后回车。 |
| 标记和续读 | 按 ⌘D 添加或取消当前页的书签。按 ⇧⌘L 返回书架，重新打开同一路径的文件从上次页码继续。 |
| 调整视图 | 使用底部缩放按钮或按 ⌘0 适合窗口。 |

阅读版不改写原文件，不需要账号或网络服务。最近 50 份文件的路径、页码和书签保存在本机，移除记录或清空书架会一并清除相关进度和书签。移动或重命名文件后，进度不会自动迁移。它可以和完整客户端共存，两个应用不共享书库。

## 从 Chrome 收录论文

[安装 UeoRead Connector](https://chromewebstore.google.com/detail/acakmaiiopmmdbmoojnipcpnapdfkiii) · [扩展隐私政策](https://ueoread-connector-privacy.reassuringpetunia8.chatgpt.site/)

1. 打开 **UeoRead PDF 1.0.2** 或更高版本，按 ⇧⌘I 打开「浏览器收录」，确认右上角显示「可接收」。
2. 在 Chrome 120 或更高版本使用 UeoRead Connector 商店版（扩展 ID 为 `acakmaiiopmmdbmoojnipcpnapdfkiii`，按 0.3.0 接口适配）。商店页面在 Google 审核通过并发布后可用。原 NeoRead Connector 使用不同 ID。
3. 打开论文详情页、在线 PDF 或受支持的搜索结果，点击扩展，勾选论文、填写分类和标签后收录。首次收录按提示授权网站访问，处理期间保持弹窗打开。
4. 回到「浏览器收录」查看新条目。按标题、作者、DOI、分类或标签搜索，选择论文后打开 PDF、查看题录或快照文本。收录不会打断正在阅读的文档。

**与完整版共存**　两个应用的书库相互独立，扩展使用固定地址 `127.0.0.1:17841`，同一时间只会连接一个接收端。若显示「端口被占用」，请先退出完整版，再点「重试」并重新打开扩展。需要切回完整版时，请先关闭独立版的接收开关，再启动完整版。关闭接收后仍可访问已收录文件。

**保存位置与限制**　文件位于 `~/Library/Application Support/UeoRead PDF/Imports/`，可通过面板底部按钮在访达中显示。相同 PDF 按文件内容去重，合并分类和标签。单个 PDF 上限 512 MiB，超过 150 页会请求确认。原网页快照最多 10 MiB，仅保留离线文本，不运行脚本或加载远程资源。来源网址不保留查询参数和片段。清除最近阅读不会删除收录文件，可在面板中将单条收录移至废纸篓。

**独立实现**　接收端由 Swift 实现，随独立版一起运行，默认启用，仅监听本机 IPv4 回环地址。创建会话时检查商店扩展来源，读取分类与上传文档需要本次运行的随机凭据。接收端不主动访问论文网站，也不依赖 NeoRead 的服务、数据库或运行时。扩展自身请求论文网站及题录服务的行为见上方隐私政策。

## 从源码运行阅读版

```sh
swift run UeoReadPDF
swift test --filter UeoReadPDFTests
./scripts/package-pdf.sh
```

打包脚本只编译 `Sources/UeoReadPDF`，在 `out/` 生成通用 DMG、ZIP 和 SHA-256 校验文件。不需要下载上游运行组件。

## 完整客户端与原生代码

完整客户端使用 SwiftUI 和 AppKit 管理书库、标签页、笔记、模型设置与助手，通过系统 WebKit 和独立服务显示 PDF 与 EPUB。感谢 NeoRead 项目提供的阅读引擎、服务接口与产品基础。下表介绍完整客户端的优化。EPUB、AI 和同步依赖完整客户端。浏览器收录现已在独立版中单独实现。

| 场景 | 性能与功能优化 |
| --- | --- |
| 浏览论文库 | 书库使用原生表格和可复用行，搜索索引将标题、作者、标签和标识符合并，减少滚动与输入时的重复工作。 |
| 阅读与批注 | 标签页保留阅读状态，右侧栏记住上次选择的面板，批注和阅读进度通过串行队列保存。 |
| 论文问答 | 流式回答在后台排版，支持公式、代码和原文引用。向上查看历史消息时，新回答不会强制拉回底部。 |
| 模型选择 | 对话、翻译和 API 图片识别可以分别选模型，支持名称、ID、别名搜索、手动输入和自动推荐。查看文本与识图检测结果后再决定使用哪个模型。 |

### 离线体验模型选择器

在 macOS 14 或更高版本上，使用带 Swift 5.10 或更高版本的 Xcode。下载源码并在仓库目录运行以下命令。

```sh
swift run UeoRead --preview-models
```

点击任意模型名称，试着搜索 `prism`，也可以输入列表以外的模型 ID。预览使用四个虚构模型，无需密钥，不访问模型服务或本机书库。预编译的 `UeoRead Models.app` 仅做了本机签名，未经 Apple 公证。也可自行从源码运行。

完整客户端在「设置 → 模型」中使用已保存连接提供的模型列表。更改服务地址、协议或密钥后，先保存连接。点击刷新会重新获取列表。文本、图片和工具检测仅在手动触发后发送测试请求，服务商可能计费。

## 完整客户端的构建和验证

```sh
swift test
./scripts/build.sh
```

构建结果在 `out/UeoRead Models.app`。重新构建前请先移走旧的输出。没有运行资源时，依赖真实渲染器或本地服务的集成测试会跳过。

如果已有可信且获准使用的 UeoRead 原生版运行资源，可在本机组装阅读器。下例使用已安装的完整应用。脚本只写入本仓库的 `out/`，不会替换原应用。

```sh
export UEOREAD_TEST_RESOURCES="/Applications/UeoRead.app/Contents/Resources"
swift test
./scripts/assemble.sh "$UEOREAD_TEST_RESOURCES"
```

脚本会检查服务端、Node、文档渲染器、处理器和排版组件，然后在临时书库运行启动检查。普通 NeoRead 安装目录未必提供这些接口或文件。完整客户端沿用原书库位置，启动前请退出共享同一书库的应用。

## 反馈与许可

请通过 **Issues** 报告问题或提出功能建议。项目由维护者独立修改和发布，已关闭 Pull Requests，不接收代码补丁。提交前请移除文档正文、个人路径、账号、密钥和服务器地址。详见[反馈说明](CONTRIBUTING.md)。

[MIT 许可证](LICENSE)仅适用于本仓库发布的自研部分。NeoRead 及独立获取的运行资源由各自权利人管理。本项目由独立维护者发布。
