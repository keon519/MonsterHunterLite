# 10 — Combat System Design

**Project:** MonsterHunterSlice · UE5.6 · C++
**Weapon class:** Great Sword (locked, per `00_Scope.md`)
**Depends on:** `02_Conventions.md` (tag taxonomy, naming)
**Status:** Design-locked. Numbers in this document are the numbers that go into the data tables. Nothing here is TBD.

---

## 0. Framing Decisions

Three decisions are made here and never revisited without a scope-doc entry:

1. **Every attack is a data row.** There is no `switch (CurrentAttack)` anywhere in C++. The state machine has exactly five states and reads all behaviour from `FMHAttackData`. Adding an attack is a row edit and a montage import.
2. **Hit-stop pauses the montage, not the world.** `Montage_SetPlayRate(0)` on the attacker plus a scaled pause on the victim. Never `UGameplayStatics::SetGlobalTimeDilation`. Rationale in §7.
3. **Frame data is authored at 60fps and stored in frames, converted to seconds at load.** Designers think in frames. The engine thinks in seconds. The conversion happens once, in `PostLoad`.

**Why Great Sword.** Six to eight attacks produce a complete, satisfying weapon because charge levels and commitment carry the depth. Sword & Shield needs twelve-plus moves before it stops feeling like a stick. Great Sword also stresses the two systems most likely to break — long Active windows (sweep tracing matters) and long Recovery (input buffering matters) — which makes it the better system test.

---

## 1. Attack State Machine

### 1.1 States

| State | Meaning | Movement | Cancellable into |
|---|---|---|---|
| `Idle` | Not attacking. Locomotion active. | Full | Anything |
| `Windup` | Anticipation. Weapon has not left its rest arc. | Root-motion only | Dodge (from frame 1) |
| `Active` | Hitbox tracing. Damage can be dealt. | Root-motion only | Nothing |
| `Recovery` | Follow-through and reset. | Root-motion only | See §1.3 |
| `Charging` | Great Sword only. Held charge accumulating level. | Slow walk (root-motion scaled 0.35) | Release → `Active`, Dodge |

`Charging` is a Great Sword specialisation. It exists as a first-class state rather than a flag because it has its own tick behaviour (stamina drain, level thresholds, charge VFX) and its own exit transitions. Weapon classes without charge simply never enter it.

### 1.2 Diagram

```mermaid
stateDiagram-v2
    [*] --> Idle

    Idle --> Windup : Attack input\n(root of combo graph)
    Idle --> Dodge : Dodge input\n(stamina >= cost)

    Windup --> Charging : ChargeHold flag set\nAND button still held\nat WindupEnd
    Windup --> Active : ChargeHold flag clear
    Windup --> Dodge : Dodge input (frame 1+)

    Charging --> Active : Button released\nOR MaxChargeHoldFrames reached
    Charging --> Dodge : Dodge input
    Charging --> Recovery : Stamina hits 0\n(fumble, MV x0.6)

    Active --> Recovery : Active window ends

    Recovery --> Windup : PendingAttackTag consumed\nat CancelWindowStart
    Recovery --> Dodge : Dodge input\nat DodgeCancelFrame
    Recovery --> Idle : Recovery ends,\nbuffer empty

    Dodge --> Idle : Dodge recovery ends
    Dodge --> Windup : PendingAttackTag consumed\nat frame 25

    Idle --> [*]
```

### 1.3 Transition Table — Authoritative

| From | To | Condition | Source of truth |
|---|---|---|---|
| `Idle` | `Windup` | Attack input, `CurrentComboTag` is `None` | Combo graph root |
| `Windup` | `Charging` | `bIsChargeAttack == true` and input still held at `WindupEndFrame` | `FMHAttackData.bIsChargeAttack` |
| `Windup` | `Active` | `WindupEndFrame` reached, not a charge attack | `FMHAttackData.WindupEndFrame` |
| `Charging` | `Active` | Input released, or `MaxChargeHoldFrames` elapsed | `FMHAttackData.ChargeLevelFrames[]` |
| `Charging` | `Recovery` | Stamina reaches 0 while charging | §8 exhaustion |
| `Active` | `Recovery` | `ActiveEndFrame` reached | `FMHAttackData.ActiveEndFrame` |
| `Recovery` | `Windup` | `PendingAttackTag` valid and current frame >= `CancelWindowStartFrame` | §5 buffer |
| `Recovery` | `Idle` | `RecoveryEndFrame` reached, buffer empty | `FMHAttackData.RecoveryEndFrame` |
| any | `Dodge` | Dodge input, stamina >= 15, frame >= `DodgeCancelFrame` | §9 |
| any | `Idle` | Stagger, death, quest end | Interrupt, always wins |

**Cancel Window vs. Buffer Window.** They are different things and conflating them is the single most common way this system goes wrong.

- **Buffer Window** — *when input is recorded.* Opens early (typically at `ActiveStartFrame`) and stays open through Recovery.
- **Cancel Window** — *when a recorded input is acted on.* Opens later, inside Recovery.

Input pressed during Active gets *stored*, then *fires* the instant Recovery reaches `CancelWindowStartFrame`. That gap is what makes combos feel responsive instead of laggy.

### 1.4 Frame Timeline (Overhead Slash, worked example)

```
frame  0        14                 22                          58        72
       |--------|------------------|---------------------------|---------|
       | WINDUP |      ACTIVE      |          RECOVERY                   |
                | (trace running)  |                                     |
                                                                          
       [======== BUFFER WINDOW OPEN: frames 14 → 72 =========]
                                   [== CANCEL WINDOW: 38 → 66 ==]
                                          [ DODGE CANCEL: 30+ ]
```

Read it as: swing connects at frame 14, you may press the next attack any time from frame 14, and it will execute at frame 38 at the earliest.

---

## 2. Combo Graph — Great Sword

### 2.1 The Eight Attacks

Tags are exactly as declared in `02_Conventions.md` §3.2. No new tags added today.

| # | Tag | Display name | Role |
|---|---|---|---|
| 1 | `Attack.GreatSword.Light.1` | Wide Slash | Fast horizontal opener, low commitment |
| 2 | `Attack.GreatSword.Light.2` | Side Slash | Chain continuation, repositioning |
| 3 | `Attack.GreatSword.Light.3` | Finishing Slash | Chain terminator, decent damage |
| 4 | `Attack.GreatSword.Overhead` | Overhead Slash | Charge entry point, vertical hitbox |
| 5 | `Attack.GreatSword.Charged.Level1` | Charged Slash I | Released early, weak |
| 6 | `Attack.GreatSword.Charged.Level2` | Charged Slash II | The bread-and-butter release |
| 7 | `Attack.GreatSword.Charged.Level3` | True Charged Slash | Maximum commitment, maximum payoff |
| 8 | `Attack.GreatSword.Rising` | Rising Slash | Post-charge follow-up, repositions upward |

### 2.2 Graph

```mermaid
graph LR
    Idle((Idle))

    Idle -->|Light| L1[Light.1<br/>Wide Slash]
    Idle -->|Heavy| OH[Overhead<br/>charge entry]

    L1 -->|Light| L2[Light.2<br/>Side Slash]
    L1 -->|Heavy| OH

    L2 -->|Light| L3[Light.3<br/>Finishing Slash]
    L2 -->|Heavy| OH

    L3 -->|Light| Idle
    L3 -->|Heavy| OH

    OH -.->|hold| C1[Charged.Level1]
    C1 -.->|hold 45f| C2[Charged.Level2]
    C2 -.->|hold 45f| C3[Charged.Level3<br/>True Charge]
    C3 -.->|hold past 30f| OC[Overcharge fumble<br/>MV x0.6]

    C1 -->|release| R1{{release}}
    C2 -->|release| R1
    C3 -->|release| R1

    R1 -->|Light| RS[Rising Slash]
    R1 -->|Heavy| OH

    RS -->|Light| L1
    RS -->|Heavy| OH

    style C3 fill:#8b2e2e,color:#fff
    style OC fill:#3a3a3a,color:#fff
```

Solid arrows are discrete inputs. Dotted arrows are the charge-hold progression inside the `Charging` state.

### 2.3 Read as Data

This is what the graph actually looks like in the data table. There is no graph object — the graph is the union of the two "next" columns.

| AttackTag | NextAttackTagOnLight | NextAttackTagOnHeavy |
|---|---|---|
| *(none — from Idle)* | `Attack.GreatSword.Light.1` | `Attack.GreatSword.Overhead` |
| `Attack.GreatSword.Light.1` | `Attack.GreatSword.Light.2` | `Attack.GreatSword.Overhead` |
| `Attack.GreatSword.Light.2` | `Attack.GreatSword.Light.3` | `Attack.GreatSword.Overhead` |
| `Attack.GreatSword.Light.3` | *(none)* | `Attack.GreatSword.Overhead` |
| `Attack.GreatSword.Overhead` | `Attack.GreatSword.Rising` | `Attack.GreatSword.Overhead` |
| `Attack.GreatSword.Charged.Level1` | `Attack.GreatSword.Rising` | `Attack.GreatSword.Overhead` |
| `Attack.GreatSword.Charged.Level2` | `Attack.GreatSword.Rising` | `Attack.GreatSword.Overhead` |
| `Attack.GreatSword.Charged.Level3` | `Attack.GreatSword.Rising` | `Attack.GreatSword.Overhead` |
| `Attack.GreatSword.Rising` | `Attack.GreatSword.Light.1` | `Attack.GreatSword.Overhead` |

**Design read:** heavy always resets you into the charge. That is the Great Sword identity — every branch offers the same question, *do I commit to a charge or keep chipping?*

### 2.4 Charge Level Resolution

`Overhead` is the only attack with `bIsChargeAttack == true`. Charge level is resolved on release from elapsed frames in `Charging`:

| Held frames (60fps) | Resolves to | Notes |
|---|---|---|
| 0 – 19 | `Attack.GreatSword.Overhead` | Uncharged tap, the base move |
| 20 – 64 | `Attack.GreatSword.Charged.Level1` | |
| 65 – 109 | `Attack.GreatSword.Charged.Level2` | Sweet spot, audio cue at frame 65 |
| 110 – 139 | `Attack.GreatSword.Charged.Level3` | Second audio cue at frame 110 |
| 140+ | `Attack.GreatSword.Charged.Level3` with `MotionValue × 0.6` | Overcharge fumble |

Two audio/VFX cues at 65 and 110 are the entire teaching mechanism for this weapon. Budget them as gameplay, not polish.

---

## 3. `FMHAttackData` Schema

Module: `MHCore`. File: `MHCore/Public/Combat/MHAttackData.h`.

```cpp
#pragma once

#include "CoreMinimal.h"
#include "Engine/DataTable.h"
#include "GameplayTagContainer.h"
#include "MHAttackData.generated.h"

class UAnimMontage;

UENUM(BlueprintType)
enum class EMHLaunchType : uint8
{
    None       = 0 UMETA(DisplayName = "None"),
    Flinch     = 1 UMETA(DisplayName = "Flinch - small hitch, no displacement"),
    Knockback  = 2 UMETA(DisplayName = "Knockback - pushed along hit normal"),
    Trip       = 3 UMETA(DisplayName = "Trip - legs, drops to ground"),
    Launch     = 4 UMETA(DisplayName = "Launch - vertical impulse"),
    Stagger    = 5 UMETA(DisplayName = "Stagger - full interrupt, long recovery")
};

USTRUCT(BlueprintType)
struct MHCORE_API FMHAttackData : public FTableRowBase
{
    GENERATED_BODY()

    // --- Identity ---------------------------------------------------------

    /** Unique. Must exist under Attack.<WeaponClass>.* in the tag table. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Identity",
        meta = (Categories = "Attack"))
    FGameplayTag AttackTag;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Identity")
    TSoftObjectPtr<UAnimMontage> Montage;

    /** Section within Montage. NAME_None plays from the start. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Identity")
    FName MontageSection = NAME_None;

    // --- Damage -----------------------------------------------------------

    /** Percentage of WeaponAttack applied. 100 = full weapon attack. See 10_Combat.md section 6. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Damage",
        meta = (ClampMin = "0.0", UIMin = "0.0", UIMax = "200.0"))
    float MotionValue = 50.f;

    /** Scales accumulation toward part-break thresholds. Independent of raw damage. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Damage",
        meta = (ClampMin = "0.0"))
    float PartDamageMultiplier = 1.0f;

    /** Stun/KO accumulation. Non-zero only for blunt impacts. MVP: zero for all GS attacks. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Damage",
        meta = (ClampMin = "0.0"))
    float StunValue = 0.f;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Damage")
    EMHLaunchType LaunchType = EMHLaunchType::Flinch;

    // --- Cost -------------------------------------------------------------

    /** Deducted once, on entering Active. See section 8 for why this is 0 for the GS light chain. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Cost",
        meta = (ClampMin = "0.0"))
    float StaminaCost = 0.f;

    /** Sharpness units consumed per landed hit. 0 on whiff. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Cost",
        meta = (ClampMin = "0"))
    int32 SharpnessCost = 1;

    // --- Frame data (authored at 60fps) -----------------------------------

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Frames",
        meta = (ClampMin = "0"))
    int32 WindupEndFrame = 12;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Frames",
        meta = (ClampMin = "0"))
    int32 ActiveEndFrame = 20;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Frames",
        meta = (ClampMin = "0"))
    int32 RecoveryEndFrame = 60;

    /** Frame within Recovery from which a buffered input executes. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Frames",
        meta = (ClampMin = "0"))
    int32 CancelWindowStartFrame = 34;

    /** Last frame a buffered input may execute. Beyond this, fall through to Idle. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Frames",
        meta = (ClampMin = "0"))
    int32 CancelWindowEndFrame = 58;

    /** Frame from which input is recorded into PendingAttackTag. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Frames",
        meta = (ClampMin = "0"))
    int32 BufferWindowStartFrame = 12;

    /** Frame from which a dodge may interrupt. Usually earlier than CancelWindowStartFrame. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Frames",
        meta = (ClampMin = "0"))
    int32 DodgeCancelFrame = 30;

    // --- Combo graph ------------------------------------------------------

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Combo",
        meta = (Categories = "Attack"))
    FGameplayTag NextAttackTagOnLight;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Combo",
        meta = (Categories = "Attack"))
    FGameplayTag NextAttackTagOnHeavy;

    // --- Charge -----------------------------------------------------------

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Charge")
    bool bIsChargeAttack = false;

    /** Stamina per second drained while in Charging. Ignored if bIsChargeAttack is false. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Charge",
        meta = (EditCondition = "bIsChargeAttack", ClampMin = "0.0"))
    float ChargeStaminaDrainPerSecond = 6.f;

    // --- Hit detection ----------------------------------------------------

    /** Socket on the weapon mesh at the base of the blade. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Trace")
    FName HitboxSocketName = TEXT("WeaponBase");

    /** Socket at the tip. Trace sweeps the capsule between Base and Tip. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Trace")
    FName HitboxTipSocketName = TEXT("WeaponTip");

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Trace",
        meta = (ClampMin = "1.0"))
    float TraceRadius = 18.f;

    /** Interpolated sub-steps between last frame's and this frame's transform. See section 4. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Trace",
        meta = (ClampMin = "1", ClampMax = "16"))
    int32 TraceSubsteps = 4;

    // --- Feel -------------------------------------------------------------

    /** Seconds the montage is paused on a landed hit. Section 7. */
    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Feel",
        meta = (ClampMin = "0.0", ClampMax = "0.5"))
    float HitStopDuration = 0.06f;

    UPROPERTY(EditDefaultsOnly, BlueprintReadOnly, Category = "MH|Combat|Feel",
        meta = (ClampMin = "0.0"))
    float CameraShakeScale = 1.0f;

    // --- Helpers ----------------------------------------------------------

    static constexpr float FrameToSeconds(int32 Frame) { return Frame / 60.f; }

    bool IsValidData() const
    {
        return AttackTag.IsValid()
            && WindupEndFrame < ActiveEndFrame
            && ActiveEndFrame <= RecoveryEndFrame
            && CancelWindowStartFrame < CancelWindowEndFrame
            && CancelWindowEndFrame <= RecoveryEndFrame
            && BufferWindowStartFrame <= CancelWindowStartFrame;
    }
};
```

**On `TSoftObjectPtr<UAnimMontage>`:** the data table lives in `MHCore` and must not hard-reference animation assets, or loading a data table drags the entire animation set into memory. Async-load the montage on moveset equip.

**On `IsValidData()`:** call it in a commandlet or an editor validator over every row. Getting `CancelWindowStart > CancelWindowEnd` past a designer edit produces a combo that silently never chains, and you will spend an evening on it.

---

## 4. Hit Detection Algorithm

### 4.1 Why Not a Point Trace

The Great Sword tip travels roughly 3.5 metres of arc in the ~8 frames of an Active window. At 60fps that is ~44cm of travel between ticks. A monster leg is ~60cm wide, so a single-point trace per tick *mostly* works — until the framerate dips to 30, travel doubles to ~88cm, and the blade teleports straight through the leg. The bug then presents as "hits sometimes don't register," which is unfalsifiable from the player's side and miserable to debug.

Sweep between last frame's transform and this frame's transform, and the problem does not exist at any framerate.

### 4.2 Algorithm

```
ON ENTER Active:
    AlreadyHitActors.Empty()
    PrevBase = Weapon->GetSocketLocation(HitboxSocketName)
    PrevTip  = Weapon->GetSocketLocation(HitboxTipSocketName)
    bTraceActive = true

EACH TICK WHILE bTraceActive:
    CurrBase = Weapon->GetSocketLocation(HitboxSocketName)
    CurrTip  = Weapon->GetSocketLocation(HitboxTipSocketName)

    FOR i IN 1..TraceSubsteps:
        Alpha    = i / TraceSubsteps
        StepBase = Lerp(PrevBase, CurrBase, Alpha)
        StepTip  = Lerp(PrevTip,  CurrTip,  Alpha)

        // Capsule swept along the blade axis, from base to tip
        SweepMultiByChannel(
            Hits,
            StepBase, StepTip,
            RotationFromAxis(StepTip - StepBase),
            ECC_MHWeapon,
            FCollisionShape::MakeCapsule(TraceRadius, (StepTip - StepBase).Size() * 0.5),
            QueryParams (ignore self, ignore owner)
        )

        FOR Hit IN Hits:
            IF Hit.GetActor() IN AlreadyHitActors: CONTINUE
            IF NOT Hit.GetActor()->Implements<IMHDamageable>(): CONTINUE

            AlreadyHitActors.Add(Hit.GetActor())
            ResolveHit(Hit)          // section 6
            ApplyHitStop(AttackData.HitStopDuration)   // section 7
            SpawnImpactFX(Hit)

    PrevBase = CurrBase
    PrevTip  = CurrTip

ON EXIT Active:
    bTraceActive = false
```

### 4.3 Notes

- **`AlreadyHitActors` is per-Active-window, not per-attack.** Cleared on every entry to `Active`. A three-hit combo hits the monster three times because it enters `Active` three times.
- **Two sockets, not one.** A capsule from base to tip means the whole blade has presence. A single-socket sphere at the tip means the middle of the blade passes through the monster.
- **Substeps run on the *interpolated socket transform*, not on physics sub-ticks.** This is an approximation — the true blade path is an arc, and lerping chords it. Four substeps over a 44cm frame delta gives 11cm chord error at worst, well inside `TraceRadius`.
- **Dedicated trace channel `ECC_MHWeapon`.** Monster part colliders respond to it; world geometry ignores it. Do not trace against `ECC_Pawn` and filter afterward.
- **The Active window is driven by an `UAnimNotifyState`,** not an `UAnimNotify`. `NotifyBegin` sets `bTraceActive`, `NotifyTick` is available if you prefer driving traces from the notify rather than the component, `NotifyEnd` clears it. A point `UAnimNotify` fires once and can be skipped entirely if a frame is long enough — the exact failure mode this whole section exists to prevent.
- **Debug draw behind `mh.Combat.DrawTraces`,** a cvar, on from day one.

---

## 5. Input Buffering Algorithm

### 5.1 State

```cpp
FGameplayTag PendingAttackTag;   // what was requested
float        PendingInputTime;   // world seconds when recorded
bool         bPendingWasHeavy;   // which button, for graph lookup

static constexpr float BufferLifetimeSeconds = 0.4f;  // 24 frames @ 60fps
```

### 5.2 Algorithm

```
ON ATTACK INPUT (Light or Heavy):

    IF State == Idle:
        Tag = Heavy ? Attack.GreatSword.Overhead : Attack.GreatSword.Light.1
        StartAttack(Tag)
        RETURN

    IF State IN (Windup, Active, Charging, Recovery):
        IF CurrentFrame >= AttackData.BufferWindowStartFrame:
            PendingAttackTag  = Heavy ? Current.NextAttackTagOnHeavy
                                      : Current.NextAttackTagOnLight
            PendingInputTime  = World.TimeSeconds
            bPendingWasHeavy  = Heavy
        // Input before BufferWindowStart is discarded, deliberately.
        // Mashing from frame 0 should not queue three attacks.
        RETURN


EACH TICK IN Recovery:

    IF NOT PendingAttackTag.IsValid(): RETURN

    IF World.TimeSeconds - PendingInputTime > BufferLifetimeSeconds:
        PendingAttackTag = Invalid          // expired
        RETURN

    IF CurrentFrame >= AttackData.CancelWindowStartFrame
       AND CurrentFrame <= AttackData.CancelWindowEndFrame:
        Tag = PendingAttackTag
        PendingAttackTag = Invalid          // consume BEFORE starting
        StartAttack(Tag)


ON ENTER Idle:
    PendingAttackTag = Invalid              // never carry a buffer across a full reset
```

### 5.3 Tuning Rationale

**0.4 seconds.** Below ~0.25s players report the game "dropping inputs." Above ~0.5s the character executes attacks the player has mentally abandoned, which reads as unresponsive in a different and worse way. 0.4s is the standard action-game value and there is no reason to be clever here.

**One slot, not a queue.** A later input overwrites an earlier one. Queues let a mashing player bank four attacks and lose control of their character for two seconds — exactly the thing that kills monster-hunting, where disengaging on a tell is the core skill.

**Consume before starting.** `StartAttack` writes new frame data. If you consume after, you can re-read `PendingAttackTag` against the new attack's cancel window on the same tick and double-fire.

---

## 6. Damage Formula

### 6.1 The Equation

```
Raw   = (WeaponAttack × MotionValue / 100) × SharpnessRawMod × (HitzoneRaw / 100) × CritMod

Ele   = (WeaponElement × SharpnessEleMod) × (HitzoneEle / 100)

Final = floor(Raw + Ele)
```

Element is *not* multiplied by motion value or crit. That is deliberate and matches Monster Hunter: it makes elemental damage favour fast weapons and makes Great Sword a raw weapon. Keep it.

### 6.2 Every Term, Sourced

| Term | Type | Source | Key | Owning system |
|---|---|---|---|---|
| `WeaponAttack` | `int32` | `DT_Weapons` | `Weapon.GreatSword.TierN` | Equipment (Week 8) |
| `WeaponElement` | `int32` | `DT_Weapons` | `Weapon.GreatSword.TierN` | Equipment (Week 8) |
| `MotionValue` | `float` | `DT_Attacks_GreatSword` | `AttackTag` | Combat (this doc) |
| `SharpnessRawMod` | `float` | `DT_Sharpness` | `EMHSharpness` | Equipment (Week 8) |
| `SharpnessEleMod` | `float` | `DT_Sharpness` | `EMHSharpness` | Equipment (Week 8) |
| `HitzoneRaw` | `int32` | `DT_Hitzones` | `Monster.Identity.*` + `Monster.Part.*` | Monster (Week 6) |
| `HitzoneEle` | `int32` | `DT_Hitzones` | `Monster.Identity.*` + `Monster.Part.*` | Monster (Week 6) |
| `CritMod` | `float` | computed from `Affinity` on `DT_Weapons` | — | Combat |
| `PartDamageMultiplier` | `float` | `DT_Attacks_GreatSword` | `AttackTag` | Combat (this doc) |

Four systems read this equation. Any change to a column above is a change to the balance of the entire game, and gets a commit message that says so.

### 6.3 `DT_Weapons` — MVP Rows

| Row (tag) | WeaponAttack | Element | ElementType | Affinity | SharpnessMax |
|---|---|---|---|---|---|
| `Weapon.GreatSword.Tier1` | 384 | 0 | None | 0% | Green |
| `Weapon.GreatSword.Tier2` | 480 | 90 | Fire | 5% | Blue |
| `Weapon.GreatSword.Tier3` | 576 | 150 | Fire | 15% | White |

Great Sword class multiplier is already baked into these display values, as in MH. There is no separate class-multiplier term in the equation.

### 6.4 `DT_Sharpness`

| `EMHSharpness` | RawMod | EleMod | Units | Colour |
|---|---|---|---|---|
| `Red` | 0.50 | 0.25 | 40 | `#c02424` |
| `Orange` | 0.75 | 0.50 | 40 | `#d97a1e` |
| `Yellow` | 1.00 | 0.75 | 50 | `#d9c81e` |
| `Green` | 1.05 | 1.00 | 60 | `#3aa63a` |
| `Blue` | 1.20 | 1.0625 | 50 | `#2f6fd0` |
| `White` | 1.32 | 1.15 | 30 | `#e8e8e8` |

`SharpnessCost` from `FMHAttackData` deducts units per landed hit. A whetstone restores to full over its use animation. Sharpness only ever decreases on a *landed* hit — whiffing costs nothing.

Bouncing: if `HitzoneRaw < 25` and `SharpnessRawMod < 1.05`, the attack bounces — no damage, forced `Recovery`, distinct SFX, combo dropped. This is the mechanic that makes sharpening feel necessary, so it ships in the MVP.

### 6.5 `DT_Hitzones` — Primary Monster

| Part tag | HitzoneRaw | HitzoneEle | BreakThreshold | Notes |
|---|---|---|---|---|
| `Monster.Part.Head` | 65 | 30 | 320 | The reward zone. Charge here. |
| `Monster.Part.Body` | 40 | 20 | — | Safe default, unbreakable |
| `Monster.Part.Tail` | 45 | 25 | 280 | Severable → extra carve |
| `Monster.Part.Wing` | 35 | 30 | 200 | Elementally soft |
| `Monster.Part.Leg` | 30 | 15 | 240 | Break → trip, `EMHLaunchType::Trip` |

Enraged phase (`Monster.Phase.Rage`) applies a flat ×0.9 to every `HitzoneRaw`. One number, one place, easily tuned.

### 6.6 Crit

```
Roll = FMath::FRand()

Affinity > 0:  CritMod = (Roll < Affinity)      ? 1.25 : 1.00
Affinity < 0:  CritMod = (Roll < |Affinity|)    ? 0.75 : 1.00
Affinity == 0: CritMod = 1.00
```

Roll once per landed hit, not once per attack. Multi-hit attacks crit independently.

### 6.7 Worked Example — Sanity Check

True Charged Slash, Tier 3 weapon, sharp, to the head, no crit:

```
WeaponAttack     = 576
MotionValue      = 110
SharpnessRawMod  = 1.32   (White)
HitzoneRaw       = 65
CritMod          = 1.00

Raw = (576 × 110/100) × 1.32 × (65/100) × 1.00
    = 633.6 × 1.32 × 0.65
    = 543.6

WeaponElement    = 150
SharpnessEleMod  = 1.15
HitzoneEle       = 30

Ele = (150 × 1.15) × 0.30
    = 51.75

Final = floor(543.6 + 51.75) = 595
```

Against Tier 1, uncharged Wide Slash, to the body:

```
Raw = (384 × 45/100) × 1.05 × (40/100) = 72.6
Ele = 0
Final = 72
```

**The 8× spread between those two numbers is the game.** Positioning and commitment are worth an order of magnitude, and the monster's health pool must be tuned assuming the player finds the head. Target monster HP: **4200**. That is roughly 55 well-placed True Charges or ~7 minutes of competent play, which is the right length for a vertical slice hunt.

---

## 7. Hit-Stop

### 7.1 The Decision

**Hit-stop pauses the attacker's montage and the victim's montage independently. It never touches global time dilation.**

Rationale: the monster's AI, its Behavior Tree, its movement, and its own attack timers all run on world time. Dilating world time to sell a player hit desynchronises the monster's animation from the AI state that drives it, and you get a monster that visibly stutters mid-charge and then teleports to catch up. Once this is in, it is nearly impossible to remove — every AI timing value will have been tuned around the stutter.

### 7.2 Implementation

```
ApplyHitStop(Duration):
    // Attacker
    AttackerMesh->GetAnimInstance()->Montage_SetPlayRate(CurrentMontage, 0.f)
    SetTimer(Duration) -> Montage_SetPlayRate(CurrentMontage, 1.f)

    // Victim — 60% duration, so the monster recovers first and the
    // player's frame advantage is real rather than cosmetic
    VictimMesh->GetAnimInstance()->Montage_SetPlayRate(VictimMontage, 0.f)
    SetTimer(Duration * 0.6) -> Montage_SetPlayRate(VictimMontage, 1.f)
```

The combat state machine's frame counter also pauses during hit-stop. If it does not, cancel windows shift by the hit-stop duration and land-vs-whiff produce different combo timings.

### 7.3 Budget

| Attack tier | HitStopDuration |
|---|---|
| Light chain (1–3) | 0.05s (3 frames) |
| Overhead, Rising | 0.06s |
| Charged L1 | 0.08s |
| Charged L2 | 0.10s |
| Charged L3 (True) | 0.15s (9 frames) |
| Bounce | 0.12s + camera shake, no damage |

---

## 8. Stamina Model

### 8.1 Constants

| Parameter | Value | Notes |
|---|---|---|
| `MaxStamina` | 100.0 | Fixed for MVP. Rations/upgrades out of scope. |
| `RegenRatePerSecond` | 25.0 | Full refill from empty in 4s |
| `RegenDelaySeconds` | 0.4 | After the last stamina-consuming action ends |
| `ExhaustedRegenDelay` | 1.2 | Applies while `State.Player.Exhausted` |
| `ExhaustedThreshold` | 0.0 | Enter exhaustion when stamina hits exactly 0 |
| `ExhaustionRecoveryThreshold` | 30.0 | Leave `State.Player.Exhausted` at 30 stamina |

### 8.2 Drain

| Action | Cost | Type |
|---|---|---|
| Sprint | 10.0 / second | Continuous |
| Dodge roll (sheathed) | 15.0 | Instant |
| Dodge hop (unsheathed) | 12.0 | Instant |
| Charge hold (`Charging` state) | 6.0 / second | Continuous |
| `Attack.GreatSword.Light.1/2/3` | 0.0 | — |
| `Attack.GreatSword.Overhead` | 0.0 | — |
| `Attack.GreatSword.Charged.Level1/2/3` | 0.0 on release | — |
| `Attack.GreatSword.Rising` | 0.0 | — |
| Carve | 0.0 | — |
| Sharpen | 0.0 | — |

### 8.3 Why Swings Cost Zero

This is a deliberate deviation worth stating plainly, because "stamina cost per attack" looks like an obvious feature and is a trap.

In Monster Hunter, swings are free. Commitment comes from *animation length* — a Great Sword recovery is 60 frames and you cannot cancel it, which is a far harsher cost than a stamina bar. Charging swings on top of that double-taxes the same decision, and the practical result is that players stop charging, which deletes the weapon's identity.

Stamina's job here is to gate *mobility* — sprinting to close distance, dodging to survive. That creates the real tension: spend stamina repositioning, or hold it in reserve to escape the next tell. Charge hold drains because holding a charge while the monster winds up *should* cost you your escape option. That single number is what makes True Charge frightening to commit to.

`FMHAttackData::StaminaCost` still exists and is honoured by the state machine. Great Sword rows are simply zero. A hypothetical Dual Blades demon mode would use it.

### 8.4 Exhaustion

While `State.Player.Exhausted`:

- Sprint unavailable.
- Dodge unavailable. **Attacks remain available.** Exhaustion must not mean total helplessness while a monster is mid-charge — that is not difficulty, it is a controller-throwing moment.
- Charge holding is capped at Level 1.
- Regen delay is 1.2s instead of 0.4s.
- Desaturation vignette + audible heavy breathing. The player must know without reading the bar.

Exit at 30 stamina, not at 1. Hysteresis prevents flickering in and out of the state at the boundary.

### 8.5 Regen Interaction

Regen delay restarts on any stamina-consuming action *ending*, not starting. Holding sprint for 3 seconds means regen begins 0.4s after release, not 0.4s after the sprint began.

Regen ticks during `Windup`, `Active`, and `Recovery` — attacking does not block regen. It is suspended during `Charging`, where drain is active.

---

## 9. Dodge Model

Great Sword has two evades depending on weapon state, matching MH. Both are data rows in `DT_Dodges`.

### 9.1 Numbers

| Parameter | Sheathed Roll | Unsheathed Hop |
|---|---|---|
| Total duration | 40 frames (0.667s) | 30 frames (0.500s) |
| Distance | 500 uu (5m) | 220 uu (2.2m) |
| i-frame start | frame 4 | frame 3 |
| i-frame end | frame 13 | frame 12 |
| i-frame count | **10 frames (0.167s)** | **10 frames (0.167s)** |
| Stamina cost | 15.0 | 12.0 |
| Attack-cancellable from | frame 25 | frame 18 |
| Dodge-chainable from | frame 30 | frame 22 |
| Movement source | Root motion | Root motion |

Ten i-frames at both weapon states is intentional. Advantage comes from *distance and recovery*, not from invulnerability duration — otherwise players learn to fish for i-frames instead of learning to read tells.

### 9.2 i-Frame Implementation

`State.Player.Dodging.Invulnerable` is granted at the i-frame start and removed at i-frame end, driven by an `UAnimNotifyState` on the dodge montage — same mechanism as attack hitboxes, so the two systems share a debug view.

`UMHHealthComponent::ApplyDamage` checks for the tag and returns early. **It does not disable collision.** Collision changes cause the player to fall through the world or get pushed into geometry; a tag check is a boolean and cannot break physics.

### 9.3 Cancel Windows Into Dodge

| From state | Dodge allowed from | Rationale |
|---|---|---|
| `Idle` | Immediately | — |
| `Windup` | Frame 1 | Last-instant escape; the swing has not started |
| `Charging` | Any frame | Bailing out of a charge is a core GS decision |
| `Active` | **Never** | The commitment window. This is the weapon. |
| `Recovery` | `DodgeCancelFrame` (per-row, 24–34) | |
| `Dodge` | Frame 30 / 22 | Chained rolls, stamina permitting |

The `Active`-never rule is the single most important line in this document for weapon feel. Every other cost can be tuned; if the player can dodge out of an active swing, the Great Sword is not a Great Sword.

### 9.4 Dodge Cancel Frames Per Attack

| Attack | `RecoveryEndFrame` | `DodgeCancelFrame` | Vulnerable window |
|---|---|---|---|
| `Light.1` | 44 | 24 | 24 frames |
| `Light.2` | 48 | 26 | 26 frames |
| `Light.3` | 60 | 32 | 32 frames |
| `Overhead` | 72 | 30 | 30 frames |
| `Charged.Level1` | 76 | 34 | 34 frames |
| `Charged.Level2` | 84 | 38 | 38 frames |
| `Charged.Level3` | 96 | 44 | **44 frames (0.73s)** |
| `Rising` | 52 | 28 | 28 frames |

Vulnerable window = frames from swing start until a dodge becomes available. True Charge leaves you helpless for nearly three-quarters of a second. That is the price of 595 damage.

---

## 10. Complete `DT_Attacks_GreatSword`

All eight rows, every authored field. This table goes straight into the editor.

| AttackTag | MV | Stam | Windup | ActiveEnd | RecovEnd | BufStart | CancelStart | CancelEnd | DodgeCancel | NextLight | NextHeavy | HitStop | Launch | PartMult | Sharp |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `Light.1` | 45 | 0 | 8 | 15 | 44 | 8 | 24 | 42 | 24 | `Light.2` | `Overhead` | 0.05 | Flinch | 1.0 | 1 |
| `Light.2` | 52 | 0 | 9 | 17 | 48 | 9 | 26 | 46 | 26 | `Light.3` | `Overhead` | 0.05 | Flinch | 1.0 | 1 |
| `Light.3` | 68 | 0 | 12 | 22 | 60 | 12 | 34 | 58 | 32 | *(none)* | `Overhead` | 0.05 | Knockback | 1.2 | 1 |
| `Overhead` | 55 | 0 | 14 | 22 | 72 | 14 | 38 | 66 | 30 | `Rising` | `Overhead` | 0.06 | Knockback | 1.3 | 1 |
| `Charged.Level1` | 72 | 0 | 10 | 20 | 76 | 10 | 40 | 70 | 34 | `Rising` | `Overhead` | 0.08 | Knockback | 1.4 | 2 |
| `Charged.Level2` | 88 | 0 | 12 | 24 | 84 | 12 | 46 | 78 | 38 | `Rising` | `Overhead` | 0.10 | Stagger | 1.6 | 2 |
| `Charged.Level3` | 110 | 0 | 16 | 30 | 96 | 16 | 54 | 90 | 44 | `Rising` | `Overhead` | 0.15 | Stagger | 2.0 | 3 |
| `Rising` | 62 | 0 | 10 | 19 | 52 | 10 | 28 | 50 | 28 | `Light.1` | `Overhead` | 0.06 | Launch | 1.1 | 1 |

All rows share `HitboxSocketName = WeaponBase`, `HitboxTipSocketName = WeaponTip`, `TraceRadius = 18`, `TraceSubsteps = 4`. `bIsChargeAttack = true` on `Overhead` only.

Frame counts are targets for animation. When montages come in Week 3, the montages conform to this table, not the reverse — otherwise the design in this document is fiction.

---

## 11. Appendix — Schema Generalisation Check (Sword & Shield, paper only)

**Not implemented. Not in scope.** This exists solely to confirm `FMHAttackData` is not secretly Great-Sword-shaped.

Sword & Shield needs 12 moves: Chop, Slash, Return Stroke, Lateral Slash, Rising Slash, Shield Bash ×2, Backstep, Falling Bash, Shield Attack combo, and a Perfect Rush chain. Mapping it against the schema:

| Requirement | Schema handles it? |
|---|---|
| 12 attacks, dense combo graph | Yes — two "next" columns per row express any digraph |
| Item use with weapon drawn | No — separate system, not an attack |
| Shield block (hold, not press) | **No.** Blocking is a state with damage reduction and a guard meter, not an attack row. Correct outcome: it does not belong here. |
| Blunt shield attacks dealing KO | Yes — `StunValue`, present and zero for all GS rows |
| Multi-hit Perfect Rush | **Gap.** Two Active windows in one montage needs `TArray<FIntPoint> ActiveWindows` instead of a single `ActiveEndFrame`. |
| Fast, low-commitment cancels | Yes — frame fields are per-row |
| Elemental scaling favouring SnS | Yes — the formula already keeps element off motion value |

**One real gap: multi-hit attacks.** The fix is to replace `ActiveEndFrame` with a `TArray<FIntPoint>` of `(Start, End)` windows and clear `AlreadyHitActors` on each window entry rather than each `Active` entry.

**Decision: do not change it now.** Great Sword has no multi-hit attacks, the change is contained to two files and the trace loop, and speculative generality on day 2 of a ten-week solo project is how vertical slices die. Logged in `Docs/99_Backlog.md` as *"Multi-window Active for multi-hit attacks — required before any second weapon class."* Everything else generalises cleanly, which is the answer the stretch goal was looking for.

---

## 12. End-of-Day Checklist

- [x] State machine diagram complete, every transition labelled — §1.2, §1.3
- [x] Combo graph drawn — §2.2, expressed as data in §2.3
- [x] `FMHAttackData` field list finalised — §3, compiling-quality header
- [x] Damage equation written, every term sourced to a table — §6.1, §6.2
- [x] Stamina numbers are numbers — §8.1, §8.2
- [x] Dodge numbers are numbers — §9.1
- [x] Hit detection algorithm documented with rationale — §4
- [x] Buffer algorithm documented with rationale — §5
- [x] Hit-stop decision recorded — §7.1
- [x] Stretch goal: schema generalisation checked on paper — §11

**Commit:** `docs(combat): day 2 - combat system design, damage formula, GS moveset`
**Tag:** `day-02`

---

## 13. Open Items Carried Forward

| Item | Owed by | Depends on |
|---|---|---|
| Monster HP of 4200 is a first estimate | Week 6 | Real fight pacing |
| `DT_Weapons` numbers assume 3 upgrade tiers | Week 8 | Crafting cost curve |
| Camera shake scale values | Week 9 | Camera system |
| Multi-window Active for multi-hit attacks | Post-MVP | Second weapon class |
| Guard/block system | Out of scope | — |
