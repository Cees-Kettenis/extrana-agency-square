defmodule Square.InventoryTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{CRM, Demo, Inventory, Scope}

  setup do
    s = Demo.base!()
    CRM.seed!(s)
    Inventory.seed!(s)
    %{scope: s}
  end

  test "room blocks only itself and the whole, sale removes stock", %{scope: s} do
    assert [302, 303, 304] == Inventory.conflicting_spaces(s, 302)
    assert [302, 303] == Inventory.conflicting_spaces(s, 303)
    assert {:ok, [402, 403]} = Inventory.withdraw(s, 303, "rent", ~D[2027-06-01], ~D[2028-05-31])
    assert [401, 404, 405] == Enum.map(Inventory.published(1), & &1.id)
    assert {:ok, [405]} = Inventory.withdraw(s, 305, "sale", nil, nil)
    assert {:error, _} = Inventory.transition(s, 405, "published")
    assert nil == Inventory.public_listing(1, 405)
  end

  test "public detail excludes internal fields and an unavailable listing rejects pending forms",
       %{scope: s, conn: conn} do
    l = Inventory.get(s, 403)
    summary = Inventory.public_listing(1, l.id)
    refute Map.has_key?(summary, :owner_id)
    refute Map.has_key?(summary, :notes)
    {:ok, view, _} = live(conn, "/homes/403")
    assert has_element?(view, "#public-enquiry")

    for private <- [
          l.space.property.address,
          l.space.property.access_notes,
          l.notes,
          CRM.contact(s, l.space.property.owner_id).name
        ] do
      refute has_element?(view, "main", private)
    end

    assert {:ok, _} = Inventory.transition(s, 403, "withdrawn")

    assert {:error, :unavailable} =
             CRM.intake(1, 403, %{"name" => "Una", "email" => "u@example.invalid"})

    render_submit(view, "enquire", %{
      "enquiry" => %{"name" => "Una", "email" => "u@example.invalid"}
    })

    assert has_element?(view, "#listing-unavailable")
    refute has_element?(view, "#public-enquiry")
    assert nil == Inventory.public_listing(1, "x")
  end

  test "filtering works on all public criteria and accepts a fresh enquiry", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")
    assert has_element?(view, "#homes-405")

    form(view, "#home-filters",
      filter: %{
        area: "George Town",
        min: "900",
        max: "1100",
        transaction: "rent",
        property_type: "Terrace"
      }
    )
    |> render_change()

    assert has_element?(view, "#homes-403")
    refute has_element?(view, "#homes-404")
    refute has_element?(view, "#homes-405")
    {:ok, view, _} = live(conn, "/homes/403")

    form(view, "#public-enquiry",
      enquiry: %{
        name: "Test renter",
        email: "renter@demo.invalid",
        message: "Is Friday possible?"
      }
    )
    |> render_submit()

    assert has_element?(view, "#enquiry-received")
  end

  test "guests can find and compare rooms, then return to the same results", %{conn: conn} do
    {:ok, results, _} = live(conn, "/")

    results
    |> form("#home-filters", filter: %{q: "George Town wifi", space_type: "room", sort: "low"})
    |> render_change()

    assert has_element?(results, "#listing-count", "2 listings")
    assert has_element?(results, "#homes-404:first-child .sq-highlights", "Wi-Fi")
    assert has_element?(results, "#homes-403:last-child")
    refute has_element?(results, "#homes-402")

    {:ok, detail, _} = results |> element("#homes-404") |> render_click() |> follow_redirect(conn)
    assert has_element?(detail, "#public-enquiry")

    {:ok, back, _} =
      detail |> element("#back-to-results") |> render_click() |> follow_redirect(conn)

    assert has_element?(back, "#filter_q[value='George Town wifi']")
    assert has_element?(back, "#homes-404:first-child")
    back |> element("#clear-filters") |> render_click()
    assert has_element?(back, "#listing-count", "5 listings")
  end

  test "public search uses published facts, excludes internal notes and allows recovery", %{
    conn: conn
  } do
    {:ok, results, _} = live(conn, "/?q=commission")
    assert has_element?(results, "#listing-count", "0 listings")
    refute has_element?(results, "#portfolio .sq-card")
    results |> element(".sq-empty a") |> render_click()
    results |> form("#home-filters", filter: %{q: "Pool", space_type: "whole"}) |> render_change()
    assert has_element?(results, "#homes-401 .sq-highlights", "Pool")
    refute has_element?(results, "#homes-402")
  end

  test "staff create, review, edit, publish, withdraw and archive", %{conn: conn, scope: s} do
    {:ok, view, _} = live(conn, "/listings/new?owner_id=101")

    form(view, "#listing-editor",
      listing: %{
        name: "Orchid Point",
        agent_id: 2,
        address: "7, Jalan Orchid",
        area: "Jelutong",
        price: "1200",
        title: "Orchid Point flat",
        photos: [hd(Inventory.photo_library())]
      }
    )
    |> render_submit()

    {path, _} = assert_redirect(view)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#mark-published")
    {:ok, preview, _} = live(conn, path <> "/preview")
    assert has_element?(preview, ".sq-hero")
    {:ok, edit, _} = live(conn, path <> "/edit")
    edit |> form("#listing-editor", listing: %{price: "1300.50"}) |> render_submit()
    assert_redirect(edit, path)
    {:ok, view, _} = live(conn, path)
    view |> element("#mark-published") |> render_click()
    listing = List.last(Inventory.list(s))
    assert Inventory.public_listing(1, listing.id).price == 130_050
    view |> element("#mark-withdrawn") |> render_click()
    view |> element("#mark-archived") |> render_click()
    assert Inventory.get(s, listing.id).status == "archived"
    refute Inventory.public_listing(1, listing.id)
  end

  test "only an assigned agent can change their listing and cross-agency access is empty", %{
    scope: s,
    conn: conn
  } do
    a = Scope.demo(3)
    refute Inventory.get(a, 403)
    assert {:error, :not_found} = Inventory.transition(a, 403, "withdrawn")
    refute Inventory.space(%{s | agency_id: 999}, 303)
    refute Inventory.public_listing(999, 403)
    conn = Plug.Test.init_test_session(conn, %{"actor_id" => 3})
    {:ok, view, _} = live(conn, "/listings/403")
    refute has_element?(view, "#mark-withdrawn")
    refute has_element?(view, ".sq-info")
  end

  defp advert(space) do
    %{
      "space" => space,
      "agent_id" => "2",
      "transaction" => "rent",
      "title" => "Light and airy room",
      "price" => "720.50",
      "period" => "month",
      "photos" => ["/images/homes/garden.jpg"],
      "available_from" => "2027-05-04"
    }
  end

  test "one advertisement per space and transaction, room identity independent of its advertisements",
       %{scope: s} do
    assert {:ok, duplicate} = Inventory.save(s, nil, advert("303"))
    assert {:error, _} = Inventory.transition(s, duplicate.id, "published")
    assert {:ok, _} = Inventory.transition(s, 403, "withdrawn")
    assert {:ok, _} = Inventory.transition(s, duplicate.id, "published")
    assert Inventory.public_listing(1, duplicate.id).space_id == 303
    room = Map.put(advert("room:202"), "room_name", "Loft")
    assert {:ok, extra} = Inventory.save(s, nil, room)
    assert {:error, _} = Inventory.save(s, nil, Map.put(room, "room_name", "LOFT"))
    assert [302, extra.space_id] == Inventory.conflicting_spaces(s, extra.space_id)
    assert {:error, _} = Inventory.save(Scope.demo(3), nil, room)
    refute Inventory.public_listing(1, extra.id)
  end

  test "an occupied property can be advertised for a date after the current term", %{scope: s} do
    Square.Rentals.seed!(s)
    assert {:ok, current} = Inventory.save(s, nil, advert("306"))
    assert {:error, _} = Inventory.transition(s, current.id, "published")

    assert {:ok, future} =
             Inventory.save(s, nil, Map.put(advert("306"), "available_from", "2028-05-01"))

    assert {:ok, _} = Inventory.transition(s, future.id, "published")
    assert Inventory.public_listing(1, future.id).available_from == ~D[2028-05-01]
  end

  test "gallery cover and space survive an edit, remote images are rejected", %{
    conn: conn,
    scope: s
  } do
    photos = Inventory.get(s, 403).photos
    {:ok, edit, _} = live(conn, "/listings/403/edit")

    edit
    |> form("#listing-editor", listing: %{title: "Garden room, Fern House"})
    |> render_submit()

    assert_redirect(edit, "/listings/403")
    assert %{photos: ^photos, space_id: 303} = Inventory.public_listing(1, 403)

    assert {:error, _} =
             Inventory.save(
               s,
               nil,
               Map.put(advert("303"), "photos", ["https://outside.invalid/p.jpg"])
             )
  end
end
