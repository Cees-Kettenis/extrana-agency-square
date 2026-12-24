defmodule Square.StockTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Inventory, Scope}
  alias Square.Inventory.Photos
  alias Square.Stock.{Autosave, Details}

  setup do
    %{s: Demo.reset!()}
  end

  test "only the assigned author can recover edits, and saving clears the recovery", %{
    conn: conn,
    s: s
  } do
    {:ok, view, _} = live(conn, "/listings/403/edit")

    view
    |> form("#listing-editor",
      listing: %{title: "Fresh garden suite", notes: "Key with reception"}
    )
    |> render_change()

    assert has_element?(view, "#listing-saved")
    assert Autosave.get(s, 403).fields["notes"] == "Key with reception"
    refute Autosave.get(Scope.demo(2), 403)
    refute Autosave.get(%{s | agency_id: 999}, 403)
    refute Inventory.public_listing(1, 403).title == "Fresh garden suite"
    {:ok, again, _} = live(conn, "/listings/403/edit")
    again |> element("#resume-listing") |> render_click()
    assert has_element?(again, "#listing_title[value='Fresh garden suite']")
    again |> form("#listing-editor") |> render_submit()
    assert_redirect(again, "/listings/403")
    assert Inventory.get(s, 403).title == "Fresh garden suite"
    refute Autosave.get(s, 403)
  end

  test "a new draft can be continued from stock or discarded", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, "/listings/new")

    view
    |> form("#listing-editor", listing: %{title: "Office suite", property_type: "Office"})
    |> render_change()

    {:ok, index, _} = live(conn, "/listings")
    assert has_element?(index, "#resume-new[href='/listings/new?resume=1']")
    {:ok, resumed, _} = live(conn, "/listings/new?resume=1")
    assert has_element?(resumed, "#listing_title[value='Office suite']")
    assert has_element?(resumed, "#listing_property_type option[selected][value='Office']")
    {:ok, fresh, _} = live(conn, "/listings/new")
    fresh |> element("#discard-listing") |> render_click()
    refute Autosave.get(s, nil)
  end

  test "commercial facts and guest descriptions stay separate from internal details", %{
    conn: conn
  } do
    {:ok, edit, _} = live(conn, "/listings/403/edit")

    edit
    |> form("#listing-editor",
      listing: %{
        property_type: "Shop lot",
        tenure: "Leasehold",
        latitude: "5.41739",
        longitude: "100.34310",
        amenities: "Museum, Restaurant, Museum",
        bedrooms: "0",
        bathrooms: "1",
        parking: "4",
        floor_area: "900",
        furnishing: "Unfurnished",
        description: "Bright loft",
        description_ms: "Ruang cerah",
        description_zh: "明亮的空间",
        video_url: "https://video.example.invalid/visit",
        notes: "Private details"
      }
    )
    |> render_submit()

    assert_redirect(edit, "/listings/403")
    ad = Inventory.public_listing(1, 403) |> Inventory.public_fields()
    assert ad.property_type == "Shop lot"
    assert ad.tenure == "Leasehold"
    assert ad.latitude == 5.42 and ad.longitude == 100.34
    assert ad.amenities == ["Museum", "Restaurant"]
    assert ad.floor_area == 900 and ad.bedrooms == 0 and ad.parking == 4 and ad.bathrooms == 1
    assert ad.description_zh == "明亮的空间"
    assert ad.video_url == "https://video.example.invalid/visit"
    refute Map.has_key?(ad, :notes)
    refute Map.has_key?(ad, :address)
    refute Map.has_key?(ad, :agent_id)
    assert Inventory.public_listing(1, 404).amenities == ad.amenities
  end

  test "links, measurements, coordinates and reviewed descriptions are validated", %{s: s} do
    listing = Inventory.get(s, 403)

    for url <- [
          "javascript:alert(1)",
          "http://example.invalid",
          "https://name@example.invalid",
          "//example.invalid"
        ] do
      assert {:error, _} = Details.listing(listing, %{"tour_url" => url})
    end

    assert {:error, _} = Details.property(listing.space.property, %{"latitude" => "91"})
    assert {:error, _} = Details.listing(listing, %{"floor_area" => "-2"})
    assert {:error, _} = Inventory.apply_copy(Scope.demo(3), 403, %{"description" => "Forbidden"})

    assert {:error, _} =
             Inventory.apply_copy(s, 403, %{"description" => String.duplicate("x", 3001)})

    assert {:ok, result} =
             Inventory.apply_copy(s, 403, %{"description" => "New text", "price" => "1"})

    assert result.price == listing.price and result.description == "New text"
    assert {:ok, _} = Inventory.transition(s, 403, "withdrawn")
    assert {:ok, _} = Inventory.transition(s, 403, "archived")
    assert {:error, _} = Inventory.apply_copy(s, 403, %{"description" => "Too late"})
  end

  test "move buttons set the cover without losing the chosen panorama", %{conn: conn, s: s} do
    [old, next, last] = Inventory.get(s, 403).photos
    {:ok, edit, _} = live(conn, "/listings/403/edit")
    assert has_element?(edit, "#use-camera")
    edit |> element("#photo-1-earlier") |> render_click()
    edit |> form("#listing-editor", listing: %{panorama: old}) |> render_submit()
    assert_redirect(edit, "/listings/403")
    assert %{photos: [^next, ^old, ^last], panorama_url: ^old} = Inventory.public_listing(1, 403)
  end

  test "duplicate makes an unpublished draft without the source's private notes", %{
    conn: conn,
    s: s
  } do
    {:ok, show, _} = live(conn, "/listings/403")
    show |> element("#duplicate-listing") |> render_click()
    {target, _} = assert_redirect(show)
    draft = List.last(Inventory.list(s))
    assert target == "/listings/#{draft.id}/edit"
    assert draft.space_id == 303 and draft.status == "draft" and is_nil(draft.notes)
    refute Inventory.public_listing(1, draft.id)
    assert {:error, _} = Inventory.duplicate(Scope.demo(3), 403)
    assert {:error, _} = Inventory.duplicate(%{s | agency_id: 999}, 403)
  end

  test "bulk operations roll back on one inaccessible listing and deduplicate selections", %{
    conn: conn,
    s: s
  } do
    assert {:error, _} =
             Inventory.bulk_update(Scope.demo(2), [403, 405], %{"action" => "withdrawn"})

    assert Inventory.public_listing(1, 403)

    assert {:error, :forbidden} =
             Inventory.bulk_update(Scope.demo(2), [403], %{
               "action" => "assign",
               "agent_id" => "3"
             })

    assert {:ok, 1} =
             Inventory.bulk_update(s, [403, "403"], %{
               "action" => "date",
               "available_from" => "2027-07-01"
             })

    assert Inventory.public_listing(1, 403).available_from == ~D[2027-07-01]
    {:ok, index, _} = live(conn, "/listings?select=1")
    params = %{batch: %{action: "withdrawn", ids: ["403", "404"]}}
    index |> form("#bulk-listings", params) |> render_change()
    assert has_element?(index, "#apply-to-selected:not([disabled])")
    index |> form("#bulk-listings", params) |> render_submit()
    assert_patch(index, "/listings")
    refute Inventory.public_listing(1, 403)
    refute Inventory.public_listing(1, 404)
    assert Inventory.public_listing(1, 402)
  end

  test "printout uses guest-safe details only and disappears on withdrawal", %{conn: conn, s: s} do
    listing = Inventory.get(s, 403)
    {:ok, view, _} = live(conn, "/brochure/403")
    assert has_element?(view, "#print-brochure")

    if System.find_executable("qrencode") do
      assert has_element?(view, "#listing-qr[src^='data:image/png;base64,']")
      assert has_element?(view, "#download-qr[download='listing-403.png']")
    end

    refute has_element?(view, "#brochure", listing.space.property.address)
    refute has_element?(view, "#brochure", listing.space.property.access_notes)
    refute has_element?(view, "#brochure", listing.notes)
    assert {:ok, _} = Inventory.transition(s, 403, "withdrawn")
    send(view.pid, :changed)
    assert has_element?(view, "#unavailable-brochure")
    refute has_element?(view, "#brochure")
  end

  test "save a draft now, then add photos before publishing", %{s: s, conn: conn} do
    {:ok, new, _} = live(conn, "/listings/new")
    new |> form("#listing-editor", listing: %{space: "303"}) |> render_change()

    new
    |> form("#listing-editor", listing: %{agent_id: "2", title: "Garden suite", price: "1200"})
    |> render_submit()

    {path, _} = assert_redirect(new)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#attach-photo")
    refute has_element?(view, "#mark-published")
    {:ok, edit, _} = live(conn, path <> "/edit")

    edit
    |> form("#listing-editor", listing: %{photos: [hd(Inventory.photo_library())]})
    |> render_submit()

    assert_redirect(edit, path)
    {:ok, view, _} = live(conn, path)
    assert has_element?(view, "#mark-published")
    refute Autosave.get(s, nil)
  end

  test "a manager can import a draft without using the saved editor draft or bypassing publication checks",
       %{s: s, conn: conn} do
    attrs = %{
      "owner_id" => "101",
      "agent_id" => "2",
      "address" => "31 Straits Avenue",
      "title" => "Workshop to let",
      "name" => "Straits Studios",
      "price" => "2100",
      "area" => "George Town",
      "property_type" => "Industrial unit",
      "available_from" => "2027-10-01",
      "transaction" => "rent"
    }

    assert {:ok, _} = Autosave.save(s, nil, %{"title" => "Not finished"})
    assert [] == Inventory.addresses(Scope.demo(2))
    assert {:error, :forbidden} = Inventory.import_draft(Scope.demo(2), attrs)
    assert {:ok, draft} = Inventory.import_draft(s, attrs)
    assert draft.photos == [] and draft.status == "draft"
    assert Enum.any?(Inventory.addresses(s), &(&1.address == attrs["address"]))
    assert Autosave.get(s, nil).fields["title"] == "Not finished"
    assert {:error, _} = Inventory.transition(s, draft.id, "published")
    assert {:error, _} = Inventory.bulk_update(s, [draft.id], %{"action" => "published"})
    refute Inventory.public_listing(1, draft.id)
    {:ok, index, _} = live(conn, "/listings")
    assert has_element?(index, "#import-listings")
    {:ok, view, _} = live(conn, "/listings/#{draft.id}")
    assert has_element?(view, "#attach-photo")
    refute has_element?(view, "#mark-published")
  end

  @tag :tmp_dir
  test "new and saved photos reorder together and a copy has independent storage", %{
    conn: conn,
    s: s,
    tmp_dir: dir
  } do
    previous = System.get_env("SQUARE_PHOTO_DIR")
    System.put_env("SQUARE_PHOTO_DIR", dir)

    on_exit(fn ->
      if previous,
        do: System.put_env("SQUARE_PHOTO_DIR", previous),
        else: System.delete_env("SQUARE_PHOTO_DIR")
    end)

    {:ok, edit, _} = live(conn, "/listings/403/edit")
    jpeg = File.read!("priv/static/images/homes/bedroom.jpg")

    edit
    |> file_input("#listing-editor", :photos, [
      %{name: "bedroom.jpg", content: jpeg, type: "image/jpeg"}
    ])
    |> render_upload("bedroom.jpg")

    for index <- [3, 2, 1] do
      edit |> element("#photo-#{index}-earlier") |> render_click()
    end

    edit |> form("#listing-editor") |> render_submit()
    assert_redirect(edit, "/listings/403")
    assert ["/photos/" <> cover | _] = Inventory.get(s, 403).photos
    assert {:ok, draft} = Inventory.duplicate(s, 403)
    assert ["/photos/" <> copy | _] = draft.photos
    assert copy != cover
    assert File.read!(Photos.path(1, cover)) == File.read!(Photos.path(1, copy))
    refute Inventory.photo(nil, copy)
  end

  @tag :tmp_dir
  test "larger JPEGs are resized and stripped with local image tools", %{tmp_dir: dir} do
    if tool = System.find_executable("magick") do
      path = Path.join(dir, "large.jpg")

      {_, 0} =
        System.cmd(tool, [
          "-size",
          "2600x1600",
          "gradient:navy-white",
          "-seed",
          "11",
          "-attenuate",
          "0.15",
          "+noise",
          "Uniform",
          "-quality",
          "95",
          "-set",
          "comment",
          "Location",
          path
        ])

      assert File.stat!(path).size > 64_000
      assert {:ok, "jpg", data} = Photos.clean_upload(path, "image/jpeg")
      result = IO.iodata_to_binary(data)
      refute result =~ "Location"
      assert byte_size(result) < File.stat!(path).size
      File.write!(path, result)
      assert {"2400", 0} = System.cmd(tool, ["identify", "-format", "%w", path])
    end
  end
end
