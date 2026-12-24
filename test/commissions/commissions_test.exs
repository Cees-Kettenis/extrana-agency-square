defmodule Square.CommissionsTest do
  use Square.DataCase
  alias Square.{Activity, CRM, Commissions, Conversion, Demo, Repo, Scope}
  alias Square.Commissions.{Agreement, Entry}

  @sale %{"status" => "won", "reason" => "Terms agreed", "agreed_value" => "500000"}
  @terms %{
    "method" => "rate",
    "rate" => "2",
    "agent_rate" => "60",
    "broker" => "Other agency",
    "broker_rate" => "50",
    "referrer" => "Jo Wong",
    "referral" => "200"
  }
  @payment %{"amount" => "500", "paid_on" => "2027-05-04", "reference" => "PAY-001"}
  @expected {50_000_000, 3}

  setup do
    s = Demo.reset!()
    assert {:ok, _} = CRM.update_enquiry(s, 502, @sale)
    %{s: s}
  end

  defp approve(s) do
    assert {:ok, agreement} = Commissions.approve(s, 502, @terms, @expected)
    agreement
  end

  defp pay(s, a, amount, reference) do
    attrs = %{@payment | "amount" => amount, "reference" => reference}
    Commissions.record_payout(s, a.id, "agent", attrs, Ecto.UUID.generate())
  end

  test "the agreed price is authoritative, odd sen stay reconciled, stale approvals fail", %{s: s} do
    assert [%{id: 502, phase: :unset}] = Commissions.list(s)
    assert %{basis: 50_000_000, agent_id: 3} = deal = Commissions.get(s, 502)
    assert {:error, _} = Commissions.approve(s, 502, @terms, {1, 3})
    assert {:error, _} = Commissions.approve(s, 501, @terms, @expected)

    assert {:ok, odd} =
             Agreement.build(
               deal,
               Map.merge(@terms, %{"method" => "fixed", "fixed" => "410.01", "agent_rate" => "50"})
             )

    assert %{broker: 20_501, agent: 250, agency: 250, referrer: 20_000} = Agreement.split(odd)
    assert %Agreement{gross: 1_000_000} = approve(s)
    assert {:error, _} = Commissions.approve(s, 502, @terms, @expected)
    assert %{phase: :due, due: 808_000, paid: 0, retained: 192_000} = Commissions.get(s, 502)
    assert [%{id: 502, due: 288_000}] = Commissions.list(Scope.demo(3))

    assert %{lines: [%{amount: 288_000}], retained: nil, agreement: nil, history: []} =
             Commissions.get(Scope.demo(3), 502)

    assert [] = Commissions.list(Scope.demo(2))
    refute Commissions.get(Scope.demo(2), 502)
  end

  test "won rentals use the actual tenancy rent rather than the listing price", %{s: s} do
    {:ok, _} = CRM.update_enquiry(s, 501, Map.delete(@sale, "agreed_value"))
    assert %{phase: :tenancy} = Commissions.get(s, 501)
    assert {:error, _} = Commissions.approve(s, 501, @terms, {nil, 2})

    assert {:ok, _} =
             Conversion.activate(s, 501, %{
               request_id: "commission-tenancy",
               start_date: ~D[2027-06-01],
               end_date: ~D[2028-05-31],
               rent: 88_850,
               deposit: 125_000,
               billing_day: 1
             })

    assert %{basis: 88_850, phase: :unset} = deal = Commissions.get(s, 501)

    assert {:ok, %{gross: 88_850}} =
             Commissions.approve(s, 501, Agreement.defaults(deal), {88_850, 2})

    assert %{due: 88_850} = Commissions.get(s, 501)
  end

  test "inputs cannot exceed the fee or lose precision", %{s: s} do
    for {key, val} <- [
          {"rate", "0"},
          {"rate", "-1"},
          {"rate", "1.234"},
          {"broker_rate", "101"},
          {"broker", ""},
          {"referral", "5000.01"},
          {"referrer", ""},
          {"agent_rate", "110"},
          {"referral", %{}}
        ] do
      assert {:error, _} = Commissions.approve(s, 502, Map.put(@terms, key, val), @expected)
    end

    assert [] == Repo.all(Agreement)
  end

  test "partial, duplicate, excess, reversed, re-entered and final payouts stay linked", %{s: s} do
    a = approve(s)
    key = Ecto.UUID.generate()

    for amount <- ["0", "-1", "2880.01", "5.456"],
        do: assert({:error, _} = pay(s, a, amount, "NO"))

    for attrs <- [%{@payment | "reference" => ""}, %{@payment | "paid_on" => "2027-05-05"}] do
      assert {:error, _} = Commissions.record_payout(s, a.id, "agent", attrs, key)
    end

    assert {:ok, first} = Commissions.record_payout(s, a.id, "agent", @payment, key)
    assert {:error, _} = Commissions.record_payout(s, a.id, "agent", @payment, key)
    assert {:error, _} = pay(s, a, "100", "pay-001")
    assert {:error, _} = Commissions.void(s, a.id, "Wrong split")
    assert {:error, _} = Commissions.reverse(s, a.id, first.id, "")
    assert %{due: 758_000, paid: 50_000} = Commissions.get(s, 502)
    id = first.id

    assert {:ok, %{reversal_id: ^id, amount: -50_000}} =
             Commissions.reverse(s, a.id, first.id, "Wrong amount")

    assert {:error, _} = Commissions.reverse(s, a.id, first.id, "Again")
    assert {:error, _} = Commissions.record_payout(s, a.id, "agent", @payment, key)
    assert {:ok, _} = pay(s, a, "2880", "PAY-001")
    assert %{phase: :settled, due: 0} = Commissions.get(Scope.demo(3), 502)
    assert %{phase: :due, due: 520_000} = Commissions.get(s, 502)

    for {party, amt} <- [{"referrer", "200"}, {"broker", "5000"}] do
      assert {:ok, _} =
               Commissions.record_payout(
                 s,
                 a.id,
                 party,
                 %{@payment | "amount" => amt},
                 Ecto.UUID.generate()
               )
    end

    assert %{phase: :settled, due: 0, paid: 808_000} = Commissions.get(s, 502)
    assert Repo.aggregate(Entry, :count) == 5
    assert length(Activity.list(s, "commission", 502)) == 6
    assert %{entries: entries} = Commissions.get(Scope.demo(3), 502)
    assert length(entries) == 3
    assert Enum.all?(entries, &(&1.recipient == "agent" and !&1.reason))
  end

  test "voided terms stay on file and stale forms cannot post a payout", %{s: s} do
    a = approve(s)
    assert {:error, _} = Commissions.void(s, a.id, " ")
    assert {:ok, _} = Commissions.void(s, a.id, "Incorrect share")
    assert %{phase: :unset} = Commissions.get(s, 502)
    new = approve(s)
    assert new.id != a.id
    assert {:error, _} = pay(s, a, "500", "OUTDATED")
    assert Repo.get!(Agreement, a.id).void_reason == "Incorrect share"
    assert [%{due: 808_000}] = Commissions.list(s)
  end

  test "agent, stale manager and foreign agency writes are denied", %{s: s} do
    Repo.insert_all("agencies", [%{id: 912, name: "Separate", clock: ~U[2027-05-04 01:00:00Z]}])

    Repo.insert_all("actors", [%{id: 919, agency_id: 912, name: "Other manager", role: "manager"}])

    foreign = Scope.fetch(912, 919)
    agent = Scope.demo(3)
    forged = %{agent | role: :manager}
    a = approve(s)
    assert {:ok, entry} = pay(s, a, "40", "EXISTING")

    for scope <- [agent, forged, foreign] do
      assert {:error, _} = Commissions.approve(scope, 502, @terms, @expected)
      assert {:error, _} = pay(scope, a, "25", "DENIED")
      assert {:error, _} = Commissions.reverse(scope, a.id, entry.id, "Undo")
      assert {:error, _} = Commissions.void(scope, a.id, "Undo")
    end

    refute Commissions.get(foreign, 502)
    assert [] == Commissions.list(foreign)
    assert [] == Commissions.list(forged)
    assert %{paid: 4000} = Commissions.get(s, 502)
    Demo.reset!()
    assert [] == Repo.all(Agreement)
    assert [] == Repo.all(Entry)
  end
end
