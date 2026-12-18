import XCTest
@testable import PokeTokenBar

/// Hunt mode rules: tokens become damage, kills roll drops, drops pay for upgrades.
final class HuntEngineTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// One monster (100 HP, weak to water, always drops 2 scales), a fire and a water weapon.
    private func catalog(monsterHP: Int = 100) -> HuntCatalog {
        HuntCatalog(
            monsters: [
                HuntMonsterDef(id: "m", names: ["en": "M"], tier: 1, hp: monsterHP, spawnWeight: 1,
                               weakTo: [.water],
                               drops: [HuntDrop(materialID: "scale", weight: 1, min: 2, max: 2)],
                               dropRolls: 1),
            ],
            weapons: [
                HuntWeaponDef(id: "blade", names: ["en": "Blade"], damageType: .fire,
                              attackByLevel: [100, 200], upgradeCosts: [["scale": 4]]),
                HuntWeaponDef(id: "maul", names: ["en": "Maul"], damageType: .water,
                              attackByLevel: [100], upgradeCosts: []),
            ],
            materials: [HuntMaterialDef(id: "scale", names: ["en": "Scale"], tier: 1)])
    }

    /// A state with a non-elite monster already in front of the hunter, so tests do not depend
    /// on the elite roll.
    private func state(_ catalog: HuntCatalog, weapon: String = "blade") -> HuntState {
        var state = HuntState()
        state.equippedWeaponID = weapon
        let hp = catalog.monsters[0].hp
        state.active = ActiveHunt(monsterID: "m", maxHP: hp, hpRemaining: hp, isElite: false)
        return state
    }

    private func apply(_ tokens: Int, to state: inout HuntState, _ catalog: HuntCatalog,
                       seed: UInt64 = 1) -> [HuntEvent] {
        var rng: any RandomNumberGenerator = SeededRNG(seed: seed)
        return HuntEngine.applyTokens(tokens, to: &state, catalog: catalog, now: now, rng: &rng)
    }

    func testDamageScalesWithAttackAndWeakness() {
        XCTAssertEqual(HuntBalance.damage(tokens: 1_000, attack: 100, weak: false), 1_000)
        XCTAssertEqual(HuntBalance.damage(tokens: 1_000, attack: 250, weak: false), 2_500)
        XCTAssertEqual(HuntBalance.damage(tokens: 1_000, attack: 100, weak: true), 1_250)
        XCTAssertEqual(HuntBalance.damage(tokens: -5, attack: 100, weak: false), 0)
    }

    func testTokensPerDamageScalesDamageAndCarriesTheRemainder() {
        var carry = 0
        // 10,000 tokens per damage: 25,000 tokens are 2 damage with half a point left over.
        XCTAssertEqual(HuntBalance.damage(tokens: 25_000, attack: 100, weak: false,
                                          tokensPerDamage: 10_000, carry: &carry), 2)
        // The next 5,000 tokens complete the third point instead of being rounded away.
        XCTAssertEqual(HuntBalance.damage(tokens: 5_000, attack: 100, weak: false,
                                          tokensPerDamage: 10_000, carry: &carry), 1)
        XCTAssertEqual(carry, 0)
    }

    func testSmallRefreshesAddUpToTheSameDamageAsOneLargeOne() {
        var catalog = catalog(monsterHP: 1_000)
        catalog.tokensPerDamage = 1_000
        var drip = state(catalog)
        for _ in 0..<100 { _ = apply(999, to: &drip, catalog) }   // each one alone is under a point
        var lump = state(catalog)
        _ = apply(99_900, to: &lump, catalog)
        XCTAssertEqual(drip.active?.hpRemaining, lump.active?.hpRemaining)
        XCTAssertEqual(lump.active?.hpRemaining, 901)
    }

    func testCatalogWithoutTokensPerDamageDecodesAsOne() throws {
        let json = #"{"monsters":[],"weapons":[],"materials":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(HuntCatalog.self, from: Data(json.utf8)).tokensPerDamage, 1)
    }

    func testTokensBelowHPOnlyWoundTheMonster() {
        let catalog = catalog()
        var state = state(catalog)
        let events = apply(40, to: &state, catalog)
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(state.active?.hpRemaining, 60)
        XCTAssertEqual(state.totalKills, 0)
        XCTAssertEqual(state.totalDamage, 40)
    }

    func testKillGrantsDropsLogsTheHuntAndSpawnsTheNextMonster() {
        let catalog = catalog()
        var state = state(catalog)
        let events = apply(100, to: &state, catalog)
        XCTAssertEqual(state.kills("m"), 1)
        XCTAssertEqual(state.materialCount("scale"), 2)
        XCTAssertEqual(state.log.count, 1)
        XCTAssertEqual(state.log.first?.weaponID, "blade")
        XCTAssertEqual(state.log.first?.drops, ["scale": 2])
        XCTAssertNotNil(state.active, "a new monster appears as soon as one falls")
        guard case .slain(let record)? = events.first else { return XCTFail("first event should be the kill") }
        XCTAssertEqual(record.monsterID, "m")
        guard case .spawned? = events.last else { return XCTFail("last event should be the next spawn") }
    }

    func testWeaknessBonusFinishesAHuntThatPlainDamageWouldNot() {
        let catalog = catalog()
        var plain = state(catalog, weapon: "blade")
        _ = apply(80, to: &plain, catalog)
        XCTAssertEqual(plain.totalKills, 0)

        var weak = state(catalog, weapon: "maul")
        _ = apply(80, to: &weak, catalog)   // 80 × 1.25 = 100
        XCTAssertEqual(weak.totalKills, 1)
    }

    func testLeftoverDamageCarriesIntoTheNextMonster() {
        // 2000 HP so an elite respawn (4000 HP) still cannot be killed by the leftover.
        let catalog = catalog(monsterHP: 2_000)
        var state = state(catalog)
        _ = apply(2_500, to: &state, catalog)
        XCTAssertEqual(state.totalKills, 1)
        let active = try! XCTUnwrap(state.active)
        XCTAssertEqual(active.maxHP - active.hpRemaining, 500)
    }

    func testHugeDeltaIsBoundedByTheKillCap() {
        let catalog = catalog()
        var state = state(catalog)
        _ = apply(1_000_000_000, to: &state, catalog)
        XCTAssertEqual(state.totalKills, HuntBalance.maxKillsPerUpdate)
        XCTAssertEqual(state.log.count, HuntBalance.maxKillsPerUpdate)
    }

    func testFirstUsageSpawnsAMonsterAndEquipsAWeapon() {
        let catalog = catalog()
        var state = HuntState()
        let events = apply(0, to: &state, catalog)
        XCTAssertEqual(state.equippedWeaponID, "blade")
        XCTAssertEqual(state.active?.monsterID, "m")
        XCTAssertEqual(events.count, 1)
    }

    func testUpgradeSpendsMaterialsAndRaisesAttack() {
        let catalog = catalog()
        var state = state(catalog)
        XCTAssertEqual(HuntEngine.upgrade("blade", state: &state, catalog: catalog), .missingMaterials)
        state.materials["scale"] = 5
        XCTAssertTrue(HuntEngine.canUpgrade("blade", state: state, catalog: catalog))
        XCTAssertEqual(HuntEngine.upgrade("blade", state: &state, catalog: catalog), .upgraded(newLevel: 2))
        XCTAssertEqual(state.materialCount("scale"), 1)
        XCTAssertEqual(catalog.weapon("blade")?.attack(atLevel: state.weaponLevel("blade")), 200)
        XCTAssertEqual(HuntEngine.upgrade("blade", state: &state, catalog: catalog), .maxLevel)
        XCTAssertEqual(HuntEngine.upgrade("nope", state: &state, catalog: catalog), .unknownWeapon)
    }

    func testUpgradedWeaponDealsMoreDamage() {
        let catalog = catalog()
        var state = state(catalog)
        state.weaponLevels["blade"] = 2
        _ = apply(30, to: &state, catalog)   // 30 × 2.0 = 60
        XCTAssertEqual(state.active?.hpRemaining, 40)
    }

    func testReconcileRepairsAStateThatPointsAtRemovedContent() {
        let catalog = catalog()
        var state = HuntState()
        state.equippedWeaponID = "removed"
        state.weaponLevels["blade"] = 99
        state.active = ActiveHunt(monsterID: "removed", maxHP: 10, hpRemaining: 10, isElite: false)
        HuntEngine.reconcile(&state, catalog: catalog)
        XCTAssertEqual(state.equippedWeaponID, "blade")
        XCTAssertEqual(state.weaponLevel("blade"), 2)
        XCTAssertNil(state.active)
    }

    func testEliteDoublesHPAndDrops() {
        let catalog = catalog()
        var state = HuntState()
        state.equippedWeaponID = "blade"
        state.active = ActiveHunt(monsterID: "m", maxHP: 200, hpRemaining: 200, isElite: true)
        _ = apply(200, to: &state, catalog)
        XCTAssertEqual(state.materialCount("scale"), 4)
        XCTAssertEqual(state.eliteKillCounts["m"], 1)
    }

    func testStateDecodingToleratesMissingAndDamagedFields() throws {
        let json = #"{"equippedWeaponID":"blade","materials":"oops","totalDamage":-3}"#
        let state = try JSONDecoder().decode(HuntState.self, from: Data(json.utf8))
        XCTAssertEqual(state.equippedWeaponID, "blade")
        XCTAssertEqual(state.materials, [:])
        XCTAssertEqual(state.totalDamage, 0)
        XCTAssertNil(state.active)
    }

    func testBuiltInCatalogIsUsableAndSelfConsistent() {
        let catalog = HuntCatalog.builtIn
        XCTAssertTrue(catalog.isUsable)
        XCTAssertEqual(catalog.weapons.count, 14)
        XCTAssertEqual(catalog.monsters.count, 10)
        let materialIDs = Set(catalog.materials.map(\.id))
        for monster in catalog.monsters {
            for drop in monster.drops { XCTAssertTrue(materialIDs.contains(drop.materialID), drop.materialID) }
        }
        for weapon in catalog.weapons {
            XCTAssertEqual(weapon.upgradeCosts.count, weapon.maxLevel - 1, weapon.id)
            for cost in weapon.upgradeCosts {
                XCTAssertFalse(cost.isEmpty, weapon.id)
                for id in cost.keys { XCTAssertTrue(materialIDs.contains(id), id) }
            }
        }
    }

    func testBuiltInWeaponsReachLevelEightAndCoverEveryElement() {
        let catalog = HuntCatalog.builtIn
        XCTAssertTrue(catalog.weapons.allSatisfy { $0.maxLevel == 8 })
        XCTAssertEqual(Set(catalog.weapons.map(\.damageType)), Set(DamageType.allCases))
        // Every monster must be weak to an element some weapon has, or its bonus is unreachable.
        let available = Set(catalog.weapons.map(\.damageType))
        for monster in catalog.monsters {
            XCTAssertFalse(available.isDisjoint(with: monster.weakTo), monster.id)
        }
    }

    func testSpriteSheetFramesAreReadLeftToRightTopToBottom() {
        let sheet = HuntSpriteSheet(image: "m-idle.png", frameWidth: 10, frameHeight: 8, frames: 5,
                                    columns: 3, rows: 2, frameDurationMs: 100, loop: true)
        XCTAssertEqual(sheet.frameOrigin(0).x, 0)
        XCTAssertEqual(sheet.frameOrigin(2).x, 20)
        XCTAssertEqual(sheet.frameOrigin(3).x, 0)
        XCTAssertEqual(sheet.frameOrigin(3).y, 8)
        XCTAssertTrue(sheet.fits(pixelWidth: 30, pixelHeight: 16))
        XCTAssertFalse(sheet.fits(pixelWidth: 29, pixelHeight: 16), "the image is narrower than the grid")
    }

    func testSpriteSheetWithNoFramesIsRejected() {
        let sheet = HuntSpriteSheet(image: "m-idle.png", frameWidth: 10, frameHeight: 8, frames: 0,
                                    columns: 3, rows: 1, frameDurationMs: 100, loop: true)
        XCTAssertFalse(sheet.fits(pixelWidth: 30, pixelHeight: 8))
    }

    func testSpriteSheetLookupPrefersTheSharpestVariant() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hunt-assets-\(UUID().uuidString)")
        let monsters = root.appendingPathComponent("monsters")
        try FileManager.default.createDirectory(at: monsters, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(HuntAssets.spriteSheetURL(monsterID: "m", root: root))
        try Data("{}".utf8).write(to: monsters.appendingPathComponent("m-idle@1x.json"))
        XCTAssertEqual(HuntAssets.spriteSheetURL(monsterID: "m", root: root)?.lastPathComponent, "m-idle@1x.json")
        try Data("{}".utf8).write(to: monsters.appendingPathComponent("m-idle@3x.json"))
        XCTAssertEqual(HuntAssets.spriteSheetURL(monsterID: "m", root: root)?.lastPathComponent, "m-idle@3x.json")
    }

    func testAssetNamesCannotLeaveTheAssetsFolder() {
        XCTAssertTrue(HuntAssets.isSafeName("jin-dahaad-idle@3x.png"))
        XCTAssertFalse(HuntAssets.isSafeName("../secret"))
        XCTAssertFalse(HuntAssets.isSafeName("a/b"))
        XCTAssertFalse(HuntAssets.isSafeName(".hidden"))
        XCTAssertFalse(HuntAssets.isSafeName(""))
    }

    func testCatalogWithNothingToSpawnIsNotUsable() {
        var catalog = catalog()
        catalog.monsters[0].spawnWeight = 0
        XCTAssertFalse(catalog.isUsable)
    }
}

@MainActor
final class HuntStoreTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("hunt-\(UUID().uuidString).json")
    }

    func testProgressSurvivesARestart() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = HuntStore(catalog: .builtIn, fileURL: url, rng: SeededRNG(seed: 7))
        XCTAssertNotNil(first.state.active, "a monster is waiting on first launch")
        first.applyUsage(1_000_000)   // 100 damage at the built-in rate, 125 on a weakness
        let wounded = first.state.active
        XCTAssertTrue([100, 125].contains(first.state.totalDamage), "\(first.state.totalDamage)")

        let second = HuntStore(catalog: .builtIn, fileURL: url, rng: SeededRNG(seed: 99))
        XCTAssertEqual(second.state.active, wounded)
        XCTAssertEqual(second.state.totalDamage, first.state.totalDamage)
    }

    func testUnreadableSaveIsSetAsideAndTheStoreStartsFresh() throws {
        let url = tempURL()
        let backup = url.appendingPathExtension("corrupt")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: backup)
        }
        try Data("not json".utf8).write(to: url)
        let store = HuntStore(catalog: .builtIn, fileURL: url, rng: SeededRNG(seed: 3))
        XCTAssertEqual(store.state.totalKills, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
    }

    func testInvalidCatalogOverrideFallsBackToBuiltIn() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"monsters":[],"weapons":[],"materials":[]}"#.utf8).write(to: url)
        XCTAssertEqual(HuntStore.loadCatalog(overrideURL: url), .builtIn)
    }

    func testValidCatalogOverrideReplacesBuiltIn() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var custom = HuntCatalog.builtIn
        custom.monsters = [custom.monsters[0]]
        try JSONEncoder().encode(custom).write(to: url)
        XCTAssertEqual(HuntStore.loadCatalog(overrideURL: url).monsters.count, 1)
    }
}
