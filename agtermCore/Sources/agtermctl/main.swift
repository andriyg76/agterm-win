import agtermCore
import agtermctlKit
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#elseif canImport(ucrt)
import ucrt
#endif

guard let arguments = RemoteWindowsLine.expanded(Array(CommandLine.arguments.dropFirst())) else {
    fputs("agtermctl: \(RemoteWindowsLine.argvFlag) takes a base64 JSON array of words\n", stderr)
    exit(64)
}
Agtermctl.main(arguments)
