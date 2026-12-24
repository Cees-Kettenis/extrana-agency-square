defmodule Square.AssistantTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Activity, Assistant, CRM, Demo, Inventory, Repo, Scope}
  alias Square.Assistant.{Reader, Terms}

  @document """
  First day: 01/07/2027
  Last day: 30/06/2028
  Monthly rent: RM 1,025.75
  Deposit: RM 1,500
  Billing day: 3rd of each month
  """

  setup do
    %{s: Demo.reset!()}
  end

  @tag :guest
  test "a direct link only opens for assigned staff", %{conn: conn} do
    path = "/assistant?enquiry_id=501&tool=summary"
    assert {:error, {:redirect, %{to: "/login"}}} = live(conn, path)
    unrelated = init_test_session(conn, %{"actor_id" => 3})
    assert {:error, {:live_redirect, %{to: "/assistant"}}} = live(unrelated, path)
    assigned = init_test_session(conn, %{"actor_id" => 2})
    {:ok, view, _} = live(assigned, path)
    assert has_element?(view, "#draft_body", "Farah Lee")
  end

  test "staff choose an assigned record and review a description before it goes live", %{
    conn: conn,
    s: s
  } do
    {:ok, view, _} = live(conn, "/assistant")
    assert has_element?(view, "#choose-listing_id select[name=listing_id]")
    assert has_element?(view, "#choose-enquiry_id")
    assert has_element?(view, "#choose-tenancy_id")
    {:ok, editor, _} = live(conn, "/assistant?listing_id=403&language=ms")
    assert has_element?(editor, "#draft_body", "Bilik persendirian")
    refute has_element?(editor, "#draft_body", ~r/Lebuh Pakis|Daniel|commission|caretaker/)
    assert has_element?(editor, "#write-zh")
    params = %{draft: %{body: "Bilik dengan bilik air sendiri."}}
    original = Inventory.get(s, 403)
    editor |> form("#writing-form", params) |> render_submit()
    assert has_element?(editor, "#restore-draft")
    assert Inventory.get(s, 403) == original
    item = Assistant.open(s, %{"listing_id" => 403, "language" => "ms"})
    refute Assistant.saved(Scope.demo(2), item)
    assert Assistant.saved(s, item)
    editor |> element("#apply-draft") |> render_click()
    assert_redirect(editor, "/listings/403")
    listing = Inventory.get(s, 403)
    assert listing.description_ms == params.draft.body
    assert listing.description == original.description
    assert {:error, _} = Assistant.apply_review(s, item, %{"body" => "outdated"})
  end

  test "editable reply and internal handover stay separate from an approved note and follow-up",
       %{conn: conn, s: s} do
    {:ok, reply, _} = live(conn, "/assistant?enquiry_id=501&language=zh")
    assert has_element?(reply, "#draft_body", "Farah Lee")
    assert has_element?(reply, "#draft_body", "/homes/403")
    assert has_element?(reply, "#draft_body", "看房")
    assert has_element?(reply, "#assistant-viewing[href='/calendar/new?enquiry_id=501']")
    refute has_element?(reply, "#apply-draft")
    {:ok, note, _} = live(conn, "/assistant?enquiry_id=501&tool=note")

    assert %{"follow_up" => ~D[2027-05-05]} =
             Assistant.suggested_action(s, "Please call tomorrow.")

    before = CRM.enquiry(s, 501)

    note
    |> form("#writing-form", draft: %{body: "Wants a second visit.", schedule: true})
    |> render_change()

    assert has_element?(note, "#draft_follow_up")

    note
    |> form("#writing-form", draft: %{next_action: "Phone customer", follow_up: "2027-05-06"})
    |> render_change()

    assert CRM.enquiry(s, 501) == before
    note |> element("#apply-draft") |> render_click()
    assert_redirect(note, "/enquiries/501")
    assert %{next_action: "Phone customer", follow_up: ~D[2027-05-06]} = CRM.enquiry(s, 501)
    assert Enum.any?(Activity.list(s, "enquiry", 501), &(&1.detail =~ "Wants a second visit"))
    {:ok, handover, _} = live(conn, "/assistant?enquiry_id=501&tool=summary")
    assert has_element?(handover, "#draft_body", "Phone customer")
    assert has_element?(handover, "#draft_body", "Wants a second visit")
    assert Assistant.open(s, %{"enquiry_id" => 502, "tool" => "summary"}).body =~ "Viewing"
  end

  test "a confirmed visit produces a confirmation and opens that booking", %{conn: conn} do
    {:ok, view, _} = live(conn, "/assistant?enquiry_id=502")
    assert has_element?(view, "#draft_body", "confirmed for 2027-05-05 14:00")
    assert has_element?(view, "#assistant-viewing[href='/calendar/801']")
  end

  test "private agreement draft leaves the tenancy unchanged and can be read back", %{
    conn: conn,
    s: s
  } do
    item = Assistant.open(s, %{"tenancy_id" => "601"})
    assert item.body =~ "Kelvin Ong"
    assert item.body =~ "Sofia Tan"
    assert %{"rent" => "1800"} = Terms.extract(item.body)
    {:ok, view, _} = live(conn, "/assistant?tenancy_id=601")
    assert has_element?(view, "#print-draft")

    view
    |> form("#writing-form", draft: %{body: item.body <> " Additional clause"})
    |> render_submit()

    assert has_element?(view, "#restore-draft")
    assert Assistant.open(s, %{"tenancy_id" => 601}) == item
    view |> form("#writing-form", draft: %{body: "Temp"}) |> render_change()
    view |> element("#restore-draft") |> render_click()
    assert has_element?(view, "#draft_body", "Additional clause")
    view |> element("#discard-draft") |> render_click()
    refute has_element?(view, "#restore-draft")
    refute Assistant.saved(s, item)
    refute has_element?(view, "#draft_body", "Additional clause")
  end

  test "conversation excerpts reflect the latest terms and leave CRM alone", %{conn: conn, s: s} do
    {:ok, view, _} = live(conn, "/assistant?enquiry_id=501&tool=summary")

    messages = """
    Guest: Budget RM750
    Guest: I can now offer RM900
    Staff: Are you available tomorrow?
    Guest: Thank you!
    """

    view |> form("#conversation-source", source: %{text: messages}) |> render_submit()
    assert has_element?(view, "#draft_body", "Guest: I can now offer RM900")
    refute has_element?(view, "#draft_body", "Budget RM750")
    refute has_element?(view, "#draft_body", "Thank you!")
    assert has_element?(view, "#draft_body", "Are you available tomorrow?")
    refute Enum.any?(Activity.list(s, "enquiry", 501), &(&1.detail =~ "RM900"))
  end

  test "uploaded text is consumed and prefilled for review", %{conn: conn, s: s} do
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"status" => "won", "reason" => "Terms agreed"})
    {:ok, view, _} = live(conn, "/assistant?enquiry_id=501&tool=terms")
    file = %{name: "terms.txt", type: "text/plain", content: @document}
    view |> file_input("#terms-source", :document, [file]) |> render_upload(file.name)
    view |> form("#terms-source") |> render_submit()
    assert has_element?(view, "#draft_rent[value='1025.75']")
    assert has_element?(view, "#draft_deposit[value='1500']")
    refute has_element?(view, "#remove-document")
    refute has_element?(view, "#restore-draft")
  end

  @tag :tmp_dir
  test "extracts labelled amounts, excludes conflicts, malformed dates and invalid documents", %{
    tmp_dir: dir
  } do
    assert %{
             "billing_day" => "3",
             "start_date" => "2027-07-01",
             "end_date" => "2028-06-30",
             "rent" => "1025.75",
             "deposit" => "1500"
           } = Terms.extract(@document)

    assert %{} ==
             Terms.extract(
               "Monthly rent RM1,60\nDeposit RM80\nDeposit RM90\nFirst day 31/02/2027\nBilling day 32"
             )

    assert %{"rent" => "1850", "end_date" => "2029-02-28", "billing_day" => "1"} ==
             Terms.extract(
               "Monthly rent (RM): 1,850\nRent due on the 1st of each month\nLast day (inclusive): 28/02/2029\nDeposit -400"
             )

    path = Path.join(dir, "terms.txt")
    File.write!(path, @document)
    assert {:ok, %{"deposit" => "1500"}} = Reader.document(path)
    assert {:error, _} = Reader.voice(path)
    File.write!(path, <<0xFE, 0xFF>>)
    assert {:error, _} = Reader.document(path)
  end

  test "confirmed terms prefill conversion without creating a tenancy", %{conn: conn, s: s} do
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"status" => "won", "reason" => "Terms agreed"})
    {:ok, view, _} = live(conn, "/assistant?enquiry_id=501&tool=terms")
    view |> form("#terms-source", source: %{text: @document}) |> render_submit()
    assert has_element?(view, "#draft_rent[value='1025.75']")
    view |> form("#writing-form", draft: %{billing_day: "32"}) |> render_submit()
    assert has_element?(view, "#writer-error")
    result = view |> form("#writing-form", draft: %{billing_day: "4"}) |> render_submit()
    {:ok, review, _} = follow_redirect(result, conn)
    assert has_element?(review, "#terms_rent[value='1025.75']")
    assert has_element?(review, "#terms_billing_day[value='4']")
    assert is_nil(CRM.enquiry(s, 501).tenancy_id)
    item = Assistant.open(s, %{"enquiry_id" => 501, "tool" => "terms"})
    draft = Assistant.saved(s, item)
    assert %{} == Assistant.terms(Scope.demo(2), 501, draft.id)
    assert %{} == Assistant.terms(s, 502, draft.id)
  end

  test "reassigned and other-agency records cannot be opened or used", %{s: s} do
    Repo.insert_all("agencies", [%{id: 990, name: "Other", clock: ~U[2027-05-04 01:00:00Z]}])

    Repo.insert_all("actors", [%{id: 991, agency_id: 990, name: "Other manager", role: "manager"}])

    other = Scope.fetch(990, 991)
    agent = Scope.demo(2)

    for query <- [%{"listing_id" => 403}, %{"enquiry_id" => 501}, %{"tenancy_id" => 601}] do
      refute Assistant.open(other, query)
    end

    refute Assistant.open(Scope.demo(3), %{"listing_id" => 403})
    item = Assistant.open(agent, %{"enquiry_id" => 501, "tool" => "note"})
    assert {:ok, _} = Assistant.save(agent, item, %{"body" => "Private"})
    refute Assistant.saved(other, item)
    assert {:error, _} = Assistant.apply_review(other, item, %{"body" => "Unassigned"})
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => "3"})
    refute Assistant.saved(agent, item)
    assert {:error, _} = Assistant.apply_review(agent, item, %{"body" => "Unassigned"})
  end
end
