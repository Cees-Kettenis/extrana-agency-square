defmodule SquareWeb.MatchingTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{CRM, Demo, Inventory, Scope, Communications}

  setup do
    %{s: Demo.reset!(), amir: Scope.demo(2), mei: Scope.demo(3)}
  end

  test "original advert and exact alternatives come first, with a reason for each criterion", %{
    s: s
  } do
    %{items: [first, second | rest], preferences: prefs} = CRM.matches(s, 501)
    assert %{transaction: "rent", space: "room", budget: 100_000, move_in: ~D[2027-06-01]} = prefs
    assert first.id == 403
    assert second.id == 404
    assert first.score == 5
    assert Enum.all?(second.facts, &(&1.result == :match))
    sale = List.last(rest)
    assert sale.id == 405
    assert length(sale.facts) == 5

    assert %{result: :miss, detail: "Different pricing basis"} =
             Enum.find(sale.facts, &(&1.label == "Budget"))

    refute Map.has_key?(first.home, :agent_id)
    refute Map.has_key?(first.home, :property_id)
  end

  test "updated preferences persist, and do not change the actual transaction", %{s: s} do
    prefs = %{
      "transaction" => "sale",
      "space" => "whole",
      "areas" => "Jelutong, TANJUNG BUNGAH",
      "budget" => "1250000.00",
      "move_in" => "2027-05-04"
    }

    assert {:ok, %{transaction: "rent"}} = CRM.save_preferences(s, 501, prefs)
    assert %{items: [%{id: 405, score: 5} | _]} = CRM.matches(s, 501)
    assert {:error, _} = CRM.save_preferences(s, 501, %{prefs | "budget" => "-1"})
    assert CRM.enquiry(s, 501).budget == 125_000_000
    assert {:ok, _} = CRM.save_preferences(s, 501, %{"transaction" => "rent", "space" => "any"})
    assert %{items: [%{out_of: 1, score: 1} | _]} = CRM.matches(s, 501)
  end

  test "shortlist is scoped, idempotent and rechecks availability for the preview", %{
    s: s,
    amir: amir,
    mei: mei
  } do
    before = Communications.messages(s)
    refute CRM.matches(mei, 501)
    assert {:error, :not_found} = CRM.shortlist(mei, 501, 404, true)
    assert {:ok, _} = CRM.shortlist(amir, 501, 404, true)
    assert {:ok, _} = CRM.shortlist(amir, 501, 404, true)
    assert {:ok, _} = CRM.shortlist(amir, 501, 403, true)
    text = CRM.matches(s, 501).preview
    assert text =~ "Hi Farah,"
    assert text =~ "/homes/403"
    assert length(String.split(text, "/homes/404")) == 2
    assert text =~ "RM850 per month"

    for private <- [
          "12, Lebuh Pakis",
          "Collect keys",
          "Discuss commission",
          "Daniel Lau",
          "@example.invalid"
        ] do
      refute text =~ private
    end

    assert {:ok, _} = Inventory.transition(s, 404, "withdrawn")
    assert {:error, :unavailable} = CRM.shortlist(s, 501, 404, true)
    assert %{unavailable: [404], preview: revised} = CRM.matches(s, 501)
    refute revised =~ "/homes/404"
    assert {:ok, _} = CRM.shortlist(s, 501, 404, false)
    assert {:ok, _} = CRM.shortlist(s, 501, 403, false)
    assert %{preview: nil, unavailable: []} = CRM.matches(s, 501)
    assert Communications.messages(s) == before
  end

  test "matching via enquiry survives a reload and removes withdrawn links from an open preview",
       %{s: s, conn: conn} do
    {:ok, v, _} = live(conn, "/enquiries/501")
    v |> element("#find-matches") |> render_click()
    assert_patch(v, "/enquiries/501?matches=1")
    assert has_element?(v, "#homes-404", "5 of 5")
    v |> form("#matching-preferences", preferences: %{budget: "900"}) |> render_submit()
    assert has_element?(v, "#homes-403", "Over budget")
    assert has_element?(v, "#homes-404", "Within budget")
    v |> element("#shortlist-404") |> render_click()
    {:ok, again, _} = live(conn, "/enquiries/501?matches=1")
    assert has_element?(again, "#shortlist-404[aria-pressed=true]")
    again |> element("#preview-shortlist") |> render_click()
    assert has_element?(again, "#share-preview", "/homes/404")
    assert {:ok, _} = Inventory.transition(s, 404, "withdrawn")
    assert has_element?(again, "#unavailable-shortlist")
    refute has_element?(again, "#share-preview")
    refute has_element?(again, "#homes-404")
  end

  test "weekly and annual rent use exact comparisons and late starts are explained", %{s: s} do
    sample = %{
      "space" => "room:202",
      "agent_id" => "2",
      "transaction" => "rent",
      "photos" => ["/images/homes/garden.jpg"],
      "available_from" => "2027-07-03"
    }

    for {period, price, expected} <- [{"week", "230.77", :miss}, {"year", "12000", :match}] do
      attrs =
        Map.merge(sample, %{
          "period" => period,
          "room_name" => "New room #{period}",
          "price" => price,
          "title" => "Alternative #{period}"
        })

      assert {:ok, listing} = Inventory.save(s, nil, attrs)
      assert {:ok, _} = Inventory.transition(s, listing.id, "published")
      item = Enum.find(CRM.matches(s, 501).items, &(&1.id == listing.id))
      assert Enum.find(item.facts, &(&1.label == "Budget")).result == expected

      assert %{result: :miss, detail: "From 03 Jul 2027"} =
               Enum.find(item.facts, &(&1.label == "Move-in"))
    end
  end

  test "shortlists transfer with the assigned enquiry and disappear on reset", %{
    s: s,
    amir: amir,
    mei: mei
  } do
    assert {:ok, _} = CRM.shortlist(amir, 501, 404, true)
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    refute CRM.matches(amir, 501)
    assert CRM.matches(mei, 501).preview =~ "/homes/404"

    assert {:ok, _} =
             CRM.update_enquiry(mei, 501, %{"status" => "lost", "reason" => "No longer moving"})

    refute CRM.matches(mei, 501)
    assert {:error, :not_found} = CRM.shortlist(mei, 501, 403, true)
    fresh = Demo.reset!()
    assert %{preview: nil, unavailable: []} = CRM.matches(fresh, 501)
  end
end
