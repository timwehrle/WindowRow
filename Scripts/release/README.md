# Releasing Window Row

Write the notes once in `Website/src/releases/<version>.md`. Use plain Markdown
with absolute links, without front matter or a version heading. Keep published
notes unchanged. GitHub uses the file as the release body. Sparkle embeds the
same text and links to the full changelog. The website lists only published
stable releases and keeps the prelaunch page until the first one ships.

## One-time setup

- Use the `xcode-27` runner with Xcode 27, macOS 27, GitHub CLI and Python 3.
  The installer uses `diskutil image` and two pinned Finder metadata packages.
  The installed app still supports macOS 15.
- Configure the repository secrets referenced by `release.yml`. The Sparkle
  private key must match `SUPublicEDKey` in the app. Restrict the Homebrew
  token to contents access for `timwehrle/homebrew-tap`.
- Install the updated `.github/scripts/publish-website.py` at the existing
  forced command path on the VPS. Preserve the SSH restrictions and the
  `website-production` environment. The existing user needs write access to
  `/var/www/windowrow.com-updates`. Nginx already serves its `appcast.xml`.
  Only the stable release workflow calls `publish-appcast`. Ordinary website
  deployments continue to send just the site ZIP to `publish`.

## Checks and publishing

1. Run `just check`, `just test-release` and `just dmg-preview` locally.
   Inspect `.build/WindowRow-preview.dmg`. This local preview uses production Polar
   settings and a development signature. It is for layout review only.
2. Preview the site with `cd Website && RELEASE_VERSIONS=0.1.0 pnpm dev`.
   Use a comma-separated list, newest first, to preview multiple releases.
3. Merge the changes and notes into main. Both commands below run on **remote
   main**. Check the commit in GitHub Actions before publishing.
4. Run `just release-check 0.1.0` to test signing, Apple notarization and
   Sparkle generation without publishing. This submits the app and DMG to Apple.
5. Run `just publish 0.1.0` to build again and create the public GitHub release.
   Stable versions also deploy the website, publish the feed independently of
   the web root and update the Homebrew tap. A version such as `0.1.0-beta.1`
   needs its own Markdown file and creates a **public GitHub prerelease only**.

The workflow run number is the Sparkle build number. Keep it increasing when
migrating workflows. A beta uses the numeric version in the app and the beta
suffix on GitHub. Stable builds and betas both check the stable update feed.

After publishing, verify a fresh download, `brew install --cask timwehrle/tap/windowrow`,
and an update from the previous release. Check Accessibility access and licensing
after relaunch. If publication succeeded but a downstream job failed, rerun the
failed jobs for that release. Do not replace assets at a published version URL.
