defmodule Square.Maintenance do
  @moduledoc """
  Repairs, owner decisions and actual invoice costs. A quote only authorizes the
  reviewed revision. No amount is recognised until the agent records completion.
  """

  import Ecto.Query
  import Square.I18n, only: [t_mark: 1, t: 1]
  alias Square.{Activity, Clock, Dashboard, Inventory, Money, Portals, Repo, Scope, Tasks}
  alias Square.Inventory.{Photos, Property, Space}
  alias Square.Maintenance.Repair
  alias Square.Rentals.Tenancy

  @closed ["completed", "cancelled"]
  @unavailable t_mark("This request is unavailable or has changed. Refresh and try again.")
  @actions %{
    "new" => t_mark("Get a quote"),
    "quoted" => t_mark("Check with owner"),
    "approved" => t_mark("Schedule repair"),
    "declined" => t_mark("Revise quote"),
    "scheduled" => t_mark("Record completion"),
    "completed" => t_mark("View invoice"),
    "cancelled" => t_mark("View details")
  }

  def action(status), do: Map.fetch!(@actions, status)
  def closed?(r), do: r.status in @closed

  defp agency(id), do: from(r in Repair, where: r.agency_id == ^id)

  defp scoped(%Scope{} = s) do
    query = agency(s.agency_id)

    cond do
      Scope.fetch(s.agency_id, s.actor_id) != s -> where(query, false)
      Scope.manager?(s) -> query
      true -> where(query, [r], r.agent_id == ^s.actor_id)
    end
  end

  defp named(query) do
    from r in query,
      join: p in Property,
      on: p.agency_id == r.agency_id and p.id == r.property_id,
      left_join: t in Tenancy,
      on: t.agency_id == r.agency_id and t.id == r.tenancy_id,
      left_join: sp in Space,
      on: sp.agency_id == r.agency_id and sp.id == t.space_id,
      select_merge: %{
        property:
          fragment(
            "CASE WHEN ? = 'room' THEN ? || ' · ' || ? ELSE ? END",
            sp.space_type,
            p.name,
            sp.name,
            p.name
          )
      }
  end

  def properties(s) do
    assigned = if Scope.fetch(s.agency_id, s.actor_id) == s, do: Inventory.properties(s), else: []
    ids = Enum.map(assigned, & &1.id)

    sold =
      Repo.all(
        from p in Property,
          where: p.agency_id == ^s.agency_id and p.id in ^ids and p.sold,
          select: p.id
      )

    Enum.reject(assigned, &(&1.id in sold))
  end

  def list(s, property_id \\ nil) do
    query = scoped(s)
    query = if property_id, do: where(query, [r], r.property_id == ^property_id), else: query

    Repo.all(
      from r in named(query),
        order_by: [asc: r.status in ^@closed, desc: r.id]
    )
  end

  def for_property(s, property_id) when is_integer(property_id) do
    for r <- list(s, property_id),
        do: Map.take(r, [:id, :issue, :status, :completed_on, :invoice_amount, :reported_at])
  end

  def search(s, text) do
    needle = "%#{text}%"

    from([r, p] in named(scoped(s)),
      where:
        ilike(p.name, ^needle) or ilike(r.issue, ^needle) or ilike(r.contractor, ^needle) or
          ilike(r.invoice_ref, ^needle),
      order_by: [desc: r.id],
      limit: 20
    )
    |> Repo.all()
    |> Enum.map(
      &%{
        title: &1.property,
        detail: String.slice(&1.issue, 0, 120),
        path: "/maintenance/#{&1.id}"
      }
    )
  end

  def get(s, id) do
    with key when is_integer(key) <- Dashboard.id(id),
         %Repair{} = r <- Repo.get(named(scoped(s)), key) do
      hd(with_photos([r]))
    end
  end

  defp with_photos([]), do: []

  defp with_photos([first | _] = repairs) do
    ids = Enum.map(repairs, & &1.id)

    kinds =
      Repo.all(
        from f in "repair_photos",
          where: f.agency_id == ^first.agency_id and f.repair_id in ^ids,
          select: {f.repair_id, f.kind}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    for r <- repairs, do: %{r | photos: Map.get(kinds, r.id, [])}
  end

  @doc "Use an agency ID only for an owner whose identity was checked by Portals.resolve/1."
  def expenses(scope_or_id, owner_id, first, last) do
    query =
      case scope_or_id do
        %Scope{} = s -> scoped(s)
        id when is_integer(id) -> agency(id)
      end

    from(r in query,
      where:
        r.owner_id == ^owner_id and r.status == "completed" and
          r.completed_on >= ^first and r.completed_on <= ^last,
      select: sum(r.invoice_amount)
    )
    |> Repo.one()
    |> case do
      nil -> 0
      total -> Decimal.to_integer(Decimal.new(total))
    end
  end

  defp homes(%{role: "tenant"} = link) do
    today = Clock.today(link)

    Repo.all(
      from t in Tenancy,
        join: tt in "tenancy_tenants",
        on: tt.agency_id == t.agency_id and tt.tenancy_id == t.id,
        join: p in Property,
        on: p.agency_id == t.agency_id and p.id == t.property_id and p.owner_id == t.owner_id,
        join: sp in Space,
        on: sp.agency_id == t.agency_id and sp.id == t.space_id and sp.property_id == p.id,
        where:
          t.agency_id == ^link.agency_id and tt.contact_id == ^link.contact_id and
            t.status == "active" and t.start_date <= ^today and t.end_date >= ^today and
            not p.sold,
        select: %{
          id: t.id,
          name: p.name,
          space: sp.name,
          space_type: sp.space_type,
          agent_id: t.agent_id,
          owner_id: t.owner_id,
          property_id: t.property_id
        }
    )
  end

  defp homes(_), do: []

  defp visible(%{role: "tenant"} = link) do
    ids = Enum.map(homes(link), & &1.id)
    where(agency(link.agency_id), [r], r.tenant_id == ^link.contact_id and r.tenancy_id in ^ids)
  end

  defp visible(%{role: "owner"} = link) do
    properties =
      from p in Property,
        where:
          p.agency_id == ^link.agency_id and
            p.owner_id == ^link.contact_id and not p.sold,
        select: p.id

    where(
      agency(link.agency_id),
      [r],
      r.owner_id == ^link.contact_id and r.property_id in subquery(properties)
    )
  end

  @doc "Only managers may grant portal access to another agent's repairs."
  def assigned_elsewhere?(s, contact_id, "owner") do
    # Owner statements can include historical expenses after a property sale.
    Repo.exists?(
      from r in agency(s.agency_id),
        where: r.owner_id == ^contact_id and r.agent_id != ^s.actor_id
    )
  end

  def assigned_elsewhere?(s, contact_id, "tenant") do
    link = %{role: "tenant", contact_id: contact_id, agency_id: s.agency_id}
    Repo.exists?(from r in visible(link), where: r.agent_id != ^s.actor_id)
  end

  def owner_access?(s, %{status: "quoted"} = repair) do
    case Portals.access(s, repair.owner_id) do
      %{entries: entries} -> Enum.any?(entries, &(&1.role == "owner" and &1.can_issue))
      _ -> false
    end
  end

  def owner_access?(_, _), do: false

  def portal(token) do
    with {:ok, link} <- Portals.resolve(token) do
      reports =
        Repo.all(
          from r in named(visible(link)), order_by: [desc: r.status == "quoted", desc: r.id]
        )

      options =
        for home <- homes(link) do
          space =
            if home.space_type == "whole" && home.space == "Whole property",
              do: t("Whole property"),
              else: home.space

          {"#{home.name} · #{space}", home.id}
        end

      %{
        role: link.role,
        options: options,
        repairs: Enum.map(with_photos(reports), &project(&1, link.role))
      }
    else
      _ -> nil
    end
  end

  defp project(r, "owner"),
    do:
      Map.take(
        r,
        ~w(id issue property revision status quote contractor work reported_at scheduled_on completed_on invoice_ref invoice_amount cancel_reason photos owner_note)a
      )

  defp project(r, "tenant") do
    r
    |> Map.take(~w(id issue property status reported_at scheduled_on completed_on photos)a)
    |> Map.update!(:photos, &List.delete(&1, "invoice"))
  end

  def file(viewer, raw_id, kind) when kind in ~w(issue completion invoice) do
    with id when is_integer(id) <- Dashboard.id(raw_id),
         {:ok, query} <- access(viewer, kind) do
      Repo.one(
        from f in "repair_photos",
          join: r in subquery(query),
          on: r.id == f.repair_id and r.agency_id == f.agency_id,
          where: f.repair_id == ^id and f.kind == ^kind,
          select: %{content_type: f.content_type, content: f.content}
      )
    else
      _ -> nil
    end
  end

  def file(_, _, _), do: nil

  defp access(%Scope{} = s, _), do: {:ok, scoped(s)}

  defp access(token, kind) when is_binary(token) do
    with {:ok, link} <- Portals.resolve(token),
         true <- link.role == "owner" or kind != "invoice",
         do: {:ok, visible(link)}
  end

  defp access(_, _), do: :error

  defp locked(s, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        fun.()
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  # Recheck the bearer link after waiting on other agency changes.
  defp via_link(token, role, fun) do
    case Portals.resolve(token) do
      {:ok, %{role: ^role} = link} ->
        locked(link, fn ->
          case Portals.resolve(token) do
            {:ok, ^link} -> fun.(link)
            _ -> {:error, @unavailable}
          end
        end)

      _ ->
        {:error, @unavailable}
    end
  end

  def report(s, params, uploads \\ %{}) do
    locked(s, fn ->
      id = Dashboard.id(params["property_id"])

      with ^s <- Scope.fetch(s.agency_id, s.actor_id),
           true <- Enum.any?(Inventory.properties(s), &(&1.id == id)),
           %Property{sold: false} = property <-
             Repo.get_by(Property, agency_id: s.agency_id, id: id) do
        r = %Repair{
          agency_id: s.agency_id,
          property_id: id,
          owner_id: property.owner_id,
          agent_id: s.actor_id
        }

        create(s, r, params, uploads, t_mark("Staff reported repair"))
      else
        _ -> {:error, t_mark("Choose an available property assigned to you.")}
      end
    end)
  end

  def tenant_report(token, params, uploads \\ %{}) do
    via_link(token, "tenant", fn link ->
      id = Dashboard.id(params["tenancy_id"])

      with %{} = home <- Enum.find(homes(link), &(&1.id == id)),
           %Scope{} = s <- Scope.fetch(link.agency_id, home.agent_id) do
        r = %Repair{
          agency_id: link.agency_id,
          property_id: home.property_id,
          owner_id: home.owner_id,
          agent_id: home.agent_id,
          tenancy_id: home.id,
          tenant_id: link.contact_id
        }

        create(s, r, params, uploads, t_mark("Tenant reported repair"))
      else
        _ -> {:error, t_mark("Choose a current tenancy.")}
      end
    end)
  end

  defp create(s, r, params, uploads, action) do
    with {:ok, issue} <-
           text(params["issue"], t_mark("Describe the problem in up to 1000 characters."), 1000),
         {:ok, repair} <- Repo.insert(%{r | issue: issue, reported_at: Clock.now(s)}),
         :ok <- save_image(repair, "issue", uploads[:issue]) do
      record(s, repair, action, String.slice(issue, 0, 160))
    end
  end

  def decide(token, id, revision, decision, note \\ "") do
    via_link(token, "owner", fn link ->
      with key when is_integer(key) <- Dashboard.id(id),
           %Repair{status: "quoted"} = r <- Repo.get(visible(link), key),
           true <- Dashboard.id(revision) == r.revision and decision in ["approve", "decline"],
           true <- is_binary(note) and String.length(note) <= 500,
           %Scope{} = s <- Scope.fetch(link.agency_id, r.agent_id) do
        state = if decision == "approve", do: "approved", else: "declined"

        save(
          s,
          r,
          %{owner_note: String.trim(note), status: state},
          if(state == "approved",
            do: t_mark("Owner approved quote"),
            else: t_mark("Owner declined quote")
          ),
          Enum.join(
            Enum.reject([Money.format(r.quote), r.contractor, String.trim(note)], &(&1 == "")),
            " · "
          )
        )
      else
        _ -> {:error, @unavailable}
      end
    end)
  end

  def change(s, id, revision, command, params, uploads \\ %{}) do
    locked(s, fn ->
      with %Repair{} = r <- get(s, id),
           true <- !closed?(r) and Dashboard.id(revision) == r.revision,
           true <- command in ["cancel", "assign"] or current_owner?(r) do
        transition(s, r, command, params, uploads)
      else
        _ -> {:error, @unavailable}
      end
    end)
  end

  def current_owner?(r) do
    Repo.exists?(
      from p in Property,
        where:
          p.agency_id == ^r.agency_id and p.id == ^r.property_id and p.owner_id == ^r.owner_id and
            not p.sold
    )
  end

  defp transition(s, r, "quote", p, _)
       when r.status in ["new", "declined", "approved", "quoted", "scheduled"] do
    with {:ok, contractor} <-
           text(
             p["contractor"],
             t_mark("Enter the contractor name in up to 120 characters."),
             120
           ),
         {:ok, work} <-
           text(p["work"], t_mark("Describe the work in up to 1000 characters."), 1000),
         {:ok, value} <- amount(p["quote"]) do
      save(
        s,
        r,
        %{
          contractor: contractor,
          work: work,
          quote: value,
          owner_note: nil,
          scheduled_on: nil,
          status: "quoted"
        },
        t_mark("Quote ready for owner"),
        "#{contractor} · #{Money.format(value)} · #{work}"
      )
    end
  end

  defp transition(s, r, "schedule", p, _) when r.status in ["approved", "scheduled"] do
    with date when is_binary(date) <- p["scheduled_on"],
         {:ok, day} <- Date.from_iso8601(date),
         false <- Date.before?(day, Clock.today(s)) do
      save(
        s,
        r,
        %{scheduled_on: day, status: "scheduled"},
        t_mark("Scheduled repair"),
        Date.to_iso8601(day)
      )
    else
      _ -> {:error, t_mark("Choose today or a later date.")}
    end
  end

  defp transition(s, %{status: "scheduled"} = r, "complete", p, uploads) do
    with false <- Date.after?(r.scheduled_on, Clock.today(s)),
         {:ok, reference} <-
           text(
             p["invoice_ref"],
             t_mark("Enter the invoice number in up to 120 characters."),
             120
           ),
         {:ok, cost} <- amount(p["invoice_amount"]),
         true <- cost <= r.quote,
         :ok <- save_image(r, "completion", uploads[:completion]),
         :ok <- save_image(r, "invoice", uploads[:invoice]) do
      save(
        s,
        r,
        %{
          invoice_ref: reference,
          invoice_amount: cost,
          completed_on: Clock.today(s),
          status: "completed"
        },
        t_mark("Completed repair"),
        "#{reference} · #{Money.format(cost)}"
      )
    else
      true ->
        {:error, t_mark("The repair date is still in the future. Update the schedule first.")}

      false ->
        {:error,
         t_mark(
           "This invoice is above the approved quote. Ask the owner to review a revised quote."
         )}

      error ->
        error
    end
  end

  defp transition(s, r, "cancel", p, _) do
    with {:ok, reason} <-
           text(
             p["cancel_reason"],
             t_mark("Give the reason for cancelling in up to 500 characters."),
             500
           ) do
      save(
        s,
        r,
        %{status: "cancelled", cancel_reason: reason},
        t_mark("Cancelled repair"),
        reason
      )
    end
  end

  defp transition(%Scope{role: :manager} = s, r, "assign", p, _) do
    id = Dashboard.id(p["agent_id"])

    if Scope.agent?(s, id) do
      save(s, r, %{agent_id: id}, t_mark("Reassigned repair"), Scope.fetch(s.agency_id, id).name)
    else
      {:error, t_mark("Select an active colleague.")}
    end
  end

  defp transition(_, _, _, _, _), do: {:error, @unavailable}

  defp amount(value) do
    with true <- is_binary(value), {:ok, n} when n > 0 <- Money.parse(value) do
      {:ok, n}
    else
      _ -> {:error, t_mark("Enter a positive RM amount with at most two decimal places.")}
    end
  end

  defp text(value, hint, max) do
    if is_binary(value) and String.length(String.trim(value)) in 1..max,
      do: {:ok, String.trim(value)},
      else: {:error, hint}
  end

  defp save_image(_, _, nil), do: :ok

  defp save_image(r, kind, {temp, type}) do
    with {:ok, extension, data} <- Photos.clean_upload(temp, type) do
      bytes = IO.iodata_to_binary(data)

      if byte_size(bytes) in 1..8_000_000 do
        Repo.insert_all("repair_photos", [
          %{
            repair_id: r.id,
            agency_id: r.agency_id,
            kind: kind,
            content_type: MIME.type(extension),
            content: bytes
          }
        ])

        :ok
      else
        {:error, t_mark("Choose a smaller photo.")}
      end
    end
  end

  defp save(s, r, attrs, action, detail) do
    updates = attrs |> Map.put(:revision, r.revision + 1)
    updated = Repo.update!(Ecto.Changeset.change(r, updates))
    record(s, updated, action, detail)
  end

  defp record(s, r, action, detail) do
    Activity.log(s, "repair", r.id, action, detail)

    if closed?(r) do
      Tasks.resolve(s, "repair:#{r.id}")
    else
      due =
        case r.status do
          "scheduled" -> r.scheduled_on
          "quoted" -> Date.add(Clock.today(s), 2)
          _ -> Clock.today(s)
        end

      property = Repo.get_by!(Property, id: r.property_id, agency_id: s.agency_id)

      {:ok, _} =
        Tasks.put(s, %{
          key: "repair:#{r.id}",
          agent_id: r.agent_id,
          property_id: r.property_id,
          contact_id: r.tenant_id || r.owner_id,
          title: "#{property.name} · #{action(r.status)}",
          detail: String.slice(r.issue, 0, 120),
          path: "/maintenance/#{r.id}",
          due_on: due,
          kind: "repair"
        })
    end

    {:ok, r}
  end

  # These two hooks participate in the caller's agency-locked transaction. The
  # caller transfers corresponding task rows, so don't upsert the task here.
  def transfer(s, old_id, new_id) do
    reassign(s, where(agency(s.agency_id), [r], r.agent_id == ^old_id), new_id)
  end

  def reassign_task(s, %{agency_id: agency, key: "repair:" <> raw_id}, new_id)
      when agency == s.agency_id do
    case Dashboard.id(raw_id) do
      nil -> {:error, :forbidden}
      id -> reassign(s, where(agency(agency), [r], r.id == ^id), new_id)
    end
  end

  def reassign_task(_, _, _), do: {:error, :forbidden}

  defp reassign(s, query, new_id) do
    with true <- Repo.in_transaction?() and Scope.manager?(s),
         ^s <- Scope.fetch(s.agency_id, s.actor_id),
         %Scope{} = colleague <- Scope.fetch(s.agency_id, new_id) do
      {_, ids} =
        Repo.update_all(from(r in query, where: r.status not in ^@closed, select: r.id),
          set: [agent_id: new_id],
          inc: [revision: 1]
        )

      for id <- ids,
          do: Activity.log(s, "repair", id, t_mark("Reassigned repair"), colleague.name)

      :ok
    else
      _ -> {:error, :forbidden}
    end
  end
end
