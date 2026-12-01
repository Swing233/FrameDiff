import CryptoKit
import Foundation

let args = CommandLine.arguments
let fm = FileManager.default
guard args.count >= 3 else { fatalError("Usage: swift scripts/sign-update.swift keygen KEY | sign KEY ARCHIVE SIGNATURE") }
let keyURL = URL(fileURLWithPath: args[2])
switch args[1] {
case "keygen":
    guard args.count == 3, !fm.fileExists(atPath: keyURL.path) else { fatalError("Use a new key path") }
    let key = Curve25519.Signing.PrivateKey()
    guard fm.createFile(atPath: keyURL.path, contents: key.rawRepresentation,
                        attributes: [.posixPermissions: 0o600]) else { fatalError("Cannot write the key") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard args.count == 5 else { fatalError("Provide a ZIP archive and a signature destination") }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: keyURL))
    let archive = try Data(contentsOf: URL(fileURLWithPath: args[3]), options: .mappedIfSafe)
    try key.signature(for: archive).write(to: URL(fileURLWithPath: args[4]), options: .atomic)
default:
    fatalError("Unknown command")
}
