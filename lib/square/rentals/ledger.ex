defmodule Square.Rentals.Ledger do
  @moduledoc """
  Calendar-month rent, in sen. A payment never changes a charge. Its allocations
  and any later reversing allocations determine the outstanding amount.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1, t: 2]
  alias Square.{Activity, Clock, Money, Repo}
  alias Square.Rentals.{Charge, Payment}

  def due_date(t, month) do
    day = min(t.billing_day, Date.days_in_month(month))

    Date.new!(month.year, month.month, day)
    |> then(&Enum.max([&1, t.start_date], Date))
    |> then(&Enum.min([&1, t.end_date], Date))
  end

  def charges(t) do
    Repo.all(
      from c in Charge,
        left_join: a in "allocations",
        on: a.charge_id == c.id and a.agency_id == c.agency_id,
        where: c.agency_id == ^t.agency_id and c.tenancy_id == ^t.id,
        group_by: c.id,
        order_by: [c.due_on, c.id],
        select_merge: %{
          balance: type(fragment("? - COALESCE(sum(?),0)::bigint", c.amount, a.amount), :integer)
        }
    )
  end

  def state(%{balance: 0}, _), do: :settled

  def state(c, day),
    do: Map.fetch!(%{lt: :overdue, eq: :due, gt: :future}, Date.compare(c.due_on, day))

  def totals(charges, day) do
    Enum.reduce(charges, %{overdue: 0, due: 0, future: 0, settled: 0}, fn c, totals ->
      totals
      |> Map.update!(state(c, day), &(&1 + c.balance))
      |> Map.update!(:settled, &(&1 + c.amount - c.balance))
    end)
  end

  def due_now(%{overdue: overdue, due: due}), do: overdue + due

  def payments(t) do
    entries =
      Repo.all(
        from p in Payment,
          where: p.agency_id == ^t.agency_id and p.tenancy_id == ^t.id,
          order_by: [desc: p.id]
      )

    reversed = MapSet.new(entries, & &1.reversal_of)

    allocations =
      Repo.all(
        from a in "allocations",
          join: c in Charge,
          on: a.charge_id == c.id and a.agency_id == c.agency_id,
          where: c.tenancy_id == ^t.id and c.agency_id == ^t.agency_id,
          order_by: c.period,
          select: %{payment_id: a.payment_id, charge_id: c.id, amount: a.amount, period: c.period}
      )
      |> Enum.group_by(& &1.payment_id)

    Enum.map(
      entries,
      &%{
        &1
        | allocations: Map.get(allocations, &1.id, []),
          reversed: MapSet.member?(reversed, &1.id)
      }
    )
  end

  def methods, do: ["Bank transfer", "Cash", "Cheque", "Other"]

  # Caller holds the same agency lock as the reminder dispatcher.
  def post(s, t, params, charges) do
    with :ok <- valid_params(s, params),
         nil <- Repo.get_by(Payment, agency_id: s.agency_id, request_id: params.request_id),
         {:ok, split} <- allocate(params, charges) do
      entry = %Payment{
        agency_id: s.agency_id,
        tenancy_id: t.id,
        amount: params.amount,
        request_id: params.request_id,
        method: params.method,
        date: params.date,
        reference: String.trim(params.reference)
      }

      {:ok, record(s, entry, split)}
    else
      %Payment{} -> {:error, t("This payment has already been submitted.")}
      {:error, _} = err -> err
    end
  end

  defp valid_params(s, p) do
    cond do
      not is_integer(p[:amount]) or p.amount <= 0 ->
        {:error, t("Enter an amount above zero.")}

      not match?(%Date{}, p[:date]) or Date.after?(p.date, Clock.today(s)) ->
        {:error, t("Use a payment date no later than today.")}

      p[:method] not in methods() ->
        {:error, t("Choose a payment method.")}

      not text?(p[:request_id]) or String.starts_with?(p.request_id, "reversal:") or
          not text?(p[:reference]) ->
        {:error, t("Enter a payment reference.")}

      true ->
        :ok
    end
  end

  defp text?(s), do: is_binary(s) and String.trim(s) != "" and String.length(s) <= 255

  defp allocate(p, charges) do
    unpaid = Enum.filter(charges, &(&1.balance > 0))
    max_amount = Enum.sum_by(unpaid, & &1.balance)

    cond do
      p.amount > max_amount ->
        {:error,
         t("Only %{amount} remains outstanding. Excess payments cannot be recorded.",
           amount: Money.format(max_amount)
         )}

      is_nil(p[:allocations]) ->
        {splits, 0} =
          Enum.map_reduce(unpaid, p.amount, fn c, left ->
            amount = min(left, c.balance)
            {{c.id, amount}, left - amount}
          end)

        {:ok, Enum.filter(splits, fn {_, a} -> a > 0 end)}

      is_map(p.allocations) ->
        balances = Map.new(unpaid, &{&1.id, &1.balance})

        valid =
          Enum.all?(p.allocations, fn {id, amount} ->
            is_integer(amount) and amount > 0 and amount <= Map.get(balances, id, 0)
          end)

        if valid and Enum.sum(Map.values(p.allocations)) == p.amount do
          {:ok, Map.to_list(p.allocations)}
        else
          {:error,
           t("Allocations must add up to the payment and stay within each outstanding balance.")}
        end

      true ->
        {:error, :invalid}
    end
  end

  def reverse(s, t, id, reason) do
    original = Enum.find(payments(t), &(&1.id == id))

    cond do
      is_nil(original) ->
        {:error, :not_found}

      original.reversed or original.reversal_of != nil ->
        {:error, t("This entry cannot be reversed again.")}

      not is_binary(reason) or String.trim(reason) == "" ->
        {:error, t("Give a reason for the reversal.")}

      true ->
        entry = %Payment{
          agency_id: s.agency_id,
          tenancy_id: t.id,
          amount: -original.amount,
          request_id: "reversal:#{id}",
          method: original.method,
          date: Clock.today(s),
          reference: original.reference,
          reversal_of: id,
          reason: String.trim(reason)
        }

        split = Enum.map(original.allocations, &{&1.charge_id, -&1.amount})
        {:ok, record(s, entry, split)}
    end
  end

  defp record(s, entry, split) do
    payment = Repo.insert!(entry)

    rows =
      for {charge, amount} <- split,
          do: %{agency_id: s.agency_id, payment_id: payment.id, charge_id: charge, amount: amount}

    Repo.insert_all("allocations", rows)
    action = if entry.reversal_of, do: "payment reversed", else: "payment recorded"

    Activity.log(
      s,
      "tenancy",
      entry.tenancy_id,
      action,
      "#{Money.format(entry.amount)} · #{entry.reference} #{entry.reason}" |> String.trim()
    )

    %{payment | allocations: rows}
  end
end
