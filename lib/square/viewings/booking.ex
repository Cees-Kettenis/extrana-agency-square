defmodule Square.Viewings.Booking do
  use Ecto.Schema
  import Ecto.Changeset

  schema "bookings" do
    field :agency_id, :integer
    field :agent_id, :integer
    field :enquiry_id, :integer
    field :contact_id, :integer
    field :property_id, :integer
    field :space_id, :integer
    field :starts_at, :utc_datetime
    field :ends_at, :utc_datetime
    field :available_from, :time
    field :available_until, :time
    field :meeting_location, :string
    field :private_notes, :string, default: ""
    field :status, :string, default: "proposed"
    field :revision, :integer, default: 1
    field :confirmed_at, :utc_datetime
    field :feedback, :string, default: ""
    field :follow_up, :date
    field :duration, :integer, virtual: true
  end

  def timing(booking, attrs) do
    booking
    |> cast(attrs, [
      :starts_at,
      :duration,
      :available_from,
      :available_until,
      :meeting_location,
      :private_notes
    ])
    |> update_change(:meeting_location, &String.trim(&1 || ""))
    |> update_change(:private_notes, &(&1 || ""))
    |> validate_required([
      :starts_at,
      :duration,
      :available_from,
      :available_until,
      :meeting_location
    ])
    |> validate_length(:meeting_location, max: 180)
    |> validate_length(:private_notes, max: 1500)
    |> validate_number(:duration, greater_than_or_equal_to: 15, less_than_or_equal_to: 180)
    |> apply_action(:validate)
  end
end
