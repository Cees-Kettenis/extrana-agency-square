defmodule Square.Repo.Migrations.AgencyLinks do
  use Ecto.Migration

  # Include the tenant key in every cross-context reference. Deferral lets a
  # conversion link enquiry and tenancy, and a demo reset cascade atomically.
  @links [
    actors:
      ~w(activities.actor_id tasks.agent_id contacts.agent_id enquiries.agent_id properties.agent_id listings.agent_id tenancies.agent_id bookings.agent_id messages.agent_id templates.actor_id campaigns.actor_id permissions.actor_id),
    contacts:
      ~w(tasks.contact_id properties.owner_id tenancies.owner_id tenancy_tenants.contact_id bookings.contact_id messages.recipient_id permissions.contact_id enquiries.contact_id),
    properties:
      ~w(tasks.property_id enquiries.property_id tenancies.property_id bookings.property_id spaces.property_id),
    spaces: ~w(enquiries.space_id tenancies.space_id bookings.space_id listings.space_id),
    listings: ~w(enquiries.listing_id campaigns.listing_id),
    enquiries: ~w(tenancies.enquiry_id bookings.enquiry_id),
    tenancies: ~w(enquiries.tenancy_id)
  ]

  def change do
    for {parent, fields} <- @links do
      create unique_index(parent, [:agency_id, :id])

      for field <- fields do
        [child, column] = String.split(field, ".")
        name = "#{child}_agency_#{column}_fk"

        execute """
                ALTER TABLE #{child} ADD CONSTRAINT #{name}
                FOREIGN KEY (agency_id, #{column}) REFERENCES #{parent}(agency_id,id)
                DEFERRABLE INITIALLY DEFERRED
                """,
                "ALTER TABLE #{child} DROP CONSTRAINT #{name}"
      end
    end
  end
end
