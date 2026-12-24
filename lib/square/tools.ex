defmodule Square.Tools do
  @moduledoc "Manager operations, agency-scoped data exchange and calendar cover."
  import Square.I18n, only: [t: 1, t: 2, local_date: 2]
  import Ecto.Query
  alias Square.{Activity, Clock, CRM, Dashboard, Repo, Scope, Tasks, Viewings}
  alias Square.Tools.Leave

  def manager?(%Scope{role: :manager} = s),
    do: match?(%Scope{role: :manager}, Scope.fetch(s.agency_id, s.actor_id))

  def manager?(_), do: false

  defp locked(s, action, notify_zero \\ false) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        if manager?(s), do: action.(), else: {:error, :forbidden}
      end)

    if match?({:ok, _}, result) and (notify_zero or result != {:ok, 0}) and
         not Repo.in_transaction?(),
       do: Activity.notify(s)

    result
  end

  defp plans(s) do
    from l in Leave,
      where: l.agency_id == ^s.agency_id and is_nil(l.cancelled_at),
      order_by: [l.starts_on, l.id]
  end

  defp overlaps(s, first, last) do
    from l in plans(s), where: l.starts_on <= ^last and l.ends_on >= ^first
  end

  def absent?(s, agent_id, date) do
    Repo.exists?(from l in overlaps(s, date, date), where: l.agent_id == ^agent_id)
  end

  def busy(s, agent_id, day) do
    from(l in overlaps(s, day, Date.add(day, 7)), where: l.agent_id == ^agent_id)
    |> Repo.all()
    |> Enum.map(&{midnight(&1.starts_on), midnight(Date.add(&1.ends_on, 1))})
  end

  defp midnight(day), do: Clock.utc(day, ~T[00:00:00])

  def cover(s, agent_id) do
    today = Clock.today(s)

    Repo.one(
      from l in overlaps(s, today, today), where: l.agent_id == ^agent_id, select: l.cover_id
    ) || agent_id
  end

  def can_deactivate(s, id) do
    today = Clock.today(s)

    if Repo.exists?(
         from l in plans(s),
           where: l.ends_on >= ^today and (l.agent_id == ^id or l.cover_id == ^id)
       ) do
      {:error, t("End active or scheduled cover before deactivating this colleague.")}
    else
      :ok
    end
  end

  def upcoming(s) do
    if manager?(s) do
      today = Clock.today(s)
      Repo.all(from l in plans(s), where: l.ends_on >= ^today)
    else
      []
    end
  end

  def coverage_alerts(%Scope{role: :manager} = s) do
    today = Clock.today(s)
    names = Scope.names(s)

    for plan <- upcoming(s), Date.diff(plan.starts_on, today) <= 7 do
      %{
        id: plan.id,
        title:
          t("%{cover} covers %{agent}", cover: names[plan.cover_id], agent: names[plan.agent_id]),
        detail: dates(plan),
        action: t("Review cover"),
        path: "/coverage"
      }
    end
  end

  def coverage_alerts(_), do: []

  def dates(plan) do
    t("%{first} to %{last}",
      first: local_date(plan.starts_on, "%-d %b %Y"),
      last: local_date(plan.ends_on, "%-d %b %Y")
    )
  end

  # Audit entries retain their original language regardless of the viewer's locale.
  defp audit_dates(plan),
    do:
      Calendar.strftime(plan.starts_on, "%-d %b %Y") <>
        " to " <> Calendar.strftime(plan.ends_on, "%-d %b %Y")

  def schedule(s, params) do
    locked(
      s,
      fn ->
        with {:ok, plan} <- validate(s, params),
             {:ok, saved} <- Repo.insert(plan),
             {:ok, count} <- apply_cover(s, saved) do
          names = Scope.names(s)

          Activity.log(
            s,
            "cover",
            saved.id,
            "Scheduled cover",
            "#{names[saved.cover_id]} covers #{names[saved.agent_id]} · #{audit_dates(saved)}"
          )

          {:ok, count}
        end
      end,
      true
    )
  end

  defp validate(s, params) do
    agent = Dashboard.id(params["agent_id"])
    replacement = Dashboard.id(params["cover_id"])

    with true <- agent != replacement and Scope.agent?(s, agent) and Scope.agent?(s, replacement),
         {:ok, first} <- parse_date(params["starts_on"]),
         {:ok, last} <- parse_date(params["ends_on"]) do
      query =
        from l in overlaps(s, first, last),
          where: l.agent_id in ^[agent, replacement] or l.cover_id == ^agent

      cond do
        Date.before?(first, Clock.today(s)) or Date.before?(last, first) or last.year >= 9999 ->
          {:error, t("Choose today or later and check the end date.")}

        Repo.exists?(query) ->
          {:error, t("These dates overlap another absence or cover commitment.")}

        true ->
          {:ok,
           %Leave{
             agency_id: s.agency_id,
             agent_id: agent,
             cover_id: replacement,
             starts_on: first,
             ends_on: last
           }}
      end
    else
      false -> {:error, t("Choose two different active team members.")}
      _ -> {:error, t("Enter both dates.")}
    end
  end

  defp parse_date(value) when is_binary(value), do: Date.from_iso8601(value)
  defp parse_date(_), do: :error

  def cancel(s, id) do
    locked(s, fn ->
      today = Clock.today(s)
      key = Dashboard.id(id) || 0
      query = from l in plans(s), where: l.id == ^key and l.ends_on >= ^today

      case Repo.one(query) do
        nil ->
          {:error, t("This cover period has already ended.")}

        plan ->
          Repo.update!(Ecto.Changeset.change(plan, cancelled_at: Clock.now(s)))
          Activity.log(s, "cover", key, "Ended cover", audit_dates(plan))
          {:ok, :ended}
      end
    end)
  end

  def run(s) do
    locked(s, fn ->
      today = Clock.today(s)
      active = Repo.all(overlaps(s, today, today))
      sum_changes(active, &apply_cover(s, &1))
    end)
  end

  # Transfer already-booked visits when leave is scheduled so the receiving
  # calendar reserves the time immediately. Other work moves when leave starts.
  defp apply_cover(s, plan) do
    current = !Date.after?(plan.starts_on, Clock.today(s))
    enquiries = Enum.filter(open_enquiries(s), &(&1.agent_id == plan.agent_id))
    from = midnight(plan.starts_on)
    until = midnight(Date.add(plan.ends_on, 1))

    booked =
      Viewings.for_enquiries(s, Enum.map(enquiries, & &1.id))
      |> Enum.filter(&Viewings.open?/1)
      |> Enum.group_by(& &1.enquiry_id)

    pending =
      Enum.filter(enquiries, fn e ->
        visits = Map.get(booked, e.id, [])
        due = !is_nil(e.follow_up) and !Date.after?(e.follow_up, plan.ends_on)
        # Keep a visit scheduled outside the absence with its original agent
        # unless there is another action on that enquiry due during leave.
        (current and (visits == [] or due)) or
          Enum.any?(visits, fn booking ->
            DateTime.before?(booking.starts_at, until) and DateTime.after?(booking.ends_at, from)
          end)
      end)

    with {:ok, count} <- sum_changes(pending, &move(s, &1, plan.cover_id)) do
      tasks =
        if current do
          Enum.filter(Tasks.open(s), fn task ->
            task.agent_id == plan.agent_id and !Date.after?(task.due_on, plan.ends_on)
          end)
        else
          []
        end

      with {:ok, moved} <- sum_changes(tasks, &Tasks.change(s, &1.id, {:assign, plan.cover_id})),
           do: {:ok, count + moved}
    end
  end

  defp move(s, e, destination) do
    case CRM.update_enquiry(s, e.id, %{"agent_id" => destination}) do
      {:error, reason} when is_binary(reason) -> {:error, "#{e.contact.name} · #{reason}"}
      result -> result
    end
  end

  defp sum_changes(items, action) do
    Enum.reduce_while(items, {:ok, 0}, fn item, {:ok, count} ->
      case action.(item) do
        {:ok, n} when is_integer(n) -> {:cont, {:ok, count + n}}
        {:ok, _} -> {:cont, {:ok, count + 1}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  def preview(s, csv, agent_id) do
    if manager?(s),
      do: Square.Tools.Exchange.preview(s, csv, Dashboard.id(agent_id)),
      else: {:error, :forbidden}
  end

  def preview_listings(s, csv, agent_id, owner_id) do
    if manager?(s),
      do: Square.Tools.Drafts.preview(s, csv, Dashboard.id(agent_id), Dashboard.id(owner_id)),
      else: {:error, :forbidden}
  end

  def import_contacts(s, review) do
    commit(
      s,
      review,
      "contacts",
      fn -> preview(s, review.csv, review.agent_id) end,
      &CRM.create_contact(s, &1.attrs)
    )
  end

  def import_listings(s, review) do
    commit(
      s,
      review,
      "draft listings",
      fn ->
        preview_listings(s, review.csv, review.agent_id, review.owner_id)
      end,
      &Square.Inventory.import_draft(s, &1.attrs)
    )
  end

  defp commit(s, review, subject, check, save) do
    locked(s, fn ->
      with {:ok, current} <- check.(),
           true <- current == review and current.count > 0 do
        ready = Enum.filter(current.rows, &is_nil(&1.reason))

        with {:ok, count} <- sum_changes(ready, save) do
          Activity.log(s, "agency", s.agency_id, "Imported #{subject}", "#{count} added")
          {:ok, count}
        end
      else
        false -> {:error, t("These records changed. Review the file again.")}
        error -> error
      end
    end)
  end

  def export(s, kind) do
    with {:ok, csv} <- Square.Tools.Exchange.export(s, kind) do
      if kind not in ["template", "listing-template"],
        do: Activity.log(s, "agency", s.agency_id, "Exported CSV", kind)

      {:ok, csv}
    end
  end

  def open_enquiries(s) do
    if manager?(s),
      do: Enum.reject(CRM.enquiries(s), &(&1.status in ["won", "lost"] or &1.pending_review)),
      else: []
  end

  def reassign(s, assignments, target) do
    locked(s, fn ->
      target = Dashboard.id(target)
      open = Map.new(open_enquiries(s), &{&1.id, &1})

      selected =
        Enum.map(assignments, fn {id, owner} ->
          case open[id] do
            %{agent_id: ^owner} = e -> e
            _ -> nil
          end
        end)

      cond do
        !Scope.agent?(s, target) or absent?(s, target, Clock.today(s)) ->
          {:error, t("Choose an available colleague.")}

        Enum.any?(selected, &is_nil/1) ->
          {:error, t("A selected enquiry changed or closed. Refresh before assigning.")}

        true ->
          case Enum.reject(selected, &(&1.agent_id == target)) do
            [] -> {:error, t("Select an enquiry to move to a different person.")}
            changes -> sum_changes(changes, &move(s, &1, target))
          end
      end
    end)
  end
end
