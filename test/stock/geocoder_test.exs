defmodule Square.Stock.GeocoderTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Inventory}
  alias Square.Stock.{Autosave, Geocoder}

  @address "Unit A-9, Skyridge Garden, 11200 Tanjung Bungah, Penang"

  test "addresses resolve near the expected town in every state and federal territory" do
    for {address, state, lat, lon} <- [
          {"Jalan Wong Ah Fook, 80000 Johor Bahru", "Johor", 1.46, 103.76},
          {"Jalan Putra, Alor Setar, Kedah", "Kedah", 6.12, 100.37},
          {"Jalan Temenggong, 15000 Kota Bharu", "Kelantan", 6.13, 102.24},
          {"Jalan Hang Jebat, 75200 Malacca", "Melaka", 2.20, 102.25},
          {"Jalan Dato Bandar Tunggal, Seremban, N. Sembilan", "Negeri Sembilan", 2.72, 101.94},
          {"Jalan Besar, 25000 Kuantan, Pahang", "Pahang", 3.80, 103.33},
          {"Lebuh Chulia, George Town, Penang", "Pulau Pinang", 5.42, 100.34},
          {"Jalan Sultan Idris Shah, Ipoh, Perak", "Perak", 4.60, 101.08},
          {"Jalan Bukit Lagi, 01000 Kangar", "Perlis", 6.44, 100.20},
          {"Persiaran Masjid, Shah Alam, Selangor", "Selangor", 3.08, 101.52},
          {"Jalan Sultan Zainal Abidin, Kuala Terengganu", "Terengganu", 5.33, 103.15},
          {"Jln. Gaya, 88000 Kota Kinabalu, Sabah", "Sabah", 5.98, 116.08},
          {"Main Bazaar, Kuching, Sarawak", "Sarawak", 1.56, 110.35},
          {"Jalan Perak, 50450 W.P. Kuala Lumpur, Malaysia", "Kuala Lumpur", 3.15, 101.71},
          {"Jalan Merdeka, 87000 Labuan", "Labuan", 5.28, 115.24},
          {"Persiaran Perdana, Wilayah Persekutuan Putrajaya", "Putrajaya", 2.92, 101.68}
        ] do
      assert {:ok, %{state: ^state} = pin} = Geocoder.locate(address)
      assert_in_delta pin.latitude, lat, 0.04, address
      assert_in_delta pin.longitude, lon, 0.04, address
    end
  end

  test "a shared postcode needs a locality and a generic street prefix is never a location" do
    assert :ambiguous == Geocoder.locate("53100")
    assert {:ok, %{state: "Selangor"}} = Geocoder.locate("53100 Gombak, Selangor")
    assert {:ok, %{state: "Kuala Lumpur"}} = Geocoder.locate("53100 Kuala Lumpur")
    assert :unknown == Geocoder.locate("Jalan")
    assert {:ok, %{name: "Alor Setar"}} = Geocoder.locate("Jalan Pekan Melayu, Alor Setar, Kedah")
  end

  test "disambiguates one street name across states with a town, state or postcode" do
    assert :ambiguous == Geocoder.locate("16, Jalan Perak")
    assert :ambiguous == Geocoder.locate("16 Jalan Perak", "Kuala Lumpur")

    for {address, area} <- [
          {"Jalan Perak, 50450", ""},
          {"16 Jalan Perak", "50450 Kuala Lumpur"},
          {"Jalan Perak，50450 吉隆坡", ""},
          {"Jln Perak KL", "50450"}
        ] do
      assert {:ok, %{name: "Jalan Perak", state: "Kuala Lumpur"} = pin} =
               Geocoder.locate(address, area)

      assert_in_delta pin.latitude, 3.15, 0.02
      assert_in_delta pin.longitude, 101.71, 0.02
    end

    assert {:ok, %{state: "Pulau Pinang"} = pin} =
             Geocoder.locate("16, Jalan Perak", "George Town")

    assert_in_delta pin.latitude, 5.41, 0.02
    assert_in_delta pin.longitude, 100.32, 0.02
  end

  test "local building, road aliases and mainland streets map to rounded points" do
    assert {:ok, %{name: "Skyridge Garden", latitude: 5.45, longitude: 100.3}} =
             Geocoder.locate(@address)

    for address <- ["17, Lebuh Chulia", "17 CHULIA STREET, George Town", "No. 18 Lbh Chulia"] do
      assert {:ok, %{latitude: 5.42, longitude: longitude}} = Geocoder.locate(address)
      assert longitude in [100.33, 100.34]
    end

    assert {:ok, %{latitude: 5.33, longitude: 100.31}} = Geocoder.locate("皇后湾广场，峇六拜")
    assert {:ok, %{name: "Jalan Raja Uda"}} = Geocoder.locate("8 Jln. Raja Uda, Butterworth")

    assert {:ok, %{name: "Persiaran Gurney"}} =
             Geocoder.locate("1A Persiaran Gurney George Town Penang")

    assert {:ok, %{name: "10250"}} = Geocoder.locate("42, 10250")
  end

  test "unknown, ambiguous and conflicting addresses do not get guessed pins" do
    assert :unknown == Geocoder.locate("Private lot 123", "George Town")
    assert :unknown == Geocoder.locate("Malaysia")
    assert :unknown == Geocoder.locate("Gurney Plaza, 50450 Kuala Lumpur")
    assert :unknown == Geocoder.locate("Jalan Perak, 50450 Penang")
    assert :ambiguous == Geocoder.locate("Jalan Perak, Penang", "Kuala Lumpur")
    assert :unknown == Geocoder.locate("Jalan Perak, 10250, Singapore")
    assert :unknown == Geocoder.locate("Jalan Gaya, Brunei Darussalam")
    assert :unknown == Geocoder.locate(nil)
  end

  test "autosave follows changing addresses, clears a stale match and respects manual removal", %{
    conn: conn
  } do
    scope = Demo.reset!()
    {:ok, view, _} = live(conn, "/listings/new")
    change = fn fields -> view |> form("#listing-editor", listing: fields) |> render_change() end
    change.(%{address: @address})
    assert has_element?(view, "#pin-matched", "Skyridge Garden")
    assert Autosave.get(scope, nil).fields["latitude"] == "5.45"
    change.(%{address: "Jalan Perak"})
    refute has_element?(view, "#pin-matched")
    assert Autosave.get(scope, nil).fields["latitude"] == ""
    change.(%{address: "11, Queensbay Mall"})
    assert has_element?(view, "#pin-matched", "Queensbay Mall")
    change.(%{latitude: "", longitude: ""})
    change.(%{title: "Another property"})
    refute has_element?(view, "#pin-matched")
    assert Autosave.get(scope, nil).fields["latitude"] == ""
  end

  test "existing coordinates stay until the agent accepts a suggestion", %{conn: conn} do
    scope = Demo.reset!()
    {:ok, edit, _} = live(conn, "/listings/401/edit")
    edit |> form("#listing-editor", listing: %{address: @address}) |> render_change()
    assert has_element?(edit, "#use-location", "Skyridge Garden")
    assert has_element?(edit, "#listing_latitude[value='5.44']")
    edit |> element("#use-location") |> render_click()
    assert has_element?(edit, "#listing_latitude[value='5.45']")
    assert Inventory.public_listing(1, 401).latitude == 5.44
    edit |> form("#listing-editor") |> render_submit()
    assert_redirect(edit, "/listings/401")
    assert Inventory.get(scope, 401).space.property.address == @address
    {:ok, home, _} = live(build_conn(), "/homes/401")
    assert has_element?(home, "#home-map[data-points='[[5.45,100.3]]']")
    refute has_element?(home, ".sq-home-details", "Unit A-9")
  end

  test "a quick submit still finds the location without a preceding change event", %{conn: conn} do
    scope = Demo.reset!()
    {:ok, view, _} = live(conn, "/listings/new?owner_id=101")

    view
    |> form("#listing-editor",
      listing: %{
        name: "Test point",
        agent_id: 2,
        address: @address,
        area: "Tanjung Bungah",
        price: "1200",
        title: "New listing",
        photos: [hd(Inventory.photo_library())]
      }
    )
    |> render_submit()

    {"/listings/" <> id, _} = assert_redirect(view)
    assert %{latitude: 5.45, longitude: 100.3} = Inventory.get(scope, id).space.property
  end
end
