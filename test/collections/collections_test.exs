defmodule Square.CollectionsTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Activity, CRM, Collections, Demo, Inventory, Repo, Scope, Tasks}
  alias Square.Collections.Link

  setup do
    %{s: Demo.reset!(), amir: Scope.demo(2), mei: Scope.demo(3)}
  end

  defp issue(s) do
    assert {:ok, _} = CRM.shortlist(s, 501, 403, true)
    assert {:ok, link} = Collections.share(s, 501)
    link
  end

  test "a shared selection follows staff edits and ignores forged and withdrawn homes", %{s: s} do
    assert {:error, _} = Collections.share(s, 501)
    link = issue(s)
    assert {:ok, %{cards: [%{id: 403, home: home}]}} = Collections.fetch(link.token)

    for field <- ~w(contact_id agent_id owner_id property_id private_notes address)a do
      refute Map.has_key?(home, field)
    end

    assert {:error, _} = Collections.respond(link.token, 404, "favourite")
    assert {:ok, _} = CRM.shortlist(s, 501, 404, true)
    assert {:ok, _} = CRM.shortlist(s, 501, 403, false)
    assert {:ok, %{cards: [%{id: 404}]}} = Collections.fetch(link.token)
    assert {:ok, _} = Inventory.transition(s, 404, "withdrawn")
    assert {:ok, %{cards: []}} = Collections.fetch(link.token)
    assert {:error, _} = Collections.respond(link.token, 404, "question", "Still open?")
    refute Tasks.lookup(s, "shortlist:501")
  end

  test "only the assigned agent and manager control access and see comments", %{
    s: s,
    amir: amir,
    mei: mei
  } do
    link = issue(amir)
    assert Repo.get!(Link, link.id).digest == :crypto.hash(:sha256, link.token)
    assert Collections.active(s, 501) == Map.drop(link, [:token])
    assert {:ok, _} = Collections.respond(link.token, 403, "dismiss", "Too far from work")
    assert Collections.responses(s, 501)[403].reason == "Too far from work"
    Repo.insert_all("agencies", [%{id: 45, name: "Other", clock: ~U[2027-05-04 01:00:00Z]}])
    Repo.insert_all("actors", [%{id: 46, agency_id: 45, name: "Other", role: "manager"}])

    for denied <- [mei, Scope.fetch(45, 46)] do
      refute Collections.active(denied, 501)
      assert Collections.responses(denied, 501) == %{}
      assert {:error, :not_found} = Collections.share(denied, 501, link.id)
      assert {:error, :not_found} = Collections.revoke(denied, 501, link.id)
    end

    previous = Application.fetch_env!(:square, :public_agency_id)
    on_exit(fn -> Application.put_env(:square, :public_agency_id, previous) end)
    Application.put_env(:square, :public_agency_id, 45)
    assert {:error, _} = Collections.fetch(link.token)
    assert {:error, _} = Collections.respond(link.token, 403, "clear")
  end

  test "replacement, revocation, expiration and agency reset invalidate a link", %{s: s} do
    link = issue(s)
    assert {:error, _} = Collections.share(s, 501)
    assert {:ok, newer} = Collections.share(s, 501, link.id)
    assert {:error, _} = Collections.fetch(link.token)
    assert {:error, _} = Collections.revoke(s, 501, link.id)
    assert {:ok, :revoked} = Collections.revoke(s, 501, newer.id)
    assert {:error, _} = Collections.fetch(newer.token)
    link = issue(s)
    assert {:ok, _} = Demo.advance(s, 14)
    refute Collections.active(s, 501)
    assert {:error, _} = Collections.fetch(link.token)
    assert {:error, _} = Collections.respond(link.token, 403, "favourite")
    link = issue(s)
    Demo.reset!()
    assert {:error, _} = Collections.fetch(link.token)
  end

  test "one feedback task follows the enquiry in either direction and closes with it", %{
    s: s,
    amir: amir,
    mei: mei
  } do
    link = issue(s)

    for invalid <- ["   ", String.duplicate("a", 501), <<0>>] do
      assert {:error, _} = Collections.respond(link.token, 403, "question", invalid)
    end

    refute Tasks.lookup(s, "shortlist:501")
    assert {:ok, :recorded} = Collections.respond(link.token, 403, "question", "Pets allowed?")
    assert {:ok, :unchanged} = Collections.respond(link.token, 403, "question", "Pets allowed?")
    assert Enum.count(Activity.list(s, "enquiry", 501), &(&1.detail =~ "Pets allowed?")) == 1
    task = Tasks.lookup(amir, "shortlist:501")
    assert task.detail =~ "Pets allowed?"
    assert task.path == "/enquiries/501"
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    refute Tasks.lookup(amir, task.key)
    assert Tasks.lookup(mei, task.key).id == task.id
    assert {:ok, _} = Tasks.change(s, task.id, {:assign, 2})
    assert CRM.enquiry(amir, 501).agent_id == 2
    assert {:ok, _} = Collections.respond(link.token, 403, "favourite")
    assert Tasks.lookup(amir, task.key).id == task.id

    assert {:ok, _} =
             CRM.update_enquiry(amir, 501, %{"status" => "lost", "reason" => "No longer moving"})

    assert Tasks.lookup(amir, task.key).status == "done"
    assert {:error, _} = Collections.fetch(link.token)
    assert {:error, _} = Collections.respond(link.token, 403, "clear")
  end

  test "staff share once, guests compare, ask and react, and both pages update", %{conn: conn} do
    {:ok, staff, _} = live(conn, "/enquiries/501?matches=1")
    for id <- [403, 404], do: staff |> element("#shortlist-#{id}") |> render_click()
    staff |> element("#preview-shortlist") |> render_click()
    staff |> element("#share-link") |> render_click()
    assert has_element?(staff, "#collection-url[readonly]")

    [url] =
      staff
      |> element("#open-collection")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("href")

    path = URI.parse(url).path
    response = get(build_conn(), path)
    assert get_resp_header(response, "referrer-policy") == ["no-referrer"]
    assert [rule] = get_resp_header(response, "cache-control")
    assert rule =~ "no-store"
    {:ok, guest, _} = live(build_conn(), path)
    assert has_element?(guest, "#pick-403 a[href='/visit/403']")
    guest |> element("#compare-picks") |> render_click()
    assert has_element?(guest, ".ds-comparison")
    guest |> element("#favourite-403") |> render_click()
    assert has_element?(guest, "#favourite-403[aria-pressed=true]")
    assert has_element?(staff, "#homes-403", "Guest favourite")
    guest |> element("#dismiss-404") |> render_click()
    guest |> form("#feedback-404", feedback: %{text: "Too far from work"}) |> render_submit()
    assert has_element?(guest, "#undo-404")
    assert has_element?(staff, "#homes-404", "Too far from work")
    guest |> element("#ask-403") |> render_click()
    guest |> form("#feedback-403", feedback: %{text: "May I keep my parrot?"}) |> render_submit()
    assert has_element?(staff, "#homes-403", "May I keep my parrot?")
    {:ok, visitor, _} = live(build_conn(), path)
    assert has_element?(visitor, "#guest-homes")

    for text <- [
          "12, Lebuh Pakis",
          "Collect keys",
          "Discuss commission",
          "Daniel Lau",
          "@example.invalid",
          "Farah Lee",
          "Too far from work",
          "May I keep my parrot?"
        ] do
      refute has_element?(visitor, ".shared-homes", text)
    end

    guest |> element("#undo-404") |> render_click()
    assert has_element?(visitor, "#dismiss-404")
    staff |> element("#shortlist-404") |> render_click()
    refute has_element?(guest, "#pick-404")
    staff |> element("#stop-sharing") |> render_click()
    assert has_element?(guest, "#collection-unavailable")
    refute has_element?(visitor, "#pick-403")
  end
end
