defmodule Square.Commissions do
  @moduledoc """
  One active commission agreement per won enquiry. The payee is captured at
  approval, so handing off the underlying property cannot move anyone's earnings.
  Entries are manual records. A reversal appends a linked negative entry.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1, t: 2]
  alias Square.{Activity, Clock, CRM, Money, Rentals, Repo, Scope}
  alias Square.Commissions.{Agreement, Entry}

  defp missing, do: t("This commission is unavailable. Check the enquiry and try again.")

  def list(s) do
    if authorized?(s) do
      enquiries = CRM.enquiries(s) |> Enum.filter(&(&1.status == "won"))

      agreements =
        Repo.all(
          from a in active(s),
            where: a.enquiry_id in ^Enum.map(enquiries, & &1.id),
            preload: [:entries]
        )

      by_deal = Map.new(agreements, &{&1.enquiry_id, &1})
      names = Scope.names(s)

      for e <- enquiries,
          deal = summary(s, e, by_deal[e.id], names),
          deal do
        Map.take(deal, [:id, :name, :agent, :title, :transaction, :phase, :due, :paid])
      end
    else
      []
    end
  end

  def get(s, id) do
    with true <- authorized?(s),
         %{status: "won"} = e <- CRM.enquiry(s, id),
         agreement = Repo.get_by(active(s), enquiry_id: e.id) |> Repo.preload(:entries),
         %{} = deal <- summary(s, e, agreement, Scope.names(s)) do
      history = if Scope.manager?(s), do: Activity.list(s, "commission", e.id), else: []

      Map.merge(deal, %{
        basis: if(agreement, do: agreement.basis, else: basis(s, e)),
        history: history
      })
    else
      _ -> nil
    end
  end

  defp authorized?(s), do: Scope.fetch(s.agency_id, s.actor_id) == s

  defp active(s),
    do: from(a in Agreement, where: a.agency_id == ^s.agency_id and is_nil(a.voided_at))

  defp basis(_, %{transaction: "sale"} = e), do: e.agreed_value

  defp basis(s, e) do
    with %{rent: rent} <- Rentals.get(s, e.tenancy_id), do: rent
  end

  defp summary(s, e, a, names) do
    agent_id = if a, do: a.agent_id, else: e.agent_id

    if Scope.allowed?(s, agent_id) do
      manager = Scope.manager?(s)
      lines = if a, do: lines(a, names[agent_id]), else: []
      lines = if manager, do: lines, else: Enum.filter(lines, &(&1.recipient == "agent"))
      due = Enum.sum_by(lines, & &1.due)

      phase =
        cond do
          a && due > 0 -> :due
          a -> :settled
          e.transaction == "rent" and is_nil(e.tenancy_id) -> :tenancy
          true -> :unset
        end

      %{
        id: e.id,
        name: e.contact.name,
        agent: names[agent_id],
        agent_id: agent_id,
        title: e.listing_title,
        transaction: e.transaction,
        phase: phase,
        due: due,
        paid: Enum.sum_by(lines, & &1.paid),
        lines: lines,
        entries: if(a, do: entries(a, manager), else: []),
        agreement: if(manager && a, do: %{a | entries: []}),
        retained: if(manager && a, do: Agreement.split(a).agency)
      }
    end
  end

  defp entries(a, manager) do
    reversed = MapSet.new(a.entries, & &1.reversal_id)

    for entry <- a.entries, manager or entry.recipient == "agent" do
      row =
        Map.take(entry, [
          :id,
          :recipient,
          :amount,
          :paid_on,
          :reference,
          :recorded_at,
          :actor_id,
          :reversal_id
        ])

      Map.merge(row, %{reversed: entry.id in reversed, reason: if(manager, do: entry.reason)})
    end
  end

  defp lines(a, agent) do
    split = Agreement.split(a)

    parties = [
      {"agent", agent, split.agent},
      {"broker", a.broker, split.broker},
      {"referrer", a.referrer, split.referrer}
    ]

    for {recipient, name, amount} <- parties, amount > 0 do
      paid = a.entries |> Enum.filter(&(&1.recipient == recipient)) |> Enum.sum_by(& &1.amount)
      %{recipient: recipient, name: name, amount: amount, paid: paid, due: amount - paid}
    end
  end

  defp manage(s, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

        if Scope.manager?(s) and authorized?(s),
          do: fun.(),
          else: {:error, t("Only managers can change commissions.")}
      end)

    if match?({:ok, _}, result) and !Repo.in_transaction?(), do: Activity.notify(s)
    result
  end

  def approve(s, enquiry_id, params, expected) do
    manage(s, fn ->
      case get(s, enquiry_id) do
        %{phase: :unset} = deal ->
          with true <- {deal.basis, deal.agent_id} == expected,
               {:ok, terms} <- Agreement.build(deal, params) do
            saved = Repo.insert!(%{terms | agency_id: s.agency_id, created_at: Clock.now(s)})

            detail =
              Enum.map_join(lines(%{saved | entries: []}, deal.agent), " · ", fn line ->
                "#{line.name} #{Money.format(line.amount)}"
              end)

            Activity.log(
              s,
              "commission",
              deal.id,
              "Approved #{Money.format(saved.gross)} commission",
              detail
            )

            {:ok, saved}
          else
            false -> {:error, t("The deal changed. Refresh to review the new terms.")}
            error -> error
          end

        %{phase: :tenancy} ->
          {:error, t("Activate the tenancy before setting commission.")}

        nil ->
          {:error, missing()}

        _ ->
          {:error, t("Commission already set. Refresh to see the payouts.")}
      end
    end)
  end

  def record_payout(s, agreement_id, recipient, attrs, key) do
    manage(s, fn ->
      with %Agreement{} = a <- agreement(s, agreement_id),
           %{due: due} = line <-
             Enum.find(lines(a, Scope.names(s)[a.agent_id]), &(&1.recipient == recipient)),
           {:ok, request_id} <- Ecto.UUID.cast(key),
           {:ok, amount} <- positive(attrs["amount"]),
           {:ok, paid_on} <- payment_date(s, attrs["paid_on"]),
           {:ok, reference} <- required(attrs["reference"], "payment reference") do
        live_entries = Enum.reject(entries(a, true), &(&1.reversed or &1.amount < 0))

        cond do
          Repo.exists?(
            from p in Entry, where: p.agency_id == ^s.agency_id and p.request_id == ^request_id
          ) ->
            {:error, t("This payment was already recorded.")}

          Enum.any?(
            live_entries,
            &(&1.recipient == recipient and
                  String.downcase(&1.reference) == String.downcase(reference))
          ) ->
            {:error, t("This reference already exists for the recipient. Check payment history.")}

          amount > due ->
            {:error,
             t("Only %{amount} remains due for this recipient.", amount: Money.format(due))}

          true ->
            entry = %Entry{
              agency_id: s.agency_id,
              actor_id: s.actor_id,
              commission_id: a.id,
              recipient: recipient,
              amount: amount,
              paid_on: paid_on,
              reference: reference,
              request_id: request_id,
              recorded_at: Clock.now(s)
            }

            saved = Repo.insert!(entry)

            Activity.log(
              s,
              "commission",
              a.enquiry_id,
              "Recorded #{Money.format(amount)} for #{line.name}",
              reference
            )

            {:ok, saved}
        end
      else
        {:error, _} = err -> err
        _ -> {:error, missing()}
      end
    end)
  end

  def reverse(s, agreement_id, entry_id, reason) do
    manage(s, fn ->
      with %Agreement{} = a <- agreement(s, agreement_id),
           %{amount: amount} = orig when amount > 0 <- Enum.find(a.entries, &(&1.id == entry_id)),
           false <- Enum.any?(a.entries, &(&1.reversal_id == orig.id)),
           {:ok, reason} <- required(reason, "reason") do
        reversal =
          Repo.insert!(%Entry{
            agency_id: s.agency_id,
            actor_id: s.actor_id,
            commission_id: a.id,
            recipient: orig.recipient,
            amount: -amount,
            paid_on: Clock.today(s),
            reference: orig.reference,
            recorded_at: Clock.now(s),
            request_id: Ecto.UUID.generate(),
            reversal_id: orig.id,
            reason: reason
          })

        Activity.log(
          s,
          "commission",
          a.enquiry_id,
          "Reversed #{Money.format(amount)} · #{orig.reference}",
          reason
        )

        {:ok, reversal}
      else
        true -> {:error, t("That payment was already reversed.")}
        {:error, _} = err -> err
        _ -> {:error, missing()}
      end
    end)
  end

  def void(s, agreement_id, reason) do
    manage(s, fn ->
      with %Agreement{} = a <- agreement(s, agreement_id),
           {:ok, reason} <- required(reason, "reason"),
           0 <- Enum.sum_by(a.entries, & &1.amount) do
        saved =
          Repo.update!(Ecto.Changeset.change(a, voided_at: Clock.now(s), void_reason: reason))

        Activity.log(
          s,
          "commission",
          a.enquiry_id,
          "Voided #{Money.format(a.gross)} commission",
          reason
        )

        {:ok, saved}
      else
        n when is_integer(n) -> {:error, t("Reverse the payments before replacing this split.")}
        {:error, _} = err -> err
        _ -> {:error, missing()}
      end
    end)
  end

  defp agreement(s, id) when is_integer(id), do: Repo.get(active(s), id) |> Repo.preload(:entries)
  defp agreement(_, _), do: nil

  defp positive(value) do
    case is_binary(value) && Money.parse(value) do
      {:ok, n} when n > 0 -> {:ok, n}
      _ -> {:error, t("Enter a positive payment with up to two decimal places.")}
    end
  end

  defp payment_date(s, value) do
    with true <- is_binary(value),
         {:ok, date} <- Date.from_iso8601(value),
         false <- Date.after?(date, Clock.today(s)) do
      {:ok, date}
    else
      _ -> {:error, t("Choose today or an earlier payment date.")}
    end
  end

  defp required(value, label) do
    value = if is_binary(value), do: String.trim(value), else: ""

    if String.length(value) in 1..140,
      do: {:ok, value},
      else:
        {:error,
         if(label == "payment reference",
           do: t("Enter a payment reference up to 140 characters."),
           else: t("Enter a reason up to 140 characters.")
         )}
  end
end
