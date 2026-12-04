# PuckUI configuration recovery — development only

Do not merge or use in the public loader until Roblox/executor regression testing passes.

## Rollback snapshots (main at start of audit)

- Puck-Loader: a0ce1a85f93589b268a02bcdaea753dcf0d412ae
- PuckHub-Free-Private (48 game scripts): 57eff0477ca25849edc5d768bf015cf87cd8c669 (config-recovery-baseline branch)
- Anime-Fighting-Simulator-Premium: 7fe8713ac3ceb9c08bdab5d23e0d4064fe0fb73f
- RIVALS-Premium: ca911e78711ce798fe9db1f4249eb81bd757710f
- Violence-District: 42430dd9aa1700a21eacbac2ddbad754c848aded
- Violence-District-Premium: 97acc896eab5a1197a12570a63c5c50e16051c04

## Candidate

Keep Version=2 JSON envelopes and existing configuration IDs/keys. Add Revision, independent nested/flat reads, profile/metadata validation, preservation of original bytes, backup verification, session fallback, explicit legacy aliases, scalar value validation, separation of highlighted/active profiles, pending-restore guard, protected autoload-off startup and non-destructive defaults reset. Core is embedded; no new HTTP dependency. Explicit per-control ConfigAliases and Configs.LegacyConfigIds enable audited migrations, but per-game mappings and custom format converters are not implemented yet.

## Verification completed

42 standalone Lua 5.4 recovery-core tests using mocked storage and decoded profile fixtures; exact core blob 91bddab461f9139f035a369608995ad8634effe3. Static integration anchor and source checks passed. Production PuckUI unchanged. Full Luau compilation, actual Roblox UI lifecycle, proxy callbacks, dynamic dropdowns, executor filesystem behavior, concurrent window/teleport behavior and migration of 52 game releases are NOT validated. No production rollout. Test on a clean isolated executor workspace and copies of real profiles before any merge. A read-only filesystem can restore a valid disk profile but cannot persist changes.

## Remaining work

Run real Luau compilation and Roblox UI integration tests, inspect each script's callback lifecycle, implement explicit startup completion barrier and version-aware cached library handling, add legacy custom converters and per-game key/ID aliases, reconcile One Tap and Sniper Arena dual writers, and migrate embedded engines after validation.
