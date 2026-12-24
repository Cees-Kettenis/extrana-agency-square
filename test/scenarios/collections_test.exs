defmodule Square.Scenarios.CollectionsTest do
  use SquareWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Square.{Clock, Communications, Demo, Rentals, Scope, Tasks}

  setup do
    %{s: Demo.reset!()}
  end

  test "partial payment changes both Today and dispatch, day ten creates one review and final settlement closes it",
       %{conn: conn, s: s} do
    {:ok, today, _} = live(conn, "/today?kind=overdue")
    assert has_element?(today, "#metric-overdue", "RM1,800")
    assert has_element?(today, "#queue a[href='/rentals/601']")
    {:ok, ledger, _} = live(conn, "/rentals/601")

    ledger
    |> form("#rent-payment",
      payment: %{amount: "700", date: "2027-05-04", reference: "MAY-A", method: "Bank transfer"}
    )
    |> render_submit()

    assert [%{id: 701, balance: 110_000}] = Rentals.ledger(s, 601).charges
    assert has_element?(today, "#metric-overdue", "RM1,100")
    {:ok, controls, _} = live(conn, "/demo")
    assert has_element?(controls, "#preview", "RM1,100")
    controls |> element("#run") |> render_click()
    assert [notice] = delivered(s, 701)
    assert notice.body =~ "RM1,100"
    controls |> element("#advance-week") |> render_click()
    assert Clock.today(s) == ~D[2027-05-11]
    controls |> element("#run") |> render_click()
    controls |> element("#run") |> render_click()
    assert [review] = for(t <- Tasks.open(s), t.key == "charge:701", do: t)
    assert has_element?(today, "#metric-collection", "1")
    assert delivered(s, 701) == [notice]

    today |> element("#metric-collection") |> render_click()
    today |> form("#assign-#{review.id}", agent_id: "3") |> render_submit()
    assert %{agent_id: 3} = Tasks.lookup(Scope.demo(3), "charge:701")
    reviewer = init_test_session(conn, %{"actor_id" => 3})
    assert {:ok, review_page, _} = live(reviewer, "/rentals/601")
    assert has_element?(review_page, "#review-701")
    refute has_element?(review_page, "#rent-payment")
    refute Rentals.ledger(Scope.demo(3), 601)

    ledger
    |> form("#rent-payment", payment: %{amount: "1100", date: "2027-05-11", reference: "MAY-B"})
    |> render_submit()

    assert %{status: "done"} = Tasks.lookup(s, "charge:701")
    controls |> element("#advance-week") |> render_click()
    controls |> element("#run") |> render_click()
    assert Rentals.ledger(s, 601).totals.overdue == 0
    assert delivered(s, 701) == [notice]
    controls |> form("#advance", days: "14") |> render_submit()
    assert Clock.today(s) == ~D[2027-06-01]
    controls |> element("#run") |> render_click()

    assert [%{amount: 180_000, kind: :due, id: new_id}] =
             Rentals.today(s, %{date: Clock.today(s), agent_id: nil, property_id: nil})

    refute new_id == 701
    assert [_] = delivered(s, new_id)
    assert delivered(s, 701) == [notice]
  end

  test "paying before escalation cancels pending work and a retried receipt cannot fund a later month",
       %{s: s, conn: conn} do
    attrs = payment(s, "MAY-FULL", 180_000)
    assert {:ok, _} = Rentals.pay(s, 601, attrs)
    {:ok, activity, _} = live(conn, "/activity")
    assert has_element?(activity, "#history", "MAY-FULL")
    activity |> element("a[href='/activity?kind=prevented']") |> render_click()

    for msg <- Communications.for_contact(s, 104) do
      assert msg.status == "cancelled"
      assert has_element?(activity, "a[href='/messages?tab=outbox#message-#{msg.id}']")
    end

    {:ok, agent, _} =
      live(init_test_session(conn, %{"actor_id" => 3}), "/activity?kind=prevented")

    refute has_element?(agent, "#history")
    refute has_element?(agent, "main", "Kelvin Ong")
    assert {:ok, _} = Demo.advance(s, 28)
    assert {:ok, _} = Demo.run(s)
    assert {:error, _} = Rentals.pay(s, 601, attrs)
    assert [] == delivered(s, 701)
    refute Tasks.lookup(s, "charge:701")
    assert %{overdue: 0, due: 180_000} = Rentals.ledger(s, 601).totals

    assert Enum.any?(Communications.messages(s), fn m ->
             m.source_type == "charge" and m.source_id == 701 and m.status == "cancelled"
           end)
  end

  test "owner consent can change after approval and both exclusions remain visible", %{
    s: s,
    conn: conn
  } do
    {:ok, compose, _} = live(conn, "/messages")
    compose |> form("#compose-form", draft: %{segment: "owner"}) |> render_submit()
    assert has_element?(compose, "#broadcast-preview", "2 eligible")
    assert has_element?(compose, "#broadcast-preview", "1 excluded")
    assert has_element?(compose, "#recipient-101", "Sofia Tan")
    assert has_element?(compose, "#recipient-102", "Daniel Lau")
    assert has_element?(compose, "#recipient-103", "missing")
    assert [] == Enum.filter(Communications.messages(s), &(&1.purpose == "marketing"))

    compose |> element("#approve-broadcast") |> render_click()
    assert has_element?(compose, "#outbox")
    {:ok, permissions, _} = live(conn, "/messages?tab=permissions")
    assert has_element?(permissions, "#withdraw-102")
    permissions |> form("#permission-102", decision: %{source: "Phone call"}) |> render_submit()
    assert has_element?(permissions, "#grant-102")
    assert {:ok, _} = Demo.run(s)
    assert {:ok, _} = Demo.run(s)

    owners =
      Communications.messages(s)
      |> Enum.filter(&(&1.purpose == "marketing"))
      |> Enum.sort_by(& &1.recipient_id)

    assert [
             %{recipient_id: 101, status: "sent"},
             %{recipient_id: 102, status: "skipped"} = withdrawn,
             %{recipient_id: 103, status: "skipped"} = missing
           ] = owners

    assert String.downcase(withdrawn.reason) =~ "withdrawn"
    assert String.downcase(missing.reason) =~ "missing"
    {:ok, view, _} = live(conn, "/messages?tab=outbox")

    for message <- [withdrawn, missing] do
      assert has_element?(view, "#message-#{message.id}", message.reason)
    end
  end

  defp payment(s, key, amount),
    do: %{
      request_id: key,
      reference: key,
      amount: amount,
      date: Clock.today(s),
      method: "Bank transfer"
    }

  defp delivered(s, id) do
    Enum.filter(
      Communications.messages(s),
      &(&1.source_type == "charge" and &1.source_id == id and &1.status == "sent")
    )
  end
end
