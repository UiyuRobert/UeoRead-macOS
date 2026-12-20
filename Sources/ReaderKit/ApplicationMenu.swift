import AppKit

@MainActor
extension MacReaderApplication: NSMenuItemValidation {
    func setUpMenus() {
        let main = NSMenu()
        func add(_ name: String) -> NSMenu {
            let entry = main.addItem(withTitle: name, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: name)
            entry.submenu = menu
            return menu
        }
        func action(_ menu: NSMenu, _ title: String, _ name: String, _ key: String = "",
                    _ modifiers: NSEvent.ModifierFlags = .command) {
            let item = menu.addItem(withTitle: title, action: #selector(handle(_:)), keyEquivalent: key)
            item.representedObject = name
            item.keyEquivalentModifierMask = modifiers
            item.target = self
        }
        let app = add("UeoRead")
        app.addItem(withTitle: "关于 UeoRead", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        action(app, "设置…", "settings", ",")
        let services = app.addItem(withTitle: "服务", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "服务")
        services.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 UeoRead", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "隐藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "全部显示", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "退出 UeoRead", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = add("文件")
        action(file, "导入文件…", "open", "o")
        action(file, "从链接、Zotero 或 EndNote 导入…", "reference", "o", [.command, .shift])
        action(file, "快速打开…", "quick", "k")
        action(file, "重新打开关闭的标签页", "reopen", "t", [.command, .shift])
        action(file, "关闭标签页", "close", "w")
        file.addItem(.separator())
        action(file, "导出原文件…", "export")
        action(file, "导出带批注的 PDF…", "pdfExport")
        action(file, "导出译文和图片…", "translatedArchive")
        action(file, "导出译文 Markdown…", "translatedText")
        action(file, "在 Finder 中显示", "reveal", "r", [.command, .shift])
        action(file, "复制阅读链接", "link", "l", [.command, .shift])

        let edit = add("编辑")
        for (label, selector, key, modifiers) in [
            ("撤销", "undo:", "z", NSEvent.ModifierFlags.command), ("重做", "redo:", "z", [.command, .shift]),
            ("剪切", "cut:", "x", .command), ("复制", "copy:", "c", .command),
            ("粘贴", "paste:", "v", .command), ("全选", "selectAll:", "a", .command)
        ] {
            let item = edit.addItem(withTitle: label, action: Selector(selector), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
        }
        edit.addItem(.separator())
        action(edit, "查找", "find", "f")
        let view = add("显示")
        action(view, "论文库", "papers", "1")
        action(view, "书库", "books", "2")
        action(view, "切换侧栏", "sidebar", "s", [.command, .control])
        action(view, "刷新文库", "refresh", "r")
        view.addItem(.separator())
        action(view, "放大", "zoomIn", "=")
        action(view, "缩小", "zoomOut", "-")
        action(view, "适合宽度", "zoomWidth", "0")
        view.addItem(withTitle: "进入全屏幕", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]
        let reading = add("阅读")
        action(reading, "上一页", "previous", String(UnicodeScalar(NSPageUpFunctionKey)! as Unicode.Scalar), [])
        action(reading, "下一页", "next", String(UnicodeScalar(NSPageDownFunctionKey)! as Unicode.Scalar), [])
        action(reading, "添加书签", "bookmark", "d")
        action(reading, "高亮选区", "highlight", "h", [.command, .shift])
        action(reading, "撤销批注操作", "undoMark", "z", [.command, .option])
        reading.addItem(.separator())
        action(reading, "目录", "contents", "t", [.command, .option])
        action(reading, "批注", "marks", "m", [.command, .option])
        action(reading, "文档笔记", "notes", "n", [.command, .option])
        action(reading, "询问助手", "ask", "j")
        let windows = add("窗口")
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        action(windows, "上一个标签页", "backTab", "[", [.command, .shift])
        action(windows, "下一个标签页", "nextTab", "]", [.command, .shift])
        NSApp.windowsMenu = windows
        let help = add("帮助")
        action(help, "本次更新", "release")
        action(help, "UeoRead 阅读指南", "help", "/", [.command, .shift])
        NSApp.mainMenu = main
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let model, let name = item.representedObject as? String else { return false }
        if window?.attachedSheet != nil { return false }
        switch name {
        case "link", "export", "reveal": return model.current != nil || model.selectedDocument != nil
        case "pdfExport": return model.current?.document.type == "pdf" && model.current?.ready == true && model.current?.exporting == false
        case "translatedArchive", "translatedText": return model.current?.ready == true && model.current?.exporting == false
        case "nextTab", "backTab": return !model.tabs.isEmpty
        case "next", "previous", "contents", "marks", "notes", "ask", "zoomIn", "zoomOut", "zoomWidth",
             "bookmark", "undoMark": return model.current != nil
        case "highlight": return model.current?.selection != nil
        case "open": return model.importProgress == nil
        default: return true
        }
    }

    @objc private func handle(_ item: NSMenuItem) {
        guard let model, let name = item.representedObject as? String else { return }
        let tab = model.current
        let document = tab?.document ?? model.selectedDocument
        switch name {
        case "close": if let tab { model.close(tab) } else { window?.performClose(nil) }
        case "open": model.chooseFiles()
        case "reference": model.showReferenceImport = true
        case "quick": model.showQuickFind = true
        case "reopen": model.reopen()
        case "settings": if model.settingsPane == nil { model.settingsPane = .appearance }
        case "help": model.showHelp = true
        case "release": model.showRelease = true
        case "refresh": model.run { try await model.refresh() }
        case "sidebar": if let tab { tab.showLeft.toggle() } else { model.showSidebar.toggle() }
        case "papers": model.select(.papers)
        case "books": model.select(.books)
        case "find":
            if let tab { tab.left = .search; tab.showLeft = true }
            NotificationCenter.default.post(name: tab == nil ? .focusLibrarySearch : .focusReaderSearch, object: nil)
        case "previous": tab?.move(-1)
        case "next": tab?.move(1)
        case "nextTab": model.cycle(1)
        case "backTab": model.cycle(-1)
        case "zoomIn": tab?.zoom("+")
        case "zoomOut": tab?.zoom("-")
        case "zoomWidth": tab?.zoom("0")
        case "bookmark": tab?.annotate("bookmark")
        case "highlight": tab?.annotate("highlight")
        case "undoMark": tab?.undo()
        case "ask": tab?.ask()
        case "contents": tab?.left = .contents; tab?.showLeft = true
        case "marks": tab?.left = .marks; tab?.showLeft = true
        case "notes": tab?.inspector.show(.notes)
        case "link":
            if let document { model.copyLink(document, page: tab?.position["page"]?.number.flatMap(Int.init(exactly:))) }
        case "export": if let document { model.exportOriginal(document) }
        case "pdfExport": tab?.export(annotated: true)
        case "translatedArchive": tab?.export(annotated: false)
        case "translatedText": tab?.export(annotated: false, includeImages: false)
        case "reveal": if let document { model.reveal(document) }
        default: break
        }
    }
}
