--[[
    dlac.lua — Ashita v4 addon entry point. dlac IS the equip engine: it reads
    player + inventory through AshitaCore and equips via its own authentic
    0x050/0x051 packets (feature\equipengine + dispatch.lua). The name is
    history — "dynamic LuaAshitacast" absorbed its host (ADR 0015) and the
    LuaShitacast purge (docs/design/lac-purge-plan.md) removed the last of it:
    one Lua state, one engine, one storage home (config\addons\dlac\<char>\).
    Old luashitacast\ trees are read-only IMPORT territory (Sets tab static /
    group imports; login auto-migration copies data in, never touches it).

    The library modules use the "dlac\\X" require prefix: <install>/addons/?.lua
    is appended to package.path, so require("dlac\\X") resolves to
    addons/dlac/X.lua. X carries the folder — require("dlac\\ui\\gearui") lands
    on addons/dlac/ui/gearui.lua. The five root files (utils, dispatch, chatfmt,
    profiles, gear) stay flat: require("dlac\\utils") is published API. GUI in
    ui\, data in data\, gear machinery in gear\, features in feature\, lib\.
]]--

addon.name    = 'dlac';
addon.author  = 'Mindie';
addon.version = '2027.01.02b';  -- date of the last shipped change (Ashita prints it at
                                -- load) -- bump alongside every commit that changes behavior
                                -- (03f = engine v163: the contest explains its own plan;
                                --  03g = one floating tray: Teleports + the E-Box crates;
                                --  03h = the pin menu: wearable-now only, icons, and
                                --  several pins on one slot;
                                --  03i = the tray is a COLUMN, top to bottom;
                                --  03j = the pin popup's width is MEASURED;
                                --  03k = item facts beside the pin menu;
                                --  03l = the pin cascade is compact + scrolls;
                                --  03m = item facts INSIDE the pin popup;
                                --  03n = the facts get a vote on the WIDTH;
                                --  03o = that width is PINNED, so the popup is static;
                                --  03p = the facts pad with LINES, not a Dummy;
                                --  03q = the pin popup's row budget is MEASURED;
                                --  03r = /dl unused: the wardrobe audit -- what is
                                --  in a Mog Wardrobe that nothing asks for;
                                --  03s = ...and the lockstyle advice says the whole
                                --  truth: move it anywhere, but keep owning it;
                                --  03t = engine v164: two of one weapon pair by
                                --  what is in your BAGS, not by a stamp written
                                --  once -- and the skill-0 Range families
                                --  (animators, soultrappers) get indexed at all,
                                --  loudly when they cannot be;
                                --  03w = the food register stops believing a
                                --  zone: an Instant Warp used seconds after a
                                --  loading screen was being recorded as a meal,
                                --  so the shipped food table now vouches for
                                --  what you ate and a pre-catalogue history
                                --  file heals itself on load;
                                --  03x = engine v166: MODE LOCKS -- while a mode
                                --  is active, the slots it locks come from ONE
                                --  named set and no trigger rule can move them,
                                --  and two modes locking one slot are FIRST
                                --  COME, FIRST SERVE -- the one that took it
                                --  holds it, the rest queue;
                                --  03y = engine v167: ...and that queue is
                                --  visible where you actually are -- a 'q' on
                                --  the Arbiter Monitor cell and an
                                --  '(n queued)' count on the Trigger Monitor,
                                --  both carrying who waits in the hover;
                                --  03z = /dl nm: which NMs are in this zone,
                                --  what pops them, and a ready-to-paste
                                --  FilterScan filter over the placeholder
                                --  spawn points -- straight from the server's
                                --  own phList, no camping notes required;
                                --  03za = your craft skills, under the glyphs
                                --  on the hobby bar -- and BLUE when they are
                                --  capped, read off the server's own blue-text
                                --  bit, so the bar says what the skills menu
                                --  says;
                                --  03zb = ...and under the Automations panel's
                                --  craft glyphs too, from the same shared cell;
                                --  04a = THE NM COMPENDIUM: /dl nm grew the real
                                --  disfavour curve (the 5% was never flat), live
                                --  drop tables with tiers and group shares, a
                                --  Treasure Hunter verdict per drop, passive
                                --  placeholder-round tracking counted by INDEX
                                --  and shown as a floor that goes stale rather
                                --  than a prediction -- and a window that
                                --  searches all of it by name, area or drop;
                                --  04b = ...and it has a door: an NM Compendium
                                --  row in the header menu, between Teleports and
                                --  Wishlist, opening the SAME window as
                                --  "/dl nm window" through the one entry point;
                                --  05a = THE SEED FAILURE NAMES ITSELF: the three
                                --  baseline seeders return a reason instead of a
                                --  bare false, the gate check says WHICH of the
                                --  four files is missing and where, the load
                                --  ledger probes the spine it never covered
                                --  (dispatch first -- every other require of it
                                --  is call-time under pcall, so it could fail in
                                --  total silence), and /dl check carries the
                                --  whole verdict for /dl report to ship;
                                --  05b = THE LEGACY-FALLBACK SWEEP: eight dead
                                --  `charBase() .. 'dlac\' ` compositions removed
                                --  across six files, setActive stops creating a
                                --  folder under luashitacast\, and the /dl debug
                                --  handoff readers lose a `dlac\` segment the
                                --  writer dropped at the purge -- so an engine
                                --  half can actually merge into a report again;
                                --  05c = the trigger `mode` condition is a
                                --  PICKER: the modes this job defines, a cycle
                                --  offering one entry per value, instead of a
                                --  name you had to spell right from memory;
                                --  05d = ...and a mode reference that no longer
                                --  resolves says so -- [missing mode] on the
                                --  rule and a banner over the tab, the same
                                --  pair a missing group has always had, because
                                --  a rule gated on a mode that does not exist
                                --  matches nothing and used to do it silently;
                                --  05e = AutoAmmo says a stock-out ONCE PER
                                --  ZONE: a weaponskill between shots walks a
                                --  different ladder, and the old latch read
                                --  that as the condition clearing -- so one
                                --  empty stack announced itself every few
                                --  seconds all fight;
                                --  05f = /dl giftbox: open every Goblin/Grand
                                --  Giftbox in your inventory, smallest first,
                                --  stopping before your bag is too full to
                                --  hold the next payout -- and paced by each
                                --  box's own count dropping, never by a
                                --  guessed delay;
                                --  05g = ...and the giftboxes get an icon in
                                --  the floating tray, under the E-Box crates,
                                --  drawn as the box's OWN in-game art -- plus
                                --  a longer beat between opens, because the
                                --  first field run met lag;
                                --  06a = Brigand's Eyepatch joins Other
                                --  Teleports, under the Tidal Talisman: a
                                --  head-slot Teleport (Norg) whose use delay
                                --  is 15s, not the family's 30 -- and it
                                --  stays visible to set building, being real
                                --  fishing gear;
                                --  06b = ...and it displays in the fishing
                                --  panel too -- the undisplayed ruling rested
                                --  on "nothing in-game mentions them", and a
                                --  player turned up holding one;
                                --  06d = ...in its OWN Crooked Jones row, not
                                --  the Mariners column: it is bought with
                                --  DOUBLOONS in Norg, a third fishing
                                --  currency, and the id that sits beside the
                                --  venture block never meant otherwise;
                                --  06f = the whole Sinister Stash is on the
                                --  fishing panel -- seven rows with prices,
                                --  three of which own no catalog id and say
                                --  so by drawing no icon -- and the Expert
                                --  Angler tooltip both stops calling the
                                --  Eyepatch venture gear AND gets its percent
                                --  signs back: SetTooltip is printf, and the
                                --  bare '%' had been eating the character
                                --  after it since the note shipped;
                                --  06g = ...and the Stash rows get their art:
                                --  the Chart and the Hook by LIVE item id
                                --  (9426 / 9420 -- ids the catalog does not
                                --  carry and the public server clone gives to
                                --  other items entirely), the Red Crab Mount
                                --  from assets\redcrab.png, because a mount
                                --  is not an item to have an id at all;
                                --  06h = /dl giftbox grows two more families:
                                --  the Goblin Gatherbox and the Tiny/Timeworn/
                                --  Titanic Tackleboxes open in the same run,
                                --  same space gate, same count-drop pacing --
                                --  the command answers to /dl box(es) too, and
                                --  every line it prints now says "box"; and its
                                --  tray icon stops being CW-only -- it is a
                                --  PLACE gate now, at an E-Box for a Crystal
                                --  Warrior, in town for everyone else;
                                --  06j = the Red Crab Mount's icon is real:
                                --  the 32x32 anti-aliased crab of the six
                                --  Henrik sent, because the row draws at 18px
                                --  beside game item icons that are themselves
                                --  32x32 downscaled -- the pixel-art variants
                                --  are one 16px sprite upscaled and shimmer
                                --  at any non-integer size;
                                --  06k = the Mamool Ja, Lamia and Troll Troves
                                --  join /dl giftbox -- and reading the live
                                --  item table to add them showed the four
                                --  giftbox rungs have NEVER matched: the game
                                --  calls them Gob. Giftbox (sm/md/lg/gr), so
                                --  the substring caught them while the ladder
                                --  ranked all four unknown and opened the
                                --  GRAND first, the reverse of the rule;
                                --  06l = BROWSE ANOTHER JOB: a job picker at the
                                --  top of the Gear window points the editors --
                                --  Sets, Triggers, Groups, Modes, Blueprints,
                                --  Weights -- at another job's files, as if you
                                --  were on it at level 75. Editing only: nothing
                                --  equips, and the Equipped tab says so rather
                                --  than guessing a worn set it cannot know;
                                --  06m = troves confirmed opening in game, so
                                --  the beat between opens comes down 1.2s ->
                                --  1.0s (Henrik's fourth field call on that
                                --  number);
                                --  06n = ...and the trove names are confirmed
                                --  against the CLIENT at last, off a log line
                                --  rather than the server table: "Mindie uses
                                --  a Troll trove", "Lift uses a Mamool Ja
                                --  trove" -- word for word what the ladder
                                --  already carried. A Halvung rung that 06m
                                --  added on a misremembered name comes back
                                --  out; it had opened fine either way, which
                                --  is the whole lesson -- the substring opens
                                --  boxes, the ladder only orders them, so
                                --  "it worked" can never confirm a name);
                                --  06o = three work blocks land together: equip
                                --  packets get their own module (feature\
                                --  gearpackets) with the batch question settled
                                --  at the send site; the slot the SERVER holds
                                --  shut is struck out wherever gear is drawn
                                --  (the tab, the floating window, the pin menu)
                                --  from ONE shared reader; and copying a rule to
                                --  a job dlac has never used INSTANTIATES that
                                --  job entry first, instead of writing a rule
                                --  into a file with nothing to target;
                                --  07a = SERVER-AGNOSTIC RENDERING + SURFACES:
                                --  lib\imguicompat wraps the three imgui calls
                                --  whose shapes changed in the newer Ashita
                                --  binding (BeginChild's border bool ->
                                --  ImGuiChildFlags; ImageButton/Image), keyed
                                --  on the BINDING so old builds run untouched;
                                --  and lib\featuregate gates tabs + menu rows
                                --  per server pack (servers\<id>\features.lua)
                                --  with per-character overrides under Menu >
                                --  Settings > Features -- AscensionXI ships
                                --  gear-only: Equipped, All Equipment, Sets,
                                --  Triggers;
                                --  07b = GEAR VAULT slice 1 (AscensionXI only):
                                --  the 0x1E0 wire client + the read-only
                                --  vault mirror as a pack module -- vaulted
                                --  gear is OWNED (never available), prune is
                                --  vault-safe, /dl vault answers; design in
                                --  docs/design/gear-vault-integration.md;
                                --  07c = the server RENAMED: the Vanaheim
                                --  pack is now servers\ascensionxi\ --
                                --  same pack, new id/name, and the
                                --  per-install flag config\addons\dlac\
                                --  server.lua must now read
                                --  return { server = 'ascensionxi' };
                                --  30a = THE SERVER IS ASKED, NEVER ASSUMED
                                --  (the brother's first install mounted cexi
                                --  silently): no flag file -> detection off
                                --  the Ashita boot config (servers\<id>\
                                --  detect.lua -- only cexi ships one), and
                                --  failing that a first-run chooser window
                                --  writes the flag (also Menu > Settings >
                                --  Server). Index order never chooses again.
                                --  Base tabs reordered (Gear Vault > Sets >
                                --  Triggers > All Equipment > Equipped, via
                                --  uihost.TAB_RANK); Gear Vault tab reworked:
                                --  options behind a cog, wardrobe wording
                                --  (no "shelf"), the city gate is a calm
                                --  notice in the field instead of a full-
                                --  wardrobe complaint, and the additions
                                --  engine obeys the VAULT LAW -- only gear
                                --  the vault holds is ever pushed into a
                                --  layout, never bag/unowned gear;
                                --  30b = Henrik's same-day field round: the
                                --  tab ORDER is folded into the bar's ID
                                --  (this ImGui build keeps a known bar's
                                --  tab order, and its context outlives an
                                --  /addon reload -- only a new ID reorders);
                                --  [wanted] tags + Store-wanted CUT (the
                                --  player curates); vault-row button is
                                --  'Add to Mog Wardrobe'; the header's
                                --  'N pieces stored' sentence becomes the
                                --  Vault (N) sub-tab count, fresh = silent;
                                --  30c = the module list is a CODE fact:
                                --  hand-maintained servers\<id>\modules.lua
                                --  outranks the GENERATED manifest.modules
                                --  (gen_pack.py once emitted {} and the
                                --  Gear Vault silently never loaded -- the
                                --  brother's install, again); /dl check +
                                --  pack_lint print the list and its source;
                                --  09.08a = the VAULT IS A SOURCE OF TRUTH
                                --  for gear.lua: the scan walks the mirror's
                                --  rows like bag slots (a piece stored before
                                --  dlac's first run now reaches the + Add
                                --  picker) and a fresh mirror schedules the
                                --  same debounced add-only sync a bag packet
                                --  does;
                                --  08b = /dl vault prints its EVIDENCE: last
                                --  send, last reply (status by NAME), the
                                --  client's verdict, next try -- "stale, 0
                                --  rows" was two silent paths (a refused
                                --  status, an unreadable HELLO) wearing one
                                --  readout on prod;
                                --  09.09a = the imgui shim reads the BINDING,
                                --  not a lib global: an AscensionXI install
                                --  with a new Ashita.dll but an older
                                --  libs\imgui.lua had no ImGuiChildFlags
                                --  enum, so the shim stayed inert and every
                                --  tab died again (BeginChild bool,
                                --  ImageButton shape); now ImageWithBg /
                                --  GetVersion() on the userdata count too,
                                --  and the decision is ONE readable line in
                                --  load-report.txt and /dl check;
                                --  09.12a = AscensionXI custom equipment and
                                --  numeric gathering bonuses, engine v168;
                                --  09.30a = the Gear Vault syncs on events:
                                --  no 8 s beat, quiet in the field, your
                                --  edits show at once, server pushes;
                                --  10.01b = a set draws the vault's only copy
                                --  of a piece even when it is augmented;
                                --  10.01c = vault/HELM requests wait 0.3 s after
                                --  another addon's 0x1E0 (Nexus), like Nexus does;
                                --  10.01d = ...and no longer mistakes its own;
                                --  10.01e = no vault write retry after 3.5 s (the
                                --  server's replay window), and an unreadable
                                --  edit ack no longer stalls the layout engine;
                                --  10.04a = AscensionXI Digging tab: the server's
                                --  digging status, its dig table, and dug
                                --  items into the Mog Case/Satchel by whole stacks;
                                --  10.05a = the shared 0x1E0 gate takes turns
                                --  (T4): the module that has waited longest
                                --  sends next, so Gear Vault paging no longer
                                --  holds HELM, digging or ascension back;
                                --  10.07a = the Arbiter Monitor explains AutoAcc
                                --  decisions, and players can recover manual
                                --  Gear Vault layouts from the UI;
                                --  10.09a = AscensionXI catalog: the four guild
                                --  crafting headpieces replace the old guild
                                --  gloves/Caduceus bonuses, keeping Artisan at +10;
                                --  10.09b = the Nexus link answers previews: the
                                --  pieces the lock would wear for a recipe and how
                                --  they change the worn numbers, for Nexus's odds;
                                --  10.09c = the Anchor Ring joins the Teleports
                                --  menu's Exp rings, usable from there or with
                                --  /dl xp anchor;
                                --  10.09d = HELM storage counts every find of a
                                --  multi-roll swing, moves top up a stack in
                                --  either bag first, and a zone line keeps the
                                --  dig/HELM counts;
                                --  10.10a-e = the AscensionXI White Mage flower
                                --  gauge: shows itself under Afflatus Solace or
                                --  Misery, /dl gauge to show, hide, scale or demo;
                                --  10.10f = the gauge waits for the server's first
                                --  state, so a server without it shows nothing;
                                --  10.10g = the AscensionXI DNC Status Job helper:
                                --  Perpetual Step's memory, Unbroken Rhythm's
                                --  stacks and price, the Steps on your target;
                                --  10.11a = AscensionXI catalog: Refresh +2 on the
                                --  four high-level Refresh bodies, Sleep Arrow and
                                --  Sleep Bolt get +100 ranged accuracy;
                                --  10.12a = AscensionXI Gathering Gear settings:
                                --  "Always on" turns Equip near Points on at every
                                --  login, "Show HELM badge" hides the floating badge;
                                --  10.12b = Gear Vault: the layout's right-click
                                --  acts on the first click -- it waits for the
                                --  copy's location instead of asking for a second;
                                --  10.13a = smoother frames: a gear pass with
                                --  everything already on no longer walks every
                                --  bag (it did ~6 times a second -- the stutter
                                --  in frame graphs), a walk that found nothing
                                --  is not repeated until the bags change, idle
                                --  dig/HELM movers read no bag, AutoAcc indexes
                                --  set bonuses, and the AscensionXI wire log
                                --  writes in batches;
                                --  10.13b = the equip bags are KEPT: walked once,
                                --  then only the slot an inventory packet names
                                --  is read again -- no every-second bag count, no
                                --  walk per gear swap; a piece about to go on is
                                --  checked where it sits;
                                --  10.13c = /dl perf: every frame timed on the
                                --  player's own machine -- what dlac did in it,
                                --  the files it touched, gear packets and garbage
                                --  -- into one file for support;
                                --  10.13d = a gear swap no longer re-runs the
                                --  gear library sync (the packet after every
                                --  equip carries nothing), the Trigger Monitor
                                --  reads what fired from memory instead of a file
                                --  written on every decision, and the Gear Vault
                                --  stamps a worn piece once an hour, not once a
                                --  minute -- the three biggest spikes /dl perf
                                --  found on a friend's machine;
                                --  10.13e = the floating windows cost half: the
                                --  theme goes on once a frame instead of once per
                                --  window, what you wear and who you are are KEPT
                                --  until a packet says they changed, the windows
                                --  share one player read per frame, and the WHM
                                --  gauge stops reading every other job's buffs
                                --  every frame;
                                --  10.14a = Sets: Manage... > Copy to... writes
                                --  the set into other jobs (same name, backed
                                --  up, unwearable pieces left out and named);
                                --  10.14b = the set builder counts a twin in the
                                --  Gear Vault: Ring2 offers the Beetle Ring +1
                                --  Ring1 already uses when the second copy is
                                --  vaulted, so the vault pulls both; with
                                --  "Available only" ticked, bags only;
                                --  10.14c = review fixes: Copy to skips a job
                                --  that can wear none of the set instead of
                                --  writing it empty, warns before replacing a
                                --  set in an old job file, and names only the
                                --  Mode gates that went; the windows' player
                                --  snapshot ages out if the frame clock stops;
                                --  10.14d = Gathering Gear (AXI): the skill
                                --  table sits above the gear grid;
                                --  10.15a = Fishing Gear on AscensionXI: the
                                --  server's fishing tables, Fishing points and
                                --  the skill in tenths (op 0x83), Fennella's
                                --  shelf with the fishing caps, the +10 hook
                                --  rule in the target window, and catches into
                                --  the Mog Case/Satchel by whole stacks;
                                --  10.15b = the catch mover moves fish only;
                                --  trash (the server's non-fish catches) has
                                --  its own Move trash too switch, off by default;
                                --  10.15c = MaxMP on AscensionXI: its Gear
                                --  Helpers row and panel are on there;
                                --  10.16a = race-specific gear says who may wear
                                --  it ("Hume male only") beside the slot, not
                                --  as an EQUIPMENT_ONLY_RACE+1 stat;
                                --  10.17a = engine v172: the Pet conditions test
                                --  YOUR PET's element against the day and the
                                --  weather -- petDayWeatherBonus, petWeatherMatch,
                                --  petDayMatch -- for the Summoner's day/weather
                                --  perpetuation gear, in Default and Ability alike;
                                --  10.17b = AscensionXI catalog: Pebble for every
                                --  job, Sleep Bolt/Arrow at level 15, Chocobo
                                --  Torque at level 1, and the fishing rules say
                                --  a skill-up can be 0.1-0.4;
                                --  10.17c = the fish window says what a skill-up
                                --  from that fish is worth: 0.1-0.4 from a fish
                                --  10+ above your base skill, else 0.1;
                                --  10.18a = engine v173: the Sets tab's Set Type
                                --  (Normal / 1-Hit WS / Duelist Stance) replaces
                                --  the Stance Set checkbox; a 1-Hit WS set lets
                                --  AutoAcc count the first hit's +100 ACC;
                                --  10.19a = Nexus puts the Debahocho on for
                                --  cooking: a piece's latents for its own slot
                                --  count in the craft numbers (main-hand
                                --  Cooking +2 / +3);
                                --  10.19b = AscensionXI catalog: Dancer can wear
                                --  the Mercurial Kris;
                                --  10.21a = Nexus's NQ only: dlac wears
                                --  Craftsman's Restraint, an HQ block in every
                                --  craft;
                                --  10.22a = 10.19a-b on top of 10.21a: the
                                --  manifest goes to fmtver 19, so one 10.21a
                                --  wrote rescans and gets the Debahocho;
                                --  10.22b = Duelist Stance counts the
                                --  Duelist's relic pieces' Focus/Trance stats
                                --  (AXI #1022);
                                --  10.22c = #1022's six ability stats get
                                --  names (Focus Dur., Twin Burst% ...) and
                                --  weights instead of raw server names;
                                --  10.22d = Set Type Composure: Red Mage's
                                --  support stance, the Composure-only stats
                                --  of the Warlock's and Duelist's pieces;
                                --  10.25a = AscensionXI October 25 refresh:
                                --  Paladin's weapons, Artifact and relic
                                --  gear, Set Types Divine Guard and Divine
                                --  Fury, the Rekindled Rapiers' stance stats;
                                --  10.28a = engine v174: MaxMP never puts a
                                --  hat on over a hooded body -- a Head
                                --  battery goes on and off with the Body
                                --  battery that replaces the cloak;
                                --  10.29a = engine v175: PetAction's
                                --  Avatar-Rage cascade -- Rage: Physical,
                                --  Magic, Hybrid or Breath, what the
                                --  avatar's Blood Pact: Rage deals, so one
                                --  rule gears every pact of a kind;
                                --  10.29b = the hover card and the pin
                                --  popup list a piece's stance bonuses,
                                --  one line per stance;
                                --  10.31a = the Paladin gauge forgets its
                                --  points at a zone-out, as the server
                                --  clears them at every zone-in;
                                --  10.31b = the Gear Vault says when the
                                --  LAYOUT is full, not the wardrobe, and
                                --  names the bag pieces holding empty
                                --  slots; they go first in Choose what to
                                --  remove; Remove from layout and withdraw;
                                --  10.31c = AscensionXI November 1 refresh:
                                --  Summoner's Artifact and relic gear and
                                --  Onslaught staves, Grand Aketon, digging
                                --  in Caedarva Mire; Ward TP Kept and No
                                --  Departure Threat get names;
                                --  11.02a = Group Ironman's Shared Vault: a
                                --  third Gear Vault tab for characters in a
                                --  group -- take a piece the group shares,
                                --  share one of yours, one per click;
                                --  11.03a = PetAction's Avatar-Ward: any
                                --  Blood Pact: Ward; the stat panels' Pet
                                --  section (Avatar Attack, Accuracy, Magic
                                --  Attack Bonus, Magic Accuracy) and
                                --  AscensionXI's pet stats in the catalog;
                                --  Stance Gates in the Behaviour popup: a
                                --  piece worn only while Composure, Divine
                                --  Guard ... is on you;
                                --  11.04a = the lockstyle picker's search
                                --  finds the full item name too: "iron
                                --  musket" finds Irn.Msk. Armet and I.M.
                                --  Cuirass +1;
                                --  11.04b = a former member's grace month
                                --  in the Shared Vault tab: share with the
                                --  group as before, but Take is dim;
                                --  11.04c = a new character's first login says
                                --  "New profile created" instead of printing
                                --  "cannot read gear.lua" errors;
                                --  11.06a = AutoAcc at ranged attacks
                                --  (engine v176): a ranged attack's set
                                --  takes its AutoAcc pieces off once the
                                --  ranged hit rate reaches the cap without
                                --  them, engaged or not; not engaged, every
                                --  AutoAcc slot wears its normal pick; and
                                --  Gear Helpers > AutoAcc > Settings chooses
                                --  whether Trigger rules, mode and stance
                                --  entries and level ranges override it;
                                --  11.06b = a trigger condition on every
                                --  handler: inNationControl, true in a
                                --  conquest region your nation holds, false
                                --  in one it does not;
                                --  11.06c = Sets > + Add drops its title and
                                --  usage line; "Show gear I don't own" and
                                --  Type sit beside Sort, so the popup is about
                                --  as wide as its list;
                                --  11.07a = CEXI /dl giftbox opens the
                                --  Domain Coffer and Domain Coffer +1;
                                --  11.07b = AscensionXI November 8 refresh:
                                --  Ranger's Artifact and relic gear,
                                --  Sniping Bow and the Onslaught bows; the
                                --  job rings' latents read "HP over 75%";
                                --  11.10c = the texture queue is pumped from the
                                --  frame beat: ui\filetex no longer registers a
                                --  d3d_present handler mid-draw, which made an
                                --  older Ashita (CatsEyeXI) unload dlac;
                                --  11.11b = AscensionXI's accuracy box no
                                --  longer says "Starting" for a whole session
                                --  after a late load or a reload: it connects
                                --  in game without a zone line, and a server
                                --  that doesn't answer is asked less and less
                                --  often, at most three times a minute;
                                --  11.11c = a ring, earring or other timed
                                --  Teleports use warns "Stop moving" 2s
                                --  before it goes off -- run until then;
                                --  11.13a = Menu > Settings > Window size (and
                                --  /dl uiscale): dlac's windows at 70-150%,
                                --  for the bigger font newer Ashita draws with;
                                --  11.13b = Settings in four tabs -- Display,
                                --  Gear, Features, Advanced -- instead of one
                                --  ever-taller column;
                                --  11.13c = Window size: button heights and
                                --  widths, the slot grid, the stats panel and
                                --  the Triggers section list follow the scale;
                                --  11.15b = AscensionXI November 15 refresh:
                                --  Dragoon's Artifact and relic gear, Peregrine
                                --  and the Onslaught lances, the Courier's
                                --  Ring, and a new stat, Spirit Link TP Kept;
                                --  11.15c = AscensionXI's Courier's Ring in
                                --  the Teleports menu, beside Warp: /dl courier;
                                --  11.15d = Gear Vault filters: my job only, a
                                --  level range, hide NQ when I own the HQ, and
                                --  crafting and gathering gear show/hide/only;
                                --  11.16a = AscensionXI's Courier's Ring is the
                                --  Lifter's Ring, after Lift who asked for it:
                                --  the row reads Lifter and the command is
                                --  /dl lift, and /dl lift off uses it too;
                                --  11.16b = AscensionXI catalog refresh: Star
                                --  Band, Light Crossbow for THF, Leaping Boots
                                --  for MNK;
                                --  11.17a = controller navigation (Menu >
                                --  Settings > Controller): a two-button combo
                                --  hands the pad to dlac's windows and back;
                                --  it opens the Teleports menu when no dlac
                                --  window is up; L1/R1 switch tabs;
                                --  11.17b = binding the controller's open /
                                --  close combination switches the feature on;
                                --  11.17c = controller: removing a piece from
                                --  a slot's list leaves the cursor on the next
                                --  piece's x, not up on Commit;
                                --  11.17d = controller: picking a slot puts
                                --  the cursor on + Add, and adding a piece
                                --  keeps the cursor where it was in the list;
                                --  11.17e = Settings > Controller: the binding
                                --  no longer runs under its Bind button;
                                --  11.18a = AscensionXI's Star Band in the
                                --  Teleports menu's Exp rings: /dl xp star;
                                --  11.19a = a pet's monster move loses the
                                --  resource's trailing NUL, so a PetAction
                                --  rule naming the move matches: AXI-139;
                                --  11.19b = Sprinter's Shoes in the Teleports
                                --  menu, beside the Chocobo Whistle:
                                --  /dl sprint, AXI-138;
                                --  11.20a = AscensionXI's Defensive Shell
                                --  reaches PetAction rules under its name,
                                --  not the client's ".": AXI-139;
                                --  11.20b = a trigger condition in the Player
                                --  menu of every handler: SubJob, a dropdown
                                --  of the jobs (engine v178);
                                --  11.21h = the Shared Vault tab says why a
                                --  take above your highest job level is
                                --  refused: AscensionXI's Group Ironman
                                --  level gate;
                                --  11.23a = an item the server renamed takes
                                --  its new name in your saved gear at login
                                --  (the Courier's Ring is the Lifter's Ring):
                                --  AXI-157;
                                --  11.23b = AscensionXI November 23 refresh:
                                --  Samurai's Artifact and relic gear, Magoroku,
                                --  the Forsaken and Rekindled great katanas,
                                --  the Awakened weapons and three Onslaught
                                --  rewards; Set Types Hasso and Seigan, and
                                --  both as Stance Gates;
                                --  12.01a = Nexus's NQ only wears a guild
                                --  ring when there is no Craftsman's
                                --  Restraint, no goal but nq wears a ring that
                                --  blocks HQ, and one left on comes off:
                                --  AXI-218;
                                --  12.07b = a pack's teleports.lua changes a
                                --  teleport row: AscensionXI's Return Ring
                                --  reads Home nation, AXI-91;
                                --  12.08a = the Gear Vault's right-click adds
                                --  a piece to the MW layouts of every job that
                                --  can use it, AXI-258;
                                --  12.25a = shared AutoAcc choices per job and
                                --  Keep AutoAcc on both set builders, AXI-375;
                                --  12.27c = AscensionXI Gear Planner import,
                                --  Wishlist and stat direction fixes, AXI-284)
addon.desc    ='Gear sets, triggers and live stats with level scaling -- dlac equips your gear itself.';

-- Load BEACON ('/dl check' field round, 2026-07-23): written by PLAIN io at
-- the very top of load, before anything else can fail. Its absence after an
-- /addon reload = THIS file did not execute (load error -- Ashita prints it
-- in red -- or a different install); its version line names the code that
-- DID load; the module loop appends its ledger at the bottom of the file.
-- It also exercises the exact write path the debug reports use.
pcall(function()
    local p = AshitaCore:GetInstallPath() .. 'addons\\dlac\\debug\\';
    if ashita and ashita.fs and ashita.fs.create_directory then ashita.fs.create_directory(p); end
    local f = io.open(p .. 'load-report.txt', 'w');
    if f ~= nil then
        f:write(('dlac %s loading at %s\n'):format(addon.version, os.date('%Y-%m-%d %H:%M:%S')));
        f:close();
    end
end);

require('common');

-- Resolve the profile-style "dlac\\X" requires to addons/dlac/X.lua in the addon state.
pcall(function()
    package.path = package.path .. ';' .. AshitaCore:GetInstallPath() .. 'addons\\?.lua';
end);

-- THE FRAME PROFILER (/dl perf, 2026-10-13) -- before anything registers an
-- event or opens a file: it wraps both for this Lua state, so a window can
-- time every handler and every file dlac touches on the player's own machine.
-- Disarmed, a wrapper costs one table read. See feature\frameprof.lua.
pcall(function()
    require('dlac\\feature\\frameprof').install();
end);

-- THE IMGUI-BINDING SEAM: newer Ashita builds ship ImGui 1.90+, where
-- BeginChild's border bool became ImGuiChildFlags and ImageButton/Image
-- changed shape -- every dlac call site speaks the OLD shapes. Detect the
-- binding once and wrap the three entries so both builds render (plus the
-- three text widgets, which draw '%%' literally there); on the old binding
-- this wraps nothing at all. Must run before the first frame -- see
-- lib\imguicompat.lua for the whole story.
pcall(function()
    require('dlac\\lib\\imguicompat').install();
end);
-- ...and the decision it took, into the load beacon: a mixed install (new
-- Ashita.dll, older libs\imgui.lua) once left the shim inert with nothing
-- on disk saying so -- three red tab errors were the only readout.
pcall(function()
    local okc, ic = pcall(require, 'dlac\\lib\\imguicompat');
    local line = (okc and type(ic) == 'table' and type(ic.status) == 'function')
                 and ic.status() or ('imgui shim UNREADABLE: ' .. tostring(ic));
    local f = io.open(AshitaCore:GetInstallPath() .. 'addons\\dlac\\debug\\load-report.txt', 'a');
    if f ~= nil then f:write(line .. '\n'); f:close(); end
end);

-- THE SERVER SEAM (ADR 0035): discover the shipped server packs, pick the
-- active one, and mount its data files into the virtual dlac\data\ namespace
-- -- BEFORE anything can require data. Every later pcall(require,
-- 'dlac\\data\\X') resolves through the active pack, or degrades exactly as
-- a missing file always has. A failure here means NO pack: neutral defaults,
-- capabilities off, and /dl check says so.
pcall(function()
    require('dlac\\gear\\serverpack').init();
end);

-- Load THIS character's gear from their config folder, so the GUI shows your
-- real gear instead of the bundled empty template. Preloads package.loaded so every
-- module's require("dlac\\gear") returns it. Falls back to the template if none found.
-- Candidate order: the native home (config\addons\dlac\<char>\ -- live when the
-- native-engine flag is on), then the legacy LuaAshitacast homes.
pcall(function()
    local party = AshitaCore:GetMemoryManager():GetParty();
    local name  = party:GetMemberName(0);
    local id    = party:GetMemberServerId(0);
    if name == nil or name == '' or id == nil then return; end
    local candidates = {};
    pcall(function()
        local prof = require('dlac\\profiles');
        local d = prof.dataDir();
        if d ~= nil then candidates[#candidates + 1] = d .. 'gear.lua'; end
    end);
    -- (The legacy-home candidates died in the purge: the boot reads only the
    -- native home; old trees are the IMPORTERS' territory, and auto-migration
    -- carries a straggler's gear.lua in before this matters.)
    for _, p in ipairs(candidates) do
        local present = false;
        local fh = io.open(p, 'r'); if fh ~= nil then present = true; fh:close(); end
        local chunk, lerr = loadfile(p);
        if chunk ~= nil then
            local ok, g = pcall(chunk);
            if ok and type(g) == 'table' then
                package.loaded['dlac\\gear'] = g;   -- routine: no chat line (see the banner)
                break;
            end
            -- A gear.lua that EXISTS but won't load used to fall through in
            -- silence, leaving the bundled empty template in package.loaded: the
            -- GUI shows no gear, every scan calls every item new, and nothing
            -- anywhere says a real inventory is sitting on disk one bad entry
            -- away. Never silent again.
            print('[dlac] gear.lua exists but failed to load: ' .. tostring(g));
            print('[dlac] running on an EMPTY inventory -- /dl commit names the entry at fault.');
        elseif present then
            print('[dlac] gear.lua will not parse: ' .. tostring(lerr));
            print('[dlac] running on an EMPTY inventory until it does.');
        end
    end
end);

-- (The LEGACY SEEDER lived here until the LuaShitacast purge, Phase 1 -- it
-- copied utils/dispatch/chatfmt/profiles.lua + a gear template into
-- config\addons\luashitacast\<char>\dlac\ every 5s so LAC's state could
-- require them. Nothing writes under luashitacast\ anymore: that tree is
-- read-only import/migration territory. See docs/design/lac-purge-plan.md.)

-- The storage watch: the addon loads at Ashita boot -- BEFORE login -- so the
-- gear preload above finds no character; the ~5s watch below retries FOREVER.
-- Its whole job now is the native home: the first-run decision, the one-time
-- auto-migration of legacy data INTO config\addons\dlac\<char>\ (copy only,
-- legacy files stay put), and the fresh-job auto-setup. (The LAC seeding half
-- and the LAC-alive polite ask died in the purge, Phase 1; the coexistence
-- tripwire in equipengine remains the hard backstop against a foreign engine.)
local function maintainStorage()
    -- Native, always (purge Phase 2): no first-run decision, no flag, no
    -- undecided state -- the manufactured-evidence bug family (07-23, 07-27)
    -- is structurally gone. The beat carries legacy data INTO the native home
    -- (engineAutoMigrate -- copy-only, Henrik's keep) and auto-creates a
    -- fresh job's baseline.
    pcall(function()
        local prof = require('dlac\\profiles');
        prof.engineAutoMigrate(print);
        -- FRESH-INSTALL AUTO-SETUP (issue #91): silently create this
        -- character+job's baseline when it is missing -- storage, gear
        -- inventory, base sets, starter triggers -- so a new player never
        -- touches Setup. No-ops until gearui has configured setupui and for
        -- a not-ready job; a disk failure names itself and retries. See
        -- setupui.autoSetupNative for the full gate list.
        pcall(function()
            local setup = require('dlac\\ui\\setupui');
            if type(setup.autoSetupNative) == 'function' then setup.autoSetupNative(); end
        end);
    end);
end
maintainStorage();
local _seedAt = 0;
ashita.events.register('d3d_present', 'dlac-seed-watch', function()
    -- Session-only reset for the bar-LESS Chocobo sibling: the craft/helm/fish
    -- switches get reset for free because their floating bar calls isEnabled()
    -- (-> loadState) every frame; chocoui has no bar, so a stale enabled=true from
    -- last session would let the ENGINE glue riding gear on at login before any
    -- loadState runs. Force it here (idempotent -- self-limits via chocowatch's
    -- _stateLoaded once charDir() is available), OUTSIDE the 5s throttle so it
    -- lands on the first post-login frame, before the engine's first Default read.
    pcall(function()
        local cw = require('dlac\\feature\\chocowatch');
        if type(cw) ~= 'table' then return; end
        if type(cw.loadState) == 'function' then cw.loadState(); end
        -- Drain any dig-obtained item ids the 0x02D packet handler stashed on the
        -- network thread -- ratchet + save + announce here on the MAIN thread.
        if type(cw.pumpObtains) == 'function' then cw.pumpObtains(); end
    end);
    -- The server-pack modules' beat (ADR 0035; the prestige mirror's old
    -- seat, 2026-08-10, now generic): every mounted module's pump, contained.
    -- Main thread only (the chocowatch rule); a no-op with nothing mounted.
    pcall(function()
        local sm = require('dlac\\feature\\servermods');
        if type(sm) == 'table' and type(sm.pump) == 'function' then sm.pump(); end
    end);
    -- The Action sequencer's frame pump (issue #138): advance any live sequence
    -- (verify worn -> fire -> release) against the live gear/command io. A no-op
    -- when idle; contained, so a bad frame never breaks present.
    pcall(function()
        local aseq = require('dlac\\feature\\actionseq');
        if type(aseq) == 'table' and type(aseq.pump) == 'function' then aseq.pump(); end
    end);
    -- The external-claim mailbox's frame pump (2026-08-01): expire lapsed leases,
    -- tell their holders, die with the world. Pumped from HERE, not from a
    -- d3d_present handler of its own, for the actionseq reason AND one of its
    -- own: the engine requires this module lazily, on the first dispatch, so a
    -- self-registered listener would not exist until dlac had already equipped
    -- something -- and an addon that claimed before that would be answered by
    -- nobody. Required here, it is listening from the first frame.
    pcall(function()
        local ex = require('dlac\\feature\\extclaim');
        if type(ex) == 'table' and type(ex._pump) == 'function' then ex._pump(); end
    end);
    -- The Nexus link's frame beat (2026-10-04, AscensionXI's crafting window):
    -- pick and lock the gear for the recipe Nexus named, answer "ready" once it
    -- is on, end the lock when the player moves. Beaten from here for
    -- extclaim's reason: listening from the first frame. Idle and free when no
    -- Nexus is talking.
    pcall(function()
        local nl = require('dlac\\feature\\nexuslink');
        if type(nl) == 'table' and type(nl._pump) == 'function' then nl._pump(); end
    end);
    -- The engage/target edge service's frame pump (issue #139): the packet_out
    -- handler stashes decoded edges on the NETWORK thread and does nothing else;
    -- this drains them HERE -- debounce, entity name, subscriber callbacks -- so
    -- no chat/IO/entity read ever runs on the packet thread (the chocowatch
    -- rule). A no-op when the queue is empty.
    pcall(function()
        local ew = require('dlac\\feature\\engagewatch');
        if type(ew) == 'table' and type(ew.pump) == 'function' then ew.pump(); end
    end);
    -- Drain personal tag history before combat consumers read this beat.
    pcall(function() require('dlac\\feature\\mobtag').pump(); end);
    -- The texture loader's queue (two large-collection textures per frame, the
    -- Stable's portraits). Pumped from HERE because ui\filetex is first required
    -- mid-draw, and a handler it registered itself would be added while
    -- d3d_present is dispatching -- which an older Ashita (CatsEyeXI's) answers
    -- by calling a nil and unloading dlac. Both caches retire old draws here.
    local items = package.loaded['dlac\\ui\\itemicons'];
    if items and items.advance then items.advance(); end
    pcall(function() require('dlac\\ui\\filetex').pump(); end);
    -- The combat state service's beat (feature\combat): engaged / target /
    -- targetChanged / first-swing, published to subscribers once per dispatch
    -- beat. It runs AFTER engagewatch's pump on purpose -- the edges that pump
    -- accepted are what answer `targetChanged` authoritatively this beat. Reads
    -- nothing at all while nothing is subscribed, so it is free on every job that
    -- has no combat helper installed.
    pcall(function()
        local cbt = require('dlac\\feature\\combat');
        if type(cbt) == 'table' and type(cbt.pump) == 'function' then cbt.pump(); end
    end);
    -- The pet vitals service's beat (issue #140): publish presence / HP% / TP /
    -- name to its subscribers once per dispatch beat, so a Job helper's rule
    -- (BST's Reward threshold) sees the same pet the engine does. The service
    -- throttles itself to TICK_S and does not read the world at all while
    -- nothing is subscribed, so this call is free on every other job.
    pcall(function()
        local pv = require('dlac\\feature\\petvitals');
        if type(pv) == 'table' and type(pv.pump) == 'function' then pv.pump(); end
    end);
    -- Job-helper keybinds (2026-07-30): a helper's key exists while you are on
    -- its job with its pill on, so the group is re-synced on a beat rather than
    -- installed once -- there is no job-change event to hang it on, and the
    -- registry leaves an unchanged bind completely alone. Throttled to 1s
    -- inside, and free on a character with no module declaring a key.
    pcall(function()
        local jh = require('dlac\\feature\\jobhelpers');
        if type(jh) == 'table' and type(jh.pumpBinds) == 'function' then jh.pumpBinds(); end
    end);
    if os.clock() < _seedAt then return; end
    _seedAt = os.clock() + 5.0;
    maintainStorage();
end);

-- LuaAshitacast supplies gData inside a profile; a standalone addon doesn't.
-- Provide the shim from feature\nativedata -- FULL LAC-parity providers
-- (player/action/pet/environment/equipment, sig-scan weather + vanatime),
-- which the native engine's dispatch reads and which upgrade the GUI's old
-- zero-stubs (live day/weather for the optimizer bonus) for free. Falls back
-- to a minimal stub if nativedata cannot load. Only defined when the real
-- gData is absent (i.e. always, in the addon state).
if rawget(_G, 'gData') == nil then
    local installed = false;
    pcall(function()
        local nd = require('dlac\\feature\\nativedata');
        local t = nd.build();
        if type(t) == 'table' and type(t.GetPlayer) == 'function' then
            _G.gData = t;
            installed = true;
        end
    end);
    if not installed then
        local JOB = { [1]='WAR',[2]='MNK',[3]='WHM',[4]='BLM',[5]='RDM',[6]='THF',[7]='PLD',[8]='DRK',
                      [9]='BST',[10]='BRD',[11]='RNG',[12]='SAM',[13]='NIN',[14]='DRG',[15]='SMN',[16]='BLU',
                      [17]='COR',[18]='PUP',[19]='DNC',[20]='SCH',[21]='GEO',[22]='RUN' };
        _G.gData = {
            GetPlayer = function()
                local t = { MainJob='?', MainJobSync=0, SubJob=nil, SubJobSync=0, Status=0, IsMoving=false };
                pcall(function()
                    local p = AshitaCore:GetMemoryManager():GetPlayer();
                    if p == nil then return; end
                    t.MainJob      = JOB[p:GetMainJob()] or '?';
                    t.MainJobSync  = p:GetMainJobLevel() or 0;
                    t.SubJob       = JOB[p:GetSubJob()];
                    t.SubJobSync   = p:GetSubJobLevel() or 0;
                    t.MainJobLevel = t.MainJobSync;
                    t.SubJobLevel  = t.SubJobSync;
                end);
                return t;
            end,
            GetWeather             = function() return 0; end,   -- best-effort (optimizer day/weather bonus)
            GetDay                 = function() return 0; end,
            GetElementalOpposition = function() return nil; end,
            GetAugment             = function() return nil; end,
        };
    end
    -- routine (always the case in addon mode): no chat line
end

-- Load the library. Each module registers its own /dl command(s); gearui also registers
-- the GUI render hook. Guarded so one module failing can't take the addon down.
-- Paths are folder-qualified (see the LAYOUT note at the top of this file): only the
-- seeded engine sits flat at the addon root, everything else lives under ui\ / gear\ /
-- feature\. Built by concat, so these names are invisible to a literal require() grep.
-- Module-load LEDGER: every require result of this loop, recorded for
-- '/dl check' (its "modules: N/M loaded" line + issue verdict -- a corrupt or
-- half-synced tree shows up as NAMED failures instead of one scrolled-away
-- chat line). Stashed under a virtual package name so feature\check.lua can
-- read it at command time (the gear-preload package.loaded precedent -- no
-- such file exists on disk, and none may be created).
local ledger = { total = 0, failed = {} };
package.loaded['dlac\\loadledger'] = ledger;
local _cfok, _cfmt = pcall(require, 'dlac\\chatfmt');
_cfok = _cfok and type(_cfmt) == 'table';
ledger.total = ledger.total + 1;
if not _cfok then ledger.failed[#ledger.failed + 1] = { mod = 'chatfmt', err = tostring(_cfmt) }; end
for _, mod in ipairs({ 'gear', 'feature\\augments', 'gear\\gearoptim', 'gear\\gearimport',
                       'gear\\gearexport', 'gear\\unusedgear',
                       'feature\\useitem', 'feature\\craftwatch',
                       'feature\\synthrun',
                       -- AscensionXI's Nexus names each synth's crafts; these
                       -- pick and lock the gear for it (docs/design/nexus-craft-gear.md).
                       -- Their own line: release/build_cexi.py drops synthrun's line verbatim.
                       'feature\\craftpick', 'feature\\nexuslink',
                       'ui\\craftbar', 'feature\\helmwatch', 'feature\\helmstorage', 'ui\\helmbar',
                       'feature\\fishwatch', 'feature\\fishstorage', 'ui\\fishbar', 'feature\\chocowatch', 'feature\\digstorage',
                       'feature\\meritwatch',
                       'feature\\integration', 'feature\\foodwatch',
                       -- (prestigewatch and giftbox left this list for the CEXI
                       -- server pack, ADR 0035 -- servers\cexi\modules\, mounted
                       -- by feature\servermods below.)
                       'feature\\engagewatch', 'feature\\petvitals', 'feature\\combat',
                       'feature\\mobtag',
                       -- conquest at load, not at the first dispatch: the
                       -- 0x05E it learns region owners from can come first.
                       'feature\\conquest',
                       'feature\\sendlog', 'feature\\check', 'feature\\debug', 'feature\\report',
                       'feature\\frameprof',
                       -- nmtrack AFTER nmlookup: it requires the lookup module at
                       -- load for the disfavour curve, the shipped table and the
                       -- pop kind (the reverse edge is call-time only, so there
                       -- is no cycle -- see the header of either file). nmloot
                       -- (the drop readout) has no load-time edge in either
                       -- direction -- nmlookup reaches it at call time -- so its
                       -- place in this list is only where it reads best.
                       'feature\\nmlookup', 'feature\\nmtrack', 'feature\\nmloot',
                       'feature\\lockstyle',
                       'feature\\lockstyleapply', 'feature\\bagindex', 'feature\\equipengine',
                       'feature\\engine', 'ui\\gearui',
                       -- jobbrowse is reached through gearui's (and equippedui's)
                       -- guarded try(), so a broken one costs the job picker in
                       -- SILENCE while the ledger still reads "0 failed" -- the
                       -- documented blind spot. Named here so it cannot.
                       'ui\\jobbrowse',
                       'ui\\panelkit', 'feature\\keybinds',
                       -- controller navigation (AXI-119): its own line, the
                       -- pad events register at load.
                       'feature\\padnav',
                       'feature\\modcfg',
                       -- gearpackets AFTER modcfg: it opens a settings store at
                       -- first use. equipengine reaches it at CALL time (it loads
                       -- earlier), so there is no cycle and no load-order trap.
                       'feature\\gearpackets', 'feature\\modapi',
                       'feature\\jobhelpers', 'ui\\jobhelpersui' }) do
    local ok, err = pcall(require, 'dlac\\' .. mod);
    ledger.total = ledger.total + 1;
    if not ok then
        ledger.failed[#ledger.failed + 1] = { mod = mod, err = tostring(err) };
        local m = string.format('failed to load %s: %s', mod, tostring(err));
        if _cfok then _cfmt.err(m); else print('[dlac] ' .. m); end
    end
end

-- Native-engine augment pins: hand the CatsEyeXI private-augment signature
-- reader to the equip engine. INJECTED, never require'd from there --
-- equipengine must stay loadable in the LAC state, where feature\augments
-- cannot (the augmentStringsOf pattern). Without this line an AugKey-pinned
-- set entry (augment-split gear.lua records) would never find its item.
pcall(function()
    local eng = require('dlac\\feature\\equipengine');
    local aug = require('dlac\\feature\\augments');
    if type(aug.signature) == 'function' then eng.augmentKeyOf = aug.signature; end
end);

-- Job helper modules (issue #137): now that the UI host and main GUI are up, scan
-- addons\dlac\jobhelpers\ for drop-in module folders. The loader feeds the SAME
-- ledger (so /dl check counts them and names any failures), contains a wrong-api /
-- throwing / malformed folder to one loud line, then the Job Helpers tab registers
-- to the right of Gear Helpers -- but ONLY when at least one module loaded.
pcall(function()
    local jh = require('dlac\\feature\\jobhelpers');
    local host = require('dlac\\ui\\uihost');
    -- shared services handed to each module's init(deps) hook.
    local deps = { host = host, jobhelpers = jh };
    jh.load(deps);
    local jhui = require('dlac\\ui\\jobhelpersui');
    if type(jhui.init) == 'function' then jhui.init(deps); end
    if type(jhui.maybeRegister) == 'function' then jhui.maybeRegister(host); end
end);

-- Server-pack modules (ADR 0035): mount the active pack's modules\ folders --
-- the code that only exists because THIS server exists (on CEXI: game modes,
-- prestige, the 0x1A4 E-Box family, gift boxes). After the UI host and main
-- GUI so their tray/helper/quick-menu registrations land on live surfaces;
-- failures feed the same ledger under 'server:<name>'.
pcall(function()
    local sm = require('dlac\\feature\\servermods');
    local host = require('dlac\\ui\\uihost');
    sm.load({ host = host });
end);

-- SPINE PROBE (2026-08-05, the field case that bought it): the loop above is an
-- explicit list, and the modules it does NOT name are exactly the ones nothing
-- else can report on. dispatch is the worst of them -- every require of it in
-- the tree is call-time and inside a pcall (gearoracle, gearui, lockstyle,
-- modapi, actionseq), so a dispatch that will not load produces no ledger entry,
-- no chat line and no red text: a friend's clean install lost its starter
-- trigger file to exactly that, and the beacon said "0 failed" the whole time.
-- These are loaded LAST and only if something has not already pulled them in,
-- so the probe cannot change what loads for anyone whose install is healthy --
-- it only makes an existing failure speak. Namespaced `spine:` in the ledger so
-- /dl check can tell a probe result from a load-loop result.
for _, mod in ipairs({ 'dispatch', 'profiles', 'ui\\setupui', 'ui\\triggersui',
                       'gear\\triggermodel', 'ui\\uihost' }) do
    local ok, err = pcall(require, 'dlac\\' .. mod);
    ledger.total = ledger.total + 1;
    if not ok then
        ledger.failed[#ledger.failed + 1] = { mod = 'spine:' .. mod, err = tostring(err) };
        local m = string.format('failed to load %s: %s', mod, tostring(err));
        if _cfok then _cfmt.err(m); else print('[dlac] ' .. m); end
    end
end

-- The beacon's second half: the ledger, appended once the loop is done. A
-- module failure is now readable OFF DISK (addons\dlac\debug\load-report.txt)
-- even when its chat line scrolled away or chat itself is the broken thing.
pcall(function()
    local f = io.open(AshitaCore:GetInstallPath() .. 'addons\\dlac\\debug\\load-report.txt', 'a');
    if f ~= nil then
        f:write(('modules: %d total, %d failed\n'):format(ledger.total, #ledger.failed));
        for _, e in ipairs(ledger.failed) do
            f:write(('FAILED %s: %s\n'):format(tostring(e.mod), tostring(e.err)));
        end
        f:write('load complete\n');
        f:close();
    end
end);

-- GUI keybind: CTRL+K toggles the window. Claimed through the ONE registry
-- (feature\keybinds) like every other bind dlac issues, so it shows up in
-- '/dl binds' and a mode or a Job helper reaching for ^k is refused and told
-- who has it, rather than silently stealing the window's own key. Released on
-- unload -- together with everything else the registry holds -- so no bind
-- outlives the addon.
pcall(function()
    local kb = require('dlac\\feature\\keybinds');
    kb.register('dlac:ui', '^k', '/dl ui', 'dlac window');
end);
ashita.events.register('unload', 'dlac-unbind', function()
    local files = package.loaded['dlac\\ui\\filetex'];
    if files and files.release then files.release(); end
    pcall(function() require('dlac\\feature\\keybinds').releaseAll(); end);
end);

-- No load banner (inform by printing as little as possible): Ashita itself
-- reports the addon load, and the /bind above already echoes the CTRL+K bind.
