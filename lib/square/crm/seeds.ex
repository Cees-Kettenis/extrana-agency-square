defmodule Square.CRM.Seeds do
  @moduledoc false
  alias Square.{Activity, Clock, Inventory, Repo, Tasks}
  alias Square.CRM.{Contact, Enquiry}

  def contacts(s) do
    for {id, name, agent, role, stage} <- [
          {101, "Sofia Tan", 2, "owner", "secured"},
          {102, "Daniel Lau", 2, "owner", "interested"},
          {103, "Suraya Ng", 3, "owner", "prospect"},
          {104, "Kelvin Ong", 2, "tenant", nil},
          {105, "Farah Lee", 2, "renter", nil},
          {106, "Adrian Teoh", 3, "buyer", nil}
        ] do
      email = (name |> String.downcase() |> String.replace(" ", ".")) <> "@example.invalid"

      Repo.insert!(%Contact{
        id: id,
        agency_id: s.agency_id,
        name: name,
        agent_id: agent,
        roles: [role],
        phone: "+60 000 000 #{id}",
        phone_key: "60000000#{id}",
        email: email,
        email_key: email,
        created_at: Clock.now(s),
        owner_stage: stage,
        follow_up: if(id == 102, do: Clock.today(s)),
        next_action: if(id == 102, do: "Check plans for the studio")
      })
    end

    Activity.log(
      s,
      "contact",
      102,
      "Interested",
      "Daniel may have another studio to let in June."
    )

    {:ok, _} =
      Tasks.put(s, %{
        key: "owner:102",
        kind: "follow_up",
        agent_id: 2,
        property_id: nil,
        contact_id: 102,
        title: "Check plans for the studio",
        detail: "Daniel Lau",
        path: "/contacts/102",
        due_on: Clock.today(s)
      })

    :ok
  end

  def enquiries(s) do
    for {id, contact_id, listing_id, status, budget, message, action} <- [
          {501, 105, 403, "new", 100_000, "Can I see the garden room this week?",
           "Offer a viewing time"},
          {502, 106, 405, "contacted", 130_000_000, "Is there space for two cars?",
           "Confirm the meeting point"}
        ] do
      listing = Inventory.public_listing(s.agency_id, listing_id)

      Repo.insert!(%Enquiry{
        id: id,
        agency_id: s.agency_id,
        agent_id: listing.agent_id,
        contact_id: contact_id,
        listing_id: listing_id,
        property_id: listing.property_id,
        space_id: listing.space_id,
        listing_title: listing.title,
        source: "Website",
        status: status,
        transaction: listing.transaction,
        budget: budget,
        areas: listing.area,
        message: message,
        next_action: action,
        move_in: if(id == 501, do: ~D[2027-06-01]),
        created_at: Clock.now(s)
      })

      Activity.log(s, "enquiry", id, "Website enquiry", message)
    end

    Activity.log(s, "enquiry", 502, "handled", "contacted")

    Activity.log(
      s,
      "enquiry",
      502,
      "Contacted",
      "Confirmed two parking bays. Adrian requested a viewing."
    )

    :ok
  end
end
