#!/usr/bin/env swift
import CryptoKit
import Foundation

// Maintainer-only release signing helper. The private key file is never stored
// in the repository; pass its path as the first argument.
// Usage: swift scripts/sign-release.swift <private-key-file> <file> <output.sig>

let expectedPublicKeyBase64 = "kAgrLfzKyOPKi94XBd1AEjvo/0B1hk/BwltuvZvB22U="

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 4 else {
    fail("usage: swift scripts/sign-release.swift <private-key-file> <file> <output.sig>")
}

let keyURL = URL(fileURLWithPath: CommandLine.arguments[1])
let inputURL = URL(fileURLWithPath: CommandLine.arguments[2])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[3])

guard let keyText = try? String(contentsOf: keyURL, encoding: .utf8) else {
    fail("could not read private key file")
}
let cleanedKey = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
guard let keyData = Data(base64Encoded: cleanedKey), keyData.count == 32 else {
    fail("private key is not base64 raw Ed25519 key data")
}
let key: Curve25519.Signing.PrivateKey
do {
    key = try Curve25519.Signing.PrivateKey(rawRepresentation: keyData)
} catch {
    fail("could not load private key: \(error)")
}
guard key.publicKey.rawRepresentation.base64EncodedString() == expectedPublicKeyBase64 else {
    fail("private key does not match the pinned release public key")
}
guard let message = try? Data(contentsOf: inputURL) else {
    fail("could not read \(inputURL.path)")
}
let signature: Data
do {
    signature = try key.signature(for: message)
} catch {
    fail("could not sign \(inputURL.path): \(error)")
}
do {
    try Data((signature.base64EncodedString() + "\n").utf8).write(to: outputURL, options: .atomic)
} catch {
    fail("could not write \(outputURL.path): \(error)")
}
print("OK: wrote Ed25519 signature to \(outputURL.path)")
