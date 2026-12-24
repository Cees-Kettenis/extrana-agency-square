defmodule Square.Scenarios.WorkspaceTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Communications, CRM, Demo, Inventory, Scope, Tasks}

  setup do
    %{s: Demo.reset!()}
  end

  test "drilling through Today preserves date, agent and property restrictions", %{conn: conn} do
    {:ok, view, _} = live(conn, "/today")

    view
    |> form("#today-filters", %{agent_id: "3", property_id: "203", date: "2027-05-05"})
    |> render_change()

    assert has_element?(view, "#metric-viewing strong", "1")
    assert has_element?(view, "#metric-overdue strong", "RM0")
    view |> element("#metric-viewing") |> render_click()
    assert has_element?(view, "#queue a[href='/calendar/801']")
    refute has_element?(view, "#queue a[href='/enquiries/501']")
    assert has_element?(view, "#today-filters [name=agent_id] option[value='3'][selected]")
    assert has_element?(view, "#today-filters [name=property_id] option[value='203'][selected]")
    assert has_element?(view, "#today-filters input[value='2027-05-05']")

    assert has_element?(
             view,
             "#metric-unanswered[href*='agent_id=3'][href*='property_id=203'][href*='date=2027-05-05']"
           )
  end

  test "Today reassignment, snoozing and completion stay linked to the owner conversation", %{
    conn: conn,
    s: s
  } do
    task = Tasks.lookup(s, "owner:102")
    {:ok, view, _} = live(conn, "/today?kind=follow_up")
    view |> form("#assign-#{task.id}", %{agent_id: "3"}) |> render_submit()
    assert has_element?(view, "#flash-info", "Mei Wong")
    assert CRM.assigned_contact(Scope.demo(3), 102).agent_id == 3
    refute CRM.assigned_contact(Scope.demo(2), 102)
    assert {:error, _} = Tasks.change(Scope.demo(3), task.id, {:assign, 2})
    view |> element("#task-#{task.id} [phx-value-action=snooze]") |> render_click()
    assert has_element?(view, "#flash-info", "05 May 2027")
    assert CRM.contact(s, 102).follow_up == ~D[2027-05-05]
    refute has_element?(view, "#task-#{task.id}")
    assert {:ok, _} = Demo.advance(s, 1)
    view |> element("#task-#{task.id} [phx-value-action=complete]") |> render_click()
    assert has_element?(view, "#flash-info", "Task completed")
    assert Tasks.lookup(s, task.key).status == "done"
    refute CRM.contact(s, 102).follow_up
  end

  test "a covering agent follows the reassigned task to the simulated reply", %{conn: conn, s: s} do
    {:ok, preview} =
      Communications.preview(s, %{
        "segment" => "contact:101",
        "body" => "Hi {{name}}, may we call?",
        "follow_up" => "Checking in with you."
      })

    {:ok, _} = Communications.approve(s, preview)
    {:ok, _} = Demo.run(s)
    [message] = Enum.filter(Communications.for_contact(s, 101), &(&1.status == "sent"))
    {:ok, _} = Communications.reply(s, message.id, "Call about the new studio")
    task = Tasks.lookup(s, "reply:#{message.id}")
    {:ok, manager, _} = live(conn, "/today?kind=follow_up")
    manager |> form("#assign-#{task.id}", agent_id: "3") |> render_submit()
    assert [] == Communications.for_contact(Scope.demo(2), 101)
    receiver = init_test_session(conn, %{"actor_id" => 3})
    {:ok, queue, _} = live(receiver, "/today?kind=follow_up")
    assert has_element?(queue, "#item-follow_up-#{task.id} a[href='#{task.path}']")
    {:ok, outbox, _} = live(receiver, task.path)
    assert has_element?(outbox, "#message-#{message.id}", "Call about the new studio")
    assert has_element?(outbox, "#outbox", "Cancelled")
  end

  test "a secured owner prefills a draft and withdrawal invalidates an open public form", %{
    conn: conn,
    s: s
  } do
    {:ok, owner, _} = live(conn, "/contacts/102")

    owner
    |> form("#owner-update",
      owner: %{owner_stage: "secured", note: "Approved the studio listing"}
    )
    |> render_submit()

    assert has_element?(owner, "#owner-listing[href='/listings/new?owner_id=102']")
    assert Tasks.lookup(s, "owner:102").status == "done"
    {:ok, new, _} = live(conn, "/listings/new?owner_id=102")
    assert has_element?(new, "#listing_owner_id option[value='102'][selected]")

    new
    |> form("#listing-editor",
      listing: %{
        name: "Cedar Studio",
        address: "Studio 17, Lorong Cedar",
        area: "Jelutong",
        property_type: "Studio",
        title: "Cedar Studio",
        agent_id: "2",
        price: "1400",
        photos: [hd(Inventory.photo_library())],
        notes: "Check the maintenance log",
        access_notes: "Collect access card at lobby"
      }
    )
    |> render_submit()

    [draft] = Enum.filter(Inventory.for_owner(s, 102), &(&1.title == "Cedar Studio"))
    refute Inventory.public_listing(1, draft.id)
    {:ok, listing, _} = live(conn, "/listings/#{draft.id}")
    listing |> element("#mark-published") |> render_click()
    {:ok, public, _} = live(conn, "/homes/#{draft.id}")
    assert has_element?(public, "#public-enquiry")

    for field <- [
          "Studio 17, Lorong Cedar",
          "Daniel Lau",
          "Check the maintenance log",
          "Collect access card at lobby"
        ] do
      refute has_element?(public, "main", field)
    end

    listing |> element("#mark-withdrawn") |> render_click()
    refute has_element?(public, "#public-enquiry")
    assert has_element?(public, "#listing-unavailable")
    listing |> element("#mark-archived") |> render_click()
    assert Inventory.get(s, draft.id).status == "archived"
  end
end
