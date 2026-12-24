defmodule Square.Repo.Migrations.Portals do
  use Ecto.Migration

  def change do
    create table(:portal_grants) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :contact_id,
          references(:contacts, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false

      add :issued_by, references(:actors, with: [agency_id: :agency_id], on_delete: :delete_all),
        null: false

      add :role, :string, null: false
      add :digest, :binary, null: false
      add :expires_at, :utc_datetime, null: false
    end

    create unique_index(:portal_grants, [:digest])
    create unique_index(:portal_grants, [:agency_id, :contact_id, :role])
    create constraint(:portal_grants, :portal_role, check: "role IN ('owner', 'tenant')")

    # Access must not carry over when a contact is corrected, merged or loses a role.
    execute """
            CREATE FUNCTION expire_contact_portals() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
              DELETE FROM portal_grants WHERE agency_id = NEW.agency_id AND contact_id = NEW.id
                AND (OLD.name IS DISTINCT FROM NEW.name
                  OR OLD.email_key IS DISTINCT FROM NEW.email_key
                  OR OLD.phone_key IS DISTINCT FROM NEW.phone_key
                  OR NEW.pending_review OR NOT (role = ANY (NEW.roles)));
              RETURN NEW;
            END $$;
            """,
            "DROP FUNCTION expire_contact_portals()"

    execute """
            CREATE TRIGGER revoke_contact_portals AFTER UPDATE OF name, email_key, phone_key, roles, pending_review
            ON contacts FOR EACH ROW EXECUTE FUNCTION expire_contact_portals()
            """,
            "DROP TRIGGER revoke_contact_portals ON contacts"
  end
end
