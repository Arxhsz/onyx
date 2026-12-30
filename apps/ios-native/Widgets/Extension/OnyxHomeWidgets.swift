// The list of widgets and controls. LiveActivity.swift adds it to the bundle.
import AppIntents
import SwiftUI
import WidgetKit

struct HomeWidgets: WidgetBundle {
    var body: some Widget {
        HomeWidget()
        ContextLock()
        CurrentLock()
        StartLock()
        SpeakLock()
        NewChatControl()
        TalkControl()
        DictateControl()
        CardControl()
        StopControl()
    }
}

struct HomeWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "onyx.home", intent: HomeChoice.self, provider: HomeProvider()) { HomeView(entry: $0) }
            .configurationDisplayName("Onyx")
            .description("Start a chat, and see what your PC is working on. Hold the widget to choose what it shows.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct ContextLock: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "onyx.lock.context", provider: LockProvider()) { LockContext(entry: $0) }
            .configurationDisplayName("Context").description("How full the current chat is.")
            .supportedFamilies([.accessoryCircular, .accessoryInline])
    }
}

struct CurrentLock: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "onyx.lock.current", provider: LockProvider()) { LockCurrent(entry: $0) }
            .configurationDisplayName("Current chat").description("What Onyx is doing right now.")
            .supportedFamilies([.accessoryRectangular, .accessoryInline])
    }
}

struct StartLock: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "onyx.lock.start", provider: FixedProvider()) { _ in LockStart() }
            .configurationDisplayName("New chat").description("Starts a chat.").supportedFamilies([.accessoryCircular])
    }
}

struct SpeakLock: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "onyx.lock.speak", provider: FixedProvider()) { _ in LockStart(speak: true) }
            .configurationDisplayName("Talk").description("Starts a chat and listens.").supportedFamilies([.accessoryCircular])
    }
}

struct NewChatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "onyx.control.new") { ControlWidgetButton(action: NewChatIntent()) { Label("New chat", systemImage: "square.and.pencil") } }
            .displayName("New chat").description("Opens Onyx with an empty chat.")
    }
}

struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "onyx.control.talk") { ControlWidgetButton(action: TalkIntent()) { Label("Talk to Onyx", systemImage: "waveform") } }
            .displayName("Talk to Onyx").description("Starts a conversation without opening Onyx. Press again to end it.")
    }
}

struct DictateControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "onyx.control.dictate") { ControlWidgetButton(action: DictateIntent()) { Label("Dictate", systemImage: "mic") } }
            .displayName("Dictate to Onyx").description("Writes what you say into the message box, without opening Onyx.")
    }
}

struct CardControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "onyx.control.card") { ControlWidgetButton(action: ShowCardIntent()) { Label("Live Activity", systemImage: "rectangle.badge.plus") } }
            .displayName("Onyx Live Activity").description("Puts up the Live Activity without opening Onyx.")
    }
}

struct StopControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "onyx.control.stop") {
            ControlWidgetButton("Stop Onyx", action: StopAllIntent()) { working in Label(working ? "Stopping" : "Stop", systemImage: "stop.fill") }
        }
        .displayName("Stop Onyx").description("Stops every reply and picture that is running.")
    }
}

#Preview("Small", as: .systemSmall) { HomeWidget() } timeline: { Entry.sample }
#Preview("Medium", as: .systemMedium) { HomeWidget() } timeline: { Entry.sample }
#Preview("Large", as: .systemLarge) { HomeWidget() } timeline: { Entry.sample }
#Preview("Lock", as: .accessoryRectangular) { CurrentLock() } timeline: { Entry.sample }
