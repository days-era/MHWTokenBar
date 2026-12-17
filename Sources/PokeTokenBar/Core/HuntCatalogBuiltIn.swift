import Foundation

// The built-in hunt catalog: original placeholder content (10 monsters, 14 weapons, 20 materials)
// generated from the small tables below. It exists so the game runs out of the box and to show
// the data shape — drop a `hunt-catalog.json` with the same shape into the state directory to
// replace all of it (see `HuntStore.loadCatalog`).

extension HuntCatalog {
    private struct MonsterSeed: Sendable {
        let id: String, ko: String, en: String, tier: Int
        let weakTo: [DamageType]
    }

    private struct WeaponSeed: Sendable {
        let id: String, ko: String, en: String
        let type: DamageType
    }

    // Two monsters per tier, tier 1 first.
    private static let monsterSeeds: [MonsterSeed] = [
        MonsterSeed(id: "mosshorn", ko: "이끼뿔", en: "Mosshorn", tier: 1, weakTo: [.slash]),
        MonsterSeed(id: "pebbleback", ko: "조약등", en: "Pebbleback", tier: 1, weakTo: [.blunt]),
        MonsterSeed(id: "reedstalker", ko: "갈대추적자", en: "Reedstalker", tier: 2, weakTo: [.shot]),
        MonsterSeed(id: "emberjaw", ko: "불씨턱", en: "Emberjaw", tier: 2, weakTo: [.pierce]),
        MonsterSeed(id: "frostmane", ko: "서리갈기", en: "Frostmane", tier: 3, weakTo: [.blunt, .slash]),
        MonsterSeed(id: "duneglider", ko: "모래활공수", en: "Duneglider", tier: 3, weakTo: [.shot]),
        MonsterSeed(id: "thundercrest", ko: "천둥볏", en: "Thundercrest", tier: 4, weakTo: [.pierce]),
        MonsterSeed(id: "ironhide", ko: "무쇠가죽", en: "Ironhide", tier: 4, weakTo: [.blunt]),
        MonsterSeed(id: "abyssfin", ko: "심연지느러미", en: "Abyssfin", tier: 5, weakTo: [.slash]),
        MonsterSeed(id: "starcoil", ko: "별똬리", en: "Starcoil", tier: 5, weakTo: [.shot, .pierce]),
    ]

    private static let weaponSeeds: [WeaponSeed] = [
        WeaponSeed(id: "greatblade", ko: "대도", en: "Greatblade", type: .slash),
        WeaponSeed(id: "saber", ko: "장도", en: "Saber", type: .slash),
        WeaponSeed(id: "sword_buckler", ko: "검과 버클러", en: "Sword & Buckler", type: .slash),
        WeaponSeed(id: "twin_daggers", ko: "쌍단검", en: "Twin Daggers", type: .slash),
        WeaponSeed(id: "war_maul", ko: "전투망치", en: "War Maul", type: .blunt),
        WeaponSeed(id: "drum_club", ko: "북곤봉", en: "Drum Club", type: .blunt),
        WeaponSeed(id: "flail", ko: "쇠도리깨", en: "Flail", type: .blunt),
        WeaponSeed(id: "pike", ko: "장창", en: "Pike", type: .pierce),
        WeaponSeed(id: "halberd", ko: "미늘창", en: "Halberd", type: .pierce),
        WeaponSeed(id: "glaive", ko: "언월도", en: "Glaive", type: .pierce),
        WeaponSeed(id: "battle_axe", ko: "전투도끼", en: "Battle Axe", type: .slash),
        WeaponSeed(id: "crossbow", ko: "석궁", en: "Crossbow", type: .shot),
        WeaponSeed(id: "hand_cannon", ko: "수포", en: "Hand Cannon", type: .shot),
        WeaponSeed(id: "longbow", ko: "장궁", en: "Longbow", type: .shot),
    ]

    /// 10,000 tokens are one point of damage at 100 attack, so a day of 100M tokens deals about
    /// 10,000 damage with a level-1 weapon.
    private static let tokensPerDamage = 10_000
    /// Tier (1…5) → hit points and relative spawn chance. At the pace above tier 1 falls in
    /// about an hour and tier 5 takes a few days.
    private static let hpByTier = [1: 500, 2: 1_500, 3: 4_000, 4: 10_000, 5: 25_000]
    private static let spawnWeightByTier = [1: 40, 2: 30, 3: 18, 4: 9, 5: 3]

    /// Attack at level 1…6. Upgrading from level L costs materials of a tier-L monster.
    private static let attackByLevel = [100, 120, 145, 175, 210, 250]

    private static func commonID(_ monsterID: String) -> String { "\(monsterID)_hide" }
    private static func rareID(_ monsterID: String) -> String { "\(monsterID)_core" }

    static let builtIn: HuntCatalog = {
        var materials: [HuntMaterialDef] = []
        var monsters: [HuntMonsterDef] = []
        for seed in monsterSeeds {
            materials.append(HuntMaterialDef(
                id: commonID(seed.id),
                names: ["ko": "\(seed.ko)의 가죽", "en": "\(seed.en) Hide"], tier: seed.tier))
            materials.append(HuntMaterialDef(
                id: rareID(seed.id),
                names: ["ko": "\(seed.ko)의 핵", "en": "\(seed.en) Core"], tier: seed.tier))
            monsters.append(HuntMonsterDef(
                id: seed.id, names: ["ko": seed.ko, "en": seed.en], tier: seed.tier,
                hp: hpByTier[seed.tier] ?? 500,
                spawnWeight: spawnWeightByTier[seed.tier] ?? 1,
                weakTo: seed.weakTo,
                drops: [
                    HuntDrop(materialID: commonID(seed.id), weight: 85, min: 1, max: 3),
                    HuntDrop(materialID: rareID(seed.id), weight: 15, min: 1, max: 1),
                ],
                dropRolls: 2))
        }

        var weapons: [HuntWeaponDef] = []
        for (index, seed) in weaponSeeds.enumerated() {
            var costs: [[String: Int]] = []
            for level in 1..<attackByLevel.count {
                // Alternate between the two monsters of the tier so weapons want different hunts.
                let tierMonsters = monsterSeeds.filter { $0.tier == level }
                guard !tierMonsters.isEmpty else { costs.append([:]); continue }
                let source = tierMonsters[index % tierMonsters.count]
                var cost = [commonID(source.id): 2 + level * 2]
                if level >= 3 { cost[rareID(source.id)] = level - 2 }
                costs.append(cost)
            }
            weapons.append(HuntWeaponDef(
                id: seed.id, names: ["ko": seed.ko, "en": seed.en], damageType: seed.type,
                attackByLevel: attackByLevel, upgradeCosts: costs))
        }
        return HuntCatalog(monsters: monsters, weapons: weapons, materials: materials,
                           tokensPerDamage: tokensPerDamage)
    }()
}
