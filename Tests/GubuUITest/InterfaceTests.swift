import Foundation

// The window from the outside: what a person does (open a folder, sort,
// filter, select, copy to the other side, undo, new tab) and what they then
// see, checked in the running app and on disk.
//
// Kept away from the real Trash: nothing here replaces or deletes files.

private var fm: FileManager { FileManager.default }

private func write(_ url: URL, _ text: String) {
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data(text.utf8).write(to: url)
}

private func names(in folder: URL) -> [String] {
    ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != ".DS_Store" }.sorted()
}

/// Waits until `condition` holds on disk.
private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return condition()
}

@MainActor
func runInterfaceTests(_ driver: AppDriver) {
    print("Interface")
    let root = fm.temporaryDirectory.appendingPathComponent("gubu-uitest-\(UUID().uuidString.prefix(8))", isDirectory: true).resolvingSymlinksInPath()
    let left = root.appendingPathComponent("left", isDirectory: true)
    let right = root.appendingPathComponent("right", isDirectory: true)
    let third = root.appendingPathComponent("third", isDirectory: true)
    for folder in [left, right, third] { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    defer { try? fm.removeItem(at: root) }

    write(left.appendingPathComponent("file1.txt"), "1")
    write(left.appendingPathComponent("file2.txt"), "22")
    write(left.appendingPathComponent("file10.txt"), "4444")
    write(left.appendingPathComponent("Zebra.md"), "333")
    write(left.appendingPathComponent("apple.md"), "55555")
    write(left.appendingPathComponent(".hidden.txt"), "hidden")
    write(left.appendingPathComponent("Folder/inside.txt"), "inside")
    write(left.appendingPathComponent("Archive me/deep/deeper.txt"), "deeper")
    write(third.appendingPathComponent("only.txt"), "only")

    /// The active pane, once `condition` holds; a failed check otherwise.
    func expect(_ what: String, timeout: TimeInterval = 10, file: StaticString = #fileID, line: UInt = #line,
                _ condition: (Report) -> Bool) -> Report? {
        let report = driver.waitForReport(timeout: timeout, condition)
        if report == nil {
            let last = driver.report(timeout: 2)
            check(false, "\(what) — the window shows \(last?.active.first ?? []) in \(last?.active.directory ?? "?"), selected \(last?.active.selected ?? [])", file: file, line: line)
        } else {
            check(true, what)
        }
        return report
    }
    func activate(_ pane: Int) { driver.send("activatePane", ["index": "\(pane)"]) }
    func select(_ pattern: String) { driver.send("select", ["pattern": pattern]) }
    func invoke(_ selector: String) { driver.send("invoke", ["selector": selector]) }
    func answers(_ list: String) { driver.send("answers", ["list": list]) }
    func isShowing(_ folder: URL) -> (Report) -> Bool {
        { !$0.active.loading && $0.active.directory == folder.path }
    }

    // MARK: Opening a folder

    activate(1)
    check(driver.navigate(to: right) != nil, "the right pane opens a folder")
    activate(0)
    let opened = driver.navigate(to: left)
    check(opened != nil, "the left pane opens a folder")
    check(opened?.other.directory == right.path, "the other pane keeps its own folder (\(opened?.other.directory ?? "?"))")
    _ = expect("folders come first, then files in the Finder's order, hidden files stay out") {
        $0.active.first == ["Archive me", "Folder", "apple.md", "file1.txt", "file2.txt", "file10.txt", "Zebra.md"]
    }

    // MARK: Sorting and filtering

    driver.send("sort", ["key": "size", "ascending": "true"])
    _ = expect("sorting by size puts the smallest file first, folders still on top") {
        $0.active.sort == "size" && $0.active.first == ["Archive me", "Folder", "file1.txt", "file2.txt", "Zebra.md", "file10.txt", "apple.md"]
    }
    driver.send("sort", ["key": "size", "ascending": "false"])
    _ = expect("sorting by size the other way puts the largest file first") {
        Array($0.active.first.suffix(5)) == ["apple.md", "file10.txt", "Zebra.md", "file2.txt", "file1.txt"]
    }
    driver.send("sort", ["key": "name", "ascending": "true"])
    _ = expect("sorting by name brings the first order back") {
        $0.active.sort == "name" && $0.active.first.last == "Zebra.md" && $0.active.first.first == "Archive me"
    }
    driver.send("filter", ["query": "FILE"])
    _ = expect("the filter narrows the list, ignoring case") {
        $0.active.filter == "FILE" && $0.active.first == ["file1.txt", "file2.txt", "file10.txt"] && $0.active.total == 7
    }
    driver.send("filter", ["query": ""])
    _ = expect("clearing the filter shows everything again") { $0.active.filter.isEmpty && $0.active.count == 7 }

    // MARK: Selecting

    select("*.md")
    _ = expect("selecting by pattern selects the matching files") { Set($0.active.selected) == ["apple.md", "Zebra.md"] }
    select("file1.txt; Folder")
    _ = expect("a pattern list selects files and folders") { Set($0.active.selected) == ["file1.txt", "Folder"] }

    // MARK: Copy to the other pane

    invoke("copyToOtherPane:")
    check(waitUntil { fm.fileExists(atPath: right.appendingPathComponent("Folder/inside.txt").path) && fm.fileExists(atPath: right.appendingPathComponent("file1.txt").path) },
          "Copy to Other Pane copies the selection, folders with their contents (\(names(in: right)))")
    check(names(in: left).contains("file1.txt") && fm.fileExists(atPath: left.appendingPathComponent("Folder/inside.txt").path), "the copied items stay where they were")
    _ = expect("the other pane shows what arrived, without being asked to reload") {
        $0.other.first == ["Folder", "file1.txt"]
    }

    // The same again runs into both names: Keep Both for all.
    select("file1.txt; Folder")
    answers("keepBoth!")
    invoke("copyToOtherPane:")
    check(waitUntil { names(in: right) == ["Folder", "Folder copy", "file1 copy.txt", "file1.txt"] },
          "Keep Both, for all, adds copies beside the existing items (\(names(in: right)))")
    check(fm.fileExists(atPath: right.appendingPathComponent("Folder copy/inside.txt").path), "the kept-both folder has its contents")

    // And once more: Skip for all changes nothing.
    select("file1.txt; Folder")
    answers("skip!")
    invoke("copyToOtherPane:")
    Thread.sleep(forTimeInterval: 0.6)
    check(names(in: right) == ["Folder", "Folder copy", "file1 copy.txt", "file1.txt"], "Skip, for all, leaves the destination as it was (\(names(in: right)))")

    // MARK: Move, undo, redo

    select("file2.txt")
    _ = expect("one file is selected for the move") { $0.active.selected == ["file2.txt"] }
    invoke("moveToOtherPane:")
    check(waitUntil { fm.fileExists(atPath: right.appendingPathComponent("file2.txt").path) && !fm.fileExists(atPath: left.appendingPathComponent("file2.txt").path) },
          "Move to Other Pane moves the file (\(names(in: left)) | \(names(in: right)))")
    _ = expect("the moved file leaves the list of the pane it came from") { !$0.active.first.contains("file2.txt") && $0.other.first.contains("file2.txt") }
    invoke("undo:")
    check(waitUntil { fm.fileExists(atPath: left.appendingPathComponent("file2.txt").path) && !fm.fileExists(atPath: right.appendingPathComponent("file2.txt").path) },
          "Undo brings the moved file back (\(names(in: left)) | \(names(in: right)))")
    check((try? String(contentsOf: left.appendingPathComponent("file2.txt"), encoding: .utf8)) == "22", "the file that came back is whole")
    invoke("redo:")
    check(waitUntil { fm.fileExists(atPath: right.appendingPathComponent("file2.txt").path) && !fm.fileExists(atPath: left.appendingPathComponent("file2.txt").path) },
          "Redo moves it again (\(names(in: left)) | \(names(in: right)))")
    invoke("undo:")
    check(waitUntil { fm.fileExists(atPath: left.appendingPathComponent("file2.txt").path) }, "a second Undo brings it back again")

    // MARK: Duplicate, new folder, compress

    _ = expect("the list is back to the seven items") { $0.active.count == 7 }
    select("file10.txt")
    _ = expect("one file is selected to be duplicated") { $0.active.selected == ["file10.txt"] }
    invoke("duplicateSelection:")
    check(waitUntil { (try? String(contentsOf: left.appendingPathComponent("file10 copy.txt"), encoding: .utf8)) == "4444" },
          "Duplicate makes a copy beside the file (\(names(in: left)))")
    _ = expect("the duplicate shows up in the list") { $0.active.first.contains("file10 copy.txt") }

    let foldersBefore = Set(names(in: left))
    invoke("newFolder:")
    var newFolder: String?
    check(waitUntil {
        newFolder = Set(names(in: left)).subtracting(foldersBefore).first
        return newFolder != nil
    }, "New Folder makes a folder (\(names(in: left)))")
    if let newFolder {
        var isDirectory: ObjCBool = false
        check(fm.fileExists(atPath: left.appendingPathComponent(newFolder).path, isDirectory: &isDirectory) && isDirectory.boolValue, "what New Folder made is a folder (\(newFolder))")
        _ = expect("the new folder is in the list") { $0.active.first.contains(newFolder) }
    }
    // The name is being edited; a reload ends that.
    invoke("refresh:")

    select("Archive me")
    _ = expect("a folder is selected to be compressed") { $0.active.selected == ["Archive me"] }
    invoke("compressSelection:")
    let archive = left.appendingPathComponent("Archive me.zip")
    check(waitUntil(timeout: 15) { ((try? fm.attributesOfItem(atPath: archive.path))?[.size] as? Int ?? 0) > 0 },
          "Compress makes an archive named after the folder (\(names(in: left)))")
    _ = expect("the archive shows up in the list") { $0.active.first.contains("Archive me.zip") }

    // MARK: Changes from outside

    write(left.appendingPathComponent("made elsewhere.txt"), "from another app")
    _ = expect("a file another app makes appears by itself") { $0.active.first.contains("made elsewhere.txt") }
    try? fm.removeItem(at: left.appendingPathComponent("made elsewhere.txt"))
    _ = expect("and disappears by itself when it is removed") { !$0.active.first.contains("made elsewhere.txt") }

    // MARK: Tabs

    let tabsBefore = driver.report()?.tabs ?? -1
    driver.send("newTab", ["path": third.path])
    _ = expect("a new tab opens with its folder") { $0.tabs == tabsBefore + 1 && isShowing(third)($0) && $0.active.first == ["only.txt"] }
    driver.send("selectTab", ["index": "0"])
    _ = expect("going back to the first tab shows its folder again") { isShowing(left)($0) && $0.active.first.contains("apple.md") }

    // MARK: Going into a folder and back

    driver.send("navigate", ["path": left.appendingPathComponent("Folder").path])
    _ = expect("a folder opens and lists its contents") { isShowing(left.appendingPathComponent("Folder"))($0) && $0.active.first == ["inside.txt"] }
    driver.send("navigate", ["path": root.appendingPathComponent("does not exist").path])
    Thread.sleep(forTimeInterval: 0.5)
    check(driver.report(timeout: 5) != nil, "a folder that does not exist does not stop the app from answering")
    check(driver.navigate(to: left) != nil, "and the pane opens a real folder again")

    // MARK: Keys

    // F5 is the second key of Copy to Other Pane in the default layout, on
    // a menu item nobody sees.
    func press(_ key: String, _ modifiers: Int = 0) { driver.send("menuKey", ["key": key, "modifiers": "\(modifiers)"]) }
    let f5 = "\u{F708}"
    try? "k1".write(to: left.appendingPathComponent("key1.txt"), atomically: true, encoding: .utf8)
    try? "k2".write(to: left.appendingPathComponent("key2.txt"), atomically: true, encoding: .utf8)
    invoke("refresh:")
    _ = expect("the new files are listed") { $0.active.first.contains("key2.txt") }
    select("key1.txt")
    _ = expect("a file is selected for F5") { $0.active.selected == ["key1.txt"] }
    press(f5)
    check(waitUntil { fm.fileExists(atPath: right.appendingPathComponent("key1.txt").path) }, "F5, a command's second key, copies to the other pane")

    // In the Windows and Linux layout F5 refreshes, and Copy keeps its key.
    driver.send("shortcutPreset", ["name": "windowsLinux"])
    select("key2.txt")
    _ = expect("a file is selected for the other layout") { $0.active.selected == ["key2.txt"] }
    press(f5)
    Thread.sleep(forTimeInterval: 0.8)
    check(!fm.fileExists(atPath: right.appendingPathComponent("key2.txt").path), "another layout takes F5 away from copying")
    select("key2.txt")
    _ = expect("the file is still selected") { $0.active.selected == ["key2.txt"] }
    press("c", 1 + 8)
    check(waitUntil { fm.fileExists(atPath: right.appendingPathComponent("key2.txt").path) }, "and the command's first key still copies")
    driver.send("shortcutPreset", ["name": "standard"])

    // MARK: Command palette

    select("key1.txt")
    _ = expect("a file is selected for the palette") { $0.active.selected == ["key1.txt"] }
    let beforePalette = driver.mark
    driver.send("palette", ["query": "duplic", "run": "1"])
    let listed = driver.waitForLine(after: beforePalette) { $0.hasPrefix("[palette]") }
    check(listed?.hasPrefix("[palette] Duplicate") == true, "the command palette finds a command by part of its name (\(listed ?? "no answer"))")
    check(waitUntil { fm.fileExists(atPath: left.appendingPathComponent("key1 copy.txt").path) }, "and Return runs it")

    // MARK: Invert selection, delete immediately

    select("key*")
    let keyFiles = driver.report()?.active.selected ?? []
    let everything = driver.report()?.active.first ?? []
    invoke("invertSelection:")
    _ = expect("Invert Selection selects exactly what was not selected") {
        !keyFiles.isEmpty && Set($0.active.selected) == Set(everything).subtracting(keyFiles)
    }
    invoke("invertSelection:")
    _ = expect("and again brings the selection back") { Set($0.active.selected) == Set(keyFiles) }

    // Delete Immediately as the third answer of the Trash question.
    select("key1 copy.txt")
    _ = expect("a file is selected to be deleted") { $0.active.selected == ["key1 copy.txt"] }
    answers("delete")
    invoke("moveToTrash:")
    check(waitUntil { !fm.fileExists(atPath: left.appendingPathComponent("key1 copy.txt").path) }, "Delete Immediately in the Trash question deletes the file")
    select("key2.txt")
    _ = expect("another file is selected") { $0.active.selected == ["key2.txt"] }
    answers("yes")
    invoke("deleteImmediately:")
    check(waitUntil { !fm.fileExists(atPath: left.appendingPathComponent("key2.txt").path) }, "the command Delete Immediately deletes after a yes")

    // MARK: Next shortcut layout

    let beforeSwitch = driver.mark
    invoke("useNextShortcutLayout:")
    let switched = driver.waitForLine(after: beforeSwitch) { $0.hasPrefix("[layout]") }
    check(switched == "[layout] classicCommander", "Next Shortcut Layout switches to the next layout (\(switched ?? "no answer"))")
    select("key1.txt")
    _ = expect("a file is selected for the layout's key") { $0.active.selected == ["key1.txt"] }
    try? fm.removeItem(at: right.appendingPathComponent("key1.txt"))
    press(f5)
    check(waitUntil { fm.fileExists(atPath: right.appendingPathComponent("key1.txt").path) }, "and its keys work at once")
    // ⌥ with a digit is the function key, in this layout only.
    func numberKey(_ code: Int, _ modifiers: Int, _ characters: String = "") -> String? {
        let before = driver.mark
        driver.send("numberKey", ["code": "\(code)", "modifiers": "\(modifiers)", "characters": characters])
        return driver.waitForLine(after: before) { $0.hasPrefix("[numberKey]") }
    }
    select("key1.txt")
    _ = expect("a file is selected for ⌥5") { $0.active.selected == ["key1.txt"] }
    try? fm.removeItem(at: right.appendingPathComponent("key1.txt"))
    check(numberKey(23, 4) == "[numberKey] true", "⌥5 runs a command in the Classic Commander layout")
    check(waitUntil { fm.fileExists(atPath: right.appendingPathComponent("key1.txt").path) }, "and copies as F5 does")
    // Where text is typed the same keys write [ ] | { } on a German keyboard.
    select("key1.txt")
    try? fm.removeItem(at: right.appendingPathComponent("key1.txt"))
    invoke("find:")
    Thread.sleep(forTimeInterval: 0.4)
    var typed = numberKey(23, 4, "[")
    check(typed == "[numberKey] false editing=[", "⌥5 types [ in the search field (\(typed ?? "no answer"))")
    typed = numberKey(22, 4, "]")
    check(typed == "[numberKey] false editing=[]", "and ⌥6 types ] (\(typed ?? "no answer"))")
    invoke("find:")
    driver.send("filter", ["query": ""])
    _ = expect("the search is closed again") { $0.active.filter.isEmpty && $0.active.first.contains("key1.txt") }
    select("key1.txt")
    _ = expect("a file is selected to be renamed") { $0.active.selected == ["key1.txt"] }
    invoke("renameSelection:")
    Thread.sleep(forTimeInterval: 0.4)
    typed = numberKey(28, 4, "{")
    check(typed?.hasPrefix("[numberKey] false editing=") == true && typed?.contains("{") == true, "⌥8 types { while a file is renamed (\(typed ?? "no answer"))")
    check(fm.fileExists(atPath: left.appendingPathComponent("key1.txt").path), "and does not delete it")
    // Return ends the edit: the name with the bracket is the file's.
    let renamed = typed?.components(separatedBy: "editing=").last ?? ""
    driver.send("numberKey", ["code": "36", "modifiers": "0", "characters": "\r"])
    check(waitUntil { names(in: left).contains(renamed) }, "the file gets the name with the bracket (\(names(in: left)))")
    try? fm.moveItem(at: left.appendingPathComponent(renamed), to: left.appendingPathComponent("key1.txt"))
    _ = expect("and has its old name again") { $0.active.first.contains("key1.txt") && !$0.active.first.contains(renamed) }
    let beforeNewFile = Set(names(in: left))
    invoke("newFile:")
    check(waitUntil { Set(names(in: left)) != beforeNewFile }, "New File makes a file")
    Thread.sleep(forTimeInterval: 0.6)
    typed = numberKey(23, 4, "[")
    check(typed?.hasPrefix("[numberKey] false editing=") == true && typed?.contains("[") == true, "⌥5 types [ in the name of a new file (\(typed ?? "no answer"))")
    driver.send("numberKey", ["code": "36", "modifiers": "0", "characters": "\r"])
    check(waitUntil { names(in: left).contains("[.txt") }, "and the file is called that (\(names(in: left)))")
    check(!fm.fileExists(atPath: right.appendingPathComponent("key1.txt").path), "and nothing was copied meanwhile")
    for name in Set(names(in: left)).subtracting(beforeNewFile) { try? fm.removeItem(at: left.appendingPathComponent(name)) }
    _ = expect("the new file is gone again") { !$0.active.first.contains("[.txt") }
    check(numberKey(29, 4) == "[numberKey] false", "⌥0 does nothing, as F10 has no command")
    // The keys of Total Commander added on 2026-12-22. (Not ⌃C and ⌃V:
    // they would change the clipboard of the person using the Mac.)
    press("a", 8)
    _ = expect("⌃A selects everything") { !$0.active.first.isEmpty && Set($0.active.first).isSubset(of: $0.active.selected) }
    write(left.appendingPathComponent("gone.txt"), "x")
    invoke("refresh:")
    _ = expect("a file to delete is listed") { $0.active.first.contains("gone.txt") }
    select("gone.txt")
    _ = expect("and selected") { $0.active.selected == ["gone.txt"] }
    answers("yes")
    press("\u{F70B}", 2)
    check(waitUntil { !fm.fileExists(atPath: left.appendingPathComponent("gone.txt").path) }, "⇧F8 deletes at once after a yes")
    func reachesFiles(_ key: String, _ code: Int, _ modifiers: Int) -> Bool {
        let before = driver.mark
        driver.send("postKey", ["key": key, "code": "\(code)", "modifiers": "\(modifiers)"])
        Thread.sleep(forTimeInterval: 0.5)
        driver.send("menuKey", ["key": "\u{F70E}"])
        var seen = false
        _ = driver.waitForLine(after: before) { line in
            if line.hasPrefix("[untargetedKey]") { seen = true }
            return line.hasPrefix("[menuKey]")
        }
        return seen
    }
    activate(0)
    check(reachesFiles("a", 0, 8), "⌃A typed in the file list goes to the files")
    invoke("addTerminal:")
    Thread.sleep(forTimeInterval: 1)
    check(!reachesFiles("a", 0, 8), "in a terminal ⌃A stays with the shell")
    // ⌥5 and ⌥6 are [ ] there: not F5 and F6, and not the Meta key either,
    // which would send Escape and the digit.
    let typedFile = root.appendingPathComponent("typed.txt")
    driver.send("terminalType", ["text": "cat > '\(typedFile.path)'\r"])
    Thread.sleep(forTimeInterval: 1)
    let ran = [numberKey(23, 4, "["), numberKey(22, 4, "]")]
    Thread.sleep(forTimeInterval: 0.5)
    driver.send("terminalType", ["text": "\r\u{4}"])
    func typedText() -> String { (try? String(contentsOf: typedFile, encoding: .utf8)) ?? "" }
    check(waitUntil { typedText().hasSuffix("\n") }, "the shell writes down what is typed")
    check(ran == ["[numberKey] false", "[numberKey] false"], "in a terminal ⌥5 and ⌥6 run no command (\(ran))")
    check(typedText().count == 3 && !typedText().contains("\u{1B}"), "they type the characters of the keyboard layout (\(typedText().debugDescription))")
    driver.send("closeTerminals")
    activate(0)
    // As the keyboard sends it: ⌫ says 7F.
    driver.send("postKey", ["key": "\u{7F}", "code": "51", "modifiers": "8"])
    _ = expect("⌃⌫ goes to the top of the disk") { !$0.active.loading && !$0.active.directory.hasPrefix(left.path) }
    _ = driver.navigate(to: left)
    driver.send("shortcutPreset", ["name": "standard"])
    check(numberKey(23, 4) == "[numberKey] false", "in another layout ⌥5 is an ordinary key")
    driver.send("shortcutPreset", ["name": "standard"])

    // MARK: ⌥ with a digit: tabs instead of function keys

    driver.send("shortcutPreset", ["name": "classicCommander"])
    driver.send("numberKeysUse", ["name": "tabs"])
    _ = driver.navigate(to: left)
    // Only the first tab and the last one count: there may be others.
    let tabsAtFirst = driver.report()?.tabs ?? 0
    _ = numberKey(18, 4)
    _ = driver.navigate(to: left)
    driver.send("newTab", ["path": third.path])
    _ = expect("another tab opens") { $0.tabs == tabsAtFirst + 1 && $0.active.directory == third.path && !$0.active.loading }
    check(numberKey(18, 4) == "[numberKey] true", "⌥1 is taken")
    _ = expect("and shows the first tab") { $0.active.directory == left.path }
    let lastDigit = [18, 19, 20, 21][min(tabsAtFirst, 3)]
    check(numberKey(lastDigit, 4) == "[numberKey] true", "⌥\(tabsAtFirst + 1) is taken")
    _ = expect("and shows the new tab") { $0.active.directory == third.path }
    _ = numberKey(18, 4)
    _ = expect("back on the first tab") { $0.active.directory == left.path }
    _ = numberKey(29, 4)
    _ = expect("⌥0 shows the last tab") { $0.active.directory == third.path }
    check(numberKey(23, 4) == "[numberKey] false", "⌥5 does nothing without a fifth tab")
    invoke("find:")
    Thread.sleep(forTimeInterval: 0.4)
    typed = numberKey(18, 4, "¡")
    check(typed == "[numberKey] false editing=¡", "in the search field ⌥1 types (\(typed ?? "no answer"))")
    invoke("find:")
    driver.send("filter", ["query": ""])
    invoke("closeTab:")
    _ = expect("the new tab is closed") { $0.tabs == tabsAtFirst }
    driver.send("numberKeysUse", ["name": "functionKeys"])

    // MARK: Changing keys

    // Recorded in the editor's own window, then pressed: the key pressed is
    // the key that works, on whatever keyboard layout this Mac has.
    func record(_ id: String, _ key: String, _ code: Int, _ modifiers: Int, slot: Int = 0, conflict: Int = 0, showing: String = "", copyName: String = "", confirm: Bool = false) -> String {
        let before = driver.mark
        driver.send("recordKey", ["id": id, "key": key, "code": "\(code)", "modifiers": "\(modifiers)", "slot": "\(slot)", "conflict": "\(conflict)", "showing": showing, "copyName": copyName, "confirm": confirm ? "1" : ""])
        return driver.waitForLine(after: before, timeout: 5) { $0.hasPrefix("[recordKey]") } ?? "no answer"
    }
    func opensTab(_ key: String, _ code: Int, _ modifiers: Int) -> Bool {
        let tabs = driver.report()?.tabs ?? 0
        driver.send("postKey", ["key": key, "code": "\(code)", "modifiers": "\(modifiers)"])
        let opened = driver.waitForReport(timeout: 1.5) { $0.tabs == tabs + 1 } != nil
        if opened {
            invoke("closeTab:")
            _ = driver.waitForReport(timeout: 3) { $0.tabs == tabs }
        }
        return opened
    }
    for preset in ["standard", "classicCommander"] {
        driver.send("shortcutPreset", ["name": preset])
        for (key, code, modifiers, held) in Keyboard.keysToRecord {
            let answer = record("newTab:", key, code, modifiers)
            check(opensTab("", code, modifiers), "\(preset): \(held)\(key) recorded for New Tab opens a tab (\(answer))")
        }
        let f9 = "\u{F70C}"
        check(record("newTab:", f9, 101, 0).hasPrefix("[recordKey] F9") && opensTab(f9, 101, 0), "\(preset): F9 can be given to a command")
        let second = record("newTab:", "j", 38, 9, slot: 1)
        check(opensTab(f9, 101, 0) && opensTab("j", 38, 9), "\(preset): a second key works beside the first (\(second))")
        // ⌥⌘S shows the sidebar: declining leaves it, accepting moves it.
        let declined = record("newTab:", "s", 1, 5, conflict: 1)
        check(declined.contains(" | ⌥⌘S") && !opensTab("", 1, 5) && opensTab(f9, 101, 0), "\(preset): a key in use is left alone after Cancel (\(declined))")
        let taken = record("newTab:", "s", 1, 5)
        check(taken.hasPrefix("[recordKey] ⌥⌘S") && opensTab("", 1, 5), "\(preset): and taken over after Use Here (\(taken))")
        // Back (⌘[) is another key on other keyboards, and says so.
        let back = record("newTab:", "\u{F70D}", 109, 0, showing: "goBack:")
        check(back.contains("⌘" + Keyboard.backKey), "\(preset): Back is shown with the key it has on this keyboard (\(back))")
    }
    // The first change to a ready-made layout goes into a copy with a name.
    func layouts(clear: Bool = false) -> String {
        let before = driver.mark
        driver.send("layout", clear ? ["clear": "1"] : [:])
        return driver.waitForLine(after: before) { $0.hasPrefix("[savedLayouts]") } ?? "no answer"
    }
    let soFar = layouts()
    check(soFar.contains("Copy of Gubu Default") && soFar.contains("Copy of Classic Commander Windows Style"), "the changes so far went into copies (\(soFar))")
    check(layouts(clear: true).contains(" of []"), "copies can be deleted")
    driver.send("shortcutPreset", ["name": "standard"])
    let unchangedKey = record("newTab:", "t", 17, 1)
    check(!unchangedKey.contains("copy:") && layouts().contains("Gubu Default of"), "the key a command has already is no change (\(unchangedKey))")
    driver.send("shortcutPreset", ["name": "classicCommander"])
    let cancelled = record("newTab:", "j", 38, 9, copyName: "(cancel)")
    check(cancelled.hasSuffix("| copy: Copy of Classic Commander Windows Style"), "the longest name fits the field (\(cancelled))")
    check(layouts().contains("Classic Commander Windows Style of []") && !opensTab("j", 38, 9), "Cancel takes the change back and makes no copy (\(layouts()))")
    driver.send("shortcutPreset", ["name": "standard"])
    let firstChange = record("newTab:", "j", 38, 9, copyName: "My Keys", confirm: true)
    check(firstChange.hasPrefix("[recordKey] ⌃⌘J"), "Return saves the key pressed before it and does not become the key (\(firstChange))")
    check(firstChange.contains("| copy: Copy of Gubu Default"), "the first change asks for the name of the copy (\(firstChange))")
    let inUse = layouts()
    check(inUse.contains("My Keys of") && inUse.hasSuffix("shown=My Keys") && opensTab("j", 38, 9), "the copy is in use under that name (\(inUse))")
    let nextChange = record("newTab:", "j", 38, 9, slot: 1)
    check(!nextChange.contains("copy:"), "the next changes go into it without asking (\(nextChange))")
    driver.send("shortcutPreset", ["name": "standard"])
    check(!opensTab("j", 38, 9) && opensTab("t", 17, 1), "the ready-made layout still has its own keys")
    // The old key works, is changed, and from then on only the new one does,
    // without a restart. ⌃D (the favorites) also wherever the keyboard is.
    func showsFavorites(_ code: Int, _ modifiers: Int) -> Bool {
        let before = driver.mark
        driver.send("postKey", ["key": "", "code": "\(code)", "modifiers": "\(modifiers)"])
        return driver.waitForLine(after: before, timeout: 1) { $0.hasPrefix("[popUp]") } != nil
    }
    func focus(_ part: String) -> String {
        let before = driver.mark
        driver.send("focus", ["part": part])
        return driver.waitForLine(after: before) { $0.hasPrefix("[focus]") } ?? "no answer"
    }
    for preset in ["windowsLinux", "standard", "classicCommanderMac", "classicCommander"] {
        driver.send("shortcutPreset", ["name": preset])
        for part in ["list", "sidebar", "nothing"] {
            let has = focus(part)
            check(showsFavorites(2, 8), "\(preset): ⌃D shows the favorites right after the switch, with the keyboard in: \(part) (\(has))")
        }
        _ = focus("list")
        _ = record("showFavoritesHotlist:", "d", 2, 8)
        let changed = record("showFavoritesHotlist:", "j", 38, 8)
        check(showsFavorites(38, 8), "\(preset): changed to ⌃J, ⌃J shows them (\(changed))")
        check(!showsFavorites(2, 8), "\(preset): and ⌃D no longer does")
        _ = record("showFavoritesHotlist:", "d", 2, 8)
        check(showsFavorites(2, 8) && !showsFavorites(38, 8), "\(preset): and changed back, ⌃D does again and ⌃J does not")
    }
    invoke("addTerminal:")
    Thread.sleep(forTimeInterval: 1)
    driver.send("closeTerminals")
    Thread.sleep(forTimeInterval: 0.5)
    let afterwards = focus("")
    check(showsFavorites(2, 8), "⌃D works after a terminal was closed (\(afterwards))")
    // The same menu adds the folder shown.
    func favorites() -> String {
        let before = driver.mark
        invoke("showFavoritesHotlist:")
        return driver.waitForLine(after: before) { $0.hasPrefix("[popUp]") } ?? "no answer"
    }
    // Commander Style in the welcome window offers an empty list to start with.
    func onWelcome(_ button: String?) -> String {
        let before = driver.mark
        driver.send("welcome", button.map { ["press": $0] } ?? ["open": "1"])
        return driver.waitForLine(after: before) { $0.hasPrefix("[welcome]") } ?? "no answer"
    }
    _ = onWelcome(nil)
    _ = onWelcome("English")
    _ = onWelcome("Continue")
    _ = onWelcome("Commander Style")
    check(!favorites().contains("(No Favorites)"), "there are favorites to begin with")
    // PICTURE
    let offers = onWelcome("Start with an empty favorites list")
    check(!offers.contains("no button"), "the welcome window offers to empty them (\(offers))")
    let emptied = favorites()
    check(emptied.contains(": (No Favorites), "), "and then there are none (\(emptied))")
    _ = onWelcome("Start with an empty favorites list")
    check(!favorites().contains("(No Favorites)"), "switched off, the first ones are back")
    _ = onWelcome("Skip")
    driver.send("selectionStyle", ["name": "finder"])
    _ = driver.navigate(to: left)
    let untouched = favorites()
    check(untouched.contains("Add Current Folder") && !untouched.contains("(Add Current Folder)") && !untouched.contains("left"), "⌃D offers to add the folder (\(untouched))")
    invoke("addFolderToFavorites:")
    let added = favorites()
    check(added.contains("left") && added.contains("Remove Current Folder") && !added.contains("Add Current Folder"), "it is a favorite then, and can be taken out again (\(added))")
    invoke("removeFolderFromFavorites:")
    let without = favorites()
    check(!without.contains("left") && without.contains("Add Current Folder, Configure…"), "and it is gone (\(without))")
    invoke("addFolderToFavorites:")
    // The window that sorts, renames and groups them.
    func editor(_ command: String = "", _ value: String = "") -> String {
        let before = driver.mark
        driver.send("favoritesEditor", ["do": command, "value": value])
        return driver.waitForLine(after: before) { $0.hasPrefix("[favoritesEditor]") } ?? "no answer"
    }
    invoke("configureFavorites:")
    let opened_ = editor()
    check(opened_.contains("open [Home, Desktop, Documents, Downloads, Applications, left]"), "Configure… shows the favorites (\(opened_))")
    _ = editor("select", "left")
    _ = editor("submenu")
    var edited = editor("title", "Tests")
    check(edited.contains("left, Tests]"), "a new submenu gets its title (\(edited))")
    edited = editor("add", third.path)
    check(edited.contains("Tests, > third]") && edited.contains("path=") && edited.contains("/third"), "a folder goes into the submenu selected (\(edited))")
    edited = editor("add", third.path)
    check(edited.contains("Tests, > third]"), "and not in twice (\(edited))")
    edited = editor("title", "Third one")
    check(edited.contains("> Third one]") && edited.contains("/third"), "a favorite gets another title and keeps its folder (\(edited))")
    _ = editor("select", "left")
    edited = editor("into", "Tests")
    check(edited.contains("Applications, Tests, > left, > Third one]"), "a favorite moves into the submenu (\(edited))")
    _ = editor("select", "Downloads")
    edited = editor("delete")
    check(edited.contains("Documents, Applications, Tests"), "⌫ takes one out (\(edited))")
    _ = editor("select", "Third one")
    edited = editor("path", "/no/such folder")
    check(edited.contains("path=/no/such folder") && edited.contains("not there"), "a path that leads nowhere is said so (\(edited))")
    edited = editor("path", "half/a path")
    check(edited.contains("path=/no/such folder"), "and half a path is not taken (\(edited))")
    _ = editor("path", third.path)
    let beforeDone = favorites()
    check(beforeDone.contains("Downloads") && !beforeDone.contains("Tests"), "nothing is changed before Done (\(beforeDone))")
    _ = editor("done")
    let configured = favorites()
    check(configured.contains("Home, Desktop, Documents, Applications, Tests [left, Third one], "), "Done takes all of it, the submenu too (\(configured))")
    check(editor() == "[favoritesEditor] none", "and the window is closed")
    for (title, expected) in [("Third one", "true"), ("Tests", "true"), ("Favorites", "false"), ("Macintosh HD", "false")] {
        let before = driver.mark
        driver.send("sidebar", ["favorite": title])
        let line = driver.waitForLine(after: before) { $0.hasPrefix("[sidebar] favorite=") } ?? "no answer"
        check(line.hasSuffix(expected), "the sidebar's menu knows its favorites, in a group too (\(title): \(line))")
    }
    // Letters in the menu: Home, Desktop, Documents,
    // Applications, Tests [left, Third one].
    func menuKeys(_ keys: String, locations: Bool = false) -> String {
        let before = driver.mark
        driver.send("menuKeys", locations ? ["keys": keys, "locations": "1"] : ["keys": keys])
        return driver.waitForLine(after: before) { $0.hasPrefix("[menuKeys]") } ?? "no answer"
    }
    for (keys, expected, what) in [
        ("h", "lit=[Home] chosen=Home", "a letter only one favorite has opens it at once"),
        ("a", "chosen=Applications", "one further down too"),
        ("d", "lit=[Desktop] chosen=-", "a letter two have lights the first and opens nothing"),
        ("dd", "lit=[Desktop, Documents] chosen=-", "typed again it lights the second"),
        ("ddd", "lit=[Desktop, Documents, Desktop] chosen=-", "and then the first again"),
        ("dd↩", "chosen=Documents", "Return opens the one lit"),
        ("dh", "chosen=Home", "another letter goes back up"),
        ("t", "lit=[left] chosen=-", "a submenu's letter opens it"),
        ("tl", "chosen=left", "and there its favorites have their letters"),
        ("tt", "chosen=Third one", "even the one the submenu has itself"),
        ("l", "lit=[Home] chosen=-", "which do nothing while it is closed"),
        ("*", "chosen=Configure…", "* still configures"),
        ("-", "chosen=Remove Current Folder", "- still takes the folder out")
    ] {
        let answer = menuKeys(keys)
        check(answer.hasSuffix(expected), "\(what) (\(keys): \(answer))")
    }
    let disk = menuKeys("m", locations: true)
    check(disk.contains("[Macintosh HD]"), "the menu of the disks has the letters too, and starts with the first (\(disk))")
    invoke("configureFavorites:")
    _ = editor("select", "Tests")
    _ = editor("delete")
    _ = editor("cancel")
    check(favorites() == configured, "Cancel changes nothing")
    check(configured.contains("Remove Current Folder"), "a favorite in a submenu can be taken out from its folder")
    _ = focus("list")
    // The two layouts for commanders differ in what Ctrl becomes.
    driver.send("shortcutPreset", ["name": "classicCommanderMac"])
    check(opensTab("t", 17, 1) && !opensTab("t", 17, 8), "Mac Style: ⌘T opens a tab, ⌃T does not")
    func swaps(_ modifiers: Int) -> Bool {
        let before = driver.report()?.active.directory
        driver.send("postKey", ["key": "", "code": "32", "modifiers": "\(modifiers)"])
        return driver.waitForReport(timeout: 1.5) { $0.active.directory != before } != nil
    }
    _ = driver.navigate(to: left)
    check(swaps(1), "Mac Style: ⌘U swaps the sides")
    driver.send("shortcutPreset", ["name": "classicCommander"])
    check(swaps(8), "Windows Style: ⌃U swaps the sides")
    check(opensTab("t", 17, 8) && opensTab("t", 17, 1), "Windows Style: ⌃T opens a tab, and ⌘T still does")
    driver.send("shortcutPreset", ["name": "standard"])
    check(opensTab("t", 17, 1), "choosing a layout again brings its own keys back")
    _ = driver.navigate(to: left)
    _ = driver.navigate(to: third)
    driver.send("postKey", ["key": "", "code": Keyboard.backKey == "[" ? "33" : "41", "modifiers": "1"])
    _ = expect("⌘\(Keyboard.backKey) goes back") { $0.active.directory == left.path }

    // MARK: Icon size

    let many = root.appendingPathComponent("many", isDirectory: true)
    for index in 1...80 { write(many.appendingPathComponent(String(format: "icon%02d.txt", index)), "\(index)") }
    check(driver.navigate(to: many) != nil, "a folder with many files opens")
    func iconSize(_ values: [String: String]) -> String? {
        let before = driver.mark
        driver.send("iconSize", values)
        return driver.waitForLine(after: before) { $0.hasPrefix("[iconSize]") }
    }
    // The preview's buttons sit inside the Preview tab and take clicks.
    select("icon01.txt")
    _ = expect("a file is selected for the preview") { $0.active.selected == ["icon01.txt"] }
    let beforeHit = driver.mark
    driver.send("previewTabButton")
    let tabHit = driver.waitForLine(after: beforeHit) { $0.hasPrefix("[previewTabButton]") }
    check(waitUntil {
        let mark = driver.mark
        driver.send("previewTabButton")
        return driver.waitForLine(after: mark) { $0.hasPrefix("[previewTabButton]") } == "[previewTabButton] button"
    }, "a click on Open in Window inside the Preview tab reaches the button (\(tabHit ?? "no answer"))")

    // On the line between the panes, the round handle of the preview
    // dividers takes the press; elsewhere on the line the panes resize.
    var junction: String?
    check(waitUntil {
        let mark = driver.mark
        driver.send("junctionHits")
        junction = driver.waitForLine(after: mark) { $0.hasPrefix("[junctionHits]") }
        return junction == "[junctionHits] handle=PreviewJunctionHandle line=PanesSplitView"
    }, "the handle on the line between the panes takes the press, the rest of the line resizes the panes (\(junction ?? "no answer"))")

    // Quick Look in the preview area, for documents Gubu has no view of its own for.
    let documents = root.appendingPathComponent("documents", isDirectory: true)
    write(documents.appendingPathComponent("Note.rtf"), #"{\rtf1\ansi Hello {\b Gubu}}"#)
    write(documents.appendingPathComponent("plain.txt"), "plain text")
    try? Data((0..<4096).map { _ in UInt8.random(in: 0...255) }).write(to: documents.appendingPathComponent("noise.bin"))
    let textutil = Process()
    textutil.executableURL = URL(fileURLWithPath: "/usr/bin/textutil")
    textutil.arguments = ["-convert", "docx", documents.appendingPathComponent("Note.rtf").path,
                          "-output", documents.appendingPathComponent("Letter.docx").path]
    try? textutil.run()
    textutil.waitUntilExit()
    check(driver.navigate(to: documents) != nil, "a folder of documents opens")
    func previewState(_ file: String) -> String? {
        var last: String?
        _ = waitUntil {
            let mark = driver.mark
            driver.send("previewState")
            last = driver.waitForLine(after: mark) { $0.hasPrefix("[previewState]") }
            return last?.contains("file=\(file) ") == true
        }
        return last
    }
    func previewShows(_ file: String, quickLook: Bool) -> String? {
        select(file)
        _ = expect("\(file) is selected") { $0.active.selected == [file] }
        var last: String?
        let shown = waitUntil(timeout: 5) {
            last = previewState(file)
            return last?.contains("quickLook=\(quickLook)") == true
        }
        return shown ? last : "not shown: \(last ?? "no answer")"
    }
    let plainState = previewShows("plain.txt", quickLook: false)
    check(plainState?.contains("quickLook=false") == true, "a text file keeps the text view (\(plainState ?? "no answer"))")
    let listFocused = plainState?.contains("focusInList=true") == true
    for file in ["Note.rtf", "Letter.docx"] {
        let state = previewShows(file, quickLook: true)
        check(state?.contains("quickLook=true") == true, "\(file) shows in Quick Look in the preview area (\(state ?? "no answer"))")
        if listFocused {
            check(state?.contains("focusInList=true") == true, "and the keyboard stays in the list (\(state ?? "no answer"))")
        }
    }
    // Random bytes: Quick Look has nothing of its own, the message stays.
    select("noise.bin")
    _ = expect("noise.bin is selected") { $0.active.selected == ["noise.bin"] }
    Thread.sleep(forTimeInterval: 0.8)
    let noise = previewState("noise.bin")
    check(noise?.contains("quickLook=false") == true, "a file Quick Look knows nothing about keeps the message (\(noise ?? "no answer"))")
    let backToText = previewShows("plain.txt", quickLook: false)
    check(backToText?.contains("quickLook=false") == true, "and the next text file takes the preview back from Quick Look (\(backToText ?? "no answer"))")
    check(driver.navigate(to: many) != nil, "back to the folder with many files")

    // The middle mouse button drags the list and the icons around.
    func middleDrag(_ distance: Int) -> String? {
        let before = driver.mark
        driver.send("middleDrag", ["by": "\(distance)"])
        return driver.waitForLine(after: before) { $0.hasPrefix("[middleDrag]") }
    }
    let listDrag = middleDrag(120)
    check(listDrag == "[middleDrag] 120", "dragging up with the middle mouse button moves the list up by as much (\(listDrag ?? "no answer"))")
    _ = iconSize(["mode": "icon", "size": "60"])
    let iconDrag = middleDrag(90)
    check(iconDrag == "[middleDrag] 90", "and the icons (\(iconDrag ?? "no answer"))")
    // A tile far down, scrolled into view; zooming must keep it there.
    select("icon60.txt")
    _ = expect("a tile far down is selected") { $0.active.selected == ["icon60.txt"] }
    let standard = iconSize([:])
    check(standard == "[iconSize] size=60 tile=104x104 selectionVisible=yes", "the standard icon size keeps the old 104-point tiles (\(standard ?? "no answer"))")
    let big = iconSize(["size": "200"])
    check(big == "[iconSize] size=200 tile=244x244 selectionVisible=yes", "a bigger icon size grows the tiles and keeps the selection in view (\(big ?? "no answer"))")
    press("+", 1)
    let stepped = iconSize([:])
    check(stepped == "[iconSize] size=250 tile=294x294 selectionVisible=yes", "⌘+ makes the icons bigger while the pane shows icons (\(stepped ?? "no answer"))")
    press("0", 1)
    let reset = iconSize([:])
    check(reset?.hasPrefix("[iconSize] size=60 tile=104x104") == true, "⌘0 brings the standard icon size back (\(reset ?? "no answer"))")
    _ = iconSize(["mode": "list"])

    // MARK: Dropping on a sidebar folder

    let sidebarTarget = root.appendingPathComponent("sidebar target", isDirectory: true)
    try? fm.createDirectory(at: sidebarTarget, withIntermediateDirectories: true)
    write(left.appendingPathComponent("dropped.txt"), "dropped")
    func dropOnSidebar(_ name: String, _ extra: [String: String] = [:]) -> String? {
        let before = driver.mark
        driver.send("sidebarDrop", ["folder": sidebarTarget.path, "paths": left.appendingPathComponent(name).path].merging(extra) { $1 })
        return driver.waitForLine(after: before) { $0.hasPrefix("[sidebarDrop]") }
    }
    check(dropOnSidebar("dropped.txt") == "[sidebarDrop] true", "a sidebar folder takes dropped files")
    check(waitUntil { fm.fileExists(atPath: sidebarTarget.appendingPathComponent("dropped.txt").path) && !fm.fileExists(atPath: left.appendingPathComponent("dropped.txt").path) },
          "on the same disk a file dropped on a sidebar folder moves there (\(names(in: left).filter { $0.hasPrefix("dropped") }) | \(names(in: sidebarTarget)))")
    invoke("undo:")
    check(waitUntil { fm.fileExists(atPath: left.appendingPathComponent("dropped.txt").path) && !fm.fileExists(atPath: sidebarTarget.appendingPathComponent("dropped.txt").path) },
          "Undo brings the file dropped on the sidebar back")
    check(dropOnSidebar("dropped.txt", ["option": "1"]) == "[sidebarDrop] true", "a sidebar folder takes a drop with ⌥")
    check(waitUntil { fm.fileExists(atPath: sidebarTarget.appendingPathComponent("dropped.txt").path) } && fm.fileExists(atPath: left.appendingPathComponent("dropped.txt").path),
          "with ⌥ the dropped file is copied and stays where it was (\(names(in: left).filter { $0.hasPrefix("dropped") }) | \(names(in: sidebarTarget)))")

    // MARK: Sidebar sections

    func sidebar(_ arguments: [String: String] = [:]) -> String {
        let before = driver.mark
        driver.send("sidebar", arguments)
        return driver.waitForLine(after: before) { $0.hasPrefix("[sidebar]") } ?? "no answer"
    }
    check(sidebar().contains("tags=open"), "every section starts open (\(sidebar()))")
    check(sidebar(["toggle": "tags"]).contains("tags=closed"), "a click on a section title closes it, and it stays closed when the sidebar is built anew (\(sidebar()))")
    check(sidebar(["toggle": "tags"]).contains("tags=open"), "a second click opens it again (\(sidebar()))")
    check(sidebar(["hide": "tags"]).contains("tags=hidden"), "a section can be hidden from the sidebar (\(sidebar()))")
    check(sidebar(["show": "tags"]).contains("tags=open"), "and shown again (\(sidebar()))")
    // Hiding every section leaves the last one shown.
    let shownSections = sidebar().dropFirst("[sidebar] ".count).split(separator: " ")
        .filter { $0.hasSuffix("=open") || $0.hasSuffix("=closed") }
        .map { String($0.split(separator: "=")[0]) }
    for key in shownSections { _ = sidebar(["hide": key]) }
    let remaining = sidebar()
    check(remaining.components(separatedBy: "=open").count + remaining.components(separatedBy: "=closed").count - 2 == 1,
          "the last section shown cannot be hidden (\(remaining))")
    for key in shownSections { _ = sidebar(["show": key]) }
    check(!sidebar().contains("=hidden"), "every section can be brought back (\(sidebar()))")

    // MARK: Recents

    func clickRecents() -> String? {
        let before = driver.mark
        driver.send("recents")
        return driver.waitForLine(after: before, timeout: 30) { $0.hasPrefix("[recents]") }
    }
    let tabsBeforeRecents = driver.report()?.openTabs ?? -1
    let found = clickRecents()
    check(found.flatMap { Int($0.dropFirst("[recents] ".count)) }.map { $0 <= 200 } == true, "Recents asks Spotlight for at most 200 files (\(found ?? "no answer"))")
    _ = expect("Recents opens as a tab of results") { $0.openTabs == tabsBeforeRecents + 1 && !$0.active.loading && $0.active.directory != left.path }
    _ = clickRecents()
    _ = expect("a second click shows Recents afresh in the same tab") { $0.openTabs == tabsBeforeRecents + 1 }
    _ = sidebar(["hide": "recents"])
    check(clickRecents() == "[recents] hidden", "Recents can be hidden")
    _ = sidebar(["show": "recents"])
    check(clickRecents()?.hasPrefix("[recents] ") == true && clickRecents() != "[recents] hidden", "and shown again")

    // MARK: Renaming in place, then clicking elsewhere

    // The name of an item renamed in place is drawn in the color of an
    // unselected row afterwards, not in the selection's white, however
    // the edit ends.
    let renameFolder = root.appendingPathComponent("rename colors", isDirectory: true)
    write(renameFolder.appendingPathComponent("first.txt"), "1")
    write(renameFolder.appendingPathComponent("second.txt"), "2")
    activate(0)
    driver.send("newTab", ["path": renameFolder.path])
    _ = expect("a folder for renaming opens in a new tab") { isShowing(renameFolder)($0) && Set($0.active.first) == ["first.txt", "second.txt"] }
    for end in ["click", "escape", "return"] {
        select("second.txt")
        _ = expect("the item to rename is selected") { $0.active.selected == ["second.txt"] }
        let before = driver.mark
        driver.send("renameColor", ["end": end])
        let answer = driver.waitForLine(after: before) { $0.hasPrefix("[renameColor]") }
        check(answer?.hasPrefix("[renameColor] ok") == true,
              "after renaming in place, ended by \(end), the name is drawn in the label color of an unselected row in the light appearance (\(answer ?? "no answer"))")
    }
    check(names(in: renameFolder) == ["first.txt", "second.txt"], "ending the edit without typing renames nothing (\(names(in: renameFolder)))")

    // MARK: The magnifier and Advanced Search

    // Recents left a results tab in front; a folder gets a tab of its own.
    activate(0)
    driver.send("newTab", ["path": left.path])
    _ = expect("a new tab shows a folder again", isShowing(left))
    func searchBar(_ arguments: [String: String] = [:]) -> String {
        let before = driver.mark
        driver.send("searchBar", arguments)
        return driver.waitForLine(after: before) { $0.hasPrefix("[searchBar]") } ?? "no answer"
    }
    let closedBar = searchBar()
    check(closedBar.contains("visible=no") && closedBar.contains("link=hidden"), "the search bar starts closed, its link hidden (\(closedBar))")
    let openedBar = searchBar(["click": "magnifier"])
    check(openedBar.contains("visible=yes focused=yes link=title"),
          "a click on the magnifier opens the filter at once, with the cursor in it and Advanced Search… beside it (\(openedBar))")
    let narrowBar = searchBar(["width": "220"])
    check(narrowBar.contains("link=symbol"), "in a narrow pane the link shrinks to its symbol (\(narrowBar))")
    check(searchBar().contains("link=title"), "and gets its title back where there is room (\(searchBar()))")
    let advancedBar = searchBar(["click": "advanced"])
    check(advancedBar.contains("advanced=yes") || searchBar().contains("advanced=yes"), "the link opens Advanced Search (\(advancedBar))")
    _ = searchBar(["closeAdvanced": "1"])
    activate(0)
    let reclosedBar = searchBar(["click": "magnifier"])
    check(reclosedBar.contains("visible=no") && reclosedBar.contains("link=hidden"), "a second click on the magnifier closes the filter, as ⌘F does (\(reclosedBar))")

    // MARK: Opening with keys held

    // ⌘ opens in a new tab in the other pane, ⌥ in the other pane, ⌥⌘ in a new tab here.
    let insideFolder = left.appendingPathComponent("KeysOne", isDirectory: true)
    let archiveFolder = left.appendingPathComponent("KeysTwo", isDirectory: true)
    write(insideFolder.appendingPathComponent("one.txt"), "1")
    write(archiveFolder.appendingPathComponent("two.txt"), "2")
    /// The same folder, whether the path came through /private or not.
    func same(_ path: String, _ folder: URL) -> Bool {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path
    }
    func shows(_ folder: URL) -> (Report) -> Bool {
        { !$0.active.loading && same($0.active.directory, folder) }
    }
    func openWithKeys(_ place: String, _ keys: String, _ path: URL? = nil) {
        let before = driver.mark
        var arguments = ["place": place, "keys": keys]
        if let path { arguments["path"] = path.path }
        driver.send("openWithKeys", arguments)
        _ = driver.waitForLine(after: before) { $0.hasPrefix("[openWithKeys]") }
    }
    activate(1)
    check(driver.navigate(to: right) != nil, "the right pane shows its folder")
    activate(0)
    check(driver.navigate(to: left) != nil, "the left pane shows its folder")
    select("KeysOne")
    guard let start = expect("a folder is selected", { $0.active.selected == ["KeysOne"] }) else { return }
    openWithKeys("doubleClick", "both")
    _ = expect("⌥⌘-double-click opens the folder in a new tab, the other pane stays put") {
        $0.openTabs == start.openTabs + 1 && shows(insideFolder)($0) && same($0.other.directory, right) && $0.otherOpenTabs == start.otherOpenTabs
    }
    check(driver.navigate(to: left) != nil, "the new tab goes back to the folder")
    select("KeysTwo")
    _ = expect("another folder is selected") { $0.active.selected == ["KeysTwo"] }
    openWithKeys("doubleClick", "option")
    _ = expect("⌥-double-click opens the folder in the other pane, which takes the cursor, and this pane stays put") {
        shows(archiveFolder)($0) && same($0.other.directory, left) && $0.openTabs == start.otherOpenTabs
    }
    activate(0)
    select("KeysOne")
    guard let beforeKey = expect("the folder is selected again", { $0.active.selected == ["KeysOne"] }) else { return }
    openWithKeys("returnKey", "command")
    _ = expect("⌘↩ opens the folder in a new tab in the other pane, the cursor stays here") {
        $0.otherOpenTabs == beforeKey.otherOpenTabs + 1 && same($0.other.directory, insideFolder)
            && same($0.active.directory, left) && $0.openTabs == beforeKey.openTabs
    }
    select("KeysTwo")
    _ = expect("the other folder is selected again") { $0.active.selected == ["KeysTwo"] }
    openWithKeys("returnKey", "option")
    _ = expect("⌥↩ in the standard layout opens it in the other pane") {
        shows(archiveFolder)($0) && same($0.other.directory, left)
    }
    activate(0)
    select("KeysOne")
    _ = expect("and the first folder once more") { $0.active.selected == ["KeysOne"] }
    openWithKeys("returnKey", "both")
    _ = expect("⌥⌘↩ opens it in a new tab here") { $0.openTabs == beforeKey.openTabs + 1 && shows(insideFolder)($0) }
    activate(0)
    check(driver.navigate(to: archiveFolder) != nil, "this tab opens another folder, with history behind it")
    guard let beforeBack = driver.report() else { return }
    openWithKeys("back", "option")
    _ = expect("⌥-click on Back opens the folder before in the other pane; this pane does not move") {
        shows(insideFolder)($0) && same($0.other.directory, archiveFolder) && $0.otherOpenTabs == beforeBack.openTabs
    }
    activate(0)
    guard let beforeUp = driver.report() else { return }
    openWithKeys("up", "both")
    _ = expect("⌥⌘-click on Enclosing Folder opens it in a new tab") {
        $0.openTabs == beforeUp.openTabs + 1 && shows(left)($0)
    }
    openWithKeys("crumb", "option", root)
    _ = expect("⌥-click on a folder of the path bar opens it in the other pane") {
        shows(root)($0) && same($0.other.directory, left)
    }
    activate(0)
    guard let beforeSidebar = driver.report() else { return }
    openWithKeys("sidebar", "command", third)
    _ = expect("⌘-click on a sidebar folder opens it in a new tab on the other side") {
        $0.otherOpenTabs == beforeSidebar.otherOpenTabs + 1 && same($0.other.directory, third) && $0.active.directory == beforeSidebar.active.directory
    }
    openWithKeys("sidebar", "both", third)
    _ = expect("⌥⌘-click on a sidebar folder opens it in a new tab here") {
        $0.openTabs == beforeSidebar.openTabs + 1 && shows(third)($0)
    }

    // The settings can give a key another destination.
    func openKeyRule(_ key: String, _ destination: String) -> String? {
        let before = driver.mark
        driver.send("openKeyRule", ["key": key, "to": destination])
        return driver.waitForLine(after: before) { $0.hasPrefix("[openKeyRule]") }
    }
    check(openKeyRule("command", "newTab")?.contains("command=newTab") == true, "the settings give ⌘ another destination")
    activate(0)
    check(driver.navigate(to: left) != nil, "the left pane shows its folder again")
    select("KeysOne")
    guard let beforeRule = expect("a folder is selected for the changed key", { $0.active.selected == ["KeysOne"] }) else { return }
    openWithKeys("doubleClick", "command")
    _ = expect("⌘-double-click then opens the folder in a new tab here, the other side stays put") {
        $0.openTabs == beforeRule.openTabs + 1 && shows(insideFolder)($0) && $0.otherOpenTabs == beforeRule.otherOpenTabs
    }
    check(openKeyRule("command", "newTabInOtherPane")?.contains("command=newTabInOtherPane") == true, "and the key goes back to its standard")

    // With nothing selected, Get Info and Copy Path are about the folder
    // shown, as a right-click on empty space means it.
    func infoTargets() -> String? {
        let before = driver.mark
        driver.send("infoTargets")
        return driver.waitForLine(after: before) { $0.hasPrefix("[infoTargets]") }
    }
    activate(0)
    check(driver.navigate(to: left) != nil, "the left pane shows its folder for Get Info")
    select("KeysOne")
    _ = expect("a folder is selected for Get Info") { $0.active.selected == ["KeysOne"] }
    check(infoTargets() == "[infoTargets] KeysOne", "Get Info and Copy Path act on the selection (\(infoTargets() ?? "no answer"))")
    select("no such item anywhere")
    _ = expect("nothing is selected") { $0.active.selected.isEmpty }
    check(infoTargets() == "[infoTargets] \(left.lastPathComponent)", "with nothing selected they act on the folder shown (\(infoTargets() ?? "no answer"))")

    // The context menu on empty space is about the folder shown: nothing
    // to open, and no ⌥ variant that could not be used.
    func contextMenu() -> [String] {
        let before = driver.mark
        driver.send("contextMenu")
        let line = driver.waitForLine(after: before) { $0.hasPrefix("[contextMenu]") } ?? ""
        return line.dropFirst("[contextMenu] ".count).split(separator: "|").map(String.init)
    }
    let emptyMenu = contextMenu()
    check(!emptyMenu.contains("Open") && !emptyMenu.contains("Open With") && !emptyMenu.contains("Always Open With")
          && !emptyMenu.contains("Delete Immediately…") && !emptyMenu.contains("Move to Trash") && emptyMenu.contains("Get Info")
          && emptyMenu.contains("New Folder") && emptyMenu.contains("Paste") && !emptyMenu.contains("Copy"),
          "with nothing selected the menu is about the folder shown: New Folder and Paste, no Open or Move to Trash (\(emptyMenu))")
    select("KeysOne")
    _ = expect("a folder is selected for the menu") { $0.active.selected == ["KeysOne"] }
    let folderMenu = contextMenu()
    check(folderMenu.contains("Show Treemap") && !folderMenu.contains("View as Text") && !folderMenu.contains("Edit"),
          "a folder has Show Treemap but no View as Text or Edit (\(folderMenu))")
    check(folderMenu.contains("Open") && folderMenu.contains("Open With") && !folderMenu.contains("Always Open With")
          && folderMenu.contains("Delete Immediately…"),
          "a folder has Open With and Delete Immediately, but no Always Open With (\(folderMenu))")
    write(left.appendingPathComponent("menu file.txt"), "m")
    _ = expect("a file appears for the menu") { $0.active.first.contains("menu file.txt") }
    select("menu file.txt")
    _ = expect("a file is selected for the menu") { $0.active.selected == ["menu file.txt"] }
    let fileMenu = contextMenu()
    check(fileMenu.contains("Always Open With") && fileMenu.contains("Delete Immediately…"),
          "a file has Always Open With as well (\(fileMenu))")
    // Only what applies to one text file: no folder commands, no
    // comparing or extracting, nothing for a free spot.
    check(fileMenu.contains("Make Alias") && fileMenu.contains("View as Text") && fileMenu.contains("Open In")
          && !fileMenu.contains("New Folder") && !fileMenu.contains("Show Treemap")
          && !fileMenu.contains("Compare Folders…") && !fileMenu.contains("Extract") && !fileMenu.contains("Batch Rename…")
          && !fileMenu.contains("Open in Other Pane"),
          "a file's menu has only what applies to it (\(fileMenu))")

    // MARK: Copying blocks between compared files

    let mergeLeft = root.appendingPathComponent("merge-left.txt")
    let mergeRight = root.appendingPathComponent("merge-right.txt")
    write(mergeLeft, "one\ntwo\nthree\nfour\n")
    write(mergeRight, "one\nTWO\nthree\nFOUR\n")
    func merge(_ action: String, _ arguments: [String: String] = [:]) -> [String: Any] {
        let before = driver.mark
        var info = arguments
        info["action"] = action
        driver.send("merge", info)
        let line = driver.waitForLine(after: before) { $0.hasPrefix("[merge] ") } ?? ""
        return (try? JSONSerialization.jsonObject(with: Data(line.dropFirst("[merge] ".count).utf8)) as? [String: Any]) ?? [:]
    }
    var state = merge("compare", ["left": mergeLeft.path, "right": mergeRight.path])
    check(state["comparing"] as? Bool == true && state["hunks"] as? Int == 2, "two files are compared in the preview areas (\(state))")
    state = merge("send", ["side": "left", "index": "0"])
    check(state["hunks"] as? Int == 1 && state["modifiedRight"] as? Bool == true && state["modifiedLeft"] as? Bool == false,
          "an arrow on the left copies its block into the right file, in memory (\(state))")
    check(state["saveShownRight"] as? Bool == true && state["saveShownLeft"] as? Bool == false,
          "only the modified side shows its Save button (\(state))")
    check((try? String(contentsOf: mergeRight, encoding: .utf8)) == "one\nTWO\nthree\nFOUR\n", "the file is untouched before saving")
    // A snapshot for a look at the arrows and the Save button, when asked for.
    if let folder = ProcessInfo.processInfo.environment["GUBU_UITEST_SNAPSHOTS"] {
        let before = driver.mark
        driver.send("snapshot", ["path": folder + "/compare-merge.png"])
        _ = driver.waitForLine(after: before) { $0.hasPrefix("[snapshot]") }
    }
    state = merge("undo")
    check(state["hunks"] as? Int == 2 && state["modifiedRight"] as? Bool == false && state["canRedo"] as? Bool == true, "undo takes the block back (\(state))")
    state = merge("redo")
    check(state["hunks"] as? Int == 1 && state["modifiedRight"] as? Bool == true, "redo copies it again (\(state))")
    state = merge("send", ["side": "right", "index": "0"])
    check(state["hunks"] as? Int == 0 && state["modifiedLeft"] as? Bool == true, "an arrow on the right copies into the left file (\(state))")
    state = merge("save", ["side": "right"])
    check(state["modifiedRight"] as? Bool == false && state["modifiedLeft"] as? Bool == true, "Save writes only its side (\(state))")
    check((try? String(contentsOf: mergeRight, encoding: .utf8)) == "one\ntwo\nthree\nFOUR\n", "the saved file has the copied block")
    check((try? String(contentsOf: mergeLeft, encoding: .utf8)) == "one\ntwo\nthree\nfour\n", "the other file is not written before its Save")
    check((state["undoTitle"] as? String ?? "").contains("merge-right.txt"), "Undo names the save (\(state))")
    state = merge("undo")
    check(state["modifiedRight"] as? Bool == true && (try? String(contentsOf: mergeRight, encoding: .utf8)) == "one\nTWO\nthree\nFOUR\n",
          "undo of a save writes the earlier text back and the side is unsaved again (\(state))")
    state = merge("redo")
    check(state["modifiedRight"] as? Bool == false && (try? String(contentsOf: mergeRight, encoding: .utf8)) == "one\ntwo\nthree\nFOUR\n",
          "redo of a save writes the saved text again (\(state))")
    answers("cancel")
    state = merge("exit", ["side": "left"])
    check(state["comparing"] as? Bool == true, "Cancel in the unsaved-changes question keeps the comparison (\(state))")
    answers("dontSave")
    state = merge("exit", ["side": "left"])
    check(state["comparing"] as? Bool == false, "Don’t Save ends the comparison (\(state))")
    check(!(state["undoTitle"] as? String ?? "").contains("Copy Block"), "the dropped blocks leave the undo history (\(state))")
    state = merge("undo")
    check((try? String(contentsOf: mergeRight, encoding: .utf8)) == "one\nTWO\nthree\nFOUR\n",
          "a save stays undoable after its comparison is closed (\(state))")
    state = merge("redo")
    check((try? String(contentsOf: mergeLeft, encoding: .utf8)) == "one\ntwo\nthree\nfour\n", "Don’t Save leaves the file as it was")

    // A Latin-1 file that gets characters Latin-1 can't store is saved as UTF-8 when asked.
    let latinFile = root.appendingPathComponent("latin.txt")
    let unicodeFile = root.appendingPathComponent("unicode.txt")
    try? Data([0x63, 0x61, 0x66, 0xE9, 0x0A]).write(to: latinFile)
    write(unicodeFile, "日本\n")
    state = merge("compare", ["left": latinFile.path, "right": unicodeFile.path])
    state = merge("send", ["side": "right", "index": "0"])
    check(state["modifiedLeft"] as? Bool == true, "a block goes into the Latin-1 file (\(state))")
    answers("cancel")
    state = merge("save", ["side": "left"])
    check(state["modifiedLeft"] as? Bool == true && (try? Data(contentsOf: latinFile)) == Data([0x63, 0x61, 0x66, 0xE9, 0x0A]),
          "Cancel on Save as UTF-8 leaves the file alone (\(state))")
    answers("utf8")
    state = merge("save", ["side": "left"])
    check(state["modifiedLeft"] as? Bool == false && (try? Data(contentsOf: latinFile)) == Data("日本\n".utf8),
          "Save as UTF-8 writes the file as UTF-8 (\(state))")
    state = merge("exit", ["side": "left"])
    check(state["comparing"] as? Bool == false, "a saved comparison ends without a question (\(state))")

    // MARK: Welcome window

    func welcome(_ arguments: [String: Any] = [:]) -> String {
        let before = driver.mark
        driver.send("welcome", arguments)
        return driver.waitForLine(after: before) { $0.hasPrefix("[welcome]") } ?? "no answer"
    }
    var says = welcome(["open": "1"])
    check(says.contains("page=0") && says.contains("Welcome to Gubu"), "the welcome window opens from the Help menu (\(says))")
    var mark = driver.mark
    _ = welcome(["press": "Deutsch"])
    says = welcome()
    check(says.contains("Willkommen bei Gubu"), "a language shows at once on the first page (\(says))")
    _ = welcome(["press": "Weiter"])
    check(driver.waitForLine(after: mark) { $0 == "[restart] 1" } != nil, "and Gubu restarts for it, going on with the second page")
    _ = welcome(["press": "English"])
    says = welcome(["press": "Continue"])
    check(says.contains("page=1") && says.contains("⌃⌘C"), "Finder style is explained with the keys in use (\(says))")
    says = welcome(["press": "Commander Style"])
    check(says.contains("F5 | ⌥5") && says.contains("Right-click"), "Commander style with its own (\(says))")
    mark = driver.mark
    press("\u{F706}")
    check(driver.waitForLine(after: mark) { $0 == "[menuKey] true" } != nil, "and F3 views a file from then on")
    press("\u{F706}")
    check(welcome(["press": "Start with an empty favorites list"]).contains("no button"), "favorites of one's own are not offered to be emptied")
    says = welcome(["press": "Mark with the left mouse button"])
    check(says.contains("⌘-click") && !says.contains("Right-click"), "either mouse button can mark (\(says))")
    _ = welcome(["press": "Mark with the left mouse button"])
    says = welcome(["press": "Finder Style"])
    check(says.contains("⌃⌘C"), "Finder style brings the usual keys back (\(says))")
    says = welcome(["press": "With the keys of Windows and Linux"])
    _ = welcome(["press": "Continue"])
    says = welcome()
    check(says.contains("page=2") && says.contains("⌃H"), "later pages show the keys of the layout chosen (\(says))")
    _ = welcome(["press": "Back"])
    _ = welcome(["press": "With the keys of Windows and Linux"])
    says = welcome(["press": "Continue"])
    check(says.contains("⇧⌘."), "and follow it when it changes (\(says))")
    says = welcome(["press": "More information"])
    let infoWidth = says.range(of: "width=").flatMap { Int(says[$0.upperBound...].prefix { $0.isNumber }) } ?? 0
    check(infoWidth > 100, "an ⓘ shows its text (\(says))")
    _ = welcome(["press": "Show hidden files"])
    write(left.appendingPathComponent(".welcome-hidden"), "x")
    driver.navigate(to: left)
    _ = expect("hidden files show at once") { $0.active.first.contains(".welcome-hidden") }
    _ = welcome(["press": "Show hidden files"])
    _ = expect("and go again") { !$0.active.first.contains(".welcome-hidden") }
    _ = welcome(["press": "Continue"])
    says = welcome(["press": "Continue"])
    check(says.contains("page=4") && says.contains("⌘P") && says.contains("⌘K"), "the last page shows the tricks with their keys (\(says))")
    says = welcome(["press": "Get Started"])
    check(says == "[welcome] closed", "Get Started closes the window (\(says))")

    // MARK: Selecting as in Total Commander

    let marks = root.appendingPathComponent("marks", isDirectory: true)
    for name in ["alpha.txt", "beta.txt", "gamma.txt", "Neue Datei.txt", "zeta.txt"] { write(marks.appendingPathComponent(name), name) }
    write(marks.appendingPathComponent("Sub/inside.txt"), "x")
    activate(0)
    func key(_ code: Int, _ characters: String = "", _ modifiers: Int = 0) {
        driver.send("listKey", ["code": "\(code)", "characters": characters, "modifiers": "\(modifiers)"])
    }
    func click(_ name: String, _ extra: [String: String] = [:]) { driver.send("listClick", extra.merging(["name": name]) { a, _ in a }) }
    func contextTargets(_ values: [String: String]) -> String? {
        let before = driver.mark
        driver.send("contextTargets", values)
        return driver.waitForLine(after: before) { $0.hasPrefix("[contextTargets]") }
    }
    // A second click on a name renames only within 2.5 seconds.
    func isRenaming(clicksApart pause: TimeInterval) -> Bool {
        // Selected beforehand: the Finder selection takes no click while
        // another app is in front, as in a test run.
        select("alpha.txt")
        Thread.sleep(forTimeInterval: 0.3)
        click("alpha.txt")
        Thread.sleep(forTimeInterval: pause)
        click("alpha.txt")
        Thread.sleep(forTimeInterval: 1.2)
        let before = driver.mark
        driver.send("editedText")
        let renaming = driver.waitForLine(after: before) { $0.hasPrefix("[editedText]") } == "[editedText] alpha.txt"
        if renaming { driver.send("numberKey", ["code": "53", "modifiers": "0", "characters": "\u{1B}"]) }
        Thread.sleep(forTimeInterval: 0.3)
        return renaming
    }
    check(driver.navigate(to: marks) != nil, "a folder opens for renaming by click")
    for style in ["finder", "commander", "commanderLeft"] {
        driver.send("selectionStyle", ["name": style])
        check(isRenaming(clicksApart: 1), "a second click after a second renames (\(style))")
        check(!isRenaming(clicksApart: 3), "after three seconds it does not (\(style))")
        Thread.sleep(forTimeInterval: 2.6)
    }
    driver.send("selectionStyle", ["name": "finder"])
    select("Sub")
    _ = expect("the first item is selected again") { $0.active.selected == ["Sub"] }
    let down = "\u{F701}"
    driver.send("selectionStyle", ["name": "commander"])
    check(driver.navigate(to: marks) != nil, "a folder opens with the commander selection")
    _ = expect("the cursor is on the first item and commands act on it") { $0.active.cursor == "Sub" && $0.active.selected == ["Sub"] }
    key(125, down)
    _ = expect("an arrow key moves the cursor") { $0.active.cursor == "alpha.txt" && $0.active.selected == ["alpha.txt"] }
    key(49, " ")
    _ = expect("Space marks the file and the cursor stays") { $0.active.cursor == "alpha.txt" && $0.active.selected == ["alpha.txt"] }
    key(125, down)
    key(125, down)
    _ = expect("the mark stays while the cursor moves on") { $0.active.cursor == "gamma.txt" && $0.active.selected == ["alpha.txt"] }
    key(114, "\u{F746}")
    _ = expect("Insert marks and moves down") { $0.active.cursor == "Neue Datei.txt" && $0.active.selected == ["alpha.txt", "gamma.txt"] }
    key(126, "\u{F700}", 2)
    _ = expect("⇧↑ marks and moves up") { $0.active.cursor == "gamma.txt" && $0.active.selected == ["alpha.txt", "gamma.txt", "Neue Datei.txt"] }
    click("beta.txt")
    _ = expect("a click moves the cursor and keeps the marks") { $0.active.cursor == "beta.txt" && $0.active.selected == ["alpha.txt", "gamma.txt", "Neue Datei.txt"] }
    click("gamma.txt")
    _ = expect("also a click on a marked file") { $0.active.cursor == "gamma.txt" && $0.active.selected.count == 3 }
    click("gamma.txt", ["right": "1"])
    _ = expect("a right-click takes a mark away") { $0.active.cursor == "gamma.txt" && $0.active.selected == ["alpha.txt", "Neue Datei.txt"] }
    click("zeta.txt", ["modifiers": "1"])
    _ = expect("a ⌘-click marks") { $0.active.selected == ["alpha.txt", "Neue Datei.txt", "zeta.txt"] }
    check(contextTargets(["name": "beta.txt"]) == "[contextTargets] beta.txt", "a context menu on a file that is not marked is about that file")
    check(contextTargets(["name": "zeta.txt"]) == "[contextTargets] alpha.txt,Neue Datei.txt,zeta.txt", "on a marked file it is about all marked ones")
    check(contextTargets([:]) == "[contextTargets] ", "on free space it is about the folder")
    invoke("refresh:")
    Thread.sleep(forTimeInterval: 0.4)
    _ = expect("a reload keeps marks and cursor") { $0.active.cursor == "zeta.txt" && $0.active.selected == ["alpha.txt", "Neue Datei.txt", "zeta.txt"] }
    driver.send("theme", ["id": "nord"])
    _ = expect("so does another theme") { $0.active.cursor == "zeta.txt" && $0.active.selected.count == 3 }
    driver.send("theme", ["id": "system"])
    key(53, "\u{1B}")
    _ = expect("Esc takes all marks away") { $0.active.selected == [$0.active.cursor] }
    click("alpha.txt", ["right": "1", "to": "gamma.txt"])
    _ = expect("dragging with the right button marks the files passed") { $0.active.selected == ["alpha.txt", "beta.txt", "gamma.txt"] }
    key(53, "\u{1B}")
    key(115)
    _ = expect("Home goes to the first item") { $0.active.cursor == "Sub" }
    key(119, "", 2)
    _ = expect("⇧End marks everything down to the last") { $0.active.cursor == "zeta.txt" && $0.active.selected.count == 6 }
    key(53, "\u{1B}")
    key(67, "*")
    _ = expect("* with nothing marked marks everything") { $0.active.selected.count == 6 }
    key(53, "\u{1B}")
    key(67, "*", 2)
    _ = expect("⇧ and the keypad's * marks the files only") { $0.active.selected.count == 5 && !$0.active.selected.contains("Sub") }
    key(53, "\u{1B}")
    for (code, letter) in [(45, "n"), (14, "e"), (32, "u")] { key(code, letter) }
    _ = expect("typing a name's first letters goes to the file") { $0.active.cursor == "Neue Datei.txt" }
    click("alpha.txt", ["right": "1"])
    click("beta.txt", ["right": "1"])
    click("zeta.txt")
    invoke("copyToOtherPane:")
    let marksTarget = URL(fileURLWithPath: driver.report()?.other.directory ?? "/nowhere")
    check(waitUntil { names(in: marksTarget).contains("alpha.txt") && names(in: marksTarget).contains("beta.txt") }, "Copy copies the marked files (\(names(in: marksTarget)))")
    check(!names(in: marksTarget).contains("zeta.txt"), "and not the one under the cursor")
    write(marks.appendingPathComponent("2024 Rechnung.txt"), "x")
    _ = expect("a file named with digits is listed") { $0.active.first.contains("2024 Rechnung.txt") }
    // Letters typed shortly before would still count.
    Thread.sleep(forTimeInterval: 2)
    for (code, digit) in [(19, "2"), (29, "0"), (19, "2"), (21, "4")] { key(code, digit) }
    _ = expect("plain digits go to a file as well") { $0.active.cursor == "2024 Rechnung.txt" && $0.active.selected == ["alpha.txt", "beta.txt"] }
    driver.send("selectionStyle", ["name": "finder"])
    _ = expect("back in Finder's way the marked files are selected") { $0.active.selected == ["alpha.txt", "beta.txt"] }

    // MARK: The same among icons

    driver.send("selectionStyle", ["name": "commander"])
    _ = iconSize(["mode": "icon", "size": "60"])
    Thread.sleep(forTimeInterval: 0.4)
    _ = expect("switching to icons keeps the marks") { $0.active.selected == ["alpha.txt", "beta.txt"] }
    key(53, "\u{1B}")
    _ = expect("Esc takes the marks away among icons too") { $0.active.selected == [$0.active.cursor] }
    click("alpha.txt")
    _ = expect("a click on a tile moves the cursor") { $0.active.cursor == "alpha.txt" && $0.active.selected == ["alpha.txt"] }
    key(49, " ")
    key(124, "\u{F703}")
    _ = expect("Space marks a tile, the mark stays while the cursor moves on") { $0.active.cursor == "beta.txt" && $0.active.selected == ["alpha.txt"] }
    key(124, "\u{F703}", 2)
    _ = expect("⇧→ marks and moves on") { $0.active.cursor == "gamma.txt" && $0.active.selected == ["alpha.txt", "beta.txt"] }
    click("zeta.txt")
    _ = expect("a click on another tile keeps the marks") { $0.active.cursor == "zeta.txt" && $0.active.selected == ["alpha.txt", "beta.txt"] }
    click("alpha.txt")
    _ = expect("also one on a marked tile") { $0.active.cursor == "alpha.txt" && $0.active.selected == ["alpha.txt", "beta.txt"] }
    click("beta.txt", ["right": "1"])
    _ = expect("a right-click on a tile takes its mark away") { $0.active.cursor == "beta.txt" && $0.active.selected == ["alpha.txt"] }
    click("zeta.txt", ["modifiers": "1"])
    _ = expect("a ⌘-click marks a tile") { $0.active.selected == ["alpha.txt", "zeta.txt"] }
    check(contextTargets(["name": "beta.txt"]) == "[contextTargets] beta.txt", "a context menu on an unmarked tile is about that file")
    check(contextTargets(["name": "zeta.txt"]) == "[contextTargets] alpha.txt,zeta.txt", "on a marked tile it is about all marked ones")
    invoke("refresh:")
    Thread.sleep(forTimeInterval: 0.4)
    _ = expect("a reload keeps marks and cursor among icons") { $0.active.cursor == "zeta.txt" && $0.active.selected == ["alpha.txt", "zeta.txt"] }
    key(53, "\u{1B}")
    click("alpha.txt", ["right": "1", "to": "gamma.txt"])
    _ = expect("dragging with the right button marks the tiles passed") { Set(["alpha.txt", "gamma.txt"]).isSubset(of: $0.active.selected) }
    key(53, "\u{1B}")
    key(115)
    _ = expect("Home goes to the first tile") { $0.active.cursor == "2024 Rechnung.txt" || $0.active.cursor == "Sub" }
    key(119, "", 2)
    _ = expect("⇧End marks every tile on the way") { $0.active.selected.count == 7 }
    key(53, "\u{1B}")
    Thread.sleep(forTimeInterval: 2)
    for (code, letter) in [(45, "n"), (14, "e"), (32, "u")] { key(code, letter) }
    _ = expect("typing a name's first letters goes to the tile") { $0.active.cursor == "Neue Datei.txt" }
    click("gamma.txt", ["right": "1"])
    driver.send("listFrame", ["name": "zeta.txt"])
    Thread.sleep(forTimeInterval: 0.3)
    _ = expect("with the right button marking, the left one draws no frame around tiles") { $0.active.selected == ["gamma.txt"] }
    _ = iconSize(["mode": "list"])
    Thread.sleep(forTimeInterval: 0.4)
    _ = expect("back in the list the marks are the same") { $0.active.selected == ["gamma.txt"] }
    driver.send("listFrame", ["name": "zeta.txt"])
    Thread.sleep(forTimeInterval: 0.3)
    _ = expect("nor in the list") { $0.active.selected == ["gamma.txt"] }
    key(53, "\u{1B}")

    // MARK: Total Commander's other mouse mode: the left button marks

    driver.send("selectionStyle", ["name": "commanderLeft"])
    for mode in ["list", "icon"] {
        _ = iconSize(["mode": mode])
        Thread.sleep(forTimeInterval: 0.4)
        click("gamma.txt")
        driver.send("listFrame", ["name": "zeta.txt"])
        _ = expect("\(mode): a frame drawn with the left button marks") { $0.active.selected.contains("zeta.txt") && !$0.active.selected.contains("alpha.txt") }
        click("alpha.txt")
        _ = expect("\(mode): a plain click takes the marks away") { $0.active.cursor == "alpha.txt" && $0.active.selected == ["alpha.txt"] }
        click("beta.txt", ["modifiers": "1"])
        _ = expect("\(mode): ⌘-click adds to the file clicked before") { $0.active.selected == ["alpha.txt", "beta.txt"] }
        key(125, down)
        _ = expect("\(mode): the marks stay while the keys move the cursor") { $0.active.selected == ["alpha.txt", "beta.txt"] }
        click("alpha.txt")
        _ = expect("\(mode): a click on a marked file takes the marks away too") { $0.active.cursor == "alpha.txt" && $0.active.selected == ["alpha.txt"] }
        click("zeta.txt", ["modifiers": "2"])
        _ = expect("\(mode): ⇧-click marks a range") { $0.active.selected == ["alpha.txt", "beta.txt", "gamma.txt", "Neue Datei.txt", "zeta.txt"] }
        click("gamma.txt", ["modifiers": "2"])
        _ = expect("\(mode): and the next one changes it") { $0.active.selected == ["alpha.txt", "beta.txt", "gamma.txt"] }
        click("beta.txt")
        key(49, " ")
        key(125, down)
        _ = expect("\(mode): Space marks here as well") { $0.active.selected == ["beta.txt"] && $0.active.cursor != "beta.txt" }
    }
    _ = iconSize(["mode": "list"])
    key(53, "\u{1B}")
    driver.send("selectionStyle", ["name": "finder"])
    key(125, down)
    _ = expect("and an arrow key selects one file alone") { $0.active.selected.count == 1 }
    Thread.sleep(forTimeInterval: 2)
    for (code, letter) in [(45, "n"), (14, "e"), (32, "u")] { key(code, letter) }
    _ = expect("typing goes to the file in Finder's way too") { $0.active.selected == ["Neue Datei.txt"] }
    let alone = driver.report()?.active.selected ?? []
    driver.send("theme", ["id": "nord"])
    _ = expect("which stays selected in another theme") { !alone.isEmpty && $0.active.selected == alone }
    driver.send("theme", ["id": "system"])

    // MARK: Folders and files handed over by another app

    let handed = root.appendingPathComponent("handed", isDirectory: true)
    for name in ["one.txt", "two.txt", "three.txt"] { write(handed.appendingPathComponent(name), name) }
    write(handed.appendingPathComponent("Inner/deep.txt"), "x")
    write(handed.appendingPathComponent("Inner/another.txt"), "x")
    activate(0)
    driver.send("openFromOutside", ["paths": handed.path])
    _ = expect("a folder handed over opens") { isShowing(handed)($0) }
    driver.send("openFromOutside", ["paths": handed.path + "/Inner/deep.txt"])
    _ = expect("a file is selected in its folder") { isShowing(handed.appendingPathComponent("Inner"))($0) && $0.active.selected == ["deep.txt"] }
    invoke("togglePreviewArea:")
    driver.send("openFromOutside", ["paths": handed.path + "/three.txt"])
    let handedPreview = previewState("three.txt")
    check(handedPreview?.contains("file=three.txt ") == true && handedPreview?.contains("wasVisible=true") == true,
          "the file shows in the preview area, which opens for it (\(handedPreview ?? "no answer"))")
    driver.send("openFromOutside", ["paths": handed.path + "/one.txt|" + handed.path + "/two.txt"])
    _ = expect("several files are selected together, in the tab that shows their folder") { isShowing(handed)($0) && Set($0.active.selected) == ["one.txt", "two.txt"] }
    invoke("closeTab:")
    invoke("closeTab:")

    // MARK: Syntax colors follow the theme

    let code = root.appendingPathComponent("colors.swift")
    write(code, "let answer = 42\n")
    activate(0)
    driver.send("theme", ["id": "solarized-light"])
    _ = driver.navigate(to: root)
    select("colors.swift")
    _ = expect("a code file is selected") { $0.active.selected == ["colors.swift"] }
    func previewColor(until condition: (String) -> Bool) -> String {
        let deadline = Date().addingTimeInterval(10)
        var last = ""
        while Date() < deadline {
            let before = driver.mark
            driver.send("previewColor")
            last = driver.waitForLine(after: before) { $0.hasPrefix("[previewColor]") } ?? ""
            if condition(last) { return last }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return last
    }
    func isSyntaxColor(_ line: String) -> Bool {
        line.contains("colors.swift") && !line.hasSuffix(" none") && !line.hasSuffix(" system")
    }
    let lightColor = previewColor(until: isSyntaxColor)
    driver.send("theme", ["id": "solarized-dark"])
    let darkColor = previewColor { isSyntaxColor($0) && $0 != lightColor }
    check(lightColor.contains("colors.swift") && darkColor.contains("colors.swift") && lightColor != darkColor,
          "the code is colored again for a dark theme, without Reload (\(lightColor) → \(darkColor))")
    driver.send("theme", ["id": "system"])
}
