# Ukrainian dialect and fun locales

Status: design draft for the dialect rows of `2026-12-09-localization.md`, on top of #566's `uk` catalog.
None is bundled: every one installs on choice from the site's `locales/index.json` (the plan's Distribution section).
Every locale here is an overlay: a key it lacks falls back through its parent to `uk`, then `en`.

## Tags

Grouped by the three dialect groups (наріччя); a group is not a locale of its own unless noted.

| Group | Locale | Tag | Parent | Tier | Endonym |
|---|---|---|---|---|---|
| Northern | Polissia | `uk-x-polissia` | `uk` | dialect | Поліська |
| Southwestern | Boyko | `uk-x-boyko` | `uk` | dialect | Бойківська |
| Southwestern | Hutsul | `uk-x-hutsul` | `uk` | dialect | Гуцульська бесіда |
| Southwestern | Pokuttia | `uk-x-pokuttia` | `uk` | dialect | Покутська бесіда |
| Southwestern | Bukovyna | `uk-x-bukovyna` | `uk-x-pokuttia` | dialect | Буковинська бесіда |
| Southwestern | Podillia (Vinnychyna) | `uk-x-podillia` | `uk` | dialect | Подільська (Вінниччина) |
| Southwestern | Lviv balak | `uk-x-balak` | `uk` | dialect | По-львівськи |
| Southeastern | Poltava (Middle Dnieper) | `uk-x-poltava` | `uk` | dialect | Полтавська |
| Southeastern | Yahotyn | `uk-x-yahotyn` | `uk-x-poltava` | dialect | Яготинська |
| Southeastern | Slobozhanshchyna (Kharkivshchyna) | `uk-x-slobozh` | `uk` | dialect | Слобожанська (Харківщина) |
| Southeastern | Steppe | `uk-x-steppe` | `uk` | dialect | Степова |
| Southeastern | Pryazovia | `uk-x-pryazov` | `uk-x-steppe` | dialect | Приазовська |
| Southeastern | Donbas | `uk-x-donbas` | `uk-x-steppe` | dialect | Донбаська |
| Southeastern | Bessarabia | `uk-x-bessarab` | `uk-x-steppe` | dialect | Бессарабська |
| Literary | Eneida (Kotliarevsky) | `uk-x-eneida` | `uk` | fun, opt-in only | Енеїда (Котляревський) |

Every dialect is offered by the first-start prompt; Eneida never is.

- No geographic tags: Ukrainian dialects are named (`uk-x-<name>`), never an oblast's `-u-sd-` subdivision.
  Hutsul alone spans three oblasts, and one oblast holds several dialects.
- Pokuttia and Bukovyna are one dialect in Ukrainian dialectology (покутсько-буковинський говір).
  Bukovyna is therefore an overlay of Pokuttia: the shared phonetics and words live once in Pokuttia, and Bukovyna adds
  only its own (Romanian loans).
- Private-use subtags are at most 8 letters, hence `slobozh`, `pryazov`, `bessarab`.
- The east splits by dialect, not by oblast: Kharkivshchyna is the core of the Slobozhan dialect, which also covers
  southern Sumy and northern Luhansk; southern Donbas and Pryazovia speak the Steppe dialect.
  Steppe is a thin parent (Cossack and chumak words: `степ`, `балка`, `байрак`), so Pryazovia, Donbas and Bessarabia
  share it and add their own.
- Poltava is the Middle Dnieper dialect, the base of standard Ukrainian, so its overlay is thin by nature;
  Yahotyn sits on the Kyiv–Poltava border of the same dialect and is an overlay of Poltava.
- Lviv balak is the city's urban speech (the batiar one), not a rural dialect; it stays in the dialect tier.
- Surzhyk is not a locale: as a Ukrainian–Russian mix it falls under the plan's rule that declines Russian varieties.
- Eneida is literary, not regional: the 1798 burlesque Ukrainian of Kotliarevsky's poem, the counterpart of `en-emodeng`.
  It sits in the fun tier, so system language never picks it and the dialect prompt never offers it.

## Style per locale

Each locale keeps the glossary's product terms recognizable and gets its flavor from verbs, phonetics and common words.
The notes below are what the `translate-agterm` fill reads, so an agent's drafts stay consistent.

### Hutsul (`uk-x-hutsul`)

- Phonetics: `я` → `є` after soft consonants (`дєкую`, `тєжко`), `як` → `єк`, `чи` → `ци`.
- Words: `ґазда`, `файно`/`файний`, `ади` (look!), `кедь` (if, when), `тот`/`тота`/`тото` (this), `нині`, `відай`, `тра` (need), `бесіда`.
- Grammar: the past-tense clitic `-м` for the first person (`я-м зберіг`).
- Glossary candidates: workspace `ґражда` (the Hutsul enclosed homestead), session `хата`, pane `вікно`.

### Pokuttia (`uk-x-pokuttia`)

- Phonetics shared with Bukovyna: `я` → `є` (`дєкую`), `ци`, `єк`.
- Words: `фест` (very), `файно`, `ади`, Galician German loans (`шпайза`, `фірана`).
- Tone: plain and friendly, less ornate than Hutsul.

### Bukovyna (`uk-x-bukovyna`, overlay of Pokuttia)

- Adds Romanian loans where a string allows them (`фаїн`, `мамалиґа`, `пуйка`) and the Chernivtsi urban register
  of the Austrian years (`шпацирувати`, `фриштик`).
- A key Bukovyna leaves out reads as Pokuttia, then `uk`.

### Eneida (`uk-x-eneida`)

- The voice of the poem: Poltava vernacular of 1798, burlesque, heroic-comic.
- Prefix `од-` for `від-` (`одкрити`, `оддати`), `сей`/`сія`/`сеє` (this), free `ся` before the verb (`що ся стало`).
- Address and swears: `пане-брате`, `мосьпане`, `цур йому`, `к бісу`, `хоч куди`.
- Glossary candidates: workspace `курінь`, session `ватага`, companion `побратим`, pane `вікно`.
- Notices may rhyme in the poem's iambic tetrameter when the length budget allows; buttons stay short.

### Polissia (`uk-x-polissia`)

- Diphthongs in place of `і` from old `о`/`е` (`куонь`, `піеч`), hard `р`, `-ть` kept in the third person.
- Could split later into West, Middle and East Polissia, each an overlay of this one.

### Boyko (`uk-x-boyko`)

- Carpathian like Hutsul, but north of it; features to set with a native reviewer before drafting.

### Podillia (`uk-x-podillia`)

- Vinnychyna's speech; features to set with a native reviewer before drafting.

### Lviv balak (`uk-x-balak`)

- `сі` before the verb (`я сі думаю`), Polish, German and Yiddish loans: `кобіта`, `мешти`, `шпацер`, `фест`, `файно`, `вар'ят`, `батяр`.
- Tone: jaunty and ironic; buttons stay plain.

### Poltava (`uk-x-poltava`) and Yahotyn (`uk-x-yahotyn`)

- Third person without `-ть` (`робе`, `ходе`), `шо`, `ото`, `отакої`.
- Yahotyn: what sets it apart from Poltava is the maintainer's to name.

### Slobozhanshchyna (`uk-x-slobozh`)

- Close to the standard language; flavor from words, not phonetics. Features to set with a native reviewer.

### Steppe (`uk-x-steppe`), Pryazovia, Donbas, Bessarabia

- Steppe: `степ`, `балка`, `байрак`, `кіш`, `чумак`.
- Pryazovia: the sea and the fishery (`коса`, `лиман`, `бичок`, `тюлька`).
- Donbas: the mine (`шахта`, `лава`, `забій`, `терикон`, `копанка`).
- Bessarabia: Romanian, Bulgarian and Gagauz loans (`каруца`, `бринза`, `мамалиґа`).

## Sample: the four keys that exist today

| Key | `uk` | Hutsul | Pokuttia | Bukovyna | Eneida |
|---|---|---|---|---|---|
| `common.ok` | OK | Файно | Добре | — (Pokuttia) | Нехай так буде! |
| `common.cancel` | Скасувати | Лишити | Лишити | — (Pokuttia) | Цур йому! |
| `common.save` | Зберегти | Сховати | Зберечи | — (Pokuttia) | Сховать у скриню |
| `common.close` | Закрити | Зачинити | Зачинити | — (Pokuttia) | Зачинить ворота |

## Open

- Other dialects to consider: Volhynian, Opillia, Nadsiannia, Middle Transcarpathian (Lemko is Rusyn, out of scope).
- Who reviews each locale: every agent-drafted dialect and fun locale names its reviewer in the manifest.
- Glossary product terms: dialect words (`ґражда`, `курінь`) or `uk`'s terms everywhere so docs and screenshots match?
