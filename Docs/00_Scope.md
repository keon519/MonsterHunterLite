# 00 — Scope Contract

**Project:** MHVerticalSlice
**Engine:** Unreal Engine 5.6 · C++ · Visual Studio 2022
**Team:** 1 developer
**Budget:** 10 weeks · 24 hrs/week · 240 hours total
**Status:** LOCKED as of Day 1

---

## 0. Purpose of This Document

This is a contract, not a wish list. Everything below the line in Section 2 is forbidden until the Section 6 checklist in the production plan is fully green.

**The Change Rule:** nothing moves from "Not In Scope" to "In Scope" without removing something of equal or greater estimated cost from "In Scope" on the same day, recorded in Section 5. No exceptions, including for things that will "only take an hour." Especially for those.

---

## 1. The One-Sentence Definition

> A single hunt, executed well: leave a village, cross five loading-screen-separated regions in search of one monster, fight it with one weapon, kill or capture it, carve it, come home, upgrade your gear, and go again.

If a proposed feature does not appear in that sentence, it is a Section 2 candidate.

---

## 2. In Scope — The MVP

### 2.1 Content Inventory

| Category | Count | Specification |
|---|---|---|
| Village / hub | 1 | Single level. Quest board, equipment box, crafting bench, departure gate. Four interactables total. |
| Hunting map | 1 | One logical map composed of streamed sublevels. |
| Regions | 5 | Base Camp, Forest, River, Cliffside, Nest. Base Camp is non-combat. |
| Monster | 1 | One large monster with 3 phases, 3 breakable parts, kill and capture outcomes. |
| Small monsters | 0 | None. See 3.1. |
| Weapon class | 1 | Great Sword. ~6 attacks. |
| Weapon instances | 3 | One upgrade line: Tier 1 → Tier 2 → Tier 3. |
| Armor set | 1 | 5 pieces, one craftable tier. Defense values only, no skills. |
| Consumables | 6 | Potion, Mega Potion, Whetstone, Trap Tool, Tranq Bomb, Ration. |
| Materials | 8 | Sourced from the one monster plus two gathering node types. |
| Craft recipes | 9 | 2 weapon upgrades + 5 armor pieces + 2 consumables. |
| Quests | 1 | One hunt quest, repeatable. |
| Drop tables | 4 | Carve, Capture, Part Break, Quest Reward. |
| Save slots | 1 | Single slot, versioned. |
| UI screens | 9 | HUD, pouch, quest board, quest detail, equipment box, crafting, results, pause, loading. |

### 2.2 Systems In Scope

**Player:** locomotion, sprint, Enhanced Input, third-person camera, lock-on, stamina, health, faint/cart with a 3-faint quest fail, item use with animation commitment.

**Combat:** data-driven attack state machine, combo buffering, sweep-based hit detection, hitzone-modified damage, sharpness tiers with whetstone restore, dodge roll with i-frames, hit reactions, hitstop.

**Monster:** perception and scored aggro, behavior tree with five top-level branches, EQS positioning, three phases, rage and fatigue, part damage and breaks, limp-and-retreat-to-nest, sleep at nest, trap interaction, two-tranq capture.

**World:** persistent level plus five streaming sublevels, zone transition volumes, directional spawn points, per-region static navmesh, loading screen, region manager subsystem.

**Persistence:** monster runtime state surviving unloaded regions, offsite region-to-region simulation at 1 Hz, versioned save on quest turn-in / craft / village entry.

**Meta:** quest state machine, results screen with weighted reward rolls, inventory with stacking and a hunt pouch, equipment swapping, crafting and upgrading.

### 2.3 Explicitly In Scope Because It Is Load-Bearing

These look cuttable and are not:

- **Capture.** It is the mechanical identity of Monster Hunter. Cut regions before this.
- **Hitzones.** Without them the monster is a damage sponge and positioning is meaningless.
- **The Nest region and limp behavior.** This is what makes the region system feel like a hunt rather than a level select.
- **The loading transition itself.** It is the requested aesthetic, not a technical compromise.

---

## 3. Not In Scope

Everything in this section is forbidden before MVP. This list is deliberately longer than Section 2 — a scope document that only lists what you are building has told you nothing.

### 3.1 Content

- Second monster of any size
- Small monsters, minions, herbivores, or any secondary AI
- Endemic life, ambient creatures, fish, insects
- Second weapon class, including "just to test the data model"
- Weapon classes with unique mechanics (Charge Blade, Insect Glaive, Bow, Bowgun)
- Second armor set, layered armor, or armor cosmetics
- Second hunting map
- Sixth or later region
- Second quest, quest list, or quest board with more than one entry rendered
- Optional or side objectives
- Subquests, bounties, investigations
- Guild card, hunter profile, statistics tracking
- NPC dialogue trees, named NPCs beyond the quest board attendant
- Any narrative, cutscene, or intro sequence
- Monster intro cinematic
- Trophy/achievement system

### 3.2 Combat Systems

- Armor skills and set bonuses (defense values only for MVP)
- Decorations, jewels, charms, talismans
- Elemental damage variety (one element value on the weapon line, no resistance juggling)
- Status effects: poison, paralysis, sleep, blast, stun applied *to the monster*
- Status effects applied *to the player* beyond stamina drain
- Mounting, wall-slams, clutch claw, wirebug, silkbind, any traversal-combat hybrid
- Monster trip / topple states beyond basic stagger
- Guard, guard points, blocking, parrying
- Counterattacks and offset attacks
- Weapon sharpening minigame
- Ammo, coatings, phials, kinsects
- Multi-monster turf wars
- Environmental traps (falling rocks, vine snares)
- Slinger or ranged utility tools
- Second trap type (pitfall only; no shock trap)
- Flash pods, dung pods, sonic bombs
- Barrel bombs
- Monster part *severing* with mesh swaps (damage-tracked breaks only, VFX-signalled)

### 3.3 World and Simulation

- Seamless open world / World Partition
- Day-night cycle
- Dynamic weather
- Region-specific environmental hazards
- Gathering nodes beyond two types
- Mining, bug-catching, fishing as distinct minigames
- Base camp customization or secondary camps
- Fast travel between regions
- Monster tracks, footprints, or scent trails
- Paintball / tracking marker
- Map screen with live monster position
- Verticality requiring climbing systems
- Swimming or underwater combat
- Mounts or transport

### 3.4 Meta and Progression

- Hunter Rank / quest rank gating
- Multiple quest difficulty tiers
- Felyne kitchen, meals, food buffs
- Palico, buddy, or companion of any kind
- Item box beyond a flat inventory
- Loadout presets
- Item crafting *in the field* (crafting bench only)
- Zenny sinks beyond crafting
- Shop / merchant
- Trading post, argosy
- Melding, alchemy
- Weapon tree branching (one linear line only)
- Rarity system beyond a display integer
- New Game Plus

### 3.5 Technical

- Multiplayer, co-op, networking implementation of any kind
- Dedicated server work
- Replication of gameplay state (design-level consideration only, per the brief)
- Multiple save slots
- Cloud saves
- Console platform support
- Steam / EOS / any platform SDK integration
- Achievements plumbing
- Localization and text tables
- Accessibility options beyond remappable input
- Photo mode
- Replay or spectator systems
- Automated test suite beyond manual checklists
- Custom editor tooling and editor utility widgets
- Custom animation retargeting pipeline
- Procedural generation of any kind
- Nanite/Lumen optimization work beyond hitting a stable framerate

### 3.6 Presentation

- Voice acting or dialogue audio
- Original music composition
- Cutscene camera system
- Facial animation
- Cloth or hair simulation
- Advanced material work, wet/dirt/blood accumulation shaders
- Post-process stack beyond defaults
- Loading screen art beyond a static image and a hint line
- Menu transition animations beyond fades
- UI theming, skinning, or art pass beyond legible functional widgets

---

## 4. Deliberate Quality Bar

Scope is short so quality can be high. The following are **not** optional and are the reason for the cuts above:

| Element | Bar |
|---|---|
| Attack responsiveness | Input-to-animation under 100ms; buffered inputs never dropped |
| Hit feedback | Every hit has hitstop, VFX, SFX, and a hitzone-appropriate damage number |
| Monster legibility | Every attack has a readable tell of ≥0.4s |
| Region transition | Under 3 seconds, no visible pop-in after fade |
| Monster search | Finding the monster takes 1–3 region moves; never instant, never tedious |
| Framerate | Stable 60fps at 1080p on the dev machine, no streaming hitch over 100ms |
| Loop integrity | Zero data loss across quit/relaunch at any save point |

---

## 5. Change Log

Every scope change gets a row. If this table has more than five rows by Week 8, the project is out of control.

| Date | Added | Removed | Cost Traded | Rationale |
|---|---|---|---|---|
| — | — | — | — | — |

---

## 6. Signature

Scope locked Day 1. Re-read this document at every weekly milestone review before writing the review.

The most common way this project fails is not a hard bug. It is adding a second monster in Week 6 "because the architecture supports it."
