defmodule Square.I18n.CatalogTest do
  use ExUnit.Case, async: true

  test "every supported translation has the right placeholders and is ready to use" do
    for domain <- ~w(default errors) do
      source = messages("priv/gettext/#{domain}.pot")

      for locale <- Square.I18n.locales() -- ["en"] do
        catalog = messages("priv/gettext/#{locale}/LC_MESSAGES/#{domain}.po")

        for {id, template} <- source do
          entry = Map.fetch!(catalog, id)
          refute "fuzzy" in List.flatten(entry.flags)
          {original, translated} = pair(template, entry)
          refute String.trim(translated) == "", "#{locale}: #{id}"
          assert bindings(original) == bindings(translated), "#{locale}: #{id}"
        end
      end
    end
  end

  defp messages(path) do
    for message <- Expo.PO.parse_file!(path).messages, !message.obsolete, into: %{} do
      {IO.iodata_to_binary(message.msgid), message}
    end
  end

  # Both Malay and Chinese use a single plural form, including the count.
  defp pair(%{msgid_plural: original}, %{msgstr: %{0 => translation}}),
    do: {IO.iodata_to_binary(original), IO.iodata_to_binary(translation)}

  defp pair(%{msgid: original}, %{msgstr: translation}),
    do: {IO.iodata_to_binary(original), IO.iodata_to_binary(translation)}

  defp bindings(text), do: Regex.scan(~r/%\{[^}]+\}/, text) |> MapSet.new()
end
