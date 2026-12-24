defmodule SquareWeb.MessageLiveTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Square.{Communications, CRM, Demo}

  setup do
    s = Demo.base!()
    CRM.seed!(s)
    Communications.seed!(s)
    %{s: s}
  end

  test "messages require preview and approval, permission is withdrawn before delivery", %{
    conn: conn,
    s: s
  } do
    {:ok, view, _} = live(conn, "/messages")
    refute has_element?(view, "#approve-broadcast")
    view |> form("#compose-form", draft: %{body: "Hi {{name}} from {{agent}}"}) |> render_submit()
    assert has_element?(view, "#broadcast-preview", "2 eligible")
    assert has_element?(view, "#recipient-103", "Marketing permission missing")
    assert has_element?(view, "#recipient-102", "Hi Daniel Lau from Amir Tan")
    view |> element("#approve-broadcast") |> render_click()
    assert_patch(view, "/messages?tab=outbox")
    [msg] = Communications.for_contact(s, 102)
    assert has_element?(view, "#message-#{msg.id}", "Scheduled")
    view |> element("a", "Permissions") |> render_click()
    assert_patch(view, "/messages?tab=permissions")
    view |> form("#permission-102", decision: %{source: "Opted out today"}) |> render_submit()
    assert has_element?(view, "#grant-102")
    assert {:ok, _} = Communications.run(s)
    view |> element("a", "Outbox") |> render_click()
    assert has_element?(view, "#message-#{msg.id}", "Marketing permission withdrawn")
    [sent] = Communications.for_contact(s, 101)

    view
    |> form("#reply-#{sent.id}", reply: %{text: "I have a room available"})
    |> render_submit()

    assert has_element?(view, "#message-#{sent.id}", "I have a room available")
  end

  test "contact link, unknown fields and new templates", %{conn: conn} do
    {:ok, view, _} = live(conn, "/messages?contact_id=102")
    view |> form("#compose-form", draft: %{body: "Hi {{who}}"}) |> render_submit()
    assert has_element?(view, "#recipient-102 .error", "{{who}}")
    refute has_element?(view, "#recipient-101")
    assert has_element?(view, "#approve-broadcast[disabled]")
    view |> element("a", "Templates") |> render_click()

    view
    |> form("#template-form", template: %{name: "A custom note", body: "Hello there"})
    |> render_submit()

    view |> element("a", "Use in composer") |> render_click()
    view |> element(".msg-template", "A custom note") |> render_click()
    assert has_element?(view, "#draft_body", "Hello there")
  end
end
