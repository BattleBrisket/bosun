<img src=".github/logo.png" alt="Bosun logo: a brass bosun's call" width="160">

# Bosun

The pull is going sideways and somebody needs to interrupt the caster, but you can't type that and stay alive at the same time. Bosun is a small window of buttons for exactly that moment. Click one, and it sends your group a message you wrote ahead of time.

**You only see the callouts that fit where you are.** Tie one to a dungeon, a raid boss, your spec or your group's makeup, and it stays out of the way until you need it.

Your group doesn't need to install anything. To them, it's simply normal chat.

Bosun can also show group chat as big on-screen alerts (those are off by default), and you can share your callouts through a chat link or an export string.

It runs on Retail and WoW Forever, though raids aren't supported on Forever yet.

It's handy for RP, too. Save your character's lines or a campfire story as a collection, open it when the scene calls for it, and send each line to `/say` with a right-click (an option on each callout). No group required.

## Install

Grab Bosun from CurseForge with your addon manager. To install by hand, copy the `Bosun` folder into the game's `Interface/AddOns` folder.

## Get started

1. Type `/bosun` to open the editor.
2. Click **New**, write a label and a message, and pick where it shows.
3. Join a group and click the button.

## Commands

`/bo` works anywhere `/bosun` does.

| Command | Does |
| --- | --- |
| `/bosun` | Open the editor |
| `/bosun cmd` | List every command in chat, one per line with a short description |
| `/bosun edit` | Open the editor |
| `/bosun import` | Open the import preview |
| `/bosun settings` | Open the editor's settings page |
| `/bosun alerts` | Toggle the alerts move/resize mode |
| `/bosun alerts test` | Show sample chat alerts |
| `/bosun test` | Open test mode |
| `/bosun open [name]` | Open a collection, or list them; `/bosun open auto` returns to automatic |
| `/bosun show` / `hide` | Show or hide the window manually; a hidden window returns when you enter an instance |
| `/bosun toggle` | Show or hide the window, like left-clicking the minimap button; works in a macro |
| `/bosun minimap` | Show or hide the minimap button |
| `/bosun lock` / `unlock` | Lock or unlock the window |
| `/bosun reset` | Move the window back to the screen center |
| `/bosun resetusage` | Clear the sent checkmarks |
| `/bosun comp` | Summarize what your group can do (DPS makeup, hard CC, dispels), in the same terms as the *When my group has…* filters. Only you see it. Retail only |
| `/bosun where` | Print what the addon detects here: instance, group, chat channel, and matching callouts |
| `/bosun report` | Open a bug report you can copy: versions, where you are, panel state and other addons, without names or messages |

## Bugs and ideas

Found a bug, or want something Bosun doesn't do? [Open an issue](https://github.com/BattleBrisket/bosun/issues). For bugs, tell me which game you play and paste the error text if you got any.

## License

Copyright (c) 2026 BattleBrisket. All rights reserved. See `LICENSE` for the details. The bundled libraries keep their own licenses.
