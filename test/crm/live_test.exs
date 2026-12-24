defmodule SquareWeb.CrmLiveTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Activity, Communications, CRM, Demo, Insights, Scope}

  setup do
    %{s: Demo.reset!()}
  end

  test "the customer request stays read-only and team notes follow the enquiry", %{
    conn: conn,
    s: s
  } do
    e = CRM.enquiry(s, 501)
    history = Activity.list(s, "enquiry", e.id)
    outbox = Communications.messages(s)
    {:ok, view, _} = live(conn, "/enquiries/501")
    assert has_element?(view, "#customer-message", e.message)

    assert has_element?(
             view,
             "#customer-enquiry #enquiry-assistant[href='/assistant?enquiry_id=501&tool=reply']"
           )

    refute has_element?(view, ".crm a[href^='/messages']")
    refute has_element?(view, "#enquiry-update [name='enquiry[message]']")

    view |> form("#enquiry-update") |> render_submit()
    assert has_element?(view, "#flash-info", "No changes")
    assert Activity.list(s, "enquiry", e.id) == history

    note = "Check the keys with reception"
    view |> form("#enquiry-update", enquiry: %{note: note}) |> render_submit()
    assert has_element?(view, "#flash-info", "No message sent")
    assert has_element?(view, "#crm-history li", note)
    refute has_element?(view, "#crm-history", e.next_action)
    assert CRM.enquiry(s, 501) == e
    assert Communications.messages(s) == outbox
    assert [%{body: ^note}] = Insights.thread(s, "enquiry", 501).notes
    refute Enum.any?(Activity.history(s), &(&1.detail == note))

    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    refute Insights.thread(Scope.demo(2), "enquiry", 501)
    refute Enum.any?(Activity.list(Scope.demo(2), "enquiry", 501), &(&1.detail == note))
    assert [%{body: ^note}] = Insights.thread(Scope.demo(3), "enquiry", 501).notes
  end

  test "replaying a team note cannot duplicate it or commit other changes", %{s: s} do
    attrs = %{"note" => "Call the caretaker", "note_request" => Ecto.UUID.generate()}
    assert {:ok, _} = CRM.update_enquiry(s, 501, attrs)
    assert {:error, _} = CRM.update_enquiry(s, 501, Map.put(attrs, "status", "contacted"))
    assert CRM.enquiry(s, 501).status == "new"
    assert [_] = Insights.thread(s, "enquiry", 501).notes
    refute Enum.any?(Activity.list(s, "enquiry", 501), &(&1.action == "handled"))
  end

  test "a private draft only leaves unanswered work after explicit confirmation", %{
    conn: conn,
    s: s
  } do
    e = CRM.enquiry(s, 501)
    outbox = Communications.messages(s)
    assert {:error, :not_found} = CRM.record_reply(Scope.demo(3), e.id)
    {:ok, writer, _} = live(conn, "/assistant?enquiry_id=501&tool=reply")
    writer |> form("#writing-form", draft: %{body: "How about tomorrow?"}) |> render_submit()
    assert has_element?(writer, "#copy-draft")
    assert CRM.enquiry(s, 501) == e
    writer |> element("#record-reply") |> render_click()
    assert_redirect(writer, "/enquiries/501")
    assert CRM.enquiry(s, 501).status == "contacted"
    assert {:error, _} = CRM.record_reply(s, e.id)
    events = Activity.list(s, "enquiry", e.id)
    assert Enum.count(events, &(&1.action == "Reply recorded manually")) == 1
    assert Enum.count(events, &(&1.action == "handled")) == 1
    refute Enum.any?(events, &(&1.detail =~ "tomorrow?"))
    assert Communications.messages(s) == outbox
  end

  test "old repeated task labels are condensed without erasing the original note", %{
    conn: conn,
    s: s
  } do
    Activity.log(s, "enquiry", 501, "New", "Ask about parking · Reply to enquiry")
    for _ <- 1..2, do: Activity.log(s, "enquiry", 501, "New", "Reply to enquiry")
    {:ok, view, _} = live(conn, "/enquiries/501")
    assert has_element?(view, "#crm-history", "Ask about parking")
    refute has_element?(view, "#crm-history", "Reply to enquiry")
    refute has_element?(view, "#crm-history li:nth-child(4)")
    assert length(Activity.list(s, "enquiry", 501)) == 4
  end

  test "owner form saves conversation, CTA opens preselected owner", %{conn: conn, s: s} do
    {:ok, list, _} = live(conn, "/owners")
    assert has_element?(list, "#owners a[href='/contacts/102']")
    {:ok, view, _} = live(conn, "/contacts/102")

    view
    |> form("#owner-update", owner: %{owner_stage: "secured", note: "Agreed new instructions"})
    |> render_submit()

    assert has_element?(view, "#owner-listing[href='/listings/new?owner_id=102']")
    assert has_element?(view, "#crm-history", "Agreed new instructions")
    assert CRM.contact(s, 102).owner_stage == "secured"
  end

  test "new contacts start with the selected role and cancel returns to the same filter", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, "/contacts?role=renter")
    view |> element("#new-contact") |> render_click()
    assert has_element?(view, "#contact-editor #role-renter[checked]:not([disabled])")
    assert has_element?(view, "#contact-editor #contact-method-help")
    assert has_element?(view, "#cancel-contact[href='/contacts?role=renter']")

    {:ok, owners, _} = live(conn, "/owners?stage=interested")
    {:ok, entry, _} = owners |> element("#add-owner") |> render_click() |> follow_redirect(conn)
    assert has_element?(entry, "#contact-editor #role-owner[checked][disabled]")
    assert has_element?(entry, "#cancel-contact[href='/owners?stage=interested']")
  end

  test "editing retains linked roles and allows adding another role", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, "/contacts/101?edit=1")
    assert has_element?(view, "#role-owner[disabled][checked]")
    view |> form("#contact-editor", contact: %{role_buyer: true}) |> render_submit()
    assert_patch(view, "/contacts/101")
    assert CRM.contact(s, 101).roles == ["owner", "buyer"]
  end

  test "contact and enquiry details offer direct phone and email links", %{conn: conn} do
    for path <- ["/contacts/105", "/enquiries/501"] do
      {:ok, view, _} = live(conn, path)
      assert has_element?(view, ".contact-links a[href='tel:+60000000105']")
      assert has_element?(view, ".contact-links a[href='mailto:farah.lee@example.invalid']")
    end
  end

  test "staff add multi-role contacts and manually capture referrals", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, "/contacts?new=1&role=owner")

    view
    |> form("#contact-editor",
      contact: %{name: "Tina Cheah", email: "tina@example.invalid", role_buyer: true}
    )
    |> render_submit()

    c = Enum.find(CRM.contacts(s), &(&1.name == "Tina Cheah"))
    assert c.roles == ["owner", "buyer"]
    assert_patch(view, "/contacts/#{c.id}")
    {:ok, v, _} = live(conn, "/enquiries?new=1&contact_id=#{c.id}")

    v
    |> form("#new-enquiry", enquiry: %{listing_id: 405, source: "Referral", budget: "990000"})
    |> render_submit()

    assert [%{source: "Referral", budget: 99_000_000}] = CRM.for_contact(s, c.id)
  end

  test "enquiry form rejects premature closure, persists edits and links the winning tenancy", %{
    conn: conn,
    s: s
  } do
    {:ok, index, _} = live(conn, "/enquiries")
    assert has_element?(index, "#enquiry-list a[href='/enquiries/501']")
    {:ok, view, _} = live(conn, "/enquiries/501")
    assert has_element?(view, "#book-viewing")
    view |> form("#enquiry-update", enquiry: %{status: "won"}) |> render_submit()
    assert has_element?(view, "#flash-error", "reason")
    assert CRM.enquiry(s, 501).status == "new"

    view
    |> form("#enquiry-update",
      enquiry: %{status: "won", reason: "Accepted", note: "Requested a desk"}
    )
    |> render_submit()

    assert has_element?(view, "#convert-rental[href='/convert/501']")
    assert has_element?(view, "#crm-history", "Requested a desk")
    refute has_element?(view, "#book-viewing")
  end

  test "other agents cannot open direct links", %{conn: conn} do
    agent = init_test_session(conn, %{"actor_id" => 3})

    for path <- [
          "/contacts/105",
          "/enquiries/501",
          "/contacts/bad-id",
          "/enquiries/999999999999999999999999999"
        ] do
      {:ok, view, _} = live(agent, path)
      assert has_element?(view, "#crm-unavailable")
    end
  end

  test "public duplicates require a deliberate link before booking", %{conn: conn} do
    {:ok, e} = CRM.intake(1, 401, %{"name" => "Farah", "email" => "farah.lee@example.invalid"})
    {:ok, view, _} = live(conn, "/enquiries/#{e.id}")
    refute has_element?(view, "#book-viewing")
    view |> element("#review-contact button[phx-value-target='105']") |> render_click()
    assert has_element?(view, "#book-viewing")
    assert has_element?(view, "a[href='/contacts/105']")
  end

  test "staff compare duplicate contact details before creating a separate record", %{
    conn: conn,
    s: s
  } do
    {:ok, view, _} = live(conn, "/contacts?new=1&role=owner")
    attrs = %{name: "Second person", phone: "+60000000101"}
    view |> form("#contact-editor", contact: attrs) |> render_submit()
    assert has_element?(view, "#contact_distinct")
    assert length(CRM.contacts(s)) == 6
    view |> form("#contact-editor", contact: %{distinct: true}) |> render_submit()
    assert length(CRM.contacts(s)) == 7
  end
end
