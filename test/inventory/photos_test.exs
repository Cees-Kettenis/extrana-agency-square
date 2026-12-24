defmodule Square.Inventory.PhotosTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest

  alias Square.{CRM, Demo, Inventory}
  alias Square.Inventory.Photos

  @moduletag :tmp_dir
  setup %{tmp_dir: dir} = tags do
    previous = System.get_env("SQUARE_PHOTO_DIR")
    System.put_env("SQUARE_PHOTO_DIR", dir)

    on_exit(fn ->
      if previous,
        do: System.put_env("SQUARE_PHOTO_DIR", previous),
        else: System.delete_env("SQUARE_PHOTO_DIR")
    end)

    scope = Demo.base!()

    unless tags[:empty] do
      CRM.seed!(scope)
      Inventory.seed!(scope)
    end

    %{scope: scope}
  end

  @tag :empty
  test "the first listing takes staff directly to owner creation", %{conn: conn} do
    {:ok, view, _} = live(conn, "/listings/new")

    assert has_element?(
             view,
             "#add-listing-owner[href='/contacts?new=1&role=owner&from=listing']"
           )
  end

  defp upload(view, name, content, type) do
    view
    |> file_input("#listing-editor", :photos, [%{name: name, content: content, type: type}])
    |> render_upload(name)
  end

  test "a draft photo follows assignment, publication and withdrawal", %{conn: conn, scope: scope} do
    {:ok, view, _} = live(conn, "/listings/new")
    jpeg = File.read!("priv/static/images/homes/fern.jpg")
    <<255, 216, original::binary>> = jpeg

    upload(
      view,
      "private-address.jpg",
      <<255, 216, 255, 225, 8::16, "secret", original::binary>>,
      "image/jpeg"
    )

    assert has_element?(view, "#new-photos img")

    view |> form("#listing-editor", listing: %{space: "303"}) |> render_change()

    view
    |> form("#listing-editor", listing: %{agent_id: 2, title: "Garden", price: "1200"})
    |> render_submit()

    {path, _} = assert_redirect(view)
    id = Path.basename(path)
    assert %{photos: ["/photos/" <> key = url]} = Inventory.get(scope, id)
    assert key =~ ~r/\A[0-9a-f]{32}\.jpg\z/
    assert response(get(build_conn(), url), 404) == ""
    other_agent = Plug.Test.init_test_session(build_conn(), %{"actor_id" => 3})
    assert response(get(other_agent, url), 404) == ""
    staff = get(conn, url)
    assert get_resp_header(staff, "content-type") == ["image/jpeg"]
    refute response(staff, 200) =~ "secret"
    assert {:ok, _} = Inventory.transition(scope, 403, "withdrawn")
    assert {:ok, _} = Inventory.transition(scope, id, "published")
    guest = get(build_conn(), url)
    assert get_resp_header(guest, "cache-control") == ["private, no-store"]
    assert response(guest, 200) == staff.resp_body
    assert {:ok, _} = Inventory.transition(scope, id, "withdrawn")
    assert response(get(build_conn(), url), 404) == ""

    {:ok, edit, _} = live(conn, path <> "/edit")
    edit |> form("#listing-editor", listing: %{title: "Renamed"}) |> render_submit()
    assert_redirect(edit, path)
    assert Inventory.get(scope, id).photos == [url]
  end

  test "rejects disguised uploads and keeps the existing listing", %{conn: conn, scope: scope} do
    {:ok, edit, _} = live(conn, "/listings/403/edit")
    before = Inventory.get(scope, 403)
    upload(edit, "floor.jpg", "<svg>fake image</svg>", "image/jpeg")
    edit |> form("#listing-editor") |> render_submit()
    assert has_element?(edit, "#listing-editor [role=alert]", "valid JPEG")
    assert before.photos == Inventory.get(scope, 403).photos
    edit |> element("#new-photos button") |> render_click()
    refute has_element?(edit, "#new-photos")
    assert nil == Photos.path(1, "../file.jpg")
  end

  test "a failed save cleans up files and lets staff retry without uploading again", %{
    conn: conn,
    tmp_dir: dir,
    scope: scope
  } do
    {:ok, edit, _} = live(conn, "/listings/403/edit")

    png =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aUcAAAAASUVORK5CYII="
      )

    upload(edit, "garden.png", png, "image/png")
    edit |> form("#listing-editor", listing: %{price: "0"}) |> render_submit()
    assert has_element?(edit, "#listing-editor [role=alert]")
    assert Path.wildcard(Path.join(dir, "1/*")) == []
    edit |> form("#listing-editor", listing: %{price: "990"}) |> render_submit()
    assert_redirect(edit, "/listings/403")
    assert "/photos/" <> key = Inventory.get(scope, 403).photos |> List.last()
    assert File.read!(Photos.path(1, key)) == png
    refute File.exists?(Photos.path(2, key))
    {:ok, edit, _} = live(conn, "/listings/403/edit")

    edit
    |> form("#listing-editor", listing: %{photos: [hd(Inventory.photo_library())]})
    |> render_submit()

    assert_redirect(edit, "/listings/403")
    assert response(get(conn, "/photos/" <> key), 404) == ""
    refute File.exists?(Photos.path(1, key))
  end

  test "WebP gallery additions use generated keys and cannot be attached from a form path", %{
    scope: scope,
    conn: conn
  } do
    {:ok, edit, _} = live(conn, "/listings/403/edit")
    webp = Base.decode64!("UklGRiIAAABXRUJQVlA4IBYAAAAwAQCdASoBAAEADsD+JaQAA3AAAAAA")
    upload(edit, "room.webp", webp, "image/webp")
    edit |> form("#listing-editor") |> render_submit()
    assert_redirect(edit, "/listings/403")
    assert "/photos/" <> key = url = Inventory.get(scope, 403).photos |> List.last()
    assert File.read!(Photos.path(1, key)) == webp

    assert {:error, "Choose photos" <> _} =
             Inventory.save(scope, nil, %{
               "title" => "Another listing",
               "agent_id" => "2",
               "price" => "900",
               "available_from" => "2027-05-04",
               "transaction" => "rent",
               "period" => "month",
               "space" => "303",
               "photos" => [url]
             })
  end

  test "the storage limit also applies on the server", %{scope: scope, tmp_dir: dir} do
    path = Path.join(dir, "large.jpg")
    File.write!(path, :binary.copy(<<0>>, Photos.max_bytes() + 1))

    assert {:error, _} =
             Photos.with_uploads(scope, [{path, "image/jpeg"}], fn _ ->
               flunk("Oversized upload")
             end)
  end
end
