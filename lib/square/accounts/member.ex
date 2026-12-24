defmodule Square.Accounts.Member do
  use Ecto.Schema
  import Square.I18n, only: [t: 1]
  import Ecto.Changeset

  schema "actors" do
    field :agency_id, :integer
    field :name, :string
    field :role, :string
    field :email, :string
    field :status, :string
    field :password_hash, :binary, redact: true
    field :setup_hash, :binary, redact: true
    field :setup_until, :utc_datetime
    field :last_login, :utc_datetime
    field :failures, :integer, default: 0
    field :locked_until, :utc_datetime
  end

  def invitation(member, params) do
    member
    |> cast(params, [:email, :name, :role])
    |> update_change(:email, &normalize/1)
    |> update_change(:name, &String.trim/1)
    |> validate_required([:email, :name, :role])
    |> validate_length(:name, min: 2, max: 70)
    |> validate_length(:email, max: 160)
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/)
    |> validate_inclusion(:role, ~w(agent manager))
    |> unique_constraint(:email,
      name: :actors_agency_id_email_index,
      message: t("already belongs to a team member")
    )
  end

  def normalize(email) when is_binary(email), do: email |> String.trim() |> String.downcase()
  def normalize(_), do: ""
end
