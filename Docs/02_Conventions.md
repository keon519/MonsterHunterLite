# 02 — Conventions

**Project:** MHVerticalSlice · UE5.6 · C++

The point of this document is that future-you, in Week 7, at midnight, does not have to make a decision. Look it up, follow it, move on.

---

## 1. C++ Naming

### 1.1 Prefixes

Unreal mandates the first character; `MH` is the project prefix that follows it.

| Prefix | Applies To | Example |
|---|---|---|
| `AMH` | Actors | `AMHPlayerCharacter` |
| `UMH` | UObjects, components, subsystems, widgets, data assets | `UMHCombatComponent` |
| `FMH` | Structs, non-UObject classes | `FMHAttackData` |
| `EMH` | Enums | `EMHMonsterPhase` |
| `IMH` | Interfaces (C++ side) | `IMHDamageable` |
| `UMH` | Interfaces (UINTERFACE side) | `UMHDamageable` |
| `TMH` | Templates | `TMHWeightedPicker` |
| `bIs` / `bHas` / `bCan` | Booleans | `bIsEnraged`, `bCanInteract` |

Third-party or engine-derived helper types get no `MH`. If it is yours, it gets `MH`. No exceptions — a grep for `MH` should return exactly your code.

### 1.2 Enums

Always `enum class`, always `uint8`, always with a `None = 0` entry, always `UENUM(BlueprintType)`.

```cpp
UENUM(BlueprintType)
enum class EMHMonsterPhase : uint8
{
    None      = 0 UMETA(DisplayName = "None"),
    Phase1    = 1 UMETA(DisplayName = "Phase 1 - Healthy"),
    Phase2    = 2 UMETA(DisplayName = "Phase 2 - Wounded"),
    Phase3    = 3 UMETA(DisplayName = "Phase 3 - Critical")
};
```

Explicit numeric values, because these get serialized into save games.

### 1.3 Members and Functions

- Member variables: `PascalCase`, no `m_`, no Hungarian.
- Functions: `PascalCase`, verb-first — `ApplyDamage`, `TryConsumeItem`, `GetHitzoneMultiplier`.
- Functions that can fail return `bool` and are prefixed `Try`.
- Getters are `Get*` and `const`. Anything not modifying state is `const`, always.
- Delegates: `FOn<Noun><Verb-past-tense>` → `FOnPartBroken`, `FOnQuestStateChanged`.
- Delegate instances on a class: `On<Noun><Verb>` → `OnPartBroken`.

### 1.4 UPROPERTY Categories

Every `UPROPERTY` gets a `Category` matching its system: `Category = "MH|Combat"`, `Category = "MH|Monster|Phase"`. Pipe-delimited, always starting with `MH`. This keeps the details panel navigable once a component has thirty properties.

### 1.5 File Layout

One primary type per file. Filename matches the type without the prefix's leading letter conflict — i.e. `MHCombatComponent.h`, not `UMHCombatComponent.h`. Header in `Public/<Subsystem>/`, implementation mirrored in `Private/<Subsystem>/`.

Include order in every `.cpp`:
1. Own header
2. Engine headers
3. Project headers
4. `#include "<Type>.generated.h"` last in headers, always

---

## 2. Content Naming

| Asset Type | Prefix | Example |
|---|---|---|
| Level (persistent) | `L_` | `L_Persistent` |
| Level (streaming region) | `L_` | `L_Forest` |
| Blueprint | `BP_` | `BP_PlayerCharacter` |
| Widget Blueprint | `WBP_` | `WBP_HuntHUD` |
| Anim Blueprint | `ABP_` | `ABP_Monster` |
| Anim Montage | `AM_` | `AM_GS_Attack_Charge2` |
| Anim Sequence | `A_` | `A_Monster_Roar` |
| Blend Space | `BS_` | `BS_PlayerLocomotion` |
| Behavior Tree | `BT_` | `BT_Monster` |
| Blackboard | `BB_` | `BB_Monster` |
| EQS Query | `EQS_` | `EQS_FindAttackPosition` |
| Data Table | `DT_` | `DT_Items` |
| Data Asset | `DA_` | `DA_Moveset_GreatSword` |
| Static Mesh | `SM_` | `SM_GreatSword_T1` |
| Skeletal Mesh | `SK_` | `SK_Monster` |
| Material | `M_` | `M_MonsterBody` |
| Material Instance | `MI_` | `MI_MonsterBody_Enraged` |
| Texture | `T_` | `T_Monster_BC` |
| Niagara System | `NS_` | `NS_HitImpact_Flesh` |
| Sound Cue | `SC_` | `SC_MonsterRoar` |
| Input Action | `IA_` | `IA_Attack_Light` |
| Input Mapping Context | `IMC_` | `IMC_Hunt` |
| Curve | `C_` | `C_AggroDecay` |
| Enum (BP) | `E_` | — prefer C++ enums |

Suffix conventions for textures: `_BC` base colour, `_N` normal, `_ORM` packed, `_M` mask.

**Descending specificity in names:** `AM_GS_Attack_Charge2`, not `AM_Charge2_Attack_GS`. Assets sort into useful groups in the content browser.

---

## 3. Gameplay Tag Taxonomy

Tags are the universal identity system. Everything — items, attacks, states, regions, monsters, quests — is addressed by tag.

**Hard rules:**
- **No spaces.** `Attack.GreatSword.Charged.Level2`, never `Attack.Great Sword...`. Spaces are technically legal, warn in Epic's validation, and make console commands and `.ini` editing miserable.
- No abbreviations except established weapon-class shorthand (`GreatSword` is fine, `GS` is not — reserve `GS` for asset filenames only).
- Maximum four levels deep. Five means your taxonomy is wrong.
- Root categories are fixed at the list below. Adding a root requires a scope-doc entry.
- Declare all tags in `Config/DefaultGameplayTags.ini`. Native-declare the hot ones in C++ via `UE_DEFINE_GAMEPLAY_TAG` for compile-time safety.

### 3.1 Root Categories

`State` · `Attack` · `Monster` · `Region` · `Item` · `Weapon` · `Armor` · `Material` · `Quest` · `Drop` · `Damage` · `Event` · `UI`

### 3.2 Full MVP Tag List

**State** — transient actor conditions, mutually exclusive within a subtree.
```
State.Player.Idle
State.Player.Moving
State.Player.Sprinting
State.Player.Attacking
State.Player.Dodging
State.Player.Dodging.Invulnerable
State.Player.UsingItem
State.Player.Sharpening
State.Player.Staggered
State.Player.Fainted
State.Player.Exhausted
State.Player.Carving

State.Monster.Idle
State.Monster.Patrolling
State.Monster.Investigating
State.Monster.Combat
State.Monster.Attacking
State.Monster.Staggered
State.Monster.Roaring
State.Monster.Limping
State.Monster.Fleeing
State.Monster.Sleeping
State.Monster.Trapped
State.Monster.Dead
State.Monster.Captured
```

**Attack** — one tag per attack, keyed into the moveset data asset.
```
Attack.GreatSword.Light.1
Attack.GreatSword.Light.2
Attack.GreatSword.Light.3
Attack.GreatSword.Charged.Level1
Attack.GreatSword.Charged.Level2
Attack.GreatSword.Charged.Level3
Attack.GreatSword.Rising
Attack.GreatSword.Overhead

Attack.Monster.Bite
Attack.Monster.Charge
Attack.Monster.TailSwipe
Attack.Monster.Roar
Attack.Monster.Slam
Attack.Monster.Lunge
```

**Monster** — identity, phase, parts.
```
Monster.Identity.Primary

Monster.Phase.One
Monster.Phase.Two
Monster.Phase.Three
Monster.Phase.Rage
Monster.Phase.Fatigue

Monster.Part.Head
Monster.Part.Body
Monster.Part.Tail
Monster.Part.Wing
Monster.Part.Leg
```

**Region** — one per region plus the village.
```
Region.Village
Region.BaseCamp
Region.Forest
Region.River
Region.Cliffside
Region.Nest
```

**Item** — everything carryable.
```
Item.Consumable.Potion
Item.Consumable.MegaPotion
Item.Consumable.Ration
Item.Consumable.Whetstone
Item.Consumable.TrapTool
Item.Consumable.TranqBomb
Item.Tool.Pickaxe
```

**Weapon / Armor**
```
Weapon.GreatSword.Tier1
Weapon.GreatSword.Tier2
Weapon.GreatSword.Tier3

Armor.SetA.Head
Armor.SetA.Chest
Armor.SetA.Arms
Armor.SetA.Waist
Armor.SetA.Legs
```

**Material** — the eight MVP materials.
```
Material.Monster.Scale
Material.Monster.Shell
Material.Monster.Claw
Material.Monster.Tail
Material.Monster.Plate
Material.Monster.Fang
Material.Gathered.Herb
Material.Gathered.Ore
```

**Quest**
```
Quest.Hunt.Primary
Quest.Objective.Slay
Quest.Objective.Capture
Quest.State.Available
Quest.State.Accepted
Quest.State.Departed
Quest.State.Active
Quest.State.ObjectiveComplete
Quest.State.ReturnedToCamp
Quest.State.TurnedIn
Quest.State.Failed
Quest.State.Abandoned
```

**Drop** — drop table keys. The composite pattern `Drop.<Method>.<Source>` is what lets one weighted-roll function serve all four sources.
```
Drop.Carve.Primary
Drop.Capture.Primary
Drop.Break.Primary.Head
Drop.Break.Primary.Tail
Drop.Break.Primary.Wing
Drop.QuestReward.Primary
Drop.Gather.Herb
Drop.Gather.Ore
```

**Damage**
```
Damage.Type.Sever
Damage.Type.Blunt
Damage.Type.Shot
Damage.Element.None
Damage.Element.Fire
```

**Event** — for tag-based event routing where delegates are overkill.
```
Event.Hunt.Started
Event.Hunt.MonsterSlain
Event.Hunt.MonsterCaptured
Event.Hunt.PlayerFainted
Event.Hunt.Failed
Event.Region.TransitionStarted
Event.Region.TransitionComplete
```

**UI**
```
UI.Layer.HUD
UI.Layer.Menu
UI.Layer.Modal
UI.Layer.Loading
```

### 3.3 Native Tag Declaration

Hot-path tags get native declarations so typos are compile errors rather than silent no-ops.

`MHCore/Public/Types/MHGameplayTags.h`:
```cpp
#pragma once
#include "NativeGameplayTags.h"

namespace MHTags
{
    MHCORE_API UE_DECLARE_GAMEPLAY_TAG_EXTERN(State_Player_Dodging_Invulnerable);
    MHCORE_API UE_DECLARE_GAMEPLAY_TAG_EXTERN(State_Monster_Trapped);
    MHCORE_API UE_DECLARE_GAMEPLAY_TAG_EXTERN(Monster_Phase_Rage);
    // ...one per hot-path tag
}
```

Rule of thumb: if it appears in a conditional in C++, native-declare it. If it only ever appears as data in a table, leave it in the `.ini`.

---

## 4. Git Conventions

### 4.1 Branches

Solo project — keep it simple and resist ceremony.

- `main` — always compiles, always launches, always playable. Never commit broken code here.
- `dev` — daily work.
- `feature/<system>` — only for changes spanning more than two days. Merge to `dev`, delete.

Tag every weekly milestone: `git tag -a week-03 -m "Combat foundation complete"`. These are your rollback points when Week 6 goes wrong.

### 4.2 Commit Messages

`<scope>: <imperative summary>` — scope matches a system name.

```
combat: add combo buffer consumption on cancel window
region: fix monster state not restoring on Forest entry
data: add tier-2 great sword recipe rows
docs: record GAS omission rationale
```

One logical change per commit. Committing a day's work as `wip` costs you the ability to bisect when Week 9 surfaces a regression.

### 4.3 Commit Cadence

Commit at every green compile. Push at end of every session, without exception — a solo project has no other backup.

---

## 5. Code Review Substitute

There is no second developer, so the review has to be procedural:

- **At every weekly milestone**, grep for the three architectural violations: cross-component direct calls, `MHCore` including `MHGame`, and widgets reading state on tick.
- **Any function over 60 lines** gets split or gets a comment explaining why it cannot be.
- **Any `TODO`** gets a date. `TODO(2026-08-12): ...`. Undated TODOs are lies.
- **Any hardcoded number in gameplay code** is a bug. It belongs in a data table or a `UPROPERTY(EditDefaultsOnly)`.

---

## 6. Quick Reference Card

Pin this somewhere visible.

```
Actors AMH… · Objects UMH… · Structs FMH… · Enums EMH… · Interfaces IMH…
Tags: no spaces, max 4 deep, always the identity
Components broadcast, never call each other
UI listens, never polls
MHGame → MHCore. Never the reverse.
Data lives in Core. Owners live in Game.
Everything keyed by Gameplay Tag, never FName row name.
Commit on green. Push every session.
```
