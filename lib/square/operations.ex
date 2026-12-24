defmodule Square.Operations do
  @moduledoc "Process local work under the same agency lock as interactive edits."
  import Ecto.Query
  import Square.I18n, only: [t: 2, t_mark: 1, ui_text: 1]
  alias Square.{Repo, Scope, Activity, Rentals, Communications, Clock, Brand, Tools, Discovery}

  defp agency(s), do: from(a in "agencies", where: a.id == ^s.agency_id)

  def status(s) do
    if authorized?(s) do
      Repo.one!(
        from a in agency(s),
          select: %{
            paused: a.automation_paused,
            checked: type(a.last_checked, :utc_datetime),
            result: a.last_result
          }
      )
    end
  end

  def pause(s, value) when is_boolean(value) do
    result =
      locked(s, fn ->
        Repo.update_all(agency(s), set: [automation_paused: value])

        Activity.log(
          s,
          "agency",
          s.agency_id,
          if(value, do: "Paused automatic checks", else: "Resumed automatic checks")
        )

        {:ok, value}
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  def run(s, mode \\ :manual) when mode in [:manual, :automatic] do
    with {:ok, stats} when is_map(stats) <- process_due(s, mode) do
      # A collision in a leave plan must not postpone rent processing.
      {changes, failures} =
        Enum.reduce(
          [
            {t_mark("Leave cover"), Tools},
            {t_mark("Saved searches"), Discovery},
            {t_mark("Agency invoices"), Brand}
          ],
          {0, []},
          fn {name, context}, {n, errors} ->
            case locked(s, fn ->
                   if mode == :automatic and status(s).paused, do: {:ok, 0}, else: context.run(s)
                 end) do
              {:ok, count} -> {n + count, errors}
              {:error, _} -> {n, [name | errors]}
            end
          end
        )

      changed = changes + stats.messages + stats.charges + stats.escalations

      description =
        "#{stats.charges} charges, #{stats.escalations} reviews, #{stats.messages} simulated outbox entries, #{changes} other updates"

      note =
        if failures == [],
          do: description,
          else: description <> ". Check " <> Enum.join(failures, ", ")

      result =
        locked(s, fn ->
          previous = status(s)
          Repo.update_all(agency(s), set: [last_checked: Clock.now(s), last_result: note])

          if mode == :manual or changed > 0 or (failures != [] and previous.result != note) do
            Activity.log(
              s,
              "agency",
              s.agency_id,
              if(mode == :manual, do: "Processed scheduled work", else: "Automatic check"),
              note
            )
          end

          {:ok, Map.merge(stats, %{changes: changes, failures: failures})}
        end)

      if mode == :manual or changed > 0 or failures != [], do: Activity.notify(s)
      result
    end
  end

  def display_result(nil), do: nil

  def display_result(text) do
    [summary | failures] = String.split(text, ". Check ", parts: 2)

    case Regex.run(
           ~r/^(\d+) charges, (\d+) reviews, (\d+) simulated outbox entries, (\d+) other updates$/,
           summary
         ) do
      [_, charges, reviews, entries, updates] ->
        translated =
          t(
            "%{charges} charges, %{reviews} reviews, %{entries} simulated outbox entries, %{updates} other updates",
            charges: charges,
            reviews: reviews,
            entries: entries,
            updates: updates
          )

        case failures do
          [] ->
            translated

          [names] ->
            t("%{summary}. Check %{items}",
              summary: translated,
              items: names |> String.split(", ") |> Enum.map_join(", ", &ui_text/1)
            )
        end

      _ ->
        text
    end
  end

  defp process_due(s, mode) do
    locked(s, fn ->
      if mode == :automatic and status(s).paused do
        {:ok, :paused}
      else
        with {:ok, summary} <- Rentals.run(s),
             {:ok, messages} <- Communications.run(s) do
          {:ok, Map.put(summary, :messages, length(messages))}
        end
      end
    end)
  end

  defp locked(s, fun) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
      if authorized?(s), do: fun.(), else: {:error, :forbidden}
    end)
  end

  defp authorized?(s) do
    s.agency_id == Application.fetch_env!(:square, :public_agency_id) and Scope.manager?(s) and
      Scope.fetch(s.agency_id, s.actor_id) == s
  end
end
