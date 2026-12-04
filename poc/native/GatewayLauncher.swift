import Foundation
import Security
import os

@main struct GatewayLauncher {
    static func main() {
        let log = Logger(subsystem:"org.keyport.poc.desktop",category:"gateway-startup")
        do {
            let gateway = macDir.appendingPathComponent("keyportd")
            let authorization = try VaultAuthorization.load()
            var code: SecStaticCode?
            var requirement: SecRequirement?
            try require(SecStaticCodeCreateWithPath(gateway as CFURL,[],&code) == errSecSuccess &&
                SecRequirementCreateWithString(VaultAuthorization.requirement(authorization.gateway) as CFString,[],&requirement) == errSecSuccess,
                "无法验证网关的发布签名")
            guard let code, let requirement,
                  SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),requirement) == errSecSuccess else {
                throw Failure("网关的运行身份与发布签名不匹配")
            }
            let args = Array(CommandLine.arguments.dropFirst())
            try require(args.isEmpty || args == ["--check-vault"],"不支持的网关启动参数")
            var arguments = ([gateway.path] + args).map { strdup($0) } + [nil]
            defer { arguments.dropLast().forEach { free($0) } }
            try require(arguments.dropLast().allSatisfy { $0 != nil },"无法准备网关启动参数")
            log.info("Starting verified gateway")
            // 继承 launchd 的进程标识和 Mach 服务。keyportd 仍验证自己的发布签名。
            execv(gateway.path,&arguments)
            throw Failure("无法启动已验证的网关")
        } catch {
            log.error("Gateway launcher failed: \(failure(error)["error"] as? String ?? "未知错误", privacy: .public)")
            exit(78)
        }
    }
}
