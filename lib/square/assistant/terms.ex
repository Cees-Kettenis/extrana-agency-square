defmodule Square.Assistant.Terms do
  @moduledoc "Extract only unambiguous labelled figures. A person reviews all five before conversion."
  import Square.I18n, only: [t: 1]
  alias Square.Money

  # Recognise the labels shown by each interface, regardless of the current display language.
  @labels [
    {"rent",
     ~r/^(?:月租|(?:(?:monthly|agreed) rent(?:al)?(?: amount)?|rent(?:al)?(?!\s+due\b)(?: per month)?|sewa bulanan)\b)/iu},
    {"deposit", ~r/^(?:押金|(?:(?:security|separate|rental) )?deposit(?: amount)?\b)/iu},
    {"billing_day",
     ~r/^(?:账单日|(?:billing day|payment day|(?:rent|payment) due(?: on)?(?: the)?|due day|hari bil)\b)/iu},
    {"start_date",
     ~r/^(?:起租日|(?:first day|start date|tenancy start(?: date)?|commencement date|tarikh mula)\b)/iu},
    {"end_date",
     ~r/^(?:到期日|last day\b(?: \(inclusive\))?|(?:end date|tenancy end(?: date)?|expiry date|tarikh tamat)\b)/iu}
  ]

  def extract(text) when is_binary(text) and byte_size(text) <= 100_000 do
    lines = text |> String.split(~r/[\n;\r]+/, trim: true) |> Enum.map(&String.trim/1)

    Enum.reduce(@labels, %{}, fn {field, pattern}, found ->
      values =
        for line <- lines, Regex.match?(pattern, line), uniq: true do
          value =
            line
            |> String.replace(pattern, "")
            |> String.replace(~r/^\s*[(（](?:RM|MYR)[)）]/iu, "")
            |> String.replace(~r/^(?:\s*(?:[:：=–]|-\s)\s*)?\s*/u, "")

          normalize(field, value)
        end

      case values do
        [v] when is_binary(v) -> Map.put(found, field, v)
        _ -> found
      end
    end)
  end

  def extract(_), do: %{}

  def validate(%{
        "start_date" => a,
        "end_date" => b,
        "rent" => r,
        "deposit" => d,
        "billing_day" => day
      }) do
    with true <- Enum.all?([a, b, r, d, day], &is_binary/1),
         {:ok, start} <- Date.from_iso8601(a),
         {:ok, last} <- Date.from_iso8601(b),
         false <- Date.before?(last, start),
         {:ok, rent} when rent > 0 <- Money.parse(r),
         {:ok, deposit} <- Money.parse(d),
         {n, ""} when n in 1..31 <- Integer.parse(day) do
      {:ok,
       %{
         "start_date" => Date.to_iso8601(start),
         "end_date" => Date.to_iso8601(last),
         "rent" => Money.input(rent),
         "deposit" => Money.input(deposit),
         "billing_day" => to_string(n)
       }}
    else
      _ -> {:error, t("Check the term dates, rent, deposit and billing day.")}
    end
  end

  def validate(_), do: {:error, t("Enter all five terms.")}

  defp normalize(field, value) when field in ["rent", "deposit"] do
    with [_, raw] <-
           Regex.run(
             ~r/^(?:RM|MYR)?\s*((?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,2})?)\s*(?:per month|\/month)?$/iu,
             value
           ),
         {:ok, sen} <- Money.parse(String.replace(raw, ",", "")) do
      Money.input(sen)
    else
      _ -> nil
    end
  end

  defp normalize("billing_day", value) do
    with [_, num] <-
           Regex.run(~r/^(\d{1,2})(?:st|nd|rd|th)?(?: of (?:each|every) month)?$/i, value),
         n when n in 1..31 <- String.to_integer(num),
         do: to_string(n),
         else: (_ -> nil)
  end

  defp normalize(_, value) do
    result =
      case Regex.run(~r/^(\d{1,2})[\/-](\d{1,2})[\/-](\d{4})$/, value) do
        [_, day, month, year] ->
          Date.new(String.to_integer(year), String.to_integer(month), String.to_integer(day))

        _ ->
          Date.from_iso8601(value)
      end

    case result do
      {:ok, d} -> Date.to_iso8601(d)
      _ -> nil
    end
  end
end
