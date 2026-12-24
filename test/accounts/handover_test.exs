defmodule Square.Accounts.HandoverTest do
  use Square.DataCase
  alias Square.Accounts.Handover

  alias Square.{
    Accounts,
    Activity,
    Clock,
    Communications,
    CRM,
    Demo,
    Inventory,
    Rentals,
    Scope,
    Tasks,
    Viewings
  }

  setup do
    %{s: Demo.reset!()}
  end

  defp transfer(s, old_id, replacement_id) do
    Repo.transact(fn ->
      Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

      with :ok <- Handover.transfer(s, old_id, replacement_id), do: {:ok, :transferred}
    end)
  end

  test "new owner inherits agency work and scheduled notices without changing ledger balances", %{
    s: s
  } do
    replacement = Scope.demo(3)
    old = Scope.demo(2)
    ledger = Rentals.ledger(old, 601)

    notices =
      Communications.messages(s)
      |> Enum.filter(&(&1.purpose == "rent" and &1.status == "scheduled"))

    assert notices != []
    original = Activity.list(s, "enquiry", 501)
    assert {:ok, _} = Accounts.update(s, 2, %{"action" => "disable", "replacement_id" => "3"})
    refute Scope.demo(2)

    assert CRM.enquiry(replacement, 501).agent_id == 3
    refute CRM.enquiry(old, 501)
    assert CRM.assigned_contact(replacement, 105).agent_id == 3
    assert Inventory.public_listing(s.agency_id, 403).agent_id == 3
    assert Repo.get!(Square.Inventory.Property, 202).agent_id == 3
    assert Tasks.lookup(replacement, "owner:102").agent_id == 3
    assert Rentals.ledger(replacement, 601).totals == ledger.totals
    refute Rentals.ledger(old, 601)

    for notice <- notices do
      assert Repo.get!(Square.Communications.Message, notice.id).agent_id == 3
    end

    assert [%{action: "Reassigned", actor_id: 1} | ^original] = Activity.list(s, "enquiry", 501)
    assert {:ok, delivered} = Communications.run(s)

    assert Enum.any?(
             delivered,
             &(&1.purpose == "rent" and &1.agent_id == 3 and &1.status == "sent")
           )
  end

  test "reassigning a confirmed appointment replaces pending notices and keeps past outcomes", %{
    s: s
  } do
    {:ok, _} = Communications.run(s)
    original = Communications.messages(s)
    past = Enum.reject(original, &(&1.status == "scheduled"))
    assert past != []
    assert {:ok, :transferred} = transfer(s, 3, 2)

    assert %{revision: 2, agent_id: 2, status: "confirmed"} = Viewings.get(Scope.demo(2), 801)
    refute Viewings.get(Scope.demo(3), 801)
    messages = Communications.messages(s)
    for message <- past, do: assert(message in messages)
    assert Enum.any?(messages, &(&1.key == "booking:801:1:reminder" and &1.status == "cancelled"))

    assert Enum.any?(
             messages,
             &(&1.key == "booking:801:2:reminder" and &1.status == "scheduled" and
                 &1.agent_id == 2)
           )
  end

  test "a conflict prevents the entire handover", %{s: s} do
    attrs = %{
      enquiry_id: 501,
      starts_at: Clock.utc(~D[2027-05-05], ~T[10:00:00]),
      duration: 60,
      available_from: ~T[09:00:00],
      available_until: ~T[18:00:00],
      meeting_location: "Garden gate"
    }

    {:ok, first} = Viewings.book(s, attrs)
    {:ok, _} = Viewings.confirm(s, first.id)
    {:ok, _} = Viewings.book(s, %{attrs | starts_at: Clock.utc(~D[2027-05-05], ~T[14:00:00])})

    messages = Communications.messages(s)

    assert {:error, reason} =
             Accounts.update(s, 2, %{"action" => "disable", "replacement_id" => "3"})

    assert Scope.demo(2)
    assert %{revision: 1, agent_id: 2} = Viewings.get(s, first.id)
    assert reason =~ "conflict"
    assert CRM.enquiry(s, 501).agent_id == 2
    assert Rentals.get(s, 601).agent_id == 2
    assert Tasks.lookup(s, "owner:102").agent_id == 2
    assert Communications.messages(s) == messages
  end

  test "only a current manager may transfer to a different colleague in the same agency", %{s: s} do
    Repo.insert_all("agencies", [%{id: 91, name: "Other", clock: Clock.now(s)}])
    Repo.insert_all("actors", [%{id: 92, agency_id: 91, name: "Other manager", role: "manager"}])
    agent = Scope.demo(2)
    assert {:error, _} = transfer(agent, 3, 1)
    assert {:error, _} = transfer(%{agent | role: :manager}, 3, 1)
    assert {:error, _} = transfer(s, 2, 2)
    assert {:error, _} = transfer(s, 1, 2)
    assert {:error, _} = transfer(s, 92, 3)
    assert {:error, _} = transfer(s, 2, 92)
    assert CRM.enquiry(s, 501).agent_id == 2
    assert Viewings.get(s, 801).agent_id == 3
  end
end
