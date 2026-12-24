defmodule Square.Rentals.LedgerTest do
  use Square.DataCase
  alias Square.{Clock, Communications, Demo, Rentals, Scope, Tasks}
  alias Square.Rentals.Ledger

  setup do
    s = Demo.reset!()

    {:ok,
     s: s,
     payment: %{
       request_id: "bank-1",
       amount: 70000,
       date: Clock.today(s),
       reference: "Demo 1",
       method: "Bank transfer"
     }}
  end

  defp messages(s, id \\ 701),
    do:
      Enum.filter(
        Communications.messages(s),
        &(&1.source_type == "charge" and &1.source_id == id)
      )

  defp balance(s), do: Rentals.ledger(s, 601).totals.overdue

  test "exact balances, duplicate submissions and linked reversal", %{s: s, payment: p} do
    assert 180_000 == balance(s)
    assert {:ok, entry} = Rentals.pay(s, 601, p)
    assert {:error, _} = Rentals.pay(s, 601, p)
    assert 110_000 == balance(s)
    assert [%{amount: 70000, charge_id: 701}] = entry.allocations
    assert {:error, _} = Rentals.reverse(s, entry.id, "  ")

    assert {:ok, %{reversal_of: id, amount: -70000}} =
             Rentals.reverse(s, entry.id, "Wrong bank slip")

    assert id == entry.id
    assert {:error, _} = Rentals.reverse(s, entry.id, "Again")
    assert 180_000 == balance(s)
    assert [%{reason: "Wrong bank slip"}, %{reversed: true}] = Rentals.ledger(s, 601).payments
  end

  test "invalid or excess amounts, bad allocations and unauthorized actors never mutate the ledger",
       %{s: s, payment: p} do
    for attrs <- [
          %{amount: 0},
          %{amount: -100},
          %{amount: 180_001},
          %{amount: 12.5},
          %{reference: " "},
          %{allocations: %{701 => 70001}},
          %{allocations: %{1001 => 70000}},
          %{date: ~D[2027-05-05]}
        ] do
      assert {:error, _} = Rentals.pay(s, 601, Map.merge(p, attrs))
    end

    assert nil == Rentals.ledger(Scope.demo(3), 601)
    assert {:error, _} = Rentals.pay(Scope.demo(3), 601, p)
    assert 180_000 == balance(s)
  end

  test "month ends, first and last period clamping" do
    t = %{billing_day: 31, start_date: ~D[2027-01-25], end_date: ~D[2028-04-16]}
    assert Ledger.due_date(t, ~D[2027-02-01]) == ~D[2027-02-28]
    assert Ledger.due_date(t, ~D[2028-02-01]) == ~D[2028-02-29]
    assert Ledger.due_date(t, ~D[2028-04-01]) == t.end_date
    assert Ledger.due_date(%{t | billing_day: 2}, ~D[2027-01-01]) == t.start_date
  end

  test "generate each month once as the reminder window opens and allocate oldest first", %{
    s: s,
    payment: p
  } do
    Demo.advance(s, 25)
    assert {:ok, %{charges: 1}} = Rentals.run(s)
    assert {:ok, %{charges: 0}} = Rentals.run(s)

    assert %{totals: %{future: 180_000, overdue: 180_000}, charges: [_, june]} =
             Rentals.ledger(s, 601)

    assert {:ok, %{allocations: [%{amount: 180_000}, %{amount: 10000}]}} =
             Rentals.pay(s, 601, %{p | amount: 190_000})

    assert %{totals: %{overdue: 0, future: 170_000}} = Rentals.ledger(s, 601)
    assert Enum.all?(messages(s, june.id), &(&1.status == "scheduled"))
    Demo.advance(s, 3)
    assert %{totals: %{due: 170_000, overdue: 0}} = Rentals.ledger(s, 601)

    assert {:ok, _} =
             Rentals.pay(
               s,
               601,
               Map.merge(p, %{request_id: "next", allocations: %{june.id => 70000}})
             )

    assert %{totals: %{due: 100_000}} = Rentals.ledger(s, 601)
  end

  test "a partial payment changes the dispatched amount and jumps skip obsolete steps", %{
    s: s,
    payment: p
  } do
    assert {:ok, _} = Rentals.pay(s, 601, p)
    assert {:ok, _} = Demo.run(s)
    assert [m] = Enum.filter(messages(s), &(&1.status == "sent"))
    assert m.body =~ "RM1,100"
    assert 2 == Enum.count(messages(s), &(&1.status == "skipped" and &1.reason =~ "Superseded"))
    assert {:ok, _} = Demo.run(s)
    assert 1 == Enum.count(messages(s), &(&1.status == "sent"))
  end

  test "settling before escalation cancels pending work and a reversal restores it", %{
    s: s,
    payment: p
  } do
    [m | _] = messages(s)
    assert {:ok, entry} = Rentals.pay(s, 601, %{p | amount: 180_000})
    assert Enum.all?(messages(s), &(&1.status == "cancelled"))
    assert {:skip, "Rent settled"} = Rentals.delivery(s, m)
    Demo.advance(s, 7)
    Demo.run(s)
    assert is_nil(Tasks.lookup(s, "charge:701"))
    assert {:ok, _} = Rentals.reverse(s, entry.id, "Void")
    assert {:skip, _} = Rentals.delivery(s, m)
    assert %{status: "open"} = Tasks.lookup(s, "charge:701")
  end

  test "one task after jump, promise review and settlement survive replay", %{s: s, payment: p} do
    Demo.advance(s, 7)
    assert {:ok, %{escalations: 1}} = Demo.run(s)
    assert {:ok, %{escalations: 0}} = Demo.run(s)
    assert Enum.all?(messages(s), &(&1.status == "skipped"))
    task = Tasks.lookup(s, "charge:701")
    assert {:ok, _} = Tasks.change(s, task.id, {:assign, 3})
    assert [] == Rentals.reviews(Scope.demo(2), 601)
    assert [%{charge: %{balance: 180_000}}] = Rentals.reviews(Scope.demo(3), 601)
    assert {:error, _} = Rentals.promise(Scope.demo(2), 701, ~D[2027-05-12])
    assert {:ok, _} = Rentals.promise(Scope.demo(3), 701, ~D[2027-05-12])
    assert {:ok, _} = Rentals.pay(Scope.demo(2), 601, p)
    assert %{agent_id: 3, due_on: ~D[2027-05-13], detail: detail} = Tasks.lookup(s, "charge:701")
    assert detail =~ "RM1,100"
    Demo.advance(s, 2)
    Demo.run(s)
    assert {:ok, _} = Rentals.pay(s, 601, %{p | amount: 110_000, request_id: "bank-2"})
    assert %{status: "done"} = Tasks.lookup(s, "charge:701")
    Demo.advance(s, 7)
    Demo.run(s)
    assert 0 == balance(s)
    refute Enum.any?(messages(s), &(&1.status == "sent"))
  end

  test "only managers change reminders, paused charges and withdrawn permissions suppress notices",
       %{s: s} do
    assert {:error, :forbidden} = Rentals.configure(Scope.demo(2), %{"lead" => "6"})
    assert {:error, _} = Rentals.configure(s, %{"late" => "8", "escalate" => "8"})
    assert {:error, :forbidden} = Rentals.pause(Scope.demo(2), 601, true, "Waiting")
    assert {:error, _} = Rentals.pause(s, 601, true, "  ")
    assert {:ok, _} = Rentals.pause(s, 601, true, "Bank transfer pending")
    Demo.run(s)
    assert Enum.all?(messages(s), &(&1.status == "skipped" and &1.reason =~ "paused"))
    Demo.advance(s, 7)
    Demo.run(s)
    refute Tasks.lookup(s, "charge:701")
    assert {:ok, _} = Rentals.pause(s, 601, false, "Still not received")
    Demo.run(s)
    assert %{status: "open"} = Tasks.lookup(s, "charge:701")
    assert {:ok, _} = Rentals.resume_charge(s, 701, "Call made")
    assert %{status: "done"} = Tasks.lookup(s, "charge:701")
    Demo.advance(s, 7)
    Demo.run(s)
    assert 1 == Enum.count(messages(s), &(&1.status == "sent"))
    assert {:ok, _} = Communications.permission(s, 104, "rent", false, "Phone call")
    Demo.advance(s, 7)
    Demo.run(s)
    assert 1 == Enum.count(messages(s), &(&1.status == "sent"))
    assert Enum.any?(messages(s), &(&1.status == "skipped" and &1.reason =~ "withdrawn"))
  end

  test "an occupied room blocks a whole unit over inclusive dates without blocking siblings", %{
    s: s
  } do
    attrs = %{
      request_id: "room",
      space_id: 303,
      agent_id: 2,
      owner_id: 102,
      tenant_ids: [105],
      rent: 100_000,
      deposit: 200_000,
      start_date: ~D[2027-06-01],
      end_date: ~D[2027-09-30],
      billing_day: 1
    }

    assert {:ok, t} = Rentals.activate(s, attrs)
    assert %{totals: %{future: 100_000, overdue: 0}, charges: [_]} = Rentals.ledger(s, t.id)

    assert {:error, :unavailable} =
             Rentals.activate(s, %{attrs | request_id: "whole", space_id: 302})

    assert Rentals.available?(s, 304, attrs.start_date, attrs.end_date)
    refute Rentals.available?(s, 302, attrs.end_date, ~D[2027-10-31])
    assert Rentals.available?(s, 302, ~D[2027-10-01], ~D[2027-10-31])
    refute Rentals.available?(s, 303, ~D[2027-05-01], attrs.start_date)
  end
end
