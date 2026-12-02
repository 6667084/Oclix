import Foundation

public enum OclixIPC {
    public static let finderActionNotification = Notification.Name("io.github.6667084.oclix.finderAction")
    public static let snapshotSyncNotification = Notification.Name("io.github.6667084.oclix.snapshotSync")
    public static let finderHelloNotification = Notification.Name("io.github.6667084.oclix.finderHello")
    public static let hostHeartbeatNotification = Notification.Name("io.github.6667084.oclix.hostHeartbeat")
    public static let payloadKey = "payload"
}

public enum FinderActionCommand: String, Codable, Sendable {
    case openWithApp
    case createNewFile
    case copyPath
    case copyFileName
    case directDelete
    case toggleHidden
    case openQuickFolder
    case airDrop
    case runCustomShell
    case ocrFiles
    case translateFiles
    case openSettings
}

public struct FinderActionRequest: Codable, Sendable {
    public var command: FinderActionCommand
    public var targetPaths: [String]
    public var directoryPath: String?
    public var itemId: String?
    public var skipConfirmation: Bool
    public var timestamp: Date

    public init(
        command: FinderActionCommand,
        targetPaths: [String],
        directoryPath: String? = nil,
        itemId: String? = nil,
        skipConfirmation: Bool = false,
        timestamp: Date = Date()
    ) {
        self.command = command
        self.targetPaths = targetPaths
        self.directoryPath = directoryPath
        self.itemId = itemId
        self.skipConfirmation = skipConfirmation
        self.timestamp = timestamp
    }

    public func toJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func fromJSONString(_ json: String) -> FinderActionRequest? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = json.data(using: .utf8) else { return nil }
        return try? decoder.decode(FinderActionRequest.self, from: data)
    }
}
