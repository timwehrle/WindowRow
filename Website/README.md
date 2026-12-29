# Window Row website

Run `pnpm install --frozen-lockfile` and `pnpm build` in this directory. Deploy only
`dist/`. Nginx serves `/var/www/windowrow.com/current` on the VPS. After the initial
server setup, publish a build with

```sh
release=$(ssh server 'mktemp -d /var/www/windowrow.com/releases/site.XXXXXXXX') &&
rsync -r --chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r dist/ "server:$release/" &&
ssh server "chmod 755 '$release' && ln -s '$release' '$release.next' && mv -Tf '$release.next' /var/www/windowrow.com/current"
```

Keep the previous release for rollback. To roll back, switch the current symlink
to that directory using the same two symlink commands.

## Sparkle

The app checks `https://windowrow.com/appcast.xml`. Nginx serves that file from
`/var/www/windowrow.com-updates/appcast.xml` independently of the website.

For each signed release, update `src/content/docs/changelog.md` and deploy it
before publishing the feed. Place the release's HTML notes next to its archive
using the same basename. Use Sparkle's `generate_appcast` with
`--account timwehrle.WindowRow --embed-release-notes --full-release-notes-url https://windowrow.com/changelog/`
and the download URL prefix for the uploaded archive. Check the enclosure URL
and embedded notes before atomically replacing the feed. Never overwrite the
feed with the empty bootstrap copy during a website deploy.
