defmodule Square.ViewingsTest do
  use Square.DataCase, async: false
  alias Square.{Clock, Communications, CRM, Demo, Scope, Viewings}

  setup do
    s = Demo.reset!()

    %{
      scope: s,
      attrs: %{
        enquiry_id: 501,
        starts_at: Clock.utc(~D[2027-05-05], ~T[10:00:00]),
        duration: 60,
        available_from: ~T[09:00:00],
        available_until: ~T[18:00:00],
        meeting_location: "Garden gate",
        private_notes: "Keys at desk"
      }
    }
  end

  test "enquiry owns the customer, agent and space and feedback moves the opportunity", %{
    scope: s,
    attrs: attrs
  } do
    assert {:ok, b} =
             Viewings.book(s, Map.merge(attrs, %{agent_id: 3, contact_id: 104, space_id: 301}))

    assert {b.agent_id, b.contact_id, b.space_id, b.status} == {2, 105, 303, "proposed"}
    assert CRM.enquiry(s, 501).status == "viewing"
    assert {:ok, %{status: "confirmed"}} = Viewings.confirm(s, b.id)
    assert {:ok, sent} = Communications.run(s)
    message = Enum.find(sent, &(&1.source_type == "booking" and &1.source_id == b.id))
    assert message.status == "sent"
    assert message.body =~ "Garden gate"
    assert message.body =~ "10:00"
    refute message.body =~ "Keys at desk"
    # The rent reminder counts. The booking confirmation remains visible only in the outbox.
    assert [%{title: "Rent · Kelvin Ong"}] = Communications.stat_items(s, :reminders)

    assert {:ok, %{status: "completed"}} =
             Viewings.complete(s, b.id, "Discuss furnished terms", nil)

    assert CRM.enquiry(s, 501).status == "negotiation"
    assert [%{feedback: "Discuss furnished terms"}] = Viewings.for_contact(s, 105)
    assert {:error, _} = Viewings.cancel(s, b.id)
  end

  test "overlaps give valid alternatives, endpoints are exclusive and cancellation frees a time",
       %{scope: s, attrs: attrs} do
    assert {:ok, b} = Viewings.book(s, attrs)
    assert {:error, {:conflict, [first, _, _]}} = Viewings.book(s, attrs)
    assert first == b.ends_at
    assert {:ok, _} = Viewings.book(s, %{attrs | starts_at: first})
    assert {:ok, _} = Viewings.cancel(s, b.id)
    assert {:ok, _} = Viewings.book(s, attrs)
  end

  test "whole versus room, customer and agent independently conflict, sibling rooms don't", %{
    scope: s,
    attrs: attrs
  } do
    e = CRM.enquiry(s, 501)

    for {id, agent, contact, property, space, listing} <- [
          {510, 3, 106, 202, 302, 402},
          {511, 3, 106, 202, 304, 404},
          {512, 3, 105, 201, 301, 401},
          {513, 2, 106, 201, 301, 401}
        ] do
      Repo.insert!(%Square.CRM.Enquiry{
        id: id,
        agency_id: s.agency_id,
        contact_id: contact,
        agent_id: agent,
        property_id: property,
        space_id: space,
        listing_id: listing,
        listing_title: "Opportunity",
        status: "new",
        transaction: "rent",
        created_at: e.created_at,
        source: "Website"
      })
    end

    assert {:ok, _} = Viewings.book(s, attrs)

    for id <- [510, 512, 513] do
      assert {:error, {:conflict, [_ | _]}} = Viewings.book(s, %{attrs | enquiry_id: id})
    end

    assert {:ok, _} = Viewings.book(s, %{attrs | enquiry_id: 511})
  end

  test "access and customer hours are both checked", %{scope: s, attrs: attrs} do
    assert {:error, {:conflict, [first | _]}} =
             Viewings.book(s, %{attrs | available_from: ~T[11:00:00]})

    assert first == Clock.utc(~D[2027-05-05], ~T[11:00:00])

    assert {:error, {:conflict, [next | _]}} =
             Viewings.book(s, %{
               attrs
               | starts_at: ~U[2027-05-05 09:30:00Z],
                 available_until: ~T[20:00:00]
             })

    assert next == Clock.utc(~D[2027-05-06], ~T[09:00:00])
    assert {:error, _} = Viewings.book(s, %{attrs | duration: 0})
    assert {:error, _} = Viewings.book(s, %{attrs | meeting_location: "  "})
    assert {:error, _} = Viewings.book(s, %{attrs | available_until: ~T[09:30:00]})
    assert Viewings.for_enquiry(s, 501) == []
  end

  test "rescheduling, cancelling and stale tabs cannot send old reminders", %{
    scope: s,
    attrs: attrs
  } do
    assert {:ok, b} = Viewings.book(s, attrs)
    assert {:ok, _} = Viewings.confirm(s, b.id)
    [old, _] = Communications.for_contact(s, 105)

    assert {:ok, rescheduled} =
             Viewings.reschedule(s, b.id, %{attrs | starts_at: DateTime.add(b.starts_at, 1, :day)})

    assert rescheduled.status == "rescheduled"
    assert {:error, _} = Viewings.confirm(s, b.id, b.revision)
    assert {:ok, _} = Viewings.confirm(s, b.id, rescheduled.revision)
    assert {:skip, _} = Viewings.delivery(s, old)
    assert {:ok, _} = Viewings.cancel(s, b.id)
    assert {:ok, _} = Demo.advance(s, 2)
    assert {:ok, _} = Communications.run(s)
    history = Communications.for_contact(s, 105)
    assert length(history) == 4
    assert Enum.all?(history, &(&1.status == "cancelled"))
  end

  test "time jumps skip a stale confirmation and produce only one timely reminder", %{
    scope: s,
    attrs: attrs
  } do
    {:ok, b} = Viewings.book(s, attrs)
    {:ok, _} = Viewings.confirm(s, b.id)
    {:ok, _} = Demo.advance(s, 1)
    {:ok, _} = Communications.run(s)
    {:ok, _} = Communications.run(s)
    [reminder, confirmation] = Communications.for_contact(s, 105)
    assert reminder.status == "sent" and reminder.body =~ "reminder"
    assert confirmation.status == "skipped"
    {:ok, _} = Demo.advance(s, 1)
    {:ok, _} = Communications.run(s)
    assert [%{status: "skipped"}] = Communications.for_contact(s, 106)
  end

  test "reassignment preserves scope, rejects agent conflicts and closure cancels notices", %{
    scope: s,
    attrs: attrs
  } do
    time = Viewings.get(s, 801).starts_at
    {:ok, b} = Viewings.book(s, %{attrs | starts_at: time})
    {:ok, _} = Viewings.confirm(s, b.id)
    assert {:error, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    assert Viewings.get(s, b.id).agent_id == 2
    assert {:ok, _} = Viewings.cancel(s, 801)
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    assert Viewings.get(Scope.demo(3), b.id).agent_id == 3
    refute Viewings.get(Scope.demo(2), b.id)
    assert {:error, :not_found} = Viewings.cancel(Scope.demo(2), b.id)
    refute Viewings.get(%{s | agency_id: 99}, b.id)

    assert {:ok, _} =
             CRM.update_enquiry(s, 501, %{
               "status" => "lost",
               "reason" => "Chose another property"
             })

    assert Viewings.get(s, b.id).status == "cancelled"
    assert Enum.all?(Communications.for_contact(s, 105), &(&1.status == "cancelled"))
  end

  test "dated feedback appears in Today under the assigned agent and property", %{scope: s} do
    date = Clock.today(s)
    assert {:ok, _} = Viewings.complete(s, 801, "Prepare an offer", date)
    items = Square.Tasks.today(s, %{agent_id: 3, property_id: 203, date: date})
    assert [%{detail: detail, path: "/enquiries/502"}] = items
    assert detail =~ "Prepare an offer"
  end

  test "no-show requires a dated follow-up on the enquiry", %{scope: s} do
    assert {:error, _} = Viewings.no_show(s, 801, "No answer", nil)
    assert {:ok, _} = Viewings.no_show(s, 801, "No answer", ~D[2027-05-06])
    assert %{status: "contacted", follow_up: ~D[2027-05-06]} = CRM.enquiry(s, 502)
    assert [%{due_on: ~D[2027-05-06]}] = Square.Tasks.for_contact(s, 106)
  end
end
