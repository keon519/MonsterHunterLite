# 30 — Region Architecture & Persistence

**Project:** MonsterHunterSlice · UE 5.6 · C++
**Day:** 4 (Week 1 — Design)
**Status:** Design-complete. No code written yet; implementation lands Week 4.
**Depends on:** `20_MonsterAI.md` (monster runtime state model, patrol weights, part list), `01_Architecture.md` (subsystem scoping), `02_Conventions.md` (naming, tags).
**Blocks:** Week 4 (streaming implementation), Week 5–6 (hunt loop, capture).

---

## 0. Naming correction (read this first)

The production plan refers to `URegionSubsystem`. Per `02_Conventions.md`, all project types carry the `MH` infix. **The class is `UMHRegionSubsystem`.** Every reference in this document uses the corrected name. If you see `URegionSubsystem` anywhere in the plan documents, it means `UMHRegionSubsystem`.

---

## 1. Region Graph

### 1.1 Topology

Five regions. Five edges. All edges bidirectional.

```mermaid
graph LR
    BC[Base Camp]
    FO[Forest]
    RI[River]
    CL[Cliffside]
    DE[Monster Den]

    BC <--> FO
    FO <--> RI
    FO <--> CL
    RI <--> CL
    CL <--> DE
```

ASCII, for the terminal:

```
                    +-----------+
                    | Base Camp |
                    +-----------+
                          |  25s
                          |
                    +-----------+
              30s   |  Forest   |   35s
        +-----------+-----------+-----------+
        |                                   |
  +-----------+                       +-----------+
  |   River   |----------30s----------| Cliffside |
  +-----------+                       +-----------+
                                            |  40s
                                            |
                                      +-----------+
                                      |  Monster  |
                                      |    Den    |
                                      +-----------+
```

### 1.2 Edge table

| Edge | Direction | Player travel (s) | Monster traversal cost (s) | Notes |
|---|---|---|---|---|
| Base Camp ↔ Forest | Bidirectional | 25 | — | Monster may never traverse. |
| Forest ↔ River | Bidirectional | 30 | 30 | Widest, most open transition. |
| Forest ↔ Cliffside | Bidirectional | 35 | 40 | Vertical climb; slowest forest exit. |
| River ↔ Cliffside | Bidirectional | 30 | 35 | The loop edge. Makes cutoff pursuit possible. |
| Cliffside ↔ Monster Den | Bidirectional | 40 | 25 | Monster's home run — it moves this edge fast. |

**Travel time is the design target for the physical geometry of the connecting path**, measured as sprint-time from the region's centre to the transition volume. It is *not* a loading delay. Use it in Week 4 when blocking out levels: if the Forest→Cliffside walk takes 12 seconds instead of 35, the map is too small and the hunt will feel like a corridor.

**Monster traversal cost** is used by the offsite simulator (§9) as the time the monster spends "in transit" before its region flips. It is deliberately not symmetric with player time — the monster flies.

### 1.3 Adjacency, as authored data

Stored as `DT_RegionGraph`, row struct `FMHRegionLinkRow`:

| RowName | FromRegion | ToRegion | PlayerTravelSeconds | MonsterTraversalSeconds | bMonsterPermitted |
|---|---|---|---|---|---|
| BaseCamp_Forest | `Region.BaseCamp` | `Region.Forest` | 25 | 0 | false |
| Forest_BaseCamp | `Region.Forest` | `Region.BaseCamp` | 25 | 0 | false |
| Forest_River | `Region.Forest` | `Region.River` | 30 | 30 | true |
| River_Forest | `Region.River` | `Region.Forest` | 30 | 30 | true |
| Forest_Cliffside | `Region.Forest` | `Region.Cliffside` | 35 | 40 | true |
| Cliffside_Forest | `Region.Cliffside` | `Region.Forest` | 35 | 40 | true |
| River_Cliffside | `Region.River` | `Region.Cliffside` | 30 | 35 | true |
| Cliffside_River | `Region.Cliffside` | `Region.River` | 30 | 35 | true |
| Cliffside_Den | `Region.Cliffside` | `Region.MonsterDen` | 40 | 25 | true |
| Den_Cliffside | `Region.MonsterDen` | `Region.Cliffside` | 40 | 25 | true |

Directed rows for a bidirectional graph is intentional: it lets one direction be closed later (a one-way drop off the Cliffside into the River, classic MH) without a schema change. Author both directions now; asymmetry is a Week 8 polish lever.

### 1.4 Region properties

| Region | Monster may enter | Is nest | Safe zone | Gathering density | Design role |
|---|---|---|---|---|---|
| Base Camp | **No** | No | **Yes** | None (supply box only) | Prep, restock, quest start/end. Never combat. |
| Forest | Yes | No | No | High | Hub. Every route passes through here or Cliffside. |
| River | Yes | No | No | Medium | Monster drinks here when fatigued. Open sightlines. |
| Cliffside | Yes | No | No | Low | Vertical, hazardous. Chokepoint to the Den. |
| Monster Den | Yes | **Yes** | No | Very low | Sleep/heal site. Where captures happen. |

**Base Camp is a leaf node with exactly one edge.** This is deliberate and load-bearing: the player can always retreat to safety along a known single path, and the monster can never chase them into it. It also means the maximum distance from camp to the Den is 3 hops (Camp→Forest→Cliffside→Den, 100s of travel), which is the pacing spine of the hunt.

### 1.5 Graph invariants (assert these in `UMHRegionSubsystem::Initialize`)

1. The graph is connected — every region reachable from Base Camp.
2. Every edge has a reciprocal row (unless deliberately marked one-way later).
3. Exactly one region has `bIsNest == true`.
4. `Region.BaseCamp` has `bMonsterPermitted == false` on all incident edges.
5. Every region tag in `DT_RegionGraph` has a matching sublevel name in `DT_RegionLevels`.

Failing any of these should `ensureMsgf` and log loudly at startup, not fail silently at runtime. A malformed graph produces a monster that teleports into Base Camp, and you will spend an evening blaming the AI.

---

## 2. Streaming Strategy

### 2.1 The shape

One **persistent level**, `L_Hunt_Persistent`, which contains:

- `AMHRegionManager` (the only actor with a hard reference to the region subsystem's bootstrapping)
- The `PlayerStart`
- Directional light, sky atmosphere, sky light, exponential height fog, post-process volume (unbounded)
- The `AMHZoneTransitionVolume` actors? — **No.** These live in their region sublevels. See §11.3.
- Nothing else. No geometry, no navmesh, no gameplay actors.

Five **streaming sublevels**, one per region, all set to **Blueprint** streaming method (i.e. loaded/unloaded explicitly from code, never by distance):

| Region tag | Sublevel asset | Streaming method | Initially loaded |
|---|---|---|---|
| `Region.BaseCamp` | `L_Region_BaseCamp` | Blueprint | **Yes** |
| `Region.Forest` | `L_Region_Forest` | Blueprint | No |
| `Region.River` | `L_Region_River` | Blueprint | No |
| `Region.Cliffside` | `L_Region_Cliffside` | Blueprint | No |
| `Region.MonsterDen` | `L_Region_Den` | Blueprint | No |

Mapping is authored in `DT_RegionLevels` (RegionTag → `TSoftObjectPtr<UWorld>` + `FName` package name), **not** hardcoded in C++ and **not** derived by string concatenation from the tag. String-built level names fail at cook time in ways that are painful to diagnose.

**Exactly one region sublevel is loaded at any moment.** There is no cross-fade, no adjacency preloading, no "keep the last one warm." Memory ceiling is therefore: persistent + one region, and it is constant regardless of where the player is.

### 2.2 World Partition is DISABLED

**`World Partition is disabled on this project. Do not enable it. This is a design decision, not an oversight.**

Reasons, recorded so future-you does not "fix" this on a slow Tuesday:

1. **The aesthetic is the point.** The target is PS2/PSP-era Monster Hunter — discrete zones with a loading transition. The loading screen is a designed beat: it hides the monster, it creates the "where did it go?" tension, and it lets each zone have its own lighting and audio identity. World Partition's seamless streaming destroys exactly the feeling being built.
2. **Persistence needs a clean boundary.** The entire persistence model (§5) depends on a discrete, observable moment where "the current region unloads." World Partition streams cells continuously with no such moment, so there is no natural point to serialise monster state.
3. **Offsite simulation requires unloaded regions.** The monster is a *simulated abstraction* when the player isn't present (§9). That model only works if regions are definitively loaded or definitively not. Partial cell residency makes "is the monster an actor right now?" ambiguous, and ambiguity there is a bug factory.
4. **Navmesh control.** Static per-sublevel navmesh (§10) is simple, cheap, and buildable ahead of time. World Partition pushes toward runtime-generated nav, which costs CPU and introduces frame hitches on a solo-dev budget with no time to profile it.
5. **Data Layers are not a substitute.** They solve visibility/variant problems, not the memory and lifetime problem being solved here.

If someone (you) ever wants to revisit this: the decision is reversible only before Week 4. After the transition flow and persistence code exist, switching to World Partition is a rewrite of §4, §5, §9, and §10 — realistically a full week. Do not do it inside the 10-week slice.

Concretely, in `DefaultEngine.ini` / project settings:
- World Partition **off** on all five region levels and the persistent level (create them as non-WP levels; converting later is worse than creating correctly).
- `Enable World Composition` — also off. It's the deprecated predecessor and is not needed either.
- Levels are managed through the **Levels** panel on `L_Hunt_Persistent`.

### 2.3 Load/unload primitives

Use the latent engine functions, not the streaming-level object directly:

- `UGameplayStatics::LoadStreamLevel(WorldContext, LevelName, bMakeVisibleAfterLoad=true, bShouldBlockOnLoad=?, FLatentActionInfo)`
- `UGameplayStatics::UnloadStreamLevel(WorldContext, LevelName, FLatentActionInfo, bShouldBlockOnUnload=?)`

`bShouldBlockOnLoad` decision: **true.** Behind a loading screen that is already fully opaque, a blocking load is strictly better than a non-blocking one — it finishes sooner and there is no visible hitch to hide because nothing is visible. Non-blocking loads only make sense when gameplay continues during the load, which it explicitly does not here.

`FLatentActionInfo` requires a `UObject` callback target with a matching UFUNCTION. `UMHRegionSubsystem` is that target; it is a `UGameInstanceSubsystem`, so it outlives the level change and is a safe latent callback target. **A `UWorldSubsystem` or an actor in the unloading level is not** — the callback would fire into a dead object.

```cpp
FLatentActionInfo LatentInfo;
LatentInfo.CallbackTarget    = this;                    // the subsystem
LatentInfo.ExecutionFunction = FName("OnTargetLevelLoaded");
LatentInfo.Linkage           = 0;
LatentInfo.UUID              = ++LatentUUIDCounter;     // must be unique per pending action
```

`UUID` collisions cause silently dropped callbacks. Increment a member counter; never pass a literal.

---

## 3. Naming and Content Layout

```
Content/
  Maps/
    L_Hunt_Persistent.umap
    Regions/
      L_Region_BaseCamp.umap
      L_Region_Forest.umap
      L_Region_River.umap
      L_Region_Cliffside.umap
      L_Region_Den.umap
  Data/
    Regions/
      DT_RegionGraph.uasset
      DT_RegionLevels.uasset
      DT_RegionPatrolWeights.uasset   (authored Day 3, consumed here)
```

Gameplay tags declared this day (add to `Config/Tags/MHRegions.ini`, per `02_Conventions.md` — **declare before use, no ad-hoc tags**):

```
Region.BaseCamp
Region.Forest
Region.River
Region.Cliffside
Region.MonsterDen

Region.State.Loaded
Region.State.Loading
Region.State.Unloading
Region.State.Unloaded

Tracking.Paintball          (stretch, §13)
```

---

## 4. Transition Flow

### 4.1 The sequence

Sixteen steps. Every one of them is a place a bug can live, so they are numbered and each has an owner.

| # | Step | Owner | Notes |
|---|---|---|---|
| 1 | Player capsule overlaps `AMHZoneTransitionVolume`. Volume reads its `TargetRegion` and calls `UMHRegionSubsystem::RequestTransition(TargetRegion)`. | `AMHZoneTransitionVolume` | Volume does *no* logic beyond the call. It is a trigger, not a controller. |
| 2 | Subsystem validates: is a transition already in flight? Is `TargetRegion` adjacent to `CurrentRegion` in `DT_RegionGraph`? If either check fails, log and return `false` immediately. | `UMHRegionSubsystem` | Reentrancy guard is `bTransitionInProgress`. Set it here, clear it at step 16 **and on every failure path**. |
| 3 | Disable player input (`APlayerController::SetIgnoreMoveInput/SetIgnoreLookInput`, or `DisableInput`). Stop the pawn's velocity. Cancel any in-progress montage. | `AMHPlayerController` | Cancel the montage or the player will be mid-Great-Sword-swing when they arrive, and the notify window will fire in the new region. |
| 4 | Broadcast `OnTransitionStarted(FromRegion, TargetRegion)`. Audio, music, and HUD listen here. | `UMHRegionSubsystem` | |
| 5 | Fade out to black over `TransitionFadeOutSeconds = 0.6`. Wait for completion. | `AMHPlayerController` / camera fade | Use `APlayerCameraManager::StartCameraFade(0,1,0.6f,FLinearColor::Black, /*bShouldFadeAudio*/ true, /*bHoldWhenFinished*/ true)`. `bHoldWhenFinished=true` is mandatory — without it the screen pops back mid-load. |
| 6 | Show loading screen widget. | `UMHHUDSubsystem` | Widget is created on the *persistent* level's viewport, so it survives the unload. |
| 7 | **Capture state.** Every persistent actor in the current region pushes its runtime state into `UMHHuntSubsystem`. Monster actor (if present) writes `FMHMonsterRuntimeState`. Trap actors write `FMHTrapRuntimeState`. Gathering nodes write their depleted flags. | `IMHPersistentActor` implementers | See §5.3 for the interface. This is the single most important step in the document. |
| 8 | Unload the current region sublevel: `UnloadStreamLevel(CurrentLevelName, LatentInfo, bShouldBlockOnUnload=true)`. | `UMHRegionSubsystem` | Set region state tag to `Region.State.Unloading`. |
| 9 | On unload complete: `GEngine->ForceGarbageCollection(true)` — optional but recommended, and cheap while the screen is black. | `UMHRegionSubsystem` | This is the *only* place a forced GC is acceptable in this project. |
| 10 | Load the target sublevel: `LoadStreamLevel(TargetLevelName, bMakeVisibleAfterLoad=true, bShouldBlockOnLoad=true, LatentInfo)`. | `UMHRegionSubsystem` | Unload strictly before load. See §4.3. |
| 11 | On load complete: set `CurrentRegion = TargetRegion`, region state tag `Region.State.Loaded`. Iterate `AMHRegionSpawnPoint` actors in the newly loaded level; find the one whose `EntryFromRegion == FromRegion`. Fall back to the one tagged `Region.Any` if no exact match. | `UMHRegionSubsystem` | Missing spawn point → `ensureMsgf` and use the level's `PlayerStart`. Never silently drop the player at world origin. |
| 12 | Teleport the player pawn to the spawn point transform. Use `SetActorLocationAndRotation(..., /*bSweep*/ false, nullptr, ETeleportType::TeleportPhysics)` and also set the controller's control rotation. | `UMHRegionSubsystem` | `TeleportPhysics` prevents the capsule from interpolating across the map and triggering overlaps along the way. Setting control rotation separately is required or the camera keeps the old facing. |
| 13 | **Restore actors.** Ask `UMHHuntSubsystem`: does the monster belong in this region? If yes, spawn `AMHMonster` at `LocationInRegion` and call `PullStateFromSubsystem()`. Same for any trap that was left in this region. Same for depleted gathering nodes. | `UMHHuntSubsystem` | Monster spawn is deferred (`SpawnActorDeferred` → apply state → `FinishSpawning`) so the AI never ticks one frame with default values. |
| 14 | Rebuild/verify navigation. With static nav data this is a no-op check that `UNavigationSystemV1` has registered the sublevel's nav data. Only if the check fails do we call a rebuild. | `UMHRegionSubsystem` | See §10.4. If a rebuild is ever actually needed at runtime, that's a content bug — log it as an error, not a warning. |
| 15 | Hide loading screen. Fade in over `TransitionFadeInSeconds = 0.8`. Broadcast `OnTransitionCompleted(TargetRegion)`. | `UMHRegionSubsystem` / HUD | Fade in is slower than fade out; arriving somewhere should feel gentler than leaving. |
| 16 | Re-enable player input. Clear `bTransitionInProgress`. Reset `TimeSinceLastRegionChange` bookkeeping for the *player*. | `AMHPlayerController` | |

Total budget for steps 5–15: **target under 3.0 seconds** on the dev machine. If it exceeds 5 seconds, the region is too heavy for the slice — cut geometry, don't optimise streaming.

### 4.2 Failure handling

Every failure path must clear `bTransitionInProgress` and re-enable input. The worst possible bug in this system is a soft-lock where the player is fade-to-black with input disabled forever.

| Failure | Response |
|---|---|
| Target region not adjacent | Reject at step 2. Log warning. No visual change. |
| Transition already in flight | Reject at step 2 silently (this fires constantly from overlap spam). |
| Target sublevel fails to load | Abort, reload the *source* region, restore player to the transition volume's spawn point, fade in. Log error. |
| No matching spawn point | Use `Region.Any` fallback, then `PlayerStart`, then world origin + `ensure`. Continue the transition. |
| Monster restore fails | Continue the transition without the monster. Mark `FMHMonsterRuntimeState.bIsValid = false` and log error. Never block the player's transition on the monster. |
| Watchdog | A 15-second timer started at step 2. If the transition hasn't reached step 16, force-complete: fade in, enable input, log error with the last completed step number. |

The watchdog is not optional. Latent actions dropping their callback is the single most common streaming failure mode, and without a watchdog it presents as a frozen black screen with no log output.

### 4.3 Why unload before load

Loading the target region before unloading the current one — to "avoid a hitch" — is a trap:

- **Memory doubles.** Two full regions plus persistent resident simultaneously. On a machine that's already running the editor, this is where you meet the OOM killer.
- **It doesn't remove the hitch.** The hitch comes from GC and render-resource creation, both of which still happen; you've only moved when.
- **Actor name collisions.** Two loaded levels can contain actors with conflicting names and, worse, two `NavMeshBoundsVolume`s with overlapping-in-worldspace nav data. The nav system will happily merge them and the monster will path into geometry that isn't there any more.
- **It breaks the persistence contract.** Step 7 assumes exactly one region's worth of persistent actors are alive when state is captured.

**The screen is already black. Embrace the loading screen — it is the aesthetic you asked for.**

---

## 5. Persistence Ownership

### 5.1 The rule

> **`UMHHuntSubsystem : UGameInstanceSubsystem` owns all runtime hunt state. Actors are *views* onto that state. On spawn, a monster actor pulls from the subsystem; on despawn, it pushes back. The actor never owns the truth.**

Say it again in the form you'll need at 2am in Week 6:

> **If a value must survive a region unload, it lives in `UMHHuntSubsystem` and nowhere else. If an actor holds it, the actor holds a copy, and that copy is stale the instant the actor is destroyed.**

### 5.2 Why GameInstance and not World

`UWorldSubsystem` is destroyed and recreated on level travel. `UGameInstanceSubsystem` lives for the entire game session, across every `OpenLevel`, seamless travel, and streaming operation.

Region streaming *alone* would not destroy a world subsystem — sublevel streaming doesn't change the persistent world. But:

1. Returning to a main menu and starting a new hunt does.
2. `ServerTravel` / `OpenLevel` for quest restart does.
3. PIE session boundaries do, and you will be testing in PIE constantly.

The cost of choosing GameInstance when World would have sufficed is zero. The cost of choosing World when GameInstance was needed is, per the production plan, two days. **All subsystems in this project are GameInstance-scoped** (`01_Architecture.md`), and this is the case that motivated the rule.

`UMHRegionSubsystem` is likewise a `UGameInstanceSubsystem` — it must be, because it is the latent-action callback target across a level unload (§2.3).

### 5.3 The persistence interface

```cpp
UINTERFACE(MinimalAPI, BlueprintType)
class UMHPersistentActor : public UInterface
{
    GENERATED_BODY()
};

/**
 * Implemented by any actor whose state must survive a region unload.
 * Contract: PullStateFromSubsystem() is called exactly once, after
 * SpawnActorDeferred and before FinishSpawning. PushStateToSubsystem()
 * is called exactly once, during transition step 7, before unload.
 */
class MHCORE_API IMHPersistentActor
{
    GENERATED_BODY()

public:
    /** Read authoritative state out of UMHHuntSubsystem and apply it to this actor. */
    virtual void PullStateFromSubsystem() = 0;

    /** Write this actor's current state back to UMHHuntSubsystem. Must be idempotent. */
    virtual void PushStateToSubsystem() const = 0;

    /** Stable identity across spawn/despawn cycles. */
    virtual FGameplayTag GetPersistentIdentity() const = 0;
};
```

Implementers in the slice: `AMHMonster`, `AMHTrap_Pitfall`, `AMHTrap_Shock`, `AMHGatherNode`.

Discovery at step 7 is a `TActorIterator<AActor>` over the *current region's level only*, filtered by `Implements<UMHPersistentActor>()`. Do not iterate the whole world — the persistent level's actors are not region-scoped and must not be pushed.

### 5.4 Violations to watch for

Every bug in Weeks 5–6 will trace back to one of these. Grep for them during code review:

- A monster ability caching `CurrentHealth` into a member variable and writing it back after the transition.
- A widget binding directly to `AMHMonster::Health` instead of to the subsystem's delegate. The widget survives the unload; the actor doesn't. Dangling pointer.
- Anything calling `PushStateToSubsystem()` outside step 7 — it's idempotent, but out-of-order pushes overwrite offsite-simulation results.
- A trap actor's remaining duration ticking in `Tick()` with no subsystem write-back, so a pitfall trap resets its timer every time the player re-enters the region.
- `BeginPlay` on the monster doing initialisation that `PullStateFromSubsystem` then overwrites, or worse, *doesn't* overwrite. Use deferred spawn; do not fight `BeginPlay` ordering.

---

## 6. `FMHMonsterRuntimeState`

The heart of the system. This struct is the monster when the monster is not an actor.

```cpp
#pragma once

#include "CoreMinimal.h"
#include "GameplayTagContainer.h"
#include "MHMonsterRuntimeState.generated.h"

/** Per-part accumulated damage and break flags. Keyed by Part tag in the owning map. */
USTRUCT(BlueprintType)
struct MHCORE_API FMHPartRuntimeState
{
    GENERATED_BODY()

    /** Total damage dealt to this part since the hunt began. Compared against DT_MonsterParts thresholds. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Part")
    float AccumulatedDamage = 0.f;

    /** True once AccumulatedDamage crossed the break threshold. Latched; never clears during a hunt. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Part")
    bool bIsBroken = false;

    /** Tail only. Latched. Drives mesh swap and the severed-tail carve node. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Part")
    bool bIsSevered = false;
};

/**
 * The complete persistent state of the hunted monster.
 *
 * OWNERSHIP: UMHHuntSubsystem owns the authoritative instance of this struct.
 * AMHMonster holds no runtime state of its own; it pulls this on spawn and
 * pushes it back on despawn. See Docs/30_Regions.md section 5.
 */
USTRUCT(BlueprintType)
struct MHCORE_API FMHMonsterRuntimeState
{
    GENERATED_BODY()

    // --- Identity -------------------------------------------------------

    /** Which monster this is. e.g. Monster.Wyvern.Primary. Invalid tag == no active monster. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Identity")
    FGameplayTag MonsterID;

    /** False until the hunt subsystem initialises a hunt. Guards every consumer. */
    UPROPERTY(BlueprintReadOnly, SaveGame, Category = "Identity")
    bool bIsValid = false;

    // --- Vitals ---------------------------------------------------------

    /** Current HP. Max is 4200 for the primary wyvern (see 10_Combat.md). */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Vitals")
    float CurrentHealth = 4200.f;

    /** 1, 2, or 3. Derived from health thresholds but stored so transitions fire once. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Vitals")
    uint8 Phase = 1;

    // --- Location -------------------------------------------------------

    /** Region tag the monster currently occupies. Never Region.BaseCamp. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Location")
    FGameplayTag CurrentRegion;

    /** The region it came from. Feeds the anti-backtrack weight in the patrol table. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Location")
    FGameplayTag PreviousRegion;

    /** Position within CurrentRegion, in that region's world space. Respawn point on re-entry. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Location")
    FVector LocationInRegion = FVector::ZeroVector;

    /** Facing on respawn. Yaw is the only component that matters. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Location")
    FRotator RotationInRegion = FRotator::ZeroRotator;

    /** Seconds since the last region change. Drives the offsite move timer and the min-dwell rule. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Location")
    float TimeSinceLastRegionChange = 0.f;

    // --- Combat state ---------------------------------------------------

    /** Part tag -> accumulated damage / break flags. Keys come from DT_MonsterParts. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Combat")
    TMap<FGameplayTag, FMHPartRuntimeState> PartDamageMap;

    /** 0..100. At 100 the monster enters Rage. Decays over time; see 20_MonsterAI.md. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Combat")
    float RageMeter = 0.f;

    /** 0..100. At 100 the monster is Fatigued: drools, seeks the River, capturable window opens wider. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Combat")
    float FatigueMeter = 0.f;

    // --- Status flags ---------------------------------------------------

    /** Set when health drops below the capture threshold. Drives the limp animation and nest-seeking. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Status")
    bool bIsLimping = false;

    /** Currently held by a pitfall or shock trap. Blocks region change entirely. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Status")
    bool bIsTrapped = false;

    /** Asleep at the nest, regenerating health. Reserved: sleep behaviour is deferred past the slice. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Status")
    bool bIsSleeping = false;

    /** True once the player has seen the monster at least once this hunt. Gates the HUD icon. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Status")
    bool bHasBeenSighted = false;

    // --- Tracking (see section 13) --------------------------------------

    /** Remaining paintball duration in seconds. > 0 means the region marker shows on the map. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Tracking")
    float PaintballRemainingSeconds = 0.f;

    /** Last region the player actually observed the monster in. Shown when paintball has expired. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Tracking")
    FGameplayTag LastKnownRegionToPlayer;

    // --- Hunt bookkeeping -----------------------------------------------

    /** Total elapsed hunt time in seconds. Drives the quest timer and the results screen. */
    UPROPERTY(EditAnywhere, BlueprintReadWrite, SaveGame, Category = "Hunt")
    float HuntElapsedSeconds = 0.f;
};
```

### 6.1 Field notes

- **`bIsValid` guards everything.** `UMHHuntSubsystem::GetMonsterState()` returns a `const&` always; callers check `bIsValid` before trusting it. This avoids `TOptional` in Blueprint-exposed API, which is awkward.
- **`Phase` is stored, not derived.** It is *computed* from health, but stored so that the "phase changed" event fires exactly once, at the moment of crossing, rather than every frame health sits below a threshold. On restore, compare stored `Phase` against health-derived phase; if they disagree, the monster changed phase offsite — fire the transition on spawn.
- **`PartDamageMap` uses the corrected Day 3 thresholds** (Head 2400, Tail 2000, Leg 1600, Wing 1200). The Day 2 values were wrong by an order of magnitude; `10_Combat.md` §6.5 still needs its cross-reference updated — that fix is still outstanding.
- **`LocationInRegion` is region-local world space.** Each region sublevel is authored at its own world offset in the persistent level; the stored vector is a world-space position that is only meaningful while that sublevel is loaded. Do not compare positions across regions.
- **`bIsSleeping` is reserved, not implemented.** Day 3 deferred sleep behaviour; the field exists so adding it later is a behaviour change, not a schema migration.
- **`SaveGame` on every field.** Even though there is no save system in the slice, marking them now means `FArchive` serialisation via the `SaveGame` property flag works for free the day you add one, and it costs nothing today.
- **`RotationInRegion` as `FRotator` not `FQuat`** — it's authored/debugged by hand more often than it's interpolated, and only yaw is used.

### 6.2 What is deliberately NOT in this struct

| Excluded | Why | Where it lives instead |
|---|---|---|
| Current behaviour tree state / active task | Rebuilt from scratch on spawn. Persisting it would resume a task whose actor references are all dead. | Nowhere. The BT restarts. |
| Aggro score, last known player position | Meaningless when the player is not in the region. Reset to 0 on spawn. | `AMHMonster` blackboard, non-persistent. |
| Animation state, montage position | Same reason. | Anim instance. |
| Velocity | Monster is stationary on respawn. | Nowhere. |
| Loot/carve results | Generated at kill/capture time, not carried. | `UMHInventorySubsystem` (Day 5). |
| Trap actor state | Traps are separate persistent actors with their own struct. | `FMHTrapRuntimeState`, §12. |

The rule for inclusion: **does the player's understanding of the hunt break if this resets?** Health resetting breaks the hunt. Aggro resetting does not — losing the monster is supposed to reset the chase.

---

## 7. `UMHHuntSubsystem` — API surface

```cpp
UCLASS()
class MHGAME_API UMHHuntSubsystem : public UGameInstanceSubsystem
{
    GENERATED_BODY()

public:
    // --- Lifecycle ---
    void BeginHunt(FGameplayTag MonsterID, FGameplayTag StartRegion);
    void EndHunt(bool bWasCaptured);

    // --- State access ---
    UFUNCTION(BlueprintPure, Category = "Hunt")
    const FMHMonsterRuntimeState& GetMonsterState() const;

    /** Mutable access. Prefer the targeted mutators below; this exists for the actor's push. */
    FMHMonsterRuntimeState& GetMutableMonsterState();

    // --- Targeted mutators (these broadcast) ---
    void ApplyDamageToPart(FGameplayTag PartTag, float Damage);
    void SetMonsterRegion(FGameplayTag NewRegion);
    void SetTrapped(bool bTrapped, float DurationSeconds);
    void AddRage(float Amount);
    void AddFatigue(float Amount);

    // --- Queries ---
    UFUNCTION(BlueprintPure, Category = "Hunt")
    bool IsMonsterInRegion(FGameplayTag Region) const;

    UFUNCTION(BlueprintPure, Category = "Hunt")
    bool IsMonsterCapturable() const;   // health < threshold && !bIsSleeping

    UFUNCTION(BlueprintPure, Category = "Hunt")
    FGameplayTag GetTrackedMonsterRegion() const;  // paintball-aware, see section 13

    // --- Events (UI and audio bind here, NEVER to the actor) ---
    FOnMonsterHealthChanged      OnMonsterHealthChanged;
    FOnMonsterPhaseChanged       OnMonsterPhaseChanged;
    FOnMonsterPartBroken         OnMonsterPartBroken;
    FOnMonsterRegionChanged      OnMonsterRegionChanged;
    FOnMonsterCapturableChanged  OnMonsterCapturableChanged;

private:
    UPROPERTY()
    FMHMonsterRuntimeState MonsterState;

    FTimerHandle OffsiteSimTimer;
};
```

**Every UI element binds to these delegates, never to the monster actor.** The actor is destroyed on every region unload; a widget holding a delegate bound to it is a crash waiting for a specific play session.

---

## 8. `UMHRegionSubsystem` — API surface

```cpp
UCLASS()
class MHGAME_API UMHRegionSubsystem : public UGameInstanceSubsystem
{
    GENERATED_BODY()

public:
    virtual void Initialize(FSubsystemCollectionBase& Collection) override;
    virtual void Deinitialize() override;

    /** Entry point from AMHZoneTransitionVolume. Returns false if rejected. */
    UFUNCTION(BlueprintCallable, Category = "Regions")
    bool RequestTransition(FGameplayTag TargetRegion);

    UFUNCTION(BlueprintPure, Category = "Regions")
    FGameplayTag GetCurrentRegion() const { return CurrentRegion; }

    UFUNCTION(BlueprintPure, Category = "Regions")
    bool IsTransitionInProgress() const { return bTransitionInProgress; }

    /** Graph queries, backed by DT_RegionGraph. */
    bool AreRegionsAdjacent(FGameplayTag A, FGameplayTag B) const;
    void GetAdjacentRegions(FGameplayTag From, bool bMonsterPermittedOnly,
                            TArray<FGameplayTag>& OutRegions) const;
    float GetMonsterTraversalSeconds(FGameplayTag From, FGameplayTag To) const;

    FOnTransitionStarted   OnTransitionStarted;
    FOnTransitionCompleted OnTransitionCompleted;

private:
    UFUNCTION() void OnSourceLevelUnloaded();   // latent callback, step 9
    UFUNCTION() void OnTargetLevelLoaded();     // latent callback, step 11

    void AbortTransition(const FString& Reason);

    FGameplayTag CurrentRegion;
    FGameplayTag PendingRegion;
    bool bTransitionInProgress = false;
    int32 LatentUUIDCounter = 0;
    FTimerHandle WatchdogTimer;
    uint8 LastCompletedStep = 0;   // for the watchdog's error log
};
```

Note that the region graph queries live here and are consumed by the offsite simulator in `UMHHuntSubsystem`. That's a subsystem-to-subsystem dependency; resolve it with `GetGameInstance()->GetSubsystem<UMHRegionSubsystem>()` at call time, not a cached pointer in `Initialize()` — subsystem initialisation order within a collection is not guaranteed.

---

## 9. Offsite Simulation

### 9.1 The model

**When the monster is in an unloaded region, it does not exist as an actor.** There is no hidden `AMHMonster` with ticking disabled, no pooled instance, no dormant pawn. There is only `FMHMonsterRuntimeState` in the hunt subsystem, and a timer that advances it.

This is the whole reason the persistence model exists. It is also why the offsite simulation must be cheap: it is running every second of every hunt, for a monster nobody can see.

### 9.2 Tick rate

**1 Hz.** `FTimerHandle` on `UMHHuntSubsystem`, `SetTimer(..., 1.0f, /*bLooping*/ true)`.

Rationale:
- The only thing the simulation does is accumulate time and occasionally roll a weighted die. At 60 Hz that's 3600 no-op calls per minute for one meaningful decision.
- Region dwell times are measured in tens of seconds. 1-second granularity is finer than the design needs by an order of magnitude.
- A whole-number tick makes the timing trivially debuggable — `TimeSinceLastRegionChange` reads as literal seconds in the debugger.

**Do not use `Tick`.** `UGameInstanceSubsystem` is not tickable by default (you'd need `FTickableGameObject`), and adding tickability to get 1 Hz behaviour is strictly worse than a timer.

The timer is started in `BeginHunt` and cleared in `EndHunt`. It runs **whether or not the monster is offsite** — when the monster is present as an actor, the timer's move logic is skipped (§9.4) but the fatigue/rage decay still applies uniformly, which keeps onsite and offsite behaviour consistent.

### 9.3 Per-tick algorithm

```
OffsiteTick(DeltaSeconds = 1.0):
    if (!MonsterState.bIsValid) return
    if (MonsterState.bIsTrapped) 
        MonsterState.TrapRemaining -= DeltaSeconds
        return                              // trapped monsters do not move, period

    MonsterState.HuntElapsedSeconds       += DeltaSeconds
    MonsterState.TimeSinceLastRegionChange += DeltaSeconds

    // Meters decay identically whether onsite or offsite
    MonsterState.RageMeter    = Max(0, MonsterState.RageMeter    - RAGE_DECAY_PER_SEC)
    MonsterState.FatigueMeter = Min(100, MonsterState.FatigueMeter + FATIGUE_GAIN_PER_SEC)
    if (MonsterState.PaintballRemainingSeconds > 0)
        MonsterState.PaintballRemainingSeconds -= DeltaSeconds

    // Onsite monsters move themselves via the BT. Bail out.
    if (RegionSubsystem->GetCurrentRegion() == MonsterState.CurrentRegion) return

    // Offsite movement decision
    if (MonsterState.TimeSinceLastRegionChange < MinDwellSeconds) return
    if (Random01() > MoveChancePerTick) return

    Candidates = RegionSubsystem->GetAdjacentRegions(CurrentRegion, bMonsterPermittedOnly=true)
    Target     = WeightedPick(Candidates, DT_RegionPatrolWeights, MonsterState)
    Commit(Target)
```

### 9.4 Constants

| Constant | Value | Reasoning |
|---|---|---|
| `TickInterval` | 1.0 s | §9.2. |
| `MinDwellSeconds` | 45 s | The monster does not thrash between regions. 45s means a player who just missed it has a real chance to follow. |
| `MoveChancePerTick` | 0.04 | ~4% per second past the dwell floor → expected ~25s of additional dwell → **~70s average time per region**. Matches the pacing of a 15-minute hunt across 4 monster-accessible regions. |
| `RAGE_DECAY_PER_SEC` | 2.0 | Full rage meter decays in 50s of no combat. Same value as onsite (Day 3). |
| `FATIGUE_GAIN_PER_SEC` | 0.15 | ~11 minutes to full fatigue from zero. Fatigue is the late-hunt state. |

### 9.5 Weighted destination selection

Reuses `DT_RegionPatrolWeights` from Day 3 verbatim — **the same table, the same function, for both onsite and offsite movement.** One implementation. If the monster's patrol logic ever differs depending on whether the player is watching, the illusion collapses.

Weight modifiers stacked multiplicatively on the base weight:

| Condition | Modifier | Effect |
|---|---|---|
| Target == `PreviousRegion` | × 0.25 | Anti-backtrack. Discourages ping-ponging without forbidding it. |
| `bIsLimping` and target is the nest (`Region.MonsterDen`) | × 6.0 | Wounded monster runs home. This is the capture setup. |
| `bIsLimping` and target is *not* the nest | × 0.5 | Reinforces the above. |
| `FatigueMeter > 70` and target == `Region.River` | × 3.0 | Fatigued monster seeks water. |
| Target is not adjacent | weight 0 | Enforced by the candidate list, but assert anyway. |

Worked example — a limping monster in Cliffside (adjacent: Forest, River, Den), base weights all 1.0, `PreviousRegion` = River:

| Target | Base | Backtrack | Limp | Fatigue | Final | P |
|---|---|---|---|---|---|---|
| Forest | 1.0 | 1.0 | 0.5 | 1.0 | 0.50 | 12.5% |
| River | 1.0 | 0.25 | 0.5 | 1.0 | 0.125 | 3.1% |
| Den | 1.0 | 1.0 | 6.0 | 1.0 | 6.00 | 84.4% |

That 84% is the design intent: once you've broken it, the Den is where the fight ends. The 15.6% chance it goes elsewhere is what makes tracking still matter.

### 9.6 The `Commit` step

```
Commit(Target):
    MonsterState.PreviousRegion            = MonsterState.CurrentRegion
    MonsterState.CurrentRegion             = Target
    MonsterState.TimeSinceLastRegionChange = 0
    MonsterState.LocationInRegion          = FVector::ZeroVector   // re-resolved on spawn
    HuntSubsystem->OnMonsterRegionChanged.Broadcast(Previous, Target)
```

`LocationInRegion` is zeroed because the offsite simulator has no idea where anything is in an unloaded level. On spawn (transition step 13), a zero vector means "no stored position" and the monster spawns at that region's `AMHMonsterSpawnPoint` instead. Document this sentinel; a real position of exactly (0,0,0) would be indistinguishable, so **place no region's playable space at world origin.**

**Traversal time is not simulated as travel.** The monster's region flips instantly at commit. The `MonsterTraversalSeconds` column in `DT_RegionGraph` exists for a future "monster is in transit, cannot be found in either region" state — it is **not used in the slice**. Recorded here so the column's presence doesn't confuse you in Week 4.

### 9.7 The edge case that will bite you

Player is in the Forest. Monster is in the River (offsite). Monster's timer fires and commits a move to the Forest — *the region the player is standing in.*

Handling: `UMHHuntSubsystem` checks, after commit, whether `CurrentRegion == RegionSubsystem->GetCurrentRegion()`. If so, it **spawns the monster actor into the loaded region** — deferred spawn at that region's `AMHMonsterSpawnPoint`, `PullStateFromSubsystem`, `FinishSpawning`. The monster walks in on you.

This is a feature. It is the single best thing this architecture gives you for free, and it should be sold with audio: a roar, a bird flush, a camera shake, two seconds before the spawn. Do **not** spawn it inside the player's view frustum — pick the spawn point furthest from the player's current position, or defer the commit by one tick if no offscreen spawn point is available.

The reverse (monster leaves the region the player is in) does not go through the offsite simulator at all — the BT drives it as a scripted flee-and-despawn at a transition volume, and the actor's `PushStateToSubsystem` sets the new region before destruction.

---

## 10. Navmesh Strategy

### 10.1 The shape

- **One `NavMeshBoundsVolume` per region sublevel**, placed *inside that sublevel*, not in the persistent level.
- **`RuntimeGeneration = Static`** in Project Settings → Navigation Mesh → Runtime. Set once, globally.
- `Auto Create Navigation Data` — leave enabled so a `RecastNavMesh` actor is created; ensure it ends up in the sublevel, not the persistent level.
- Nav data is built in-editor and saved with the sublevel package. Nothing generates at runtime.
- **No navmesh in the persistent level.** It contains no walkable geometry.
- **No navmesh in `L_Region_BaseCamp`.** Nothing AI-controlled ever paths there.

Navmesh bounds volumes across regions must not overlap in world space. Since each region sublevel is authored at a distinct world offset, this holds naturally — but verify it, because two levels authored at origin will silently merge their nav data the moment both are loaded (which, per §4.3, should never happen — but a mistake there becomes a nav bug, and you'll debug the wrong system).

### 10.2 The gotcha, stated plainly

> **Navigation data must be built per-sublevel, and the sublevel must be loaded and visible in the editor when you build it. Building nav with a sublevel unloaded produces empty nav data for that region, saved to disk, with no error.**

The failure presentation: the monster spawns fine, the BT runs fine, `MoveTo` returns `Failed` instantly, and the monster stands still. You will suspect the behaviour tree. It is not the behaviour tree.

Corollary: after editing geometry in any region, **that region's nav must be rebuilt while it is loaded**, and the sublevel package must be saved. `Build → Build Paths` only touches what's currently loaded.

### 10.3 Navmesh build checklist

Run this whenever region geometry changes, before every playtest build, and as the first debugging step whenever the monster refuses to move:

```
☐ Open L_Hunt_Persistent.
☐ Levels panel (Window → Levels).
☐ For EACH region sublevel, one at a time:
    ☐ Load the sublevel (right-click → Load).
    ☐ Make it visible (eye icon on).
    ☐ Make it the CURRENT level (double-click / right-click → Make Current).
    ☐ Confirm the NavMeshBoundsVolume for this region is present
      and belongs to THIS sublevel (check the World Outliner's Level column).
    ☐ Confirm the RecastNavMesh actor is in THIS sublevel, not the persistent level.
    ☐ Build → Build Paths.
    ☐ Press P in the viewport. Confirm green navmesh covers the walkable area.
    ☐ Check for holes under overhangs and on slopes — the wyvern's capsule is
      large; the agent radius must match it or it will path into geometry.
    ☐ Save the sublevel (Ctrl+S, or File → Save Current Level).
    ☐ Unload the sublevel again.
☐ Save the persistent level.
☐ PIE: transition into each region and confirm the monster moves.
☐ If any region fails, that region's nav was built unloaded. Redo it.
```

The one-at-a-time discipline matters. Building with several sublevels loaded works, but it makes it easy to end up with the `RecastNavMesh` actor in the wrong package, which then only manifests when that particular level is streamed alone.

### 10.4 Runtime verification (transition step 14)

```cpp
// Step 14: verify, do not rebuild
UNavigationSystemV1* NavSys = FNavigationSystem::GetCurrent<UNavigationSystemV1>(GetWorld());
if (!NavSys || !NavSys->GetMainNavData())
{
    UE_LOG(LogMHRegions, Error,
        TEXT("No nav data after loading region %s. Nav was built with the sublevel "
             "unloaded, or the RecastNavMesh actor is in the wrong package. "
             "See Docs/30_Regions.md section 10.3."), *TargetRegion.ToString());
}
```

An `Error`, not a `Warning`, and with the doc reference in the message. Runtime nav rebuilding is not a fallback in this project — it's a several-second hitch that will make the transition feel broken. If nav is missing, the content is wrong; fix the content.

### 10.5 Agent config

Single nav agent. The player is not AI-controlled and needs no navmesh.

| Setting | Value | Note |
|---|---|---|
| Agent Radius | 160 | Sized to the wyvern capsule, not the human. Oversized on purpose — keeps the monster off ledges. |
| Agent Height | 400 | |
| Agent Max Slope | 44° | Cliffside is steep; the monster should be able to climb most of it. |
| Agent Max Step Height | 90 | |
| Cell Size | 25 | Coarse. Regions are large and nav precision is not the bottleneck. |
| Tile Size UU | 1000 | Fewer, larger tiles. Faster builds; irrelevant at runtime since nothing regenerates. |

**Do not add a second, smaller agent** "for flexibility." Each agent doubles nav build time and memory, and nothing in the slice needs one.

---

## 11. Spawn Points and Transition Volumes

### 11.1 `AMHRegionSpawnPoint`

```cpp
UCLASS()
class MHGAME_API AMHRegionSpawnPoint : public AActor
{
    GENERATED_BODY()

public:
    /**
     * Which region the player must be arriving FROM for this point to be chosen.
     * Region.Any acts as the fallback for this level.
     */
    UPROPERTY(EditInstanceOnly, Category = "Region")
    FGameplayTag EntryFromRegion;

#if WITH_EDITORONLY_DATA
    UPROPERTY() TObjectPtr<UArrowComponent> DirectionArrow;   // shows facing on spawn
    UPROPERTY() TObjectPtr<UBillboardComponent> Icon;
#endif
};
```

**Why this matters:** entering the Forest from the River should put the player at the Forest's river-side entrance, facing into the Forest. A single fixed `PlayerStart` per region would teleport them to the middle of the map after every transition, which reads as a bug even when it's working as coded.

Required spawn points per region, derived directly from the graph:

| Region | Spawn points needed (`EntryFromRegion`) | Count |
|---|---|---|
| Base Camp | `Region.Forest`, `Region.Any` | 2 |
| Forest | `Region.BaseCamp`, `Region.River`, `Region.Cliffside`, `Region.Any` | 4 |
| River | `Region.Forest`, `Region.Cliffside`, `Region.Any` | 3 |
| Cliffside | `Region.Forest`, `Region.River`, `Region.MonsterDen`, `Region.Any` | 4 |
| Monster Den | `Region.Cliffside`, `Region.Any` | 2 |

**15 spawn points total.** Author all of them in Week 4; a missing one is the fallback path in transition step 11, which works but feels wrong.

Placement rule: put the spawn point a few metres *inside* the region from where the corresponding transition volume sits, facing inward. If it's inside the volume, the player will immediately re-trigger the transition and bounce back — a loop that presents as the game hanging on a loading screen forever.

### 11.2 `AMHMonsterSpawnPoint`

Separate class, separate purpose. One to three per monster-accessible region (Base Camp gets none). Used when the monster arrives offsite (`LocationInRegion == ZeroVector`) or when the offsite simulator commits into the player's current region (§9.7).

```cpp
UCLASS()
class MHGAME_API AMHMonsterSpawnPoint : public AActor
{
    GENERATED_BODY()
public:
    /** Higher = preferred when several are valid. Ties broken by distance from player (furthest wins). */
    UPROPERTY(EditInstanceOnly, Category = "Region")
    int32 Priority = 0;

    /** If true, this point may be used even when in the player's view. Default false. */
    UPROPERTY(EditInstanceOnly, Category = "Region")
    bool bAllowOnscreenSpawn = false;
};
```

Selection: filter to `!bAllowOnscreenSpawn || !IsInPlayerViewFrustum`, sort by `Priority` desc then distance from player desc, take the first. If none qualify, defer one tick.

Every monster spawn point must sit on navmesh. Verify during the §10.3 build pass — a spawn point floating 2m above the nav surface produces a monster that spawns, falls, and then can't path.

### 11.3 `AMHZoneTransitionVolume`

Lives in its **region's sublevel**, not the persistent level. It must unload with its region; a transition volume in the persistent level would remain overlappable in every region and fire spurious transitions.

```cpp
UCLASS()
class MHGAME_API AMHZoneTransitionVolume : public AActor
{
    GENERATED_BODY()
public:
    /** Where this volume sends the player. Must be adjacent to the owning region. */
    UPROPERTY(EditInstanceOnly, Category = "Region")
    FGameplayTag TargetRegion;

    /** Optional gate — e.g. the Den entrance could require a quest flag later. */
    UPROPERTY(EditInstanceOnly, Category = "Region")
    FGameplayTagContainer RequiredTags;

protected:
    UPROPERTY(VisibleAnywhere) TObjectPtr<UBoxComponent> Trigger;

    UFUNCTION() void OnBeginOverlap(/* ... */);
};
```

Overlap handler does exactly three things: confirm the overlapping actor is the player pawn, confirm `RequiredTags` are satisfied, call `RegionSubsystem->RequestTransition(TargetRegion)`. All other logic lives in the subsystem. **The volume must not fade, must not disable input, must not touch levels.**

Set `Trigger` collision to overlap Pawn only, and size it generously in the direction of travel — a thin volume can be tunnelled through by a rolling player at high speed. 400uu deep minimum.

**10 transition volumes total** (one per directed edge, placed in the source region).

---

## 12. Trap Actor Persistence

Owed from Day 3, resolved here. Traps must survive region unloads, because a classic MH failure state is placing a trap, losing the monster, and coming back to find your trap still armed.

```cpp
USTRUCT(BlueprintType)
struct MHCORE_API FMHTrapRuntimeState
{
    GENERATED_BODY()

    UPROPERTY(SaveGame) FGuid    TrapID;                 // assigned at placement
    UPROPERTY(SaveGame) FGameplayTag TrapType;           // Item.Trap.Pitfall / Item.Trap.Shock
    UPROPERTY(SaveGame) FGameplayTag Region;             // where it was placed
    UPROPERTY(SaveGame) FVector  Location    = FVector::ZeroVector;
    UPROPERTY(SaveGame) FRotator Rotation    = FRotator::ZeroRotator;
    UPROPERTY(SaveGame) float    ArmedTimeRemaining = 60.f;   // despawns when it hits 0
    UPROPERTY(SaveGame) bool     bIsTriggered = false;
    UPROPERTY(SaveGame) float    HoldTimeRemaining  = 0.f;    // while holding the monster
};
```

Rules:
- `UMHHuntSubsystem` holds `TArray<FMHTrapRuntimeState> ActiveTraps`. Max **2** simultaneous (design limit, matches classic MH's one-of-each).
- `ArmedTimeRemaining` decrements in the same 1 Hz offsite tick, **whether or not the trap's region is loaded.** A trap you left behind expires on schedule.
- On region load (step 13), spawn actors for every entry whose `Region` matches.
- On region unload (step 7), each trap actor pushes its state and is destroyed with the level.
- If the monster is offsite and its committed region contains an armed trap: **the trap does not trigger.** Offsite traps expire but never catch. Trapping requires presence — it's a player skill expression, not a lottery.
- A triggered trap holding the monster sets `MonsterState.bIsTrapped = true`, which blocks all region movement (§9.3). If the player leaves the region while the monster is trapped, the hold timer continues, the monster breaks free offsite, and it resumes patrolling. That's correct and slightly cruel.

---

## 13. Stretch: Paintball / Tracking as a Subsystem Query

The whole tracking feature is one function, because the persistence model already stores everything it needs.

```cpp
FGameplayTag UMHHuntSubsystem::GetTrackedMonsterRegion() const
{
    if (!MonsterState.bIsValid)                        return FGameplayTag::EmptyTag;
    if (MonsterState.PaintballRemainingSeconds > 0.f)  return MonsterState.CurrentRegion;   // live
    return MonsterState.LastKnownRegionToPlayer;                                            // stale
}
```

- Paintball item application sets `PaintballRemainingSeconds = 300.f` (5 minutes) and immediately sets `LastKnownRegionToPlayer = CurrentRegion`.
- The offsite tick decrements it (§9.3). It expires whether or not you're looking.
- The map widget binds `OnMonsterRegionChanged` and calls this query. When paint is live, the marker follows the monster in real time across regions — which is exactly the classic MH map behaviour and is why the item feels valuable.
- When paint expires, the marker freezes on the last known region and greys out. The player now has a *lead*, not a location. That gap is the entire "search" phase of the hunt.
- `bHasBeenSighted` gates whether the marker appears at all before the first encounter.

Cost: one field, one function, one widget binding. Do this in Week 5, not as a stretch — the search phase feels aimless without it, and it is genuinely a couple of hours.

---

## 14. Design Decisions Log

| # | Decision | Alternative rejected | Why |
|---|---|---|---|
| D4-01 | World Partition disabled | WP with Data Layers | Aesthetic, persistence boundary, offsite sim, nav control. §2.2. |
| D4-02 | Exactly one region loaded at a time | Preload adjacent | Memory constant, hitch not actually avoided, name collisions. §4.3. |
| D4-03 | `UMHHuntSubsystem` (GameInstance) owns all runtime hunt state | State on the monster actor; `UWorldSubsystem` | Actors die on unload; world subsystems die on travel. §5.2. |
| D4-04 | Offsite sim at 1 Hz via `FTimerHandle` | Per-frame tick; `FTickableGameObject` | 60× cheaper, adequate granularity, debuggable. §9.2. |
| D4-05 | Static per-sublevel navmesh | Runtime dynamic generation | No runtime cost, no hitch, buildable ahead of time. §10.1. |
| D4-06 | Blocking load behind the loading screen | Async load with progress bar | Nothing is visible; blocking finishes sooner. §2.3. |
| D4-07 | Base Camp is a leaf, monster-forbidden | Camp connected to two regions | Guaranteed safe retreat along a single known path. §1.4. |
| D4-08 | Directed rows for a bidirectional graph | Undirected edge list | Allows one-way drops later without schema change. §1.3. |
| D4-09 | Monster region flips instantly; traversal time unused | Simulate in-transit state | Simpler; in-transit adds a third "where is it" answer for no gameplay gain. §9.6. |
| D4-10 | Traps expire offsite but never trigger offsite | Offsite trap triggering | Trapping should be earned by presence, not luck. §12. |

---

## 15. Open Items Carried Forward

1. **`10_Combat.md` §6.5 still references the wrong part-break thresholds.** Day 3's corrected table (Head 2400 / Tail 2000 / Leg 1600 / Wing 1200) is authoritative. Fix the cross-reference — it's a two-minute edit that will otherwise cost an afternoon in Week 6.
2. **`DT_MonsterParts.BoneNames` remains blocked** on verifying against the actual `SK_Monster` skeletal mesh and physics asset. `PartDamageMap`'s keys depend on this. Still blocking.
3. **Region world-space offsets not yet chosen.** Each sublevel needs a distinct authoring offset, and no region may occupy world origin (the `LocationInRegion` sentinel, §9.6). Decide in Week 4 blockout.
4. **Loading screen art/widget** unspecified. Placeholder black is fine through Week 6.
5. **`MoveChancePerTick = 0.04`** is a first estimate. Instrument it in Week 6: log average seconds-per-region across ten hunts, tune to land near 70s.
6. **Sleep behaviour** still deferred. `bIsSleeping` exists in the struct; the BT branch exists at priority 2 with a failing decorator. Wiring it up remains a post-slice task.

---

## 16. End-of-Day Checklist

☑ **Region graph drawn with link weights** — §1.1–1.3, five regions, five bidirectional edges, travel times and monster traversal costs authored into `DT_RegionGraph`.
☑ **Transition sequence written as ≥10 numbered steps** — §4.1, sixteen steps with owners, plus §4.2 failure handling and a watchdog.
☑ **`FMHMonsterRuntimeState` fields finalized** — §6, compile-quality, with an explicit exclusion table.
☑ **Persistence ownership rule written in bold** — §5.1, stated twice, with a violation list for code review.
☑ **Offsite simulation tick rate decided** — §9.2, 1 Hz timer on the hunt subsystem, with the full per-tick algorithm and constants.
☑ **Navmesh build procedure documented as a checklist** — §10.3, plus the unloaded-sublevel gotcha in §10.2 and runtime verification in §10.4.
☑ *Stretch:* paintball designed as a subsystem query — §13.
☑ *Carried debt resolved:* trap persistence across streaming — §12.

**Day 4 complete.** Next: Day 5 — items, inventory, crafting, and loot tables.
