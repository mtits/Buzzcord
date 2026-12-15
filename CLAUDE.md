# Buzzcord: notes for Claude

- Two apps, each with its own version: Windows in `src/` (C#/WinForms, `build.ps1`), Mac in `mac/`
  (Swift, `mac/build.sh`). A feature added to one usually belongs in the other; `mac/PARITY.md`
  tracks the differences.
- **Each app releases on its own** (since 2026-12-15). A finished Windows update ships without
  waiting for the Mac, and the other way round; both updaters pick the newest release that has
  their own zip. Publish when Marc says the update should go out. The full steps are in
  [RELEASING.md](RELEASING.md).
- Work on a branch and open a PR into `main`; don't push to `main` directly. The GitHub account is
  `mtits`.
