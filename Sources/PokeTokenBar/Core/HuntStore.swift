import Foundation
import Observation

/// Owns the hunt-mode save (`hunt-state.json`) and applies usage deltas to it through `HuntEngine`.
/// The token ledger stays in `CompanionStore` — this store only ever receives a delta that the
/// ledger has already decided is new usage (`CompanionStore.onUsageDelta`), so the two games can
/// never count the same tokens differently.
@MainActor
@Observable
final class HuntStore {
    private(set) var state = HuntState()
    let catalog: HuntCatalog
    /// Events from the most recent `applyUsage`, for UI feedback. `eventSeq` bumps with each batch.
    private(set) var lastEvents: [HuntEvent] = []
    private(set) var eventSeq = 0

    private let fileURL: URL
    private let clock: () -> Date
    private var rng: any RandomNumberGenerator

    init(catalog: HuntCatalog? = nil,
         fileURL: URL? = nil,
         clock: @escaping () -> Date = Date.init,
         rng: any RandomNumberGenerator = SystemRandomNumberGenerator()) {
        self.catalog = catalog ?? Self.loadCatalog()
        self.fileURL = fileURL ?? Self.defaultURL()
        self.clock = clock
        self.rng = rng
        load()
        // Work on locals and assign once: one observable mutation, and no overlapping `inout`
        // access to two properties of `self`.
        var working = state
        var generator = self.rng
        HuntEngine.reconcile(&working, catalog: self.catalog)
        let spawned = HuntEngine.spawnIfNeeded(&working, catalog: self.catalog, rng: &generator)
        state = working
        self.rng = generator
        if spawned != nil { save() }
    }

    static func defaultURL() -> URL {
        AppStatePaths.directory().appendingPathComponent("hunt-state.json")
    }

    static func catalogOverrideURL() -> URL {
        AppStatePaths.directory().appendingPathComponent("hunt-catalog.json")
    }

    /// The content in use: a valid `hunt-catalog.json` in the state directory, else the built-in one.
    static func loadCatalog(overrideURL: URL? = nil) -> HuntCatalog {
        let url = overrideURL ?? catalogOverrideURL()
        guard let data = try? Data(contentsOf: url) else { return .builtIn }
        guard let custom = try? JSONDecoder().decode(HuntCatalog.self, from: data), custom.isUsable else {
            AppLog.write("hunt catalog override ignored — not decodable or not usable: \(url.lastPathComponent)")
            return .builtIn
        }
        return custom
    }

    // MARK: Derived values (UI)

    var activeMonster: HuntMonsterDef? { state.active.flatMap { catalog.monster($0.monsterID) } }
    var equippedWeapon: HuntWeaponDef? { catalog.weapon(state.equippedWeaponID) }
    var equippedAttack: Int { equippedWeapon.map { $0.attack(atLevel: state.weaponLevel($0.id)) } ?? 0 }

    /// 0…1 — how much of the active monster's health is gone.
    var huntProgress: Double {
        guard let active = state.active, active.maxHP > 0 else { return 0 }
        return 1 - Double(active.hpRemaining) / Double(active.maxHP)
    }

    func canUpgrade(_ weaponID: String) -> Bool {
        HuntEngine.canUpgrade(weaponID, state: state, catalog: catalog)
    }

    // MARK: Actions

    func applyUsage(_ tokens: Int) {
        guard tokens > 0 else { return }
        var working = state
        var generator = rng
        let events = HuntEngine.applyTokens(tokens, to: &working, catalog: catalog, now: clock(), rng: &generator)
        state = working
        rng = generator
        if !events.isEmpty {
            lastEvents = events
            eventSeq += 1
        }
        save()
    }

    @discardableResult
    func equip(_ weaponID: String) -> Bool {
        var working = state
        guard HuntEngine.equip(weaponID, state: &working, catalog: catalog) else { return false }
        state = working
        save()
        return true
    }

    @discardableResult
    func upgrade(_ weaponID: String) -> HuntUpgradeResult {
        var working = state
        let result = HuntEngine.upgrade(weaponID, state: &working, catalog: catalog)
        if case .upgraded = result {
            state = working
            save()
        }
        return result
    }

    // MARK: Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }   // no file = first run
        guard let loaded = try? JSONDecoder().decode(HuntState.self, from: data) else {
            // Keep the unreadable file for inspection instead of overwriting it on the next save.
            let backup = fileURL.appendingPathExtension("corrupt")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            AppLog.write("hunt state decode failed — original backed up to \(backup.lastPathComponent)")
            return
        }
        state = loaded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
