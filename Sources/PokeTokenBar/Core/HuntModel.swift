import Foundation

// Hunt mode — tokens are damage. A random monster appears, the equipped weapon turns token usage
// into damage, a slain monster drops random materials, and materials upgrade weapons.
//
// Everything in this file is pure (Foundation only, no I/O) so it is unit-testable off the main
// actor. Content (monsters, weapons, materials) lives in `HuntCatalog`, which is plain data:
// the built-in catalog is original placeholder content, and a `hunt-catalog.json` in the state
// directory replaces it without a code change (see `HuntStore`).

/// A weapon's element. A monster that lists it in `weakTo` takes bonus damage.
enum DamageType: String, Codable, Sendable, CaseIterable {
    case water, ice, fire, dragon, thunder
}

struct HuntMaterialDef: Codable, Sendable, Equatable, Identifiable {
    var id: String
    /// Language code (`AppLanguage.rawValue`) → display name. `en` is the fallback.
    var names: [String: String]
    var tier: Int
}

struct HuntDrop: Codable, Sendable, Equatable {
    var materialID: String
    /// Relative chance among this monster's drops.
    var weight: Int
    var min: Int
    var max: Int
}

struct HuntMonsterDef: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var names: [String: String]
    /// 1 (common) … 5 (rarest). Display and balance grouping only.
    var tier: Int
    /// Hit points, in damage units (one token with a 100-attack weapon = one damage).
    var hp: Int
    /// Relative chance to appear.
    var spawnWeight: Int
    var weakTo: [DamageType]
    var drops: [HuntDrop]
    /// How many times the drop table is rolled per kill.
    var dropRolls: Int
}

struct HuntWeaponDef: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var names: [String: String]
    var damageType: DamageType
    /// Attack at level 1, 2, … — 100 means one damage per token.
    var attackByLevel: [Int]
    /// `upgradeCosts[i]` is the materials needed to go from level `i + 1` to `i + 2`.
    var upgradeCosts: [[String: Int]]

    var maxLevel: Int { attackByLevel.count }

    func attack(atLevel level: Int) -> Int {
        guard !attackByLevel.isEmpty else { return 0 }
        return attackByLevel[Swift.min(Swift.max(level, 1), attackByLevel.count) - 1]
    }

    /// Cost to leave `level`, or nil at max level.
    func upgradeCost(fromLevel level: Int) -> [String: Int]? {
        guard level >= 1, level < maxLevel, upgradeCosts.indices.contains(level - 1) else { return nil }
        return upgradeCosts[level - 1]
    }
}

struct HuntCatalog: Codable, Sendable, Equatable {
    var monsters: [HuntMonsterDef]
    var weapons: [HuntWeaponDef]
    var materials: [HuntMaterialDef]
    /// How many tokens make one point of damage with a 100-attack weapon. Raising it lets
    /// monster HP stay in small, readable numbers; it is the single dial for overall pace.
    var tokensPerDamage: Int = 1
    /// Display name of the rare individual (language code → name). Nil uses the built-in wording.
    var eliteNames: [String: String]? = nil

    enum CodingKeys: String, CodingKey { case monsters, weapons, materials, tokensPerDamage, eliteNames }

    func monster(_ id: String) -> HuntMonsterDef? { monsters.first { $0.id == id } }
    func weapon(_ id: String) -> HuntWeaponDef? { weapons.first { $0.id == id } }
    func material(_ id: String) -> HuntMaterialDef? { materials.first { $0.id == id } }

    /// A catalog the engine can run without trapping: something can spawn, something can be
    /// equipped, and every number that feeds arithmetic is positive.
    var isUsable: Bool {
        guard !weapons.isEmpty, monsters.contains(where: { $0.spawnWeight > 0 }) else { return false }
        guard (1...HuntBalance.maxTokensPerDamage).contains(tokensPerDamage) else { return false }
        for monster in monsters {
            guard monster.hp > 0, monster.spawnWeight >= 0, monster.dropRolls >= 0 else { return false }
            for drop in monster.drops {
                guard drop.weight >= 0, drop.min >= 0, drop.max >= drop.min else { return false }
            }
        }
        for weapon in weapons {
            guard !weapon.attackByLevel.isEmpty, weapon.attackByLevel.allSatisfy({ $0 > 0 }) else { return false }
            guard weapon.upgradeCosts.allSatisfy({ $0.values.allSatisfy { $0 >= 0 } }) else { return false }
        }
        return Set(monsters.map(\.id)).count == monsters.count
            && Set(weapons.map(\.id)).count == weapons.count
    }

    static func localized(_ names: [String: String], lang: String, fallback: String) -> String {
        names[lang] ?? names["en"] ?? fallback
    }
}

extension HuntCatalog {
    // In an extension so the memberwise initializer survives. `tokensPerDamage` is optional in
    // the file: a catalog written before it existed means one token per damage.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        monsters = try c.decode([HuntMonsterDef].self, forKey: .monsters)
        weapons = try c.decode([HuntWeaponDef].self, forKey: .weapons)
        materials = try c.decode([HuntMaterialDef].self, forKey: .materials)
        tokensPerDamage = try c.decodeIfPresent(Int.self, forKey: .tokensPerDamage) ?? 1
        eliteNames = try c.decodeIfPresent([String: String].self, forKey: .eliteNames)
    }
}

enum HuntBalance {
    /// Damage multiplier, in percent, when the monster is weak to the weapon's damage type.
    static let weaknessPercent = 125
    /// Chance, per thousand spawns, of an elite individual (the rare variant worth collecting).
    static let eliteChancePerMille = 30
    static let eliteHPMultiplier = 2
    static let eliteDropMultiplier = 2
    /// Most recent hunts kept in the log.
    static let logLimit = 200
    /// One usage delta never slays more than this many monsters (corrupt-input backstop).
    static let maxKillsPerUpdate = 100
    /// Clamp for a single usage delta so the arithmetic below cannot overflow `Int`.
    static let maxTokensPerUpdate = 100_000_000_000
    static let maxAttack = 10_000
    static let maxTokensPerDamage = 1_000_000_000

    /// Damage for a token delta. `carry` holds the fraction of a damage point that the previous
    /// call could not pay out (in units of 1 / (10_000 × tokensPerDamage) damage) — without it,
    /// every refresh smaller than `tokensPerDamage` tokens would round down to nothing.
    static func damage(tokens: Int, attack: Int, weak: Bool, tokensPerDamage: Int, carry: inout Int) -> Int {
        let tokens = Swift.min(Swift.max(tokens, 0), maxTokensPerUpdate)
        let attack = Swift.min(Swift.max(attack, 0), maxAttack)
        let divisor = 10_000 * Swift.min(Swift.max(tokensPerDamage, 1), maxTokensPerDamage)
        // Largest value: 1e11 × 1e4 × 125 = 1.25e17, plus a carry below 1e13 — inside Int64.
        let total = tokens * attack * (weak ? weaknessPercent : 100) + Swift.min(Swift.max(carry, 0), divisor - 1)
        carry = total % divisor
        return total / divisor
    }

    /// One token per damage, nothing carried — the plain formula.
    static func damage(tokens: Int, attack: Int, weak: Bool) -> Int {
        var carry = 0
        return damage(tokens: tokens, attack: attack, weak: weak, tokensPerDamage: 1, carry: &carry)
    }
}

struct ActiveHunt: Codable, Sendable, Equatable {
    var monsterID: String
    var maxHP: Int
    var hpRemaining: Int
    var isElite: Bool
}

struct HuntRecord: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var monsterID: String
    var weaponID: String
    var isElite: Bool
    var date: Date
    /// Material id → quantity.
    var drops: [String: Int]
}

enum HuntEvent: Equatable, Sendable {
    case spawned(monsterID: String, isElite: Bool)
    case slain(HuntRecord)
}

enum HuntUpgradeResult: Equatable, Sendable {
    case upgraded(newLevel: Int)
    case maxLevel
    case missingMaterials
    case unknownWeapon
}

struct HuntState: Codable, Sendable, Equatable {
    var active: ActiveHunt?
    var equippedWeaponID: String = ""
    /// Weapon id → level. A weapon that is not listed is level 1 (every weapon is owned from the start).
    var weaponLevels: [String: Int] = [:]
    var materials: [String: Int] = [:]
    var killCounts: [String: Int] = [:]
    var eliteKillCounts: [String: Int] = [:]
    /// Newest first.
    var log: [HuntRecord] = []
    var totalDamage = 0
    /// Fraction of a damage point not yet paid out — see `HuntBalance.damage`.
    var damageCarry = 0

    init() {}

    // Lenient decoding: a missing or damaged field falls back to its default instead of
    // discarding the whole save (same policy as `CompanionState`).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        active = try? c.decodeIfPresent(ActiveHunt.self, forKey: .active)
        equippedWeaponID = (try? c.decodeIfPresent(String.self, forKey: .equippedWeaponID)) ?? ""
        weaponLevels = (try? c.decodeIfPresent([String: Int].self, forKey: .weaponLevels)) ?? [:]
        materials = (try? c.decodeIfPresent([String: Int].self, forKey: .materials)) ?? [:]
        killCounts = (try? c.decodeIfPresent([String: Int].self, forKey: .killCounts)) ?? [:]
        eliteKillCounts = (try? c.decodeIfPresent([String: Int].self, forKey: .eliteKillCounts)) ?? [:]
        log = (try? c.decodeIfPresent([HuntRecord].self, forKey: .log)) ?? []
        totalDamage = Swift.max(0, (try? c.decodeIfPresent(Int.self, forKey: .totalDamage)) ?? 0)
        damageCarry = Swift.max(0, (try? c.decodeIfPresent(Int.self, forKey: .damageCarry)) ?? 0)
    }

    func weaponLevel(_ id: String) -> Int { Swift.max(1, weaponLevels[id] ?? 1) }
    func materialCount(_ id: String) -> Int { Swift.max(0, materials[id] ?? 0) }
    func kills(_ monsterID: String) -> Int { killCounts[monsterID] ?? 0 }
    var totalKills: Int { killCounts.values.reduce(0, +) }
    var discoveredMonsterIDs: Set<String> { Set(killCounts.filter { $0.value > 0 }.keys) }
}

/// The hunt rules. Stateless: every function takes the state it changes.
enum HuntEngine {
    /// Makes a loaded state consistent with the catalog — content can change between launches
    /// (an edited `hunt-catalog.json`), and a save must never point at something that is gone.
    static func reconcile(_ state: inout HuntState, catalog: HuntCatalog) {
        if catalog.weapon(state.equippedWeaponID) == nil {
            state.equippedWeaponID = catalog.weapons.first?.id ?? ""
        }
        for (id, level) in state.weaponLevels {
            guard let weapon = catalog.weapon(id) else { continue }
            state.weaponLevels[id] = Swift.min(Swift.max(level, 1), weapon.maxLevel)
        }
        if let active = state.active {
            if catalog.monster(active.monsterID) == nil || active.maxHP <= 0 {
                state.active = nil
            } else {
                state.active!.hpRemaining = Swift.min(Swift.max(active.hpRemaining, 0), active.maxHP)
            }
        }
    }

    static func pickMonster(catalog: HuntCatalog, rng: inout any RandomNumberGenerator) -> HuntMonsterDef? {
        let pool = catalog.monsters.filter { $0.spawnWeight > 0 }
        let total = pool.reduce(0) { $0 + $1.spawnWeight }
        guard total > 0 else { return nil }
        var roll = Int(rng.next() % UInt64(total))
        for monster in pool {
            if roll < monster.spawnWeight { return monster }
            roll -= monster.spawnWeight
        }
        return pool.last
    }

    /// Puts a new monster in front of the hunter. No-op when one is already active.
    @discardableResult
    static func spawnIfNeeded(_ state: inout HuntState, catalog: HuntCatalog,
                              rng: inout any RandomNumberGenerator) -> HuntEvent? {
        guard state.active == nil, let monster = pickMonster(catalog: catalog, rng: &rng) else { return nil }
        let isElite = Int(rng.next() % 1000) < HuntBalance.eliteChancePerMille
        let hp = isElite ? monster.hp * HuntBalance.eliteHPMultiplier : monster.hp
        state.active = ActiveHunt(monsterID: monster.id, maxHP: hp, hpRemaining: hp, isElite: isElite)
        return .spawned(monsterID: monster.id, isElite: isElite)
    }

    static func rollDrops(for monster: HuntMonsterDef, isElite: Bool,
                          rng: inout any RandomNumberGenerator) -> [String: Int] {
        let table = monster.drops.filter { $0.weight > 0 && $0.max > 0 }
        let total = table.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return [:] }
        var result: [String: Int] = [:]
        for _ in 0..<Swift.max(0, monster.dropRolls) {
            var roll = Int(rng.next() % UInt64(total))
            var picked = table[table.count - 1]
            for drop in table {
                if roll < drop.weight { picked = drop; break }
                roll -= drop.weight
            }
            let span = picked.max - picked.min + 1
            var quantity = picked.min + Int(rng.next() % UInt64(Swift.max(1, span)))
            if isElite { quantity *= HuntBalance.eliteDropMultiplier }
            if quantity > 0 { result[picked.materialID, default: 0] += quantity }
        }
        return result
    }

    /// Turns a token delta into damage with the equipped weapon. Damage left over after a kill
    /// carries into the next monster, so a large delta can slay several in one call.
    static func applyTokens(_ tokens: Int, to state: inout HuntState, catalog: HuntCatalog,
                            now: Date, rng: inout any RandomNumberGenerator) -> [HuntEvent] {
        var events: [HuntEvent] = []
        reconcile(&state, catalog: catalog)
        if let spawned = spawnIfNeeded(&state, catalog: catalog, rng: &rng) { events.append(spawned) }
        guard tokens > 0, let weapon = catalog.weapon(state.equippedWeaponID) else { return events }
        let attack = weapon.attack(atLevel: state.weaponLevel(weapon.id))

        // Weakness is judged against the monster that takes the first hit; carried-over damage
        // is applied as-is so the total never depends on how refreshes happen to be batched.
        var pending: Int
        if let active = state.active, let monster = catalog.monster(active.monsterID) {
            pending = HuntBalance.damage(tokens: tokens, attack: attack,
                                         weak: monster.weakTo.contains(weapon.damageType),
                                         tokensPerDamage: catalog.tokensPerDamage,
                                         carry: &state.damageCarry)
        } else {
            return events
        }
        state.totalDamage += pending

        var kills = 0
        while pending > 0, let active = state.active, let monster = catalog.monster(active.monsterID) {
            if pending < active.hpRemaining {
                state.active!.hpRemaining -= pending
                pending = 0
                break
            }
            pending -= active.hpRemaining
            let drops = rollDrops(for: monster, isElite: active.isElite, rng: &rng)
            for (materialID, quantity) in drops { state.materials[materialID, default: 0] += quantity }
            state.killCounts[monster.id, default: 0] += 1
            if active.isElite { state.eliteKillCounts[monster.id, default: 0] += 1 }
            let record = HuntRecord(id: UUID().uuidString, monsterID: monster.id, weaponID: weapon.id,
                                    isElite: active.isElite, date: now, drops: drops)
            state.log.insert(record, at: 0)
            if state.log.count > HuntBalance.logLimit { state.log.removeLast(state.log.count - HuntBalance.logLimit) }
            events.append(.slain(record))
            state.active = nil
            kills += 1
            if let spawned = spawnIfNeeded(&state, catalog: catalog, rng: &rng) { events.append(spawned) }
            if kills >= HuntBalance.maxKillsPerUpdate { break }
        }
        return events
    }

    static func canUpgrade(_ weaponID: String, state: HuntState, catalog: HuntCatalog) -> Bool {
        guard let weapon = catalog.weapon(weaponID),
              let cost = weapon.upgradeCost(fromLevel: state.weaponLevel(weaponID)) else { return false }
        return cost.allSatisfy { state.materialCount($0.key) >= $0.value }
    }

    @discardableResult
    static func upgrade(_ weaponID: String, state: inout HuntState, catalog: HuntCatalog) -> HuntUpgradeResult {
        guard let weapon = catalog.weapon(weaponID) else { return .unknownWeapon }
        let level = state.weaponLevel(weaponID)
        guard let cost = weapon.upgradeCost(fromLevel: level) else { return .maxLevel }
        guard cost.allSatisfy({ state.materialCount($0.key) >= $0.value }) else { return .missingMaterials }
        for (materialID, quantity) in cost where quantity > 0 {
            state.materials[materialID] = state.materialCount(materialID) - quantity
        }
        state.weaponLevels[weaponID] = level + 1
        return .upgraded(newLevel: level + 1)
    }

    @discardableResult
    static func equip(_ weaponID: String, state: inout HuntState, catalog: HuntCatalog) -> Bool {
        guard catalog.weapon(weaponID) != nil else { return false }
        state.equippedWeaponID = weaponID
        return true
    }
}
