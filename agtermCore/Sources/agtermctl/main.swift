import Foundation
import agtermCore
import agtermctlKit

guard let arguments = RemoteWindowsLine.expanded(Array(CommandLine.arguments.dropFirst())) else {
    FileHandle.standardError.write(Data("agtermctl: \(RemoteWindowsLine.argvFlag) takes a base64 JSON array of words\n".utf8))
    exit(64)
}
Agtermctl.main(arguments)
