defmodule SquareWeb.ToolsLiveTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{CRM, Demo, Tools, Viewings}

  setup do
    %{s: Demo.reset!()}
  end

  test "manager can inspect duplicates before committing an upload", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, "/transfer")
    assert has_element?(view, "#review-csv[disabled]")

    csv =
      "name,email,phone,roles\nHong,hong@example.invalid,,buyer\nSofia,sofia.tan@example.invalid,,owner"

    file_input(view, "#upload-csv", :contacts, [
      %{name: "contacts.csv", content: csv, type: "text/csv"}
    ])
    |> render_upload("contacts.csv")

    view |> form("#upload-csv", sheet: %{agent_id: "2"}) |> render_submit()
    assert has_element?(view, "#import-review")
    assert has_element?(view, "#review-rows a[href='/contacts/101']")
    assert length(CRM.contacts(s)) == 6
    view |> element("#commit-import") |> render_click()
    assert_redirect(view, "/contacts")
    assert Enum.any?(CRM.contacts(s), &(&1.agent_id == 2 and &1.name == "Hong"))
  end

  test "concurrent imports refresh the review without re-uploading or writing twice", %{
    conn: conn,
    s: s
  } do
    {:ok, view, _} = live(conn, "/transfer")
    csv = "name,email,phone,roles\nYi,yi@example.invalid,,buyer"

    file_input(view, "#upload-csv", :contacts, [
      %{name: "contacts.csv", content: csv, type: "text/csv"}
    ])
    |> render_upload("contacts.csv")

    view |> form("#upload-csv", sheet: %{agent_id: "2"}) |> render_submit()

    assert {:ok, contact} =
             CRM.create_contact(s, %{
               "name" => "Yi",
               "email" => "yi@example.invalid",
               "roles" => ["buyer"]
             })

    view |> element("#commit-import") |> render_click()
    assert has_element?(view, "#review-rows a[href='/contacts/#{contact.id}']")
    refute has_element?(view, "#commit-import")
    assert length(CRM.contacts(s)) == 7
  end

  test "switching tabs and assigning an entire group updates connected bookings", %{
    conn: conn,
    s: s
  } do
    {:ok, view, _} = live(conn, "/transfer")
    view |> element("#tools-export") |> render_click()
    assert has_element?(view, "#export-listings")
    view |> element("#tools-assign") |> render_click()
    assert has_element?(view, "#assign-selected[disabled]")
    view |> element("#choose-all") |> render_click()
    assert has_element?(view, "#move-501[checked]")
    assert has_element?(view, "#move-502[checked]")
    view |> form("#assign-enquiries", move: %{agent_id: "1"}) |> render_submit()
    assert CRM.enquiry(s, 501).agent_id == 1
    assert Viewings.get(s, 801).agent_id == 1
    assert has_element?(view, "#assign-selected[disabled]")
  end

  test "select all respects the current assignee filter", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, "/transfer?tab=assign")
    view |> form("#assignment-source", source: %{agent_id: "3"}) |> render_change()
    assert_patch(view, "/transfer?tab=assign&from=3")
    refute has_element?(view, "#move-501")
    assert has_element?(view, "#move-502")
    view |> element("#choose-all") |> render_click()
    view |> form("#assign-enquiries", move: %{agent_id: "1"}) |> render_submit()
    assert CRM.enquiry(s, 501).agent_id == 2
    assert Viewings.get(s, 801).agent_id == 1
    refute has_element?(view, "#assign-enquiries")
  end

  test "schedule and end cover from Team", %{conn: conn, s: s} do
    {:ok, team, _} = live(conn, "/team")
    assert has_element?(team, "a[href='/coverage']")
    {:ok, view, _} = live(conn, "/coverage")
    view |> form("#leave-cover", leave: %{agent_id: "2", cover_id: "2"}) |> render_submit()
    assert has_element?(view, "#leave-cover [role='alert']")
    view |> form("#leave-cover", leave: %{agent_id: "2", cover_id: "3"}) |> render_submit()
    [plan] = Tools.upcoming(s)
    assert Tools.cover(s, 2) == 3
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "2"})
    view |> element("#check-cover") |> render_click()
    assert CRM.enquiry(s, 501).agent_id == 3
    view |> element("#end-cover-#{plan.id}") |> render_click()
    refute has_element?(view, "#leave-plans")
    assert Tools.cover(s, 2) == 2
  end

  test "agency downloads require a manager, even from a direct link", %{conn: conn} do
    result = get(conn, "/export/contacts")
    assert response(result, 200) =~ "Sofia Tan"
    assert ["private, no-store"] = get_resp_header(result, "cache-control")
    assert [attachment] = get_resp_header(result, "content-disposition")
    assert attachment =~ "contacts.csv"
    agent = Plug.Test.init_test_session(conn, %{"actor_id" => 2})
    assert get(agent, "/export/contacts").status == 403

    for path <- ["/transfer", "/coverage"] do
      assert {:error, {:redirect, %{to: "/today"}}} = live(agent, path)
    end
  end
end
