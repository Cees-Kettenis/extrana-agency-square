defmodule Square.InsightsTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Clock, CRM, Demo, Insights, Inventory, Rentals, Repo, Scope}

  setup do
    s = Demo.reset!()
    %{s: s, a: Scope.demo(2), b: Scope.demo(3)}
  end

  defp suggestion(scope, category),
    do: Enum.find(Insights.feed(scope), &(&1.category == category))

  defp publish(s) do
    assert {:ok, _} = Inventory.transition(s, 404, "withdrawn")
    assert {:ok, _} = Inventory.transition(s, 404, "published")
  end

  defp note(s, recipient, uuid \\ Ecto.UUID.generate()) do
    Insights.post(
      s,
      "enquiry",
      "501",
      %{"body" => "Confirm the keys", "mention_id" => recipient},
      uuid
    )
  end

  test "a new complete match is offered once, until shortlisted or withdrawn", %{s: s, a: a, b: b} do
    refute suggestion(s, "New match")
    publish(s)
    assert %{path: "/enquiries/501?matches=1", title: title} = suggestion(a, "New match")
    assert title =~ "Courtyard"
    refute suggestion(b, "New match")
    assert {:ok, _} = CRM.shortlist(a, 501, 404, true)
    refute suggestion(s, "New match")
    assert {:ok, _} = CRM.shortlist(a, 501, 404, false)
    assert suggestion(s, "New match")
    assert {:ok, _} = Inventory.transition(s, 404, "withdrawn")
    refute suggestion(a, "New match")
  end

  test "an unanswered enquiry and a past slot have distinct next steps", %{s: s, a: a, b: b} do
    refute suggestion(s, "Follow-up")
    assert {:ok, _} = Demo.advance(s, 2)
    assert %{id: key, path: "/enquiries/501"} = suggestion(a, "Follow-up")
    refute suggestion(b, "Follow-up")
    assert %{path: "/calendar/801"} = suggestion(b, "Viewing")
    assert {:error, :unavailable} = Insights.choose(b, key, "dismiss")
    assert {:ok, _} = Insights.choose(a, key, "snooze")
    refute suggestion(a, "Follow-up")
    assert [%{id: ^key, until: ~D[2027-05-07]}] = Insights.list(a, "snoozed")
    assert suggestion(s, "Follow-up")
    assert {:ok, _} = Demo.advance(s, 1)
    assert suggestion(a, "Follow-up")

    assert {:ok, _} =
             CRM.update_enquiry(s, 501, %{"status" => "contacted", "follow_up" => "2027-05-08"})

    refute suggestion(a, "Follow-up")
    assert {:error, :unavailable} = Insights.choose(a, key, "pin")
  end

  test "long vacancy, quiet owner and upcoming renewal use actual dates", %{s: s, a: a} do
    publish(s)
    assert {:ok, _} = Demo.advance(s, 45)
    assert %{path: "/listings/404"} = suggestion(a, "Vacancy")
    assert %{path: "/contacts/101"} = suggestion(a, "Owner")
    refute suggestion(s, "Renewal")
    assert {:ok, _} = Demo.advance(s, 230)
    assert %{path: "/rentals/601#renewal"} = suggestion(a, "Renewal")
  end

  test "late periods use current ledger balances and clear on settlement", %{s: s, a: a} do
    refute suggestion(a, "Rent")
    assert {:ok, _} = Demo.advance(s, 30)
    assert {:ok, _} = Rentals.run(s)
    assert %{path: "/rentals/601", detail: detail} = suggestion(a, "Rent")
    assert detail =~ Square.Money.format(360_000)

    attrs = %{
      date: Clock.today(s),
      method: "Bank transfer",
      amount: 180_000,
      request_id: "receipt-1",
      reference: "receipt-1"
    }

    assert {:ok, _} = Rentals.pay(s, 601, attrs)
    assert suggestion(a, "Rent").detail =~ Square.Money.format(180_000)

    assert {:ok, receipt} =
             Rentals.pay(s, 601, %{attrs | request_id: "receipt-2", reference: "receipt-2"})

    refute suggestion(a, "Rent")
    assert {:ok, _} = Rentals.reverse(s, receipt.id, "Incorrect payment")
    assert suggestion(a, "Rent")
  end

  test "threads resolve the actual record and exclude other assignments", %{s: s, a: a, b: b} do
    for {type, id} <- [
          {"listing", 401},
          {"enquiry", 501},
          {"tenancy", 601},
          {"property", 201},
          {"contact", 101}
        ] do
      assert %{subject: %{id: ^id}} = Insights.thread(a, type, id)

      assert {:ok, _} =
               Insights.post(a, type, id, %{"body" => "Latest news"}, Ecto.UUID.generate())

      refute Insights.thread(b, type, id)
    end

    assert %{subject: %{link: "/calendar/801"}} = Insights.thread(b, "booking", 801)
    refute Insights.thread(a, "booking", 801)
    assert 5 == length(Insights.recent(s))
    assert [] == Insights.recent(b)
    refute Insights.thread(s, "invalid", 501)
    refute Insights.thread(s, "enquiry", "oops")
  end

  test "handover transfers notes but does not let mentions bypass access", %{s: s, a: a, b: b} do
    uuid = Ecto.UUID.generate()
    assert {:error, _} = note(s, "3")
    assert {:ok, n} = note(s, "2", uuid)
    assert {:error, _} = note(s, "2", uuid)
    assert [%{body: "Confirm the keys"}] = Insights.thread(a, "enquiry", 501).notes
    assert 1 == Insights.unread_count(a)
    assert 0 == Insights.unread_count(s)
    assert {:error, :unavailable} = Insights.choose(b, "mention-#{n.id}", "dismiss")
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    assert 0 == Insights.unread_count(a)
    assert [] == Insights.recent(a)
    assert [] == Insights.thread(b, "enquiry", 501).unread
    assert [^n] = Insights.thread(b, "enquiry", 501).notes
    assert {:error, _} = note(a, "1")
    assert {:ok, _} = note(b, "1")
    assert 1 == Insights.unread_count(s)
  end

  test "foreign agency manager cannot read a thread or be mentioned", %{s: s} do
    Repo.insert_all("agencies", [%{id: 99, name: "Other", clock: Clock.now(s)}])
    Repo.insert_all("actors", [%{id: 99, agency_id: 99, name: "Sam", role: "manager"}])
    other = Scope.fetch(99, 99)
    assert {:ok, _} = note(s, "2")
    assert {:error, _} = note(s, "99")
    refute Insights.thread(other, "enquiry", 501)
    assert [] == Insights.recent(other)
    assert {:error, _} = note(other, "")
    assert [] == Insights.feed(other)
    Demo.reset!()
    assert [] == Insights.recent(s)
  end

  test "inbox allows pinning, snoozing, restoring and opening linked mentions", %{
    conn: conn,
    a: a
  } do
    assert {:ok, v, _} = live(conn, "/inbox?record=enquiry&id=501")
    v |> form("#team-note", note: %{body: "   "}) |> render_submit()
    assert has_element?(v, "#team-note [role=alert]")
    v |> form("#team-note", note: %{body: "Meet at the lift", mention_id: "2"}) |> render_submit()
    [%{id: id}] = Insights.thread(a, "enquiry", 501).notes
    assert has_element?(v, "#notes-#{id}")
    agent = Plug.Test.init_test_session(build_conn(), %{"actor_id" => 2})
    assert {:ok, inbox, _} = live(agent, "/inbox")
    assert has_element?(inbox, "#open-mention-#{id}")
    inbox |> element("#pin-mention-#{id}") |> render_click()
    assert suggestion(a, "Mention").pinned
    inbox |> element("#snooze-mention-#{id}") |> render_click()
    assert Insights.unread_count(a) == 0
    inbox |> element("#inbox-snoozed") |> render_click()
    inbox |> element("#restore-mention-#{id}") |> render_click()
    assert Insights.unread_count(a) == 1
    inbox |> element("#inbox-notes") |> render_click()
    inbox |> element("#threads-#{id}") |> render_click()
    inbox |> element("#read-note-#{id}") |> render_click()
    assert Insights.unread_count(a) == 0
    refute has_element?(inbox, "#read-note-#{id}")
    assert [%{category: "Mention"}] = Insights.list(a, "dismissed")
  end

  test "a listing with many enquiries and no appointments needs a review", %{s: s, a: a} do
    for i <- 1..2 do
      assert {:ok, _} =
               CRM.intake(s.agency_id, 403, %{
                 "name" => "Fictional Renter #{i}",
                 "email" => "renter#{i}@example.invalid"
               })
    end

    assert %{path: "/listings/403"} = suggestion(a, "Listing")
    Demo.advance(s, 30)
    refute suggestion(a, "Listing")
  end

  test "leave reminders are visible only to managers and expire with cover", %{s: s, a: a} do
    assert {:ok, _} =
             Square.Tools.schedule(s, %{
               "agent_id" => "2",
               "cover_id" => "3",
               "starts_on" => "2027-05-06",
               "ends_on" => "2027-05-08"
             })

    assert %{path: "/coverage"} = suggestion(s, "Leave")
    refute suggestion(a, "Leave")
    Demo.advance(s, 5)
    refute suggestion(s, "Leave")
  end

  test "invalid note bodies do not reach the database", %{s: s} do
    for body <- ["", "    ", String.duplicate("x", 1501), String.duplicate("x\u0301", 800), <<0>>] do
      assert {:error, _} =
               Insights.post(s, "listing", 401, %{"body" => body}, Ecto.UUID.generate())
    end

    assert [] == Insights.recent(s)
  end

  test "a thread URL fails closed when the user is no longer assigned", %{s: s} do
    assert {:ok, _} = note(s, "2")
    agent = Plug.Test.init_test_session(build_conn(), %{"actor_id" => 2})
    assert {:ok, view, _} = live(agent, "/inbox?record=enquiry&id=501")
    assert has_element?(view, "#team-note")
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    assert_patch(view, "/inbox")
    refute has_element?(view, "#team-note")
    assert {:error, {_, %{to: "/inbox"}}} = live(agent, "/inbox?record=enquiry&id=501")
  end

  test "a room listing assignment never unlocks whole-property notes", %{s: s, b: b} do
    assert {:ok, _} = Inventory.bulk_update(s, [403], %{"action" => "assign", "agent_id" => "3"})
    assert Insights.thread(b, "listing", 403)
    refute Insights.thread(b, "property", 202)

    assert {:error, _} =
             Insights.post(
               s,
               "property",
               202,
               %{"body" => "Private", "mention_id" => "3"},
               Ecto.UUID.generate()
             )
  end

  test "unconfirmed viewing prompts clear at confirmation and return after the slot", %{
    s: s,
    a: a
  } do
    attrs = %{
      enquiry_id: 501,
      starts_at: Clock.utc(~D[2027-05-05], ~T[10:00:00]),
      duration: 60,
      available_from: ~T[09:00:00],
      available_until: ~T[18:00:00],
      meeting_location: "Lobby"
    }

    assert {:ok, b} = Square.Viewings.book(s, attrs)
    assert %{id: key} = suggestion(a, "Viewing")
    assert {:ok, _} = Insights.choose(a, key, "dismiss")
    assert {:ok, _} = Square.Viewings.confirm(s, b.id)
    refute suggestion(a, "Viewing")
    assert [] == Insights.list(a, "dismissed")
    assert {:ok, _} = Demo.advance(s, 2)
    assert %{id: new_key} = suggestion(a, "Viewing")
    refute new_key == key
    assert {:ok, _} = Square.Viewings.complete(s, b.id, "Second visit requested")
    refute suggestion(a, "Viewing")
  end

  test "duplicate contact suggestions resolve with a manual review", %{s: s, a: a} do
    assert {:ok, e} =
             CRM.intake(s.agency_id, 403, %{
               "name" => "Farah Lee",
               "email" => "farah.lee@example.invalid"
             })

    assert e.pending_review
    refute Insights.thread(a, "enquiry", e.id)
    assert suggestion(a, "Contact").path == "/enquiries/#{e.id}#review-contact"
    assert {:ok, _} = CRM.review(s, e.id, "105")
    refute suggestion(a, "Contact")
    assert Insights.thread(a, "enquiry", e.id)
  end

  test "a mention updates Today, the inbox and unread badge on open screens", %{s: s} do
    agent = Plug.Test.init_test_session(build_conn(), %{"actor_id" => 2})
    assert {:ok, today, _} = live(agent, "/today")
    assert {:ok, inbox, _} = live(agent, "/inbox")
    refute has_element?(today, "#navigation .mention-count")
    assert {:ok, n} = note(s, "2")
    assert has_element?(today, "#tips-mention-#{n.id}")
    assert has_element?(today, "#navigation .mention-count")
    assert has_element?(inbox, "#navigation .mention-count")
    inbox |> element("#dismiss-mention-#{n.id}") |> render_click()
    refute has_element?(inbox, "#navigation .mention-count")
    refute has_element?(today, "#navigation .mention-count")
    refute has_element?(today, "#tips-mention-#{n.id}")
  end
end
