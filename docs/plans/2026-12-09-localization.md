# Localization (agterm-win app, site, store listings)

Status: plan, nothing implemented.
Today every user-visible string is an English literal: about 225 in the Swift UI (`AgtermWinKit`, `agterm-win`),
about 30 user-visible `L"..."` in `NativeShim`, the site's HTML, `store/listing-en-US.md`, and the en-US winget locale manifest.

## Languages

One manifest lists every locale; a locale is a full catalog or an overlay that holds only the keys it changes.
Tags are BCP 47, so the same tag works in the app, the site's URLs and `hreflang`, and where a store accepts it.

| Tier | Tags | Kind | App | Site | Store / winget |
|---|---|---|---|---|---|
| base | `en` | full, source of keys | yes | yes | en-US |
| core | `uk`, `es`, `et`, `ca`, `eu`, `en-GB` | full (`en-GB` overlay of `en`) | yes | yes | uk-UA, es-ES, et-EE, ca-ES, eu-ES, en-GB |
| regional | `es-419`, `es-MX`, `es-AR` | overlay of `es` | yes | yes | es-MX (Store); others no |
| regional | `ca-ES-valencia` (IANA variant), `ca-AD`, `ca-FR`, `ca-IT` (Alghero) | overlay of `ca` | yes | yes | Valencian if Partner Center lists it; others no |
| regional | `eu-FR` (Iparralde) | overlay of `eu` | yes | maybe | no |
| dialect | `uk-UA-u-sd-ua46` (Lviv), `-ua26` (Ivano-Frankivsk), `-ua21` (Zakarpattia), `-ua63` (Kharkiv), `-ua53` (Poltava)… | overlay of `uk` | yes | maybe | no |
| dialect | `es-ES-u-sd-esan` (Andalusia), `-escn` (Canarias) | overlay of `es` | yes | maybe | no |
| dialect | `eu-ES-u-sd-esbi` (Bizkaia), `-esss` (Gipuzkoa), `-esna` (Navarre) | overlay of `eu` | yes | maybe | no |
| dialect | `ca-ES-u-sd-espm` (Balearic) | overlay of `ca` | yes | maybe | no |
| dialect | `et-EE-u-sd-ee74` (Saaremaa), `vro` (Võro, own ISO 639-3 code), `et-x-seto` | overlay of `et` | yes | maybe | no |
| dialect | `en-GB-u-sd-gbsct`, `-gbwls`, `-gbnir`, `en-GB-scouse` (IANA variant) | overlay of `en-GB` | yes | maybe | no |
| fun | `en-emodeng` (IANA variant: Early Modern English, the Shakespeare one) | overlay of `en-GB` | opt-in only | no | no |

- Region dialects use the Unicode `-u-sd-` subdivision extension (ISO 3166-2 codes; verify each code at implementation).
  A dialect with no subdivision of its own (Hutsul, Boyko, Polissian) uses a private-use tag: `uk-x-hutsul`.
- Fallback: walk the manifest's `parent` chain, then `en`. A missing key in a dialect is never an error.
- The system language picks only base, core and regional tags; dialect and fun tags are chosen in Settings.
- Catalan and Basque are languages of their own with Spain as one region, not overlays of `es`.
- Galician (`gl`), Scots (`sco`) and Rusyn (`rue`) are languages, not dialects: out of scope unless asked.

Manifest (`agterm-windows/Resources/locales/manifest.json`), one entry per tag:
`tag`, `parent`, `endonym` (shown in the picker), `tier`, `surfaces` (`app`/`site`/`store`), `maintainer`.
Coverage is computed by the checker, never stored.

## App

- Catalog: `Resources/locales/<tag>.json`, flat `key -> string`, `{name}` placeholders, plural forms as
  `{ "one": …, "few": …, "many": …, "other": … }` chosen by CLDR rules (`uk` one/few/many/other, `es` one/many/other,
  `ca` one/many/other, `et`, `eu` and `en` one/other).
  Own small loader in `AgtermWinKit` (host-free, `swift test` covers it); no Foundation `.lproj`, which the static
  Windows build does not bundle reliably.
- Call sites: `L10n.t("menu.tint.window", ["color": …])`. Color, choice and command names become keys too:
  `"Tint Window: \(color.capitalized)"` cannot be translated by concatenation.
- `NativeShim` gets every user-visible string from Swift (dialog buttons, notice texts); class names and fonts stay.
- `agtermCore` stays English: it is shared with upstream agterm, so localizing it there would fork every merge.
  The app layer maps core catalog ids (commands, settings) to keys; core error text that reaches the UI stays
  English in the first pass and gets listed.
- Palette search matches the localized title and the English one, so docs and muscle memory keep working.
- Settings ▸ General ▸ Language: `System` (from `GetUserPreferredUILanguages`) or any manifest tag; applies on next
  window open, no live re-layout in the first pass.
- Control API: `agtermctl settings language [tag]`, read back in `settings` output; `agtermctl locale list` with tier,
  parent and computed coverage. Tests: fallback chain, plural selection per language, placeholder substitution.
- Remote: the language is the viewer's own chrome and works the same in a remote window.
  Text produced on agterm-server (refusals, errors) arrives in English; known error codes can be mapped client-side
  later. That gap needs an explicit decision (see Open).
- Checker script (CI): every non-base key exists in `en`, placeholders match `en`, plural forms match the language,
  full catalogs have no missing keys; overlays may.

## Site (agterm-win-marketing)

- `/` stays English; `/uk/`, `/es/`, `/et/`, `/ca/`, `/eu/`, `/en-gb/` with `hreflang` alternates and a language switcher.
- Small node script (no new dependencies) renders `site/*.html` templates with `site/locales/<tag>.json` into the
  deploy folder; dialect pages only if someone writes them.
- Screenshots stay English in the first pass.

## Store and package managers

- MSIX: `DisplayName` and `Description` through `ms-resource:` and `resources.pri` (`makepri` in `scripts/msix.ps1`),
  `<Resource Language=…>` for each core tag. Partner Center then requires a listing per declared language.
- `store/listing-<tag>.md` and `whats-new-<tag>.md` for uk-UA, es-ES, es-MX, et-EE, ca-ES, eu-ES, en-GB.
- winget: `andriyg76.agterm-win.locale.<tag>.yaml` for the core tags.
- Chocolatey: the nuspec has no localization; it stays English.

## Phases

1. Manifest, loader, checker, language setting and CLI with `en` only; move Settings window strings to keys.
2. Every other app string, including `NativeShim`; `uk` translation complete.
3. Site i18n with `uk`; Store and winget `uk-UA`.
4. `es`, `es-MX`, `et`, `ca`, `eu`, `en-GB` across app, site and store.
5. Dialect overlays and `en-emodeng`, as contributors write them; `CONTRIBUTING` section on adding a locale.

## Open

- Who translates and reviews `es`, `et`, `ca` and `eu` (machine draft plus a native reviewer?), and who owns each dialect.
- Remote windows: accept English server-side text for now, or map server error codes before phase 2 ships?
- Live language switch without restart: worth the re-layout work?
- Localize the agent skill and cookbook? Proposed: no, they are read by agents and stay English.
