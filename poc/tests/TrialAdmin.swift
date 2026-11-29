import Foundation

// 仅在隔离试验中替代桌面，正式网关始终拒绝该签名。
@main struct TrialAdmin {
    static func main() {
        do {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let output = try rpc(decode(input),admin:true)
            try FileHandle.standardOutput.write(contentsOf:bytes(output))
        } catch {
            FileHandle.standardError.write((try? bytes(failure(error))) ?? Data())
            FileHandle.standardError.write(Data([10]))
            exit(1)
        }
    }
}
