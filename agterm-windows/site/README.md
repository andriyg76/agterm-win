# agterm-win site

agterm-win's own site, apart from upstream's `site/` (agterm.com), which this repository keeps as it is.

- `public/`: the static site, served as is as Cloudflare Workers static assets (no build step; `wrangler.jsonc`).
  Pages are relative-linked, so a preview URL and the production domain both work.
  Bump `style.css?v=` in `index.html` when a page change depends on a `style.css` change.

The Microsoft Store listing and its media, and the `screencast/` scripts that record the screencast and take the
screenshots and the gallery into `public/assets/`, stay in the private agterm-win-marketing repository.

## Cloudflare

The Worker `agterm-win-marketing` is built by Workers Builds from this repository: root directory `agterm-windows/site`,
production branch `windows-port`, build watch path `agterm-windows/site/*`, build command empty, deploy command
`npx wrangler deploy`, non-production branch deploy command `npx wrangler preview`.
Wrangler is pinned in `package.json`; bump it with `npm install -D wrangler@<version>` and commit the lockfile.
`wrangler.jsonc` holds the rest; its `name` must match the Worker's name in the dashboard, and `wrangler preview`
refuses to run without its `previews` block.
