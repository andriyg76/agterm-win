import Foundation
import agtermCore

/// ServerClientRow is how one entry of `server.clients` reads in agterm-server's tray window (#948): the only place that
/// words it, so a phone's name can take the title's place once the server can tell which key connected.
/// The address is on screen only; nothing logs it above debug.
public struct ServerClientRow: Equatable, Sendable {
    /// Kind is what the viewer said it is: a phone names its device in a presentation hello; anything else is unnamed,
    /// never guessed to be a computer.
    public enum Kind: Equatable, Sendable { case phone, unnamed }

    public let kind: Kind
    public let title: String
    public let detail: String

    public init(kind: Kind, title: String, detail: String) {
        self.kind = kind
        self.title = title
        self.detail = detail
    }

    /// row words `client`: a phone by the device its hello named, a viewer that named none as a device, and one with no
    /// ssh address as this PC; several viewers of one kind behind one address say how many. A tunnel's loopback address
    /// is an address like any other, not this PC. A device and an iPhone on one address stay two rows: nothing says they
    /// are one phone.
    public static func row(_ client: ControlServerClient, now: Date = Date(), timeZone: TimeZone = .current) -> ServerClientRow {
        let device = client.device.flatMap(PresentationDevice.init(rawValue:))
        let kind: Kind = device == nil ? .unnamed : .phone
        let title = device?.displayName ?? (client.address == nil ? "This PC" : "Device")
        var parts: [String] = []
        if let address = client.address { parts.append(address) } else if device != nil { parts.append("this PC") }
        if client.connections > 1 { parts.append("\(client.connections) connections") }
        parts.append("since " + since(Date(timeIntervalSince1970: client.since), now: now, timeZone: timeZone))
        return ServerClientRow(kind: kind, title: title, detail: parts.joined(separator: " · "))
    }

    /// since is the time of day for today, else the day and month.
    static func since(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMMM"
        return formatter.string(from: date)
    }
}
