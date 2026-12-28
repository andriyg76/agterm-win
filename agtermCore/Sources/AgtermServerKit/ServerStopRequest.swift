import Foundation
import agtermCore

/// ServerStopRequest asks the agterm-server on a socket to stop, as `agtermctl server stop` does, for install, update and
/// uninstall, which then wait for it to save and exit before anything ends it by force (#948).
public enum ServerStopRequest {
    /// send is true when the server answered `server.stop` with ok; false when nothing answers, or the server predates it.
    public static func send(socketPath: String, timeoutSeconds: Int = 5) -> Bool {
        ControlSocketCall.send(ControlRequest(cmd: .serverStop), socketPath: socketPath, timeoutSeconds: timeoutSeconds)?.ok == true
    }
}
