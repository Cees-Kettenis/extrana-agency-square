defmodule Square.Brand.Agent do
  use Ecto.Schema
  import Square.I18n, only: [t: 1]
  import Ecto.Changeset

  schema "actors" do
    field :agency_id, :integer
    field :name, :string
    field :status, :string
    field :ren, :string
    field :public_phone, :string
  end

  def change(agent, attrs) do
    agent
    |> cast(attrs, [:ren, :public_phone])
    |> update_change(:ren, &normalise/1)
    |> validate_required([:ren])
    |> validate_format(:ren, ~r/\AREN [0-9]{4,8}\z/,
      message: t("Use REN followed by 4 to 8 digits.")
    )
    |> unique_constraint(:ren,
      name: :actors_agency_id_ren_index,
      message: t("Another team member already uses this REN.")
    )
    |> Square.Brand.Profile.phone()
  end

  defp normalise(nil), do: nil

  defp normalise(text) do
    digits = text |> String.trim() |> String.upcase() |> String.replace(~r/\AREN[ -]*/, "")
    "REN " <> digits
  end
end
