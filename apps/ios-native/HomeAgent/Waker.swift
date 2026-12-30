// Wakes the app when a chat ends on the PC while iOS has paused the app, and now and then while one goes on. A free Apple account gets no push messages, but iOS itself goes on
// with a download: the PC answers this one when the chat has ended, or when it has not heard from the app for a minute. Without it, a Live Activity stayed after the reply was finished.
import Foundation

@MainActor
final class Waker: NSObject, URLSessionDownloadDelegate {
    nonisolated static let name = "onyx.ended"
    private var watched: Set<String> = []
    private var task: URLSessionDownloadTask?
    private var waiting: Task<Void, Never>?

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.name)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForResource = 24 * 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    func watch(_ running: Set<String>) {
        let chats = running.filter { !$0.hasPrefix("image:") }
        guard chats != watched else { return }
        watched = chats
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: .milliseconds(500))  // several chats may begin at once
            if !Task.isCancelled { ask() }
        }
    }

    private func ask() {
        task?.cancel()
        task = nil
        guard !watched.isEmpty, Pref.on(Pref.live) else { return }
        task = session.downloadTask(with: sharedStore.ending(of: watched))
        task?.resume()
    }

    /// iOS started or resumed the app for this session.
    func woken() async {
        _ = session  // takes up the finished download
        await sharedStore.woken()
        if !watched.isEmpty { ask() }  // another chat goes on
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    nonisolated func urlSession(_ session: URLSession, task done: URLSessionTask, didCompleteWithError error: Error?) {
        guard (error as? URLError)?.code != .cancelled else { return }
        MainActor.assumeIsolated {
            guard task?.taskIdentifier == done.taskIdentifier else { return }
            task = nil
            Task { await sharedStore.woken() }
        }
    }
}

@MainActor let sharedWaker = Waker()
