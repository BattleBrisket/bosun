# Import/export API

`addon.Core.ImportExport` is pure Lua. Its `export(bundle)` returns a
`!BOSUN:2!` string, and `decode(text)` returns a fresh, sanitized bundle or
`nil, err`. Pasted whitespace is ignored. Imports are bounded to 500 messages,
60,000 encoded characters, one MiB decompressed data, and ten table levels.
LibDeflate does not expose a streaming output limit, so decompression must
finish before the one-MiB check; the 60,000-character input cap bounds its
worst-case temporary expansion to roughly 45 MB.

`plan(bundle, ctx)` compares a bundle with `{ messages, layouts, knownInstance,
resolveInstance }` and returns `{ name, items }`. An item is a `callout`,
`separator`, or `layout` with a status (`new`, `update`, `unchanged`,
`invalid`, or `unknown-instance`), allowed actions, its default action, and
named changes. UIDs are the normal match key; UID-less legacy callouts match
only identical content, never their old IDs. `remapInstance(plan, fromID,
toID)` changes matching instance scopes and recomputes each item.

`apply(plan, ctx, newID, newUID)` is atomic and does not mutate `ctx`. It
returns complete `messages` and `layouts` maps plus `added`, `updated`,
`copied`, and `layoutID` counts. New records retain imported UIDs, copies get a
new ID and UID, and updates retain the local ID, UID, and callout enabled flag.
New callouts and separators are appended after their scope group. Layout
imports only alter the layout map; character layout assignments are untouched.

## Chat sharing API

`addon.Share.offer(name, text)` caches an exported string for this session and
returns its plain `[Bosun: Player - name]` chat text. `insertLink(name,
text)` offers it and inserts that text into the active chat edit box. Chat
filters turn offers into local `garrmission:bosun` links; clicking one
whispers `REQ\t<name>` over the `BosunShr` addon-message prefix. A sender
replies with `D\t<transferID>\t<index>\t<total>\t<chunk>` messages through
ChatThrottleLib at BULK priority, or `NO\t<name>` when its cached export is
gone. Received text is only handed to `addon.OpenImportPreview(text,
"sender: name")`; it is never imported automatically.
