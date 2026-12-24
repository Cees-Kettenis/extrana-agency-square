defmodule Square.AppointmentsTest do
  use SquareWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Square.{Appointments, Clock, CRM, Demo, Repo, Scope, Viewings}
  alias Square.Appointments.{Feed, Planner, Request}

  @day ~D[2027-05-05]
  @guest %{"name" => "Guest Planner", "email" => "guest-planner@example.invalid"}

  setup do
    s = Demo.reset!()
    {:ok, %{choices: [at, next | _]}} = Appointments.options({:listing, 403}, @day)
    %{s: s, at: at, next: next, token: Appointments.new_token()}
  end

  test "a stale slot or repeated form never creates another lead", %{
    s: s,
    at: at,
    next: next,
    token: token
  } do
    count = length(CRM.enquiries(s))
    assert {:error, _} = Appointments.request(403, at, %{"name" => "No details"}, token)
    assert {:ok, ^token} = Appointments.request(403, at, @guest, token)
    assert {:error, :taken} = Appointments.request(403, next, @guest, token)
    assert {:error, :taken} = Appointments.request(403, at, @guest, Appointments.new_token())
    assert length(CRM.enquiries(s)) == count + 1
    [r] = Repo.all(Request)
    assert r.token_hash == Appointments.digest(token)

    assert [%{contact_id: c, status: "proposed", starts_at: ^at}] =
             Viewings.for_enquiry(s, r.enquiry_id)

    assert CRM.enquiry(s, r.enquiry_id).contact_id == c

    assert {:error, :unavailable} =
             Appointments.options({:request, Appointments.new_token()}, @day)

    assert {:ok, _} = Demo.advance(s, 61)
    assert {:error, :unavailable} = Appointments.options({:request, token}, @day)
  end

  @tag :guest
  test "guest requests, moves and cancels a viewing without a staff session", %{
    conn: conn,
    s: s,
    at: at,
    next: next
  } do
    {:ok, view, _} = live(conn, "/visit/403")
    assert has_element?(view, "#viewing-date")
    data = Map.put(@guest, "at", DateTime.to_iso8601(at))
    redirect = view |> form("#request-viewing", guest: data) |> render_submit()
    {:ok, receipt, _} = follow_redirect(redirect, conn)
    assert has_element?(receipt, "#move-visit")
    refute has_element?(receipt, "#guest_name")
    [r] = Repo.all(Request)
    assert {:ok, _} = Viewings.confirm(s, r.booking_id)
    receipt |> element("#move-visit") |> render_click()

    receipt
    |> form("#request-viewing", guest: %{at: DateTime.to_iso8601(next)})
    |> render_submit()

    assert %{starts_at: ^next, status: "rescheduled"} = Viewings.get(s, r.booking_id)
    receipt |> element("#cancel-visit") |> render_click()
    assert Viewings.get(s, r.booking_id).status == "cancelled"
    refute has_element?(receipt, "#move-visit")
    refute has_element?(receipt, "#cancel-visit")
  end

  @tag :guest
  test "withdrawing the listing invalidates an open form and blocks stale requests", %{
    conn: conn,
    s: s,
    at: at,
    token: token
  } do
    {:ok, view, _} = live(conn, "/visit/403")
    assert has_element?(view, "#request-viewing")
    assert {:ok, _} = Square.Inventory.transition(s, 403, "withdrawn")
    Square.Activity.notify(s)
    assert has_element?(view, "#visit-unavailable")
    refute has_element?(view, "#request-viewing")
    assert {:error, :unavailable} = Appointments.request(403, at, @guest, token)
    assert [] = Repo.all(Request)
    assert redirected_to(get(conn, "/calendar.ics")) == "/login"
    assert get(conn, "/calendar-feed/#{token}").status == 404
  end

  test "stale links cannot cancel changed bookings", %{s: s, at: at, token: token} do
    {:ok, _} = Appointments.request(403, at, @guest, token)
    {:ok, %{version: version}} = Appointments.options({:request, token}, @day)
    [r] = Repo.all(Request)
    {:ok, _} = Viewings.confirm(s, r.booking_id)
    assert {:error, :changed} = Appointments.change(token, version, :cancel)
    assert Viewings.get(s, r.booking_id).status == "confirmed"
  end

  test "possible contact matches stay private, preserve the preference and require review", %{
    s: s,
    at: at,
    token: token,
    conn: conn
  } do
    contact = CRM.contact(s, 105)
    guest = %{"name" => "Another name", "phone" => contact.phone, "email" => contact.email}
    assert {:ok, ^token} = Appointments.request(403, at, guest, token)
    [r] = Repo.all(Request)
    assert is_nil(r.booking_id)
    assert CRM.enquiry(s, r.enquiry_id).pending_review
    assert Appointments.requested_time(s, r.enquiry_id) == at
    assert Appointments.requested_time(Scope.demo(3), r.enquiry_id) == nil
    assert {:ok, %{state: :requested, home: home}} = Appointments.options({:request, token}, @day)
    refute Map.has_key?(home, :agent_id)
    {:ok, receipt, _} = live(conn, "/appointments/#{token}")
    refute has_element?(receipt, ".visit-page", contact.name)
    assert {:ok, _} = CRM.review(s, r.enquiry_id, "105")
    {:ok, staff, _} = live(conn, "/calendar/new?enquiry_id=#{r.enquiry_id}")
    time = Calendar.strftime(Clock.local(at), "%H:%M")
    assert has_element?(staff, "#booking_time[value='#{time}']")
    staff |> form("#booking-form") |> render_submit()
    [b] = Viewings.for_enquiry(s, r.enquiry_id)
    assert_patch(staff, "/calendar/#{b.id}")
    assert b.starts_at == at and b.contact_id == 105
    assert Repo.get!(Request, r.id).booking_id == b.id
    {:ok, _} = Viewings.confirm(s, b.id)
    assert {:ok, %{state: :confirmed}} = Appointments.options({:request, token}, @day)
  end

  test "a provisional slot looks busy and a stale staff form cannot revive a cancelled request",
       %{s: s, at: at, token: token} do
    guest = %{"name" => "Other guest", "phone" => CRM.contact(s, 105).phone}
    assert {:ok, _} = Appointments.request(403, at, guest, token)
    [r] = Repo.all(Request)
    assert is_nil(r.booking_id)
    {:ok, %{choices: slots}} = Appointments.options({:listing, 403}, @day)
    refute at in slots
    {:ok, _} = CRM.review(s, r.enquiry_id, "105")
    {:ok, %{version: version}} = Appointments.options({:request, token}, @day)
    assert {:ok, :cancelled} = Appointments.change(token, version, :cancel)
    {:ok, %{choices: slots}} = Appointments.options({:listing, 403}, @day)
    assert at in slots

    assert {:error, :changed_request} =
             Viewings.book(s, %{enquiry_id: r.enquiry_id, requested: at})

    assert [] = Viewings.for_enquiry(s, r.enquiry_id)
  end

  test "personal calendar feed is revocable, time-only and scoped to the current agency", %{
    conn: conn,
    s: s
  } do
    agent = Scope.demo(3)
    b = Viewings.get(agent, 801)
    {:ok, token} = Feed.set(agent, :issue)

    calendar =
      conn
      |> put_req_header("accept", "text/calendar")
      |> get("/calendar-feed/#{token}")
      |> response(200)

    assert calendar =~ "BEGIN:VEVENT"
    assert calendar =~ "SUMMARY:Viewing\r\n"
    refute calendar =~ Viewings.details(agent, b).property
    refute calendar =~ Viewings.details(agent, b).customer
    assert Feed.render(agent, :download) =~ Viewings.details(agent, b).property
    refute Feed.render(Scope.demo(2), :download) =~ "BEGIN:VEVENT"
    {:ok, _} = Viewings.cancel(s, 801)
    assert Feed.subscription(token) =~ "STATUS:CANCELLED"
    {:ok, _} = Feed.set(agent, :revoke)
    assert is_nil(Feed.subscription(token))

    Repo.insert_all("agencies", [%{id: 2201, name: "Unrelated", clock: Clock.now(s), demo: false}])

    Repo.insert_all("actors", [%{id: 2202, agency_id: 2201, name: "Unrelated", role: "agent"}])
    other = Scope.fetch(2201, 2202)
    assert [] = Planner.routes(other, @day)
    {:ok, other_token} = Feed.set(other, :issue)
    assert is_nil(Feed.subscription(other_token))
    {:ok, expiring} = Feed.set(agent, :issue)
    {:ok, _} = Demo.advance(s, 91)
    assert is_nil(Feed.subscription(expiring))
  end

  test "calendar links, day navigation and staff download", %{conn: conn} do
    conn = init_test_session(conn, %{"actor_id" => 3})
    {:ok, calendar, _} = live(conn, "/calendar")
    assert has_element?(calendar, "#day-planner")
    calendar |> element("#issue-calendar-link") |> render_click()
    assert has_element?(calendar, "#calendar-url")
    calendar |> element("#revoke-calendar-link") |> render_click()
    refute has_element?(calendar, "#calendar-url")
    assert get(conn, "/calendar.ics") |> response(200) =~ "BEGIN:VEVENT"
    {:ok, plan, _} = live(conn, "/planner")
    assert has_element?(plan, "#stop-801")
    plan |> form("#planner-date", plan: %{date: "2027-05-06"}) |> render_change()
    assert has_element?(plan, "#no-stops")
    refute has_element?(plan, "#stop-801")
  end

  test "route suggestions keep the first stop and require map evidence of a shorter trip" do
    first = %{lat: 5.42, lon: 100.3}
    far = %{lat: 5.30, lon: 100.2}
    near = %{lat: 5.41, lon: 100.31}
    assert [^first, ^near, ^far] = Planner.suggest([first, far, near])
    assert [] = Planner.suggest([first, near, far])
    assert [] = Planner.suggest([first, far, %{near | lat: nil}])
  end
end
