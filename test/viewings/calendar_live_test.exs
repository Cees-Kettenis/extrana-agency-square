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

  test "another agent cannot open private details", %{conn: conn} do
    conn = init_test_session(conn, %{"actor_id" => 2})
    assert {:error, {_, %{to: "/calendar"}}} = live(conn, "/calendar/801")
    assert {:error, {_, %{to: "/calendar"}}} = live(conn, "/calendar/bad-id")
  end
end
