import Foundation

/// Which side a tool acts on. `active` is the pane with the keyboard,
/// `other` the one beside it; `both` only for refresh.
public enum MCPPane: String, Sendable, CaseIterable {
    case left, right, active, other, both
}

/// What the AI asked Gubu to do, with its arguments checked.
public enum GubuMCPCommand: Sendable, Equatable {
    case getState
    case openFolder(path: String, pane: MCPPane)
    case selectItems(paths: [String], pane: MCPPane)
    case showInPreview(path: String, pane: MCPPane)
    case revealItem(path: String, pane: MCPPane)
    case refresh(pane: MCPPane)
}

/// How a command went.
public enum MCPToolOutcome: Sendable, Equatable {
    case result(JSONValue)
    /// The command could not be done; the text says why, for the AI.
    case failure(String)
    /// No Gubu window shares its panes.
    case sharingOff
}

/// The app side: reads and steers the window that shares its panes.
public protocol GubuMCPHost: Sendable {
    func perform(_ command: GubuMCPCommand) async -> MCPToolOutcome
}

/// The tools Gubu offers and how their arguments are read.
public enum GubuMCPTools {
    public static let sharingOffMessage = "Sharing is off in Gubu. Ask the user to turn on “Share with AI” (the sparkles button in the Gubu window's toolbar); until then Gubu shares nothing."

    private static func paneProperty(default value: MCPPane, allowBoth: Bool = false) -> JSONValue {
        let cases: [MCPPane] = allowBoth ? MCPPane.allCases : [.left, .right, .active, .other]
        let property: [String: JSONValue] = [
            "type": "string",
            "enum": .array(cases.map { .string($0.rawValue) }),
            "description": .string("left or right pane, active (the pane with the keyboard) or other (the one beside it)\(allowBoth ? ", or both" : "")."),
            "default": .string(value.rawValue)
        ]
        return .object(property)
    }

    private static func tool(_ name: String, _ title: String, _ description: String,
                             properties: [String: JSONValue] = [:], required: [String] = [], readOnly: Bool) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties)]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        schema["additionalProperties"] = false
        return [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": .object(schema),
            "annotations": [
                "title": .string(title),
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": false,
                "idempotentHint": true,
                "openWorldHint": false
            ]
        ]
    }

    private static let pathProperty: JSONValue = ["type": "string", "description": "Absolute path on this Mac; ~ is the home folder."]

    /// The `tools/list` entries.
    public static let definitions: [JSONValue] = [
        tool("get_state", "Get Gubu state",
             "What the Gubu window shows: for the visible tab of the left and right pane its folder, the selected items (path, kind, size) and the file in the preview area, and which pane is active. Only the visible tabs are shared, and only while the user has “Share with AI” on.",
             readOnly: true),
        tool("open_folder", "Open folder",
             "Show a folder in a pane of Gubu (in its visible tab). Does not change any file.",
             properties: ["path": pathProperty, "pane": paneProperty(default: .active)], required: ["path"], readOnly: false),
        tool("select_items", "Select items",
             "Select files or folders in a pane. All paths must be in one folder; the pane opens that folder first if needed. Does not change any file.",
             properties: [
                "paths": ["type": "array", "items": pathProperty, "minItems": 1, "description": "Absolute paths, all in the same folder."],
                "pane": paneProperty(default: .active)
             ], required: ["paths"], readOnly: false),
        tool("show_in_preview", "Show in preview",
             "Select a file (or folder) in a pane and open that side's preview area, which shows text with line numbers, Markdown, images, PDFs and a folder's size map.",
             properties: ["path": pathProperty, "pane": paneProperty(default: .active)], required: ["path"], readOnly: false),
        tool("reveal_item", "Reveal item",
             "Open the folder that holds a file or folder in a pane and select the item there. By default in the other pane, so the user keeps their place in the active one.",
             properties: ["path": pathProperty, "pane": paneProperty(default: .other)], required: ["path"], readOnly: false),
        tool("refresh", "Refresh",
             "Read the folder of a pane again, for example after files were changed outside Gubu.",
             properties: ["pane": paneProperty(default: .both, allowBoth: true)], readOnly: false)
    ]

    public static var names: [String] { definitions.compactMap { $0["name"]?.stringValue } }

    public enum ArgumentError: Error, Equatable {
        case unknownTool(String)
        case invalid(String)
    }

    /// Reads a `tools/call` into a command.
    public static func command(name: String, arguments: [String: JSONValue]) throws -> GubuMCPCommand {
        guard names.contains(name) else { throw ArgumentError.unknownTool(name) }
        let allowed = Set(definitions.first { $0["name"]?.stringValue == name }?["inputSchema"]?["properties"]?.objectValue?.keys.map { $0 } ?? [])
        if let extra = arguments.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw ArgumentError.invalid("Unknown argument “\(extra)” for \(name).")
        }

        func pane(_ fallback: MCPPane, allowBoth: Bool = false) throws -> MCPPane {
            guard let value = arguments["pane"] else { return fallback }
            guard let text = value.stringValue, let pane = MCPPane(rawValue: text.lowercased()),
                  allowBoth || pane != .both else {
                throw ArgumentError.invalid("“pane” must be left, right, active or other\(allowBoth ? " or both" : "").")
            }
            return pane
        }

        func path(_ value: JSONValue?, key: String = "path") throws -> String {
            guard let value else { throw ArgumentError.invalid("“\(key)” is required.") }
            guard let text = value.stringValue else { throw ArgumentError.invalid("“\(key)” must be a string.") }
            guard let normalized = normalizePath(text) else {
                throw ArgumentError.invalid("“\(text)” is not an absolute path. Give the full path, for example /Users/name/Documents.")
            }
            return normalized
        }

        switch name {
        case "get_state":
            return .getState
        case "open_folder":
            return .openFolder(path: try path(arguments["path"]), pane: try pane(.active))
        case "select_items":
            guard let list = arguments["paths"]?.arrayValue else {
                throw ArgumentError.invalid("“paths” is required: a list of absolute paths.")
            }
            guard !list.isEmpty else { throw ArgumentError.invalid("“paths” must name at least one item.") }
            guard list.count <= 10_000 else { throw ArgumentError.invalid("Too many paths.") }
            return .selectItems(paths: try list.map { try path($0, key: "paths") }, pane: try pane(.active))
        case "show_in_preview":
            return .showInPreview(path: try path(arguments["path"]), pane: try pane(.active))
        case "reveal_item":
            return .revealItem(path: try path(arguments["path"]), pane: try pane(.other))
        case "refresh":
            return .refresh(pane: try pane(.both, allowBoth: true))
        default:
            throw ArgumentError.unknownTool(name)
        }
    }

    /// An absolute, standardized path, with `~` expanded; nil for relative
    /// paths and empty text.
    public static func normalizePath(_ text: String, home: String = NSHomeDirectory()) -> String? {
        var path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("file://"), let url = URL(string: path), url.isFileURL { path = url.path }
        if path == "~" {
            path = home
        } else if path.hasPrefix("~/") {
            path = home + path.dropFirst(1)
        }
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let standardized = (path as NSString).standardizingPath
        return standardized.isEmpty ? "/" : standardized
    }
}
