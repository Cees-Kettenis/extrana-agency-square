defmodule Square.CommunicationsTest do
  use Square.DataCase, async: true
  alias Square.{Clock, Communications, CRM, Demo, Inventory, Scope, Tasks}

  setup do
    s = Demo.base!()
    CRM.seed!(s)
    Communications.seed!(s)
    %{s: s}
  end

  @draft %{"segment" => "owner", "body" => "Hi {{name}} from {{agent}}."}

  test "approval records exclusions, deduplicates retries and rechecks permission", %{s: s} do
    assert {:ok, %{eligible: 2, excluded: 1} = p} = Communications.preview(s, @draft)
    assert hd(p.rows).body == "Hi Sofia Tan from Amir Tan."
    assert {:ok, campaign} = Communications.approve(s, p)
    assert {:ok, ^campaign} = Communications.approve(s, p)
    assert {:ok, _} = Communications.permission(s, 102, "marketing", false, "Opted out on a call")
    assert {:ok, processed} = Communications.run(s)
    assert length(processed) == 2
    assert {:ok, []} = Communications.run(s)
    assert [%{status: "sent"}] = Communications.for_contact(s, 101)

    assert [%{status: "skipped", reason: "Marketing permission withdrawn"}] =
             Communications.for_contact(s, 102)

    assert [%{status: "skipped", reason: "Marketing permission missing"}] =
             Communications.for_contact(s, 103)

    assert [%{granted: false}, %{granted: true}] =
             Enum.filter(Communications.permissions(s), &(&1.contact_id == 102))
  end

  test "approval of next-run messages tolerates time spent reviewing", %{s: s} do
    {:ok, preview} = Communications.preview(s, Map.put(@draft, "due_at", ""))
    {:ok, _} = Demo.advance(s, 1)
    assert {:ok, campaign} = Communications.approve(s, preview)
    assert campaign.due_at == Clock.now(s)
    assert {:ok, ^campaign} = Communications.approve(s, preview)
  end

  test "preview rejects unresolved fields and stale approvals", %{s: s} do
    assert {:ok, p} = Communications.preview(s, %{@draft | "body" => "See {{building}} {{link}}"})
    assert hd(p.rows).errors == ["{{building}}", "{{link}}"]
    assert {:error, _} = Communications.approve(s, p)
    assert {:ok, fresh} = Communications.preview(s, @draft)
    assert {:ok, _} = Communications.permission(s, 102, "marketing", false, "Phone call")
    assert {:error, _} = Communications.approve(s, fresh)
    assert [] == Communications.messages(s)
  end

  test "reply cancels the sequence for one recipient and creates one assigned task", %{s: s} do
    assert {:ok, p} =
             Communications.preview(s, Map.put(@draft, "follow_up", "Checking in, {{name}}"))

    assert {:ok, _} = Communications.approve(s, p)
    assert {:ok, [first, _]} = Communications.run(s)
    assert {:ok, _} = Communications.reply(s, first.id, "Call me on Friday")
    assert {:error, _} = Communications.reply(s, first.id, "Another")
    assert [%{kind: "reply", agent_id: 2}] = Tasks.for_contact(s, 101)
    assert {:ok, _} = Demo.advance(s, 3)
    assert {:ok, [%{recipient_id: 102, status: "sent", follow_up: true}]} = Communications.run(s)

    assert [%{status: "cancelled"}, %{status: "sent", reply: "Call me on Friday"}] =
             Communications.for_contact(s, 101)
  end

  test "a late run won't send two marketing steps together", %{s: s} do
    assert {:ok, p} =
             Communications.preview(s, %{
               "segment" => "contact:101",
               "body" => "First",
               "follow_up" => "Second",
               "due_at" => "2027-05-05T09:00"
             })

    assert {:ok, _} = Communications.approve(s, p)
    assert {:ok, []} = Communications.run(s)
    assert {:ok, _} = Demo.advance(s, 4)
    assert {:ok, [%{status: "sent"}, %{status: "skipped"}]} = Communications.run(s)
  end

  test "failure and cancellations stay visible, including after retries", %{s: s} do
    {:ok, p} = Communications.preview(s, @draft)
    {:ok, _} = Communications.approve(s, p)
    [m] = Communications.for_contact(s, 101)
    [n] = Communications.for_contact(s, 102)
    assert {:ok, %{status: "failed"}} = Communications.simulate_failure(s, m.id)
    assert {:ok, [%{status: "cancelled"}]} = Communications.cancel_outreach(s, n.id)
    assert {:ok, []} = Communications.run(s)
    assert {:error, _} = Communications.simulate_failure(s, m.id)
  end

  test "normalised destination suppresses duplicate outreach", %{s: s} do
    {:ok, _} =
      CRM.update_contact(s, 102, %{
        "name" => "Daniel Lau",
        "roles" => ["owner"],
        "distinct" => "true",
        "phone" => "00 60 000 000 101"
      })

    {:ok, _} = Communications.permission(s, 102, "marketing", true, "New number confirmed")
    assert {:ok, %{eligible: 1, excluded: 2} = p} = Communications.preview(s, @draft)
    assert Enum.find(p.rows, &(&1.id == 102)).reason =~ "Duplicate"
  end

  test "templates are reusable and names are unique per agency", %{s: s} do
    assert {:ok, t} = Communications.save_template(s, "New lead", "Hello {{name}}")
    assert {:error, _} = Communications.save_template(s, t.name, "Changed")
    assert t in Communications.templates(s)
  end

  test "agents cannot read or act on another agent's outreach", %{s: s} do
    other = Scope.demo(3)
    {:ok, p} = Communications.preview(s, @draft)
    assert {:error, :forbidden} = Communications.approve(other, p)
    {:ok, _} = Communications.approve(s, p)
    [m] = Communications.for_contact(s, 101)
    assert [] = Communications.for_contact(other, 101)
    assert {:error, _} = Communications.cancel_outreach(other, m.id)

    assert {:error, :forbidden} =
             Communications.preview(other, %{@draft | "segment" => "contact:101"})

    assert {:error, :forbidden} =
             Communications.permission(other, 101, "marketing", false, "Call")

    assert {:ok, []} = Communications.run(other)
  end

  test "operational permission is independent of marketing and cancellation is durable", %{s: s} do
    tenant = CRM.contact(s, 104)
    assert Communications.exclusion(s, tenant, "marketing") =~ "missing"
    assert is_nil(Communications.exclusion(s, tenant, "rent"))
    {:ok, _} = Communications.permission(s, 104, "rent", false, "Mail only")
    assert Communications.exclusion(s, tenant, "rent") =~ "withdrawn"
    assert is_nil(Communications.exclusion(s, tenant, "viewing"))

    opts = %{
      agent_id: 2,
      recipient_id: 104,
      source_type: "charge",
      source_id: 701,
      key: "charge:701:due",
      purpose: "rent",
      channel: "whatsapp",
      due_at: Clock.now(s)
    }

    assert {:ok, m} = Communications.schedule(s, opts)
    assert {:ok, ^m} = Communications.schedule(s, opts)
    assert :ok = Communications.cancel(s, "charge", 701, "Rent settled")
    assert {:ok, %{status: "cancelled"}} = Communications.schedule(s, opts)
    assert %{reminders: 0, prevented: 1} = Communications.stats(s)
    assert {:ok, []} = Communications.run(s)
  end

  test "withdrawal blocks delivery of a previously approved public link", %{s: s} do
    Inventory.seed!(s)

    attrs = %{
      "segment" => "contact:101",
      "body" => "{{listing}} at {{price}} · {{link}}",
      "listing_id" => "403"
    }

    assert {:ok, p} = Communications.preview(s, attrs)
    assert hd(p.rows).body =~ "/homes/403"
    assert hd(p.rows).body =~ "per month"
    assert {:ok, _} = Communications.approve(s, p)
    assert {:ok, _} = Inventory.transition(s, 403, "withdrawn")
    assert {:ok, [%{status: "skipped", reason: reason}]} = Communications.run(s)
    assert reason =~ "no longer public"
  end

  test "reassigning a reply task transfers access to the conversation", %{s: s} do
    {:ok, p} = Communications.preview(s, %{@draft | "segment" => "contact:101"})
    {:ok, _} = Communications.approve(s, p)
    {:ok, [m]} = Communications.run(s)
    {:ok, _} = Communications.reply(s, m.id, "Let's meet tomorrow.")
    [task] = Tasks.for_contact(s, 101)
    assert {:ok, _} = Tasks.change(s, task.id, {:assign, 3})
    assert [] = Communications.for_contact(Scope.demo(2), 101)
    assert [%{reply: "Let's meet tomorrow."}] = Communications.for_contact(Scope.demo(3), 101)
  end

  test "permission and outreach approval do not follow a contact to a different number", %{s: s} do
    draft = %{@draft | "segment" => "contact:101"}
    {:ok, p} = Communications.preview(s, draft)
    {:ok, _} = Communications.approve(s, p)

    {:ok, _} =
      CRM.update_contact(s, 101, %{
        "name" => "Sofia Tan",
        "roles" => ["owner"],
        "phone" => "+60 000 000 222"
      })

    assert {:ok, %{eligible: 0, excluded: 1}} = Communications.preview(s, draft)
    {:ok, _} = Communications.permission(s, 101, "marketing", true, "New number confirmed")
    assert {:ok, %{eligible: 1}} = Communications.preview(s, draft)
    assert {:ok, [%{status: "skipped", reason: reason}]} = Communications.run(s)
    assert reason =~ "changed since approval"
  end
end
