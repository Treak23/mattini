# `air_zermatt` — Design Specification & Roadmap

**Status:** Draft v1.0 for owner review (pre-implementation; Milestone 1 mechanics start after sign-off)  
**Location:** `games/air_zermatt/` (decoupled Godot sub-project inside the `mattini` monorepo)  
**Base Map Baseline:** `mattini` `1.0.0` ("Zermatt Base Map v1", LV95 coordinate contract in `../../config/world.json`), forward-compatible with upcoming `v1.1.0` glaciers, infrastructure, and landmark POIs (`peak`, `pass`, `hut`, `station`, `heliport`).

---

## 1. Vision & Pillars

### High Concept
`air_zermatt` is a **stylized low-poly / flat-shaded 3D helicopter flight and company-owner simulation** set in real-scale Zermatt, inspired visually by *Lonely Mountains: Downhill* & *Snow Riders*, *art of rally*, and *Grand Mountain Adventure*, and mechanically by real **Air Zermatt** high-alpine mountain operations.

### Four Core Pillars

| Pillar | What It Means in Play |
| :--- | :--- |
| **1. Tactile "Sim-cade" Alpine Flight** | Authentic helicopter aerodynamics that matter in the Alps—cyclic/collective/yaw coupling, ground effect, translational lift, high-altitude thin air (`1,600 m` valley to `4,634 m` Monte Rosa), and ridge winds/downdrafts—made intuitive with toggleable Stability Augmentation (SAS). |
| **2. Physical Winch & Longline Mastery** | Two-way coupled pendulum physics supporting both **Belly Cargo Sling Loads** (construction & hut resupply) and **Side Rescue Hoists** (cliff & crevasse extractions). |
| **3. Ultra-Diegetic Immersion** | Almost zero permanent 2D HUD. Players read cockpit glare-shield instruments, rotor-wash dust/snow rings, animated windsocks, smoke plumes, crisp load ground shadows, blade-slap audio, and radio callouts. |
| **4. Focused Owner-Pilot Business Sim (~85% Flying / ~15% Management)** | Run Air Zermatt from Zermatt Heliport—manage fleet, fuel vs. altitude payload, graded maintenance downtime, contracts, live rescue interrupts, and hired AI crews visibly flying routes across the valley. |

---

## 2. Monorepo Decoupling & Godot 4.8-Ready Stack

### Monorepo Layout

```text
mattini/
├── data/                    # git-ignored raw swisstopo + reusable source cache
├── config/                  # shared world.json origin/axes contract + dataset configs
├── pipeline/                # shared Python 3.13 geodata factory (uv)
│                            #   -> later gains `--profile stylized_lowpoly` emitter
├── game/                    # frozen realistic base map (v1.0.0 / v1.1.0) — UNTOUCHED
└── games/
    └── air_zermatt/         # decoupled Godot project (project.godot, addons, scripts, tests)
```

### Technical Stack & Godot 4.8 Upgrade Path

| Component | Choice | Rationale |
| :--- | :--- | :--- |
| **Engine** | **Godot 4.6.3-stable** (standard build, Forward+, GDScript) -> upgrade to **Godot 4.8** once stable | Matches current repo tooling while keeping `air_zermatt` independent of `game/`'s C++ GDExtension upgrade schedule. |
| **Terrain Rendering & Collision** | **Pure native Godot chunked `ArrayMesh` + `StaticBody3D`** (`ConcavePolygonShape3D` / `HeightMapShape3D`) | **Zero `Terrain3D` C++ GDExtension** in `air_zermatt`. Produces true *Lonely Mountains* crisp faceted flat triangles (`set_smooth_group(-1)`), eliminates `Terrain3D` collision-hole bugs (`brain.md` H11), and removes C++ plugin blockers for Godot 4.8. |
| **Physics Engine** | **Built-in Jolt Physics 3D** (`physics/3d/physics_engine="Jolt Physics"`) | Rock-solid rigidbody skid contact, predictable collision impulses, and clean separation from legacy GodotPhysics3D. |
| **Testing & Lint** | **GUT 9.6.1** (`res://addons/gut/`) + `gdtoolkit` (`gdlint`) | Matches `mattini` headless test and lint standards. |
| **World Coordinates & Units** | `../../config/world.json` copied into `games/air_zermatt/assets/generated/manifest.json` (`SHA-256` checked) | Preserves `CLAUDE.md` Hard Rule 4: LV95 origin `(e: 2623000.0, n: 1096000.0)`, axes `(+e, +h, -n)`, 64-bit subtraction before `Vector3` (`brain.md` H5). Metric units everywhere (`m`, `m/s`, `km/h`, `kg`, `°C`, `CHF`). |

---

## 3. Visual Direction & Stylized Zermatt Translation

### Crisp Faceted Flat-Shaded Aesthetic
- **No Aerial Orthophotos:** `SWISSIMAGE` textures are intentionally omitted in `air_zermatt`.
- **Adaptive Planar Terrain Facets:** The stylized pipeline profile triangulates elevation grids into crisp low-poly facets with unshared per-triangle flat normals and curated sRGB alpine vertex color palettes (`vertex_color_is_srgb = true` for Forward+ accuracy per `brain.md` H21), classified by swisstopo surface class, slope, aspect, and elevation:
  - Valley meadows & pastures
  - Alpine tundra & scree
  - Golden & green alpine larches (`MultiMesh` low-poly conifers/larches)
  - Steep granite/rock faces
  - Flowing stylized rivers & streams
  - Roads, railways, and `v1.0.0` 3D bridges
  - Crisp white-blue **glaciers & permanent snowfields** above `~2,900 m` (`v1.1.0` surface class 5)
- **Buildings & Cable Hazards:** Flat-shaded low-poly Swiss chalets, alpine huts, stations, and `v1.1.0` lift pylons/cables. Aerial cables render with high-visibility aviation marker spheres so wire hazards are fair and legible at distance.
- **Atmosphere & VFX:** Crisp alpine directional sunlight with clean facet contrast, subtle valley aerial perspective, optional miniature tilt-shift depth-of-field in Elevated Diorama camera, and dynamic rotor-wash snow/dust particle rings near ground.

### 3D Model Authoring Pipeline
- **Initial Assets:** Deterministic scripted low-poly `.glb` / `ArrayMesh` generators (via Python `trimesh` or GDScript mesh builders) using flat-shaded vertex colors and clean Air Zermatt red/white livery geometry.
- **Drop-In Replacement Contract:** Helicopters, sling loads, rescuers, and heliport props are mounted behind standardized `.glb` scene sockets (`MainRotorSocket`, `TailRotorSocket`, `BellyHookSocket`, `SideHoistSocket`, `CockpitInstrumentsSocket`, `SkidContactPoints`) so hand-crafted Blender models can replace scripted meshes anytime without touching simulation code.

### Seasons Roadmap
- **Phase 1 (Core):** High-Alpine Late Summer / Early Autumn (lush green valley floor, warm autumn larches, exposed granite ridges, and high-altitude glaciers/snow above `~2,900 m`).
- **Phase 2 (Expansion):** Shader-driven dynamic Winter snowline sweeping down to Zermatt village, unlocking winter mission types (heli-ski drops, piste rescue, avalanche-control charges).

---

## 4. Camera System (3-Way Toggle)

All three cameras share identical helicopter-relative flight controls and cycle seamlessly via a single input (`Y / Triangle` on gamepad, `C` on keyboard):

```text
[1. Elevated Diorama] ──► [2. Close Tail-Chase] ──► [3. First-Person Cockpit]
         ▲                                                      │
         └──────────────────────────────────────────────────────┘
```

| Camera | Framing & Behavior | Best For |
| :--- | :--- | :--- |
| **1. Elevated Diorama** *(Default)* | *art of rally* / *Grand Mountain Adventure* / *Lonely Mountains* inspired: `25°–40°` elevated angle, longer focal length (`~35–45°` FOV) for crisp miniature readability, smooth velocity lead, manual orbit with gentle auto-return, and **Dynamic Winch Framing** (automatically widens/tilts down when a belly sling or side hoist cable extends so helicopter, load, and ground shadow remain simultaneously visible). | Situational awareness, longline cargo placement, valley sightseeing, and admiring the low-poly landscape. |
| **2. Close Tail-Chase** | Locked behind the tailboom with subtle angular lag and slight bank-follow feel. | Tight canyon passes, ridge skimming, and precision approaches between buildings or pylons. |
| **3. First-Person Cockpit / Belly** | Pilot's right-hand seat (H125 / Swiss convention) with live 3D glare-shield instruments, chin-bubble downward glazing, and a convex **Belly Cargo Mirror** (or cockpit downward monitor) to spot sling loads without breaking immersion. | Pure diegetic flying, instrument navigation, and precision cliff/crevasse hovers. |

---

## 5. Flight Physics ("Sim-cade" + Toggleable SAS)

### Core Architecture
- A single `RigidBody3D` (`HeliBody`) drives the airframe under Jolt Physics, parameterized by data-driven `HeliSpec` `.tres` resources (`mass_empty_kg`, `max_takeoff_weight_kg`, `rotor_radius_m`, `max_power_kw`, `service_ceiling_m`, `cyclic_authority`, `yaw_authority`, `sas_gains`, `fuel_capacity_kg`, `fuel_burn_kg_per_min`).

### Aerodynamic Forces
1. **Main Rotor Thrust Vector:** Collective commands blade pitch / power demand; cyclic tilts the rotor disc thrust vector, producing both pitch/roll rotational moments and horizontal acceleration (requiring natural collective compensation in steep turns or forward dashes).
2. **ISA High-Altitude Density Curve:** Air density $\rho(h)$ decreases continuously with elevation from Zermatt Heliport (`1,620 m`) up to Matterhorn/Monte Rosa (`4,478–4,634 m`). Heavy payloads or full fuel tanks genuinely test hover margin above `3,500 m`, rewarding fuel/payload planning, **IGE**, and **ETL**.
3. **In-Ground-Effect (IGE):** Smooth lift efficiency boost (`~12–18%`) inside $1.0 \times D_{\text{rotor}}$ raycast height above terrain, pads, or roofs, paired with visible rotor-wash dust/snow rings.
4. **Effective Translational Lift (ETL):** Smooth rotor efficiency gain transitioning through `25–45 km/h` horizontal airspeed.
5. **Weathervane & Parasitic Drag:** Fuselage and vertical fin align softly into relative wind at cruise speed while drag naturally caps top airspeed.
6. **Alpine Wind & Ridge Turbulence:** Deterministic valley wind field plus terrain-slope deflected updrafts on windward slopes and leeward downdrafts/turbulence behind sharp ridges.
7. **Soft Vortex Ring State (High-Sink Mushiness):** Descending faster than `~5 m/s` at near-zero horizontal airspeed induces heavy blade-slap audio, airframe buffet, and degraded collective lift—recoverable smoothly by pitching forward or banking into clean air.

### Stability Augmentation System (SAS)
- **SAS ON (Default):** Angular velocity damping across pitch/roll/yaw, gentle self-leveling attitude hold near neutral stick, and automatic cruise turn coordination.
- **SAS OFF (Pro Mode):** Reduced artificial damping, no auto-leveling, and manual anti-torque yaw pedal trim on collective changes. Toggleable anytime in flight.

---

## 6. Controls & Input Mapping

**Gamepad-first with full Keyboard & Mouse parity**, plus remappable presets (including **RC / Drone Mode 2** stick layout and **USB Flight Stick / HOTAS** axis binding).

| Action | Gamepad (Default) | Keyboard & Mouse (Default) |
| :--- | :--- | :--- |
| **Cyclic Pitch / Roll** | `Left Stick` | `W / S` & `A / D` |
| **Collective Up / Down** | `RT / LT` (analog) | `Shift / Ctrl` |
| **Yaw Pedals Left / Right** | `LB / RB` | `Q / E` |
| **Camera Orbit / Free-Look** | `Right Stick` (`R3` recenter) | `Mouse Move` |
| **Winch / Hoist Reel In / Out** | `D-Pad Up / Down` | `Mouse Wheel` (or `R / F`) |
| **Hook / Unhook / Board** | `South (A / Cross)` tap | `Space` tap |
| **Emergency Load Jettison** | `South (A / Cross)` hold `1.0 s` | `X` hold `1.0 s` |
| **Cycle Camera (3-Way)** | `North (Y / Triangle)` | `C` |
| **Hold Kneeboard / Dispatch Tablet** | `Back / Select` (or `East`) hold | `Tab` / `M` hold |
| **Toggle SAS (Assisted / Pro)** | `D-Pad Left` | `Z` |

---

## 7. Winch, Belly Longline & Side Rescue Hoist

### Dual Equipment Rigs

| Rig | Mount & Length | Primary Jobs | Dynamic Effect on Helicopter |
| :--- | :--- | :--- | :--- |
| **Belly Cargo Hook / Longline** | Under CG (`10 m – 40 m` fixed or adjustable cable) | Hut supply nets, concrete buckets, steel lift pylons, timber | Symmetrical CG pull; heavy coupled pendulum swing; cargo mass eats directly into high-altitude power margin. |
| **Side Rescue Hoist** | Cabin side boom (`0 m – 50 m` motorized reel) | Cliff & crevasse rescues (medic + patient stretcher lowered & reeled to cabin door) | Asymmetric lateral roll moment proportional to suspended weight; requires counter-cyclic trim while hovering beside walls. |

### Glitch-Free Physics Solver
- **No Fragile Multi-Link Rigidbody Chains:** Instead of 20 chained `RigidBody3D` links (which stretch or jitter under tension), the solver models **two rigid bodies** (`HeliBody` and `LoadBody`) linked by a custom sub-stepped tension constraint in `_physics_process`:
  - When cable distance $d > L$, tension impulse/force acts along the unit rope vector at each body's true attachment offset (`BellyHookSocket` or `SideHoistSocket`), scaled by mass ratio, with tunable aerodynamic load drag and slight line damping.
- **Visual & Terrain-Aware Verlet Cable:** A lightweight 16–24 node Verlet polyline renders the rope (`ImmediateMesh` tube), sags realistically when slack on the ground, snaps taut under tension, and resolves visual terrain/cliff contact without injecting physics explosions into the flight model.

### "Ground Crew / Medic" Hover UX
- **Pickup / Placement Zone:** Guide the hook, sling load, or rescuer within a `~2.0 m` radius at `< 1.5 m/s` swing speed for `~1.5 s` to complete attachment, precision placement, or patient boarding.
- **Diegetic Guidance:** Guided entirely by crisp directional ground shadow under the load, animated marshallers/medics/strobes on site, and concise radio voice/text callouts (*"Three left... down two... steady... hooked!"*).
- **Emergency Jettison:** Holding jettison (`1.0 s`) releases a swinging belly load mid-flight to save an over-torqued or drifting helicopter (incurring cargo loss/penalty rather than losing the airframe).

---

## 8. Ultra-Diegetic UI, Audio & Navigation

### Zero Permanent 2D HUD
The viewport remains clean mountain scenery without floating sky rings, corner minimaps, or arcade score popups (an optional minimal bottom subtitle line is available solely for accessibility on radio callouts).

### Diegetic Information Channels
- **Cockpit Glare-Shield & Console:** Live mechanical/digital gauges inside every helicopter cabin:
  - Airspeed (`km/h`)
  - Barometric Altimeter (`m` ASL) & Radar Altimeter (`m` AGL)
  - Variometer (`m/s` vertical speed)
  - First-Limit Indicator / Torque (`%` with green/yellow/red arcs)
  - Fuel quantity (`kg` / `%`) + low-fuel caution lamp
  - Winch cable length (`m`) & tension indicator + Belly Cargo Mirror
- **World Cues:** Animated orange windsocks at pads and ridges (angle = wind direction & speed), orange rescue smoke plumes & strobes, `H` helipad markings & perimeter lights, rotor-wash dust/snow rings, and sharp directional sun shadows.
- **Procedural / Stem Audio Landscape:** Turbine & collective pitch whine, torque strain, high-G / high-sink **blade slap**, wind rush, cable creak, radar-altimeter & torque warning chimes, and radio dispatch callouts naming real Zermatt peaks, passes, huts, and stations.
- **Holdable Kneeboard / Cockpit Tablet:** Holding `Tab / M / Select` raises a diegetic kneeboard showing the active job manifest, Zermatt topographic landmark map (using `v1.1.0` `landmarks`), weight/fuel hover ceiling calculator, and AI fleet dispatch status.

---

## 9. Core Gameplay Loop, Missions & Damage Economy

### Continuous Open-Valley Operating Shift

```text
[1. Morning HQ Prep] ──► [2. Live Valley Shift] ◄──► [3. Dynamic Rescue Interrupts]
  (Zermatt Heliport:        (Seamless back-to-back        (Emergency pager over radio:
   wind/weather brief,       contracts, staging pad        divert yourself, dispatch
   rigging & fuel load,      refuel / gear swaps,          standby AI rescue crew,
   AI route assignment)      zero menu loads)              or decline at rep cost)
                                      │
                                      ▼
                            [4. Evening HQ Ledger]
                      (Revenue, fuel, maintenance wear,
                       staff/loan upkeep, reputation)
```

### Four Mechanically Distinct Job Archetypes

| Job Type | Required Rig | Core Challenge & Scoring |
| :--- | :--- | :--- |
| **1. VIP Sightseeing & Charter** | VIP Cabin | Smooth G-forces & gentle bank rates (passenger comfort), framing iconic Zermatt landmarks (Matterhorn Hörnligrat, Gornergrat, Monte Rosa) via visual/radio cues—zero sky rings. |
| **2. Alpine Hut Supply & Transport** | Belly Hook / Cargo Net | Weight, fuel, and high-altitude hover ceiling budgeting across multi-stop drops at `hut` landmarks, returning empty pallets down-valley. |
| **3. High-Alpine Construction** | Belly Longline (`20–40 m`) | Heavy pendulum damping and tight collar alignment placing concrete buckets or steel lift towers in ridge crosswinds near cables and pylons. |
| **4. Mountain & Glacier Rescue** | EMS Cabin + Side Hoist | Spot orange smoke/strobes, judge rotor-tip clearance against cliff walls or crevasses, lower/reel medic & stretcher via side hoist, and fly smoothly back to Zermatt Heliport / hospital pad. |

### Graded Damage & Maintenance
- Separate wear and impact tracking for **Skids**, **Airframe**, **Main/Tail Rotors**, and **Cargo**.
- **Rough Landings / Cargo Bumps:** Cut job payout/rating and add maintenance wear hours.
- **Rotor Strikes / Crashes** (cliffs, buildings, lift cables): Fail the active job, recover the helicopter to Zermatt Heliport, deduct insurance deductible + CHF repair bill, and ground the damaged aircraft in a workshop bay for repair days (player flies another fleet ship or advances days).
- **Training / Free Flight Mode:** Instant zero-penalty reset at any time to practice Pro Mode (`SAS OFF`) or longline precision.

---

## 10. Business Sim ("Boss of Air Zermatt") & Branding Isolation

### Fleet Roster & Progression

| Aircraft | Role & Character | Progression Tier |
| :--- | :--- | :--- |
| **SA 315B Lama** | Light lattice-tail high-altitude utility legend; supreme bubble visibility, modest cabin/power. | Starter Classic |
| **Airbus H125 (AS350 B3e)** | **Milestone 1 Prototype Aircraft**; agile single-turbine workhorse across VIP, cargo sling, and side hoist. | Core All-Rounder |
| **Airbus H130 (EC130 T2)** | Quiet wide-cabin Fenestron helicopter built for high-margin sightseeing & VIP charters. | Tourism Specialist |
| **Bell 429** | Twin-engine flagship ICU/EMS rescue helicopter; fast retractable side hoist, high safety margin, night/adverse-weather rescue unlock *(optional future heavy-lift **Kaman K-MAX** for megastructures)*. | Twin-Engine Flagship |

### Visible AI Fleet & Heliport HQ
- **Staff & AI Crews:** Hire pilots, winch operators/paramedics, and mechanics. Assigned AI crews visibly take off from Zermatt Heliport and fly collision-safe 3D spline routes across the valley, earning CHF and accruing maintenance hours—or scramble when dispatched to standby rescues.
- **Heliport Upgrades:** Expand hangar bays, fuel storage, workshop repair speed, automated weather stations, and contract reputation tiers across **Tourism**, **Construction/Huts**, and **Alpine Rescue**.

### Centralized Branding Isolation (`res://data/brand_catalog.tres`)
- Personal builds use literal real-world names (`Air Zermatt`, `HB-Z...` registrations, `SA 315B Lama`, `Airbus H125`, `Airbus H130`, `Bell 429`, red/white star livery).
- All brand strings, livery colors, and logos live exclusively in `res://data/brand_catalog.tres` (never hardcoded in scripts or shaders), allowing a single-file swap to fictional homage branding if ever distributed publicly or commercially (`CLAUDE.md` Hard Rule 3).

---

## 11. Planned Folder Structure & Incremental Roadmap

### Target Layout (`games/air_zermatt/`)

```text
games/air_zermatt/
├── SPEC.md
├── project.godot                # Godot 4.6.3, Forward+, Jolt Physics 3D
├── addons/gut/                  # GUT 9.6.1 for headless GDScript tests
├── data/
│   ├── brand_catalog.tres       # Isolated branding & livery definitions
│   └── helicopters/             # HeliSpec .tres resources (h125, lama, h130, bell429)
├── assets/
│   ├── models/                  # Scripted or drop-in .glb sockets (helicopters, loads, props)
│   ├── audio/                   # Rotor, turbine, wind, warning, and radio stems
│   └── generated/               # Stylized pipeline output (manifest.json + chunks, git-ignored)
├── scenes/
│   ├── main.tscn
│   ├── proving_ground.tscn      # M1–M2 mechanics arena (before real map integration)
│   ├── helicopters/
│   ├── world/
│   └── ui/
├── scripts/
│   ├── flight/                  # HeliBody, Aerodynamics, SAS, WindField, DamageModel
│   ├── winch/                   # CoupledPendulum, VerletCable, SlingRig, SideHoist, HoverZone
│   ├── camera/                  # CameraRig (Diorama, TailChase, Cockpit + BellyMirror)
│   ├── world/                   # WorldConfig reader, StylizedChunkLoader, Landmarks, Windsock
│   ├── missions/                # Job contracts, scoring, rescue interrupts, marshallers
│   ├── business/                # FleetManager, Economy, Maintenance, ShiftClock, AIFleetSpline
│   ├── ui/                      # CockpitInstruments, KneeboardTablet, RadioSubtitles
│   └── audio/                   # HeliAudioSynth / BladeSlapController
├── shaders/                     # Flat-shaded alpine terrain, glacier, rotor-wash, tilt-shift
└── tests/                       # GUT headless unit tests (aerodynamics, ISA, pendulum, economy)
```

### Phased Build Roadmap

| Milestone | Scope & Key Deliverables | Verification Gate |
| :--- | :--- | :--- |
| **M1 — Flight, Camera & Diegetic Proving Ground** *(Mechanics First)* | Scaffold `games/air_zermatt/` (`project.godot`, Jolt 3D, GUT). Build stylized low-poly proving ground (`1,620 m` valley pad, `2,800 m` cliff/crevasse, `3,300 m` ridge pad, windsocks, cable obstacle). Implement scripted low-poly **Airbus H125** with cockpit gauges & belly mirror, Sim-cade aerodynamics (ISA density, IGE, ETL, ridge wind, soft VRS, SAS toggle), and all 3 cameras. | Headless `--import`, `--check-only`, `gdlint`, GUT tests (ISA density, thrust/torque math, SAS damping), plus local GPU flight feel test. |
| **M2 — Winch, Belly Longline & Side Rescue Hoist** | Implement two-body coupled pendulum solver + Verlet visual rope; Belly Cargo Longline & Side Rescue Hoist rigs; Ground-Crew hover zone + radio guidance; Dynamic Winch Framing in Diorama camera; emergency jettison; playable prototypes of all 4 job mechanics on the proving ground. | GUT constraint stability tests (zero NaN/explosion under max load & slack snap), hover-zone state machine tests, local flight test. |
| **M3 — Stylized Zermatt Map Profile Integration** *(after `v1.1.0` lands)* | Extend `pipeline/` with `--profile stylized_lowpoly` emitting flat-shaded Zermatt terrain chunks, chalets, bridges, lift cables/markers, low-poly larches, and `heliport`/`hut`/`station`/`peak` landmarks into `games/air_zermatt/assets/generated/`. Stream real Zermatt + Zermatt Heliport HQ into `air_zermatt`. | Pipeline deterministic SHA-256 tests, LV95 64-bit world-coord verification (`WorldConfig`), headless chunk load tests. |
| **M4 — Continuous Shift Loop, Damage & Owner Business Sim** | Morning briefing/rigging/fuel prep; continuous valley shift + live emergency rescue interrupts; graded damage/maintenance bays; fleet progression (`Lama -> H125 -> H130 -> Bell 429`); kneeboard dispatch tablet; visible 3D spline AI fleet. | GUT economy, weight/fuel ceiling, maintenance downtime, and shift-state tests. |
| **M5 — Polish, Audio, Godot 4.8 Upgrade & Phase 2 Winter Hook** | Full blade-slap/turbine/radio audio polish, optional upgrade of `games/air_zermatt/` to Godot 4.8 once stable, and shader-driven dynamic Winter snowline + ski/avalanche job expansion. | Full release gate + GPU visual/audio sign-off. |
