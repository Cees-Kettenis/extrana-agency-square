defmodule Square.LocalDate do
  @moduledoc "Localized display dates. Leave date input values, exports and database dates unchanged."
  import Square.I18n, only: [t_mark: 1, ui_text: 1]

  @months {t_mark("January"), t_mark("February"), t_mark("March"), t_mark("April"), t_mark("May"),
           t_mark("June"), t_mark("July"), t_mark("August"), t_mark("September"),
           t_mark("October"), t_mark("November"), t_mark("December")}
  @short_months {t_mark("Jan"), t_mark("Feb"), t_mark("Mar"), t_mark("Apr"), t_mark("May"),
                 t_mark("Jun"), t_mark("Jul"), t_mark("Aug"), t_mark("Sep"), t_mark("Oct"),
                 t_mark("Nov"), t_mark("Dec")}
  @days {t_mark("Monday"), t_mark("Tuesday"), t_mark("Wednesday"), t_mark("Thursday"),
         t_mark("Friday"), t_mark("Saturday"), t_mark("Sunday")}
  @short_days {t_mark("Mon"), t_mark("Tue"), t_mark("Wed"), t_mark("Thu"), t_mark("Fri"),
               t_mark("Sat"), t_mark("Sun")}

  def format(value, format, "en"), do: Calendar.strftime(value, format)

  def format(value, format, locale) do
    Calendar.strftime(value, order(format, locale),
      month_names: &ui_text(elem(@months, &1 - 1)),
      abbreviated_month_names: &ui_text(elem(@short_months, &1 - 1)),
      day_of_week_names: &ui_text(elem(@days, &1 - 1)),
      abbreviated_day_of_week_names: &ui_text(elem(@short_days, &1 - 1))
    )
  end

  defp order(format, "ms"), do: String.replace(format, " at ", " pada ")

  defp order(format, "zh") do
    format
    |> String.replace(~r/%A, %[-]?d %[bB] %Y/, "%Y年%B%-d日 %A")
    |> String.replace(~r/%[-]?d %[bB] %Y/, "%Y年%B%-d日")
    |> String.replace(~r/%[-]?d %[bB]/, "%B%-d日")
    |> String.replace(~r/%[bB] %Y/, "%Y年%B")
    |> String.replace(" at ", " ")
  end

  defp order(format, _), do: format
end
