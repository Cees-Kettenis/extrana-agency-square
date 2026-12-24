defmodule Square.Conversion do
  @moduledoc "Locks the agency before resolving the parties and current stock. All writes share one transaction."
  import Square.I18n, only: [t: 1]
  alias Square.{Repo, Activity, CRM, Inventory, Rentals}

  def review(s, id) do
    with %{status: "won", transaction: "rent"} = e <- CRM.enquiry(s, id),
         %{owner_id: owner_id} = space <- Inventory.space(s, e.space_id),
         %{} = tenant <- CRM.contact(s, e.contact_id),
         %{} = owner <- CRM.contact(s, owner_id) do
      listing = Inventory.public_listing(s.agency_id, e.listing_id)
      %{enquiry: e, space: space, owner: owner, tenant: tenant, listing: listing}
    else
      _ -> nil
    end
  end

  def co_tenants(s, review) do
    for c <- CRM.contacts(s),
        "tenant" in c.roles,
        c.id not in [review.tenant.id, review.owner.id],
        do: c
  end

  def activate(s, id, attrs) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

        with %{enquiry: e, space: space, listing: listing} = review <- review(s, id) do
          extra = Map.get(attrs, :co_tenant_ids, [])
          allowed = Enum.map(co_tenants(s, review), & &1.id)

          terms =
            attrs
            |> Map.take([:rent, :deposit, :start_date, :end_date, :billing_day, :request_id])
            |> Map.merge(%{
              enquiry_id: id,
              space_id: space.id,
              owner_id: space.owner_id,
              agent_id: e.agent_id,
              tenant_ids: [e.contact_id | extra]
            })

          cond do
            e.tenancy_id ->
              existing(s, e, attrs)

            not is_list(extra) or extra -- allowed != [] ->
              {:error, t("Choose distinct additional tenants from your contacts.")}

            is_nil(listing) or listing.space_id != space.id or listing.transaction != "rent" ->
              {:error, :unavailable}

            !match?(%Date{}, terms[:start_date]) or
                Date.before?(terms.start_date, listing.available_from) ->
              {:error, :too_early}

            true ->
              create(s, terms)
          end
        else
          nil -> {:error, :not_found}
        end
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  defp existing(s, e, attrs) do
    case Rentals.get(s, e.tenancy_id) do
      %{request_id: key} = tenancy when key == attrs.request_id -> {:ok, tenancy}
      _ -> {:error, :already_converted}
    end
  end

  defp create(s, terms) do
    with {:ok, t} <- Rentals.activate(s, terms),
         {:ok, ids} <-
           Inventory.withdraw(s, terms.space_id, "rent", terms.start_date, terms.end_date),
         :ok <- CRM.flag_affected(s, ids, terms.enquiry_id),
         :ok <- CRM.converted(s, terms.enquiry_id, t.id) do
      Activity.log(s, "tenancy", t.id, "Activated", "Converted enquiry ##{terms.enquiry_id}")
      {:ok, t}
    end
  end
end
