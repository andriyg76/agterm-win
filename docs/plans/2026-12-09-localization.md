# Localization (agterm-win app, site, store listings)

Status: #539's first part (loader, `L10n.t`, `en.json` + `en.meta.json`, checker, CONTRIBUTING) in review; tracked in #538.
The integrations wizard (#531) waits only for that part and owns the `welcome.*`, `integrations.*` and `remoteSetup.*`
keys and their files, which #540 does not migrate.
Today every user-visible string is an English literal: about 225 in the Swift UI (`AgtermWinKit`, `agterm-win`),
about 30 user-visible `L"..."` in `NativeShim`, the site's HTML, `store/listing-en-US.md`, and the en-US winget locale manifest.

## Languages

One manifest lists every locale; a locale is a full catalog or an overlay that holds only the keys it changes.
Tags are BCP 47, so the same tag works in the app, the site's URLs and `hreflang`, and where a store accepts it.

| Tier | Tags | Kind | App | Site | Store / winget |
|---|---|---|---|---|---|
| base | `en` | full, source of keys | yes | yes | en-US |
| core | `uk`, `es`, `et`, `ca`, `eu`, `fr`, `de`, `en-GB` | full (`en-GB` overlay of `en`) | yes | yes | uk-UA, es-ES, et-EE, ca-ES, eu-ES, fr-FR, de-DE, en-GB |
| core, RTL | `he` | full, right-to-left | yes, after the RTL phase | yes | he-IL |
| community | English-lexified pidgins and creoles: `pcm` (Nigerian), `wes` (Cameroonian), `gpe` (Ghanaian), `kri` (Krio), `tpi` (Tok Pisin), `bi` (Bislama), `pis` (Solomons Pijin), `tcs` (Torres Strait Creole), `rop` (Australian Kriol), `hwc` (Hawaiian Pidgin), `jam` (Jamaican Patois) | overlay of `en`, so untranslated keys read naturally | yes | maybe | no |
| regional | `es-419`, `es-MX`, `es-AR` | overlay of `es` | yes | yes | es-MX (Store); others no |
| regional | `ca-ES-valencia` (IANA variant), `ca-AD`, `ca-FR`, `ca-IT` (Alghero) | overlay of `ca` | yes | yes | Valencian if Partner Center lists it; others no |
| regional | `eu-FR` (Iparralde) | overlay of `eu` | yes | maybe | no |
| regional | `fr-CA`, `fr-BE`, `fr-CH` | overlay of `fr` | yes | yes | fr-CA (Store, winget); others no |
| regional | `de-AT`, `de-CH` (no `ß`) | overlay of `de` | yes | yes | de-AT, de-CH (Store); others no |
| dialect | `uk-x-polissia`, `uk-x-poltava`, `uk-x-slobozh`, `uk-x-steppe`, `uk-x-volyn`, `uk-x-podillia`, `uk-x-opillia`, `uk-x-pokuttia`, `uk-x-hutsul`, `uk-x-boyko`, `uk-x-zakarpat`, `uk-x-lviv`, `uk-x-canada`… (see `2026-12-10-ukrainian-dialects.md`) | overlay of `uk` | yes | maybe | no |
| dialect | `es-ES-u-sd-esan` (Andalusia), `-escn` (Canarias) | overlay of `es` | yes | maybe | no |
| dialect | `eu-ES-u-sd-esbi` (Bizkaia), `-esss` (Gipuzkoa), `-esna` (Navarre) | overlay of `eu` | yes | maybe | no |
| dialect | `ca-ES-u-sd-espm` (Balearic) | overlay of `ca` | yes | maybe | no |
| dialect | `et-x-saaremaa` (Saaremaa), `et-x-seto` (Seto), `vro` (Võro, own ISO 639-3 code) | overlay of `et` | yes | maybe | no |
| dialect | `en-GB-u-sd-gbsct`, `-gbwls`, `-gbnir`, `en-GB-scouse` (IANA variant) | overlay of `en-GB` | yes | maybe | no |
| fun | `es-US-x-spanglish` (no ISO code; private use) | overlay of `es-US`, itself an overlay of `es-419` | opt-in only | no | no |
| fun | `en-emodeng` (IANA variant: Early Modern English, the Shakespeare one) | overlay of `en-GB` | opt-in only | no | no |
| fun | `uk-x-eneida` (Kotliarevsky's 1798 burlesque Ukrainian) | overlay of `uk` | opt-in only | no | no |

- Region dialects use the Unicode `-u-sd-` subdivision extension (ISO 3166-2 codes; verify each code at implementation).
  A dialect with no subdivision of its own (Hutsul, Boyko, Polissian) uses a private-use tag: `uk-x-hutsul`.
  Ukrainian has no geographic (oblast) dialects: dialect boundaries do not follow oblasts, so every `uk` dialect is
  a named one with a private-use tag.
- Fallback: walk the manifest's `parent` chain, then `en`. A missing key in a dialect is never an error.
- The system language picks only base, core and regional tags; dialect and fun tags are chosen in Settings.
- Catalan and Basque are languages of their own with Spain as one region, not overlays of `es`.
- Russian (`ru`) and its varieties are not supported: no catalog, overlay, dialect or listing, and such requests
  and pull requests are declined. A Russian Windows falls back to `en` like any other unsupported language.
  The Weblate component's language filter excludes `ru`, so it cannot be added there either.
- A pidgin or creole ships when it has a maintainer; the manifest lists all of them from the start.
- Galician (`gl`), Scots (`sco`), Rusyn (`rue`), Swiss German and Alsatian (`gsw`), Bavarian (`bar`) and Occitan (`oc`)
  are languages, not dialects: out of scope unless asked.

Manifest (`agterm-windows/Resources/locales/manifest.json`), one entry per tag:
`tag`, `parent`, `endonym` (shown in the picker), `tier`, `surfaces` (`app`/`site`/`store`), `maintainer`.
Coverage is computed by the checker, never stored.

## Distribution: the large languages ship, the rest on choice

A language's tier says what it is; distribution says how it arrives. The two are separate:
Catalan, Basque and Hebrew are first-level languages, full catalogs with no parent, yet they install on choice.

- Bundled in the installer, MSIX and package managers: `en`, `uk`, `es`, `fr`, `de`, `et`.
  The bundled `manifest.json` lists only these.
- On choice: every other language, first-level ones (`ca`, `eu`, `he`) included, with every regional, dialect,
  community and fun overlay (`en-GB`, `es-MX`, `uk-x-hutsul`, `pcm`, `en-emodeng`…).
- The list of what can be installed is an index the agterm-win site publishes, `locales/index.json`, beside the
  catalogs: per entry `tag`, `parent`, `endonym`, `tier`, catalog `version`, the app versions whose keys it matches,
  `url`, `sha256` and `size`. A new dialect or community language goes live by publishing it, with no app release.
- agterm connects only on an explicit action: Settings ▸ Language ▸ **More languages…**, or
  `agtermctl locale available` / `locale install <tag>`. Opening Settings or starting never fetches.
- Install verifies the sha256, runs the checker against the bundled `en.json` (a key or placeholder mismatch refuses
  the install and says why), and fetches the parent chain the bundle lacks: `es-MX` brings nothing more, `ca-ES-valencia`
  brings `ca`. Installed catalogs live in `<state>/locales/`, the same place #543's user locales use.
- `locale list` marks each entry `bundled`, `installed` or `user`; `locale remove <tag>` deletes an installed one,
  and a removed choice falls back to its nearest installed parent, then Windows', then `en`.
- An app update reads installed catalogs as before; the checker flags keys the new `en.json` gained, the fallback
  shows English for them, and `locale update` (or Settings) fetches newer versions on request.
- Same as Windows picks only among installed languages. When Windows' language or region matches one that is not
  installed (Catalan Windows, or `es` with a Mexican home region), Settings ▸ Language names it with **Install**,
  and the first start shows that offer once; nothing downloads until the user accepts.
- The bundle stays small: six full catalogs. Weblate keeps translating every language; the site build publishes the
  non-bundled ones from the same repository.

## App

- Catalog: `Resources/locales/<file>.json` in i18next v4 JSON, the format Weblate edits with plurals: nested keys,
  `{{name}}` placeholders, plural forms as `key_one`/`key_few`/`key_many`/`key_other` chosen by CLDR rules (`uk` one/few/many/other, `es` one/many/other,
  `ca` and `fr` one/many/other, `he` one/two/other, `et`, `eu`, `de`, the pidgins and `en` one/other).
  German strings run about a third longer than English: menus, buttons and the sidebar must not clip them.
  Own small loader in `AgtermWinKit` (host-free, `swift test` covers it); no Foundation `.lproj`, which the static
  Windows build does not bundle reliably.
- Call sites: `L10n.t("menu.tint.window", ["color": …])`. Color, choice and command names become keys too:
  `"Tint Window: \(color.capitalized)"` cannot be translated by concatenation.
- `NativeShim` gets every user-visible string from Swift (dialog buttons, notice texts); class names and fonts stay.
- `agtermCore` stays English: it is shared with upstream agterm, so localizing it there would fork every merge.
  The app layer maps core catalog ids (commands, settings) to keys; core error text that reaches the UI stays
  English in the first pass and gets listed.
- Palette search matches the localized title and the English one, so docs and muscle memory keep working.
- Settings ▸ Language (its own tab; General and Interface are full): `System` (from `GetUserPreferredUILanguages`) or any manifest tag; applies on next
  window open, no live re-layout in the first pass.
- Control API: `agtermctl app language <tag|system>` (beside `app icon`; there is no `settings` group), read back as
  `tree`'s `language`; `agtermctl locale list` with tier, parent and computed coverage. Tests: fallback chain, plural selection per language, placeholder substitution.
- Remote: the language is the viewer's own chrome and works the same in a remote window.
  Text produced on agterm-server (refusals, errors) arrives in English; known error codes can be mapped client-side
  later. That gap needs an explicit decision (see Open).
- Checker script (CI): every non-base key exists in `en`, placeholders match `en`, plural forms match the language,
  full catalogs have no missing keys; overlays may.

## Site (agterm-win-marketing)

- `/` stays English; `/uk/`, `/es/`, `/et/`, `/ca/`, `/eu/`, `/fr/`, `/de/`, `/he/` (`dir="rtl"`), `/en-gb/` with `hreflang` alternates and a language switcher.
- Small node script (no new dependencies) renders `site/*.html` templates with `site/locales/<tag>.json` into the
  deploy folder; dialect pages only if someone writes them.
- Screenshots stay English in the first pass.

## Store and package managers

- MSIX: `DisplayName` and `Description` through `ms-resource:` and `resources.pri` (`makepri` in `scripts/msix.ps1`),
  `<Resource Language=…>` for each core tag. Partner Center then requires a listing per declared language.
- `store/listing-<tag>.md` and `whats-new-<tag>.md` for uk-UA, es-ES, es-MX, et-EE, ca-ES, eu-ES, fr-FR, fr-CA, de-DE, he-IL, en-GB.
- winget: `andriyg76.agterm-win.locale.<tag>.yaml` for the core tags.
- Chocolatey: the nuspec has no localization; it stays English.

## Phases

1. a. Manifest, loader, checker with `en.meta.json`, `en` loaded at start, CONTRIBUTING (unblocks #531).
   b. Language setting, system detection, `app language` and `locale list`; Settings window strings to keys.
2. Every other app string, including `NativeShim`; `uk` translation complete.
3. Site i18n with `uk`; Store and winget `uk-UA`.
4. `fr` and `de` first (largest audiences, and German length tests the layout), then `es`, `es-MX`, `et`, `ca`, `eu`,
   `en-GB` across app, site and store.
5. User locales, the remaining `locale` commands, pseudo-locales, glossaries, the bundled skill's pointer
   and the `translate-agterm` recipe with its review page, before the community opens.
6. RTL: mirrored chrome, isolated placeholders, `qps-plocm`, then `he`.
7. Downloadable languages: the site's `locales/index.json` and catalogs, `locale available|install|update|remove`,
   Settings ▸ Language ▸ More languages…, and the one-time offer for a matching language not installed.
8. Self-hosted Weblate instance and project for app, site and store strings; repository fill and review workflows; dialect overlays and `en-emodeng` as contributors write them;
   `CONTRIBUTING` section on adding a locale; Get Latest Translations.

## Translating: the agent is the interface

The app gets no translation editor, dialogs or Share button.
Translation work is a cookbook recipe with a skill (`cookbook/translate-agterm/`, `SKILL.md` plus `scripts/`),
run by the user's own agent (Claude Code, Codex) in a session; agterm itself calls no model.
Someone without an agent can still edit the JSON by hand: the app side below is all files and commands.

App side, the surface the skill drives:

- User locales: `%USERPROFILE%\.config\agterm\locales\<tag>.json`, the bundled format.
  A user file with a bundled tag overlays it key by key; a new tag carries `parent` and `endonym`.
  The app reloads a changed file as it reloads the keymap, and the picker in Settings lists it.
- Commands, all with `--json`:
  - `locale list`: tag, parent, source (bundled, user, downloaded), computed coverage;
  - `locale keys [--missing <tag>]`: key, English text, description, placeholders, plural forms the language needs;
  - `locale get <tag> <key>`, `locale set <tag> <key> <text>`: user locales only, validated, reloaded at once;
  - `locale new --parent <tag> --name <endonym> [--tag <tag>]`, `locale check [<tag>]`, `locale export <tag>`,
    `locale fetch` (merged catalogs from GitHub, only when run; `PRIVACY.md` gains that line).
- Pseudo-locales: `en-x-keys` shows every key instead of its text; `qps-ploc` shows lengthened accented English.
- The checker's code lives in `AgtermWinKit`, shared by `locale check` and CI. A broken entry falls back to its
  parent, never blanks the UI.
- Strings are plain text with named placeholders only: a catalog cannot restyle the UI or add links.

Context, for agents and people alike:

- `Resources/locales/en.meta.json`: per key a one-line description, where it shows (menu, button, sidebar, notice),
  placeholders and a length budget.
- `glossary/<tag>.json` fixes product terms per language: session, companion, workspace, pane, page.

The recipe (`translate-agterm`):

- New dialect: asks parent and endonym, picks the tag (subdivision or `x-<name>`), `locale new`, then fills keys.
- Fix: "the tint menu reads wrong in Ukrainian" finds the key through `locale keys` or `en-x-keys`, `locale set`,
  and the user sees it at once.
- Fill: drafts a locale's missing keys from `en.meta.json` and the glossary.
- Review page: an HTML overlay over the session, the webrev pattern (`annotate-document`): key, English, parent,
  yours, with notes per row handed back to the agent, which applies them and reopens the page until it is clean.
- Share: `locale export` (only the keys the user changed), then, with the user's go-ahead, a pull request through
  `gh` or an upload to Weblate as suggestions. Nothing leaves the machine before that go-ahead.
- Its README follows `cookbook/CONTRIBUTING.md`: Author line, minimum agterm version, Python standard library.
- The bundled agterm skill gets the `locale` commands in `reference.md` and triggers in SKILL.md's `description`
  (translate agterm, dialect, locale, language) that point to the recipe, so agents find it unprompted.

Upstream:

- Every merged locale ships in each release.
- Hub: a self-hosted Weblate (decided over Hosted Weblate; the maintainer runs the instance).
  - Docker compose: Weblate, PostgreSQL, Valkey; nightly backup of the database and data volume; `https://translate.gushuley.com` behind a separately installed
    Cloudflare Tunnel. Deployment, provisioning and backups live in `agushuley/translate-site`.
  - Components: app strings (i18next-style JSON), site pages, Store listings and what's-new notes.
  - Languages: base, core and regional locales. Files are named in Weblate's BCP style (`es-MX.json`, `ca-valencia.json`), which is not
    always our tag, so each manifest entry carries its `file` and the loader maps it.
    Self-hosting is what lets us add dialect and pidgin codes ourselves.
  - The language filter excludes `ru`.
  - Sign-in with GitHub; per-locale reviewer groups; suggestions open to every signed-in user.
  - Weblate commits to a branch here and opens the pull request; CI's checker gates it like any other.
  - Agents use a `translate-agent` account whose token can only add suggestions and comments, never approve.
- Dialects, pidgins and fun locales go through the recipe and plain pull requests: Weblate has no parent fallback,
  so an overlay shows as a mostly empty language and invites copying the whole parent.
  The 2026-12-09 demo (Lviv, Zakarpattia, Bukovyna) confirmed it: 23–36% on the overview for complete overlays.
  Its "Other languages" tab, one string across every variant, is the view worth keeping if they move in later.
- A repository workflow runs the recipe's fill on new keys and uploads the result to Weblate as suggestions, never
  as accepted translations. On a community pull request an agent checks glossary consistency, tone and misleading
  text (a string asking for a password) and comments; the mechanical checker stays the CI gate.
  Merging stays with the locale's reviewer.
- A locale needs a maintainer in the manifest and a clean check; an overlay has no coverage minimum.
  Agent-drafted dialect and fun locales name who reviewed them. Key ids are stable; a renamed key keeps its old id
  as an alias for one release.

## Right-to-left (Hebrew)

Hebrew is the first RTL locale and costs a phase of its own, not a catalog.

- Chrome mirrors: `WS_EX_LAYOUTRTL` on the windows, the sidebar and caption buttons swap sides, and every
  Direct2D layout in `NativeShim` (title bar, sidebar, page strip, notice bar, palette, cards) takes a reading
  direction instead of assuming left-to-right; icons that point (back, disclosure) flip, logos and shortcuts do not.
- Mixed text: session names, paths and commands inside Hebrew strings are isolated (`U+2068`…`U+2069` around each
  placeholder) so they keep their own direction.
- The terminal grid stays left-to-right; libghostty does no bidi, and that is the terminal's, not the chrome's.
- `qps-plocm` (the Windows mirrored pseudo-locale) tests mirroring before a translation exists.
- Screenshots of every chrome surface under `qps-plocm` go in the PR.

## Choosing a language

The app picks its language with no network access; `PRIVACY.md` promises it connects only when asked.

- The base language comes from `GetUserPreferredUILanguages`, among installed languages (see Distribution).
- The regional variant comes from the Windows home region the user set (`GetUserDefaultGeoName`):
  `es-MX` over `es`, `fr-CA` over `fr`, `de-CH` over `de`. Only country-level tags, never a subdivision.
- A dialect is the user's choice: when their language has dialect overlays, the first start asks once
  ("Your language has regional variants. Choose one?" with Choose… / No thanks) and remembers the answer.
  The same choice stays in Settings ▸ Language ▸ Dialect and `agtermctl app dialect`, stored apart from the language.
  A dialect shows only while the language shown is its own (same primary subtag); otherwise that language shows plain,
  and the dialect comes back with its language.
- The site picks from the browser's `Accept-Language`; dialects only through the switcher.

Rejected: GeoIP, even with consent. A lookup service sends the IP to a third party against `PRIVACY.md` and the
Store data disclosure; a bundled database adds tens of MB, a license and updates. It also misses where it matters:
VPNs, mobile carriers and corporate networks place users in the capital, so it gets the country at best, rarely the
oblast; and where someone is is not their dialect.

## Open


- Who besides the maintainer administers the instance.
- Dialect overlays in Weblate as well, once a parent-aware view exists there?
- Who translates and reviews `es`, `et`, `ca`, `eu`, `fr` and `de` (machine draft plus a native reviewer?), and who owns each dialect.
- Remote windows: accept English server-side text for now, or map server error codes before phase 2 ships?
