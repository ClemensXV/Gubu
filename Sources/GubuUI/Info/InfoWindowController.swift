import AppKit
import GubuCore
import UniformTypeIdentifiers

/// A compact Get Info panel for the current selection (⌘I).
///
/// One window is reused per browser window: asking for info on another
/// selection updates the same panel instead of stacking windows.
@MainActor
public final class InfoWindowController: NSWindowController {
    private let iconView = NSImageView()
    private let nameField = NSTextField(labelWithString: "")
    private let pathField = NSTextField(labelWithString: "")
    private let grid = NSGridView(views: [])

    private let labels = [
        NSLocalizedString("Kind", comment: "Get Info label"),
        NSLocalizedString("Size", comment: "Get Info label"),
        NSLocalizedString("Where", comment: "Get Info label"),
        NSLocalizedString("Created", comment: "Get Info label"),
        NSLocalizedString("Modified", comment: "Get Info label"),
        NSLocalizedString("Permissions", comment: "Get Info label"),
        NSLocalizedString("Owner", comment: "Get Info label")
    ]
    private var valueFields: [NSTextField] = []

    // Checksum, computed only when asked: hashing a large file takes time.
    private let checksumPopup = NSPopUpButton()
    private let checksumButton = NSButton()
    private let checksumSpinner = NSProgressIndicator()
    private let checksumField = NSTextField(labelWithString: "")
    private let checksumCopy = NSButton()
    private let checksumMatch = NSTextField(labelWithString: "")
    private var checksumRows: [NSGridRow] = []
    private var checksumTask: Task<Void, Never>?
    private var checksumURL: URL?

    public init() {
        let window = ClickThroughWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 330),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("Info", comment: "Get Info window title")
        window.setContentSize(NSSize(width: 460, height: 400))
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        TestWindowPlacement.place(window)

        super.init(window: window)
        configureContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    public func showInfo(for urls: [URL]) {
        guard let first = urls.first else { return }
        update(urls, first: first)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Layout

    private func configureContent() {
        guard let content = window?.contentView else { return }

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 64).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 64).isActive = true

        nameField.font = .boldSystemFont(ofSize: NSFont.systemFontSize + 2)
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.translatesAutoresizingMaskIntoConstraints = false

        pathField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pathField.textColor = .secondaryLabelColor
        pathField.lineBreakMode = .byTruncatingMiddle
        pathField.translatesAutoresizingMaskIntoConstraints = false

        let headerText = NSStackView(views: [nameField, pathField])
        headerText.orientation = .vertical
        headerText.alignment = .leading
        headerText.spacing = 2
        headerText.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let header = NSStackView(views: [iconView, headerText])
        header.orientation = .horizontal
        header.alignment = .top
        header.spacing = 12
        header.translatesAutoresizingMaskIntoConstraints = false

        for _ in labels {
            let field = NSTextField(labelWithString: "—")
            field.lineBreakMode = .byTruncatingMiddle
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            valueFields.append(field)
        }

        for (index, label) in labels.enumerated() {
            let name = NSTextField(labelWithString: label)
            name.textColor = .secondaryLabelColor
            name.alignment = .right
            grid.addRow(with: [name, valueFields[index]])
        }
        configureChecksum()
        grid.rowSpacing = 6
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        grid.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(header)
        content.addSubview(grid)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),

            grid.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 16),
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -18),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16)
        ])
    }

    // MARK: - Checksum

    private func configureChecksum() {
        checksumPopup.addItems(withTitles: ChecksumAlgorithm.allCases.map(\.rawValue))
        checksumPopup.selectItem(withTitle: UserDefaults.standard.string(forKey: "Gubu.checksum.algorithm") ?? ChecksumAlgorithm.sha256.rawValue)
        checksumPopup.controlSize = .small
        checksumPopup.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        checksumPopup.target = self
        checksumPopup.action = #selector(algorithmChanged(_:))
        checksumPopup.toolTip = NSLocalizedString("The kind of checksum. Download pages usually name the one they list.", comment: "Get Info checksum popup tooltip")

        checksumButton.title = NSLocalizedString("Calculate", comment: "Get Info checksum button")
        checksumButton.bezelStyle = .rounded
        checksumButton.controlSize = .small
        checksumButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        checksumButton.target = self
        checksumButton.action = #selector(calculateChecksum(_:))
        checksumButton.toolTip = NSLocalizedString("Read the whole file and calculate its checksum. If the clipboard holds a checksum, Gubu says whether it matches.", comment: "Get Info checksum button tooltip")

        checksumSpinner.style = .spinning
        checksumSpinner.controlSize = .small
        checksumSpinner.isDisplayedWhenStopped = false

        let controls = NSStackView(views: [checksumPopup, checksumButton, checksumSpinner])
        controls.orientation = .horizontal
        controls.spacing = 6

        checksumField.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        checksumField.isSelectable = true
        checksumField.lineBreakMode = .byCharWrapping
        checksumField.maximumNumberOfLines = 4
        checksumField.preferredMaxLayoutWidth = 300
        checksumField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        checksumCopy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: NSLocalizedString("Copy Checksum", comment: "Get Info button"))
        checksumCopy.isBordered = false
        checksumCopy.target = self
        checksumCopy.action = #selector(copyChecksum(_:))
        checksumCopy.toolTip = NSLocalizedString("Copy Checksum", comment: "Get Info button")
        checksumCopy.isHidden = true

        let result = NSStackView(views: [checksumField, checksumCopy])
        result.orientation = .horizontal
        result.alignment = .top
        result.spacing = 4

        checksumMatch.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let name = NSTextField(labelWithString: NSLocalizedString("Checksum", comment: "Get Info label"))
        name.textColor = .secondaryLabelColor
        name.alignment = .right
        checksumRows = [
            grid.addRow(with: [name, controls]),
            grid.addRow(with: [NSGridCell.emptyContentView, result]),
            grid.addRow(with: [NSGridCell.emptyContentView, checksumMatch])
        ]
    }

    private var algorithm: ChecksumAlgorithm {
        ChecksumAlgorithm(rawValue: checksumPopup.titleOfSelectedItem ?? "") ?? .sha256
    }

    private func resetChecksum(for url: URL?) {
        checksumTask?.cancel()
        checksumTask = nil
        checksumURL = url
        checksumSpinner.stopAnimation(nil)
        checksumButton.isEnabled = url != nil
        checksumButton.title = NSLocalizedString("Calculate", comment: "Get Info checksum button")
        checksumField.stringValue = ""
        checksumCopy.isHidden = true
        checksumMatch.stringValue = ""
        // Only single files have a checksum.
        for (index, row) in checksumRows.enumerated() {
            row.isHidden = url == nil || (index > 0 && checksumField.stringValue.isEmpty)
        }
    }

    @objc private func algorithmChanged(_ sender: Any?) {
        UserDefaults.standard.set(algorithm.rawValue, forKey: "Gubu.checksum.algorithm")
        resetChecksum(for: checksumURL)
    }

    @objc private func calculateChecksum(_ sender: Any?) {
        guard let url = checksumURL else { return }
        if checksumTask != nil {
            // The button reads Stop while calculating.
            resetChecksum(for: url)
            return
        }
        let algorithm = self.algorithm
        checksumSpinner.startAnimation(nil)
        checksumButton.title = NSLocalizedString("Stop", comment: "Get Info checksum button while calculating")
        checksumTask = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Checksum.compute(algorithm, of: url) }
            }.value
            guard let self, !Task.isCancelled, self.checksumURL == url else { return }
            self.checksumTask = nil
            self.checksumSpinner.stopAnimation(nil)
            self.checksumButton.title = NSLocalizedString("Calculate", comment: "Get Info checksum button")
            switch result {
            case .success(let digest):
                self.show(digest: digest, algorithm: algorithm)
            case .failure(let error):
                self.checksumField.stringValue = error.localizedDescription
                self.checksumRows[1].isHidden = false
            }
        }
    }

    private func show(digest: String, algorithm: ChecksumAlgorithm) {
        checksumField.stringValue = digest
        checksumCopy.isHidden = false
        checksumRows[1].isHidden = false
        // A checksum copied from a download page is compared right away.
        let clipboard = NSPasteboard.general.string(forType: .string) ?? ""
        let candidate = clipboard.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        let looksLikeChecksum = candidate.count == algorithm.hexLength && candidate.allSatisfy(\.isHexDigit)
        if Checksum.matches(clipboard, digest: digest) {
            checksumMatch.stringValue = NSLocalizedString("✓ Matches the checksum on the clipboard", comment: "Get Info checksum result")
            checksumMatch.textColor = .systemGreen
            checksumRows[2].isHidden = false
        } else if looksLikeChecksum {
            checksumMatch.stringValue = NSLocalizedString("✗ Does not match the checksum on the clipboard", comment: "Get Info checksum result")
            checksumMatch.textColor = .systemRed
            checksumRows[2].isHidden = false
        } else {
            checksumRows[2].isHidden = true
        }
    }

    @objc private func copyChecksum(_ sender: Any?) {
        guard !checksumField.stringValue.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(checksumField.stringValue, forType: .string)
    }

    // MARK: - Content

    private func update(_ urls: [URL], first: URL) {
        let single = urls.count == 1
        window?.title = single
            ? String(format: NSLocalizedString("%@ Info", comment: "Get Info window title; %@ is the item name"), first.lastPathComponent)
            : String(format: NSLocalizedString("%ld Items Info", comment: "Get Info window title for several items"), urls.count)

        iconView.image = single
            ? NSWorkspace.shared.icon(forFile: first.path)
            : NSImage(named: NSImage.multipleDocumentsName)
        nameField.stringValue = single
            ? first.lastPathComponent
            : String(format: NSLocalizedString("%ld items", comment: "Item count"), urls.count)
        pathField.stringValue = single
            ? first.path
            : commonParent(of: urls) ?? NSLocalizedString("Multiple locations", comment: "Get Info: items from different folders")

        var isDirectory: ObjCBool = false
        let isFile = single && FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        resetChecksum(for: isFile ? first : nil)

        let details = describe(urls, first: first)
        for (field, value) in zip(valueFields, details) {
            field.stringValue = value
        }
    }

    private func describe(_ urls: [URL], first: URL) -> [String] {
        let single = urls.count == 1
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory)

        let kind: String
        if single {
            let type = (try? first.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            kind = type?.localizedDescription ?? (isDirectory.boolValue
                ? NSLocalizedString("Folder", comment: "Get Info kind fallback")
                : NSLocalizedString("Document", comment: "Get Info kind fallback"))
        } else {
            kind = String(format: NSLocalizedString("%ld items", comment: "Item count"), urls.count)
        }

        let size: String
        if single {
            size = isDirectory.boolValue ? "—" : Self.byteCount(of: first)
        } else {
            let total = urls.reduce(Int64(0)) { sum, url in
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                return isDir ? sum : sum + ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init) ?? 0)
            }
            size = total > 0
                ? String(format: NSLocalizedString("%1$@ — %2$ld items", comment: "Get Info size; total size and item count"), Self.byteCount(total), urls.count)
                : String(format: NSLocalizedString("%ld items", comment: "Item count"), urls.count)
        }

        let where_ = single ? first.deletingLastPathComponent().path : (commonParent(of: urls) ?? NSLocalizedString("Multiple locations", comment: "Get Info: items from different folders"))
        let created = single ? Self.dateString(for: first, key: .creationDateKey) : "—"
        let modified = single ? Self.dateString(for: first, key: .contentModificationDateKey) : "—"

        var permissions = "—"
        var owner = "—"
        var info = stat()
        if single, first.path.withCString({ stat($0, &info) }) == 0 {
            permissions = "\(Self.modeString(info.st_mode)) (\(String(info.st_mode & 0o777, radix: 8)))"
            if let passwd = getpwuid(info.st_uid) {
                owner = String(cString: passwd.pointee.pw_name)
            }
        }

        return [kind, size, where_, created, modified, permissions, owner]
    }

    private func commonParent(of urls: [URL]) -> String? {
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        return parents.count == 1 ? parents.first : nil
    }

    // MARK: - Formatting

    private static func byteCount(of url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return byteCount(Int64(size))
    }

    private static func byteCount(_ size: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    private static func dateString(for url: URL, key: URLResourceKey) -> String {
        guard let values = try? url.resourceValues(forKeys: [key]) else { return "—" }
        let date = key == .creationDateKey ? values.creationDate : values.contentModificationDate
        guard let date else { return "—" }
        return dateFormatter.string(from: date)
    }

    /// `drwxr-xr-x`-style mode summary.
    private static func modeString(_ mode: mode_t) -> String {
        let type: Character
        switch mode & S_IFMT {
        case S_IFDIR: type = "d"
        case S_IFLNK: type = "l"
        default: type = "-"
        }
        let bits: [(mode_t, Character)] = [
            (S_IRUSR, "r"), (S_IWUSR, "w"), (S_IXUSR, "x"),
            (S_IRGRP, "r"), (S_IWGRP, "w"), (S_IXGRP, "x"),
            (S_IROTH, "r"), (S_IWOTH, "w"), (S_IXOTH, "x")
        ]
        return String(type) + String(bits.map { mode & $0.0 != 0 ? $0.1 : "-" })
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}
