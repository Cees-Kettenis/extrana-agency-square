defmodule Square.Portals do
  @moduledoc """
  A seven-day bearer link for one person and role. Staff can replace or revoke
  a link. Only its digest persists, and a contact role change can end access.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1]
  alias Square.{Activity, Clock, CRM, Maintenance, Rentals, Repo, Scope}
  alias Square.CRM.Contact
  alias Square.Inventory.{Property, Space}
  alias Square.Portals.Grant
  alias Square.Rentals.{Tenancy, Ledger}

  @roles ~w(owner tenant)

  defp agency, do: Application.fetch_env!(:square, :public_agency_id)
  defp digest(token), do: :crypto.hash(:sha256, token)

  def access(s, id) do
    with true <- s.agency_id == agency(),
         %Scope{} = active <- Scope.fetch(s.agency_id, s.actor_id),
         %Contact{} = c <- CRM.assigned_contact(active, id),
         true <- Scope.allowed?(active, c.agent_id) do
      entries =
        for role <- @roles, role in c.roles do
          grant =
            Repo.one(
              from g in grants(active, c.id, role), where: g.expires_at > ^Clock.now(active)
            )

          %{
            role: role,
            expires: grant && grant.expires_at,
            active: grant && valid_issuer?(grant, c.agent_id),
            can_issue: allowed?(active, c.id, role)
          }
        end

      if entries != [], do: %{name: c.name, id: c.id, entries: entries}
    else
      _ -> nil
    end
  end

  # A portal spans the person's entire portfolio. Only a manager can grant a
  # link covering records assigned to more than one agent.
  defp allowed?(%{role: :manager}, _, _), do: true

  defp allowed?(s, id, role) do
    assigned_elsewhere =
      Repo.exists?(from t in terms(s.agency_id, id, role), where: t.agent_id != ^s.actor_id)

    !assigned_elsewhere and !Maintenance.assigned_elsewhere?(s, id, role) and
      (role != "owner" or
         !Repo.exists?(
           from p in Property,
             where:
               p.agency_id == ^s.agency_id and p.owner_id == ^id and p.agent_id != ^s.actor_id
         ))
  end

  defp grants(s, id, role) do
    from g in Grant,
      where: g.agency_id == ^s.agency_id and g.contact_id == ^id and g.role == ^role
  end

  def issue(s, contact_id, role) do
    change(s, contact_id, role, fn id, entry ->
      if entry.can_issue do
        token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
        expires_at = DateTime.add(Clock.now(s), 7, :day)

        Repo.delete_all(grants(s, id, role))

        Repo.insert!(%Grant{
          agency_id: s.agency_id,
          contact_id: id,
          issued_by: s.actor_id,
          role: role,
          digest: digest(token),
          expires_at: expires_at
        })

        Activity.log(s, "contact", id, "Created #{role} portal link", "Access for 7 days")
        {:ok, token}
      else
        {:error, :forbidden}
      end
    end)
  end

  def revoke(s, contact_id, role) do
    change(s, contact_id, role, fn id, _ ->
      case Repo.delete_all(grants(s, id, role)) do
        {1, _} ->
          Activity.log(s, "contact", id, "Revoked #{role} portal link")
          {:ok, :revoked}

        _ ->
          {:error, :unavailable}
      end
    end)
  end

  defp change(s, contact_id, role, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

        with %{id: id, entries: entries} <- access(s, contact_id),
             %{} = entry <- Enum.find(entries, &(&1.role == role)) do
          fun.(id, entry)
        else
          _ -> {:error, :forbidden}
        end
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  def resolve(token) do
    case lookup(token) do
      nil -> {:error, :unavailable}
      grant -> {:ok, Map.take(grant, [:agency_id, :contact_id, :role])}
    end
  end

  defp lookup(token) when is_binary(token) and byte_size(token) == 43 do
    agency_id = agency()
    now = Clock.now(%{agency_id: agency_id})

    grant =
      Repo.one(
        from g in Grant,
          join: c in Contact,
          on: c.agency_id == g.agency_id and c.id == g.contact_id,
          where:
            g.agency_id == ^agency_id and g.digest == ^digest(token) and g.expires_at > ^now and
              not c.pending_review and g.role in c.roles,
          select: {g, c.name, c.agent_id}
      )

    with {g, name, agent_id} <- grant, true <- valid_issuer?(g, agent_id) do
      g |> Map.take([:agency_id, :contact_id, :role, :expires_at]) |> Map.put(:name, name)
    else
      _ -> nil
    end
  end

  defp lookup(_), do: nil

  # The issuer also knows this URL, so it must never reveal records the
  # issuer can no longer access after a handover or account suspension.
  defp valid_issuer?(grant, agent_id) do
    case Scope.fetch(grant.agency_id, grant.issued_by) do
      nil -> false
      s -> Scope.allowed?(s, agent_id) and allowed?(s, grant.contact_id, grant.role)
    end
  end

  defp terms(agency_id, contact_id, "owner") do
    from t in Tenancy, where: t.agency_id == ^agency_id and t.owner_id == ^contact_id
  end

  defp terms(agency_id, contact_id, "tenant") do
    from t in Tenancy,
      join: member in "tenancy_tenants",
      on: member.agency_id == t.agency_id and member.tenancy_id == t.id,
      where: t.agency_id == ^agency_id and member.contact_id == ^contact_id
  end

  @doc "Only the statement inputs for the link holder. No payment references or staff notes."
  def owner_charges(token) do
    with %{role: "owner"} = grant <- lookup(token) do
      charges =
        for tenancy <- Repo.all(terms(grant.agency_id, grant.contact_id, grant.role)),
            charge <- Ledger.charges(tenancy),
            do:
              {Map.take(tenancy, [:space_id]),
               Map.take(charge, [:id, :period, :amount, :balance, :due_on])}

      {:ok, %{name: grant.name, id: grant.contact_id, agency_id: grant.agency_id}, charges}
    else
      _ -> {:error, :unavailable}
    end
  end

  def page(token) do
    case lookup(token) do
      nil ->
        {:error, :unavailable}

      grant ->
        today = Clock.today(grant)

        leases =
          Repo.all(
            from t in terms(grant.agency_id, grant.contact_id, grant.role),
              join: p in Property,
              on: p.agency_id == t.agency_id and p.id == t.property_id,
              join: sp in Space,
              on: sp.agency_id == t.agency_id and sp.id == t.space_id and sp.property_id == p.id,
              order_by: [desc: t.end_date, desc: t.id],
              select: {t, p.name, sp.space_type, sp.name}
          )

        rows =
          case grant.role do
            "owner" -> properties(grant, leases, today)
            "tenant" -> Enum.map(leases, &tenant_ledger(&1, today))
          end

        {:ok, Map.merge(grant, %{today: today, rows: rows})}
    end
  end

  defp properties(grant, leases, today) do
    owned =
      Repo.all(
        from p in Property,
          where: p.agency_id == ^grant.agency_id and p.owner_id == ^grant.contact_id,
          order_by: [p.sold, p.name, p.id],
          select: %{id: p.id, name: p.name, area: p.area, sold: p.sold}
      )

    by_property = Enum.group_by(leases, fn {t, _, _, _} -> t.property_id end)

    for p <- owned do
      terms =
        for {t, _, type, space} <- Map.get(by_property, p.id, []),
            t.status == "active" and not Date.before?(t.end_date, today) and is_nil(t.move_out_on) do
          %{
            space: Square.Inventory.space_name(%{space_type: type, name: space}),
            start: t.start_date,
            finish: t.end_date,
            rent: t.rent,
            upcoming: Date.after?(t.start_date, today)
          }
        end

      status =
        cond do
          p.sold -> t("Sold")
          Enum.any?(terms, &(!&1.upcoming)) -> t("Occupied")
          terms != [] -> t("Upcoming tenancy")
          true -> t("Vacant")
        end

      Map.merge(p, %{terms: terms, status: status})
    end
  end

  defp tenant_ledger({t, name, type, space}, today) do
    charges = Ledger.charges(t)
    totals = Ledger.totals(charges, today)
    payments = Ledger.payments(t)

    %{
      id: t.id,
      label: if(type == "room", do: "#{name} · #{space}", else: name),
      start: t.start_date,
      finish: t.end_date,
      rent: t.rent,
      billing_day: t.billing_day,
      deposit: t.deposit,
      returned: Rentals.returned_deposit(t),
      settled_on: t.settled_on,
      moved_out: t.move_out_on,
      totals: totals,
      charges:
        for(
          c <- Enum.reverse(charges),
          do:
            Map.put(
              Map.take(c, [:period, :due_on, :amount, :balance]),
              :state,
              Ledger.state(c, today)
            )
        ),
      payments:
        for(p <- payments, do: Map.take(p, [:amount, :method, :date, :reversed, :reversal_of]))
    }
  end
end
