defmodule SquareWeb.PortalsController do
  use SquareWeb, :controller
  alias Square.{Money, Statements}

  def statement(conn, %{"token" => token} = params) do
    case Statements.for_portal(token, params) do
      {:ok, report} ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("referrer-policy", "no-referrer")
        |> send_download({:binary, csv(report)},
          filename: "rent-#{month(report.first)}-#{month(report.last)}.csv",
          content_type: "text/csv"
        )

      _ ->
        send_resp(conn, 404, t("Statement unavailable"))
    end
  end

  defp month(date), do: Calendar.strftime(date, "%Y-%m")

  defp csv(report) do
    t = report.totals

    rows =
      for row <- report.rows do
        [
          month(row.period),
          quote_label(row.label),
          Money.input(row.billed),
          Money.input(row.received),
          Money.input(row.outstanding)
        ]
      end

    [
      ["Rent month", "Property", "Billed (RM)", "Received (RM)", "Outstanding (RM)"]
      | rows
    ]
    |> Enum.concat([
      ["", "Total", Money.input(t.billed), Money.input(t.received), Money.input(t.outstanding)],
      ["", "Maintenance (RM)", "", Money.input(t.expenses), ""],
      ["", "Net receipts (RM)", "", Money.input(t.net), ""]
    ])
    |> Enum.map_join("", &(Enum.join(&1, ",") <> "\r\n"))
  end

  # Quote property names as data even when a spreadsheet would evaluate them.
  defp quote_label(value) do
    text = value |> String.replace(~r/[\x00-\x1F]/, " ") |> String.replace("\"", "\"\"")
    prefix = if Regex.match?(~r/^\s*[=+@-]/u, text), do: "'", else: ""
    "\"" <> prefix <> text <> "\""
  end
end
