import agtermCore

/// NotificationSound is Settings ▸ Notifications ▸ Notification sound: the sound a banner plays, stored as a Mac's
/// `AppSettings.notificationSoundName`. On macOS it rides the banner as `UNNotificationSound`; here it rides the toast as
/// its `<audio>`, so banners off, Focus Assist or Do Not Disturb silence it as they do there. A toast plays only Windows'
/// notification sound events, so these are the choices, each previewed in Settings through its `PlaySound` alias:
///
/// | Settings row | Toast audio                            | macOS names stored by a Mac that play it |
/// |--------------|----------------------------------------|------------------------------------------|
/// | None         | `<audio silent="true"/>`               | none (a Mac's nil)                       |
/// | Default      | Windows' default notification sound    | Blow, Glass                              |
/// | Message      | `ms-winsoundevent:Notification.IM`     | Bottle, Ping, Pop, Tink                  |
/// | Mail         | `ms-winsoundevent:Notification.Mail`   | Purr, Submarine                          |
/// | Reminder     | `ms-winsoundevent:Notification.Reminder` | Basso, Funk, Hero                      |
/// | Text message | `ms-winsoundevent:Notification.SMS`    | Frog, Morse, Sosumi                      |
///
/// Unlike macOS, whose default is None, agterm-win's default stays Windows' own sound, as the checkbox this picker
/// replaced (`NotificationSettings.sound`) played it: None is `sound` off, Default is `sound` on with no name.
public enum NotificationSound {
    /// choices are the rows after None: the name Settings shows and stores, and the toast's sound event.
    public static let choices: [(name: String, event: String)] = [
        ("Default", "Notification.Default"), ("Message", "Notification.IM"), ("Mail", "Notification.Mail"),
        ("Reminder", "Notification.Reminder"), ("Text message", "Notification.SMS"),
    ]

    /// label is how Settings shows a choice's stored `name`, which stays English on disk.
    public static func label(_ name: String) -> String {
        switch name {
        case "Default": L10n.t("sound.notification.default")
        case "Message": L10n.t("sound.notification.message")
        case "Mail": L10n.t("sound.notification.mail")
        case "Reminder": L10n.t("sound.notification.reminder")
        case "Text message": L10n.t("sound.notification.textMessage")
        default: name
        }
    }

    /// macNames maps each macOS system sound a Mac's picker stores to the choice that plays here.
    public static let macNames: [String: String] = [
        "Basso": "Reminder", "Blow": "Default", "Bottle": "Message", "Frog": "Text message", "Funk": "Reminder", "Glass": "Default",
        "Hero": "Reminder", "Morse": "Text message", "Ping": "Message", "Pop": "Message", "Purr": "Mail", "Sosumi": "Text message",
        "Submarine": "Mail", "Tink": "Message",
    ]

    /// choice is the row a stored name plays as: nil or an unknown name is Default, a macOS name its counterpart.
    public static func choice(for name: String?) -> String {
        guard let name else { return "Default" }
        let windows = macNames[name] ?? name
        return choices.contains { $0.name == windows } ? windows : "Default"
    }

    /// event is the sound event a stored name plays, also its `PlaySound` alias.
    public static func event(for name: String?) -> String {
        let picked = choice(for: name)
        return choices.first { $0.name == picked }?.event ?? "Notification.Default"
    }

    /// audio is a toast's `<audio>` element: silent without `sound`, none for Default, whose sound Windows picks itself.
    public static func audio(sound: Bool, name: String?) -> String {
        guard sound else { return "<audio silent=\"true\"/>" }
        let event = event(for: name)
        return event == "Notification.Default" ? "" : "<audio src=\"ms-winsoundevent:\(event)\"/>"
    }
}
