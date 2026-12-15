# Releasing Buzzcord

Buzzcord has two apps, Windows (`src/`) and Mac (`mac/`). **Each app releases on its own**, as
soon as its update is ready: a Windows fix doesn't wait for a Mac build, and the other way round.
(Until 1.5.0 every release carried both apps at one version number. Marc dropped that rule on
2026-12-15 because it held finished fixes back.)

## The rule

1. **A release carries one app or both.** A release `vX.Y.Z` has that app's zip and its
   `.sha256`, for example `Buzzcord-X.Y.Z-windows.zip` and `Buzzcord-X.Y.Z-windows.zip.sha256`
   (or `-mac.zip`). When both apps are ready at the same time they can share a release.
2. **Version numbers are shared, not paired.** Each release takes the next number after the
   newest release of either app, so tags never clash. The two apps' versions can differ: Windows
   1.6.0 can be current while the Mac is still on 1.5.0.
3. **Merging to `main` is not releasing.** Feature branches and PRs merge as usual. Only
   publishing a release reaches users.
4. **Marc decides when an update ships.** Claude prepares the release and publishes it when Marc
   says the update should go out.

## Why one-app releases are safe

Each app's updater reads GitHub's release list (`/releases?per_page=20`) and takes the newest
release that has **its own** zip (Windows `Updater.NewestForWindows`, Mac `Updater.newestForMac`).
A Windows-only release is invisible to the Mac updater and the other way round. GitHub's "latest
release" badge only matters to people downloading by hand, so the website's download buttons
point at each app's own newest release.

## Steps (Windows)

1. Do the work on a branch with a PR into `main`.
2. Set the version: `[assembly: AssemblyVersion("X.Y.Z.0")]` in `src/Program.cs`, merged into
   `main`.
3. Tag `main` and push the tag:
   ```
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```
   The push starts the Windows build in GitHub Actions (`.github/workflows/build.yml`). A tag alone
   is not a release, so users see nothing yet.
4. Download the `Buzzcord-windows` artifact from that tag's Actions run. Check that the exe says
   X.Y.Z and that the self-test passes on it.
5. Create the release with the notes, attach the zip and its `.sha256`, and publish it as latest:
   ```
   gh release create vX.Y.Z --verify-tag --latest --title "Buzzcord X.Y.Z" --notes-file notes.md \
     Buzzcord-X.Y.Z-windows.zip Buzzcord-X.Y.Z-windows.zip.sha256
   ```
   (Without `gh`, the same through the GitHub API.)
6. Check the release: the `.sha256` matches the downloaded zip, and the About box shows X.Y.Z.
7. Update the website (app.marcturtal.com/buzzcord/). Start from a fresh download of the live
   page. Point the Windows download button at X.Y.Z, leave the Mac button on its own newest
   release, and add the changelog line.

## Steps (Mac)

The same, with `VERSION=X.Y.Z` at the top of `mac/build.sh`, and the zip built on the Mac:
check out the tag, run `./build.sh dist` in `mac/`, and attach the two files from `mac/dist/`.

## Release notes

- **New** / **Fixed**. In a release that carries both apps, mark items (Windows) or (Mac) when
  they're in one app only.
- **Download**: the zip with its size and SHA-256, and the "not code-signed yet" steps (Windows'
  More info > Run anyway; the Mac's Open Anyway). A one-app release says where the other app's
  newest version is.
- The usual "Buzzcord is unofficial" warning.
