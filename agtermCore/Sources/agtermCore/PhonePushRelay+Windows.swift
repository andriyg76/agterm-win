#if os(Windows)
import Foundation

/// agterm-win posts through curl.exe: its static builds carry no FoundationNetworking.
extension PhonePushRelay {
    typealias Transport = @Sendable (_ url: URL, _ body: Data) async -> Reply

    public static func sender(log: (@Sendable (String) -> Void)? = nil) -> PhonePush.Sender {
        sender(url: url, transport: curl, log: log)
    }

    static func sender(url: URL, transport: @escaping Transport, log: (@Sendable (String) -> Void)? = nil) -> PhonePush.Sender {
        { alert in
            let reply = await transport(url, (try? JSONEncoder().encode(alert)) ?? Data())
            let verdict = answer(try? reply.get())
            if verdict == .failed { log?(failure(reply)) }
            return verdict
        }
    }

    struct CurlFailure: LocalizedError {
        let errorDescription: String?
    }

    /// curl posts with the curl.exe Windows ships in System32, the body on stdin, and reads the status curl appends.
    @Sendable static func curl(_ url: URL, _ body: Data) async -> Reply {
        await withCheckedContinuation { done in
            let worker: @Sendable () -> Void = { done.resume(returning: runCurl(url, body)) }
            Thread.detachNewThread(worker)
        }
    }

    private static func runCurl(_ url: URL, _ body: Data) -> Reply {
        let system = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: system + "\\System32\\curl.exe")
        process.arguments = ["-sS", "-m", String(Int(timeout)), "-X", "POST", "-H", "Content-Type: application/json",
                             "--data-binary", "@-", "-w", "\n%{http_code}", url.absoluteString]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return .failure(error)
        }
        input.fileHandleForWriting.write(body)
        try? input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let split = data.lastIndex(of: 0x0A),
              let status = Int(String(decoding: data[(split + 1)...], as: UTF8.self)) else {
            return .failure(CurlFailure(errorDescription: "curl.exe exited \(process.terminationStatus)"))
        }
        return .success((status, Data(data[..<split])))
    }
}
#endif
