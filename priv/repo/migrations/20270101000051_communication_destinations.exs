defmodule Square.Repo.Migrations.CommunicationDestinations do
  use Ecto.Migration

  def change do
    alter table(:messages) do
      add :destination, :text
    end

    alter table(:permissions) do
      add :destination, :text
    end
  end
end
