# Translations

The widget is written in English. Every other language is one JSON file in this folder, named by its language code: `cs.json` (Czech), `de.json`, `fr.json`, `pt-BR.json`, … `build.sh` copies the files into the app, and the app offers every language it finds: in the globe menu in the panel header and under Settings → General → Language. Nothing else in the code needs to change.

## Add a language

You need macOS 15 or newer with the Xcode Command Line Tools (`xcode-select --install`).

1. Build the app once and print a file to fill in, with every text the app shows:

   ```sh
   ./build.sh
   ClaudeUsage.app/Contents/MacOS/ClaudeUsage --strings de > Localizations/de.json
   ```

   Use the code macOS uses for the language: `de`, `fr`, `es`, `it`, `pt-BR`, `ja`, `ko`, `zh-Hans`, … The app shows the language by its own name (Deutsch, Français, Português (Brasil)), taken from macOS.

2. Translate every value. The keys on the left are the English texts; don't change them.

   ```json
   "Check for updates": "Nach Updates suchen",
   "%@ is waiting for you": "%@ wartet auf dich",
   "Context %d%%": "Kontext %d %%",
   ```

3. Build, check and look at it:

   ```sh
   ./build.sh
   ClaudeUsage.app/Contents/MacOS/ClaudeUsage --check-translations
   ClaudeUsage.app/Contents/MacOS/ClaudeUsage --demo --lang de
   ```

   `--demo` shows the panel and the desktop card with made-up data; `--lang de` sets the language for this run only. Quit it from the panel's ⏻ button when you're done.

4. Open a pull request with the file, and add one line under the next version in `CHANGELOG.md` (e.g. `- German translation.`).

Fixing a translation is the same: edit the file, run steps 3 and 4.

## The rules

- **Placeholders.** `%@` is a text (a name, a time, a size) and `%d` a whole number. Keep every placeholder of the key in your translation, the same kind and the same number of times. To put them in a different order, number them: `"%1$@ wartet seit %2$@"` (`%2$@` is the key's second placeholder).
- **Percent sign.** `%%` prints `%`. Write `"%d %%"` for "42 %" if your language puts a space before it.
- **Plurals.** When the number changes the words, give the forms instead of one text. The form is picked by the first `%d` number:

  ```json
  "%d open": {
    "one": "%d offen",
    "other": "%d offen"
  },
  "+ %d more": {
    "one": "+ %d weitere",
    "other": "+ %d weitere"
  }
  ```

  The forms follow the [Unicode CLDR plural rules](https://www.unicode.org/cldr/charts/latest/supplemental/language_plural_rules.html): German, Spanish, Italian, English, French, Portuguese: `one` (1), `other` (0, 2 and more). French and Portuguese are the one exception: CLDR puts 0 in `one`, but the app uses `other` for 0, so a count of nothing reads plural (`0 sessions ouvertes`, `0 processos`). Czech and Slovak: `one`, `few` (2–4), `other`. Polish, Russian, Ukrainian: `one`, `few`, `many`. Japanese, Korean, Chinese: `other` only. A form may leave out the number (`"one": "eine weitere"`). `%d replies` and `%d sessions` must leave it out: they are labels under a number. The check tells you which forms your language needs. A key without plural forms in English can still have them in your file when it has a `%d`.
- **Same as English is fine.** Words your language takes over (Session, Handoff, swap) can stay English; still write them into the file, so the check knows they are done.
- **Missing texts show English.** A key missing from your file, or left `""`, shows the English text in the app, so a half-done file works, but the check (and CI) fails until every key is there.
- **Short.** The panel is 320 pt wide and the desktop card smaller. Keep texts about as long as the English ones and check them in `--demo`.
- **Dates and times** come from macOS in your language, with the user's region.

## What the check reports

`--check-translations` (also run by `./build.sh` as a warning and by CI as an error) checks every file in the app:

| Message | Fix |
|---|---|
| `missing "…"` | The code has a text your file doesn't: add it. Or run `./build.sh` (so the app has your latest file) and `--strings <code> > Localizations/<code>.json`: it writes the file again with `""` for the missing ones. |
| `not translated yet: "…"` | The value is empty. |
| `unused key "…"` | The code no longer uses this text: remove it. |
| `placeholders … differ from the key's` | A `%@` or `%d` is missing, extra or of the other kind, or a `%` should be `%%`. |
| `… needs the plural forms […]` | Add those forms. |

## For developers

- In the code every UI text is `L("English text")`, with values as placeholders: `L("Context %d%%", percent)`, `L("%@ is waiting for you", name)`. The key is always a plain string literal right after `L(`, never built from parts: `build.sh` lists the keys from the source, and `--strings` and the check use that list.
- Don't split a sentence into pieces (`L("resets in ") + time`): other languages order words differently. Use one key with a placeholder.
- A new or changed English text needs its translation in every file in this folder, or CI fails. Copy the English text in when you don't know the language; a native speaker can fix it later.
- `en.json` only adds English plural forms where a count needs them (`1 system process`); English itself lives in the code.
- New plural rules (a language not listed above) go into `Lang.plural` in `ClaudeUsageWidget.swift`.
