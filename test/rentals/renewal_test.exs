defmodule SquareWeb.RenewalTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Communications, Demo, Rentals, Scope}

  setup do
    %{s: Demo.reset!()}
  end

  test "renewal flags change at local 90, 60 and 30 day boundaries", %{s: s, conn: conn} do
    Demo.advance(s, 271)
    refute Rentals.renewal(s, 601)

    for {days, window} <- [{1, 90}, {29, 90}, {1, 60}, {29, 60}, {1, 30}, {30, 30}] do
      Demo.advance(s, days)
      assert %{window: ^window} = Rentals.renewal(s, 601)
      assert [%{window: ^window}] = Rentals.portfolio(s)
    end

    {:ok, view, _} = live(conn, "/rentals")
    assert has_element?(view, "#tenancy-601", "30-day renewal")
    Demo.advance(s, 1)
    refute Rentals.renewal(s, 601)
    assert {:error, _} = Rentals.interest(s, 601, "interested")
  end

  test "the agent records a response and linked proposal without changing occupancy or rent", %{
    s: s,
    conn: conn
  } do
    Demo.advance(s, 272)
    t = Rentals.get(s, 601)
    original = Rentals.ledger(s, 601)
    notices = Communications.messages(s)
    assert {:error, _} = Rentals.interest(Scope.demo(3), 601, "interested")
    refute Rentals.renewal(%{s | agency_id: 22}, 601)
    conn = init_test_session(conn, %{"actor_id" => 2})
    {:ok, view, _} = live(conn, "/rentals/601")
    assert has_element?(view, "#renewal", "90-day review")
    form(view, "#renewal-interest", interest: %{status: "declined"}) |> render_submit()
    refute has_element?(view, "#renewal-proposal")
    assert Rentals.renewal(s, 601).record.status == "declined"
    assert {:error, _} = Rentals.propose(s, 601, %{end_date: ~D[2029-04-30], rent: 195_000})
    form(view, "#renewal-interest", interest: %{status: "interested"}) |> render_submit()
    form(view, "#renewal-proposal", proposal: %{rent: "1950"}) |> render_submit()
    assert has_element?(view, "#proposed-term", "RM1,950")

    assert %{
             record: %{
               status: "proposed",
               start_date: ~D[2028-05-01],
               end_date: ~D[2029-04-30],
               rent: 195_000
             }
           } = Rentals.renewal(s, 601)

    assert {:error, _} = Rentals.propose(s, 601, %{end_date: ~D[2029-04-30], rent: 195_000})
    assert {:error, _} = Rentals.interest(s, 601, "declined")
    assert [^t] = Rentals.list(s)
    assert original == Rentals.ledger(s, 601)
    assert notices == Communications.messages(s)
    assert Rentals.available?(s, 306, ~D[2028-05-01], ~D[2029-04-30])
  end

  test "a later active reservation blocks the proposed term", %{s: s} do
    Demo.advance(s, 272)
    assert {:ok, _} = Rentals.interest(s, 601, "interested")

    assert {:ok, _} =
             Rentals.activate(s, %{
               request_id: "next",
               agent_id: 2,
               space_id: 306,
               owner_id: 101,
               tenant_ids: [105],
               start_date: ~D[2028-07-01],
               end_date: ~D[2028-10-01],
               rent: 215_000,
               deposit: 0,
               billing_day: 1
             })

    assert {:error, _} = Rentals.propose(s, 601, %{end_date: ~D[2028-04-30], rent: 215_000})
    assert {:error, _} = Rentals.propose(s, 601, %{end_date: ~D[2028-06-30], rent: 0})
    assert {:error, reason} = Rentals.propose(s, 601, %{end_date: ~D[2028-07-01], rent: 215_000})
    assert reason =~ "overlaps"
    assert {:ok, _} = Rentals.propose(s, 601, %{end_date: ~D[2028-06-30], rent: 215_000})
  end

  test "owner statement data is limited to assigned tenancies and supplied owner", %{s: s} do
    assert [{%{id: 601}, %{id: 701, balance: 180_000}}] = Rentals.owner_charges(s, 101)
    assert [] == Rentals.owner_charges(Scope.demo(3), 101)
    assert [] == Rentals.owner_charges(s, 102)
  end
end
