defmodule SquareWeb.StatementsTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Rentals, Scope, Statements, CRM}

  setup do
    %{s: Demo.reset!()}
  end

  test "report uses net ledger balances from selected months and excludes private material", %{
    conn: conn,
    s: s
  } do
    {:ok, _} =
      CRM.update_owner(s, 101, %{"owner_stage" => "secured", "note" => "Do not print my note"})

    {:ok, view, _} = live(conn, "/statements/101")
    assert has_element?(view, "#owner-statement h1", "Sofia Tan")
    assert has_element?(view, "#charges td", "Pinang Court")
    refute has_element?(view, "#owner-statement", ~r/Kelvin|Daniel|Do not print|000 000|@example/)

    {:ok, p} =
      Rentals.pay(s, 601, %{
        request_id: "mayowner",
        date: ~D[2027-05-04],
        reference: "private-account",
        amount: 70000,
        method: "Cash"
      })

    assert has_element?(view, "tfoot th", "RM700")
    assert has_element?(view, "tfoot th", "RM1,100")
    refute has_element?(view, "#owner-statement", "private-account")
    {:ok, _} = Rentals.reverse(s, p.id, "Wrong record")
    assert has_element?(view, "tfoot th:last-child", "RM1,800")

    assert {:ok, %{rows: []}} =
             Statements.for_owner(s, 101, %{"from" => "2027-04", "to" => "2027-04"})

    assert {:ok, %{rows: []}} = Statements.for_owner(s, 102, %{})

    assert {:error, :invalid_period} =
             Statements.for_owner(s, 101, %{"from" => "2027-06", "to" => "2027-05"})
  end

  test "only the assigned owner and tenancy scope is visible", %{conn: conn} do
    assert {:ok, %{rows: [_]}} = Statements.for_owner(Scope.demo(2), 101, %{})
    assert {:error, :not_found} = Statements.for_owner(Scope.demo(3), 101, %{})
    assert {:error, :not_found} = Statements.for_owner(Scope.demo(2), 104, %{})

    assert {:error, {:live_redirect, %{to: "/contacts"}}} =
             conn |> init_test_session(%{"actor_id" => 3}) |> live("/statements/101")
  end
end
