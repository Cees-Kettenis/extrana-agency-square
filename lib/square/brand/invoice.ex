defmodule Square.Brand.Invoice do
  use Ecto.Schema
  import Square.I18n, only: [t: 1]
  import Ecto.Changeset

  schema "agency_invoices" do
    field :agency_id, :integer
    field :bill_to, :string
    field :starts_on, :date
    field :ends_on, :date
    field :amount, :integer
    field :paid_on, :date
    field :reference, :string
  end

  def settle(invoice, params, today) do
    invoice
    |> cast(params, [:reference, :paid_on])
    |> update_change(:reference, fn text -> if text, do: String.trim(text) end)
    |> validate_required([:reference, :paid_on])
    |> validate_length(:reference, max: 80)
    |> validate_change(:paid_on, fn :paid_on, date ->
      if Date.before?(date, invoice.starts_on) || Date.after?(date, today),
        do: [paid_on: t("Choose the invoice date or a later date up to today.")],
        else: []
    end)
    |> unique_constraint(:reference,
      name: :agency_invoices_agency_id_reference_index,
      message: t("This reference has already been used.")
    )
  end
end
