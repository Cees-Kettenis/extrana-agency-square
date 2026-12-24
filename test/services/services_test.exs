defmodule Square.ServicesTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Activity, CRM, Communications, Demo, Operations, Recent, Scheduler, Scope}

  setup do
    %{manager: Demo.reset!()}
  end

  test "automatic checks respect pause, recheck permission and process each item once", %{
    manager: s
  } do
    refute Scheduler.local_backup?()
    assert {:error, :forbidden} = Operations.pause(Scope.demo(2), true)
    assert {:error, :forbidden} = Operations.run(%{s | agency_id: 2})
    assert {:ok, true} = Operations.pause(s, true)
    assert {:ok, :paused} = Scheduler.check()
    assert is_nil(Operations.status(s).checked)
    assert {:ok, false} = Operations.pause(s, false)
    assert {:ok, %{messages: n, failures: []}} = Scheduler.check()
    assert n > 0
    assert Operations.status(s).checked == Square.Clock.now(s)
    count = length(Activity.history(s))
    assert {:ok, %{messages: 0, changes: 0, failures: []}} = Scheduler.check()
    assert length(Activity.history(s)) == count
  end

  test "a manual campaign entry needs current permission and can only be recorded once", %{
    manager: s,
    conn: conn
  } do
    {:ok, p} = Communications.preview(s, %{"segment" => "owner", "body" => "Hello {{name}}"})
    {:ok, _} = Communications.approve(s, p)
    {:ok, _} = Communications.run(s)
    m = Enum.find(Communications.for_contact(s, 101), &(&1.source_type == "campaign"))
    assert {:error, _} = Communications.prepare_handoff(Scope.demo(3), m.id)
    {:ok, v, _} = live(conn, "/messages?tab=outbox")
    v |> element("#prepare-#{m.id}") |> render_click()
    assert has_element?(v, "#copy-#{m.id}")
    v |> element("#manual-#{m.id}") |> render_click()
    refute has_element?(v, "#manual-#{m.id}")
    assert {:error, _} = Communications.mark_manual(s, m.id)
    assert {:ok, %{manual_actor_id: 1}} = Communications.reply(s, m.id, "Thank you")
    other = Enum.find(Communications.for_contact(s, 102), &(&1.source_type == "campaign"))
    assert {:ok, _} = Communications.prepare_handoff(s, other.id)
    {:ok, _} = Communications.permission(s, 102, "marketing", false, "Phone request")
    assert {:error, "Marketing permission withdrawn"} = Communications.mark_manual(s, other.id)
    assert {:error, _} = Communications.prepare_handoff(s, other.id)
  end

  test "recent records drop queries, links, duplicates and access after handover", %{
    manager: s,
    conn: conn
  } do
    a = Scope.demo(2)

    for path <- [
          "/portal/a",
          "/enquiries/501?draft=private",
          "/enquiries/501",
          "/login",
          "/listings/999999",
          "/contacts/0001"
        ] do
      Recent.visit(a, path)
    end

    assert [%{path: "/enquiries/501"}] = Recent.list(a)
    assert Recent.list(s) == []
    assert {:ok, _} = CRM.update_enquiry(s, 501, %{"agent_id" => 3})
    assert Recent.list(a) == []
    {:ok, _, _} = live(conn, "/enquiries/501")
    {:ok, v, _} = live(conn, "/search")
    assert has_element?(v, "#results a[href='/enquiries/501']")
    v |> element("#clear-recent") |> render_click()
    assert Recent.list(s) == []
    {:ok, v, _} = live(conn, "/search?q=leave")
    assert has_element?(v, "#results a[href='/coverage']")
  end
end
