defmodule SquareWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use SquareWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint SquareWeb.Endpoint

      use SquareWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import SquareWeb.ConnCase
    end
  end

  setup tags do
    Square.DataCase.setup_sandbox(tags)
    conn = Phoenix.ConnTest.build_conn()
    # Existing workspace scenarios explicitly start in the manager demo session.
    {:ok,
     conn: if(tags[:guest], do: conn, else: Plug.Test.init_test_session(conn, %{"actor_id" => 1}))}
  end
end
