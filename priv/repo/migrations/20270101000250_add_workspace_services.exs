defmodule Square.Repo.Migrations.AddWorkspaceServices do
  use Ecto.Migration

  def change do
    alter table(:agencies) do
      add :automation_paused, :boolean, null: false, default: false
      add :last_checked, :utc_datetime
      add :last_result, :text
    end

    alter table(:actors) do
      add :recent_paths, {:array, :string}, null: false, default: []
    end

    alter table(:messages) do
      add :manual_at, :utc_datetime
      add :manual_actor_id, references(:actors, with: [agency_id: :agency_id])
    end
  end
end
