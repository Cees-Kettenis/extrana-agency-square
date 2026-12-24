defmodule Square.Brand.Profile do
  use Ecto.Schema
  import Square.I18n, only: [t: 1]
  import Ecto.Changeset

  schema "agencies" do
    field :name, :string
    field :tagline, :string
    field :public_phone, :string
    field :custom_domain, :string
    field :logo_key, :string
    field :logo_data, :binary, load_in_query: false, redact: true
  end

  def change(profile, attrs) do
    profile
    |> cast(attrs, [:name, :tagline, :public_phone, :custom_domain])
    |> update_change(:name, &trim/1)
    |> update_change(:tagline, &trim/1)
    |> update_change(:custom_domain, &domain/1)
    |> validate_required([:name])
    |> validate_length(:name, min: 2, max: 70)
    |> validate_length(:tagline, max: 100)
    |> validate_length(:custom_domain, max: 253)
    |> validate_format(
      :custom_domain,
      ~r/\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/,
      message: t("Use a domain like homes.example.com without a path or port.")
    )
    |> unique_constraint(:custom_domain, message: t("This domain is already in use."))
    |> phone()
  end

  def phone(changeset) do
    changeset
    |> update_change(:public_phone, &trim/1)
    |> validate_length(:public_phone, max: 30)
    |> validate_format(:public_phone, ~r/\A\+?(?:[ ()-]*[0-9]){7,15}\z/,
      message: t("Use a phone number with 7 to 15 digits.")
    )
  end

  defp trim(nil), do: nil
  defp trim(value), do: String.trim(value)
  defp domain(nil), do: nil

  defp domain(value) do
    value
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/\Ahttps?:\/\//, "")
    |> String.trim_trailing("/")
  end
end
