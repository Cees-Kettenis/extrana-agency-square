defmodule Square.Repo.Migrations.Foundation do
  use Ecto.Migration

  def change do
    create table(:agencies) do
      add :name, :text, null: false
      add :clock, :utc_datetime, null: false
    end

    create table(:actors) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :role, :text, null: false
    end

    create table(:activities) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :actor_id, :bigint, null: false
      add :record_type, :text, null: false
      add :record_id, :bigint, null: false
      add :action, :text, null: false
      add :detail, :text, null: false
      add :at, :utc_datetime, null: false
    end

    create table(:tasks) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :agent_id, :bigint, null: false
      add :property_id, :bigint
      add :contact_id, :bigint
      add :key, :text, null: false
      add :title, :text, null: false
      add :detail, :text, null: false
      add :path, :text, null: false
      add :due_on, :date, null: false
      add :status, :text, null: false
      add :kind, :text, null: false
    end

    create unique_index(:tasks, [:agency_id, :key])
  end
end
