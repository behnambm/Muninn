import Foundation

protocol RuntimeInfoProviding {
    var appVersion: String { get }
    var operatingSystemVersion: String { get }
}

struct SystemRuntimeInfoProvider: RuntimeInfoProviding {
    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    var operatingSystemVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }
}
