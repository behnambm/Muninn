import Foundation

/// Composition root: creates concrete infrastructure once and injects it into application services.
final class ApplicationContainer {
    let journal: ConnectionJournal
    let notifications: TestNotifications
    let messages: MessageStore
    let session: Session
    let radio: Peripheral
    let dashboardModel: DashboardModel

    init(fileManager: FileManager = .default) throws {
        let journal = ConnectionJournal()
        let notifications = TestNotifications()
        let messages = try SQLiteMessageStore(path: Self.databasePath(fileManager: fileManager))
        let session = Session(
            store: KeychainStore(),
            notifications: notifications,
            pruneGuard: DefaultsPruneGuard(),
            trace: { event, link, code in
                journal.add(.pairing, event, link: link, code.map { [(.errorCode, $0)] } ?? [])
            },
            messages: messages,
            smsSink: notifications
        )
        let radio = Peripheral(session: session, journal: journal)
        let dashboardModel = DashboardModel(
            session: session,
            radio: radio,
            notifications: notifications,
            messages: messages,
            preferences: UserDefaultsDashboardPreferences(),
            clipboard: SystemClipboardClient(),
            runtimeInfo: SystemRuntimeInfoProvider()
        )

        self.journal = journal
        self.notifications = notifications
        self.messages = messages
        self.session = session
        self.radio = radio
        self.dashboardModel = dashboardModel
    }

    func start() {
        radio.start()
    }

    private static func databasePath(fileManager: FileManager) throws -> String {
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        let directory = base.appendingPathComponent("Muninn", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("messages.sqlite3").path
    }
}
