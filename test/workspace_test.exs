defmodule SquareWeb.WorkspaceTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{CRM, Demo, Scope, Inventory}

  setup do
    %{s: Demo.reset!()}
  end

  test "handed-over work is filterable without extra inventory access", %{s: s, conn: conn} do
    {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    refute Inventory.get(Scope.demo(3), 403)

    {:ok, view, _} =
      conn |> init_test_session(%{"actor_id" => 3}) |> live("/today?property_id=202")

    assert has_element?(
             view,
             "#today-filters [name=property_id] option[selected][value='202']",
             "Fern House"
           )

    assert has_element?(view, "#queue a[href='/enquiries/501']")
    refute has_element?(view, "#queue a[href='/calendar/801']")
  end

  test "scoped search and activity links", %{conn: conn} do
    {:ok, manager, _} = live(conn, "/activity?kind=handled")
    assert has_element?(manager, "#history > div")
    assert has_element?(manager, "a[href='/enquiries/502']")
    agent = init_test_session(conn, %{"actor_id" => 2})
    {:ok, view, _} = live(agent, "/activity?kind=handled")
    refute has_element?(view, "#history")
    refute has_element?(view, "a[href='/enquiries/502']")
    {:ok, results, _} = live(agent, "/search?q=Kelvin")
    assert has_element?(results, "a[href='/rentals/601']")
    {:ok, other, _} = live(agent, "/search?q=Adrian")
    refute has_element?(other, "#results a")
    assert has_element?(other, "#global-search input[name=q][value=Adrian]")
    assert has_element?(other, "#search-actions a[href='/enquiries?new=1']")
    assert has_element?(other, "#clear-search[href='/search']")
  end

  test "viewing outcomes remain on the day recorded after leaving the upcoming queue", %{
    conn: conn,
    s: s
  } do
    assert {:ok, _} = Square.Viewings.complete(s, 801, "Discuss the sale terms")
    {:ok, view, _} = live(conn, "/today")

    assert has_element?(
             view,
             "#viewing-outcomes a[href='/calendar/801']",
             "Discuss the sale terms"
           )

    refute has_element?(view, "#queue a[href='/calendar/801']")
    {:ok, other, _} = live(conn, "/today?agent_id=2")
    refute has_element?(other, "#viewing-outcomes")
  end

  test "conversion rechecks co-tenants and keeps the applicant as the primary tenant", %{s: s} do
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"status" => "won", "reason" => "Agreed"})

    terms = %{
      request_id: "co-tenancy",
      start_date: ~D[2027-06-01],
      end_date: ~D[2028-05-31],
      rent: 95000,
      deposit: 190_000,
      billing_day: 1
    }

    assert {:error, _} = Square.Conversion.activate(s, 501, Map.put(terms, :co_tenant_ids, [103]))
    assert {:ok, t} = Square.Conversion.activate(s, 501, Map.put(terms, :co_tenant_ids, [104]))
    assert Square.Rentals.get(s, t.id).tenant_ids == [105, 104]
    assert [_] = Square.Rentals.ledger(s, t.id).charges
  end
end
