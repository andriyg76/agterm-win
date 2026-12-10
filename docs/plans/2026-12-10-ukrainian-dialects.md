# Ukrainian dialect and fun locales

Status: design draft for the dialect rows of `2026-12-09-localization.md`, on top of #566's `uk` catalog.
Settings ▸ Language ▸ Dialect and `agtermctl app dialect` choose one; every locale below ships as an agent-drafted
overlay awaiting native review.
Every locale here is an overlay: a key it lacks falls back through its parent to `uk`, then `en`.
Classification, territories and every dialect word below follow Ukrainian Wikipedia; the per-говір notes, with
sources, are in `2026-12-10-ukrainian-dialects-sources.md`.

## Tags

The three наріччя and their groups as Wikipedia's «Діалекти української мови» gives them.
Tags are private use (`uk-x-<name>`, each subtag at most 8 letters), never an oblast: one говір crosses oblasts,
and one oblast holds several говори.

| Наріччя / group | Locale (говір) | Tag | Parent | Tier | State |
|---|---|---|---|---|---|
| Northern | Polissia | `uk-x-polissia` | `uk` | dialect | draft |
| Northern | West Polissia | `uk-x-polissia-west` | `uk-x-polissia` | dialect | draft |
| Northern | Middle Polissia | `uk-x-polissia-mid` | `uk-x-polissia` | dialect | draft |
| Northern | East Polissia (Chernihiv) | `uk-x-polissia-east` | `uk-x-polissia` | dialect | draft |
| South-eastern | Middle Dnieper (Poltava) | `uk-x-poltava` | `uk` | dialect | draft |
| South-eastern | Slobozhan (Kharkivshchyna) | `uk-x-slobozh` | `uk` | dialect | draft |
| South-eastern | Steppe | `uk-x-steppe` | `uk` | dialect | draft |
| South-eastern | Steppe, eastern: Donbas | `uk-x-donbas` | `uk-x-steppe` | dialect | draft |
| South-eastern | Steppe, central: Zaporizhzhia and Pryazovia | `uk-x-pryazov` | `uk-x-steppe` | dialect | draft |
| South-eastern | Steppe, western: Bessarabia | `uk-x-bessarab` | `uk-x-steppe` | dialect | draft |
| South-western, Volhynian-Podillian | Volhynia | `uk-x-volyn` | `uk` | dialect | draft |
| South-western, Volhynian-Podillian | Podillia (Vinnychyna) | `uk-x-podillia` | `uk` | dialect | draft |
| South-western, Galician-Bukovinian | Opillia (Наддністрянський) | `uk-x-opillia` | `uk` | dialect | draft |
| South-western, Galician-Bukovinian | Pokuttia | `uk-x-pokuttia` | `uk` | dialect | draft |
| South-western, Galician-Bukovinian | Bukovyna | `uk-x-bukovyna` | `uk-x-pokuttia` | dialect | draft |
| South-western, Galician-Bukovinian | Hutsul | `uk-x-hutsul` | `uk` | dialect | draft |
| South-western, Carpathian | Boyko | `uk-x-boyko` | `uk` | dialect | draft |
| South-western, Carpathian | Transcarpathia | `uk-x-zakarpat` | `uk` | dialect | draft |
| Urban | Lviv (львівська говірка) | `uk-x-lviv` | `uk` | dialect | draft |
| Diaspora | Canadian Ukrainian | `uk-x-canada` | `uk` | dialect | draft |
| Literary | Eneida (Kotliarevsky) | `uk-x-eneida` | `uk` | fun, opt-in only | draft |

- Polissia is three говори; the parent holds what they share (diphthongs, hard `р`), each child what is its own.
- Pokuttia and Bukovyna are one говір (покутсько-буковинські говори), two masses of it; Bukovyna is an overlay of Pokuttia.
- The Steppe говір's own three groups carry the east: eastern («донецька») is Donbas, central («дніпропетровсько-запорізька»)
  holds Zaporizhzhia and Pryazovia, western («південно-басарабська») is Bessarabia.
  The sources name neither Mariupol nor Pryazovia as a group of their own: Pryazovia is the central group's coast.
- Kharkivshchyna is Slobozhan, which also covers south-eastern Sumy and northern Luhansk oblasts.
- Opillia is the other name of the whole Наддністрянський (Galician) говір, not a part of it.
- Lviv's town speech is «львівська говірка» (ґвара): a mix of south-western говори with Polish, German and Yiddish.
  It is not балак, which Wikipedia calls a variety of Polish.
- Canadian Ukrainian grew from the Galician, Bukovinian, Pokuttian and Nadsiannia speech of the 1891–1939 immigrants,
  with English loans; its наріччя is open in the classification. A private tag, not `uk-CA`, keeps it a choice:
  a region tag would follow every Ukrainian Windows set to Canada.
- Surzhyk is not a locale: as a Ukrainian–Russian mix it falls under the plan's rule that declines Russian varieties.
- Eneida is literary: the 1798 burlesque Ukrainian of Kotliarevsky's poem, which used the Poltava–Kyiv говірки of the
  Middle Dnieper; the counterpart of `en-emodeng`. The fun tier keeps it out of system choice and the dialect prompt.

## Style per locale

A word the sources lack stays standard Ukrainian: none of them gives yes, no, OK, save or close, so buttons mostly
keep `uk`'s words and a dialect shows in notices, through its phonetics and particles.
Product terms stay `uk`'s (see Open).

- Polissia: diphthongs for `і` from old `о`/`е`, hard `р`, `-ть` kept in the third person; details per говір in the sources.
- Middle Dnieper (Poltava): `од` for `від`, the half-soft «полтавський» `л`, third person with or without `-т` (`ходе`), infinitive in `-т` (`ходит`).
- Slobozhan: moderate `у` for unstressed `о` (`бо^улит'`), `мн'` for old `м'` (`сімн'а`), soft `ч`.
- Steppe: third person without `-т'` (`робе`, `носе`), `де` for `куди` (`де йдеш?`), pronouns without `н` (`на йому`).
  Donbas, Pryazovia and Bessarabia take their own words only where the sources give them.
- Volhynia: close to the standard language; the sources give few features of its own.
- Podillia: hard `р` (`радок`), hard `т` in the third person (`робит`), comparative in `-ішч` (`добрішчий`),
  `почекати`/`підождати` for wait, `най` for let.
- Opillia: `дєкувати` (thank), `зачекати` (wait), `файний` (fine), particle `сі`, past with `-смо`/`-сте`.
- Pokuttia: `а` → `е`/`и` after soft consonants (`пор'идок`), `т'` → `к'` and `д'` → `ґ'` (`ґ'іт` for дід),
  past with clitics (`булисмо`, `ходилисте`), comparative `май` (`май старший`), particle `-ко` (`ходи-ко`), `ади`, `бавно` (slowly), `ґазда`.
- Bukovyna: Pokuttia's features plus the third person without `-т` (`він ходе`), the північнобессарабські говірки of
  eastern Chernivtsi oblast, Romanian loans (`дзестри`, `клака`).
- Hutsul: stressed `а`/`я` → `є` (`єк`, `кєшко` for тяжко), `д` → `ґ` and `т` → `к` (`ґєкую` for дякую),
  `ци` for чи, particle `си`/`сі` (`як сі маєте`), past `сме ходили`, future `меш робити`, comparative `май`.
- Boyko: first person plural in `-ме` (`робиме`), particle `ся`, `дякувати`, `іти домів`.
- Transcarpathia: `узір` (window); see the sources for its four sub-groups.
- Canadian Ukrainian: English loans (`шузи` for взуття, `ґара` for машина, `айскрім`, `пресідник` for голова),
  `файно` (good), `дев'ятдесят`; otherwise the Galician-Bukovinian features above.
- Lviv: `сі`/`си` (`Я сі ни хвалю`), `жи`/`жиби` for що/щоб, `ше`, `шо`, `тре`, `йно`, unstressed `о` → `у`;
  words `хавіра` (house), `капувати` (understand), `фалювати` (go), greeting `Моє шанування`.
- Eneida: Poltava vernacular of 1798, burlesque; `од-` for `від-` (`одкрити`), `сей`/`сія`/`сеє`, `пане-брате`,
  `мосьпане`, `цур йому`, `к бісу`. Notices may rhyme when the length budget allows; buttons stay short.

## Sample: the drafts that ship

Each locale as it resolves through its parents:

| Locale | `common.cancel` | `common.save` | `updates.upToDate` | `customCommand.failed` | `dialog.quitTitle` |
|---|---|---|---|---|---|
| `uk` | Скасувати | Зберегти | У вас найновіша версія! | Команда не вдалася | Вийти з agterm? |
| Поліська | Скасувати | Зберегти | У вас найновіеша версія! | Команда не вдалася | Вийти з agterm? |
| Західнополіська | Скасувати | Зберегчи | У вас найновіеша версія! | Команда не вдалася | Вийти з agterm? |
| Середньополіська | Скасувати | Зберегти | У вас найновіеша версія! | Команда не вдалася | Вуйти з agterm? |
| Східнополіська | Скасувать | Зберегти | У вас найновіеша версія! | Команда не вдалася | Вийти з agterm? |
| Полтавська (наддніпрянська) | Скасуват | Зберегти | У вас найновіша версія! | Команда не вдалася | Вийти з agterm? |
| Слобожанська | Скасувать | Зберегти | У вас найновіша версія! | Команда не вдалася | Вийти з agterm? |
| Степова | Скасувати | Зберегти | У вас найновіша версія! | Команда не вдалася | Вийти з agterm? |
| Донбаська | Скасувати | Зберегти | У вас найновіша версія! | Команда не вдалася | Вийти з agterm? |
| Приазовська | Скасувати | Зберегти | У вас найновіша версія! | Команда не вдалася | Вийти з agterm? |
| Бессарабська | Скасувати | Зберегти | У вас найновішча версія! | Команда не вдалася | Вийти з agterm? |
| Волинська | Скасувати | Зберегти | У вас найновіша версія, шо є! | Команда не вийшла | Вийти з agterm? |
| Подільська | Скасувати | Зберегти | У вас найновішча версія! | Команда не вийшла | Вийти з agterm, чи як? |
| Опільська (наддністрянська) | Скасувати | Зберечи | Маєте найновшу версію, файно! | Команда не вдала сі | Вийти з agterm? |
| Покутська бесіда | Скасувати | Зберечи | Ади, у вас найновіша версія! | Команда си не вдала | Війти з agterm? |
| Буковинська бесіда | Скасувати | Зберечи | Ади, у вас найновіша версія! | Команда си не вдала | Війти з agterm? |
| Гуцульська бесіда | Скасуват | Зберегти | Нічьо оновлюват, у вас найновіша версія! | Команда си не вдала | Війти з agterm? |
| Бойківська | Скасувати | Зберегти | У вас найновіша версія! | Команда ся не вдала | Вийти з agterm? |
| Закарпатська | Скасувати | Зберечи | У вас майновіша версія! | Команда ся не вдала | Вийти з agterm? |
| Львівська говірка | Скасувати | Зберегти | Маєте найновшу версію, направду! | Команда ни вдала сі | Вже фалюєте з agterm? |
| Канадська українська | Скасувати | Зберечи | Маєте найновішу версію. Файно! | Команда сі не вдала | Вийти з agterm? |
| Енеїда (Котляревський) | Цур йому! | Сховать у скриню | Усе в тебе, пане-брате, новеньке! | Команда к бісу пішла | Покинуть agterm, пане-брате? |

The drafts follow the style above; where they stretch the sources (a word derived by rule, a feature of one
говірка applied to the whole locale), the reviewer decides.

## Open

- Beyond Ukraine's borders, Ukrainian говори the sources treat as such: Lemko (western Zakarpattia, Slovakia, Poland;
  the plan counted it as Rusyn, the article as a Carpathian говір), Pidliashshia, Kholm and Berestia (northern
  наріччя, in Poland and Belarus) and Kuban «балачка» (a Steppe variety). Which of them get a locale?
- Who reviews each locale: every agent-drafted dialect and fun locale names its reviewer in the manifest.
- Glossary product terms: dialect words (`ґражда`, `курінь`) or `uk`'s terms everywhere so docs and screenshots match?
