import Foundation

/// Device signals sent with each track call (`emulator`, `rooted`). They only add to MapSocket's server-side fraud
/// score: the SDK never blocks, refuses or changes behaviour because of them.
public enum DeviceSignals {
    /// True in the iOS Simulator, false on a device; nil on other platforms.
    public static var isSimulator: Bool? {
        #if os(iOS)
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
        #else
        return nil
        #endif
    }

    /// Best-effort jailbreak check on a real iPhone or iPad. Nil where the check means nothing: the Simulator, Mac
    /// Catalyst and iPad apps running on a Mac (they see the Mac's file system, which has `/bin/bash`), and non-iOS
    /// platforms.
    public static func isJailbroken() -> Bool? {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        if ProcessInfo.processInfo.isiOSAppOnMac { return nil }
        let fm = FileManager.default
        return JailbreakCheck.isJailbroken(
            fileExists: { fm.fileExists(atPath: $0) },
            canWriteOutsideSandbox: JailbreakCheck.canWriteToPrivate
        )
        #else
        return nil
        #endif
    }
}

/// The jailbreak heuristics, with the file system injected so they can be tested anywhere. A weak signal: a jailbreak
/// can hide all of these, and nothing here is proof.
public enum JailbreakCheck {
    /// Files that exist on common jailbreaks (package managers, Substrate, a shell, SSH, rootless `/var/jb`) and not
    /// inside a stock iOS app sandbox.
    public static let paths: [String] = [
        "/Applications/Cydia.app",
        "/Applications/Sileo.app",
        "/Applications/Zebra.app",
        "/Library/MobileSubstrate/MobileSubstrate.dylib",
        "/bin/bash",
        "/usr/sbin/sshd",
        "/usr/bin/ssh",
        "/etc/apt",
        "/private/var/lib/apt/",
        "/var/jb",
    ]

    /// True when any jailbreak file exists or the app can write outside its sandbox.
    public static func isJailbroken(fileExists: (String) -> Bool, canWriteOutsideSandbox: () -> Bool) -> Bool {
        paths.contains(where: fileExists) || canWriteOutsideSandbox()
    }

    /// The sandbox forbids writing to `/private`; a jailbreak often lifts that. Removes the probe file if it was written.
    static func canWriteToPrivate() -> Bool {
        let path = "/private/mapsocket-\(UUID().uuidString)"
        do {
            try "x".write(toFile: path, atomically: false, encoding: .utf8)
            try? FileManager.default.removeItem(atPath: path)
            return true
        } catch {
            return false
        }
    }
}
