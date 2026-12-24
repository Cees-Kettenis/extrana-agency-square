defmodule Square.Inventory.Seeds do
  @moduledoc false
  alias Square.Repo
  alias Square.Inventory.{Property, Space, Listing}

  def insert!(s) do
    properties = [
      {201, "Acacia Residences", "Gurney Drive", "Condominium", "6A, Jalan Acacia", 101, 2},
      {202, "Fern House", "George Town", "Terrace", "12, Lebuh Pakis", 102, 2},
      {203, "Banyan House", "Tanjung Bungah", "Bungalow", "5, Lorong Banyan", 103, 3},
      {204, "Pinang Court", "Jelutong", "Apartment", "8D, Jalan Pinang Muda", 101, 2}
    ]

    areas = %{
      201 => {5.44, 100.31, "Leasehold", ["Seafront", "Shopping centre"]},
      202 => {5.42, 100.33, "Freehold", ["Market", "Bus stop"]},
      203 => {5.46, 100.29, "Freehold", ["School", "Beach"]},
      204 => {5.39, 100.31, "Leasehold", ["Park"]}
    }

    for {id, name, area, type, address, owner, agent} <- properties do
      {latitude, longitude, tenure, amenities} = Map.fetch!(areas, id)

      Repo.insert!(%Property{
        id: id,
        agency_id: s.agency_id,
        agent_id: agent,
        owner_id: owner,
        name: name,
        area: area,
        property_type: type,
        latitude: latitude,
        longitude: longitude,
        tenure: tenure,
        amenities: amenities,
        address: address,
        access_start: ~T[09:00:00],
        access_end: ~T[18:00:00],
        access_notes: "Collect keys from the caretaker at gate #{id}."
      })
    end

    for {id, property, name} <- [
          {301, 201, nil},
          {302, 202, nil},
          {303, 202, "Garden room"},
          {304, 202, "Courtyard room"},
          {305, 203, nil},
          {306, 204, nil}
        ] do
      Repo.insert!(%Space{
        id: id,
        agency_id: s.agency_id,
        property_id: property,
        name: name || "Whole property",
        space_type: if(name, do: "room", else: "whole")
      })
    end

    listings = [
      {401, "Acacia Residences", 260_000,
       ["2 bedrooms", "2 bathrooms", "Furnished", "Pool", "Covered parking"],
       ~w(acacia bedroom lounge)},
      {402, "Fern House", 235_000,
       ["2 bedrooms", "2 bathrooms", "Private courtyard", "Furnished", "Air conditioning"],
       ~w(fern dining garden courtyard)},
      {403, "Garden room at Fern House", 95000,
       ["Private room", "En suite", "Queen bed", "Shared kitchen", "Wi-Fi"],
       ~w(garden fern dining)},
      {404, "Courtyard room at Fern House", 85000,
       ["Private room", "Garden access", "Shared kitchen", "Wi-Fi"], ~w(courtyard dining fern)},
      {405, "Banyan House", 125_000_000,
       ["4 bedrooms", "3 bathrooms", "Private garden", "2 parking spaces", "Freehold"],
       ~w(banyan terrace lounge)}
    ]

    measures = %{
      401 => {2, 2, 1, 950, "Fully furnished"},
      402 => {2, 2, 1, 1280, "Fully furnished"},
      403 => {1, 1, 0, 245, "Fully furnished"},
      404 => {1, 1, 0, 185, "Fully furnished"},
      405 => {4, 3, 2, 2480, "Partly furnished"}
    }

    for {id, title, price, features, photos} <- listings do
      {bedrooms, bathrooms, parking, floor_area, furnishing} = Map.fetch!(measures, id)

      Repo.insert!(%Listing{
        id: id,
        agency_id: s.agency_id,
        agent_id: if(id == 405, do: 3, else: 2),
        space_id: id - 100,
        title: title,
        price: price,
        transaction: if(id == 405, do: "sale", else: "rent"),
        period: "month",
        available_from: ~D[2027-05-04],
        features: features,
        bedrooms: bedrooms,
        bathrooms: bathrooms,
        parking: parking,
        floor_area: floor_area,
        furnishing: furnishing,
        photos: Enum.map(photos, &"/images/homes/#{&1}.jpg"),
        notes: "Discuss commission before any offer.",
        status: "published"
      })
    end

    :ok
  end
end
