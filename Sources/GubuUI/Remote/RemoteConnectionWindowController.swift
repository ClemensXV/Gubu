import AppKit
import GubuCore

/// Connection sheet for SFTP / FTP / FTPS / WebDAV / SMB.
///
/// Passwords stay in memory for this session (an empty password uses the SSH
/// agent or keys for SFTP). Nothing is written to disk.
@MainActor
public final class RemoteConnectionWindowController: NSWindowController {
    public var onConnect: ((RemoteConnection, _ save: Bool) -> Void)?

    private let protocolPopup = NSPopUpButton()
    private let hostField = NSTextField()
    private let portField = NSTextField()
    private let userField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let identityField = NSTextField()
    private let identityButton = NSButton(title: NSLocalizedString("Choose…", comment: "Connect to Server button: pick an SSH key file"), target: nil, action: nil)
    private let identityRow = NSStackView()
    private let passwordRow = NSStackView()
    private lazy var portLabel = label(NSLocalizedString("Port:", comment: "Connect to Server field label"))
    private let pathField = NSTextField()
    private let hintLabel = NSTextField(wrappingLabelWithString: "")
    private let saveBookmarkButton = NSButton(
        checkboxWithTitle: NSLocalizedString("Remember in Sidebar", comment: "Connect to Server checkbox: save the server under Network in the sidebar"),
        target: nil,
        action: nil
    )
    private let connectButton = NSButton(title: NSLocalizedString("Connect", comment: "Connect to Server button"), target: nil, action: nil)

    private var lastDefaultPort: Int = RemoteProtocol.sftp.defaultPort

    public init() {
        let window = ClickThroughWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 392),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("Connect to Server", comment: "Connect to Server window title")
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

    public func present(on parent: NSWindow?, prefill: RemoteConnection? = nil) {
        let proto = prefill?.proto ?? .sftp
        protocolPopup.selectItem(
            at: RemoteProtocol.allCases.firstIndex(of: proto) ?? 0
        )
        hostField.stringValue = prefill?.host ?? ""
        portField.stringValue = "\(prefill?.port ?? proto.defaultPort)"
        userField.stringValue = prefill?.username ?? ""
        passwordField.stringValue = ""
        identityField.stringValue = prefill?.identityFile ?? ""
        pathField.stringValue = prefill?.path ?? "/"
        saveBookmarkButton.state = .on
        lastDefaultPort = proto.defaultPort
        updateHint()
        updateConnectState()
        showWindow(nil)
        if let parent, let window {
            parent.beginSheet(window)
        } else {
            window?.place(onScreenOf: nil, evenIfVisible: true)
            window?.makeKeyAndOrderFront(nil)
        }
        window?.makeFirstResponder(hostField)
    }

    // MARK: - Layout

    private func configureContent() {
        guard let content = window?.contentView else { return }

        protocolPopup.addItems(withTitles: RemoteProtocol.allCases.map(\.title))
        protocolPopup.target = self
        protocolPopup.action = #selector(protocolChanged(_:))
        protocolPopup.widthAnchor.constraint(equalToConstant: 120).isActive = true
        protocolPopup.toolTip = NSLocalizedString("Protocol used to connect to the server", comment: "Connect to Server tooltip")

        hostField.placeholderString = NSLocalizedString("host or IP", comment: "Connect to Server placeholder")
        hostField.toolTip = NSLocalizedString("Server name or IP address, for example files.example.com", comment: "Connect to Server tooltip")
        hostField.delegate = self
        hostField.widthAnchor.constraint(equalToConstant: 260).isActive = true

        portField.placeholderString = NSLocalizedString("port", comment: "Connect to Server placeholder")
        portField.toolTip = NSLocalizedString("Network port; changes to the protocol’s default when you switch protocols", comment: "Connect to Server tooltip")
        portField.delegate = self
        portField.widthAnchor.constraint(equalToConstant: 70).isActive = true

        userField.placeholderString = NSLocalizedString("username (optional)", comment: "Connect to Server placeholder")
        userField.toolTip = NSLocalizedString("User name for the server; leave empty for anonymous or default login", comment: "Connect to Server tooltip")
        userField.widthAnchor.constraint(equalToConstant: 260).isActive = true

        passwordField.placeholderString = NSLocalizedString("password (empty = SSH agent/keys)", comment: "Connect to Server placeholder")
        passwordField.toolTip = NSLocalizedString("Password for this session only; it is never saved", comment: "Connect to Server tooltip")
        passwordField.widthAnchor.constraint(equalToConstant: 260).isActive = true

        identityField.placeholderString = String(format: NSLocalizedString("%@ (optional)", comment: "Connect to Server placeholder; argument is an example file path"), "~/.ssh/id_ed25519")
        identityField.toolTip = NSLocalizedString("Private SSH key file used to log in (SFTP only)", comment: "Connect to Server tooltip")
        identityField.delegate = self
        identityField.widthAnchor.constraint(equalToConstant: 220).isActive = true

        identityButton.target = self
        identityButton.action = #selector(chooseIdentityFile(_:))
        identityButton.bezelStyle = .rounded
        identityButton.controlSize = .small
        identityButton.toolTip = NSLocalizedString("Choose a private SSH key file", comment: "Connect to Server tooltip")

        pathField.placeholderString = NSLocalizedString("initial path", comment: "Connect to Server placeholder")
        pathField.toolTip = NSLocalizedString("Folder on the server to open after connecting", comment: "Connect to Server tooltip")
        pathField.stringValue = "/"
        pathField.widthAnchor.constraint(equalToConstant: 260).isActive = true

        let protocolRow = NSStackView(views: [
            label(NSLocalizedString("Protocol:", comment: "Connect to Server field label")), protocolPopup,
            portLabel, portField
        ])
        let hostRow = NSStackView(views: [label(NSLocalizedString("Host:", comment: "Connect to Server field label")), hostField])
        let userRow = NSStackView(views: [label(NSLocalizedString("User:", comment: "Connect to Server field label")), userField])
        passwordRow.setViews([label(NSLocalizedString("Password:", comment: "Connect to Server field label")), passwordField], in: .leading)
        identityRow.setViews([label(NSLocalizedString("Key:", comment: "Connect to Server field label")), identityField, identityButton], in: .leading)
        identityRow.orientation = .horizontal
        identityRow.spacing = 8
        identityRow.alignment = .centerY
        let pathRow = NSStackView(views: [label(NSLocalizedString("Path:", comment: "Connect to Server field label")), pathField])

        for row in [protocolRow, hostRow, userRow, passwordRow, identityRow, pathRow] {
            row.orientation = .horizontal
            row.spacing = 8
            row.alignment = .centerY
        }

        hintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hintLabel.textColor = .secondaryLabelColor

        connectButton.target = self
        connectButton.action = #selector(connect(_:))
        connectButton.keyEquivalent = "\r"
        connectButton.bezelStyle = .rounded
        connectButton.toolTip = NSLocalizedString("Connect to the server with these settings", comment: "Connect to Server tooltip")
        saveBookmarkButton.toolTip = NSLocalizedString("Keep this server under Network in the sidebar and in Go ▸ Servers; the password is not saved. Remove it there with a right-click.", comment: "Connect to Server tooltip")

        let cancelButton = NSButton(title: NSLocalizedString("Cancel", comment: "Alert button"), target: self, action: #selector(cancel(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.bezelStyle = .rounded
        cancelButton.toolTip = NSLocalizedString("Close without connecting", comment: "Connect to Server tooltip")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancelButton, connectButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let form = NSStackView(views: [
            protocolRow,
            hostRow,
            userRow,
            passwordRow,
            identityRow,
            pathRow,
            saveBookmarkButton,
            hintLabel
        ])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.translatesAutoresizingMaskIntoConstraints = false
        buttons.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(form)
        content.addSubview(buttons)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            form.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -18),

            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.textColor = .secondaryLabelColor
        field.alignment = .right
        field.widthAnchor.constraint(equalToConstant: 72).isActive = true
        return field
    }

    // MARK: - Actions

    @objc private func protocolChanged(_ sender: NSPopUpButton) {
        let proto = selectedProtocol
        if let port = Int(portField.stringValue), port == lastDefaultPort {
            portField.stringValue = "\(proto.defaultPort)"
        }
        lastDefaultPort = proto.defaultPort
        updateHint()
        updateConnectState()
    }

    @objc private func connect(_ sender: Any?) {
        guard let connection else { return }
        let save = saveBookmarkButton.state == .on
        dismiss()
        onConnect?(connection, save)
    }

    @objc private func cancel(_ sender: Any?) {
        dismiss()
    }

    private var selectedProtocol: RemoteProtocol {
        let index = max(0, protocolPopup.indexOfSelectedItem)
        return RemoteProtocol.allCases[min(index, RemoteProtocol.allCases.count - 1)]
    }

    private var connection: RemoteConnection? {
        let host = hostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        let port = Int(portField.stringValue) ?? selectedProtocol.defaultPort
        var path = pathField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty { path = "/" }
        return RemoteConnection(
            proto: selectedProtocol,
            host: host,
            port: port,
            username: userField.stringValue,
            password: passwordField.stringValue,
            identityFile: identityField.stringValue
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : identityField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            path: path
        )
    }

    @objc private func chooseIdentityFile(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh", isDirectory: true)
        panel.prompt = NSLocalizedString("Use Key", comment: "Open panel button for choosing an SSH key")
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return }
        identityField.stringValue = (url.path as NSString).abbreviatingWithTildeInPath
        updateConnectState()
    }

    private func updateHint() {
        identityRow.isHidden = selectedProtocol != .sftp
        switch selectedProtocol {
        case .sftp:
            hintLabel.stringValue = NSLocalizedString("SFTP uses SSH. Leave the password empty to use the SSH agent, or choose a private key file. On the first connection Gubu shows the server’s fingerprint for you to confirm.", comment: "Connect to Server hint")
        case .ftp, .ftps:
            hintLabel.stringValue = NSLocalizedString("FTP/FTPS credentials are used for this session only and are not saved.", comment: "Connect to Server hint")
        case .webdav, .webdavs:
            hintLabel.stringValue = NSLocalizedString("WebDAV uses HTTP basic authentication over HTTP/HTTPS. Credentials are not saved.", comment: "Connect to Server hint")
        case .smb:
            hintLabel.stringValue = NSLocalizedString("SMB shares are mounted by macOS, which asks for the password and can keep it in the keychain. Path is the share name; leave it empty to pick one. The share then appears under Locations.", comment: "Connect to Server hint")
        }
        let smb = selectedProtocol == .smb
        passwordRow.isHidden = smb
        portLabel.isHidden = smb
        portField.isHidden = smb
    }

    private func updateConnectState() {
        connectButton.isEnabled = connection != nil
        identityField.isEnabled = selectedProtocol == .sftp
        identityButton.isEnabled = selectedProtocol == .sftp
    }

    private func dismiss() {
        if let window, let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window?.close()
        }
    }
}

extension RemoteConnectionWindowController: NSTextFieldDelegate {
    public func controlTextDidChange(_ notification: Notification) {
        updateConnectState()
    }
}
