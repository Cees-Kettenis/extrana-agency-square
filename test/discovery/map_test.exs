defmodule SquareWeb.ListingMapTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Repo}
  alias Square.Inventory.{Property, Listing}

  setup do
    Demo.reset!()
    :ok
  end

  test "maps expose only area coordinates and omit missing locations", %{conn: conn} do
    property = Repo.get!(Property, 201)
    Repo.update!(Ecto.Changeset.change(property, latitude: 5.44117, longitude: 100.31319))
    {:ok, home, _} = live(conn, "/homes/401")
    assert has_element?(home, "#home-map[data-points='[[5.44,100.31]]']")
    {:ok, results, _} = live(conn, "/?map=1")
    points = points(results)
    pin = Enum.find(points, &(&1["lat"] == 5.44))
    assert %{"label" => "Gurney Drive (1)", "lng" => 100.31} = pin
    assert Enum.sort(Map.keys(pin)) == ~w(id label lat lng)
    refute has_element?(results, "#results-map[data-points*='5.44117']")

    Repo.update!(Ecto.Changeset.change(property, latitude: nil, longitude: nil))
    send(home.pid, :changed)
    send(results.pid, :changed)
    refute has_element?(home, "#home-area")
    assert length(points(results)) == length(points) - 1
    assert has_element?(results, "#homes-401")
  end

  test "selected area survives renumbering and falls back when its listing disappears", %{
    conn: conn
  } do
    {:ok, results, _} = live(conn, "/?map=1&at=401")
    assert has_element?(results, "#pin-2[aria-pressed=true]")
    refute has_element?(results, "#homes-405")
    Repo.update!(Ecto.Changeset.change(Repo.get!(Property, 202), latitude: nil, longitude: nil))
    send(results.pid, :changed)
    assert has_element?(results, "#pin-1[aria-pressed=true]", "Gurney Drive")
    Repo.update!(Ecto.Changeset.change(Repo.get!(Listing, 401), status: "withdrawn"))
    send(results.pid, :changed)
    refute has_element?(results, "#homes-401")
    refute has_element?(results, "#area-map [aria-pressed=true]")
    assert has_element?(results, "#homes-405")
  end

  defp points(view) do
    view
    |> element("#results-map")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#results-map")
    |> LazyHTML.attribute("data-points")
    |> hd()
    |> Jason.decode!()
  end
end
