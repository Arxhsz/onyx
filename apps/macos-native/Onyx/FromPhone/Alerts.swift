// Copied from the iPhone app by sync_ios.py. Change it there, not here.
import UserNotifications

extension Background {
    /// For something you are looking at anyway: no alert, only its sound.
    func play(_ chime: Chime) {
        guard Pref.on(Chime.inApp), !microphone(), comesFirst(chime) else { return }
        chime.play()
    }

    /// One sound per event: whatever is not more important than a sound of the last two seconds stays quiet.
    private func comesFirst(_ chime: Chime) -> Bool {
        guard chime.wanted else { return false }
        if let heard, heard.at.timeIntervalSinceNow > -2 {
            guard chime.weight > heard.chime.weight else { return false }
            if let soon, let quiet = soon.content.mutableCopy() as? UNMutableNotificationContent {
                quiet.sound = nil
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [soon.identifier])
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: soon.identifier, content: quiet, trigger: nil))
            }
        }
        soon = nil
        heard = (chime, .now)
        return true
    }

    func notify(_ chime: Chime, _ title: String, _ body: String, chat: String, name: String = "", ask: Ask? = nil, picture: Data? = nil) {
        guard Pref.on(ask == nil ? Pref.replies : Pref.approvals) else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        let whole = Pref.on(Pref.details) ? ask?.whole : nil   // Approve is offered only next to everything that it allows
        content.body = Pref.on(Pref.details) ? whole ?? body : "Open Onyx to see it."
        if Pref.on(Pref.details) { content.subtitle = name }
        content.sound = comesFirst(chime) ? chime.alertSound : nil
        content.threadIdentifier = chat
        content.userInfo = ["chat": chat, "ask": ask?.id ?? ""]
        if let ask, !ask.isQuestion, whole != nil { content.categoryIdentifier = "ask" }
        if let picture, Pref.on(Pref.details) {
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
            if (try? picture.write(to: file)) != nil, let shown = try? UNNotificationAttachment(identifier: "picture", url: file) { content.attachments = [shown] }
        }
        // iOS delivers the less urgent ones a moment later, so that an approval right after them is the one you hear
        let later = content.sound != nil && ask == nil
        let request = UNNotificationRequest(identifier: ask.map { "ask-" + $0.id } ?? "done-" + chat, content: content,
                                            trigger: later ? UNTimeIntervalNotificationTrigger(timeInterval: 0.4, repeats: false) : nil)
        if later { soon = request }
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let chat = notification.request.content.userInfo["chat"] as? String ?? ""
        return await MainActor.run { looking(chat) } ? [] : [.banner, .list, .sound]
    }

    func answered(_ key: String) { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["ask-" + key]) }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let chat = info["chat"] as? String else { return }
        let action = response.actionIdentifier, key = info["ask"] as? String ?? ""
        if action == "approve" || action == "deny" { await LiveControl.handle?(.answer(chat: chat, key: key, ok: action == "approve")) }
        else if action == UNNotificationDefaultActionIdentifier { await MainActor.run { openChat?(chat) } }
    }
}
