defmodule SquareWeb.RentalLiveTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Rentals, Scope, Tasks}

  setup do
    {:ok, s: Demo.reset!()}
  end

  test "ledger records, previews, settles and reverses", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, "/rentals/601")
    assert has_element?(view, "#charge-701", "RM1,800")
    assert has_element?(view, "#use-rent-due[type=button]", "RM1,800")
    form(view, "#rent-payment", payment: %{amount: "700", reference: "Slip A"}) |> render_submit()
    assert has_element?(view, "#charge-701", "RM1,100")
    assert has_element?(view, "#use-rent-due", "RM1,100")
    assert has_element?(view, "#flash-info", "RM1,100")
    assert has_element?(view, "#rent-reminders", "RM1,100")

    form(view, "#rent-payment", payment: %{amount: "1100", reference: "Slip B"})
    |> render_submit()

    refute has_element?(view, "#rent-payment")
    assert has_element?(view, "#flash-info", "No rent due now")
    assert has_element?(view, "#charge-701", "Settled")
    [entry | _] = Rentals.ledger(s, 601).payments
    form(view, "#reverse-#{entry.id}", reversal: %{reason: "Duplicate slip"}) |> render_submit()
    assert has_element?(view, "#rent-payment")
    assert has_element?(view, "#rent-payments", "Duplicate slip")
  end

  test "the amount shortcut excludes the next month's rent", %{conn: conn, s: s} do
    Demo.advance(s, 25)
    assert {:ok, %{charges: 1}} = Rentals.run(s)
    {:ok, view, _} = live(conn, "/rentals/601")
    assert has_element?(view, "#use-rent-due[data-amount='1800']")

    form(view, "#rent-payment", payment: %{amount: "1800", reference: "May only"})
    |> render_submit()

    assert has_element?(view, "#flash-info", "No rent due now")
    assert has_element?(view, "#rent-payment")
    refute has_element?(view, "#use-rent-due")
    assert Rentals.ledger(s, 601).totals.future == 180_000
  end

  test "managers can preview, save, pause and resume", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, "/rentals")
    assert has_element?(view, "#tenancy-601")
    form(view, "#rent-policy", policy: %{escalate: "20"}) |> render_change()
    assert has_element?(view, "#rent-policy", "21 May 2027")
    assert Rentals.policy(s).escalate == 10
    form(view, "#rent-policy", policy: %{escalate: "20"}) |> render_submit()
    assert Rentals.policy(s).escalate == 20
    {:ok, view, _} = live(conn, "/rentals/601")
    form(view, "#pause-tenancy", pause: %{reason: "Pending dispute"}) |> render_submit()
    assert Rentals.get(s, 601).paused
    form(view, "#pause-tenancy", pause: %{reason: "Cleared"}) |> render_submit()
    refute Rentals.get(s, 601).paused
  end

  test "a reassigned review exposes a charge, never the payment controls", %{conn: conn, s: s} do
    Demo.advance(s, 7)
    Demo.run(s)
    task = Tasks.lookup(s, "charge:701")
    Tasks.change(s, task.id, {:assign, 3})
    conn = init_test_session(conn, %{"actor_id" => 3})
    {:ok, view, _} = live(conn, "/rentals/601")
    assert has_element?(view, "#review-701")
    refute has_element?(view, "#rent-payment")
    refute has_element?(view, "#rent-payments")
    form(view, "#promise-701", review: %{date: "2027-05-13"}) |> render_submit()
    assert Tasks.lookup(s, "charge:701").due_on == ~D[2027-05-14]
    assert is_nil(Rentals.ledger(Scope.demo(3), 601))
  end
end
