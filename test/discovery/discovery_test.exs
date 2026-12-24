defmodule Square.DiscoveryTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Discovery, Inventory, Repo, Scope}
  alias Square.Discovery.Filter
  alias Square.Inventory.{Property, Listing}

  @moduletag :guest
  @key String.duplicate("k", 32)

  setup do
    %{scope: Demo.reset!(), visitor: Discovery.visitor(1, @key)}
  end

  test "save and compare on one browser only, remove and recheck availability", %{
    conn: conn,
    scope: s
  } do
    browser = conn |> get("/") |> recycle()
    {:ok, homes, _} = live(browser, "/")

    for id <- [401, 403] do
      element(homes, "#save-home-#{id}") |> render_click()
      assert has_element?(homes, "#save-home-#{id}[aria-pressed=true]")
    end

    assert has_element?(homes, "#compare-homes")
    {:ok, bookmarks, _} = live(browser, "/saved")
    assert has_element?(bookmarks, "#favourites #homes-401")
    {:ok, compare, _} = live(browser, "/compare")
    assert has_element?(compare, ".ds-comparison a[href='/visit/401']")
    assert has_element?(compare, ".ds-comparison .ds-different", "RM2,600")
    element(compare, "#choices-401") |> render_click()
    refute has_element?(compare, ".ds-comparison")
    {:ok, other, _} = live(conn, "/saved")
    refute has_element?(other, "#favourites .sq-card")
    element(bookmarks, "#save-home-401") |> render_click()
    refute has_element?(bookmarks, "#homes-401")
    assert {:ok, _} = Inventory.transition(s, 403, "withdrawn")
    refute has_element?(bookmarks, "#homes-403")
  end

  test "a saved search stays off until consent and can be withdrawn", %{conn: conn} do
    browser = conn |> get("/") |> recycle()
    {:ok, homes, _} = live(browser, "/?q=wifi")
    element(homes, "#save-search") |> render_click()
    assert has_element?(homes, "#saved-search")
    {:ok, saved, _} = live(browser, "/saved")
    assert has_element?(saved, "#saved-searches a[href='/?q=wifi']")
    assert has_element?(saved, "[id^='alerts-'][aria-pressed=false]")
    element(saved, "[id^='alerts-']") |> render_click()
    assert has_element?(saved, "[id^='alerts-'][aria-pressed=true]")
    element(saved, "[id^='alerts-']") |> render_click()
    assert has_element?(saved, "[id^='alerts-'][aria-pressed=false]")
    element(saved, "[id^='remove-search-']") |> render_click()
    refute has_element?(saved, ".ds-search")
  end

  test "only current matches trigger once and only for the agency and owner of an opted-in search",
       %{visitor: v, scope: s} do
    Repo.insert_all("agencies", [%{id: 2, name: "Other", clock: ~U[2027-05-04 01:00:00Z]}])
    second = Discovery.visitor(2, @key)
    other = Discovery.visitor(1, String.duplicate("x", 32))
    assert {:ok, _} = Inventory.transition(s, 403, "withdrawn")
    assert {:ok, q} = Discovery.save_search(v, %{"q" => "room under RM1k"})
    assert {:ok, _} = Discovery.save_search(v, %{"q" => "room under RM1k"})
    assert [_] = Discovery.saved(v, []).searches

    for v2 <- [second, other] do
      assert [] == Discovery.saved(v2, []).searches
      assert {:error, _} = Discovery.update_search(v2, q.id, "on")
    end

    assert {:error, _} = Discovery.favourite(second, 401, true)
    assert {:ok, 0} = Discovery.run(s)
    assert {:ok, _} = Discovery.update_search(v, q.id, "on")
    assert {:ok, 0} = Discovery.run(s)
    assert {:ok, _} = Inventory.transition(s, 403, "published")
    assert {:error, :forbidden} = Discovery.run(Scope.fetch(1, 2))
    assert {:ok, 1} = Discovery.run(s)
    assert {:ok, 0} = Discovery.run(s)
    assert [%{unread: [%{id: 403}]}] = Discovery.saved(v, Discovery.homes(1)).searches
    assert {:ok, _} = Discovery.update_search(v, q.id, "read")
    assert Discovery.saved(v, Discovery.homes(1)).unread == 0
    assert {:ok, _} = Inventory.transition(s, 403, "withdrawn")
    assert {:ok, 0} = Discovery.run(s)
    assert {:ok, _} = Discovery.update_search(v, q.id, "off")
    assert {:ok, _} = Inventory.transition(s, 403, "published")
    assert {:ok, 0} = Discovery.run(s)
    assert Discovery.saved(v, Discovery.homes(1)).unread == 0
  end

  test "plain-language search combines prices, beds, location, features and transaction" do
    all = Discovery.homes(1)

    assert {:ok, [%{id: 401}]} =
             Filter.apply_to(all, %{
               "q" => "Show me a furnished condo for rent with 2 bedrooms under RM2,700"
             })

    assert {:ok, [%{id: 405}]} = Filter.apply_to(all, %{"q" => "buy a bungalow below RM1.3m"})

    assert {:ok, [%{id: 404}]} =
             Filter.apply_to(all, %{"q" => "rooms in George Town under 900 with wifi"})

    assert {:ok, [%{id: 403}]} = Filter.apply_to(all, %{"q" => "room between RM900 and RM1k"})
    assert {:ok, [%{id: 404}]} = Filter.apply_to(all, %{"q" => "room under 950", "max" => "2000"})
    assert {:ok, []} = Filter.apply_to(all, %{"q" => "gate 201"})
    assert {:error, _} = Filter.apply_to(all, %{"min" => "1200", "max" => "500"})
  end

  test "a viewing request keeps the route back to saved homes or filtered listings", %{conn: conn} do
    {:ok, home, _} = live(conn, "/homes/401?from=saved")
    assert has_element?(home, "#book-visit[href='/visit/401?from=saved']")
    {:ok, visit, _} = live(conn, "/visit/401?from=saved")
    assert has_element?(visit, ".visit-home a[href='/homes/401?from=saved']")
    {:ok, filtered, _} = live(conn, "/visit/401?transaction=rent&token=ignore")
    assert has_element?(filtered, ".visit-home a[href='/homes/401?transaction=rent']")

    assert Filter.return_query(%{"at" => "401", "map" => "1", "receipt" => "ignore"}) ==
             %{"at" => 401, "map" => "1"}
  end

  test "costs recalculate exactly, only on monthly rentals and never modify the enquiry", %{
    conn: conn
  } do
    {:ok, home, _} = live(conn, "/homes/401")
    assert has_element?(home, "#book-visit[href='/visit/401']")
    assert has_element?(home, "#brochure[href='/brochure/401']")
    assert has_element?(home, "#similar-homes #similar-402")
    assert has_element?(home, "#cost-total", "RM9,100")

    form(home, "#move-in-cost", costs: %{fees: "53.02", utilities: "0", security: "1350.11"})
    |> render_change()

    assert has_element?(home, "#cost-total", "RM4,003.13")
    assert has_element?(home, "#public-enquiry input[name='enquiry[budget]'][value='2600']")
    form(home, "#move-in-cost", costs: %{fees: "-1"}) |> render_change()
    assert has_element?(home, ".ds-costs [role=alert]")
    {:ok, sale, _} = live(conn, "/homes/405")
    refute has_element?(sale, "#move-in-cost")
  end

  test "map pins group nearby homes, offer drive estimates and exclude unknown locations", %{
    conn: conn
  } do
    for {id, lat, lon} <- [{201, 5.43, 100.31}, {202, 5.42, 100.34}, {203, nil, nil}] do
      Repo.get!(Property, id)
      |> Ecto.Changeset.change(latitude: lat, longitude: lon)
      |> Repo.update!()
    end

    {:ok, homes, _} = live(conn, "/")
    element(homes, "#show-map") |> render_click()
    assert has_element?(homes, "#area-map #pin-1")
    element(homes, "#pin-1") |> render_click()
    assert has_element?(homes, "#listing-count", "3 listings")
    form(homes, "#home-filters", filter: %{near: "Gurney Drive"}) |> render_change()
    assert has_element?(homes, "#listing-count", "4 listings")
    assert has_element?(homes, "#homes-403 .ds-commute", "7 min")
    refute has_element?(homes, "#homes-405")
  end

  test "media is optional, advertises only safe links and displays multilingual text", %{
    conn: conn
  } do
    Repo.get!(Listing, 401)
    |> Ecto.Changeset.change(
      description: "Near the park",
      description_ms: "Dekat taman",
      description_zh: "靠近公园",
      video_url: "https://video.example.invalid/play",
      tour_url: "javascript:alert(1)",
      panorama_url: "/photos/abc.jpg"
    )
    |> Repo.update!()

    {:ok, home, _} = live(conn, "/homes/401")
    assert has_element?(home, "#choose-ms")
    assert has_element?(home, "#text-zh", "靠近公园")

    assert has_element?(
             home,
             ".sq-home-details a[href='https://video.example.invalid/play'][rel='noopener noreferrer']"
           )

    refute has_element?(home, ".sq-home-details a[href^='javascript']")
    assert has_element?(home, "#tour-401 canvas")
  end
end
