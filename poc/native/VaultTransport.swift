import Foundation
import Security
import CryptoKit

private let vaultAuthorizationAttribute = "org.keyport.vault.authorization"

struct VaultAuthorization {
    let gateway: String
    let desktop: String
    let helper: String

    static func load() throws -> Self {
        let gatewayURL = macDir.appendingPathComponent("keyportd")
        var envelope = Data(count:4096)
        let size = envelope.withUnsafeMutableBytes {
            getxattr(gatewayURL.path,vaultAuthorizationAttribute,$0.baseAddress,$0.count,0,0)
        }
        guard size > 0, let signed = try? decode(Data(envelope.prefix(size))),
              let payload = (signed["payload"] as? String).flatMap({ Data(base64Encoded:$0) }),
              let signature = (signed["signature"] as? String).flatMap({ Data(base64Encoded:$0) }),
              let root = Data(base64Encoded:stableVaultPublicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation:root),
              key.isValidSignature(signature,for:payload),
              let statement = try? decode(payload), statement["version"] as? Int == 1,
              let gateway = statement["gateway"] as? String, let desktop = statement["desktop"] as? String,
              let helper = statement["helper"] as? String,
              [gateway,desktop,helper].allSatisfy({ matches($0,"[a-f0-9]{40}") }) else {
            throw Failure("缺少可验证的钥匙串组件授权，请从 KeyPort 发布包重新安装。",code:"keychain_component_invalid")
        }
        return Self(gateway:gateway,desktop:desktop,helper:helper)
    }

    static func requirement(_ hash: String) -> String { "cdhash H\"" + hash + "\"" }

    static func verifyProcess(_ pid: pid_t, _ hash: String) throws {
        var observed: SecCode?
        var constraint: SecRequirement?
        let attributes = [kSecGuestAttributePid as String:NSNumber(value:pid)] as CFDictionary
        guard pid > 1, SecCodeCopyGuestWithAttributes(nil,attributes,[],&observed) == errSecSuccess,
              let observed,
              SecRequirementCreateWithString(requirement(hash) as CFString,[],&constraint) == errSecSuccess,
              SecCodeCheckValidity(observed,[],constraint) == errSecSuccess else {
            throw Failure("钥匙串组件的运行身份与发布授权不匹配",code:"keychain_component_invalid")
        }
    }
}

#if KEYPORT_STABLE_VAULT || KEYPORT_VAULT_HELPER
private let vaultFrameLimit = 256 * 1024

private func readVaultFrame(_ input: FileHandle, timeout: Int32) throws -> Object? {
    var buffer = Data()
    var chunk = [UInt8](repeating:0,count:8192)
    while buffer.count <= vaultFrameLimit {
        var descriptor = pollfd(fd:input.fileDescriptor,events:Int16(POLLIN),revents:0)
        let ready = poll(&descriptor,1,timeout)
        if ready < 0, errno == EINTR { continue }
        guard ready > 0 else {
            throw Failure("钥匙串组件未返回结果",code:"keychain_component_unavailable")
        }
        let count = chunk.withUnsafeMutableBytes { Darwin.read(input.fileDescriptor,$0.baseAddress,$0.count) }
        if count < 0, errno == EINTR { continue }
        guard count > 0 else { return nil }
        buffer.append(contentsOf:chunk.prefix(count))
        if buffer.last == 10 { return try decode(Data(buffer.dropLast())) }
    }
    throw Failure("钥匙串组件返回值超出体积上限",code:"keychain_component_invalid")
}

private func writeVaultFrame(_ message: Object, _ output: FileHandle) throws {
    let payload = try bytes(message)
    try require(payload.count <= vaultFrameLimit,"钥匙串操作超出体积上限")
    try output.write(contentsOf:payload + Data([10]))
}

#if KEYPORT_VAULT_HELPER
@main struct KeyPortVaultHelper {
    static func main() {
        signal(SIGPIPE,SIG_IGN)
        do {
            let expected = try VaultAuthorization.load()
            try VaultAuthorization.verifyProcess(getppid(),expected.gateway)
            let vault = Vault(service:label + ".vault-v1")
            let output = FileHandle.standardOutput
            try writeVaultFrame(["ready":true],output)
            while let request = try readVaultFrame(.standardInput,timeout:-1) {
                let response: Object
                do {
                    guard let account = request["account"] as? String, !account.isEmpty, account.utf8.count <= 128 else {
                        throw Failure("钥匙串标识无效")
                    }
                    switch request["action"] as? String {
                    case "add":
                        guard let encoded = request["value"] as? String, let value = Data(base64Encoded:encoded) else {
                            throw Failure("钥匙串数据无效")
                        }
                        try vault.add(account,value)
                        response = [:]
                    case "read":
                        let value = try (request["interactive"] as? Bool == true
                            ? vault.withUserPresence { try vault.read(account) } : vault.read(account))
                        response = ["value":value.base64EncodedString()]
                    case "remove":
                        vault.remove(account)
                        response = [:]
                    default: throw Failure("未知钥匙串操作")
                    }
                } catch { response = failure(error) }
                try writeVaultFrame(response,output)
            }
        } catch { exit(1) }
    }
}
#else
final class StableVaultClient {
    private let process = Process()
    private let input = Pipe(), output = Pipe()

    init(authorization: VaultAuthorization) throws {
        process.executableURL = macDir.appendingPathComponent("keyport-vault")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        do {
            try VaultAuthorization.verifyProcess(process.processIdentifier,authorization.helper)
            guard try readVaultFrame(output.fileHandleForReading,timeout:3000)?["ready"] as? Bool == true else {
                throw Failure("钥匙串组件未通过启动验证",code:"keychain_component_invalid")
            }
        } catch {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            throw error
        }
    }

    deinit { try? input.fileHandleForWriting.close() }

    func call(_ action: String,_ account: String,value: Data? = nil,interactive: Bool = false) throws -> Object {
        var request: Object = ["action":action,"account":account,"interactive":interactive]
        request["value"] = value?.base64EncodedString()
        try writeVaultFrame(request,input.fileHandleForWriting)
        guard let result = try readVaultFrame(output.fileHandleForReading,timeout:interactive ? 90_000 : 3000) else {
            throw Failure("钥匙串组件已断开",code:"keychain_component_unavailable")
        }
        if let error = result["error"] as? String {
            throw Failure(error,code:result["code"] as? String ?? "keychain_read_failed")
        }
        return result
    }
}
#endif
#endif
