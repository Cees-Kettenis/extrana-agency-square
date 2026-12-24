defmodule SquareWeb.PortalLiveTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Portals, Rentals, Repo}

  setup do
    %{manager: Demo.reset!()}
  end

  defp record_payment(s) do
    {:ok, payment} =
      Rentals.pay(s, 601, %{
        request_id: "portal-owner",
        date: ~D[2027-05-04],
        reference: "private-account",
        amount: 70000,
        method: "Cash"
      })

    payment
  end

  test "staff can issue and revoke access while the owner's statement stays current", %{
    conn: conn,
    manager: s
  } do
    {:ok, contact, _} = live(conn, "/contacts/101")
    assert has_element?(contact, "#portal-access[href='/access/101']")
    {:ok, staff, _} = live(conn, "/access/101")
    staff |> element("#issue-owner") |> render_click()
    assert has_element?(staff, "#copy-portal")

    path =
      render(element(staff, "#portal-url"))
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("value")
      |> hd()
      |> URI.parse()
      |> Map.fetch!(:path)

    {:ok, owner, _} = live(build_conn(), path)
    assert has_element?(owner, "#portal-properties", "Pinang Court")
    assert has_element?(owner, "#portal-statement", "RM1,800")
    assert has_element?(owner, "#repairs")
    refute has_element?(owner, ".portal-page", ~r/Kelvin|Daniel|Fern House|000 000|@example/)
    refute has_element?(owner, "#portal-tenancies")

    record_payment(s)
    assert has_element?(owner, "#owner-net", "RM700")
    assert has_element?(owner, "#portal-bills", "RM1,100")
    refute has_element?(owner, ".portal-page", "private-account")

    csv = get(build_conn(), path <> "/statement.csv")
    assert get_resp_header(csv, "cache-control") == ["private, no-store"]
    data = response(csv, 200)
    assert data =~ "Pinang Court"
    assert data =~ ",Total,1800,700,1100"
    refute data =~ "private-account"

    staff |> element("#revoke-owner") |> render_click()
    refute has_element?(staff, "#portal-url")
    assert has_element?(owner, "#portal-unavailable")
    refute has_element?(owner, "#portal-statement")
    assert get(build_conn(), path <> "/statement.csv").status == 404
  end

  test "month filters handle invalid periods, empty periods and a return to May", %{manager: s} do
    {:ok, token} = Portals.issue(s, 101, "owner")
    {:ok, view, _} = live(build_conn(), "/portal/#{token}?from=invalid")
    assert has_element?(view, "#portal-statement [role=alert]")
    refute has_element?(view, "#download-statement")

    view |> form("#portal-period", period: %{from: "2027-04", to: "2027-04"}) |> render_submit()
    refute has_element?(view, "#portal-bills tr")
    assert has_element?(view, "#download-statement[href*='from=2027-04']")

    view |> form("#portal-period", period: %{from: "2027-05", to: "2027-05"}) |> render_submit()
    assert has_element?(view, "#portal-bills tr", "RM1,800")
  end

  test "tenant ledger excludes the landlord and private payment details, stops on expiry", %{
    manager: s
  } do
    {:ok, token} = Portals.issue(s, 104, "tenant")
    {:ok, tenant, _} = live(build_conn(), "/portal/#{token}?role=owner&contact_id=101")
    assert has_element?(tenant, "#portal-tenancies", "Pinang Court")
    assert has_element?(tenant, "#portal-tenancies", "RM1,800")
    assert has_element?(tenant, "#portal-tenancies", "RM3,600")
    payment = record_payment(s)
    assert has_element?(tenant, "#portal-tenancies", "RM1,100")
    assert has_element?(tenant, ".portal-charges", "RM700")
    refute has_element?(tenant, ".portal-page", ~r/Sofia Tan|Fern House|private-account/)
    refute has_element?(tenant, "#portal-statement")
    assert get(build_conn(), "/portal/#{token}/statement.csv").status == 404
    {:ok, _} = Rentals.reverse(s, payment.id, "private-reversal")
    assert has_element?(tenant, ".portal-charges", "Reversal")
    refute has_element?(tenant, ".portal-page", "private-reversal")
    {:ok, _} = Demo.advance(s, 7)
    assert has_element?(tenant, "#portal-unavailable")
  end

  test "unassigned staff cannot issue a portal link from a direct URL", %{conn: conn} do
    {:ok, staff, _} = conn |> init_test_session(%{"actor_id" => 3}) |> live("/access/101")
    assert has_element?(staff, "#access-unavailable")
    refute has_element?(staff, "#issue-owner")
    render_click(staff, "issue", %{"role" => "owner"})
    refute has_element?(staff, "#portal-url")
    {:ok, invalid, _} = live(build_conn(), "/portal/invalid")
    assert has_element?(invalid, "#portal-unavailable")
  end

  test "spreadsheet exports quote property names and reject invalid ranges", %{manager: s} do
    p = Repo.get!(Square.Inventory.Property, 204)
    Repo.update!(Ecto.Changeset.change(p, name: "=SUM(1,2)"))
    {:ok, token} = Portals.issue(s, 101, "owner")
    url = "/portal/#{token}/statement.csv"
    assert get(build_conn(), url) |> response(200) =~ ~s["'=SUM(1,2)"]
    assert get(build_conn(), url <> "?from=2027-06&to=2027-05").status == 404
  end

  test "deposit return never offsets rent and does not publish staff notes", %{manager: s} do
    {:ok, token} = Portals.issue(s, 104, "tenant")
    {:ok, view, _} = live(build_conn(), "/portal/#{token}")
    day = %{"date" => "2027-05-04"}
    {:ok, _} = Rentals.handover(s, 601, "arrival", day)
    {:ok, _} = Rentals.handover(s, 601, "departure", day)

    {:ok, _} =
      Rentals.handover(
        s,
        601,
        "settle",
        Map.merge(day, %{"deducted" => "45.50", "reason" => "Staff-only details"})
      )

    assert has_element?(view, "#portal-tenancies", "RM3,554.50")
    assert has_element?(view, "#portal-tenancies dd.danger", "RM1,800")
    refute has_element?(view, ".portal-page", "Staff-only details")
  end
end
