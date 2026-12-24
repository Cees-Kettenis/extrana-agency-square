defmodule Square.Scenarios.JourneyTest do
  use SquareWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Square.{
    Activity,
    Clock,
    Communications,
    Conversion,
    CRM,
    Demo,
    Inventory,
    Rentals,
    Repo,
    Scope,
    Tasks,
    Viewings
  }

  @visitor %{
    name: "Jo Kit",
    email: "jo.kit@example.invalid",
    phone: "+60000000099",
    budget: "950",
    areas: "George Town",
    move_in: "2027-06-01",
    message: "Please arrange a morning viewing"
  }
  @terms %{
    request_id: "garden-room-june",
    start_date: ~D[2027-06-01],
    end_date: ~D[2028-05-31],
    rent: 95_000,
    deposit: 190_000,
    billing_day: 1
  }

  setup do
    %{s: Demo.reset!()}
  end

  test "public enquiry appears on an already open Today and follows the new agent into the week calendar",
       %{conn: conn, s: s} do
    {:ok, dashboard, _} = live(conn, "/today?kind=unanswered")
    {:ok, public, _} = live(conn, "/homes/403")
    public |> form("#public-enquiry", enquiry: @visitor) |> render_submit()
    assert has_element?(public, "#enquiry-received")

    [contact] = Enum.filter(CRM.contacts(s), &(&1.email == @visitor.email))

    [item] =
      CRM.today(s, %{date: Clock.today(s), property_id: 202, agent_id: 2})
      |> Enum.reject(&(&1.id == 501))

    assert item.kind == :unanswered
    assert has_element?(dashboard, "#queue a[href='#{item.path}']")

    assert %{contact_id: id, listing_id: 403, agent_id: 2, space_id: 303} =
             CRM.enquiry(s, item.id)

    assert id == contact.id

    {:ok, detail, _} = live(conn, item.path)

    detail
    |> form("#enquiry-update",
      enquiry: %{
        agent_id: "3",
        status: "contacted",
        note: "Prefers a morning visit",
        next_action: "Meet in the lobby",
        follow_up: "2027-05-05"
      }
    )
    |> render_submit()

    refute CRM.enquiry(Scope.demo(2), item.id)
    assert CRM.enquiry(Scope.demo(3), item.id).agent_id == 3

    assert Enum.any?(
             Activity.list(s, "enquiry", item.id),
             &String.contains?(&1.detail, "morning visit")
           )

    assert Enum.any?(Tasks.for_contact(Scope.demo(3), id), &(&1.due_on == ~D[2027-05-05]))

    former = init_test_session(conn, %{"actor_id" => 2})

    case live(former, item.path) do
      {:ok, forbidden, _} -> refute has_element?(forbidden, "#enquiry-update")
      {:error, {kind, _}} -> assert kind in [:redirect, :live_redirect]
    end

    switched = post(conn, "/role", %{"actor_id" => "3"})
    assert redirected_to(switched) == "/today"
    assert get_session(switched, :actor_id) == 3
    receiver = recycle(switched)
    {:ok, previous_search, _} = live(former, "/search?q=Jo+Kit")
    refute has_element?(previous_search, "#results a[href='#{item.path}']")
    {:ok, search, _} = live(receiver, "/search?q=Jo+Kit")
    assert has_element?(search, "#results a[href='#{item.path}']")
    assert has_element?(search, "#results a[href='/contacts/#{id}']")
    {:ok, handed_over, _} = live(receiver, item.path)
    assert has_element?(handed_over, "#book-viewing")
    assert has_element?(handed_over, "main", "Prefers a morning visit")
    assert has_element?(handed_over, "main", "Meet in the lobby")
    {:ok, new, _} = live(receiver, "/calendar/new?enquiry_id=#{item.id}")

    new
    |> form("#booking-form",
      booking: %{
        date: "2027-05-06",
        time: "10:00",
        duration: "60",
        available_from: "09:00",
        available_until: "13:00",
        meeting_location: "Lobby",
        private_notes: "Call at the gate"
      }
    )
    |> render_submit()

    [booking] = Viewings.for_enquiry(s, item.id)
    assert booking.status == "proposed"
    {:ok, appointment, _} = live(receiver, "/calendar/#{booking.id}")
    appointment |> element("#confirm-booking") |> render_click()

    assert [%{id: booking_id, status: "confirmed"}] = Viewings.for_contact(s, id)
    assert booking.id == booking_id
    {:ok, week, _} = live(receiver, "/calendar")
    assert has_element?(week, "#viewing-week #appointment-#{booking_id}")

    assert Enum.any?(
             Viewings.today(s, %{date: Clock.today(s), property_id: 202, agent_id: 3}),
             &(&1.id == booking_id)
           )

    assert {:ok, contact_view, _} = live(receiver, "/contacts/#{id}")
    assert has_element?(contact_view, "main a[href='/calendar/#{booking_id}']")

    appointment |> element("#reschedule-booking") |> render_click()

    appointment
    |> form("#booking-form", booking: %{date: "2027-05-07", time: "11:00"})
    |> render_submit()

    appointment |> element("#confirm-booking") |> render_click()

    appointment
    |> form("#outcome-form",
      outcome: %{status: "completed", feedback: "Garden room fits the budget"}
    )
    |> render_submit()

    assert CRM.enquiry(s, item.id).status == "negotiation"
    assert has_element?(handed_over, "main", "Garden room fits the budget")
    assert has_element?(contact_view, "main", "Garden room fits the budget")

    handed_over
    |> form("#enquiry-update", enquiry: %{status: "won", reason: "Terms agreed"})
    |> render_submit()

    assert has_element?(handed_over, "#convert-rental")
    {:ok, review, _} = live(receiver, "/convert/#{item.id}")
    assert has_element?(review, "main", "Jo Kit")
    assert has_element?(review, "main", "Daniel Lau")
    assert has_element?(review, "#terms_start_date[value='2027-06-01']")
    assert has_element?(review, "#terms_end_date[value='2028-05-31']")
    assert has_element?(review, "#terms_rent[value='950']")

    review |> form("#conversion", terms: %{deposit: "1900"}) |> render_submit()
    tenancy = Rentals.get(Scope.demo(3), CRM.enquiry(s, item.id).tenancy_id)
    assert_redirect(review, "/rentals/#{tenancy.id}")
    assert tenancy.deposit == 190_000
    assert tenancy.agent_id == 3
    assert [^id] = tenancy.tenant_ids
    assert [%{balance: 95_000}] = Rentals.ledger(Scope.demo(3), tenancy.id).charges
    assert %{agent_id: 2, status: "open"} = Tasks.lookup(s, "enquiry:501")
    refute Inventory.public_listing(1, 403)
  end

  test "a conflict has alternatives and the old reminder stays cancelled after a time change", %{
    s: s
  } do
    attrs = %{
      enquiry_id: 501,
      starts_at: Clock.utc(~D[2027-05-06], ~T[10:00:00]),
      duration: 60,
      meeting_location: "Lobby",
      private_notes: "",
      available_from: ~T[09:00:00],
      available_until: ~T[18:00:00]
    }

    assert {:ok, b} = Viewings.book(s, attrs)
    assert {:ok, _} = Viewings.confirm(s, b.id)
    assert {:error, {:conflict, [next | _]}} = Viewings.book(s, attrs)
    refute next == attrs.starts_at

    reminder_ids =
      Communications.for_contact(s, 105)
      |> Enum.filter(&(&1.status == "scheduled" and DateTime.after?(&1.due_at, Clock.now(s))))
      |> Enum.map(& &1.id)

    assert reminder_ids != []

    revised = Map.put(attrs, :starts_at, Clock.utc(~D[2027-05-07], ~T[11:00:00]))
    assert {:ok, _} = Viewings.reschedule(s, b.id, revised)
    assert {:ok, _} = Viewings.confirm(s, b.id)
    feedback = "Garden room fits the budget"
    assert {:ok, _} = Viewings.complete(s, b.id, feedback, ~D[2027-05-08])
    assert [%{status: "completed", feedback: ^feedback}] = Viewings.for_enquiry(s, 501)
    assert [%{status: "completed", feedback: ^feedback}] = Viewings.for_contact(s, 105)
    assert Enum.any?(Tasks.for_contact(s, 105), &(&1.due_on == ~D[2027-05-08]))
    assert {:ok, _} = Demo.advance(s, 4)
    assert {:ok, _} = Demo.run(s)
    cancelled = for m <- Communications.for_contact(s, 105), m.status == "cancelled", do: m.id
    assert reminder_ids -- cancelled == []
  end

  test "one won room creates one first charge, withdraws the whole home and keeps its sibling", %{
    s: s
  } do
    assert {:ok, affected} =
             CRM.intake(1, 402, %{"name" => "Faye Yeoh", "email" => "faye@example.invalid"})

    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"status" => "won", "reason" => "Terms agreed"})
    assert {:error, _} = Conversion.activate(s, 501, %{@terms | end_date: ~D[2027-05-31]})
    assert Inventory.public_listing(1, 403)
    assert [] == Rentals.for_contact(s, 105)

    assert {:ok, tenancy} = Conversion.activate(s, 501, @terms)
    assert {:ok, ^tenancy} = Conversion.activate(s, 501, @terms)

    assert {:error, :already_converted} =
             Conversion.activate(s, 501, %{@terms | request_id: "another-term"})

    assert %{status: "open", due_on: ~D[2027-05-04]} = Tasks.lookup(s, "enquiry:#{affected.id}")
    assert CRM.enquiry(s, affected.id).next_action == "Offer another property"
    assert [%{id: tenancy_id}] = Rentals.for_contact(s, 105)
    assert tenancy.id == tenancy_id
    assert CRM.enquiry(s, 501).tenancy_id == tenancy.id
    assert "tenant" in CRM.contact(s, 105).roles
    assert [%{balance: 95_000, due_on: ~D[2027-06-01]}] = Rentals.ledger(s, tenancy.id).charges

    assert [%{kind: :overdue, amount: 180_000}] =
             Rentals.today(s, %{agent_id: nil, property_id: nil, date: Clock.today(s)})

    refute Inventory.public_listing(1, 403)
    refute Inventory.public_listing(1, 402)
    assert Inventory.public_listing(1, 404)
    refute Rentals.available?(s, 302, @terms.start_date, @terms.end_date)
    assert Rentals.available?(s, 304, @terms.start_date, @terms.end_date)

    assert {:error, :unavailable} =
             CRM.intake(1, 403, Map.new(@visitor, fn {k, v} -> {to_string(k), v} end))
  end

  test "a failure linking the tenancy rolls back the first charge, outbox and stock", %{s: s} do
    {:ok, _} = CRM.update_enquiry(s, 501, %{"status" => "won", "reason" => "Terms agreed"})
    messages = Communications.messages(s)
    charges = Repo.aggregate("charges", :count)

    # This sandbox-only constraint fails the last write, after both other contexts succeeded.
    Repo.query!("SET CONSTRAINTS ALL IMMEDIATE")

    Repo.query!(
      "ALTER TABLE enquiries ADD CONSTRAINT refuse_tenancy_link CHECK (tenancy_id IS NULL)"
    )

    assert_raise Ecto.ConstraintError, ~r/refuse_tenancy_link/, fn ->
      Conversion.activate(s, 501, @terms)
    end

    assert Repo.aggregate("charges", :count) == charges
    assert Communications.messages(s) == messages
    assert Rentals.for_contact(s, 105) == []
    assert Inventory.public_listing(1, 402)
    assert Inventory.public_listing(1, 403)
    assert is_nil(CRM.enquiry(s, 501).tenancy_id)
  end

  test "won sale withdraws the advert without reserving a tenancy", %{s: s} do
    assert {:ok, _} =
             CRM.update_enquiry(s, 502, %{
               "status" => "won",
               "agreed_value" => "575000",
               "reason" => "Sale signed"
             })

    refute Inventory.public_listing(1, 405)
    assert %{status: "won", agreed_value: 57_500_000} = CRM.enquiry(s, 502)
    assert [] == Rentals.for_contact(s, 106)
    assert Viewings.get(s, 801).status == "cancelled"
    assert {:ok, _} = Demo.advance(s, 1)
    assert {:ok, _} = Demo.run(s)
    assert [%{status: "cancelled"}] = Communications.for_contact(s, 106)
    assert {:error, _} = Conversion.activate(s, 502, @terms)
  end
end
