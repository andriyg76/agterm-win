# Ukrainian dialect and fun locales: Hutsul, Pokuttia, Bukovyna, Eneida

Status: design draft for the dialect rows of `2026-12-09-localization.md`, on top of #566's `uk` catalog.
None is bundled: all four install on choice from the site's `locales/index.json` (the plan's Distribution section).
Every locale here is an overlay: a key it lacks falls back through its parent to `uk`, then `en`.

## Tags

| Locale | Tag | Parent | Tier | Endonym | First-start prompt |
|---|---|---|---|---|---|
| Hutsul | `uk-x-hutsul` | `uk` | dialect | Гуцульська бесіда | yes |
| Pokuttia | `uk-x-pokuttia` | `uk` | dialect | Покутська бесіда | yes |
| Bukovyna | `uk-UA-u-sd-ua77` | `uk-x-pokuttia` | dialect | Буковинська бесіда | yes |
| Eneida (Kotliarevsky) | `uk-x-eneida` | `uk` | fun | Енеїда (Котляревський) | no, opt-in only |

- Hutsul spans three oblasts (UA-26, UA-77, UA-21) and Pokuttia is only part of UA-26, so both take private-use tags,
  as the plan's rule for a dialect with no subdivision of its own says.
- Bukovyna takes Chernivtsi oblast's subdivision `ua77`: the oblast is northern Bukovyna in all but its edges.
- Pokuttia and Bukovyna are one dialect in Ukrainian dialectology (покутсько-буковинський говір).
  Bukovyna is therefore an overlay of Pokuttia: the shared phonetics and words live once in Pokuttia, and Bukovyna adds
  only its own (Romanian loans).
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

### Bukovyna (`uk-UA-u-sd-ua77`, overlay of Pokuttia)

- Adds Romanian loans where a string allows them (`фаїн`, `мамалиґа`, `пуйка`) and the Chernivtsi urban register
  of the Austrian years (`шпацирувати`, `фриштик`).
- A key Bukovyna leaves out reads as Pokuttia, then `uk`.

### Eneida (`uk-x-eneida`)

- The voice of the poem: Poltava vernacular of 1798, burlesque, heroic-comic.
- Prefix `од-` for `від-` (`одкрити`, `оддати`), `сей`/`сія`/`сеє` (this), free `ся` before the verb (`що ся стало`).
- Address and swears: `пане-брате`, `мосьпане`, `цур йому`, `к бісу`, `хоч куди`.
- Glossary candidates: workspace `курінь`, session `ватага`, companion `побратим`, pane `вікно`.
- Notices may rhyme in the poem's iambic tetrameter when the length budget allows; buttons stay short.

## Sample: the four keys that exist today

| Key | `uk` | Hutsul | Pokuttia | Bukovyna | Eneida |
|---|---|---|---|---|---|
| `common.ok` | OK | Файно | Добре | — (Pokuttia) | Нехай так буде! |
| `common.cancel` | Скасувати | Лишити | Лишити | — (Pokuttia) | Цур йому! |
| `common.save` | Зберегти | Сховати | Зберечи | — (Pokuttia) | Сховать у скриню |
| `common.close` | Закрити | Зачинити | Зачинити | — (Pokuttia) | Зачинить ворота |

## Open

- Who reviews each locale: every agent-drafted dialect and fun locale names its reviewer in the manifest.
- Does the plan's `uk-UA-u-sd-ua26` (Ivano-Frankivsk) stay?
  The oblast holds Hutsul, Pokuttia, Opillia and Boyko speech, so one oblast locale would pick one of them arbitrarily;
  proposed: drop it in favor of the ethnographic tags.
- Glossary product terms: dialect words (`ґражда`, `курінь`) or `uk`'s terms everywhere so docs and screenshots match?
