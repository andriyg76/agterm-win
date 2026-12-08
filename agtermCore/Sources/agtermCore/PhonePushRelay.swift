import Foundation
// FoundationNetworking links libcurl, which agterm-win's static builds do not carry
#if canImport(FoundationNetworking) && !os(Windows)
import FoundationNetworking
#endif

/// PhonePushRelay posts `PhonePush` alerts to agterm's push relay, which forwards them to APNs.
public enum PhonePushRelay {
    public static let url = URL(string: "https://push.agterm.com/push")!
    static let timeout: TimeInterval = 15

    /// Reply is the relay's HTTP status and body, or the error that kept any response from coming.
    typealias Reply = Result<(status: Int, body: Data), any Error>

    /// answer reads the relay's reply: 410 is APNs refusing the device for good and a 403 carrying the relay's own
    /// `bad registration` is a registration it can no longer open, so both need a new registration from the phone.
    /// Any other 403 may come from Cloudflare's edge, and must not drop a valid registration.
    static func answer(_ reply: (status: Int, body: Data)?) -> PhonePush.Answer {
        switch reply?.status {
        case 200: .sent
        case 410: .unregistered
        case 403 where (try? JSONDecoder().decode([String: String].self, from: reply?.body ?? Data()))?["error"] == "bad registration":
            .unregistered
        default: .failed
        }
    }

    /// failure names why an alert was not sent: the relay's status, or the error when no response came.
    static func failure(_ reply: Reply) -> String {
        switch reply {
        case .success(let response): "the relay answered \(response.status)"
        case .failure(let error): "no response: \(error.localizedDescription)"
        }
    }

    #if os(Windows)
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
    #else
    typealias Transport = @Sendable (URLRequest) async -> Reply

    /// sender posts each alert as JSON to the relay; anything but the relay's known answers is `failed`, and `log` gets the
    /// reason for each failed alert, never its contents.
    public static func sender(log: (@Sendable (String) -> Void)? = nil) -> PhonePush.Sender {
        sender(url: url, transport: post, log: log)
    }

    static func sender(url: URL, transport: @escaping Transport, log: (@Sendable (String) -> Void)? = nil) -> PhonePush.Sender {
        { alert in
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(alert)
            let reply = await transport(request)
            let verdict = answer(try? reply.get())
            if verdict == .failed { log?(failure(reply)) }
            return verdict
        }
    }

    @Sendable static func post(_ request: URLRequest) async -> Reply {
        await withCheckedContinuation { done in
            URLSession.shared.dataTask(with: request) { data, response, error in
                guard let http = response as? HTTPURLResponse else {
                    return done.resume(returning: .failure(error ?? URLError(.badServerResponse)))
                }
                done.resume(returning: .success((http.statusCode, data ?? Data())))
            }.resume()
        }
    }
    #endif
}
