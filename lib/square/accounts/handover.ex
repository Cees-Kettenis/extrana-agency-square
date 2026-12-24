defmodule Square.Accounts.Handover do
  @moduledoc """
  Transfers responsibility inside the manager's locked deactivation transaction.
  The caller must propagate any error to Repo.transact so all changes roll back.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1, t: 2]
  alias Square.{Activity, Repo, Scope, Viewings, WorkItem}
  alias Square.Communications.Message
  alias Square.CRM.{Contact, Enquiry}
  alias Square.Inventory.{Listing, Property}
  alias Square.Rentals.Tenancy
  alias Square.Viewings.Booking

  def transfer(%Scope{role: :manager} = s, old_id, replacement_id)
      when is_integer(old_id) and is_integer(replacement_id) and old_id != replacement_id and
             old_id != s.actor_id do
    with true <- Repo.in_transaction?(),
         %Scope{role: :manager} <- Scope.fetch(s.agency_id, s.actor_id),
         %Scope{name: old} <- Scope.fetch(s.agency_id, old_id),
         %Scope{name: recipient} <- Scope.fetch(s.agency_id, replacement_id),
         :ok <- Square.Tools.can_deactivate(s, old_id),
         :ok <- transfer_viewings(s, old_id, replacement_id),
         :ok <- Square.Maintenance.transfer(s, old_id, replacement_id) do
      # Keep attribution on completed tasks, delivery results and prior activities.
      # A won rental can still require conversion, so transfer closed deals too.
      for {type, source} <- [
            property: Property,
            listing: Listing,
            contact: Contact,
            enquiry: Enquiry,
            tenancy: Tenancy,
            task: from(t in WorkItem, where: t.status == "open"),
            message: from(m in Message, where: m.status == "scheduled")
          ] do
        query =
          from row in source,
            where: row.agency_id == ^s.agency_id and row.agent_id == ^old_id,
            select: row.id

        {_, ids} = Repo.update_all(query, set: [agent_id: replacement_id])
        for id <- ids, do: Activity.log(s, type, id, "Reassigned", "#{old} to #{recipient}")
      end

      :ok
    else
      {:error, _} = error -> error
      _ -> {:error, t("Choose an active team member in this agency.")}
    end
  end

  def transfer(_, _, _), do: {:error, t("Choose another active team member for the handover.")}

  # Viewings revises each open appointment and replaces its pending notices.
  defp transfer_viewings(s, old_id, replacement_id) do
    bookings =
      from b in Booking,
        where: b.agency_id == ^s.agency_id and b.agent_id == ^old_id,
        order_by: b.starts_at,
        select: %{status: b.status, enquiry_id: b.enquiry_id}

    bookings
    |> Repo.all()
    |> Enum.filter(&Viewings.open?/1)
    |> Enum.uniq_by(& &1.enquiry_id)
    |> Enum.reduce_while(:ok, fn b, _ ->
      case Viewings.reassign(s, b.enquiry_id, replacement_id) do
        :ok ->
          {:cont, :ok}

        {:error, reason} when is_binary(reason) ->
          {:halt, {:error, t("Enquiry #%{id} · %{reason}", id: b.enquiry_id, reason: reason)}}

        {:error, _} ->
          {:halt, {:error, t("Check the viewings for enquiry #%{id}.", id: b.enquiry_id)}}
      end
    end)
  end
end
