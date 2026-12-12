# InvertedCursor

macOS menu bar app: a Windows-style inverted mouse pointer. The whole app is
`InvertedCursor/main.swift`; it uses private APIs (`CABackdropLayer`, SkyLight). No Xcode project.

## Rules

- **Git is read-only for Claude.** A hook blocks commit, push, clone and fork. Print the command for
  the owner to run.
- **No `Co-Authored-By` line** in commit messages, and no "Generated with Claude Code" in PR texts.
- **Public actions are the owner's**: posts, PRs, issues, emails. Prepare the text and the command.
- **Quit InvertedCursor before `tools/release.sh` and before rendering README pictures.** Both draw
  the system arrow, which is transparent while the app runs. Check with `pgrep InvertedCursor`
  before starting any copy of the app.
- **Show changes in a running local build**, not only in code: build to `.build/preview` and open it.
  Say so before opening anything on the owner's screen.
- Never call the app "open source": the license is PolyForm Noncommercial, so "source-available".

## Commands

- Build and replace the running copy: `tools/make-app.sh`
- Release: `tools/release.sh <version> --publish`
- README pictures: `swiftc -O tools/readme/shots.swift -o .build/shots && .build/shots docs/readme`

## Where things are

- `docs/`: the site on GitHub Pages (`main` / `docs`).
- `research/` (git-ignored): promotion. Start with `research/PROMOTION.md`: current state,
  decisions and next steps. Update it after every promotion step or reply. Ready texts are in
  `research/6-texts-to-paste.md`.
- `TODO.md`: open work on the app.
