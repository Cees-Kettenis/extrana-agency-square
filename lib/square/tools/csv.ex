defmodule Square.Tools.CSV do
  @moduledoc "Small UTF-8 spreadsheets with quoted fields and doubled quotes."
  import Square.I18n, only: [t: 1, t: 2]
  @max_size 250_000
  @max_rows 250
  @header ~w(name email phone roles)

  def max_bytes, do: @max_size
  def header, do: @header

  def encode(rows) do
    records = Enum.map_join(rows, "\r\n", fn row -> Enum.map_join(row, ",", &quote_cell/1) end)
    "\uFEFF" <> records <> "\r\n"
  end

  defp quote_cell(value) do
    text = to_string(value)
    safe = if String.match?(text, ~r/^\s*[+\-=@]|^[\t\r\n]/u), do: "'" <> text, else: text
    "\"" <> String.replace(safe, "\"", "\"\"") <> "\""
  end

  def parse(file, columns \\ @header)

  def parse(file, columns) when is_binary(file) and byte_size(file) <= @max_size do
    if String.valid?(file) and !String.contains?(file, <<0>>) do
      file
      |> String.trim_leading("\uFEFF")
      |> String.replace(["\r\n", "\r"], "\n")
      |> scan(:start, [], [], [])
      |> validate(columns)
    else
      {:error, t("Save the file as UTF-8 CSV.")}
    end
  end

  def parse(_, _), do: {:error, t("Choose a CSV file under 250 KB.")}

  defp validate({:error, _} = error, _), do: error

  defp validate([header | rows], columns) when rows != [] do
    names = Enum.map(header, &String.downcase/1)

    cond do
      Enum.sort(names) != Enum.sort(columns) ->
        {:error, t("Use the template columns %{columns}.", columns: Enum.join(columns, ", "))}

      length(rows) > @max_rows ->
        {:error, t("Import up to 250 rows per file.")}

      true ->
        {:ok,
         Enum.map(rows, fn row ->
           if length(row) == length(names), do: Map.new(Enum.zip(names, row)), else: nil
         end)}
    end
  end

  defp validate(_, _), do: {:error, t("Include a header and at least one row.")}

  defp scan(<<>>, :quoted, _, _, _), do: bad_quotes()
  defp scan(<<>>, _, chars, row, rows), do: Enum.reverse(collect(chars, row, rows))

  defp scan(<<?", ?", rest::binary>>, :quoted, chars, row, rows),
    do: scan(rest, :quoted, [?" | chars], row, rows)

  defp scan(<<?", rest::binary>>, :quoted, chars, row, rows),
    do: scan(rest, :closed, chars, row, rows)

  defp scan(<<?", rest::binary>>, :start, [], row, rows), do: scan(rest, :quoted, [], row, rows)

  defp scan(<<byte, rest::binary>>, :quoted, chars, row, rows),
    do: scan(rest, :quoted, [byte | chars], row, rows)

  defp scan(<<?,, rest::binary>>, _, chars, row, rows),
    do: scan(rest, :start, [], [cell(chars) | row], rows)

  defp scan(<<?\n, rest::binary>>, _, chars, row, rows),
    do: scan(rest, :start, [], [], collect(chars, row, rows))

  defp scan(<<?", _::binary>>, _, _, _, _), do: bad_quotes()
  defp scan(_, :closed, _, _, _), do: bad_quotes()

  defp scan(<<byte, rest::binary>>, _, chars, row, rows),
    do: scan(rest, :bare, [byte | chars], row, rows)

  defp collect(chars, row, rows) do
    case [cell(chars) | row] do
      [""] -> rows
      fields -> [Enum.reverse(fields) | rows]
    end
  end

  defp cell(chars), do: chars |> Enum.reverse() |> :erlang.list_to_binary() |> String.trim()

  defp bad_quotes,
    do: {:error, t("Check the quotation marks or save the spreadsheet as CSV again.")}
end
