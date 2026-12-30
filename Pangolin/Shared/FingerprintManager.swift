import Combine
import CryptoKit
import Darwin
import Foundation
import os.log

#if os(macOS)
    import IOKit
#endif

#if os(iOS)
    import UIKit
#endif

#if os(macOS)
    /// The last posture values read, and which reads failed since.
    ///
    /// A check that can't be read keeps its last value for a few reads: the server disconnects a
    /// device whose check can't be read, so one failed read must not be reported.
    private actor PostureCache {
        private static let maxMissedReads = 5

        private(set) var postures: Postures?
        private var missedReads: [String: Int] = [:]
        private var refresh: Task<Postures, Never>?

        /// Reads the values again, or waits for a read that is already running.
        func refresh(_ gather: @escaping @Sendable () async -> Postures) async -> Postures {
            if let refresh { return await refresh.value }
            let task = Task { store(await gather()) }
            refresh = task
            let postures = await task.value
            refresh = nil
            return postures
        }

        private func store(_ new: Postures) -> Postures {
            func value(_ name: String, _ path: KeyPath<Postures, Bool?>) -> Bool? {
                if let value = new[keyPath: path] {
                    missedReads[name] = nil
                    return value
                }
                guard let last = postures?[keyPath: path] else { return nil }
                missedReads[name, default: 0] += 1
                return missedReads[name, default: 0] <= Self.maxMissedReads ? last : nil
            }
            let merged = Postures(
                autoUpdatesEnabled: value("autoUpdates", \.autoUpdatesEnabled),
                biometricsEnabled: value("biometrics", \.biometricsEnabled),
                diskEncrypted: value("disk", \.diskEncrypted),
                firewallEnabled: value("firewall", \.firewallEnabled),
                tpmAvailable: value("tpm", \.tpmAvailable),
                macosSipEnabled: value("sip", \.macosSipEnabled),
                macosGatekeeperEnabled: value("gatekeeper", \.macosGatekeeperEnabled),
                macosFirewallStealthMode: value("stealthMode", \.macosFirewallStealthMode)
            )
            postures = merged
            return merged
        }
    }
#endif

class FingerprintManager {
    #if os(macOS)
        private let postureCache = PostureCache()
    #endif

    private let logger: PangolinLog = {
        let subsystem = Bundle.main.bundleIdentifier ?? "net.pangolin.Pangolin"
        return PangolinLog(subsystem: subsystem, category: "FingerprintManager")
    }()

    func gatherFingerprintInfo() async -> Fingerprint {
        let deviceModel = getDeviceModel()

        let kernelVersion = await getKernelVersion()

        let architecture = getArch()

        let serialNumber = getSerialNumber()

        #if os(macOS)
            let platformUUID = getIORegistryProperty("IOPlatformUUID") ?? ""

            let platformFingerprint = computePlatformFingerprint(
                arch: architecture, deviceModel: deviceModel, serialNumber: serialNumber,
                platformUUID: platformUUID)

        #elseif os(iOS)
            let pseudoSerialNumber = getOrCreatePersistentUUID()

            let platformFingerprint = computePlatformFingerprint(persistentUUID: pseudoSerialNumber)
        #endif

        return Fingerprint(
            username: getUsername(),
            hostname: getHostname(),
            platform: getPlatformString(),
            osVersion: getOSVersion(),
            kernelVersion: kernelVersion,
            arch: architecture,
            deviceModel: deviceModel,
            serialNumber: serialNumber,
            platformFingerprint: platformFingerprint,
        )
    }

    /// The posture to connect with. Read again on every connect, so that a setting fixed a moment
    /// ago counts, but connecting waits no longer than a second when an earlier read can stand in.
    func posturesForConnect() async -> Postures {
        #if os(macOS)
            guard let last = await postureCache.postures else { return await refreshPostures() }
            let (results, continuation) = AsyncStream.makeStream(of: Postures.self)
            Task { continuation.yield(await self.refreshPostures()) }
            Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                continuation.yield(last)
            }
            for await postures in results { return postures }
            return last
        #else
            return await gatherPostureChecks()
        #endif
    }

    #if os(macOS)
        /// Reads the posture again, for reporting it while connected.
        func refreshPostures() async -> Postures {
            await postureCache.refresh { await self.gatherPostureChecks() }
        }
    #endif

    /// A check is nil when its state couldn't be read. The server treats that as not met, but
    /// tells the user it couldn't be checked rather than that it's off.
    private func gatherPostureChecks() async -> Postures {
        async let autoUpdates = queryAutoUpdatesEnabled()
        async let biometrics = queryBiometricsEnabled()
        async let disk = queryDiskEncrypted()
        async let firewall = queryFirewallEnabled()
        async let sip = querySipEnabled()
        async let gatekeeper = queryGatekeeperEnabled()
        async let stealthMode = queryFirewallStealthMode()

        return await Postures(
            autoUpdatesEnabled: autoUpdates,
            biometricsEnabled: biometrics,
            diskEncrypted: disk,
            firewallEnabled: firewall,
            // Secure Enclave and T2 are always available on iOS and macOS.
            tpmAvailable: true,

            macosSipEnabled: sip,
            macosGatekeeperEnabled: gatekeeper,
            macosFirewallStealthMode: stealthMode
        )
    }

    func getPlatformFingerprintHash() -> String {
        let serialNumber = getSerialNumber()

        #if os(macOS)
            let platformUUID = getIORegistryProperty("IOPlatformUUID") ?? ""
            let architecture = getArch()
            let deviceModel = getDeviceModel()

            return computePlatformFingerprint(
                arch: architecture, deviceModel: deviceModel, serialNumber: serialNumber,
                platformUUID: platformUUID)
        #elseif os(iOS)
            return computePlatformFingerprint(persistentUUID: getOrCreatePersistentUUID())
        #else
            return ""
        #endif
    }

    private func getUsername() -> String {
        #if os(macOS)
            return NSUserName()
        #else
            return ""
        #endif
    }

    private func getHostname() -> String {
        #if os(macOS)
            return Host.current().localizedName ?? ""
        #elseif os(iOS)
            return ""
        #else
            return ""
        #endif
    }

    private func getPlatformString() -> String {
        #if os(macOS)
            return "macos"
        #elseif os(iOS)
            return "ios"
        #else
            return ""
        #endif
    }

    private func getOSVersion() -> String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    private func getKernelVersion() async -> String {
        #if os(macOS)
            return await runCommand(["uname", "-r"])
        #elseif os(iOS)
            var uts = utsname()
            uname(&uts)

            let kernelVersion = withUnsafePointer(to: &uts.release) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                    String(cString: $0)
                }
            }

            return kernelVersion
        #else
            return ""
        #endif
    }

    private func getArch() -> String {
        #if arch(arm64)
            return "arm64"
        #elseif arch(x86_64)
            return "x86_64"
        #else
            return ""
        #endif
    }

    private func getDeviceModel() -> String {
        #if os(macOS)
            return getIORegistryProperty("model")?.trimmingCharacters(in: .controlCharacters) ?? ""
        #elseif os(iOS)
            var uts = utsname()
            uname(&uts)

            let modelIdentifier = withUnsafePointer(to: &uts.machine) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                    String(cString: $0)
                }
            }

            return modelIdentifier
        #else
            return ""
        #endif
    }

    private func getSerialNumber() -> String {
        #if os(macOS)
            return getIORegistryProperty("IOPlatformSerialNumber") ?? ""
        #else
            return ""
        #endif
    }

    private func queryAutoUpdatesEnabled() async -> Bool? {
        #if os(macOS)
            // Read through CFPreferences so that values set by a configuration profile count.
            let domain = "com.apple.SoftwareUpdate" as CFString
            CFPreferencesAppSynchronize(domain)
            let values = [
                "AutomaticDownload", "AutomaticallyInstallMacOSUpdates", "ConfigDataInstall",
                "CriticalUpdateInstall",
            ].map { key in
                (CFPreferencesCopyAppValue(key as CFString, domain) as? NSNumber)?.boolValue
            }
            if values.contains(false) { return false }
            return values.contains(nil) ? nil : true
        #else
            return nil
        #endif
    }

    private func queryBiometricsEnabled() async -> Bool? {
        #if os(macOS)
            let output = await runCommand(["bioutil", "-r"])
            guard let range = output.range(
                of: "Biometrics for unlock:\\s*\\d+", options: .regularExpression),
                let value = output[range].split(separator: ":").last
            else { return nil }
            return (Int(value.trimmingCharacters(in: .whitespaces)) ?? 0) > 0
        #else
            return nil
        #endif
    }

    private func queryDiskEncrypted() async -> Bool? {
        #if os(macOS)
            return state(
                of: await runCommand(["fdesetup", "status"]),
                on: ["filevault is on"], off: ["filevault is off"])
        #else
            return nil
        #endif
    }

    private func queryFirewallEnabled() async -> Bool? {
        #if os(macOS)
            // "Firewall is enabled. (State = 1)", or "Firewall is blocking all non-essential
            // incoming connections. (State = 2)" with "Block all incoming connections" on.
            return state(
                of: await runCommand([
                    "/usr/libexec/ApplicationFirewall/socketfilterfw", "--getglobalstate",
                ]),
                on: ["is enabled", "is blocking all"], off: ["is disabled"])
        #else
            return nil
        #endif
    }

    private func querySipEnabled() async -> Bool? {
        #if os(macOS)
            // A custom configuration means that some of its protections are off.
            return state(
                of: await runCommand(["csrutil", "status"]),
                on: ["status: enabled"], off: ["status: disabled", "custom configuration"])
        #else
            return nil
        #endif
    }

    private func queryGatekeeperEnabled() async -> Bool? {
        #if os(macOS)
            return state(
                of: await runCommand(["spctl", "--status"]),
                on: ["assessments enabled"], off: ["assessments disabled"])
        #else
            return nil
        #endif
    }

    private func queryFirewallStealthMode() async -> Bool? {
        #if os(macOS)
            return state(
                of: await runCommand([
                    "/usr/libexec/ApplicationFirewall/socketfilterfw", "--getstealthmode",
                ]),
                on: ["stealth mode is on", "stealth mode enabled"],
                off: ["stealth mode is off", "stealth mode disabled"])
        #else
            return nil
        #endif
    }

    #if os(macOS)
        /// Reads a tool's status output. Nil when it says neither, e.g. because the tool failed.
        /// Off wins: "custom configuration" can appear next to an "enabled" line.
        private func state(of output: String, on: [String], off: [String]) -> Bool? {
            let output = output.lowercased()
            os_log("Posture check output: %{public}@", log: logger, type: .debug, output)
            if off.contains(where: output.contains) { return false }
            if on.contains(where: output.contains) { return true }
            return nil
        }
    #endif

    #if os(macOS)
        private func runCommand(_ args: [String]) async -> String {
            // Run the blocking command in a background task to avoid blocking the UI
            return await Task.detached(priority: .userInitiated) {
                let task = Process()
                
                // If first argument is a full path, use it directly; otherwise use env
                if args.first?.hasPrefix("/") == true {
                    task.executableURL = URL(fileURLWithPath: args[0])
                    task.arguments = Array(args.dropFirst())
                } else {
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                    task.arguments = args
                }

                let pipe = Pipe()
                task.standardOutput = pipe
                task.standardError = pipe

                do {
                    try task.run()
                    task.waitUntilExit()

                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    return String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                } catch {
                    return ""
                }
            }.value
        }

        private func getIORegistryProperty(_ key: String) -> String? {
            let service = IOServiceGetMatchingService(
                kIOMainPortDefault,
                IOServiceMatching("IOPlatformExpertDevice"))

            if let cfProp = IORegistryEntryCreateCFProperty(
                service,
                key as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() {

                if CFGetTypeID(cfProp) == CFDataGetTypeID(),
                    let data = cfProp as? Data,
                    let str = String(data: data, encoding: .utf8)
                {
                    return str
                }

                if let str = cfProp as? String {
                    return str
                }
            }

            return nil
        }

        func computePlatformFingerprint(
            arch: String, deviceModel: String, serialNumber: String, platformUUID: String
        ) -> String {
            let raw = [
                "macos", arch, deviceModel.lowercased(), serialNumber.lowercased(),
                platformUUID.lowercased(),
            ]
            .joined(separator: "|")
            let digest = SHA256.hash(data: Data(raw.utf8))
            return digest.map { String(format: "%02x", $0) }.joined()
        }
    #endif

    #if os(iOS)
        private func getOrCreatePersistentUUID() -> String {
            let key = Bundle.main.bundleIdentifier ?? "net.pangolin.Pangolin"
            os_log("getOrCreatePersistentUUID() - Key: %{public}@", log: logger, type: .debug, key)

            if let existing = KeychainHelper.shared.get(key: key) {
                os_log("getOrCreatePersistentUUID() - Found existing UUID in Keychain: %{public}@", log: logger, type: .debug, existing)
                return existing
            }

            let uuid = UUID().uuidString
            os_log("getOrCreatePersistentUUID() - No existing UUID found, creating new UUID: %{public}@", log: logger, type: .debug, uuid)
            KeychainHelper.shared.set(key: key, value: uuid)
            os_log("getOrCreatePersistentUUID() - Stored new UUID in Keychain with key: %{public}@", log: logger, type: .debug, key)
            return uuid
        }

        func computePlatformFingerprint(persistentUUID: String) -> String {
            os_log("computePlatformFingerprint() - Input persistentUUID: %{public}@", log: logger, type: .debug, persistentUUID)
            let raw = ["ios", persistentUUID].joined(separator: "|")
            os_log("computePlatformFingerprint() - Raw string to hash: %{public}@", log: logger, type: .debug, raw)
            let digest = SHA256.hash(data: Data(raw.utf8))
            let result = digest.map { String(format: "%02x", $0) }.joined()
            os_log("computePlatformFingerprint() - Resulting fingerprint hash: %{public}@", log: logger, type: .debug, result)
            return result
        }
    #endif
}
