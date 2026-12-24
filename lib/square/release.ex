defmodule Square.Release do
  @moduledoc "Database preparation for releases without Mix."

  def migrate do
    Application.load(:square)

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Square.Repo, fn repo ->
        Ecto.Migrator.run(repo, :up, all: true)
      end)

    :ok
  end
end
