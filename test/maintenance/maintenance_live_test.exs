defmodule SquareWeb.MaintenanceLiveTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Maintenance, Portals, Scope, Tasks}

  setup do
    s = Demo.reset!()
    {:ok, owner} = Portals.issue(s, 101, "owner")
    {:ok, tenant} = Portals.issue(s, 104, "tenant")
    %{s: s, owner: owner, tenant: tenant}
  end

  defp upload(view, form, kind) do
    file = %{
      name: "repair.jpg",
      content: File.read!("priv/static/images/homes/fern.jpg"),
      type: "image/jpeg"
    }

    view |> file_input(form, kind, [file]) |> render_upload(file.name)
  end

  test "three open tabs stay current through reporting, approval and completion", %{
    conn: conn,
    s: s,
    owner: owner,
    tenant: tenant
  } do
    {:ok, occupant, _} = live(build_conn(), "/portal/#{tenant}")
    {:ok, landlord, _} = live(build_conn(), "/portal/#{owner}")
    {:ok, queue, _} = live(conn, "/maintenance?property_id=204")
    assert has_element?(occupant, "#tenant-report")
    refute has_element?(landlord, "#tenant-report")
    upload(occupant, "#tenant-report", :issue)
    occupant |> form("#tenant-report", report: %{issue: "Sink leaks"}) |> render_submit()
    [r] = Maintenance.list(s)
    assert has_element?(queue, "#repair-list a[href='/maintenance/#{r.id}']")
    assert has_element?(landlord, "#portal-repairs img[alt='Before']")
    assert has_element?(occupant, "#portal-repairs img[alt='Before']")

    {:ok, desk, _} = live(conn, "/maintenance/#{r.id}")

    desk
    |> form("#repair-quote",
      repair: %{contractor: "Water Works", work: "Replace tap", quote: "150"}
    )
    |> render_submit()

    assert has_element?(desk, "#owner-access")
    refute has_element?(occupant, "#review-quote-#{r.id}")
    assert has_element?(landlord, "#review-quote-#{r.id}")

    landlord
    |> form("#review-quote-#{r.id}", decision: %{note: "Proceed"})
    |> put_submitter("#approve-#{r.id}")
    |> render_submit()

    assert has_element?(desk, "#repair-schedule")
    desk |> form("#repair-schedule", repair: %{scheduled_on: "2027-05-04"}) |> render_submit()

    assert has_element?(desk, "#repair-complete")
    upload(desk, "#repair-complete", :completion)
    upload(desk, "#repair-complete", :invoice)

    desk
    |> form("#repair-complete", repair: %{invoice_ref: "Q-493", invoice_amount: "160"})
    |> render_submit()

    assert has_element?(desk, "[role=alert]", "above the approved quote")

    desk
    |> form("#repair-complete", repair: %{invoice_ref: "Q-493", invoice_amount: "140"})
    |> render_submit()

    assert has_element?(landlord, "#portal-repairs img[alt='Invoice']")
    assert has_element?(landlord, "#portal-statement dd", "RM140")
    assert has_element?(occupant, "#portal-repairs img[alt='After']")
    refute has_element?(occupant, "#portal-repairs img[alt='Invoice']")
    refute has_element?(desk, "#repair-complete")
    assert %{status: "completed", invoice_amount: 14000} = Maintenance.get(s, r.id)

    invoice = "/repair-files/#{r.id}/invoice"
    assert response(get(conn, invoice), 200)
    assert response(get(build_conn(), invoice), 404)
    assert response(get(conn, invoice <> "?token=#{tenant}"), 404)
    assert response(get(build_conn(), invoice <> "?token=#{owner}"), 200)
    {:ok, :revoked} = Portals.revoke(s, 101, "owner")
    assert response(get(build_conn(), invoice <> "?token=#{owner}"), 404)
  end

  test "staff request can be handed off from Today, then cancelled", %{conn: conn, s: s} do
    {:ok, queue, _} = live(conn, "/maintenance?property_id=204")
    redirect = queue |> form("#repair-report", repair: %{issue: "Loose door"}) |> render_submit()
    [r] = Maintenance.list(s)
    assert r.property_id == 204
    {:ok, desk, _} = follow_redirect(redirect, conn, "/maintenance/#{r.id}")
    desk |> form("#repair-assign", repair: %{agent_id: "2"}) |> render_submit()
    task = Tasks.lookup(s, "repair:#{r.id}")
    assert task.agent_id == 2
    assert {:ok, _} = Tasks.change(s, task.id, {:assign, 3})
    assert Maintenance.get(Scope.demo(3), r.id)
    refute Maintenance.get(Scope.demo(2), r.id)

    desk
    |> form("#repair-cancel", repair: %{cancel_reason: "Already resolved"})
    |> render_submit()

    assert %{status: "done"} = Tasks.lookup(s, task.key)
    assert %{status: "cancelled"} = Maintenance.get(s, r.id)
  end
end
