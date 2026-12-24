defmodule Square.CRMTest do
  use Square.DataCase
  alias Square.{Activity, CRM, Demo, Inventory, Scope, Tasks, Viewings}

  setup do
    s = Demo.reset!()
    %{s: s, amir: Scope.demo(2), mei: Scope.demo(3)}
  end

  test "website contacts match only after review, preserve existing identity and combine roles",
       %{s: s, amir: amir, mei: mei} do
    assert {:ok, e} =
             CRM.intake(1, 401, %{
               "name" => "Sofia T",
               "email" => "  SOFIA.TAN@Example.invalid ",
               "phone" => "+60 (000) 000-101",
               "budget" => "2200.01"
             })

    assert e.pending_review
    assert e.budget == 220_001
    refute CRM.assigned_contact(s, e.contact_id)
    assert Enum.count(CRM.contacts(s)) == 6
    assert [%{id: 101}] = CRM.possible_matches(amir, e.id)
    assert [] = CRM.possible_matches(mei, e.id)
    assert {:error, :not_found} = CRM.review(mei, e.id, 101)
    assert {:error, :forbidden} = CRM.review(amir, e.id, 102)

    assert {:error, _} =
             CRM.update_enquiry(amir, e.id, %{"status" => "won", "reason" => "Agreed"})

    assert {:ok, %{contact_id: 101, pending_review: false}} = CRM.review(amir, e.id, "101")
    assert %{name: "Sofia Tan", roles: ["owner", "renter"]} = CRM.contact(s, 101)
    refute CRM.contact(s, e.contact_id)
    assert {:error, _} = CRM.review(amir, e.id, "separate")
  end

  test "normalised phone match may belong to a different person", %{s: s} do
    assert {:ok, e} = CRM.intake(1, 403, %{"name" => "D. Lau", "phone" => "0060-000-000-102"})
    assert [%{id: 102}] = CRM.possible_matches(s, e.id)
    assert {:ok, %{pending_review: false}} = CRM.review(s, e.id, "separate")
    assert CRM.assigned_contact(s, e.contact_id).name == "D. Lau"
    assert CRM.assigned_contact(s, 102).name == "Daniel Lau"
  end

  test "invalid intake rolls back new contacts, withdrawn listings reject submissions", %{s: s} do
    attrs = %{"name" => "Lan", "email" => "lan@example.invalid"}
    assert {:error, _} = CRM.intake(1, 401, Map.put(attrs, "budget", "0"))
    assert {:error, _} = CRM.intake(1, 401, Map.put(attrs, "move_in", "2027-05-03"))
    assert {:ok, _} = Inventory.transition(s, 401, "withdrawn")
    assert {:error, :unavailable} = CRM.intake(1, 401, attrs)
    assert length(CRM.contacts(s)) == 6
    assert length(CRM.enquiries(s)) == 2
  end

  test "manager handover retains notes and sends the same task to the new agent", %{
    s: s,
    amir: amir,
    mei: mei
  } do
    assert {:error, :forbidden} = CRM.update_enquiry(amir, 501, %{"agent_id" => "3"})
    refute CRM.enquiry(mei, 501)

    assert {:ok, _} =
             CRM.update_enquiry(amir, 501, %{
               "status" => "contacted",
               "note" => "Prefers evenings",
               "follow_up" => "2027-05-05",
               "next_action" => "Check Tuesday"
             })

    task = Tasks.lookup(s, "enquiry:501")
    assert {:ok, %{agent_id: 3}} = Tasks.change(s, task.id, {:assign, 3})
    refute CRM.enquiry(amir, 501)
    refute CRM.assigned_contact(amir, 105)
    assert CRM.assigned_contact(mei, 105)
    assert CRM.enquiry(mei, 501).next_action == "Check Tuesday"

    assert Enum.any?(
             Activity.list(mei, "enquiry", 501),
             &String.contains?(&1.detail, "Prefers evenings")
           )

    assert {:ok, _} = Tasks.change(mei, task.id, :snooze)
    assert CRM.enquiry(mei, 501).follow_up == ~D[2027-05-06]
    assert {:ok, _} = Tasks.change(mei, task.id, :complete)
    refute CRM.enquiry(mei, 501).follow_up
    assert {:ok, _} = CRM.update_enquiry(mei, 501, %{"note" => "Spoke to customer"})
    assert Tasks.lookup(mei, "enquiry:501").status == "done"
  end

  test "a sale closes stock and active bookings, flagging competing enquiries", %{s: s} do
    assert {:ok, other} = CRM.intake(1, 405, %{"name" => "Ong", "email" => "ong@example.invalid"})
    attrs = %{"status" => "won", "reason" => "Offer accepted"}
    assert {:error, _} = CRM.update_enquiry(s, 502, attrs)
    assert Viewings.get(s, 801).status == "confirmed"
    assert Inventory.public_listing(1, 405)
    assert {:ok, won} = CRM.update_enquiry(s, 502, Map.put(attrs, "agreed_value", "1220000"))
    assert won.agreed_value == 122_000_000
    refute won.tenancy_id
    assert Viewings.get(s, 801).status == "cancelled"
    refute Inventory.public_listing(1, 405)
    assert Inventory.public_listing(1, 403)
    assert CRM.enquiry(s, other.id).follow_up == ~D[2027-05-04]
    assert Tasks.lookup(s, "enquiry:#{other.id}").status == "open"

    assert {:error, _} =
             CRM.update_enquiry(s, other.id, Map.put(attrs, "agreed_value", "1210000"))
  end

  test "contact and owner actions enforce assignment and review possible duplicates", %{
    s: s,
    mei: mei
  } do
    attrs = %{"name" => "S. Tan", "email" => "sofia.tan@example.invalid", "roles" => ["owner"]}
    assert {:error, hint} = CRM.create_contact(mei, attrs)
    refute hint =~ "Sofia"
    assert {:error, :not_found} = CRM.update_owner(mei, 102, %{"owner_stage" => "declined"})
    assert {:error, _} = CRM.update_owner(s, 102, %{"owner_stage" => "follow_up"})

    assert {:ok, _} =
             CRM.update_owner(s, 102, %{"owner_stage" => "secured", "note" => "Signed on Tuesday"})

    assert Tasks.lookup(s, "owner:102").status == "done"

    assert {:ok, _} =
             CRM.update_owner(s, 103, %{
               "owner_stage" => "follow_up",
               "follow_up" => "2027-05-05",
               "next_action" => "Check keys"
             })

    assert Tasks.lookup(s, "owner:103").title == "Check keys"
  end

  test "lost closes the follow-up without withdrawing stock", %{s: s} do
    assert {:ok, _} =
             CRM.update_enquiry(s, 501, %{"status" => "contacted", "follow_up" => "2027-05-04"})

    assert {:error, _} = CRM.update_enquiry(s, 501, %{"status" => "lost"})
    assert Tasks.lookup(s, "enquiry:501").status == "open"

    assert {:ok, %{reason: "Moved abroad"}} =
             CRM.update_enquiry(s, 501, %{"status" => "lost", "reason" => "Moved abroad"})

    assert Tasks.lookup(s, "enquiry:501").status == "done"
    assert Inventory.public_listing(1, 403)
    assert {:error, _} = CRM.update_enquiry(s, 501, %{"status" => "new"})
  end

  test "a shared contact exposes only the assigned enquiry history", %{s: s, amir: amir, mei: mei} do
    assert {:ok, _} = CRM.update_enquiry(amir, 501, %{"note" => "Private follow up for Amir"})

    assert {:ok, e} =
             CRM.create_enquiry(s, %{
               "contact_id" => "105",
               "listing_id" => "405",
               "source" => "Referral",
               "agent_id" => "3"
             })

    assert {:ok, _} = CRM.update_enquiry(mei, e.id, %{"note" => "Private follow up for Mei"})
    assert CRM.assigned_contact(mei, 105)
    refute CRM.enquiry(mei, 501)

    for {actor, visible, hidden} <- [{amir, "Amir", "Mei"}, {mei, "Mei", "Amir"}] do
      details = Enum.map_join(CRM.contact_history(actor, 105), " ", & &1.detail)
      assert details =~ visible
      refute details =~ hidden
    end
  end
end
