# UeoRead for macOS

UeoRead 是基于 [NeoRead](https://github.com/cynicalight/NeoRead) 独立开发的 macOS 原生阅读器。窗口、书库、标签页、笔记、模型设置和助手界面由 SwiftUI 与 AppKit 实现。PDF 和 EPUB 内容通过系统 WebKit 与独立的文档渲染服务配合显示。感谢 NeoRead 项目提供的阅读引擎、服务接口与产品基础。

**v1.0.0 公开了原生客户端源码、测试、本地构建脚本和离线模型选择预览。** 仓库右侧的 **Releases** 可下载 Apple Silicon 预览和源码。完整阅读需要另行提供兼容的运行组件。公开包不含 NeoRead 源码、服务端程序、文档渲染资源或完整阅读器安装包。

## 原生版有哪些改进

| 场景 | 性能与功能优化 |
| --- | --- |
| 浏览论文库 | 书库使用原生表格和可复用行，搜索索引将标题、作者、标签和标识符合并，减少滚动与输入时的重复工作。 |
| 阅读与批注 | 标签页保留阅读状态，右侧栏记住上次选择的面板，批注和阅读进度通过串行队列保存。 |
| 论文问答 | 流式回答在后台排版，支持公式、代码和原文引用。向上查看历史消息时，新回答不会强制拉回底部。 |
| 模型选择 | 对话、翻译和 API 图片识别可以分别选模型，支持名称、ID、别名搜索、手动输入和自动推荐。查看文本与识图检测结果后再决定使用哪个模型。 |

## 先试用模型选择器

在 macOS 14 或更高版本上，使用带 Swift 5.10 或更高版本的 Xcode。下载源码并在仓库目录运行以下命令。

```sh
swift run UeoRead --preview-models
```

点击任意模型名称，试着搜索 `prism`，也可以输入列表以外的模型 ID。预览使用四个虚构模型，无需密钥，不访问模型服务或本机书库。预编译的 `UeoRead Models.app` 仅做了本机签名，未经 Apple 公证。也可自行从源码运行。

完整客户端在「设置 → 模型」中使用已保存连接提供的模型列表。更改服务地址、协议或密钥后，先保存连接。点击刷新会重新获取列表。文本、图片和工具检测仅在手动触发后发送测试请求，服务商可能计费。

## Chrome 浏览器扩展

[在 Chrome 网上应用店获取 UeoRead Connector](https://chromewebstore.google.com/detail/acakmaiiopmmdbmoojnipcpnapdfkiii) · [扩展隐私政策](https://ueoread-connector-privacy.reassuringpetunia8.chatgpt.site/)

扩展 ID 为 `acakmaiiopmmdbmoojnipcpnapdfkiii`。商店审核通过并发布后，以上链接可用于安装和更新。需要 Chrome 120 或更高版本，以及同一台电脑上正在运行的 UeoRead 完整桌面版 0.14.20 或更高版本。离线预览无法接收论文。

在论文网页或在线 PDF 中点击工具栏图标，确认显示「已连接」，勾选论文并选择分类与标签。首次收录时按提示授权访问网站。批量收录后可以只重试失败的条目。使用原 NeoRead Connector 的用户需要单独安装新版。

## 构建和验证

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
