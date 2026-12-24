defmodule Square.Insights do
  @moduledoc """
  Per-person Inbox. Rules produce actionable suggestions from current facts,
  never a second task list or a copy of a balance. Personal choices are
  independent, and notes and mentions always use current record access.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1]
  alias Square.{Activity, Clock, Repo, Scope}
  alias Square.Insights.{Rules, Threads}

  def feed(s), do: list(s, "active")

  def unread_count(s) do
    if current?(s) do
      Threads.unread_count(s)
    else
      0
    end
  end

  def list(s, tab) do
    if current?(s) do
      today = Clock.today(s)
      choices = choices(s)

      (mentions(s, tab) ++ Rules.items(s))
      |> Enum.map(&decorate(&1, choices[&1.id], today))
      |> Enum.filter(&(&1.tab == tab))
      |> Enum.sort_by(&(!&1.pinned))
    else
      []
    end
  end

  def recent(s) do
    if current?(s), do: Threads.recent(s), else: []
  end

  def thread(s, type, id) do
    if current?(s) do
      if data = Threads.load(s, type, id) do
        choices = choices(s)
        today = Clock.today(s)

        unread =
          for n <- data.notes,
              n.mention_id == s.actor_id,
              key = "mention-#{n.id}",
              tab(choices[key], today) == "active",
              do: key

        Map.put(data, :unread, unread)
      end
    end
  end

  def post(s, type, id, params, request_id) when is_map(params) do
    locked(s, fn -> Threads.post(s, type, id, params, request_id) end)
  end

  def choose(s, key, action) when is_binary(key) and action in ~w(pin reset dismiss snooze) do
    locked(s, fn ->
      if relevant?(s, key),
        do: change(s, key, action),
        else: {:error, :unavailable}
    end)
  end

  def choose(_, _, _), do: {:error, :unavailable}

  defp relevant?(s, "mention-" <> raw_id), do: Threads.mention?(s, raw_id)
  defp relevant?(s, key), do: Enum.any?(Rules.items(s), &(&1.id == key))

  defp current?(s), do: Scope.fetch(s.agency_id, s.actor_id) == s

  defp locked(s, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        if current?(s), do: fun.(), else: {:error, :unavailable}
      end)

    if match?({:ok, _}, result) and not Repo.in_transaction?(), do: Activity.notify(s)
    result
  end

  defp mentions(s, tab) do
    notes = Threads.mentions(s, tab)
    names = if notes != [], do: Scope.names(s)

    for {note, subject} <- notes do
      %{
        id: "mention-#{note.id}",
        category: t("Mention"),
        title: "#{names[note.author_id]} · #{subject.title}",
        detail: String.slice(note.body, 0, 160),
        action: t("Read note"),
        path: subject.path <> "#notes-#{note.id}",
        property_id: subject.property_id,
        agent_id: s.actor_id
      }
    end
  end

  defp decorate(item, choice, today) do
    Map.merge(item, %{
      tab: tab(choice, today),
      pinned: match?(%{state: "pinned"}, choice),
      until: choice && choice.until
    })
  end

  defp tab(%{state: "dismissed"}, _), do: "dismissed"

  defp tab(%{state: "snoozed", until: date}, today),
    do: if(Date.after?(date, today), do: "snoozed", else: "active")

  defp tab(_, _), do: "active"

  defp scoped(s),
    do:
      from(c in "inbox_choices", where: c.agency_id == ^s.agency_id and c.actor_id == ^s.actor_id)

  defp choices(s) do
    Repo.all(from c in scoped(s), select: {c.key, %{state: c.state, until: type(c.until, :date)}})
    |> Map.new()
  end

  defp change(s, key, "reset") do
    Repo.delete_all(from c in scoped(s), where: c.key == ^key)
    {:ok, :reset}
  end

  defp change(s, key, action) do
    {state, date} =
      case action do
        "pin" -> {"pinned", nil}
        "dismiss" -> {"dismissed", nil}
        "snooze" -> {"snoozed", Date.add(Clock.today(s), 1)}
      end

    Repo.insert_all(
      "inbox_choices",
      [%{agency_id: s.agency_id, actor_id: s.actor_id, key: key, state: state, until: date}],
      conflict_target: [:agency_id, :actor_id, :key],
      on_conflict: {:replace, [:state, :until]}
    )

    {:ok, state}
  end
end
