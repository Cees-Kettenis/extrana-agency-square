defmodule SquareWeb.DraftsImportTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Inventory, Scope, Tools}

  @sheet """
  name,address,area,property_type,title,transaction,price_rm,period,available_from,features
  Tea Court,5 Fictional Way,George Town,apartment,Tea Court with a garden,rent,2100.50,,2027-06-01,Garden|Parking
  Other,5 FICTIONAL WAY,George Town,Apartment,Another ad,rent,3100,,2027-06-01,
  Invalid,7 Fictional Way,George Town,Apartment,No price,rent,-1,,2027-06-01,
  """

  setup do
    %{s: Demo.reset!()}
  end

  test "manager checks a CSV and creates only private drafts for the selected owner", %{
    conn: conn,
    s: s
  } do
    assert {:ok, template} = Tools.export(s, "listing-template")
    assert template =~ "available_from"
    assert {:error, :forbidden} = Tools.preview_listings(Scope.demo(2), @sheet, 2, 101)
    assert {:error, _} = Tools.preview_listings(s, @sheet, 2, 104)

    assert {:ok, %{count: 1, rows: [valid, duplicate, invalid]} = review} =
             Tools.preview_listings(s, @sheet, 2, 101)

    assert is_nil(valid.reason)
    assert duplicate.reason =~ "Repeated"
    assert invalid.reason =~ "price"
    before_count = length(Inventory.list(s))
    {:ok, view, _} = live(conn, "/transfer?tab=listings")
    assert has_element?(view, "a[href='/export/listing-template']")

    file_input(view, "#upload-csv", :contacts, [
      %{name: "properties.csv", content: @sheet, type: "text/csv"}
    ])
    |> render_upload("properties.csv")

    view |> form("#upload-csv", sheet: %{agent_id: "2", owner_id: "101"}) |> render_submit()
    assert has_element?(view, "#import-review")
    assert length(Inventory.list(s)) == before_count
    view |> element("#commit-import") |> render_click()
    assert_redirect(view, "/listings")
    assert length(Inventory.list(s)) == before_count + 1
    draft = Enum.find(Inventory.list(s), &(&1.title == "Tea Court with a garden"))
    assert draft.agent_id == 2
    assert draft.space.property.owner_id == 101
    assert draft.price == 210_050
    assert draft.status == "draft"
    assert draft.photos == []
    assert draft.features == ["Garden", "Parking"]
    assert {:error, _} = Inventory.transition(s, draft.id, "published")
    assert {:error, _} = Inventory.bulk_update(s, [draft.id], %{"action" => "published"})
    refute Inventory.public_listing(s.agency_id, draft.id)
    assert {:error, _} = Tools.import_listings(s, review)
    assert {:ok, %{count: 0, rows: [existing | _]}} = Tools.preview_listings(s, @sheet, 2, 101)
    assert existing.existing_id == draft.space.property_id
    assert {:ok, portal} = Tools.export(s, "listings")
    refute portal =~ "Tea Court"

    for url <- [
          "/listings",
          "/listings/#{draft.id}",
          "/listings/#{draft.id}/edit",
          "/listings/#{draft.id}/preview"
        ] do
      assert {:ok, _, _} = live(conn, url)
    end
  end
end
