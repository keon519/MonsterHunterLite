# 20 — Monster AI Design

**Project:** MonsterHunterSlice · UE5.6 · C++
**Monster:** `Monster.Identity.Primary` (single MVP monster, flying wyvern archetype)
**Depends on:** `01_Architecture.md` (module split, subsystem scoping), `02_Conventions.md` (tag taxonomy), `10_Combat.md` (damage pipeline, hitzones)
**Status:** Design-locked. Sleep behaviour deliberately deferred — see §12.

---

## 0. Framing Decisions

1. **The monster actor is a puppet. It owns nothing.** Every value that must survive a region unload lives in a plain struct held by a GameInstance-scoped subsystem. The actor reads it on spawn and writes it on despawn. §11 defines the payload; Day 4 builds the subsystem. Getting this backwards is the single worst architectural outcome available in this project.
2. **Aggro is a float, never a bool.** A binary flag produces a monster that either ignores you completely or is welded to your face across four regions. The entire feel of the hunt — losing the monster, tracking it, re-engaging — is a decay curve. §4.
3. **Behavior Tree, not State Tree.** Decided Day 1, reasoning recorded in full at §2 with the specific conditions that would justify revisiting.
4. **The BT contains no numbers.** Thresholds, weights, durations, and cooldowns all come from data assets. The tree expresses *structure*; the data expresses *balance*. You will retune balance a hundred times and structure twice.

---

## 1. Behavior Tree Architecture

### 1.1 Root Priority Order

```mermaid
graph TD
    Root[ROOT<br/>Selector] --> B0

    B0["**0 · Incapacitated**<br/>_BT_Monster_Incapacitated_"]
    B1["**1 · Retreat**<br/>_BT_Monster_Retreat_"]
    B2["**2 · Sleep**<br/>RESERVED — not implemented"]
    B3["**3 · Combat**<br/>_BT_Monster_Combat_"]
    B4["**4 · Investigate**<br/>_BT_Monster_Investigate_"]
    B5["**5 · Patrol**<br/>_BT_Monster_Patrol_"]

    Root --> B1
    Root --> B2
    Root --> B3
    Root --> B4
    Root --> B5

    B0 -.decorator.-> D0["HasAnyTag:<br/>State.Monster.Dead<br/>State.Monster.Captured<br/>State.Monster.Trapped<br/>State.Monster.Staggered"]
    B1 -.decorator.-> D1["bIsLimping == true<br/>AND AggroScore &lt; 70"]
    B2 -.decorator.-> D2["always false (MVP)"]
    B3 -.decorator.-> D3["AggroScore >= 55<br/>AND TargetActor is valid"]
    B4 -.decorator.-> D4["AggroScore >= 25<br/>AND LastKnownPlayerLocation set"]
    B5 -.decorator.-> D5["none — fallback"]

    style B2 fill:#3a3a3a,color:#888
    style B0 fill:#5a2d2d,color:#fff
```

**Branch 0 is an addition to the spec.** The five specified branches assume the monster is always capable of acting. It is not: trapped, staggered, dead, and captured are all states where the tree must stop issuing movement and attack commands entirely. Without a top-priority branch that owns those states, you get the classic bug where a staggered monster keeps pathing, or a trapped monster rotates to face you. Making it branch 0 with `Observer Aborts: Both` means any of those tags aborts whatever was running, immediately, from anywhere in the tree.

**Branch 2 is a reserved slot, not dead code.** Sleep is out of scope today. It occupies its position in the priority order with a decorator that always fails, so that adding it later is a subtree assignment rather than a re-architecture of the root. Its correct priority — above Combat, below Retreat — is a design fact worth recording even while unimplemented.

### 1.2 Subtree — `BT_Monster_Combat`

```mermaid
graph TD
    C[Combat Selector] --> C1[Sequence: Attack]
    C --> C2[Sequence: Reposition]
    C --> C3[Sequence: Close Distance]

    C1 --> C1a{{"Decorator:<br/>SelectedAttackTag valid<br/>AND in range band<br/>AND not on cooldown"}}
    C1 --> C1b[Task: FaceTarget]
    C1 --> C1c[Task: ExecuteAttack<br/>SelectedAttackTag]
    C1 --> C1d[Task: PostAttackCooldown]

    C2 --> C2a{{"Decorator:<br/>DistanceToTarget &lt; MinComfortRange"}}
    C2 --> C2b[EQS: FindStrafePosition]
    C2 --> C2c[Task: MoveTo result]

    C3 --> C3a[EQS: FindAttackPosition]
    C3 --> C3b[Task: MoveTo result]

    S1[/"Service: UpdateAggro (0.2s)"/] -.runs on.-> C
    S2[/"Service: SelectAttack (0.3s)"/] -.runs on.-> C
    S3[/"Service: UpdatePhase (0.5s)"/] -.runs on.-> C
```

### 1.3 Subtree Inventory

| Subtree | Asset | Purpose |
|---|---|---|
| Incapacitated | `BT_Monster_Incapacitated` | Wait out stagger / trap / death / capture |
| Retreat | `BT_Monster_Retreat` | Limp toward nest across regions |
| Combat | `BT_Monster_Combat` | Attack selection, spacing, pursuit |
| Investigate | `BT_Monster_Investigate` | Move to `LastKnownPlayerLocation`, search, give up |
| Patrol | `BT_Monster_Patrol` | Intra-region wander + cross-region transition |
| *(reserved)* | `BT_Monster_Sleep` | Post-MVP |

Each is a separate asset invoked via `UBTTask_RunBehavior`. One tree per branch is not stylistic preference — in Week 6 you will have the Behavior Tree debugger open on a running hunt, and a single 200-node tree is unreadable in that window.

### 1.4 Services

| Service | Tick | Scope | Writes |
|---|---|---|---|
| `BTService_UpdateAggro` | 0.20s | Root | `AggroScore`, `TargetActor`, `LastKnownPlayerLocation` |
| `BTService_UpdatePhase` | 0.50s | Root | `Phase`, `bIsEnraged`, `bIsFatigued`, `bIsLimping` |
| `BTService_SelectAttack` | 0.30s | Combat only | `SelectedAttackTag` |
| `BTService_UpdateRegionIntent` | 1.00s | Patrol + Retreat | `TargetRegion` |

Aggro at 0.2s rather than every frame is deliberate — 5Hz is well inside human reaction latency and it keeps the scoring function off the hot path. Nothing in §4 needs frame precision.

### 1.5 Decorators (C++, reusable)

| Decorator | Parameters |
|---|---|
| `BTDecorator_AggroAbove` | `float Threshold`, `bool bUseHysteresis` |
| `BTDecorator_HasStateTag` | `FGameplayTagContainer AnyOf`, `bool bInvert` |
| `BTDecorator_IsPhase` | `EMHMonsterPhase MinPhase` |
| `BTDecorator_AttackOffCooldown` | reads `SelectedAttackTag` |
| `BTDecorator_InRangeBand` | `float Min`, `float Max` |

---

## 2. State Tree vs. Behavior Tree — Decision Record

**Decision: Behavior Tree. Confirmed, not merely inherited from Day 1.**

**The case for State Tree.** It is Epic's stated direction. It composes better — a state owns its transitions rather than scattering them across decorators. It avoids the blackboard-as-global-variables problem that every large BT eventually develops. For a monster whose behaviour is genuinely a state machine (patrol / investigate / combat / retreat are *states*, not *tasks*), it is the more honest model. If this project were starting in 2028, this section would read the other way.

**The case for Behavior Tree, which wins here.**

1. **Debugging depth.** The BT debugger has a decade of refinement and shows you the exact node that failed, with blackboard values, frame by frame, in a recorded session. State Tree's debugger is younger. In Week 6 you will spend more hours in a debugger than in an editor, alone, at night, and tooling maturity is worth more than architectural elegance.
2. **Search-result density.** Every BT problem you will hit has a five-year-old answer on a forum. State Tree problems frequently do not, and the answer is "read the engine source." For a solo dev that is a multi-hour tax per incident, unbudgeted.
3. **EQS integration is first-class in BT** and is the mechanism this monster's spacing depends on entirely.
4. **The risk is asymmetric.** BT failing means an ugly tree. State Tree failing means a blocked evening with no external help available.

**Conditions that would justify revisiting** — record these so the decision is falsifiable rather than dogma:

- The root selector exceeds ~8 top-level branches.
- More than three decorators are needed on a single branch to express one condition.
- Blackboard key count exceeds ~20 and keys begin being reused for unrelated purposes.
- A second monster with genuinely different behaviour is scoped in.

None of those are true at 11 keys and 6 branches. Revisit post-MVP, not before.

---

## 3. Blackboard Schema — `BB_Monster`

| Key | Type | Written by | Persisted? |
|---|---|---|---|
| `TargetActor` | Object (`AActor`) | `BTService_UpdateAggro` | No — re-resolved on spawn |
| `AggroScore` | Float | `BTService_UpdateAggro` | **Yes** |
| `LastKnownPlayerLocation` | Vector | `BTService_UpdateAggro` | **Yes** |
| `CurrentRegion` | Name *(mirrors a `Region.*` tag)* | Region subsystem | **Yes** |
| `TargetRegion` | Name | `BTService_UpdateRegionIntent` | **Yes** |
| `HomeNestLocation` | Vector | Set once on spawn from level data | No — constant |
| `Phase` | Enum (`EMHMonsterPhase`) | `BTService_UpdatePhase` | **Yes** |
| `bIsEnraged` | Bool | `BTService_UpdatePhase` | **Yes** |
| `bIsFatigued` | Bool | `BTService_UpdatePhase` | **Yes** |
| `bIsLimping` | Bool | `BTService_UpdatePhase` | **Yes** |
| `SelectedAttackTag` | Name *(mirrors an `Attack.Monster.*` tag)* | `BTService_SelectAttack` | No — transient |
| `PatrolWaitTime` | Float | `BTTask_PickPatrolPoint` | **Yes** |

**On `Name` instead of a tag type.** Unreal's blackboard has no native `FGameplayTag` key. Rather than adding a custom key type on day 3, store the tag's `FName` and convert at the two boundaries. Wrap it: `FMHBlackboardTags::GetTag(BB, KeyName)` and `SetTag(...)`, so the conversion exists in exactly one file and a typo'd tag name asserts rather than silently no-ops.

**On the "Persisted?" column.** That column is the contract with Day 4. Anything marked Yes appears in `FMHMonsterRuntimeState` (§11) and must round-trip through a region unload without visible change. Anything marked No must be safely re-derivable on spawn.

---

## 4. Perception and Aggro

### 4.1 Perception Configuration

| Sense | Setting | Value |
|---|---|---|
| Sight | Radius | 4500 uu (45 m) |
| Sight | Lose-sight radius | 5500 uu |
| Sight | Peripheral vision half-angle | 75° |
| Sight | Max age | 8.0 s |
| Hearing | Range | 3000 uu |
| Hearing | LoS required | No |
| Damage | — | Always registers, ignores range |

Sight is generous but narrow. A monster that can see 45m in a 150° cone but not behind itself rewards flanking, which is the positional skill the Great Sword's commitment windows are built around.

Scent tracking is **out of scope** — no paintballs, no scoutflies. The player finds the monster by walking regions.

### 4.2 Aggro Scoring

Score is bounded 0–100, computed per candidate target, held as a map keyed by actor (one entry in MVP, but the shape costs nothing and prevents a rewrite if a second hunter is ever added).

```
CONSTANTS
    W_Proximity          = 40.0
    W_Damage             = 45.0
    W_LineOfSight        = 15.0

    MaxPerceptionRange   = 5500.0   // uu, matches lose-sight radius
    DamageScoreScalar    = 0.05     // 900 accumulated damage saturates
    DamageDecayTau       = 25.0     // seconds; ~17s half-life
    LoSFadeSeconds       = 6.0

    CombatEnter          = 55.0
    CombatExit           = 20.0     // hysteresis gap of 35
    InvestigateEnter     = 25.0
    InvestigateExit      = 10.0
    RegionPursuit        = 70.0
    RegionPursuitEscalated = 85.0

    HardLeashNoDamage    = 45.0     // seconds
    HardLeashNoSight     = 15.0     // seconds


EACH TICK (0.2s), FOR TARGET T:

    // --- decay first, always ---
    DamageAccumulator *= exp(-DeltaTime / DamageDecayTau)
    TimeSinceLastDamage += DeltaTime
    IF NOT HasLineOfSight(T): TimeSinceLostSight += DeltaTime
    ELSE:                     TimeSinceLostSight = 0

    // --- hard leash: the "stop chasing me forever" rule ---
    IF TimeSinceLastDamage > HardLeashNoDamage
       AND TimeSinceLostSight > HardLeashNoSight:
        AggroScore = 0
        TargetActor = null
        RETURN

    // --- component 1: proximity ---
    Dist  = Distance(Monster, T)
    Norm  = clamp(Dist / MaxPerceptionRange, 0, 1)
    Prox  = W_Proximity * pow(1 - Norm, 1.5)

    // --- component 2: recent damage ---
    Dmg   = min(W_Damage, DamageAccumulator * DamageScoreScalar)

    // --- component 3: line of sight, fading ---
    IF HasLineOfSight(T):
        LoS = W_LineOfSight
    ELSE:
        LoS = W_LineOfSight * clamp(1 - TimeSinceLostSight / LoSFadeSeconds, 0, 1)

    RawScore = Prox + Dmg + LoS

    // --- smooth toward the raw score; never snap ---
    AggroScore = FInterpTo(AggroScore, RawScore, DeltaTime, 2.5)


ON DAMAGE RECEIVED (amount D, from actor T):
    DamageAccumulator += D
    TimeSinceLastDamage = 0
    LastKnownPlayerLocation = T.Location
    // Damage always breaks a non-combat state, regardless of score
    IF AggroScore < CombatEnter: AggroScore = CombatEnter
```

### 4.3 The Decay Curve, and Why It Is The Whole Design

`DamageAccumulator` decays exponentially with a 25-second time constant. Concretely, using Day 2's numbers:

| Time since a 595-damage True Charge | Accumulator | Damage score |
|---|---|---|
| 0 s | 595 | 29.8 |
| 10 s | 399 | 20.0 |
| 25 s | 219 | 11.0 |
| 60 s | 54 | 2.7 |
| 90 s | 15 | 0.7 |

So a single big hit keeps the monster interested for roughly a minute, and disengaging for ninety seconds genuinely resets the encounter. Three True Charges land you at a saturated 45 and it will follow you across a region boundary.

Without this curve you get one of two failure modes, both fatal:

- **Too slow / no decay** — the monster pursues across all four regions forever, and the hunt becomes a chase with no possibility of retreat, healing, or sharpening. Every consumable in the game becomes unusable.
- **Too fast** — you sharpen once and the monster has forgotten you exist. The fight has no continuity and the hunt feels like fighting a goldfish.

### 4.4 Cross-Region Pursuit

A region boundary is the natural place for a hunt to breathe, and it is the tuning knob that decides whether the player can ever disengage.

```
ON PLAYER CROSSING REGION BOUNDARY OUT OF MonsterRegion:

    Required = (ConsecutivePursuitCrossings >= 2)
             ? RegionPursuitEscalated   // 85
             : RegionPursuit            // 70

    IF AggroScore < Required:
        TargetActor = null
        ConsecutivePursuitCrossings = 0
        // remains in region, drops to Investigate then Patrol
        RETURN

    TargetRegion = PlayerRegion
    ConsecutivePursuitCrossings += 1
    AggroScore *= 0.75           // crossing cost

ON MONSTER ENTERING A REGION WITH NO TARGET:
    ConsecutivePursuitCrossings = 0
```

The 0.75 crossing cost compounds: 100 → 75 → 56, which is below the 70 pursuit threshold. **The monster can follow you through at most two region boundaries before it gives up, no matter how angry it is.** That is a hard ceiling produced by the math rather than a special case, which is why it is expressed this way.

---

## 5. Phase Model

### 5.1 Thresholds

Max HP is **4200**, from `10_Combat.md` §6.7.

| Phase | HP range | HP absolute | Gains |
|---|---|---|---|
| `Monster.Phase.One` | > 60% | 2520 – 4200 | Baseline moveset (4 attacks) |
| `Monster.Phase.Two` | 25 – 60% | 1050 – 2520 | +`Attack.Monster.Slam`, +`Attack.Monster.Lunge`; rage threshold lowered |
| `Monster.Phase.Three` | < 25% | 0 – 1050 | Limps when disengaged; retreats to nest; **capturable below 20%** |

The Day 1 tag list contains exactly six `Attack.Monster.*` tags, and they split 4 / +2 across the phase boundary without adding anything:

| Attack tag | Phase 1 | Phase 2 | Phase 3 |
|---|---|---|---|
| `Attack.Monster.Bite` | ✓ | ✓ | ✓ |
| `Attack.Monster.Charge` | ✓ | ✓ | ✓ |
| `Attack.Monster.TailSwipe` | ✓ | ✓ | ✓ |
| `Attack.Monster.Roar` | ✓ | ✓ | ✓ |
| `Attack.Monster.Slam` | — | ✓ | ✓ |
| `Attack.Monster.Lunge` | — | ✓ | ✓ |

**Phase transitions are one-way.** Healing the monster is not a mechanic; a phase downgrade would mean re-locking moves mid-combo and is not worth a single line of code.

**Limp threshold (25%) sits above capture threshold (20%) deliberately.** The limp is the game's only capture tell. The player sees it, understands "this is nearly over," and has a window to decide between kill and capture *before* the capture window opens. Making them equal deletes that read.

### 5.2 Rage

Triggered by damage accumulation inside a sliding window — not by crossing an HP threshold. HP-triggered rage is predictable and makes the monster feel scripted; damage-rate-triggered rage responds to how aggressively the player is actually playing.

| Parameter | Phase 1 | Phase 2 | Phase 3 |
|---|---|---|---|
| Damage to trigger | 420 | 340 | 260 |
| Sliding window | 20 s | 22 s | 25 s |
| Rage duration | 45 s | 55 s | 40 s |
| Cooldown after rage ends | 30 s | 25 s | 20 s |

Rage effects while `bIsEnraged`:

| Effect | Multiplier |
|---|---|
| Outgoing damage | ×1.25 |
| Movement speed | ×1.15 |
| Montage play rate | ×1.10 |
| Attack cooldowns | ×0.80 |
| Turn rate | ×1.20 |
| **Incoming raw hitzone** | **×0.90** *(from `10_Combat.md` §6.5)* |

That last row is already specified in the damage doc. It lives in one place — the hitzone lookup — and is referenced here rather than reimplemented.

Rage entry plays `Attack.Monster.Roar` as a free non-damaging action and sets `State.Monster.Roaring`. Rage entry is the one moment the roar is guaranteed, so it is the moment that teaches the player what a roar means.

### 5.3 Fatigue

Entered automatically when rage ends. Duration **60 s**. Mutually exclusive with rage — a fatigued monster cannot enrage, which is the player's reward window.

| Effect | Multiplier |
|---|---|
| Movement speed | ×0.85 |
| Montage play rate | ×0.90 |
| Outgoing damage | ×0.90 |
| **Incoming raw hitzone** | **×1.05** |
| `Region.River` link weight | ×3.0 (thirst) |

On entering fatigue: drooling VFX + distinct audio, and the monster **drops one item once per fatigue entry** (`Drop.Fatigue.*`, table owned by Week 7).

Fatigue is the pacing valve. Rage says *back off*; fatigue says *now*. If the fight has no fatigue window, the player has no scheduled opportunity to commit to a True Charge, and the Great Sword's 44-frame vulnerable window (Day 2 §9.4) never becomes a reasonable bet.

Feeding on a carcass to shorten fatigue: **out of scope**, no corpses in the MVP.

---

## 6. Part Damage and Breaks

### 6.1 `FMHMonsterPart`

Module: `MHCore`. File: `MHCore/Public/Monster/MHMonsterPart.h`.

```cpp
USTRUCT(BlueprintType)
struct MHCORE_API FMHMonsterPart : public FTableRowBase
{
    GENERATED_BODY()

    // --- Identity ---
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Part",
        meta = (Categories = "Monster.Part"))
    FGameplayTag PartTag;

    /** Every bone whose physics body routes damage to this part. Verify against SK_Monster. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Part")
    TArray<FName> BoneNames;

    // --- Hitzone (consumed by 10_Combat.md section 6.1) ---
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Hitzone",
        meta = (ClampMin = "0", ClampMax = "150"))
    int32 HitzoneRaw = 40;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Hitzone",
        meta = (ClampMin = "0", ClampMax = "150"))
    int32 HitzoneEle = 20;

    /** Applied once bIsBroken. Broken parts are softer. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Hitzone")
    int32 PostBreakHitzoneRaw = 40;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Hitzone")
    int32 PostBreakHitzoneEle = 20;

    // --- Break ---
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Break")
    bool bIsBreakable = true;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Break",
        meta = (EditCondition = "bIsBreakable", ClampMin = "0.0"))
    float HealthToBreak = 1200.f;

    /** Sever removes the mesh section and grants an extra carve. Tail only in MVP. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Break")
    bool bIsSeverable = false;

    /** Reaction played on the break frame. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Break")
    EMHLaunchType BreakReaction = EMHLaunchType::Flinch;

    // --- Reward (consumed by Week 7 drop tables) ---
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Reward",
        meta = (Categories = "Drop"))
    FGameplayTag BreakRewardTag;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Monster|Reward",
        meta = (Categories = "Drop"))
    FGameplayTag CarveRewardTag;
};
```

Runtime mutable state (`AccumulatedDamage`, `bIsBroken`, `bIsSevered`) is **not** in this struct. It lives in `FMHMonsterRuntimeState` (§11), because the row is an immutable definition and the runtime values must survive region unload. Mixing them is how you end up with a monster whose broken head repairs itself when it walks into the Cliffside.

### 6.2 `DT_MonsterParts` — Primary Monster

| PartTag | HitzoneRaw | HitzoneEle | HealthToBreak | Breakable | Severable | Break reaction | PostBreak Raw/Ele |
|---|---|---|---|---|---|---|---|
| `Monster.Part.Head` | 65 | 30 | **2400** | ✓ | — | Stagger | 72 / 34 |
| `Monster.Part.Body` | 40 | 20 | — | — | — | — | — |
| `Monster.Part.Tail` | 45 | 25 | **2000** | ✓ | ✓ | Flinch | 45 / 25 *(stump)* |
| `Monster.Part.Wing` | 35 | 30 | **1200** | ✓ | — | Trip | 45 / 38 |
| `Monster.Part.Leg` | 30 | 15 | **1600** | ✓ | — | Trip | 38 / 20 |

> ### ⚠ Correction to `10_Combat.md` §6.5
>
> Day 2 listed break thresholds of 320 / 280 / 200 / 240. **Those numbers are wrong by roughly an order of magnitude** and must be replaced with the values above.
>
> They were written before the damage worked-example existed and before monster HP was set at 4200. A single True Charged Slash to the head deals 595 with a `PartDamageMultiplier` of 2.0 — that is 1190 of part damage in one swing, which would have broken *every part on the monster in one hit each.* Head breaks would have been unmissable and meaningless.
>
> This is precisely the failure Day 2 §6.2 warned about — the damage numbers touch four systems, and this one silently inherited a bad constant. Update `10_Combat.md` §6.5 to reference this table rather than restating the numbers, so there is one source of truth.

### 6.3 Accumulation Algorithm

```
ON HIT RESOLVED (from 10_Combat.md section 4.2 ResolveHit):

    Part = BoneToPartMap[Hit.BoneName]          // built once at BeginPlay
    IF Part not found: Part = Monster.Part.Body // fail safe, never fail silent — log once

    // Hitzone selection respects break state
    Raw = Part.bIsBroken ? Part.PostBreakHitzoneRaw : Part.HitzoneRaw
    Ele = Part.bIsBroken ? Part.PostBreakHitzoneEle : Part.HitzoneEle
    IF bIsEnraged:  Raw *= 0.90
    IF bIsFatigued: Raw *= 1.05

    Final = ComputeDamage(Raw, Ele, ...)        // 10_Combat.md section 6.1

    CurrentHP -= Final                          // always full damage to the pool

    IF Part.bIsBreakable AND NOT Part.bIsBroken:
        Part.AccumulatedDamage += Final * AttackData.PartDamageMultiplier
        IF Part.AccumulatedDamage >= Part.HealthToBreak:
            BreakPart(Part)

BreakPart(Part):
    Part.bIsBroken = true
    IF Part.bIsSeverable:
        Part.bIsSevered = true
        HideMeshSection(Part)
        DisableBonePhysicsBodies(Part.BoneNames)
    PlayReaction(Part.BreakReaction)
    GrantPendingReward(Part.BreakRewardTag)     // banked; paid at quest completion
    Broadcast OnPartBroken(Part.PartTag)        // HUD, audio, VFX
```

**Overflow is discarded.** Damage past `HealthToBreak` does not carry into a second break stage. There are no multi-stage breaks in the MVP.

**Rewards are banked, not dropped.** `BreakRewardTag` is added to a pending-rewards set on the runtime state and paid out on the quest results screen (Week 8). Spawning a pickup at break time means the pickup lives in a region the player may never return to.

### 6.4 Hitzones Drive Both Damage and Rewards

This is worth stating explicitly because it is the reason the part system is not just a damage-multiplier table.

`FMHMonsterPart` is the join between three systems:

| Field | Consumed by | System |
|---|---|---|
| `HitzoneRaw` / `HitzoneEle` | Damage formula | Combat (Day 2) |
| `HealthToBreak` / `BreakReaction` | Break + stagger | Monster AI (today) |
| `BreakRewardTag` / `CarveRewardTag` | Drop tables | Loot economy (Week 7) |

The design consequence: **the part that is most rewarding to hit is also the part that is hardest to reach.** Head is hitzone 65 (best damage), 2400 to break (hardest), and carries the rarest `BreakRewardTag`. Tail is 45, severable, and the sever grants an *extra carve* rather than a better one. That alignment is the entire incentive structure of the hunt, and it only works because one table owns all three columns.

### 6.5 Bone Mapping — ⚠ Verification Required

**`BoneNames` cannot be finalised without the actual skeletal mesh.** Below is the expected mapping for a standard flying-wyvern rig. Every row must be checked against `SK_Monster`'s skeleton tree and physics asset before this table is committed as data.

| PartTag | Expected bones |
|---|---|
| `Monster.Part.Head` | `head`, `jaw`, `neck_02` |
| `Monster.Part.Body` | `spine_01`, `spine_02`, `spine_03`, `pelvis`, `neck_01` |
| `Monster.Part.Tail` | `tail_01` … `tail_05` |
| `Monster.Part.Wing` | `wing_l_01/02/03`, `wing_r_01/02/03` |
| `Monster.Part.Leg` | `thigh_l`, `calf_l`, `foot_l`, `thigh_r`, `calf_r`, `foot_r` |

Verification procedure, before writing the data table:

1. Open `SK_Monster` → Skeleton Tree, confirm exact bone names (case-sensitive).
2. Open the physics asset. **Every bone listed must have a physics body**, or hits pass through it and `Hit.BoneName` returns the nearest parent instead.
3. Add cvar `mh.Monster.DebugHitzones 1` — draws the resolved `PartTag` and hitzone value at every hit location.
4. Assert at `BeginPlay` that every bone in every row exists on the skeleton. A typo'd bone name silently degrades to Body hitzone 40, and you will not notice for weeks.

**Left/right split deferred, deliberately.** Wing and Leg each aggregate both sides into a single part. Splitting them would require `Monster.Part.Wing.Left` etc., which are new tags and therefore a scope-doc entry under the Day 1 rule. For one monster with one breakable-wing reward, the split buys nothing — and per-leg trip targeting is a level of fidelity that a vertical slice does not need. If you want it, it is a scope decision, not a code decision.

---

## 7. Trap and Capture

Capture is the most bug-prone interaction in the slice because it is the only place where four systems — item use, monster state, region streaming, and quest completion — must agree simultaneously, and where the failure mode is silent.

### 7.1 Constants

| Parameter | Value |
|---|---|
| `CaptureHPThreshold` | 20% of max (**840**) |
| Trap duration (first trap of the hunt) | 22 s |
| Trap duration multiplier per subsequent trap | ×0.70 (22 → 15.4 → 10.8 …) |
| Trap arm delay after placement | 1.5 s |
| Trap lifetime if never triggered | 300 s |
| Tranq applications required | **2** |
| Tranq registration cooldown | 0.5 s |
| Tranq damage | **0** — hard requirement, see failure 4 |

### 7.2 Success Path

```
CaptureCheck() — evaluated on every tranq application:

    IF NOT bIsTrapped:                    RETURN Fail_NotTrapped
    IF CurrentHP >= CaptureHPThreshold:   RETURN Fail_HealthTooHigh
    IF TranqCount < 2:                    RETURN Fail_NeedMoreTranq
    IF bCaptureResolved:                  RETURN Fail_AlreadyResolved

    bCaptureResolved = true
    SetStateTag(State.Monster.Captured)
    ClearStateTag(State.Monster.Trapped)
    InterruptAllMontages()
    AbortBehaviorTree()
    Broadcast OnMonsterCaptured()
```

### 7.3 Failure States — Exhaustive

Each of these must be handled explicitly. Several are silent by default, which is what makes them expensive.

| # | Situation | Required behaviour | Why it bites |
|---|---|---|---|
| 1 | Tranq thrown, monster not trapped | No effect. `TranqCount` unchanged. Distinct "ineffective" SFX. | Default is to increment the counter anyway, then the player captures from a later trap using tranqs thrown minutes ago. |
| 2 | Tranq thrown, monster trapped, HP too high | `TranqCount` **does** increment. Capture check fails on HP. | Matches player expectation and MH convention. Counter is reset by failure 3, not by this. |
| 3 | **Trap expires between tranq 1 and tranq 2** | `TranqCount = 0` on trap expiry. Always. | The single most common capture bug. A stale counter lets a much-later single tranq complete a capture, which reads as a random result. |
| 4 | Tranq bomb deals chip damage and kills the monster | Tranq damage is hardcoded 0 and asserted in a unit test. | Killing the monster with the capture item, at 3% HP, after a nine-minute hunt. Unforgivable and entirely preventable. |
| 5 | Killing blow and capture condition resolve on the same frame | **Capture wins.** Evaluate `CaptureCheck()` before the death check in the damage pipeline. | Non-deterministic outcome from identical player input. |
| 6 | Monster HP reaches 0 while trapped | Death. Capture lost, no special case. HUD must have warned via limp + trap. | Correct, but only acceptable because the limp tell exists (§5.1). |
| 7 | Trap placed, then its region unloads | Trap state lives in the region subsystem's persistent data, **not on the trap actor**. Re-spawns armed with remaining lifetime on region load. | A trap actor is destroyed on unload. The player returns to an empty floor and a consumed item. **Owed to Day 4.** |
| 8 | Second trap placed while monster already trapped | Ignored, item **not** consumed, "already trapped" feedback. | Consuming the item is a straight theft from the player. |
| 9 | Trap triggered while monster is mid-attack | Attack montage interrupts immediately; hitbox trace aborts; `AlreadyHitActors` cleared. | Otherwise a trapped monster completes a swing that visually never happened. |
| 10 | Monster attempts region transition while trapped | Blocked. Region transition requires the absence of `State.Monster.Trapped`. | Monster walks out of a trap into the next region, trap still "active". |
| 11 | Same tranq bomb registers twice (splash overlapping two colliders) | 0.5 s registration cooldown, plus a per-bomb GUID in an `AlreadyTranqedBy` set. | One bomb completes a capture. Same class of bug as `AlreadyHitActors` in Day 2 §4.2 — identical fix. |
| 12 | Player faints while monster is trapped | Trap timer continues on world time. No pause. | Consistent with everything else; just needs stating so nobody "fixes" it. |
| 13 | Monster limping to nest walks into a pre-placed trap | Triggers normally. Retreat aborts. | Legitimate and desirable strategy — do not special-case it away. |
| 14 | Capture completes while quest timer expires | Capture wins if `bCaptureResolved` was set first. | Race at the quest boundary. |

**Trap resistance (×0.70 per trap) exists to prevent trap-locking.** Two traps and two tranq sets would otherwise let the player skip the entire Phase 3 fight. Third trap lasts 10.8 s, which is barely enough to land two tranqs and nothing else.

---

## 8. Cross-Region Patrol

### 8.1 `FMHRegionLink`

```cpp
USTRUCT(BlueprintType)
struct MHCORE_API FMHRegionLink : public FTableRowBase
{
    GENERATED_BODY()

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Region",
        meta = (Categories = "Region"))
    FGameplayTag FromRegion;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Region",
        meta = (Categories = "Region"))
    FGameplayTag ToRegion;

    /** Base selection weight. 0 disables the link entirely. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Region",
        meta = (ClampMin = "0.0"))
    float Weight = 1.0f;

    /** Traversable only while pursuing a target. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Region")
    bool bRequiresAggro = false;

    /** Hops from ToRegion to the nest. Precomputed; drives nest-seeking. */
    UPROPERTY(VisibleAnywhere, BlueprintReadOnly, Category = "MH|Region")
    int32 HopsToNest = 0;
};
```

### 8.2 `DT_RegionLinks`

Topology: `BaseCamp ↔ Forest ↔ River ↔ Cliffside ↔ Nest`, with a `Forest ↔ Cliffside` shortcut so the graph is not a corridor.

| From | To | Weight | RequiresAggro | HopsToNest(To) |
|---|---|---|---|---|
| `Region.Forest` | `Region.River` | 1.0 | — | 2 |
| `Region.Forest` | `Region.Cliffside` | 0.6 | — | 1 |
| `Region.River` | `Region.Forest` | 1.0 | — | 3 |
| `Region.River` | `Region.Cliffside` | 0.8 | — | 1 |
| `Region.Cliffside` | `Region.River` | 0.8 | — | 2 |
| `Region.Cliffside` | `Region.Forest` | 0.6 | — | 3 |
| `Region.Cliffside` | `Region.Nest` | 1.0 | — | 0 |
| `Region.Nest` | `Region.Cliffside` | 1.0 | — | 1 |

**`Region.BaseCamp` and `Region.Village` have no inbound monster links at all.** The camp is a guaranteed safe zone — the player must always have somewhere to sharpen and heal without a timer. That is a design guarantee, not an oversight, and it is enforced by the absence of rows rather than by a runtime check.

### 8.3 Selection Algorithm

```
ON PATROL COMPLETE IN REGION R:

    Candidates = DT_RegionLinks WHERE FromRegion == R

    FOR EACH link L IN Candidates:
        W = L.Weight

        IF L.bRequiresAggro AND AggroScore < RegionPursuit:
            W = 0

        // Nest-seeking: limping or Phase 3 disengaged
        IF bIsLimping:
            IF L.HopsToNest < HopsToNest[R]:  W *= 8.0
            ELSE:                             W *= 0.2

        // Thirst
        IF bIsFatigued AND L.ToRegion == Region.River:
            W *= 3.0

        // Fleeing: prefer away from the player
        IF bIsFleeing AND L.ToRegion == PlayerRegion:
            W *= 0.25

        // Anti-backtrack
        IF L.ToRegion == LastRegionVisited AND CountNonZero(Candidates) > 1
           AND NOT bIsLimping:
            W *= 0.15

        L.EffectiveWeight = W

    IF Sum(EffectiveWeight) == 0:
        TargetRegion = R          // stay put, re-roll after PatrolWaitTime
        RETURN

    TargetRegion = WeightedRandomPick(Candidates by EffectiveWeight)
    LastRegionVisited = R
```

`PatrolWaitTime` is rolled per region as `RandRange(20.0, 45.0)` seconds. That is intentionally long — the player needs time to actually catch up to the monster, and a monster that changes region every 10 seconds is untrackable.

**Anti-backtrack multiplier is 0.15, not 0.** A zero would make patrol routes deterministic loops that a player memorises in two hunts. 0.15 makes doubling back rare and surprising, which is what tracking should feel like.

**Nest-seeking uses hop distance, not weights.** "Nest-ward" must be a computed fact about the graph, or the moment you add a region the limp behaviour silently breaks. `HopsToNest` is precomputed by BFS at editor time and validated on load.

---

## 9. Attack Selection

### 9.1 Data Split

Monster attacks reuse **`FMHAttackData` from Day 2 unchanged** — motion value, frame windows, hitbox sockets, trace radius, hit-stop, and `LaunchType` all apply identically to a monster swinging a tail and a player swinging a sword. The combo-graph columns (`NextAttackTagOnLight/Heavy`) are simply left empty.

That the Day 2 schema absorbs monster attacks without modification is real evidence the §11 generalisation check was honest.

AI-only selection metadata goes in a separate table, because it is a property of *the brain*, not *the attack*:

```cpp
USTRUCT(BlueprintType)
struct MHCORE_API FMHMonsterAttackSelection : public FTableRowBase
{
    GENERATED_BODY()

    UPROPERTY(EditDefaultsOnly, meta = (Categories = "Attack.Monster"))
    FGameplayTag AttackTag;

    UPROPERTY(EditDefaultsOnly) float MinRange = 0.f;
    UPROPERTY(EditDefaultsOnly) float MaxRange = 500.f;
    UPROPERTY(EditDefaultsOnly) float IdealRange = 300.f;

    /** Degrees; target must be within this cone to be selectable. */
    UPROPERTY(EditDefaultsOnly) float MaxFacingAngle = 60.f;

    UPROPERTY(EditDefaultsOnly) float CooldownSeconds = 6.f;
    UPROPERTY(EditDefaultsOnly) float BaseWeight = 1.f;

    UPROPERTY(EditDefaultsOnly) EMHMonsterPhase MinPhase = EMHMonsterPhase::Phase1;
    UPROPERTY(EditDefaultsOnly) bool bRequiresEnraged = false;

    /** Charge needs a clear lane; validated by EQS_FindChargeLane. */
    UPROPERTY(EditDefaultsOnly) bool bRequiresClearLane = false;
};
```

### 9.2 `DT_MonsterAttackSelection`

| AttackTag | Min | Ideal | Max | Facing | Cooldown | Weight | MinPhase | Notes |
|---|---|---|---|---|---|---|---|---|
| `Attack.Monster.Bite` | 0 | 250 | 450 | 45° | 4.0 s | 1.4 | 1 | Bread and butter |
| `Attack.Monster.TailSwipe` | 200 | 400 | 650 | 360° | 7.0 s | 1.0 | 1 | Punishes tail-camping |
| `Attack.Monster.Charge` | 800 | 1600 | 2800 | 25° | 12.0 s | 1.0 | 1 | `bRequiresClearLane` |
| `Attack.Monster.Roar` | 0 | 600 | 1400 | 90° | 25.0 s | 0.4 | 1 | Non-damaging, staggers |
| `Attack.Monster.Slam` | 0 | 300 | 550 | 60° | 9.0 s | 1.1 | **2** | AoE, big tell |
| `Attack.Monster.Lunge` | 450 | 750 | 1200 | 35° | 10.0 s | 1.2 | **2** | Gap closer |

### 9.3 Selection Pseudocode

```
BTService_SelectAttack (0.3s, Combat subtree only):

    Best = None; BestScore = 0

    FOR EACH row IN DT_MonsterAttackSelection:
        IF Phase < row.MinPhase:                        CONTINUE
        IF row.bRequiresEnraged AND NOT bIsEnraged:     CONTINUE
        IF Now < CooldownExpiry[row.AttackTag]:         CONTINUE

        D = Distance(Monster, TargetActor)
        IF D < row.MinRange OR D > row.MaxRange:        CONTINUE
        IF AngleTo(TargetActor) > row.MaxFacingAngle:   CONTINUE
        IF row.bRequiresClearLane AND NOT EQS_ChargeLaneClear(): CONTINUE

        // Peak score at IdealRange, falling off toward the band edges
        Fit   = 1 - clamp(abs(D - row.IdealRange) / (row.MaxRange - row.MinRange), 0, 1)
        Score = row.BaseWeight * Fit * RandRange(0.85, 1.15)

        IF Score > BestScore: BestScore = Score; Best = row.AttackTag

    SelectedAttackTag = Best        // may be None -> Combat falls through to reposition
```

**The ±15% random jitter matters.** Deterministic selection means the monster is a lookup table and the player solves it in one hunt. Jitter is small enough that positioning still reliably produces the expected attack, and large enough that two adjacent range bands genuinely contest.

---

## 10. EQS Query Set

| Query | Generator | Primary tests |
|---|---|---|
| `EQS_FindAttackPosition` | Donut around `TargetActor`, radius = `IdealRange` ±200 | Pathing distance, LoS to target, navmesh validity, distance from other hazards |
| `EQS_FindStrafePosition` | Arc ±90° around target at current radius | Navmesh, LoS, prefers maintaining current distance |
| `EQS_FindPatrolPoint` | Grid within `CurrentRegion` bounds | Navmesh, min 1500 uu from previous point, distance from region edges |
| `EQS_FindChargeLane` | Line trace set radiating from monster toward target | Clearance test — no static geometry within charge corridor |
| `EQS_FindNestApproach` | Donut around `HomeNestLocation` | Pathing distance, prefers away from `TargetActor` |

Every query is scoped to `CurrentRegion` bounds. A query that returns a point in an unloaded region returns a location with no navmesh, the `MoveTo` task fails instantly, and the BT thrashes at full tick rate. Region-bounds filtering is not an optimisation; it is a correctness requirement under streaming.

---

## 11. State That Must Survive Region Unload

**This section is the contract for Day 4.** The design work is here; the subsystem is tomorrow.

The monster actor is destroyed when its region streams out. Everything below must be lifted out first.

```cpp
USTRUCT()
struct MHCORE_API FMHMonsterRuntimeState
{
    GENERATED_BODY()

    // --- Vitals ---
    UPROPERTY() float  CurrentHP = 4200.f;
    UPROPERTY() EMHMonsterPhase Phase = EMHMonsterPhase::Phase1;

    // --- Parts (index-parallel to DT_MonsterParts) ---
    UPROPERTY() TMap<FGameplayTag, float> PartAccumulatedDamage;
    UPROPERTY() TArray<FGameplayTag>      BrokenParts;
    UPROPERTY() bool bTailSevered = false;
    UPROPERTY() TArray<FGameplayTag>      PendingBreakRewards;

    // --- Rage / fatigue ---
    UPROPERTY() float RageDamageAccumulator = 0.f;
    UPROPERTY() float RageWindowElapsed = 0.f;
    UPROPERTY() float RageRemainingSeconds = 0.f;
    UPROPERTY() float RageCooldownRemaining = 0.f;
    UPROPERTY() float FatigueRemainingSeconds = 0.f;
    UPROPERTY() int32 RageCount = 0;
    UPROPERTY() bool  bIsLimping = false;

    // --- Aggro ---
    UPROPERTY() float   AggroScore = 0.f;
    UPROPERTY() float   DamageAccumulator = 0.f;
    UPROPERTY() float   TimeSinceLastDamage = 0.f;
    UPROPERTY() FVector LastKnownPlayerLocation = FVector::ZeroVector;
    UPROPERTY() int32   ConsecutivePursuitCrossings = 0;

    // --- Region ---
    UPROPERTY() FGameplayTag CurrentRegion;
    UPROPERTY() FGameplayTag TargetRegion;
    UPROPERTY() FGameplayTag LastRegionVisited;
    UPROPERTY() float PatrolWaitRemaining = 0.f;
    UPROPERTY() FVector LastKnownMonsterLocation = FVector::ZeroVector;

    // --- Trap / capture ---
    UPROPERTY() bool  bIsTrapped = false;
    UPROPERTY() float TrapRemainingSeconds = 0.f;
    UPROPERTY() int32 TrapsUsedThisHunt = 0;
    UPROPERTY() int32 TranqCount = 0;
    UPROPERTY() bool  bCaptureResolved = false;

    // --- Hunt ---
    UPROPERTY() float HuntElapsedSeconds = 0.f;
};
```

### 11.1 Must NOT Persist

| Value | Why | On respawn |
|---|---|---|
| `TargetActor` | Actor pointer, dangling after unload | Re-resolve by player controller |
| BT node execution state | Meaningless out of context | Tree restarts at root |
| Montage position | Actor destroyed mid-animation | Idle |
| Perception stimuli list | Rebuilt by the perception component | Empty |
| EQS results | Positions in a region that no longer exists | Re-query |
| Physics velocity | — | Zero |
| `SelectedAttackTag` | Transient per-tick decision | Re-selected in 0.3 s |

### 11.2 Simulation While Unloaded

Timers in the persistent state — rage, fatigue, trap, patrol wait — continue advancing while the monster's region is unloaded. The subsystem ticks them without an actor present.

If they do not: the player leaves the region, the monster's rage freezes, and returning finds it still enraged twenty minutes later. If they do: the monster you left enraged in the Cliffside is fatigued when you catch it, which is exactly the behaviour that makes the world feel like it exists without you.

**The one exception is patrol movement.** An unloaded monster does not path. It teleports to a valid navmesh point in its `TargetRegion` when `PatrolWaitRemaining` elapses, and `LastKnownMonsterLocation` updates to the region's spawn anchor. The player has no observer in that region, so there is nothing to be inconsistent with.

---

## 12. Appendix — Post-MVP Reactions

**Correction to the day plan's stretch goal.** It lists roar, mount, and trip as post-MVP appendix material. Two of the three are already MVP requirements and have been specified in the body of this document rather than deferred:

- **Roar** — `Attack.Monster.Roar` and `State.Monster.Roaring` are both Day 1 MVP tags, and the roar is the guaranteed tell on rage entry (§5.2). It is load-bearing for readability. **In scope, §9.2.**
- **Trip** — `EMHLaunchType::Trip` is a Day 2 MVP enum value and is the `BreakReaction` for wings and legs (§6.2). Without it, leg breaks have no observable effect and the player has no reason to attack legs. **In scope, §6.2.**

Genuinely post-MVP:

| Feature | Why deferred | Prerequisite |
|---|---|---|
| **Mounting** | Requires aerial attacks; Great Sword has none in the MVP moveset (Day 2 §2.1). Needs a mount minigame, a monster thrash state, and a fall-off animation set. | A weapon with an aerial attack |
| **Sleep / recovery** | Deferred by request. Slot reserved at BT priority 2 (§1.1). Needs a nest sleep anchor, a wake-on-damage bonus multiplier, and interaction with the retreat branch. | `BT_Monster_Sleep` |
| **Turf wars** | Second monster. Out of scope by scope contract. | Second monster |
| **Environmental traps** | Falling rocks, vine snares — needs per-region interactive geometry. | Week 4 region work complete |
| **Wall slam / flinch shot** | Needs a slinger-equivalent and directional monster stagger. | New item class |
| **Multi-stage part breaks** | §6.3 explicitly discards break overflow. | `FMHMonsterPart` gains a break-stage array |

---

## 13. End-of-Day Checklist

- [x] BT diagram with all five top-level branches — §1.1 *(six: `Incapacitated` added, rationale given)*
- [x] Blackboard keys listed with types — §3, with a persistence column
- [x] Aggro scoring function written as pseudocode — §4.2, decay curve tabulated §4.3
- [x] Phase thresholds are numbers — §5.1, derived from HP 4200
- [x] Part list defined for the monster's actual bones — §6.2, **§6.5 verification required against `SK_Monster`**
- [x] Capture condition logic written including failure cases — §7.2, 14 failure states in §7.3
- [x] Cross-region patrol algorithm — §8.3
- [x] State Tree vs. Behavior Tree decision recorded with reasoning — §2
- [x] Stretch: post-MVP reactions appendix — §12

**Commit:** `docs(ai): day 3 - monster AI, phases, part damage, capture, patrol`
**Tag:** `day-03`

---

## 14. Open Items Carried Forward

| Item | Owed by | Blocking? |
|---|---|---|
| **Update `10_Combat.md` §6.5 break thresholds** — replace with a reference to §6.2 | Immediately | Yes — two documents currently disagree |
| `BoneNames` verification against `SK_Monster` | Before `DT_MonsterParts` is authored | Yes, for data |
| `FMHMonsterRuntimeState` → persistence subsystem | **Day 4** | Yes |
| Trap actor state surviving region unload (§7.3 failure 7) | **Day 4** | Yes |
| Monster → player damage formula (defence, armour resistances) | Day 5 / Week 8 | No |
| `Drop.*` tag subtree for break and carve rewards | Week 7 | No |
| Rage/fatigue balance pass against real fight pacing | Week 6 | No |
| Nest sleep anchor + `BT_Monster_Sleep` | Post-MVP | No |
