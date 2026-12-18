import SwiftUI

/// Hunt tab — the monster in front of you, the weapon rack, materials and the field guide.
/// Artwork comes from the `hunt-assets` folder (`HuntAssets`) and is optional: without it,
/// monsters render as text and icons as system symbols. Fixed height, like the other tabs
/// (keeps the popover from resizing).
@MainActor
struct HuntView: View {
    let hunt: HuntStore
    let language: AppLanguage

    private var isKorean: Bool { language == .ko }
    private func text(_ ko: String, _ en: String) -> String { isKorean ? ko : en }
    private func name(_ names: [String: String], fallback: String) -> String {
        HuntCatalog.localized(names, lang: language.rawValue, fallback: fallback)
    }

    /// The rare individual's name: the catalog's wording when it has one.
    private var eliteLabel: String {
        if let names = hunt.catalog.eliteNames {
            return HuntCatalog.localized(names, lang: language.rawValue, fallback: "Elite")
        }
        return text("정예", "Elite")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                activeSection
                Divider()
                weaponSection
                Divider()
                materialSection
                Divider()
                guideSection
            }
            .reservesScrollerLane()
        }
        .frame(height: 520)
    }

    // MARK: Current hunt

    @ViewBuilder
    private var activeSection: some View {
        if let active = hunt.state.active, let monster = hunt.activeMonster {
            VStack(alignment: .leading, spacing: 6) {
                HuntSpriteView(monsterID: monster.id, height: 96)
                    .frame(maxWidth: .infinity)
                HStack(spacing: 6) {
                    Text(name(monster.names, fallback: monster.id))
                        .font(.title3.weight(.semibold))
                    Text(String(repeating: "★", count: max(1, min(monster.tier, 5))))
                        .font(.caption)
                        .foregroundStyle(.orange)
                    if active.isElite {
                        Text(eliteLabel)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.2))
                            .clipShape(Capsule())
                    }
                    Spacer()
                }
                ProgressView(value: Double(active.hpRemaining), total: Double(max(active.maxHP, 1)))
                    .tint(.red)
                HStack {
                    Text("HP \(TokenFormatter.compact(active.hpRemaining)) / \(TokenFormatter.compact(active.maxHP))")
                    Spacer()
                    if !monster.weakTo.isEmpty {
                        Text(text("약점", "Weak to"))
                        ForEach(monster.weakTo, id: \.self) { element in
                            elementIcon(element, size: 12)
                            Text(damageTypeName(element))
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let weapon = hunt.equippedWeapon {
                    let isWeak = monster.weakTo.contains(weapon.damageType)
                    Text(equippedLine(weapon, isWeak: isWeak))
                        .font(.caption)
                        .foregroundStyle(isWeak ? Color.green : Color.secondary)
                    Text(text("공격력 100 기준 토큰 \(TokenFormatter.grouped(hunt.catalog.tokensPerDamage))개 = 딜 1",
                              "\(TokenFormatter.grouped(hunt.catalog.tokensPerDamage)) tokens = 1 damage at 100 attack"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        } else {
            Text(text("몬스터를 찾는 중…", "Tracking a monster…"))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Weapons

    private var weaponSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text("무기", "Weapons")).font(.headline)
            ForEach(hunt.catalog.weapons) { weapon in
                weaponRow(weapon)
            }
        }
    }

    private func weaponRow(_ weapon: HuntWeaponDef) -> some View {
        let level = hunt.state.weaponLevel(weapon.id)
        let isEquipped = hunt.state.equippedWeaponID == weapon.id
        let cost = weapon.upgradeCost(fromLevel: level)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                HuntIconView(url: HuntAssets.weaponIconURL(weapon.id),
                             fallbackSystemName: "shield.lefthalf.filled", size: 18)
                Text(name(weapon.names, fallback: weapon.id))
                    .font(.callout.weight(isEquipped ? .semibold : .regular))
                elementIcon(weapon.damageType, size: 12)
                Text("Lv.\(level) · \(damageTypeName(weapon.damageType)) · \(weapon.attack(atLevel: level))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if isEquipped {
                    Text(text("장착 중", "Equipped"))
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Button(text("장착", "Equip")) { _ = hunt.equip(weapon.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Button(text("강화", "Upgrade")) { _ = hunt.upgrade(weapon.id) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!hunt.canUpgrade(weapon.id))
            }
            if let cost {
                Text(upgradeCostLine(cost))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text(text("최대 레벨", "Max level"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func costText(_ cost: [String: Int]) -> String {
        var parts: [String] = []
        for id in cost.keys.sorted() {
            let quantity: Int = cost[id] ?? 0
            var label: String = id
            if let material = hunt.catalog.material(id) {
                label = name(material.names, fallback: id)
            }
            let owned: Int = hunt.state.materialCount(id)
            parts.append("\(label) \(owned)/\(quantity)")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Materials

    private var materialSection: some View {
        let owned = hunt.catalog.materials.filter { hunt.state.materialCount($0.id) > 0 }
        return VStack(alignment: .leading, spacing: 4) {
            Text(text("재료", "Materials")).font(.headline)
            if owned.isEmpty {
                Text(text("아직 재료가 없습니다. 몬스터를 토벌하면 얻습니다.",
                          "No materials yet. Slay a monster to get some."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(owned) { material in
                    HStack {
                        Text(name(material.names, fallback: material.id)).font(.caption)
                        Spacer()
                        Text("×\(hunt.state.materialCount(material.id))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: Field guide

    private var guideSection: some View {
        let discovered = hunt.state.discoveredMonsterIDs
        return VStack(alignment: .leading, spacing: 4) {
            Text(guideTitle(discoveredCount: discovered.count))
                .font(.headline)
            ForEach(hunt.catalog.monsters) { monster in
                HStack {
                    if discovered.contains(monster.id) {
                        Text(name(monster.names, fallback: monster.id)).font(.caption)
                    } else {
                        Text("???").font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Text(killLine(monster.id))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // Each label is assembled in its own function, one typed step at a time. Long `+` chains
    // inside a view builder make the type checker give up ("unable to type-check in reasonable time").

    private func equippedLine(_ weapon: HuntWeaponDef, isWeak: Bool) -> String {
        let equipped: String = text("장착", "Equipped")
        let attack: String = text("공격력", "Attack")
        let weaponName: String = name(weapon.names, fallback: weapon.id)
        var line: String = "\(equipped): \(weaponName) · \(attack) \(hunt.equippedAttack)"
        if isWeak {
            let bonus: String = text("약점 적중 ×1.25", "weakness ×1.25")
            line += " · \(bonus)"
        }
        return line
    }

    private func upgradeCostLine(_ cost: [String: Int]) -> String {
        let label: String = text("강화 재료", "Upgrade cost")
        let list: String = costText(cost)
        return "\(label): \(list)"
    }

    private func guideTitle(discoveredCount: Int) -> String {
        let title: String = text("몬스터 도감", "Field guide")
        let total: Int = hunt.catalog.monsters.count
        return "\(title) \(discoveredCount)/\(total)"
    }

    private func killLine(_ monsterID: String) -> String {
        let slain: String = text("토벌", "Slain")
        let kills: Int = hunt.state.kills(monsterID)
        var line: String = "\(slain) \(kills)"
        let elite: Int = hunt.state.eliteKillCounts[monsterID] ?? 0
        if elite > 0 {
            line += " · \(eliteLabel) \(elite)"
        }
        return line
    }

    private func damageTypeName(_ type: DamageType) -> String {
        switch type {
        case .water: return text("물", "Water")
        case .ice: return text("얼음", "Ice")
        case .fire: return text("불", "Fire")
        case .dragon: return text("용", "Dragon")
        case .thunder: return text("번개", "Thunder")
        }
    }

    /// The element's icon from `hunt-assets/elements`, or a system symbol standing in for it.
    private func elementIcon(_ type: DamageType, size: CGFloat) -> some View {
        let symbol: String
        switch type {
        case .water: symbol = "drop.fill"
        case .ice: symbol = "snowflake"
        case .fire: symbol = "flame.fill"
        case .dragon: symbol = "sparkles"
        case .thunder: symbol = "bolt.fill"
        }
        return HuntIconView(url: HuntAssets.elementIconURL(type), fallbackSystemName: symbol, size: size)
    }
}
