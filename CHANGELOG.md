# Changelog

## 0.4.0 (2026-12-29)

### New
- **Drag and drop in the callout list**: drag a callout or separator to reorder it, or drop it into another group or instance. A line shows where it will land, and dropping on a header adds it there. Moving a callout to a different instance clears its chosen bosses.

### Changed
- New installs start with a tidier set of callouts: "Need a sec", "Skull first" and "Good run" for all dungeons, and "Thanks for the invite!" for dungeons and raids, which hides during a Mythic+ key. Your existing callouts stay as they are.
- New installs get a reminder at login that callouts appear in dungeons and raids, until they change a callout or group. Only you see it.
- The message after a Mythic+ key is shorter.

## 0.3.2 (2026-12-28)

### Improved
- Replaced a game function Blizzard has deprecated, which lists each class's specs in the editor and test mode, and removed leftover support for the old options menu.

## 0.3.1 (2026-12-28)

### Improved
- `/bosun report` now includes your group's classes, specs and roles, as short codes without names.

## 0.3.0 (2026-12-28)

### New
- **Bug reports**: `/bosun report` opens a window with what we need to look into a problem, ready to copy: versions, where you are, why the panel is hidden, and which other addons are running. It leaves out character names, layout names, and your callouts and messages.

## 0.2.0 (2026-12-28)

### New
- Exported strings now record whether they were made in Retail or WoW Forever.
- **Collections**: tick "Collections (open by hand)" in a group's Show in menu to keep its callouts (such as a campfire story) off the panel until you open them from the title menu or with `/bosun open`. The editor lists them last, in a section that folds away.
- **Group page**: click a callout group in the editor's list to see whether it is showing and, if not, why. The page lists its callouts, so you can turn them on or off, move, copy or delete several at once. You can also rename, move or delete the group there, without opening its gear menu.
- **Turn a whole group off**: use **On** on the group's page, or **Group is on** in its gear menu. Its callouts keep their own settings for when you turn it on again.
- **Minimap button**: left-click to show or hide the panel, right-click to choose what it shows. A panel you hide now stays hidden until you show it, open a collection or enter an instance. Turn the button off on the General tab, under Bosun in the game's AddOns options or with `/bosun minimap`. `/bosun toggle` does the same as a left-click.
- **Key binding**: set a key for "Open a collection" under Bosun in the game's Keybindings.
- **Group summary**: `/bosun comp` lists what your group can do (caster or melee DPS, hard CC, dispels) to give you ideas for group filters. Only you see it. Retail only.
- **Match all**: a callout's "When my group has…" entries can now require every entry instead of any one (for example a Preservation Evoker *and* any caster DPS).
- **Group makeup filters**: show a callout when your group has any or only caster DPS, or any or only melee DPS.
- **Hide in Mythic+ & raid bosses**: a callout option that keeps a callout off the panel while a key is running and during raid boss fights.
- Bosun also runs on WoW Forever, with dungeons for now.
- **Insert ability**: link a boss or other ability in a callout by browsing the instance's Encounter Journal or searching by name — no spell ID needed. The current season's Mythic+ dungeons also list what trash enemies cast. Retail only.
- **An icon** for Bosun in the game's AddOns list.
- **Menu (borderless)** button style: callouts look like the entries of a dropdown menu, with a highlight on hover.
- **Ready-made alert styles.** New installs start with two alert styles: **Crow's Nest** (big centred alerts near the top of the screen) and **Ship's Log** (a chat-like feed on the left, used in raids). Edit, rename or delete them like any other style.
- **Fade in** animation for alerts, alongside Slide in and Pop.
- **Show my own messages** is now set per alert style, so one style can show your own calls while another hides them. Your current choice carries over to all your styles.
- **Alert settings per layout**: the Alert Panel tab's settings can now apply to "Only this layout" instead of all layouts. They stay shared unless you change this.

### Improved
- New installs wait less between callouts: 4 seconds for the same one (was 10) and 0.7 seconds for any other (was 1). Your saved limits don't change.
- **Callouts shown before scrolling** shows an outline of the panel's full height while you hover or drag it.
- The settings pages are reorganised so related options sit together:
  - The **Callout List** tab is now grouped into Text, Button shape & icons, and Colors.
  - All the panel and button colours live next to Button style.
  - The end-of-key announcement option moved to the **General** tab.
- The **Alert Panel** tab is easier to read. The Style Editor sits in its own box, and the places that use the selected style are highlighted.
- **Grow** moved to the Motion section next to Animation, and "Slide up" is now "Slide in", since alerts slide in from whichever way the window grows.
- The font menus now name the font your game actually uses (for example with ElvUI or ToxiUI), instead of always saying Friz Quadrata.
- The **Flat** button style is now called **Flat (custom colors)**.
- On the callout panel's title bar, **click** now collapses and expands the list and **right-click** opens the menu of which callouts to show (the two were the other way round).

### Fixed
- In the export view, clicking a group or instance now opens or closes it, so you can pick single callouts. Its checkbox selects all of them.
- The end-of-key announcement only counts players who actually sent a callout. As before, nothing is posted if nobody sent one.
- Descriptions no longer overlap the buttons and options below them when your UI font is larger. This affected the separator panel, Test mode, the callout editor, import and export.
- In the callout editor, the note shown during combat no longer runs into the window title.

## 0.1.0 (2026-11-28)

Initial release.
