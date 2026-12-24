defmodule Square.Rentals do
  @moduledoc """
  Rental terms, monthly ledger and collection decisions. All balance changes,
  scheduling and delivery share the same agency transaction lock. A visible
  ledger belongs to its assigned agent and managers. A transferred review
  grants access to that charge only.
  """
  import Ecto.Query, except: [update: 2]
  import Square.I18n, only: [t: 1, t: 2, local_date: 2]
  alias Square.{Activity, Clock, Communications, CRM, Inventory, Money, Repo, Scope, Tasks}
  alias Square.Rentals.{Charge, Ledger, Payment, Policy, Renewal, Tenancy}

  defp locked(s, fun) do
    notify = not Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        fun.()
      end)

    if notify and match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  defp agency(s), do: from(t in Tenancy, where: t.agency_id == ^s.agency_id)

  defp assigned(s) do
    if Scope.manager?(s), do: agency(s), else: where(agency(s), [t], t.agent_id == ^s.actor_id)
  end

  defp with_tenants(nil), do: nil

  defp with_tenants(t) do
    ids =
      Repo.all(
        from r in "tenancy_tenants",
          where: r.tenancy_id == ^t.id and r.agency_id == ^t.agency_id,
          order_by: r.id,
          select: r.contact_id
      )

    %{t | tenant_ids: ids}
  end

  def get(s, id) when is_integer(id), do: Repo.get(assigned(s), id) |> with_tenants()
  def get(_, _), do: nil

  def list(s),
    do: Repo.all(from t in assigned(s), order_by: [t.end_date, t.id]) |> Enum.map(&with_tenants/1)

  defp title(s, t) do
    space = Inventory.space(s, t.space_id)

    if space.space_type == "room",
      do: "#{space.property_name} · #{space.name}",
      else: space.property_name
  end

  defp tenant(s, t), do: CRM.contact(s, hd(t.tenant_ids))
  defp link(t), do: "/rentals/#{t.id}"
  defp task_key(c), do: "charge:#{c.id}"

  def owner_charges(s, owner_id) do
    for tenancy <- list(s),
        tenancy.owner_id == owner_id,
        charge <- Ledger.charges(tenancy),
        do: {tenancy, charge}
  end

  def for_contact(s, id) do
    for t <- list(s), id == t.owner_id or id in t.tenant_ids, do: %{id: t.id, title: title(s, t)}
  end

  def search(s, text) do
    for t <- list(s),
        name = title(s, t),
        party = tenant(s, t).name,
        String.contains?(String.downcase("#{name} #{party} #{t.id}"), String.downcase(text)) do
      %{
        title: name,
        detail: t("%{tenant} · %{amount} per month", tenant: party, amount: Money.format(t.rent)),
        path: link(t)
      }
    end
  end

  def today(s, f) do
    for t <- list(s),
        is_nil(f.agent_id) or f.agent_id == t.agent_id,
        is_nil(f.property_id) or f.property_id == t.property_id,
        c <- Ledger.charges(t),
        kind = Ledger.state(c, f.date),
        kind in [:overdue, :due] do
      detail =
        cond do
          c.promised_on -> t("Promised on %{date}", date: local_date(c.promised_on, "%-d %b %Y"))
          Policy.waiting?(c) -> t("Waiting for review")
          t.paused -> t("Paused · %{reason}", reason: t.pause_reason)
          true -> t("Received %{amount}", amount: Money.format(c.amount - c.balance))
        end

      %{
        kind: kind,
        id: c.id,
        agent_id: t.agent_id,
        property_id: t.property_id,
        title: title(s, t),
        detail: "#{tenant(s, t).name} · #{detail}",
        due: c.due_on,
        path: link(t),
        action: t("Open ledger"),
        amount: c.balance
      }
    end
  end

  def ledger(s, id) do
    if t = get(s, id) do
      charges = Ledger.charges(t)

      %{
        tenancy: t,
        charges: charges,
        totals: Ledger.totals(charges, Clock.today(s)),
        payments: Ledger.payments(t),
        title: title(s, t),
        tenants: Enum.map(t.tenant_ids, &CRM.contact(s, &1)),
        owner: CRM.contact(s, t.owner_id)
      }
    end
  end

  def portfolio(s), do: portfolio(s, list(s))

  def property_portfolio(s, property_id) when is_integer(property_id) do
    terms =
      Repo.all(
        from t in assigned(s),
          where: t.property_id == ^property_id,
          order_by: [desc: t.start_date, desc: t.id]
      )
      |> Enum.map(&with_tenants/1)

    portfolio(s, terms)
  end

  defp portfolio(s, terms) do
    today = Clock.today(s)

    for t <- terms do
      next = successor(t)
      charges = Ledger.charges(t)

      %{
        tenancy: t,
        title: title(s, t),
        tenant: tenant(s, t),
        totals: Ledger.totals(charges, today),
        charge_ids: Enum.map(charges, & &1.id),
        days_left: Date.diff(t.end_date, today),
        window: if(!next && !t.move_out_on, do: Renewal.window(t, today)),
        renewed: !is_nil(next),
        renewal: existing_renewal(t)
      }
    end
  end

  defp existing_renewal(t), do: Repo.get_by(Renewal, agency_id: t.agency_id, tenancy_id: t.id)

  def renewal(s, id) do
    if t = get(s, id) do
      next = successor(t)
      today = Clock.today(s)
      window = if !t.move_out_on and !next, do: Renewal.window(t, today)
      record = existing_renewal(t)

      if window || record do
        start = Date.add(t.end_date, 1)

        %{
          window: window,
          record: record,
          successor_id: if(next && get(s, next), do: next),
          renewed: !is_nil(next),
          expired: Date.before?(start, today),
          start_date: start,
          default_end: Date.add(Date.shift(start, year: 1), -1)
        }
      end
    end
  end

  def interest(s, id, status) when status in ["interested", "declined"] do
    with_renewal(s, id, fn t, current ->
      if current && current.status == status do
        {:ok, current}
      else
        attrs = %{status: status, recorded_at: Clock.now(s)}
        record = current || %Renewal{agency_id: s.agency_id, tenancy_id: t.id}
        saved = record |> Ecto.Changeset.change(attrs) |> Repo.insert_or_update!()
        Activity.log(s, "tenancy", t.id, "Renewal interest", String.capitalize(status))
        {:ok, saved}
      end
    end)
  end

  def interest(_, _, _), do: {:error, :invalid}

  def propose(s, id, %{end_date: finish, rent: rent}) do
    with_renewal(s, id, fn t, current ->
      start = Date.add(t.end_date, 1)
      space = Inventory.space(s, t.space_id)

      cond do
        is_nil(current) or current.status != "interested" ->
          {:error, t("Record the tenant's interest before proposing a term.")}

        not match?(%Date{}, finish) or Date.before?(finish, start) or
            Date.diff(finish, start) > 36525 ->
          {:error,
           t("The new term must end on or after %{date}.", date: local_date(start, "%-d %b %Y"))}

        not is_integer(rent) or rent <= 0 or rent > 99_999_999_999_999 ->
          {:error, t("Enter a positive monthly rent in RM.")}

        is_nil(space) or space.sold or space.owner_id != t.owner_id ->
          {:error,
           t("The property or owner changed. Check the listing before proposing a renewal.")}

        not available?(s, t.space_id, start, finish) ->
          {:error, t("An active tenancy overlaps the proposed dates.")}

        true ->
          saved =
            update(current, %{
              status: "proposed",
              start_date: start,
              end_date: finish,
              rent: rent,
              recorded_at: Clock.now(s)
            })

          Activity.log(
            s,
            "tenancy",
            t.id,
            "Renewal proposed",
            "#{start} to #{finish} · #{Money.format(rent)} per month"
          )

          {:ok, saved}
      end
    end)
  end

  def propose(_, _, _), do: {:error, :invalid}

  defp with_renewal(s, id, fun) do
    locked(s, fn ->
      with %Tenancy{} = t <- get(s, id),
           nil <- t.move_out_on,
           window when is_integer(window) <- Renewal.window(t, Clock.today(s)) do
        case existing_renewal(t) do
          %Renewal{status: "proposed"} -> {:error, "A proposed term already exists."}
          current -> fun.(t, current)
        end
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp successor(t) do
    Repo.one(
      from r in Tenancy,
        where: r.agency_id == ^t.agency_id and r.previous_tenancy_id == ^t.id,
        select: r.id
    )
  end

  def revise_proposal(s, id, expected) do
    locked(s, fn ->
      with %Tenancy{move_out_on: nil} = t <- get(s, id),
           nil <- successor(t),
           window when is_integer(window) <- Renewal.window(t, Clock.today(s)),
           %Renewal{status: "proposed"} = current when current == expected <- existing_renewal(t) do
        saved =
          update(current, %{
            status: "interested",
            start_date: nil,
            end_date: nil,
            rent: nil,
            recorded_at: Clock.now(s)
          })

        Activity.log(
          s,
          "tenancy",
          t.id,
          "Proposal withdrawn",
          "#{current.start_date} to #{current.end_date} · #{Money.format(current.rent)} per month"
        )

        {:ok, saved}
      else
        _ -> {:error, t("This proposal is no longer available to change.")}
      end
    end)
  end

  def activate_renewal(s, id, expected \\ :current) do
    locked(s, fn ->
      with %Tenancy{} = t <- get(s, id),
           %Renewal{status: "proposed"} = proposal <- existing_renewal(t) do
        cond do
          next = successor(t) ->
            case get(s, next) do
              nil -> {:error, :forbidden}
              record -> {:ok, record}
            end

          expected != :current && expected != proposal ->
            {:error, t("The proposal has changed. Review the new terms first.")}

          t.move_out_on || t.status != "active" ->
            {:error, t("The tenants have already left. Start a new tenancy instead.")}

          Date.before?(proposal.start_date, Clock.today(s)) ->
            {:error,
             t("The proposed start date has passed. Review this tenancy before proceeding.")}

          true ->
            terms = %{
              request_id: "renewal:#{t.id}",
              owner_id: t.owner_id,
              tenant_ids: t.tenant_ids,
              agent_id: t.agent_id,
              space_id: t.space_id,
              rent: proposal.rent,
              deposit: t.deposit,
              billing_day: t.billing_day,
              start_date: proposal.start_date,
              end_date: proposal.end_date
            }

            with {:ok, renewed} <- activate_locked(s, terms, t.id),
                 {:ok, ids} <-
                   Inventory.withdraw(s, t.space_id, "rent", renewed.start_date, renewed.end_date),
                 :ok <- CRM.flag_affected(s, ids, 0) do
              Activity.log(
                s,
                "tenancy",
                t.id,
                "Renewed",
                "Deposit carried to term ##{renewed.id}"
              )

              Activity.log(s, "tenancy", renewed.id, "Activated", "Renewal of term ##{t.id}")
              {:ok, renewed}
            else
              {:error, :unavailable} ->
                {:error, t("This space or owner has changed. Check availability.")}

              error ->
                error
            end
        end
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  def handover(s, id, action, params) when is_map(params) do
    locked(s, fn ->
      with %Tenancy{} = t <- get(s, id),
           date when is_binary(date) <- params["date"],
           {:ok, day} <- Date.from_iso8601(date),
           false <- Date.after?(day, Clock.today(s)),
           {:ok, fields, description} <- handover_fields(t, action, day, params) do
        record = update(t, fields)
        Activity.log(s, "tenancy", id, description, Date.to_iso8601(day))
        {:ok, record}
      else
        nil -> {:error, :not_found}
        {:error, reason} when is_binary(reason) -> {:error, reason}
        _ -> {:error, t("Choose today or an earlier date.")}
      end
    end)
  end

  defp handover_fields(%{move_in_on: nil} = t, "arrival", day, _) do
    if Date.before?(day, t.start_date) or Date.after?(day, t.end_date) or !is_nil(successor(t)) do
      {:error, t("The move-in date must fall within the term.")}
    else
      {:ok, %{move_in_on: day}, "Moved in"}
    end
  end

  defp handover_fields(%{move_out_on: nil, move_in_on: %Date{} = start} = t, "departure", day, _) do
    cond do
      successor(t) -> {:error, t("Open the renewed term to record a move-out.")}
      Date.before?(day, start) -> {:error, t("Choose a day on or after move-in.")}
      true -> {:ok, %{move_out_on: day}, "Keys returned"}
    end
  end

  defp handover_fields(%{move_out_on: %Date{} = returned, settled_on: nil} = t, "settle", day, p) do
    with false <- Date.before?(day, returned),
         nil <- successor(t),
         {:ok, %{kept: amount, returned: refund}} <- deposit_split(t, p["deducted"]),
         reason when is_binary(reason) <- p["reason"] || "",
         reason = String.trim(reason),
         true <- String.length(reason) <= 500 and (amount == 0 or reason != "") do
      {:ok, %{settled_on: day, deducted: amount, deposit_reason: reason},
       "Deposit settled · #{Money.format(refund)} returned"}
    else
      _ ->
        {:error,
         t(
           "Check the return date and deduction. Give a reason for any amount kept, up to the deposit."
         )}
    end
  end

  defp handover_fields(_, _, _, _),
    do: {:error, t("This step was already recorded or is out of order.")}

  def returned_deposit(%Tenancy{settled_on: nil}), do: nil
  def returned_deposit(%Tenancy{} = t), do: t.deposit - t.deducted

  def deposit_split(t, value) when is_binary(value) do
    case Money.parse(value) do
      {:ok, kept} when kept <= t.deposit -> {:ok, %{kept: kept, returned: t.deposit - kept}}
      _ -> {:error, :invalid}
    end
  end

  def deposit_split(_, _), do: {:error, :invalid}

  # A full month was billed on the old term. Never bill that month a second time.
  defp first_period(%{previous_tenancy_id: id, start_date: %{day: day} = start})
       when not is_nil(id) and day != 1, do: Date.add(Date.end_of_month(start), 1)

  defp first_period(t), do: Date.beginning_of_month(t.start_date)

  def available?(s, space_id, %Date{} = first, %Date{} = last) do
    spaces = Inventory.conflicting_spaces(s, space_id)

    space_id in spaces and not Date.after?(first, last) and
      not Repo.exists?(
        from t in agency(s),
          where:
            t.status == "active" and t.space_id in ^spaces and t.start_date <= ^last and
              t.end_date >= ^first
      )
  end

  def available?(_, _, _, _), do: false

  def activate(s, p), do: locked(s, fn -> activate_locked(s, p, nil) end)

  defp activate_locked(s, p, previous_id) do
    with :ok <- validate_terms(s, p),
         %{owner_id: owner, property_id: property, sold: false} when owner == p.owner_id <-
           Inventory.space(s, p.space_id),
         true <- available?(s, p.space_id, p.start_date, p.end_date) do
      fields =
        Map.take(p, [
          :request_id,
          :enquiry_id,
          :agent_id,
          :space_id,
          :owner_id,
          :start_date,
          :end_date,
          :rent,
          :deposit,
          :billing_day,
          :tenant_ids
        ])

      save_tenancy(
        s,
        struct!(
          %Tenancy{
            agency_id: s.agency_id,
            property_id: property,
            previous_tenancy_id: previous_id
          },
          fields
        ),
        nil
      )
    else
      {:error, _} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  defp validate_terms(s, p) do
    cond do
      not Scope.allowed?(s, p[:agent_id]) or not Scope.agent?(s, p[:agent_id]) ->
        {:error, :forbidden}

      not is_binary(p[:request_id]) or String.trim(p.request_id) == "" or
          String.length(p.request_id) > 255 ->
        {:error, :invalid}

      not match?(%Date{}, p[:start_date]) or not match?(%Date{}, p[:end_date]) or
        Date.before?(p.end_date, p.start_date) or Date.diff(p.end_date, p.start_date) > 36525 ->
        {:error, t("Check the tenancy dates and term.")}

      not is_integer(p[:rent]) or p.rent <= 0 or p.rent > 99_999_999_999_999 or
        not is_integer(p[:deposit]) or p.deposit < 0 or p.deposit > 99_999_999_999_999 or
          p[:billing_day] not in 1..31 ->
        {:error, t("Enter positive rent, a non-negative deposit and a billing day from 1 to 31.")}

      not is_list(p[:tenant_ids]) or p.tenant_ids == [] or Enum.uniq(p.tenant_ids) != p.tenant_ids or
          not Enum.all?(p.tenant_ids, &(is_integer(&1) and CRM.contact(s, &1) != nil)) ->
        {:error, t("Choose distinct tenants from this agency.")}

      not is_integer(p[:space_id]) or not is_integer(p[:owner_id]) ->
        {:error, :invalid}

      not valid_enquiry?(s, p) ->
        {:error, :forbidden}

      true ->
        :ok
    end
  end

  defp valid_enquiry?(s, p) do
    case p[:enquiry_id] && CRM.enquiry(s, p.enquiry_id) do
      %{status: "won", transaction: "rent"} = e ->
        e.contact_id in p.tenant_ids and e.agent_id == p.agent_id and e.space_id == p.space_id

      _ ->
        is_nil(p[:enquiry_id])
    end
  end

  def seed!(s) do
    {:ok, t} =
      save_tenancy(
        s,
        %Tenancy{
          id: 601,
          agency_id: s.agency_id,
          property_id: 204,
          space_id: 306,
          owner_id: 101,
          tenant_ids: [104],
          agent_id: 2,
          start_date: ~D[2027-05-01],
          end_date: ~D[2028-04-30],
          rent: 180_000,
          deposit: 360_000,
          billing_day: 1,
          request_id: "demo-tenancy"
        },
        701
      )

    t
  end

  defp save_tenancy(s, t, charge_id) do
    changeset =
      Ecto.Changeset.change(t)
      |> Ecto.Changeset.unique_constraint([:agency_id, :enquiry_id])
      |> Ecto.Changeset.unique_constraint([:agency_id, :request_id])

    with {:ok, saved} <- Repo.insert(changeset) do
      Repo.insert_all(
        "tenancy_tenants",
        Enum.map(
          saved.tenant_ids,
          &%{agency_id: s.agency_id, tenancy_id: saved.id, contact_id: &1}
        )
      )

      period = first_period(saved)

      unless Date.after?(period, saved.end_date) do
        issue(s, saved, period, charge_id, policy(s), Clock.today(s))
      end

      {:ok, saved}
    else
      {:error, _} -> {:error, t("This activation was already recorded.")}
    end
  end

  defp issue(s, t, month, id, p, today) do
    charge =
      Repo.insert!(%Charge{
        id: id,
        agency_id: s.agency_id,
        tenancy_id: t.id,
        period: month,
        due_on: Ledger.due_date(t, month),
        amount: t.rent,
        balance: t.rent
      })

    schedule(s, t, charge, p, today)

    Activity.log(
      s,
      "charge",
      charge.id,
      "Rent billed",
      "#{Money.format(t.rent)} due #{charge.due_on}"
    )

    charge
  end

  defp pending_months(t, charges, p, today) do
    billed = MapSet.new(charges, & &1.period)

    first_period(t)
    |> Stream.iterate(&(Date.end_of_month(&1) |> Date.add(1)))
    |> Stream.take_while(
      &(not Date.after?(&1, t.end_date) and Date.diff(Ledger.due_date(t, &1), today) <= p.lead)
    )
    |> Enum.reject(&MapSet.member?(billed, &1))
  end

  def pay(s, id, params) do
    locked(s, fn ->
      with %Tenancy{} = t <- get(s, id),
           before <- Ledger.charges(t),
           {:ok, payment} <- Ledger.post(s, t, params, before) do
        reconcile(s, t, before)
        {:ok, payment}
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def reverse(s, id, reason) do
    locked(s, fn ->
      with %Payment{} = payment <- Repo.get_by(Payment, id: id, agency_id: s.agency_id),
           %Tenancy{} = t <- get(s, payment.tenancy_id),
           before <- Ledger.charges(t),
           {:ok, reversal} <- Ledger.reverse(s, t, id, reason) do
        reconcile(s, t, before)
        {:ok, reversal}
      else
        nil -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp reconcile(s, t, before) do
    today = Clock.today(s)

    for {old, c} <- Enum.zip(before, Ledger.charges(t)), old.balance != c.balance do
      cond do
        c.balance == 0 ->
          :ok = Communications.cancel(s, "charge", c.id, "Rent settled")
          Tasks.resolve(s, task_key(c))
          Activity.log(s, "charge", c.id, "settled", "#{Money.format(c.amount)} paid in full")

        old.balance == 0 ->
          c =
            update(c, %{
              revision: c.revision + 1,
              promised_on: nil,
              escalated_on: nil,
              reviewed_on: nil
            })

          schedule(s, t, c, policy(s), today)
          escalate(s, t, c, policy(s), today)
          Activity.log(s, "charge", c.id, "Reopened", "Payment reversal")

        Policy.waiting?(c) ->
          Tasks.update_detail(s, task_key(c), task_detail(s, t, c))

        true ->
          :ok
      end
    end
  end

  defp update(record, changes), do: record |> Ecto.Changeset.change(changes) |> Repo.update!()

  def policy(s),
    do: Repo.get_by(Policy, agency_id: s.agency_id) || %Policy{agency_id: s.agency_id}

  def configure(s, params) do
    if Scope.manager?(s) do
      locked(s, fn ->
        with {:ok, p} <- policy(s) |> Policy.change(params) |> Repo.insert_or_update() do
          today = Clock.today(s)

          for t <- list(s), c <- Ledger.charges(t), c.balance > 0, not Policy.waiting?(c) do
            schedule(s, t, c, p, today)
          end

          Activity.log(
            s,
            "agency",
            s.agency_id,
            "Changed rent reminders",
            "#{p.lead} days before, due date, #{p.late} days late, repeat every #{p.interval} days, escalate at #{p.escalate}"
          )

          {:ok, p}
        end
      end)
    else
      {:error, :forbidden}
    end
  end

  def pause(s, id, paused, reason) when is_boolean(paused) do
    locked(s, fn ->
      cond do
        not Scope.manager?(s) ->
          {:error, :forbidden}

        not is_binary(reason) or String.trim(reason) == "" ->
          {:error, t("Record a reason for this change.")}

        true ->
          case get(s, id) do
            nil ->
              {:error, :not_found}

            t ->
              t = update(t, %{paused: paused, pause_reason: String.trim(reason)})

              Activity.log(
                s,
                "tenancy",
                id,
                if(paused, do: "Paused reminders", else: "Resumed reminders"),
                t.pause_reason
              )

              {:ok, t}
          end
      end
    end)
  end

  defp message_key(c, date), do: "rent:#{c.id}:#{c.revision}:#{date}"

  defp schedule(s, t, c, p, today) do
    for date <- Policy.steps(c, p, today) do
      params = %{
        source_type: "charge",
        source_id: c.id,
        recipient_id: hd(t.tenant_ids),
        purpose: "rent",
        channel: "whatsapp",
        due_at: Clock.utc(date, ~T[09:00:00]),
        key: message_key(c, date),
        agent_id: t.agent_id
      }

      case Communications.schedule(s, params) do
        {:ok, _} -> :ok
        {:error, reason} -> Repo.rollback(reason)
      end
    end
  end

  def delivery(s, m) do
    with %{tenancy_id: id} <- Repo.get_by(Charge, id: m.source_id, agency_id: s.agency_id),
         %Tenancy{} = t <- get(s, id),
         true <- m.recipient_id == hd(t.tenant_ids) and m.agent_id == t.agent_id,
         %Charge{} = c <- Enum.find(Ledger.charges(t), &(&1.id == m.source_id)) do
      decide(s, t, c, m, policy(s), Clock.today(s))
    else
      _ -> {:skip, "Tenancy or recipient changed"}
    end
  end

  defp decide(s, t, c, m, p, today) do
    date = Clock.local(m.due_at) |> NaiveDateTime.to_date()
    steps = Policy.steps(c, p, today)

    cond do
      c.balance == 0 ->
        {:skip, "Rent settled"}

      t.status != "active" ->
        {:skip, "Tenancy inactive"}

      t.paused ->
        {:skip, "Reminders paused · #{t.pause_reason}"}

      message_key(c, date) != m.key or date not in steps ->
        {:skip, "Reminder sequence changed"}

      Policy.waiting?(c) or Policy.escalate?(c, p, today) ->
        {:skip, "Superseded by human review"}

      Date.before?(date, today) and Policy.latest(steps, today) != date ->
        {:skip, "Superseded by a later step"}

      true ->
        {:ok, notice(s, t, c)}
    end
  end

  defp notice(s, t, c) do
    "Hi #{tenant(s, t).name}, the remaining rent for #{title(s, t)} is #{Money.format(c.balance)}, due #{Calendar.strftime(c.due_on, "%d %B %Y")}. Please let us know if you have already paid."
  end

  def run(s) do
    if Scope.manager?(s) do
      locked(s, fn ->
        p = policy(s)
        today = Clock.today(s)

        result =
          for t <- list(s), t.status == "active", reduce: %{charges: 0, escalations: 0} do
            counts ->
              current = Ledger.charges(t)

              issued =
                for month <- pending_months(t, current, p, today),
                    do: issue(s, t, month, nil, p, today)

              escalations =
                for c <- current ++ issued, c.balance > 0, reduce: 0 do
                  n ->
                    if c.reviewed_on, do: schedule(s, t, c, p, today)
                    n + escalate(s, t, c, p, today)
                end

              %{
                charges: counts.charges + length(issued),
                escalations: counts.escalations + escalations
              }
          end

        {:ok, result}
      end)
    else
      {:error, :forbidden}
    end
  end

  defp escalate(s, t, c, p, today) do
    if not t.paused and Policy.escalate?(c, p, today) do
      c = update(c, %{escalated_on: today})

      {:ok, _} =
        Tasks.put(s, %{
          key: task_key(c),
          kind: "collection",
          agent_id: t.agent_id,
          property_id: t.property_id,
          contact_id: hd(t.tenant_ids),
          title: "Review rent · #{title(s, t)}",
          detail: task_detail(s, t, c),
          path: "#{link(t)}#review-#{c.id}",
          due_on: today
        })

      Activity.log(s, "charge", c.id, "Escalated", task_detail(s, t, c))
      1
    else
      0
    end
  end

  defp task_detail(s, t, c) do
    next =
      if c.promised_on,
        do: "Check promise for #{c.promised_on}",
        else: "Call to agree a payment date"

    "#{tenant(s, t).name} · #{Money.format(c.balance)} due #{c.due_on} · #{next}"
  end

  def preview(s) do
    p = policy(s)
    today = Clock.today(s)

    Enum.flat_map(list(s), fn t ->
      charges = Ledger.charges(t)

      billing =
        for month <- pending_months(t, charges, p, today),
            do: %{
              title: title(s, t),
              detail:
                t("Bill %{amount} for %{period}",
                  amount: Money.format(t.rent),
                  period: local_date(month, "%B %Y")
                ),
              path: link(t)
            }

      reviews =
        for c <- charges,
            c.balance > 0,
            not t.paused,
            Policy.escalate?(c, p, today),
            do: %{
              title: title(s, t),
              detail:
                t("Assign a human review · %{amount} overdue", amount: Money.format(c.balance)),
              path: link(t)
            }

      billing ++ reviews
    end)
  end

  def history(s, t, charges) do
    ids = MapSet.new(charges, & &1.id)

    Communications.for_contact(s, hd(t.tenant_ids))
    |> Enum.filter(&(&1.source_type == "charge" and MapSet.member?(ids, &1.source_id)))
    |> Enum.sort_by(& &1.due_at, {:desc, DateTime})
  end

  def reviews(s, id) do
    tasks =
      Tasks.open(s)
      |> Enum.filter(
        &(&1.kind == "collection" and String.starts_with?(&1.path, "/rentals/#{id}#"))
      )

    if tasks == [] do
      []
    else
      t = Repo.get(agency(s), id) |> with_tenants()

      for c <- Ledger.charges(t),
          c.balance > 0 and Policy.waiting?(c),
          task = Enum.find(tasks, &(&1.key == task_key(c))) do
        %{
          charge: c,
          task: task,
          title: title(s, t),
          tenant: tenant(s, t),
          history: Communications.charge_history(s, c.id)
        }
      end
    end
  end

  def promise(s, id, date), do: review(s, id, {:promise, date})
  def resume_charge(s, id, reason), do: review(s, id, {:resume, reason})

  defp review(s, id, action) do
    locked(s, fn ->
      with %{tenancy_id: tid} <- Repo.get_by(Charge, id: id, agency_id: s.agency_id),
           %{task: task, charge: c} <- Enum.find(reviews(s, tid), &(&1.charge.id == id)) do
        t = Repo.get(agency(s), tid) |> with_tenants()
        handle_review(s, t, c, task, action)
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp handle_review(s, t, c, task, {:promise, date}) do
    if match?(%Date{}, date) and not Date.before?(date, Clock.today(s)) and date.year < 9999 do
      c = update(c, %{promised_on: date})
      attrs = Map.take(task, [:key, :kind, :agent_id, :property_id, :contact_id, :title, :path])

      {:ok, _} =
        Tasks.put(s, Map.merge(attrs, %{due_on: Date.add(date, 1), detail: task_detail(s, t, c)}))

      Activity.log(s, "charge", c.id, "Payment promised", "Review after #{date}")
      {:ok, c}
    else
      {:error, t("Choose today or a future payment date.")}
    end
  end

  defp handle_review(s, _t, c, _task, {:resume, reason}) do
    if is_binary(reason) and String.trim(reason) != "" do
      c = update(c, %{reviewed_on: Clock.today(s), promised_on: nil})
      Tasks.resolve(s, task_key(c))
      Activity.log(s, "charge", c.id, "Review complete", reason)
      {:ok, c}
    else
      {:error, t("Explain why reminders should resume.")}
    end
  end
end
