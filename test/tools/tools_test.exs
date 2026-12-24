defmodule Square.ToolsTest do
  use Square.DataCase
  alias Square.{Accounts, Clock, Communications, CRM, Demo, Scope, Tasks, Tools, Viewings}
  alias Square.Tools.CSV

  setup do
    %{s: Demo.reset!()}
  end

  @plan %{
    "agent_id" => "2",
    "cover_id" => "3",
    "starts_on" => "2027-05-05",
    "ends_on" => "2027-05-06"
  }
  @sheet """
  name,email,phone,roles
  "Hu, Lin",lin@example.invalid,,owner|buyer
  Again,LIN@example.invalid,,owner
  Existing,sofia.tan@example.invalid,,tenant
  Existing phone,,+60 (000) 000 102,buyer
  Bad email,no,,buyer
  Bad role,role@example.invalid,,stranger
  Missing fields
  """

  test "preview normalises and skips duplicates without merging or approving marketing", %{s: s} do
    assert {:ok,
            %{count: 1, rows: [first, repeat, email, phone, invalid, role, missing]} = review} =
             Tools.preview(s, @sheet, "2")

    assert first.attrs["name"] == "Hu, Lin"
    assert is_nil(first.reason)
    assert repeat.reason == "Repeated in this file"
    assert email.existing_id == 101
    assert phone.existing_id == 102
    assert Enum.all?([invalid, role, missing], &is_binary(&1.reason))
    assert length(CRM.contacts(s)) == 6
    assert {:ok, 1} = Tools.import_contacts(s, review)
    assert {:error, _} = Tools.import_contacts(s, review)
    assert length(CRM.contacts(s)) == 7
    contact = Enum.find(CRM.contacts(s), &(&1.email == "lin@example.invalid"))
    assert contact.agent_id == 2
    assert Enum.sort(contact.roles) == ["buyer", "owner"]
    assert CRM.contact(s, 101).roles == ["owner"]
  end

  test "spreadsheet handles escaped quotes, UTF8, malformed input and formula prefixes" do
    assert {:ok, [%{"name" => "Lim, \"Kit\" 雪"}]} =
             CSV.parse(
               CSV.encode([
                 CSV.header(),
                 ["Lim, \"Kit\" 雪", "snow@example.invalid", "+60000001020", "buyer"]
               ])
             )

    assert {:error, _} = CSV.parse("name,phone,email,roles\n\"Unclosed")
    assert {:error, _} = CSV.parse(<<255>>)

    assert {:error, _} =
             CSV.parse(
               "name,phone,email,roles\n" <> String.duplicate("A,,a@example.invalid,buyer\n", 251)
             )

    assert CSV.encode([["=1+1", " @test"]]) == "\uFEFF\"'=1+1\",\"' @test\"\r\n"
  end

  test "manager exports keep private details out of portal feed", %{s: s} do
    assert {:ok, portal} = Tools.export(s, "listings")
    assert portal =~ "/homes/403"
    refute portal =~ "Sofia Tan"
    refute portal =~ "example.invalid"
    refute portal =~ "private"
    assert {:ok, contacts} = Tools.export(s, "contacts")
    assert {:ok, %{count: 0}} = Tools.preview(s, contacts, 1)
    assert {:ok, leads} = Tools.export(s, "enquiries")
    assert leads =~ "Farah Lee"
  end

  test "only the current manager may import, export or change colleagues' records", %{s: s} do
    a = Scope.demo(2)
    assert {:error, :forbidden} = Tools.preview(a, @sheet, 2)
    assert {:error, :forbidden} = Tools.export(%{a | role: :manager}, "contacts")
    assert {:error, :forbidden} = Tools.schedule(a, @plan)
    assert {:error, :forbidden} = Tools.reassign(a, %{501 => 2}, 3)
    assert {:ok, 0} = Tools.schedule(s, @plan)
    [plan] = Tools.upcoming(s)
    Repo.insert_all("agencies", [%{id: 99, name: "Other", clock: ~U[2027-05-04 01:00:00Z]}])
    Repo.insert_all("actors", [%{id: 90, agency_id: 99, name: "Other", role: "manager"}])
    other = Scope.fetch(99, 90)
    assert {:ok, csv} = Tools.export(other, "contacts")
    refute csv =~ "example.invalid"
    assert Tools.upcoming(other) == []
    assert {:error, _} = Tools.cancel(other, plan.id)
    assert {:error, _} = Tools.schedule(other, @plan)
    assert {:error, _} = Tools.reassign(other, %{501 => 2}, 90)
    assert {:error, _} = Tools.preview(other, @sheet, 3)
    assert [^plan] = Tools.upcoming(s)
  end

  test "booked viewings reserve the cover calendar immediately and prevent overlap", %{s: s} do
    plan = %{@plan | "agent_id" => "3", "cover_id" => "2"}
    assert {:ok, 1} = Tools.schedule(s, plan)
    assert %{agent_id: 2, revision: 2} = Viewings.get(s, 801)
    assert CRM.enquiry(s, 502).agent_id == 2
    assert Tools.absent?(s, 3, ~D[2027-05-06])

    assert Tools.busy(s, 3, ~D[2027-05-04]) == [
             {Clock.utc(~D[2027-05-05], ~T[00:00:00]), Clock.utc(~D[2027-05-07], ~T[00:00:00])}
           ]

    assert {:error, _} = Tools.schedule(s, plan)
    assert {:error, _} = Tools.schedule(s, @plan)
    assert {:error, _} = Accounts.update(s, 2, %{"action" => "disable", "replacement_id" => "3"})
    assert [%{path: "/coverage"}] = Tools.coverage_alerts(s)
    assert Enum.any?(Square.Insights.feed(s), &(&1.path == "/coverage"))
    assert Tools.coverage_alerts(Scope.demo(2)) == []
    [saved] = Tools.upcoming(s)
    assert {:ok, :ended} = Tools.cancel(s, saved.id)
    assert Tools.upcoming(s) == []
    refute Tools.absent?(s, 3, ~D[2027-05-06])
    assert :ok = Tools.can_deactivate(s, 2)
    assert Viewings.get(s, 801).agent_id == 2
  end

  test "absent agent is blocked on the calendar with alternatives after leave", %{s: s} do
    assert {:ok, 0} = Tools.schedule(s, @plan)

    assert {:error, {:conflict, alternatives}} =
             Viewings.book(s, %{
               enquiry_id: 501,
               starts_at: Clock.utc(~D[2027-05-05], ~T[11:00:00]),
               duration: 60,
               available_from: ~T[09:00:00],
               available_until: ~T[18:00:00],
               meeting_location: "Lobby"
             })

    assert alternatives != []

    assert Enum.all?(
             alternatives,
             &Date.after?(NaiveDateTime.to_date(Clock.local(&1)), ~D[2027-05-06])
           )
  end

  test "calendar conflict rolls back cover, visits and reminders", %{s: s} do
    assert {:ok, _} =
             Viewings.book(s, %{
               enquiry_id: 501,
               starts_at: Clock.utc(~D[2027-05-05], ~T[14:00:00]),
               duration: 60,
               available_from: ~T[09:00:00],
               available_until: ~T[18:00:00],
               meeting_location: "Garden gate"
             })

    original = Communications.messages(s)
    assert {:error, _} = Tools.schedule(s, @plan)
    assert [] = Tools.upcoming(s)
    assert CRM.enquiry(s, 501).agent_id == 2
    assert original == Communications.messages(s)
  end

  test "scheduled start transfers open work once and routes incoming enquiries only while away",
       %{s: s} do
    assert {:ok, 0} = Tools.schedule(s, @plan)
    assert Tools.cover(s, 2) == 2
    assert {:ok, 0} = Tools.run(s)
    assert CRM.enquiry(s, 501).agent_id == 2
    assert {:ok, _} = Demo.advance(s, 1)
    assert {:ok, n} = Tools.run(s)
    assert n >= 2
    assert CRM.enquiry(s, 501).agent_id == 3
    assert Tasks.lookup(s, "owner:102").agent_id == 3
    assert {:ok, 0} = Tools.run(s)

    assert {:ok, %{agent_id: 3}} =
             CRM.intake(1, 403, %{"name" => "Qin", "email" => "qin@example.invalid"})

    assert {:ok, _} = Demo.advance(s, 2)
    assert [] = Tools.upcoming(s)

    assert {:ok, %{agent_id: 2}} =
             CRM.intake(1, 403, %{"name" => "Boon", "email" => "boon@example.invalid"})

    assert CRM.enquiry(s, 501).agent_id == 3
  end

  test "batch reassignment rejects stale selections and moves linked viewings", %{s: s} do
    assert {:error, _} = Tools.reassign(s, %{501 => 2, 502 => 2}, 1)
    assert CRM.enquiry(s, 501).agent_id == 2
    assert {:ok, 2} = Tools.reassign(s, %{501 => 2, 502 => 3}, 1)
    assert CRM.enquiry(s, 501).agent_id == 1
    assert Viewings.get(s, 801).agent_id == 1
    assert {:error, _} = Tools.reassign(s, %{501 => 2}, 3)
  end
end
