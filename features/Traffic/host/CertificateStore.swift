import Foundation
import Security
import Contracts

struct TrafficFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// The private directory also isolates mitmdump from the user's default config,
// scripts and CA. Keychain trust always remains under the user's control.
struct CertificateStore: Sendable {
    let directory: URL
    var pem: URL { directory.appendingPathComponent("mitmproxy-ca.pem") }
    var certificate: URL { directory.appendingPathComponent("mitmproxy-ca-cert.pem") }

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("PeekInside/Traffic")) {
        self.directory = directory
    }

    private func openssl(_ args: [String]) throws -> Data {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        tool.arguments = args
        tool.standardInput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        let output = Pipe()
        tool.standardOutput = output
        try tool.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        guard tool.terminationStatus == 0 else {
            throw TrafficFailure("Certificate operation failed. Import a PEM containing a valid development CA and its unencrypted RSA private key.")
        }
        return data
    }

    private func info() throws -> TrafficCertificate? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: pem.path) else { return nil }
        // The public copy may have been moved out of Finder. Extract only
        // the certificate from the existing signing PEM, never its key.
        if !fm.fileExists(atPath: certificate.path) {
            let publicPEM = try openssl(["x509", "-in", pem.path, "-outform", "PEM"])
            try publicPEM.write(to: certificate, options: .withoutOverwriting)
        }
        let args = ["x509", "-in", certificate.path]
        let der = try openssl(args + ["-outform", "DER"])
        guard let cert = SecCertificateCreateWithData(nil, der as CFData) else {
            throw TrafficFailure("Invalid inspection certificate.")
        }
        var trust: SecTrust?
        var trusted = false
        if SecTrustCreateWithCertificates(cert, SecPolicyCreateBasicX509(), &trust) == errSecSuccess, let trust {
            SecTrustSetNetworkFetchAllowed(trust, false)
            trusted = SecTrustEvaluateWithError(trust, nil)
        }
        let output = try openssl(args + ["-noout", "-fingerprint", "-sha256", "-enddate"])
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
        func value(_ key: String) -> String {
            String(lines.first { $0.localizedCaseInsensitiveContains(key) }?.split(separator: "=").last ?? "")
        }
        return TrafficCertificate(file: certificate, fingerprint: value("fingerprint"),
                                  expiration: value("notAfter"), trusted: trusted)
    }

    func perform(_ action: CertificateAction) throws -> TrafficCertificate? {
        let fm = FileManager.default
        switch action {
        case .refresh: return try info()
        case .remove:
            // Only remove files we own. Never remove an imported source or a Keychain entry.
            for name in ["mitmproxy-ca.pem", "mitmproxy-ca-cert.pem", "mitmproxy-ca-cert.cer",
                         "mitmproxy-ca-cert.p12", "mitmproxy-ca.p12", "mitmproxy-dhparam.pem"] {
                let file = directory.appendingPathComponent(name)
                if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
            }
            return nil
        case .generate:
            // A setup sheet may still show Generate while another build has
            // already created the shared CA. Keep its identity and trust.
            if let existing = try info() { return existing }
        case .importPEM: break
        }
        guard !fm.fileExists(atPath: pem.path) else {
            throw TrafficFailure("An inspection CA already exists. Choose Refresh to use it. Only choose Remove if you intend to replace its signing key.")
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let staging = directory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let key = staging.appendingPathComponent("key.pem")
        let cert = staging.appendingPathComponent("cert.pem")
        if case .importPEM(let source) = action {
            guard try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]).isRegularFile == true,
                  (try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) < 131072 else {
                throw TrafficFailure("Choose a PEM file smaller than 128 KB.")
            }
            _ = try openssl(["rsa", "-in", source.path, "-passin", "pass:", "-out", key.path])
            _ = try openssl(["x509", "-in", source.path, "-out", cert.path])
        } else {
            _ = try openssl(["req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes", "-sha256",
                             "-days", "90", "-subj", "/CN=PeekInside Development \(UUID().uuidString.prefix(8))",
                             "-addext", "basicConstraints=critical,CA:TRUE",
                             "-addext", "keyUsage=critical,keyCertSign,cRLSign",
                             "-keyout", key.path, "-out", cert.path])
        }
        let x509 = ["x509", "-in", cert.path, "-noout"]
        let details = String(decoding: try openssl(x509 + ["-text", "-checkend", "0"]), as: UTF8.self)
        guard details.contains("CA:TRUE"), details.contains("Certificate Sign"),
              try openssl(x509 + ["-pubkey"]) == openssl(["rsa", "-in", key.path, "-pubout"]) else {
            throw TrafficFailure("The certificate must be a signing CA matching the supplied RSA key.")
        }
        let publicData = try Data(contentsOf: cert)
        try publicData.write(to: certificate, options: .atomic)
        let combined = try Data(contentsOf: key) + publicData
        try combined.write(to: pem, options: .withoutOverwriting)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pem.path)
        return try info()
    }
}
