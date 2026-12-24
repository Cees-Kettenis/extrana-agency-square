defmodule SquareWeb.PassportTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Demo, Passport, Portals, Rentals, Scope}

  @moduletag :tmp_dir
  @photo "priv/static/images/homes/bedroom.jpg"

  setup %{tmp_dir: dir} do
    previous = System.get_env("SQUARE_PHOTO_DIR")
    System.put_env("SQUARE_PHOTO_DIR", dir)

    on_exit(fn ->
      if previous,
        do: System.put_env("SQUARE_PHOTO_DIR", previous),
        else: System.delete_env("SQUARE_PHOTO_DIR")
    end)

    %{s: Demo.reset!()}
  end

  test "property is restricted to staff with assigned work", %{conn: conn, s: s} do
    assert is_nil(Passport.summary(%{s | agency_id: 2}, 204))
    p = Passport.assigned_property(s, 204)
    assert [%{path: "/properties/204"}] = Passport.search(Scope.demo(2), p.name)
    assert [] == Passport.search(Scope.demo(3), p.name)
    refute Passport.assigned_property(Scope.demo(3), 204)
    assert is_nil(Passport.summary(Scope.demo(3), 204))
    assert %{terms: [%{tenancy: %{id: 601}}]} = Passport.summary(Scope.demo(2), 204)
    {:ok, view, _} = live(conn, "/properties")
    assert has_element?(view, "#properties-204")
    {:ok, view, _} = live(conn, "/properties/204")
    assert has_element?(view, "a[href='/rentals/601']")
    assert has_element?(view, "a[href='/maintenance?property_id=204']")

    assert {:error, {:live_redirect, %{to: "/properties"}}} =
             live(init_test_session(conn, %{"actor_id" => 3}), "/properties/204")
  end

  test "payment balances and dates are independent from key handover and deposit refund", %{
    conn: conn,
    s: s
  } do
    day = %{"date" => "2027-05-04"}
    assert {:error, _} = Rentals.handover(Scope.demo(3), 601, "arrival", day)
    assert {:error, _} = Rentals.handover(s, 601, "departure", day)
    assert {:error, _} = Rentals.handover(s, 601, "arrival", %{"date" => "2027-05-05"})
    {:ok, view, _} = live(conn, "/rentals/601")
    view |> form("#handover-arrival") |> render_submit()
    assert has_element?(view, "#handover-departure")
    view |> form("#handover-departure") |> render_submit()
    assert has_element?(view, "#handover-settle")

    for amount <- ["1", "-1", "3600.01"] do
      assert {:error, _} = Rentals.handover(s, 601, "settle", Map.put(day, "deducted", amount))
    end

    view |> form("#handover-settle", handover: %{deducted: "45.50"}) |> render_change()
    assert has_element?(view, "#refund-preview", "RM3,554.50")

    view
    |> form("#handover-settle", handover: %{deducted: "45.50", reason: "Wall repair"})
    |> render_submit()

    assert has_element?(view, "#deposit-result", "RM3,554.50")
    refute has_element?(view, "#handover-settle")

    assert %{
             move_in_on: ~D[2027-05-01],
             move_out_on: ~D[2027-05-04],
             deducted: 4550,
             settled_on: ~D[2027-05-04]
           } = Rentals.get(s, 601)

    assert {:error, _} = Rentals.handover(s, 601, "settle", Map.put(day, "deducted", "0"))
    assert Rentals.ledger(s, 601).totals.overdue == 180_000
    refute Rentals.available?(s, 306, ~D[2027-05-04], ~D[2027-05-06])
    {:ok, view, _} = live(conn, "/properties/204?tab=history")
    assert has_element?(view, "#property-history", "Deposit settled")
  end

  test "activation carries the deposit exactly once and bills the new term separately", %{
    s: s,
    conn: conn
  } do
    propose(s)
    {:ok, view, _} = live(conn, "/rentals/601")
    view |> element("#activate-renewal") |> render_click()
    assert [old, next] = Rentals.list(s)
    assert_redirect(view, "/rentals/#{next.id}")
    assert old.end_date == ~D[2028-04-30]
    assert next.previous_tenancy_id == old.id
    assert next.deposit == old.deposit
    assert next.tenant_ids == old.tenant_ids
    assert {:ok, ^next} = Rentals.activate_renewal(s, 601)
    assert [%{period: ~D[2028-05-01], amount: 195_000}] = Rentals.ledger(s, next.id).charges
    assert Rentals.ledger(s, 601).totals.overdue == 180_000
    refute Rentals.renewal(s, 601).window
    refute Rentals.available?(s, 306, ~D[2028-05-04], ~D[2028-05-06])
    {:ok, view, _} = live(conn, "/rentals/601")
    assert has_element?(view, "#next-term a[href='/rentals/#{next.id}']")
    refute has_element?(view, "#handover-departure")
  end

  test "activation rechecks space availability after a proposal", %{s: s} do
    propose(s)

    assert {:ok, _} =
             Rentals.activate(s, %{
               request_id: "another",
               agent_id: 2,
               space_id: 306,
               owner_id: 101,
               tenant_ids: [105],
               start_date: ~D[2028-06-01],
               end_date: ~D[2028-10-01],
               rent: 215_000,
               deposit: 0,
               billing_day: 1
             })

    assert {:error, _} = Rentals.activate_renewal(s, 601)
    assert length(Rentals.list(s)) == 2
    refute Rentals.renewal(s, 601).renewed
  end

  test "only the latest reviewed proposal can be activated", %{s: s, conn: conn} do
    propose(s)
    previous = Rentals.renewal(s, 601).record
    {:ok, view, _} = live(conn, "/rentals/601")
    view |> element("#revise-proposal") |> render_click()
    assert has_element?(view, "#renewal-proposal")
    view |> form("#renewal-proposal", proposal: %{rent: "1990"}) |> render_submit()
    assert {:error, _} = Rentals.activate_renewal(s, 601, previous)

    assert {:ok, %{rent: 199_000}} =
             Rentals.activate_renewal(s, 601, Rentals.renewal(s, 601).record)

    assert {:error, _} = Rentals.revise_proposal(s, 601, Rentals.renewal(s, 601).record)
  end

  test "a mid-month renewal skips the calendar month charged to the preceding term", %{s: s} do
    assert {:ok, short} =
             Rentals.activate(s, %{
               request_id: "short",
               agent_id: 2,
               space_id: 301,
               owner_id: 101,
               tenant_ids: [105],
               start_date: ~D[2027-05-02],
               end_date: ~D[2027-05-12],
               rent: 150_000,
               deposit: 0,
               billing_day: 1
             })

    assert {:ok, _} = Rentals.interest(s, short.id, "interested")
    assert {:ok, _} = Rentals.propose(s, short.id, %{end_date: ~D[2027-08-01], rent: 160_000})
    assert {:ok, renewed} = Rentals.activate_renewal(s, short.id)
    Demo.advance(s, 29)
    Rentals.run(s)
    assert [%{period: ~D[2027-05-01]}] = Rentals.ledger(s, short.id).charges
    assert [%{period: ~D[2027-06-01]}] = Rentals.ledger(s, renewed.id).charges
  end

  test "expired offers are retained for reference without a dead activation button", %{
    s: s,
    conn: conn
  } do
    propose(s)
    Demo.advance(s, 92)
    assert {:error, _} = Rentals.activate_renewal(s, 601)
    {:ok, view, _} = live(conn, "/rentals/601")
    assert has_element?(view, "#proposed-term")
    refute has_element?(view, "#activate-renewal")
    refute has_element?(view, "#revise-proposal")
  end

  defp propose(s) do
    Demo.advance(s, 272)
    assert {:ok, _} = Rentals.interest(s, 601, "interested")
    assert {:ok, _} = Rentals.propose(s, 601, %{end_date: ~D[2029-04-30], rent: 195_000})
  end

  test "a private document needs an explicit access grant, rechecked on every download", %{
    s: s,
    conn: conn,
    tmp_dir: dir
  } do
    pdf = Path.join(dir, "note.pdf")
    bytes = "%PDF-1.4\n%%EOF\n"
    File.write!(pdf, bytes)
    {:ok, token} = Portals.issue(s, 101, "owner")
    {:ok, tenant} = Portals.issue(s, 104, "tenant")

    {:ok, f} =
      Passport.attach(
        s,
        204,
        %{"kind" => "document", "label" => "Title deed"},
        {pdf, "application/pdf"}
      )

    path = "/passport-files/#{f.id}"
    assert response(get(conn, path), 200) == bytes
    assert response(get(build_conn(), path), 404) == ""
    assert response(get(init_test_session(conn, %{"actor_id" => 3}), path), 404) == ""
    assert response(get(conn, path, %{token: token}), 404) == ""
    assert [] == Passport.shared(token)
    assert {:error, _} = Passport.share(s, f.id, "tenant")
    assert {:error, _} = Passport.share(Scope.demo(3), f.id, "owner")
    assert {:ok, _} = Passport.share(s, f.id, "owner")
    assert response(get(build_conn(), path, %{token: token}), 200) == bytes
    assert response(get(build_conn(), path, %{token: tenant}), 404) == ""
    {:ok, view, _} = live(conn, "/portal/#{token}")
    assert has_element?(view, "#portal-passport a[download]")
    refute has_element?(view, "#portal-passport form")
    {:ok, _} = Portals.revoke(s, 101, "owner")
    assert response(get(build_conn(), path, %{token: token}), 404) == ""
    assert [] == Passport.shared(token)
  end

  test "a portal sees only the document for its own tenancy on the same property", %{
    s: s,
    conn: conn
  } do
    {:ok, token} = Portals.issue(s, 104, "tenant")

    assert {:ok, another} =
             Rentals.activate(s, %{
               request_id: "later",
               agent_id: 2,
               space_id: 306,
               owner_id: 101,
               tenant_ids: [105],
               start_date: ~D[2028-06-01],
               end_date: ~D[2029-04-01],
               rent: 150_000,
               deposit: 0,
               billing_day: 1
             })

    {:ok, view, _} = live(conn, "/properties/204?tab=documents&tenancy_id=601")

    for id <- [601, another.id] do
      upload =
        file_input(view, "#passport-form", :attachment, [
          %{name: "lease.pdf", content: "%PDF-1.4\n%%EOF\n", type: "application/pdf"}
        ])

      render_upload(upload, "lease.pdf")

      view
      |> form("#passport-form", file: %{label: "Lease #{id}", tenancy_id: to_string(id)})
      |> render_submit()

      [latest | _] = Passport.summary(s, 204).files
      assert latest.tenancy_id == id
      view |> form("#access-#{latest.id}", access: %{audience: "both"}) |> render_submit()
    end

    assert [%{tenancy_id: 601}] = Passport.shared(token)
    [future, current] = Passport.summary(s, 204).files
    refute Passport.file(token, future.id)
    assert Passport.file(token, current.id)
  end

  test "room comparisons stay with their tenancy and only shared photos appear in the portal", %{
    s: s,
    conn: conn
  } do
    {:ok, tenant} = Portals.issue(s, 104, "tenant")
    {:ok, owner} = Portals.issue(s, 101, "owner")
    {:ok, view, _} = live(conn, "/properties/204?tab=inspections&tenancy_id=601")

    attrs = %{
      "kind" => "arrival",
      "label" => "Kitchen",
      "condition" => "Tiled floor",
      "tenancy_id" => "601"
    }

    assert {:error, _} = Passport.attach(s, 201, attrs, {@photo, "image/jpeg"})

    for {stage, label, note} <- [
          {"arrival", "Kitchen", "Tiled floor"},
          {"departure", "kitchen", "Cracked tile"}
        ] do
      upload =
        file_input(view, "#passport-form", :attachment, [
          %{name: "room.jpg", content: File.read!(@photo), type: "image/jpeg"}
        ])

      render_upload(upload, "room.jpg")

      view
      |> form("#passport-form", file: %{kind: stage, label: label, condition: note})
      |> render_submit()

      if stage == "arrival" do
        view |> element("#rooms button[id^='compare-']") |> render_click()
        assert has_element?(view, "#file_label[value='Kitchen']")
        assert has_element?(view, "#file_kind option[value='departure'][selected]")
      end
    end

    assert [%{arrival: [before], departure: [after_photo]}] =
             Passport.summary(s, 204).files |> Passport.rooms()

    assert has_element?(view, "#rooms-#{after_photo.id} figure img")
    view |> form("#access-#{before.id}", access: %{audience: "tenant"}) |> render_submit()
    assert [%{condition: "Tiled floor"}] = Passport.shared(tenant)
    assert [] = Passport.shared(owner)

    assert response(get(build_conn(), "/passport-files/#{after_photo.id}", %{token: tenant}), 404) ==
             ""

    assert response(get(build_conn(), "/passport-files/#{before.id}", %{token: tenant}), 200) !=
             ""

    assert {:ok, _} = Passport.share(s, before.id, "staff")
    assert [] = Passport.shared(tenant)
    assert [] = Passport.summary(Demo.reset!(), 204).files
  end
end
