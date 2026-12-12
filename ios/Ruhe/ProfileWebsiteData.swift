import Observation
import WebKit

@MainActor @Observable
final class ProfileWebsiteData {
    let store: WKWebsiteDataStore
    private var removal: Task<Void, Never>?

    init(store: WKWebsiteDataStore) { self.store = store }

    var isClearing: Bool { removal != nil }

    func clear() async {
        if let removal {
            await removal.value
            return
        }
        let task = Task { [store] in
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
        removal = task
        await task.value
        removal = nil
    }
}
