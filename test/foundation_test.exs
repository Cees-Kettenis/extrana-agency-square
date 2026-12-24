defmodule SquareWeb.FoundationTest do
  use SquareWeb.ConnCase
  import Phoenix.LiveViewTest

  test "demo starts on local 4 May", %{conn: conn} do
    s = Square.Demo.base!()
    assert Square.Clock.today(s) == ~D[2027-05-04]
    assert {:ok, view, _} = live(conn, "/today")
    assert has_element?(view, "h1", "Today")
  end
end
