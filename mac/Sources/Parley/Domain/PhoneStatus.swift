import Foundation

public struct PhoneStatus: Sendable, Equatable {
    public var batteryCharge: Int
    public var batteryLoading: Bool
    public var batteryPowersave: Bool
    public var connected: Bool
    public var lastSeen: String

    public init(
        batteryCharge: Int = 0,
        batteryLoading: Bool = false,
        batteryPowersave: Bool = false,
        connected: Bool = false,
        lastSeen: String = ""
    ) {
        self.batteryCharge = batteryCharge
        self.batteryLoading = batteryLoading
        self.batteryPowersave = batteryPowersave
        self.connected = connected
        self.lastSeen = lastSeen
    }
}

public struct ModelDownload: Sendable, Equatable {
    public var modelName: String
    public var downloadedBytes: Int64
    public var totalBytes: Int64

    public init(modelName: String, downloadedBytes: Int64, totalBytes: Int64) {
        self.modelName = modelName
        self.downloadedBytes = downloadedBytes
        self.totalBytes = totalBytes
    }

    public var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(downloadedBytes) / Double(totalBytes))
    }
}
