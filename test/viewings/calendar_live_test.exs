defmodule SquareWeb.CalendarLiveTest do
  use SquareWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  alias Square.{Demo, Viewings}

  setup do
    %{scope: Demo.reset!()}
  end

  test "week navigation, booking and a second conflicting attempt", %{conn: conn, scope: s} do
    {:ok, week, _} = live(conn, "/calendar")
    assert has_element?(week, "#viewing-week #appointment-801")
    week |> element("a[aria-label='Next week']") |> render_click()
    refute has_element?(week, "#appointment-801")

    {:ok, chooser, _} = live(conn, "/calendar/new")
    assert has_element?(chooser, "a[href='/calendar/new?enquiry_id=501']")

    {:ok, form_view, _} = live(conn, "/calendar/new?enquiry_id=501")
    form_view |> form("#booking-form", booking: %{private_notes: "Test note"}) |> render_submit()
    [b] = Viewings.for_enquiry(s, 501)
    assert_patch(form_view, "/calendar/#{b.id}")
    form_view |> element("#confirm-booking") |> render_click()
    assert has_element?(form_view, "#outcome-form")
    {:ok, enquiry, _} = live(conn, "/enquiries/501")
    assert has_element?(enquiry, "#open-viewing.primary[href='/calendar/#{b.id}']")
    assert has_element?(enquiry, "#book-viewing:not(.primary)")
    {:ok, other, _} = live(conn, "/calendar/new?enquiry_id=501")
    assert has_element?(other, "input#booking_time[value='11:00']")
    # The next free time is preselected. Explicitly requesting the busy time still fails.
    other |> form("#booking-form", booking: %{time: "10:00"}) |> render_submit()
    assert has_element?(other, "#available-slots")
    other |> element("#available-slots button:first-child") |> render_click()
    assert has_element?(other, "input#booking_time[value='11:00']")
    refute has_element?(other, "#available-slots")

    form_view |> element("#reschedule-booking") |> render_click()
    form_view |> form("#booking-form", booking: %{time: "11:00"}) |> render_submit()
    form_view |> element("#confirm-booking") |> render_click()

    form_view
    |> form("#outcome-form", outcome: %{feedback: "Interested in the room"})
    |> render_submit()

    assert Viewings.get(s, b.id).feedback == "Interested in the room"
    refute has_element?(form_view, "#confirm-booking")
  end

  test "booking a new customer keeps the enquiry draft and opens the time picker", %{
    conn: conn,
    scope: s
  } do
    {:ok, chooser, _} = live(conn, "/calendar/new")
    assert has_element?(chooser, "#booking-choice-502 a[href='/calendar/801']")
    path = "/enquiries?new=1&from=calendar"
    assert has_element?(chooser, "#booking-new-enquiry[href='#{path}']")
    {:ok, v, _} = live(conn, path)

    v
    |> form("#new-enquiry", enquiry: %{listing_id: "403", message: "Morning please"})
    |> render_change()

    v |> element("#switch-customer") |> render_click()
    assert has_element?(v, "#enquiry_listing_id option[value='403'][selected]")
    assert has_element?(v, "#enquiry_message", "Morning please")
    details = %{name: "Uma Lee", email: "uma@example.invalid"}
    v |> form("#new-enquiry", enquiry: details) |> render_change()
    v |> element("#switch-customer") |> render_click()
    v |> element("#switch-customer") |> render_click()
    assert has_element?(v, "#enquiry_name[value='Uma Lee']")
    v |> form("#new-enquiry") |> render_submit()
    [e | _] = Square.CRM.enquiries(s)
    assert e.contact.name == "Uma Lee" and e.message == "Morning please" and e.listing_id == 403
    assert_redirect(v, "/calendar/new?enquiry_id=#{e.id}")
    {:ok, booking, _} = live(conn, "/calendar/new?enquiry_id=#{e.id}")
    assert has_element?(booking, "#booking-form .vw-availability #booking_available_from")
    assert has_element?(booking, "#booking-form .vw-availability #booking_available_until")

    {:ok, second, _} = live(conn, path)
    second |> element("#switch-customer") |> render_click()
    second |> form("#new-enquiry", enquiry: Map.put(details, :listing_id, 403)) |> render_submit()
    [duplicate | _] = Square.CRM.enquiries(s)
    assert duplicate.pending_review
    assert_redirect(second, "/enquiries/#{duplicate.id}")
    refute Enum.any?(Viewings.choices(s), &(&1.id == duplicate.id))
  end

  test "invalid enquiry terms leave no orphan customer", %{scope: s} do
    before = Square.CRM.directory(s)

    assert {:error, _} =
             Square.CRM.create_enquiry(s, %{
               "contact_id" => "new",
               "name" => "Uma Lee",
               "email" => "uma@example.invalid",
               "listing_id" => "403",
               "source" => "Call",
               "move_in" => "2020-01-01"
             })

    assert before == Square.CRM.directory(s)
  end

  test "another agent cannot open private details", %{conn: conn} do
    conn = init_test_session(conn, %{"actor_id" => 2})
    assert {:error, {_, %{to: "/calendar"}}} = live(conn, "/calendar/801")
    assert {:error, {_, %{to: "/calendar"}}} = live(conn, "/calendar/bad-id")
  end
end
