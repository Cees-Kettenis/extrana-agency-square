# Interface languages

English is the default. Pick **Bahasa Melayu** or **简体中文** in the header. The browser stores `square_locale` for a year, including across sign-ins. A shared computer keeps the last choice. Switching reloads the current URL. Save a draft first if you want to keep edits.

`SquareWeb.Locale` accepts only `en`, `ms` and `zh`. It sets the Gettext backend language for HTTP and passes it to each LiveView through the signed session. Unsupported or missing values use English. The public site, sign-in, staff workspace, shared pages, brochures and reconnect page follow the same preference. Browser-native date controls and map labels follow their own providers.

## Adding copy

Use the shared helpers in `Square.I18n`. Web modules import them. Keep templates as ordinary escaped HEEx. Use complete phrases so translators can reorder words and placeholders.

```elixir
t("Today")
t("Homes in %{market}", market: market)
tn("1 listing", "%{count} listings", count)
```

For a fixed list of labels defined in a module attribute, mark each literal with `t_mark/1` and resolve it with `ui_text/1` when rendering. Use `local_date/2` for readable dates. Validation messages use the errors catalogue via `translate_error/1`. Keep direct Gettext calls inside the wrapper.

Keep database values, CSV import keys, form values and API identifiers stable. Never look up arbitrary user input as a translation key. Names, descriptions, private notes and message bodies retain their original wording. A supplied Malay or Chinese property description appears first for that language. Outgoing draft language is chosen separately.

## Updating translations

```sh
mix gettext.extract
mix gettext.merge priv/gettext --locale ms --no-fuzzy
mix gettext.merge priv/gettext --locale zh --no-fuzzy
```

Edit the two sets of PO files under `priv/gettext/{ms,zh}/LC_MESSAGES/`. Keep every interpolation placeholder, including `%{count}` in plural messages. Malay and Chinese each use one plural form. Review wording in context before release.

```sh
mix gettext.extract --check-up-to-date
mix test test/i18n
mix precommit
```

The catalogue test checks for missing messages, unreviewed fuzzy translations and placeholder mismatches. See [browser verification](verification.md) for language switching and map checks.
