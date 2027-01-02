#!/usr/bin/env swift
import CryptoKit
import Foundation

// Verifies a detached Ed25519 release signature against the key pinned in
// Sources/NekoRobloxInstancesCore/AppUpdate.swift.
// Usage: swift scripts/verify-release.swift <file> <file.sig>

let pinnedPublicKeyBase64 = "kAgrLfzKyOPKi94XBd1AEjvo/0B1hk/BwltuvZvB22U="

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else {
    fail("usage: swift scripts/verify-release.swift <file> <file.sig>")
}

let fileURL = URL(fileURLWithPath: CommandLine.arguments[1])
let signatureURL = URL(fileURLWithPath: CommandLine.arguments[2])

guard let message = try? Data(contentsOf: fileURL) else {
    fail("could not read \(fileURL.path)")
}
guard let signatureText = try? String(contentsOf: signatureURL, encoding: .utf8) else {
    fail("could not read \(signatureURL.path)")
}
let cleaned = signatureText.trimmingCharacters(in: .whitespacesAndNewlines)
guard let signature = Data(base64Encoded: cleaned), signature.count == 64 else {
    fail("signature is not valid base64 Ed25519 data")
}
guard let publicKeyData = Data(base64Encoded: pinnedPublicKeyBase64),
      publicKeyData.count == 32,
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData) else {
    fail("pinned public key is invalid")
}
guard publicKey.isValidSignature(signature, for: message) else {
    fail("signature does not match the pinned release key")
}
print("OK: valid Ed25519 signature from pinned key")
