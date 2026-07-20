# 01 — Architecture

**Project:** MHVerticalSlice · UE5.6 · C++

---

## 1. Module Layout

Two runtime modules. The split exists for three concrete reasons, not for tidiness:

1. **Compile times.** Data schema changes are frequent in Weeks 5–10 and touch nearly every file. Isolating them in a leaf module means a schema edit rebuilds `MHCore` and links, rather than recompiling every actor, component, and AI task.
2. **Enforced dependency direction.** The compiler, not your discipline, prevents a `FMHAttackData` struct from referencing `AMHPlayerCharacter`. Once a data struct knows about an actor, your data layer is gone and you will not get it back.
3. **Post-MVP extraction.** When you add a second weapon class or a tools module, `MHCore` is the shared foundation that already exists.

```
┌────────────────────────────────────────────┐
│                  MHGame                    │
│  (Primary Game Module)                     │
│                                            │
│  Actors · Pawns · Components · Subsystems  │
│  AI (BT tasks, services, decorators, EQS)  │
│  Widgets · GameMode · PlayerController     │
└────────────────────┬───────────────────────┘
                     │ depends on
                     ▼
┌────────────────────────────────────────────┐
│                  MHCore                    │
│  (Runtime Library Module)                  │
│                                            │
│  Enums · Structs · Interfaces              │
│  Data Assets · Data Table row types        │
│  Gameplay Tag natives · Pure static utils  │
│                                            │
│  Depends ONLY on: Core, CoreUObject,       │
│  Engine, GameplayTags                      │
└────────────────────────────────────────────┘
```

### 1.1 The Dependency Rule

> **`MHGame` may include from `MHCore`. `MHCore` may never include from `MHGame`. There is no third option, no "just this once," and no forward-declaration workaround.**

If `MHCore` needs to talk to gameplay, it does so through an interface *declared in `MHCore`* and *implemented in `MHGame`*. That is what the four interfaces in Section 4 are for.

### 1.2 What Goes Where — Adjudication Table

When unsure, consult this rather than guessing:

| Thing | Module | Reason |
|---|---|---|
| `FMHAttackData` | MHCore | Pure data |
| `EMHMonsterPhase` | MHCore | Pure data |
| `UMHMovesetDataAsset` | MHCore | Data asset definition |
| `IMHDamageable` | MHCore | Contract, no implementation |
| `UMHCombatComponent` | MHGame | Behavior, ticks, spawns |
| `AMHMonsterBase` | MHGame | Actor |
| `UMHHuntSubsystem` | MHGame | Owns live gameplay state |
| `FMHMonsterRuntimeState` | MHCore | Pure data — even though the subsystem owning it lives in MHGame |
| `UMHSaveGame` | MHCore | Serialization schema; must not depend on actors |
| `UMHDamageCalculator` (static) | MHCore | Pure function of data in → number out |
| BT tasks / services | MHGame | Behavior |
| `UMHHUDWidget` | MHGame | Behavior |

The `FMHMonsterRuntimeState` / `UMHHuntSubsystem` row is the instructive one: **the data lives in Core, the owner lives in Game.** That is the pattern for everything stateful.

### 1.3 Build Files

`Source/MHCore/MHCore.Build.cs`:

```csharp
using UnrealBuildTool;

public class MHCore : ModuleRules
{
    public MHCore(ReadOnlyTargetRules Target) : base(Target)
    {
        PCHUsage = ModuleRules.PCHUsageMode.UseExplicitOrSharedPCHs;

        PublicDependencyModuleNames.AddRange(new string[]
        {
            "Core",
            "CoreUObject",
            "Engine",
            "GameplayTags"
        });

        // MHCore adds nothing here. If you are about to add
        // something here, stop and re-read Docs/01 Section 1.1.
        PrivateDependencyModuleNames.AddRange(new string[] { });
    }
}
```

`Source/MHGame/MHGame.Build.cs`:

```csharp
using UnrealBuildTool;

public class MHGame : ModuleRules
{
    public MHGame(ReadOnlyTargetRules Target) : base(Target)
    {
        PCHUsage = ModuleRules.PCHUsageMode.UseExplicitOrSharedPCHs;

        PublicDependencyModuleNames.AddRange(new string[]
        {
            "Core",
            "CoreUObject",
            "Engine",
            "InputCore",
            "EnhancedInput",
            "GameplayTags",
            "AIModule",
            "NavigationSystem",
            "GameplayTasks",
            "UMG",
            "Niagara",
            "MHCore"
        });

        PrivateDependencyModuleNames.AddRange(new string[]
        {
            "Slate",
            "SlateCore"
        });
    }
}
```

`MHVerticalSlice.uproject` module block — **order matters**, `MHCore` must load first:

```json
"Modules": [
    { "Name": "MHCore", "Type": "Runtime", "LoadingPhase": "PreDefault" },
    { "Name": "MHGame", "Type": "Runtime", "LoadingPhase": "Default" }
],
```

---

## 2. Class Hierarchy

```mermaid
classDiagram
    APawn <|-- ACharacter
    ACharacter <|-- AMHCharacterBase
    AMHCharacterBase <|-- AMHPlayerCharacter
    AMHCharacterBase <|-- AMHMonsterBase

    AController <|-- APlayerController
    AController <|-- AAIController
    APlayerController <|-- AMHPlayerController
    AAIController <|-- AMHMonsterController

    AGameModeBase <|-- AMHGameMode
    AGameStateBase <|-- AMHGameState
    APlayerState <|-- AMHPlayerState

    AActor <|-- AMHWeapon
    AActor <|-- AMHZoneTransitionVolume
    AActor <|-- AMHRegionSpawnPoint
    AActor <|-- AMHInteractableBase
    AMHInteractableBase <|-- AMHQuestBoard
    AMHInteractableBase <|-- AMHCraftingBench
    AMHInteractableBase <|-- AMHEquipmentBox
    AMHInteractableBase <|-- AMHGatheringNode
    AMHInteractableBase <|-- AMHTrap

    class AMHCharacterBase {
        +UMHHealthComponent* Health
        +UMHCombatComponent* Combat
        #TakeMHDamage(FMHDamageEvent)
    }
    class AMHPlayerCharacter {
        +UMHStaminaComponent* Stamina
        +UMHInventoryComponent* Inventory
        +UMHEquipmentComponent* Equipment
        +USpringArmComponent* SpringArm
        +UCameraComponent* Camera
    }
    class AMHMonsterBase {
        +UMHMonsterPartComponent* Parts
        +UMHMonsterStateComponent* MonsterState
        +CaptureRuntimeState() FMHMonsterRuntimeState
        +ApplyRuntimeState(FMHMonsterRuntimeState)
    }
```

### 2.1 Why `AMHCharacterBase` Exists

It holds only what player and monster genuinely share: a health component, a combat component (both deal damage via the same pipeline), and the damage-receipt entry point. Everything else is composed.

**The temptation to resist:** putting stamina on the base because "monsters have stamina too." Monster fatigue is a *phase mechanic driven by a timer and damage accumulation*, not a resource spent per action. It is a different system that happens to share a noun. Keep them separate.

---

## 3. Component Catalogue

All components live in `MHGame`. Each owns exactly one concern and broadcasts rather than reaching across.

| Component | Owner | Responsibility | Owns | Broadcasts |
|---|---|---|---|---|
| `UMHHealthComponent` | Both | Current/max HP, death state, damage application | HP, bIsDead | `OnDamageTaken`, `OnDeath`, `OnHealthChanged` |
| `UMHCombatComponent` | Both | Attack state machine, combo buffer, hitbox traces, hit dedup | CurrentAttackTag, PendingAttackTag, AlreadyHitActors | `OnAttackStarted`, `OnHitConfirmed`, `OnComboWindowOpen` |
| `UMHStaminaComponent` | Player | Stamina pool, drain, regen delay, exhaustion | Current/Max stamina, regen timer | `OnStaminaChanged`, `OnExhausted` |
| `UMHInventoryComponent` | Player | Item stacks, pouch subset, add/remove/consume | TMap<FGameplayTag,int32> | `OnItemAcquired`, `OnItemConsumed`, `OnInventoryChanged` |
| `UMHEquipmentComponent` | Player | Equipped weapon/armor tags, derived stats, sharpness | Equipped tags, sharpness state | `OnEquipmentChanged`, `OnSharpnessChanged` |
| `UMHMonsterPartComponent` | Monster | Per-part damage accumulation, hitzone lookup by bone, break detection | TArray<FMHMonsterPartState> | `OnPartDamaged`, `OnPartBroken` |
| `UMHMonsterStateComponent` | Monster | Phase, rage meter, fatigue meter, limping, sleeping, trapped, tranq count | Runtime state mirror | `OnPhaseChanged`, `OnEnraged`, `OnFatigued`, `OnCaptureReady` |
| `UMHInteractionComponent` | Player | Detects `IMHInteractable` in front, drives prompt | Focused actor | `OnFocusChanged` |

### 3.1 The Component Communication Rule

> **Components broadcast. They do not call each other. The owning actor, or a subsystem, wires listeners.**

`UMHCombatComponent` must never call `Inventory->RemoveItem()`. It broadcasts `OnHitConfirmed`; whoever cares subscribes. This is what keeps the components extractable when a second weapon class or second monster arrives.

---

## 4. Interfaces

All declared in `MHCore`. All are `UINTERFACE(MinimalAPI, BlueprintType)` with a matching `I`-prefixed C++ interface.

```cpp
// IMHDamageable — anything that can receive the damage pipeline.
// Implemented by: AMHCharacterBase, AMHMonsterPartComponent proxies.
class IMHDamageable
{
    virtual float ApplyMHDamage(const FMHDamageEvent& Event) = 0;
    virtual float GetHitzoneMultiplier(FName BoneName, EMHDamageType Type) const = 0;
    virtual bool IsDamageable() const = 0;
};

// IMHInteractable — anything the player can press a button on.
// Implemented by: AMHQuestBoard, AMHCraftingBench, AMHEquipmentBox,
//                 AMHGatheringNode, AMHZoneTransitionVolume, corpses.
class IMHInteractable
{
    virtual void Interact(AMHPlayerCharacter* Instigator) = 0;
    virtual FText GetInteractionPrompt() const = 0;
    virtual bool CanInteract(const AMHPlayerCharacter* Instigator) const = 0;
};

// IMHCarvable — anything that yields a weighted drop roll on interaction.
// Deliberately separate from IMHInteractable: a carvable corpse is both,
// but a gathering node is carvable-without-being-a-corpse and a quest
// board is interactable-without-yielding-loot. Keeping them split means
// the drop-roll code has exactly one entry point.
class IMHCarvable
{
    virtual FGameplayTag GetDropTableTag() const = 0;
    virtual int32 GetRemainingCarves() const = 0;
    virtual void ConsumeCarve() = 0;
};

// IMHRegionAware — anything that must save/restore across region unload.
// Implemented by: AMHMonsterBase, AMHTrap, AMHGatheringNode.
class IMHRegionAware
{
    virtual void OnRegionUnloading(UMHHuntSubsystem* Hunt) = 0;
    virtual void OnRegionLoaded(UMHHuntSubsystem* Hunt) = 0;
    virtual FGameplayTag GetPersistenceKey() const = 0;
};
```

### 4.1 Note on `IMHRegionAware`

This interface is the mechanism that solves the project's single riskiest problem. Any actor that implements it is guaranteed a save/restore callback at transition time, driven by `URegionSubsystem` iterating implementers before unload and after load. If you find yourself writing bespoke persistence for a specific actor in Week 5, you have violated this and should stop.

---

## 5. Subsystems

| Subsystem | Base | Lifetime | Owns |
|---|---|---|---|
| `UMHHuntSubsystem` | `UGameInstanceSubsystem` | Application | `FMHMonsterRuntimeState`, active quest handle, offsite patrol timer, hunt timer, faint count |
| `URegionSubsystem` | `UGameInstanceSubsystem` | Application | Current region tag, region graph, transition orchestration, streaming requests |
| `UMHQuestSubsystem` | `UGameInstanceSubsystem` | Application | Quest state machine, objective evaluation, reward rolling |
| `UMHSaveSubsystem` | `UGameInstanceSubsystem` | Application | Save/load, version migration, slot management |
| `UMHDataSubsystem` | `UGameInstanceSubsystem` | Application | Cached Data Table lookups by Gameplay Tag |

### 5.1 Why All Five Are GameInstance, Not World

**Because `UWorldSubsystem` instances are destroyed on level travel.** Loading a streaming sublevel does not destroy the world — but the village-to-hunting-map transition does, and you will not remember the distinction at 11pm in Week 5. Uniformity here removes an entire class of bug.

The cost is that you must explicitly clear hunt state when a quest ends rather than relying on world teardown. That is a feature: it makes the lifetime visible.

---

## 6. Event Flow

```mermaid
flowchart TD
    Combat[UMHCombatComponent] -->|OnHitConfirmed| Parts[UMHMonsterPartComponent]
    Parts -->|OnPartDamaged| MState[UMHMonsterStateComponent]
    Parts -->|OnPartBroken| Hunt[UMHHuntSubsystem]
    MState -->|OnPhaseChanged| AI[AMHMonsterController]
    MState -->|OnCaptureReady| Hunt
    Health[UMHHealthComponent] -->|OnDeath| Hunt
    Hunt -->|OnObjectiveComplete| Quest[UMHQuestSubsystem]
    Quest -->|OnQuestStateChanged| HUD
    Region[URegionSubsystem] -->|OnRegionChanged| Hunt
    Region -->|OnRegionChanged| HUD
    Inventory[UMHInventoryComponent] -->|OnInventoryChanged| HUD
    Quest -->|OnQuestTurnedIn| Save[UMHSaveSubsystem]
```

### 6.1 The UI Rule

> **UI listens. UI never polls. Gameplay broadcasts. Gameplay never calls UI.**

No widget may hold a pointer to a component and read it on `NativeTick`. Every widget binds to a delegate in `NativeConstruct` and unbinds in `NativeDestruct`. The one permitted exception is smoothly-interpolating bars (health, stamina) which may tick to lerp toward a value they received via delegate — they still never *read* the source.

---

## 7. Data Asset vs. Data Table

| Use | Choice | Why |
|---|---|---|
| Weapon movesets | `UMHMovesetDataAsset` | References montages; wants per-asset editing, not a grid |
| Attack definitions | Rows inside the moveset asset | Belongs to its moveset |
| Items, materials, recipes | Data Table | Genuinely tabular, mass-editable in a spreadsheet |
| Drop tables | Data Table | Tabular, tuned in bulk |
| Monster definition | `UMHMonsterDataAsset` | References BT, mesh, montages, part definitions |
| Region definition | `UMHRegionDataAsset` | References level, spawn points, adjacency weights |
| Quests | Data Table | Tabular, will grow to a list post-MVP |

Everything is keyed by `FGameplayTag`, never by `FName` row name. Row names break on rename; tags do not.

---

## 8. Folder Structure

```
MHVerticalSlice/
├── Config/
│   ├── DefaultEngine.ini
│   ├── DefaultInput.ini
│   └── DefaultGameplayTags.ini
├── Content/
│   ├── MH/
│   │   ├── Characters/{Player,Monster}/
│   │   ├── Weapons/GreatSword/
│   │   ├── Armor/SetA/
│   │   ├── AI/{BT,BB,EQS}/
│   │   ├── Data/{Items,Weapons,Armor,Drops,Recipes,Quests,Regions}/
│   │   ├── Levels/
│   │   │   ├── L_Persistent
│   │   │   ├── L_Village
│   │   │   └── Regions/{L_BaseCamp,L_Forest,L_River,L_Cliffside,L_Nest}
│   │   ├── UI/{HUD,Menus,Common}/
│   │   ├── VFX/
│   │   └── Audio/
│   └── Developer/          # scratch, never referenced by shipping content
├── Docs/
├── Source/
│   ├── MHCore/
│   │   ├── Public/{Types,Interfaces,Data,Save}/
│   │   └── Private/
│   ├── MHGame/
│   │   ├── Public/{Characters,Components,AI,Subsystems,World,UI,Weapons,Interactables}/
│   │   └── Private/  (mirrors Public)
│   └── MHVerticalSlice.Target.cs
└── .gitignore / .gitattributes
```

---

## 9. Known Architectural Risks

Reviewed at every weekly milestone.

| Risk | Severity | Mitigation | Review Week |
|---|---|---|---|
| Monster state desync across region unload | **Critical** | `IMHRegionAware` + single-owner rule; build a debug overlay showing subsystem state vs. actor state in Week 5 | 4, 5, 6 |
| Navmesh unreliable in streamed sublevels | High | Static generation, per-sublevel bounds volumes, build-and-verify checklist | 4 |
| Combat data model too rigid for a second weapon | Medium | Paper-test with a second moveset in Week 3 stretch goal; do not implement | 3 |
| Component coupling creeping in under deadline | Medium | Grep for cross-component direct calls at each milestone review | 6, 8 |
| GAS omission proves wrong at scale | Low (for MVP) | Accepted. Revisit only at 3+ weapon classes post-MVP | Post-MVP |

---

## 10. Decisions Recorded

Written down so they are not silently re-litigated in Week 6.

1. **No Gameplay Ability System.** One weapon class, single-player, solo dev. GAS costs a setup week plus a permanent debugging tax and pays back only at 5+ weapon classes with shared cooldown/cost/effect logic. Components + tags + data-driven attacks is the correct trade here. *Revisit post-MVP, not during.*
2. **Behavior Trees, not State Tree.** State Tree is the better long-term answer and Epic's clear direction. BT has a decade of community troubleshooting behind it, which is worth more to a solo dev at 11pm than architectural elegance.
3. **World Partition disabled.** Classic zone-based streaming is the requested design, not a limitation to work around.
4. **All subsystems are GameInstance-scoped.** See 5.1.
5. **Gameplay Tags as universal identity.** Not `FName`, not enums, not string IDs.
6. **Two modules, not one, and not five.** One loses the data/gameplay boundary; five is ceremony for a solo project.
