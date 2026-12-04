import CryptoKit
import Foundation
import Security

/// Creates and installs this Mac's block page certificate authority during setup.
///
/// olm can create the CA itself (see BlockPageTrustManager), but only once the tunnel is up,
/// so the user would be asked to trust it in the middle of connecting. Setup does it up front
/// instead: the app makes the CA here, and with one administrator prompt writes it to the
/// directory olm reads it from (root only, since the key can sign certificates for any site)
/// and adds the certificate to the System keychain. A second prompt, from macOS, approves
/// trusting it. olm loads the CA from that directory when it starts, or on its next check if
/// it is already running.
///
/// The certificate matches the one olm makes (blockpage/ca.go in olm): P-256, valid twenty
/// years, CA with a path length of zero, and limited to TLS server certificates.
enum BlockPageCA {
    /// Must match caCommonName and caOrganization in olm, which uses them to find its CAs.
    static let commonName = "Pangolin Block Page CA"
    static let organization = "Pangolin"

    /// olm's block page directory and file names (DefaultDir, caCertFile and caKeyFile).
    private static let directory = "/Library/Application Support/olm/blockpage"
    private static let certFile = "ca.pem"
    private static let keyFile = "ca-key.pem"
    private static let systemKeychain = "/Library/Keychains/System.keychain"

    /// Matches caValidity in olm.
    private static let validity: TimeInterval = 20 * 365 * 24 * 3600
    /// olm replaces a CA this close to expiring, so such a CA does not count as installed.
    private static let renewBefore: TimeInterval = 30 * 24 * 3600
    private static let backdate: TimeInterval = 3600

    private static let removedKey = "net.pangolin.Pangolin.BlockPage.userRemoved"

    // MARK: - State

    /// Whether this Mac trusts a Pangolin block page CA that olm will keep using for a while.
    /// Checks the admin trust settings, where both this setup and olm's own prompt put it.
    static func isInstalled(now: Date = Date()) -> Bool {
        trustedCertificates().contains { cert in
            guard let notAfter = expiry(of: cert),
                notAfter.timeIntervalSince(now) > renewBefore
            else { return false }
            return isTrustedAsRoot(cert)
        }
    }

    /// Pangolin block page CAs that have admin trust settings, whatever those settings are.
    private static func trustedCertificates() -> [SecCertificate] {
        var certificates: CFArray?
        guard SecTrustSettingsCopyCertificates(.admin, &certificates) == errSecSuccess,
            let list = certificates as? [SecCertificate]
        else { return [] }
        return list.filter { cert in
            (SecCertificateCopySubjectSummary(cert) as String?)?.hasPrefix(commonName) == true
        }
    }

    /// Set when the user skips the setup step or removes the certificate in Settings, so setup
    /// does not ask again. olm still asks once per CA if the organization turns block pages on.
    static var userOptedOut: Bool {
        get { UserDefaults.standard.bool(forKey: removedKey) }
        set { UserDefaults.standard.set(newValue, forKey: removedKey) }
    }

    /// Whether setup should show its block page step.
    static var needsSetup: Bool {
        !userOptedOut && !isInstalled()
    }

    // MARK: - Install

    /// Creates a new CA and installs it. Shows the administrator prompt, then macOS's trust
    /// settings prompt. Throws BlockPageTrustError.canceled if the user closes either one.
    static func install() async throws {
        let generated = try generate()
        let certPEM = pem("CERTIFICATE", generated.certificateDER)

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("pangolin-blockpage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: staging, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }

        let certURL = staging.appendingPathComponent(certFile)
        let keyURL = staging.appendingPathComponent(keyFile)
        guard
            FileManager.default.createFile(
                atPath: keyURL.path, contents: Data(generated.keyPEM.utf8),
                attributes: [.posixPermissions: 0o600]),
            FileManager.default.createFile(
                atPath: certURL.path, contents: Data(certPEM.utf8),
                attributes: [.posixPermissions: 0o644])
        else {
            throw BlockPageCAError.message("Pangolin could not write the certificate.")
        }

        do {
            try AdministratorShell.run(
                installCommand(cert: certURL.path, key: keyURL.path),
                prompt: "Pangolin wants to add a certificate for showing block pages.")
        } catch AdministratorShell.Failure.canceled {
            throw BlockPageTrustError.canceled
        } catch AdministratorShell.Failure.failed(let message) {
            throw BlockPageCAError.message(message)
        }

        let certificate = generated.certificate
        try await Task.detached { try BlockPageTrustManager.addTrust(certificate) }.value
        userOptedOut = false
    }

    /// Removes the trust from every Pangolin block page CA on this Mac, for Settings when olm
    /// is not running to say which CA it uses. Like olm's own Remove, this leaves the
    /// certificates in the System keychain. macOS asks for an administrator's password.
    static func removeTrust() async throws {
        let certificates = trustedCertificates()
        try await Task.detached {
            for certificate in certificates {
                try BlockPageTrustManager.removeTrust(certificate)
            }
        }.value
        userOptedOut = true
    }

    /// Writes the CA where olm reads it and puts the certificate in the System keychain,
    /// replacing any earlier Pangolin block page CA there. Runs as root. Each file is swapped
    /// in whole with a rename, so olm never reads a partly written one.
    private static func installCommand(cert: String, key: String) -> String {
        let q = AdministratorShell.quote
        let dir = q(directory)
        let keychain = q(systemKeychain)
        return [
            "set -e",
            "/bin/mkdir -p \(dir)",
            "/usr/sbin/chown root:wheel \(dir)",
            "/bin/chmod 700 \(dir)",
            "/usr/bin/install -m 600 -o root -g wheel \(q(key)) \(dir)/\(keyFile).tmp",
            "/bin/mv -f \(dir)/\(keyFile).tmp \(dir)/\(keyFile)",
            "/usr/bin/install -m 644 -o root -g wheel \(q(cert)) \(dir)/\(certFile).tmp",
            "/bin/mv -f \(dir)/\(certFile).tmp \(dir)/\(certFile)",
            "for h in $(/usr/bin/security find-certificate -a -Z -c \(q(commonName)) \(keychain)"
                + " 2>/dev/null | /usr/bin/awk '/^SHA-1 hash:/ {print $3}'); do"
                + " /usr/bin/security delete-certificate -Z \"$h\" \(keychain) >/dev/null 2>&1"
                + " || true; done",
            "/usr/bin/security add-certificates -k \(keychain) \(q(cert))",
        ].joined(separator: "; ")
    }

    // MARK: - Certificate

    private struct Generated {
        let certificate: SecCertificate
        let certificateDER: Data
        let keyPEM: String
    }

    private static func generate(now: Date = Date()) throws -> Generated {
        let key = P256.Signing.PrivateKey()

        var name = commonName
        if let host = Host.current().localizedName, !host.isEmpty {
            name = "\(commonName) (\(host))"
        }
        let subject = DER.sequence(
            DER.set(DER.sequence(DER.oid("2.5.4.10"), DER.utf8(organization))),
            DER.set(DER.sequence(DER.oid("2.5.4.3"), DER.utf8(name))))

        var serial = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, serial.count, &serial) == errSecSuccess else {
            throw BlockPageCAError.message("Pangolin could not create the certificate.")
        }
        serial[0] = (serial[0] & 0x7f) | 0x01

        // RFC 5280 key identifier: SHA-1 of the public key bits.
        let keyID = Data(Insecure.SHA1.hash(data: key.publicKey.x963Representation))
        let extensions = DER.sequence(
            DER.extensionField(
                "2.5.29.19", critical: true,
                DER.sequence(DER.boolean(true), DER.integer(Data([0])))),
            DER.extensionField(
                // keyCertSign and cRLSign: bits 5 and 6, so one unused bit.
                "2.5.29.15", critical: true, DER.bitString(Data([0x06]), unusedBits: 1)),
            DER.extensionField(
                "2.5.29.37", critical: false, DER.sequence(DER.oid("1.3.6.1.5.5.7.3.1"))),
            DER.extensionField("2.5.29.14", critical: false, DER.octetString(keyID)))

        let signatureAlgorithm = DER.sequence(DER.oid("1.2.840.10045.4.3.2"))
        let tbs = DER.sequence(
            DER.explicit(0, DER.integer(Data([2]))),
            DER.integer(Data(serial)),
            signatureAlgorithm,
            subject,  // issuer: self-signed
            DER.sequence(DER.time(now - backdate), DER.time(now + validity)),
            subject,
            key.publicKey.derRepresentation,
            DER.explicit(3, extensions))

        let signature = try key.signature(for: tbs).derRepresentation
        let der = DER.sequence(tbs, signatureAlgorithm, DER.bitString(signature))
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw BlockPageCAError.message("Pangolin created a certificate it could not read.")
        }
        return Generated(certificate: certificate, certificateDER: der, keyPEM: key.pemRepresentation)
    }

    private static func pem(_ type: String, _ der: Data) -> String {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN \(type)-----\n\(body)\n-----END \(type)-----\n"
    }

    nonisolated private static func expiry(of cert: SecCertificate) -> Date? {
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(cert, keys, nil) as? [String: Any],
            let entry = values[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any],
            let seconds = entry[kSecPropertyKeyValue as String] as? NSNumber
        else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds.doubleValue)
    }

    /// Whether the admin trust settings make cert a root. An empty list of settings means
    /// "always trust as root"; an entry without a result defaults to trustRoot.
    nonisolated private static func isTrustedAsRoot(_ cert: SecCertificate) -> Bool {
        var settings: CFArray?
        guard SecTrustSettingsCopyTrustSettings(cert, .admin, &settings) == errSecSuccess,
            let list = settings as? [[String: Any]]
        else { return false }
        if list.isEmpty {
            return true
        }
        let trustRoot = SecTrustSettingsResult.trustRoot.rawValue
        return list.contains { entry in
            guard let result = entry[kSecTrustSettingsResult as String] as? NSNumber else {
                return true
            }
            return result.uint32Value == trustRoot
        }
    }
}

nonisolated enum BlockPageCAError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

/// Just enough DER to build a certificate.
private enum DER {
    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        out.append(length(content.count))
        out.append(content)
        return out
    }

    static func length(_ count: Int) -> Data {
        if count < 0x80 {
            return Data([UInt8(count)])
        }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xff), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    static func sequence(_ parts: Data...) -> Data {
        tlv(0x30, parts.reduce(into: Data()) { $0.append($1) })
    }

    static func set(_ parts: Data...) -> Data {
        tlv(0x31, parts.reduce(into: Data()) { $0.append($1) })
    }

    static func explicit(_ number: UInt8, _ content: Data) -> Data {
        tlv(0xA0 | number, content)
    }

    static func boolean(_ value: Bool) -> Data {
        tlv(0x01, Data([value ? 0xff : 0x00]))
    }

    /// A non-negative integer from its big-endian bytes, minimally encoded.
    static func integer(_ bytes: Data) -> Data {
        var trimmed = Array(bytes.drop(while: { $0 == 0 }))
        if trimmed.isEmpty || trimmed[0] & 0x80 != 0 {
            trimmed.insert(0, at: 0)
        }
        return tlv(0x02, Data(trimmed))
    }

    static func bitString(_ bytes: Data, unusedBits: UInt8 = 0) -> Data {
        tlv(0x03, Data([unusedBits]) + bytes)
    }

    static func octetString(_ bytes: Data) -> Data {
        tlv(0x04, bytes)
    }

    static func utf8(_ string: String) -> Data {
        tlv(0x0C, Data(string.utf8))
    }

    static func oid(_ dotted: String) -> Data {
        let arcs = dotted.split(separator: ".").compactMap { UInt64($0) }
        var out = Data([UInt8(arcs[0] * 40 + arcs[1])])
        for arc in arcs.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(arc & 0x7f)]
            var rest = arc >> 7
            while rest > 0 {
                chunk.insert(UInt8(rest & 0x7f) | 0x80, at: 0)
                rest >>= 7
            }
            out.append(contentsOf: chunk)
        }
        return tlv(0x06, out)
    }

    /// UTCTime before 2050 and GeneralizedTime from then on, as RFC 5280 requires.
    static func time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let year = calendar.component(.year, from: date)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        if year < 2050 {
            formatter.dateFormat = "yyMMddHHmmss'Z'"
            return tlv(0x17, Data(formatter.string(from: date).utf8))
        }
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        return tlv(0x18, Data(formatter.string(from: date).utf8))
    }

    static func extensionField(_ oid: String, critical: Bool, _ value: Data) -> Data {
        if critical {
            return sequence(self.oid(oid), boolean(true), octetString(value))
        }
        return sequence(self.oid(oid), octetString(value))
    }
}
