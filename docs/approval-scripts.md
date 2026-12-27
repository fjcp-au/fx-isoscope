# Approvals asked, and whether a script should do them

What each unsandboxed call or y/N prompt was for, and whether a safe or reported script should take the job over (the user-level `AGENTS.md`, "Every approval asked: is it a script?").

- 2026-12-03 10:25+08:00: `git push origin --delete feat/agents-at-home-isos-5`, a landed branch that `git-branch-delete` refused.
  - **Why it was refused:** origin held the branch from before its rebase onto `main`, and the rebased commit carried conflict fixes, so `git cherry` saw a missing patch.
  - **Script?** No new script: the fix belongs in `git-branch-delete` itself (for example, accept a branch whose local copy has landed and whose origin copy differs only by the rebase). Suggested to arch.
  - **Answer:** approved by the user, through arch.
- 2026-12-04 08:13+08:00: `fx-agents-install.py --all`, to bring this Mac up to every published release (the user asked directly).
  - **Why unsandboxed:** it needs the network, `gh`'s login, and writes to `~/.cargo/bin`, `~/Applications` and the user config folder.
  - **Script?** Yes, likely: a reported `update-suite` script running `--all` (and `--list`) is one narrow job that comes back. Asked the user.
  - **Answer:** waiting.
- 2026-12-05 20:10+08:00: an unsandboxed `edit-file` of `.microspace/services.toml`, to retitle the install page's service row (isos-14, item 115904).
  - **Why unsandboxed:** the sandbox denies writes under `.microspace/` (EPERM).
  - **Script?** No: edits to the microspace's config are rare, and each one is different. Its y/N is the right gate.
  - **Answer:** approved by the user at the prompt.
- 2026-12-06 01:51+11:00: `xcrun simctl shutdown all`, then `xcrun simctl erase "iPhone 18 Pro"`, to clear "The test runner hung before establishing connection" (three runs in a row during isos-4's build; see `hard-won-knowledge.md`).
  - **Why unsandboxed:** the sandbox can't reach CoreSimulatorService ("Connection refused").
  - **Script?** Yes, likely: a narrow safe script that shuts down the simulators and erases the default one. The problem comes back after heavy load, and a night run could then recover without a y/N. Suggested to arch for the user.
  - **Answer:** not asked yet (night mode); parked for the morning.
  - **Again, 2026-12-06 19:07+08:00:** `xcrun simctl erase "iPhone 18 Pro"` alone, after two runs in a row in which the app came up out of demo mode (073625, "never appeared: demo-generation-0"). Still a script candidate.
