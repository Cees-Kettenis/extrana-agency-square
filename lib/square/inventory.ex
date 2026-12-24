defmodule Square.Inventory do
  @moduledoc """
  Properties hold private details. Spaces identify what can be reserved. Listings
  advertise a particular space and can be retired independently of the property.
  """
  import Square.I18n, only: [t: 1, t_mark: 1]
  import Ecto.Query
  alias Square.{Activity, Clock, CRM, Money, Rentals, Repo, Scope}
  alias Square.Inventory.{Listing, Photos, Property, Space, Seeds}
  alias Square.Stock.{Details, Autosave}

  @photos ~w(acacia bedroom fern garden courtyard dining banyan terrace lounge)
  @types [
    t_mark("Apartment"),
    t_mark("Bungalow"),
    t_mark("Condominium"),
    t_mark("Semi-detached"),
    t_mark("Studio"),
    t_mark("Terrace"),
    t_mark("Townhouse"),
    t_mark("Shop lot"),
    t_mark("Office"),
    t_mark("Retail space"),
    t_mark("Warehouse"),
    t_mark("Industrial unit"),
    t_mark("Commercial land")
  ]

  def seed!(s), do: Seeds.insert!(s)

  def photo_library do
    if Scope.enabled?(), do: Enum.map(@photos, &"/images/homes/#{&1}.jpg"), else: []
  end

  def photo(scope, id) do
    agency = Application.fetch_env!(:square, :public_agency_id)
    url = "/photos/" <> id

    with file when is_binary(file) <- Photos.path(agency, id),
         true <- File.regular?(file),
         true <- assigned_photo?(scope, agency, url) or published_photo?(agency, url) do
      file
    else
      _ -> nil
    end
  end

  defp assigned_photo?(%Scope{agency_id: agency} = scope, agency, url),
    do: Repo.exists?(where(assigned(scope), [l], ^url in l.photos))

  defp assigned_photo?(_, _, _), do: false

  defp published_photo?(agency, url) do
    advertised(agency) |> where([l], ^url in l.photos) |> Repo.all() |> Enum.any?(&eligible?/1)
  end

  def types, do: @types

  @doc "Show the built-in space name in the visitor's language and keep custom names as entered."
  def space_name(%{space_type: "whole", name: "Whole property"}), do: t("Whole property")
  def space_name(%{name: name}), do: name

  def status_label("draft"), do: t("Draft")
  def status_label("published"), do: t("Published")
  def status_label("withdrawn"), do: t("Withdrawn")
  def status_label("archived"), do: t("Archived")
  def status_label(other), do: other
  def today(_s, _filters), do: []

  defp inventory(agency_id) do
    from l in Listing,
      join: sp in assoc(l, :space),
      join: p in assoc(sp, :property),
      where:
        l.agency_id == ^agency_id and sp.agency_id == ^agency_id and p.agency_id == ^agency_id,
      preload: [space: {sp, property: p}],
      order_by: l.id
  end

  defp assigned(s) do
    query = inventory(s.agency_id)
    if Scope.manager?(s), do: query, else: where(query, [l], l.agent_id == ^s.actor_id)
  end

  def list(s), do: Repo.all(assigned(s))

  def sole_draft(s) do
    case Repo.all(limit(assigned(s), 2)) do
      [%Listing{status: "draft"} = draft] -> Map.take(draft, [:id, :title])
      _ -> nil
    end
  end

  def get(s, id) do
    with key when is_integer(key) <- key(id) do
      Repo.one(where(assigned(s), [l], l.id == ^key))
    end
  end

  def search(s, text) do
    needle = "%#{text}%"

    from([l, sp, p] in assigned(s),
      where:
        ilike(l.title, ^needle) or ilike(p.area, ^needle) or ilike(p.name, ^needle) or
          ilike(sp.name, ^needle),
      limit: 20
    )
    |> Repo.all()
    |> Enum.map(
      &%{
        title: &1.title,
        detail: "#{&1.space.property.area} · #{status_label(&1.status)}",
        path: "/listings/#{&1.id}"
      }
    )
  end

  def for_owner(s, id) do
    from([_, _, p] in assigned(s), where: p.owner_id == ^id)
    |> Repo.all()
    |> Enum.map(&Map.take(&1, [:id, :title]))
  end

  # A transferred enquiry may concern another agent's listing. Its property
  # name belongs in workload filters without granting inventory edit access.
  def work_properties(s, ids) do
    extra =
      Repo.all(
        from p in Property,
          where: p.agency_id == ^s.agency_id and p.id in ^ids,
          select: %{id: p.id, name: p.name}
      )

    (properties(s) ++ extra) |> Enum.uniq_by(& &1.id) |> Enum.sort_by(& &1.name)
  end

  def properties(s) do
    from(p in Property,
      left_join: sp in Space,
      on: sp.property_id == p.id and sp.agency_id == p.agency_id,
      left_join: l in Listing,
      on: l.space_id == sp.id and l.agency_id == sp.agency_id,
      where:
        p.agency_id == ^s.agency_id and
          (^Scope.manager?(s) or p.agent_id == ^s.actor_id or l.agent_id == ^s.actor_id),
      distinct: true,
      order_by: p.name,
      select: %{id: p.id, name: p.name}
    )
    |> Repo.all()
  end

  def stock(s) do
    ids = Enum.map(properties(s), & &1.id)

    from(sp in Space,
      join: p in assoc(sp, :property),
      where: sp.agency_id == ^s.agency_id and p.id in ^ids and not p.sold,
      preload: [property: p],
      order_by: sp.id
    )
    |> Repo.all()
  end

  @doc "Internal space metadata for authorized business workflows in this agency."
  def space(s, id) do
    with key when is_integer(key) <- key(id) do
      from(sp in Space,
        join: p in assoc(sp, :property),
        where: sp.id == ^key and sp.agency_id == ^s.agency_id and p.agency_id == ^s.agency_id,
        select: %{
          id: sp.id,
          name: sp.name,
          property_id: p.id,
          owner_id: p.owner_id,
          property_name: p.name,
          space_type: sp.space_type,
          access_start: p.access_start,
          access_end: p.access_end,
          sold: p.sold
        }
      )
      |> Repo.one()
    end
  end

  def conflicting_spaces(s, space_id) do
    case space(s, space_id) do
      nil ->
        []

      sp ->
        Repo.all(
          from r in Space,
            where:
              r.agency_id == ^s.agency_id and r.property_id == ^sp.property_id and
                (^sp.space_type == "whole" or r.space_type == "whole" or r.id == ^sp.id),
            select: r.id,
            order_by: r.id
        )
    end
  end

  # Project only the public fields. The three routing keys are for internal callers only.
  def summary(l) do
    l
    |> Map.take(
      [
        :id,
        :title,
        :price,
        :transaction,
        :period,
        :available_from,
        :features,
        :photos,
        :space_id,
        :agent_id
      ] ++ Details.public_fields()
    )
    |> Map.merge(Map.take(l.space.property, Details.property_fields()))
    |> Map.merge(%{
      property_id: l.space.property_id,
      area: l.space.property.area,
      property_type: l.space.property.property_type,
      space_type: l.space.space_type
    })
  end

  def public_fields(summary) do
    Map.take(
      summary,
      [
        :id,
        :title,
        :price,
        :transaction,
        :period,
        :available_from,
        :features,
        :photos,
        :area,
        :property_type,
        :space_type
      ] ++ Details.public_fields() ++ Details.property_fields()
    )
  end

  defp advertised(agency_id) do
    from [l, _, p] in inventory(agency_id), where: l.status == "published" and not p.sold
  end

  def public_listing(agency_id, id) do
    with n when is_integer(n) <- key(id),
         %Listing{} = l <- Repo.one(where(advertised(agency_id), [l], l.id == ^n)),
         true <- eligible?(l) do
      summary(l)
    else
      _ -> nil
    end
  end

  def published(agency_id) do
    advertised(agency_id) |> Repo.all() |> Enum.filter(&eligible?/1) |> Enum.map(&summary/1)
  end

  defp eligible?(%{photos: []}), do: false
  defp eligible?(%{space: %{property: %{sold: true}}}), do: false
  defp eligible?(%{transaction: "sale"}), do: true

  defp eligible?(l) do
    s = %Scope{agency_id: l.agency_id, actor_id: l.agent_id, role: :agent}
    date = Enum.max([Clock.today(s), l.available_from], Date)
    Rentals.available?(s, l.space_id, date, date)
  end

  def filter(list, criteria) do
    with {:ok, min} <- price_filter(criteria["min"], 0),
         {:ok, max} <- price_filter(criteria["max"], 99_999_999_999_999),
         true <- min <= max do
      terms = keywords(criteria["q"] || "")
      labels = search_labels(terms)

      matches =
        Enum.filter(list, fn l ->
          l.price in min..max and
            Enum.all?([:transaction, :area, :property_type, :space_type], fn field ->
              criteria[Atom.to_string(field)] in [nil, "", Map.fetch!(l, field)]
            end) and matches_terms?(l, terms, labels)
        end)

      {:ok, order_results(matches, criteria["sort"])}
    else
      _ -> {:error, t("Enter a valid price range in RM. The maximum must cover the minimum.")}
    end
  end

  # A saved search can run later under a different user or locale. Resolve
  # every translation of the controlled labels once per search.
  defp search_labels([]), do: %{}

  defp search_labels(_) do
    labels =
      @types ++
        Details.tenure() ++ Details.furnishing() ++ [t_mark("Whole property"), t_mark("Room")]

    Map.new(labels, fn label -> {label, Enum.join(Square.I18n.ui_variants(label), " ")} end)
  end

  # Search only advertised text, including when a caller has a richer internal record.
  defp matches_terms?(_, [], _), do: true

  defp matches_terms?(home, terms, labels) do
    space = if home.space_type == "room", do: "Room", else: "Whole property"

    text =
      [
        home.title,
        home.area,
        home.property_type,
        labels[home.property_type],
        labels[space],
        if(home.space_type == "whole", do: "whole home"),
        home[:bedrooms] && "#{home.bedrooms} bedrooms",
        home[:bathrooms] && "#{home.bathrooms} bathrooms",
        home[:parking] && "#{home.parking} parking spaces",
        home[:floor_area] && "#{home.floor_area} sq ft",
        home[:furnishing],
        home[:tenure],
        labels[home[:tenure]],
        labels[home[:furnishing]],
        home[:description],
        home[:description_ms],
        home[:description_zh]
      ] ++
        home.features ++ (home[:amenities] || [])

    text =
      text
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
      |> keywords()
      |> Enum.join(" ")

    Enum.all?(terms, &String.contains?(text, &1))
  end

  @doc "Show the features matching the visitor's search first on result cards."
  def highlights(home, query) do
    terms = keywords(query || "")

    {matching, other} =
      Enum.split_with(home.features, fn feature ->
        text = feature |> keywords() |> Enum.join(" ")
        Enum.any?(terms, &String.contains?(text, &1))
      end)

    Enum.take(matching ++ other, 3)
  end

  defp keywords(value) do
    value
    |> String.downcase()
    |> String.replace("-", "")
    |> String.split(~r/[^\p{L}\p{N}]+/u, trim: true)
  end

  defp order_results(homes, "low"), do: Enum.sort_by(homes, & &1.price)
  defp order_results(homes, "high"), do: Enum.sort_by(homes, & &1.price, :desc)
  defp order_results(homes, "available"), do: Enum.sort_by(homes, & &1.available_from, Date)
  defp order_results(homes, _), do: homes

  defp price_filter(value, default) when value in [nil, ""], do: {:ok, default}
  defp price_filter(value, _) when is_binary(value), do: Money.parse(value)
  defp price_filter(_, _), do: :error

  @doc "Within an authorized conversion or sale, withdraw all affected advertisements."
  def withdraw(s, space_id, transaction, _start_date, end_date) do
    locked(s, fn ->
      case space(s, space_id) do
        nil ->
          {:error, :not_found}

        %{sold: true} ->
          {:error, :unavailable}

        sp ->
          query =
            from [l, _, p] in inventory(s.agency_id),
              where: p.id == ^sp.property_id and l.status == "published"

          affected =
            case transaction do
              "sale" ->
                Repo.update_all(
                  from(p in Property,
                    where: p.id == ^sp.property_id and p.agency_id == ^s.agency_id
                  ),
                  set: [sold: true]
                )

                query

              "rent" ->
                spaces = conflicting_spaces(s, space_id)

                from l in query,
                  where:
                    l.space_id in ^spaces and l.transaction == "rent" and
                      l.available_from <= ^end_date
            end

          ids =
            for listing <- Repo.all(affected) do
              Repo.update!(Ecto.Changeset.change(listing, status: "withdrawn"))

              Activity.log(
                s,
                "listing",
                listing.id,
                "withdrawn",
                if(transaction == "rent", do: "Tenancy activated", else: "Sale agreed")
              )

              listing.id
            end

          {:ok, ids}
      end
    end)
  end

  def transition(s, id, target) do
    locked(s, fn -> change_status(s, get(s, id), target) end)
  end

  defp change_status(_, %{photos: []}, "published"),
    do: {:error, t("Add a photo before publishing this listing.")}

  defp change_status(s, listing, target) do
    with %Listing{} = l <- listing,
         true <- target in transitions(l.status),
         true <- target != "published" or eligible?(l) do
      persist(s, l, %{status: target}, target)
    else
      nil ->
        {:error, :not_found}

      false ->
        {:error, t("This action is unavailable. Check the current status and occupancy dates.")}
    end
  end

  def transitions("published"), do: ["withdrawn"]
  def transitions(state) when state in ["draft", "withdrawn"], do: ["published", "archived"]
  def transitions(_), do: []

  @doc "Change all selected records or none, checking assignment and publication at commit."
  def bulk_update(s, ids, params) when is_list(ids) and length(ids) in 1..100 do
    locked(s, fn ->
      selected = ids |> Enum.map(&key/1) |> Enum.uniq()

      Enum.reduce_while(selected, {:ok, 0}, fn id, {:ok, count} ->
        result =
          case get(s, id) do
            nil -> {:error, :not_found}
            %{status: "archived"} -> {:error, t("Remove archived listings from the selection.")}
            listing -> bulk_change(s, listing, params)
          end

        case result do
          {:ok, _} -> {:cont, {:ok, count + 1}}
          {:error, _} = error -> {:halt, error}
        end
      end)
    end)
  end

  def bulk_update(_, _, _), do: {:error, t("Choose between 1 and 100 listings.")}

  defp bulk_change(s, l, %{"action" => "assign"} = params) do
    with true <- Scope.manager?(s),
         {:ok, agent_id} <- agent(s, params) do
      persist(s, l, %{agent_id: agent_id}, "reassigned")
    else
      false -> {:error, :forbidden}
      error -> error
    end
  end

  defp bulk_change(s, l, %{"action" => "date", "available_from" => value})
       when is_binary(value) do
    with {:ok, date} <- Date.from_iso8601(value),
         true <- l.status != "published" or eligible?(%{l | available_from: date}) do
      persist(s, l, %{available_from: date}, "availability updated")
    else
      _ -> {:error, t("Choose a valid date without occupancy conflicts.")}
    end
  end

  defp bulk_change(s, l, %{"action" => target}) when target in ["published", "withdrawn"],
    do: change_status(s, l, target)

  defp bulk_change(_, _, _), do: {:error, t("Choose a listing action.")}

  @doc "Start a fresh draft on the same space. Each upload gets a separate file key."
  def duplicate(s, id) do
    locked(s, fn ->
      with %Listing{} = l <- get(s, id),
           false <- l.space.property.sold do
        Photos.copy_gallery(s, l.photos, fn urls ->
          fields =
            Map.take(
              l,
              [
                :title,
                :agent_id,
                :space_id,
                :price,
                :transaction,
                :period,
                :available_from,
                :features
              ] ++ Details.public_fields()
            )

          replacements = Map.new(Enum.zip(l.photos, urls))
          data = %{fields | panorama_url: replacements[l.panorama_url]}
          attrs = Map.merge(data, %{photos: urls, status: "draft"})
          persist(s, %Listing{agency_id: s.agency_id}, attrs, "duplicated from listing ##{l.id}")
        end)
      else
        nil -> {:error, :not_found}
        true -> {:error, t("This property has been sold.")}
      end
    end)
  end

  @doc "Apply staff-reviewed descriptions without changing any other listing details."
  def apply_copy(s, id, params) do
    locked(s, fn ->
      with %Listing{} = l <- get(s, id),
           true <- l.status != "archived" and not l.space.property.sold,
           {:ok, changes} <- Details.copy(l, params) do
        persist(s, l, changes, "description updated")
      else
        nil -> {:error, t("This listing is unavailable.")}
        false -> {:error, t("Sold and archived listings are read-only.")}
        error -> error
      end
    end)
  end

  defp locked(s, fun) do
    outer = not Repo.in_transaction?()

    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])
        fun.()
      end)

    if outer and match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  defp persist(s, l, attrs, action) do
    cs =
      Ecto.Changeset.change(l, attrs)
      |> Ecto.Changeset.unique_constraint(:space_id, name: :one_ad_per_space)

    case Repo.insert_or_update(cs) do
      {:ok, stored} ->
        Activity.log(s, "listing", stored.id, action, stored.title)
        {:ok, Repo.preload(stored, [space: :property], force: true)}

      {:error, _} ->
        {:error, t("Withdraw the existing public listing for this space and transaction first.")}
    end
  end

  defp key(id) when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807, do: id

  defp key(id) when is_binary(id) and byte_size(id) <= 19 do
    case Integer.parse(id) do
      {n, ""} -> key(n)
      _ -> nil
    end
  end

  defp key(_), do: nil

  def owners(s), do: CRM.contacts(s) |> Enum.filter(&("owner" in &1.roles))

  def save(s, id, params, uploads \\ []) do
    Photos.with_uploads(s, uploads, fn urls ->
      with {:ok, {saved, removed}} <- save_listing(s, id, params, urls) do
        # Uploaded keys are unique to one listing. Delete only after the outer commit.
        unless Repo.in_transaction?(), do: Photos.remove(s, removed)
        {:ok, saved}
      end
    end)
  end

  @doc "Existing addresses including sold properties, for manager import review."
  def addresses(s) do
    if Scope.manager?(s) do
      Repo.all(
        from p in Property,
          where: p.agency_id == ^s.agency_id,
          select: %{id: p.id, address: p.address}
      )
    else
      []
    end
  end

  @doc "Create a whole-property draft for a reviewed import. Photos must be added before publishing."
  def import_draft(s, params) do
    if Scope.manager?(s) do
      defaults = %{"period" => "month", "access_start" => "09:00", "access_end" => "18:00"}

      values =
        defaults
        |> Map.merge(params)
        |> Map.merge(%{"space" => "new", "space_type" => "whole", "photos" => []})

      with {:ok, {draft, _}} <- save_listing(s, nil, values, [], :import), do: {:ok, draft}
    else
      {:error, :forbidden}
    end
  end

  defp save_listing(s, id, params, urls, source \\ :editor) do
    locked(s, fn ->
      listing = if is_nil(id), do: %Listing{agency_id: s.agency_id}, else: get(s, id)

      with %Listing{} <- listing,
           true <- listing.status != "archived",
           {:ok, agent_id} <- agent(s, params),
           {:ok, offer} <- ad_attrs(params, agent_id, listing, urls),
           {:ok, facts} <- Details.listing(listing, params),
           attrs = Map.merge(offer, facts),
           {:ok, sp} <- select_space(s, listing, params, agent_id),
           :ok <- check_offer(listing, sp, attrs),
           action = if(id, do: "updated", else: "draft created"),
           {:ok, saved} <- persist(s, listing, Map.put(attrs, :space_id, sp.id), action) do
        if source == :editor, do: Autosave.discard(s, listing.id)
        {:ok, {saved, (listing.photos || []) -- saved.photos}}
      else
        nil -> {:error, :not_found}
        false -> {:error, t("Archived listings are read-only.")}
        {:error, _} = result -> result
      end
    end)
  end

  defp agent(s, params) do
    agent_id = if Scope.manager?(s), do: key(params["agent_id"]), else: s.actor_id

    if Scope.agent?(s, agent_id),
      do: {:ok, agent_id},
      else: {:error, t("Choose a member of your agency.")}
  end

  defp check_offer(listing, sp, attrs) do
    cond do
      sp.property.sold ->
        {:error, t("This property has been sold.")}

      sp.space_type == "room" and attrs.transaction == "sale" ->
        {:error, t("Only a whole property can be offered for sale.")}

      listing.id && listing.transaction != attrs.transaction ->
        {:error, t("Create another listing to change between rent and sale.")}

      listing.status == "published" and not eligible?(Map.merge(listing, attrs)) ->
        {:error, t("An active tenancy covers that date. Choose another date.")}

      true ->
        :ok
    end
  end

  defp ad_attrs(params, agent_id, listing, urls) do
    existing = listing.photos || []

    photos =
      params |> Map.get("photos", []) |> List.wrap() |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    features =
      (params["features"] || "")
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()

    with {:ok, price} when price > 0 <- Money.parse(params["price"]),
         {:ok, date} <- Date.from_iso8601(params["available_from"] || "") do
      cond do
        blank?(params["title"]) ->
          {:error, t("Add a public title.")}

        params["transaction"] not in ["rent", "sale"] ->
          {:error, t("Choose rent or sale.")}

        params["period"] not in ["month", "week", "year"] ->
          {:error, t("Choose a rental period.")}

        not Enum.all?(photos, &(&1 in existing or &1 in photo_library())) ->
          {:error, t("Choose photos from this listing or upload new ones.")}

        photos == [] and urls == [] and listing.status != "draft" ->
          {:error, t("Add at least one photo.")}

        length(photos) + length(urls) > Photos.max_entries() ->
          {:error, t("Choose up to 10 photos.")}

        true ->
          {ordered, panorama} = photo_order(params, listing, photos, urls)

          {:ok,
           %{
             agent_id: agent_id,
             title: String.trim(params["title"]),
             transaction: params["transaction"],
             period: params["period"],
             price: price,
             available_from: date,
             features: features,
             photos: ordered,
             panorama_url: panorama,
             notes: params["notes"]
           }}
      end
    else
      _ ->
        {:error,
         t("Enter an available date and a price above zero with up to two decimal places.")}
    end
  end

  defp photo_order(params, listing, photos, urls) do
    # An order may only reference photos already approved above, or a numbered
    # slot from this submission. Never accept an arbitrary file key from the client.
    fresh = Map.new(Enum.with_index(urls), fn {url, i} -> {"upload:#{i}", url} end)
    all = photos ++ urls
    order = List.wrap(params["photo_order"]) |> Enum.map(&Map.get(fresh, &1, &1))
    ordered = (Enum.filter(order, &(&1 in all)) ++ all) |> Enum.uniq()
    chosen = Map.get(params, "panorama", listing.panorama_url)
    panorama = Map.get(fresh, chosen, chosen)
    {ordered, if(panorama in ordered, do: panorama)}
  end

  defp select_space(s, %Listing{id: nil}, %{"space" => "new"} = params, agent_id) do
    with {:ok, p} <-
           save_property(s, %Property{agency_id: s.agency_id, agent_id: agent_id}, params),
         {:ok, whole} <- add_space(s, p, "whole", "Whole property") do
      if params["space_type"] == "room",
        do: add_space(s, p, "room", params["room_name"]),
        else: {:ok, whole}
    end
  end

  defp select_space(s, %Listing{id: nil}, %{"space" => "room:" <> id} = params, _agent_id) do
    case Enum.find(stock(s), &(&1.property_id == key(id))) do
      nil -> {:error, t("Choose a property you manage.")}
      sp -> add_space(s, sp.property, "room", params["room_name"])
    end
  end

  defp select_space(s, %Listing{id: nil}, params, _agent_id) do
    case Enum.find(stock(s), &(&1.id == key(params["space"]))) do
      nil -> {:error, t("Choose an available space.")}
      sp -> {:ok, sp}
    end
  end

  defp select_space(s, listing, params, _agent_id) do
    sp = listing.space

    if Scope.allowed?(s, sp.property.agent_id) do
      with {:ok, p} <- save_property(s, sp.property, params), do: {:ok, %{sp | property: p}}
    else
      {:ok, sp}
    end
  end

  defp save_property(s, p, params) do
    owner = key(params["owner_id"])

    with {:ok, extras} <- Details.property(p, params),
         {:ok, from} <- Ecto.Type.cast(:time, params["access_start"] || ""),
         {:ok, until} <- Ecto.Type.cast(:time, params["access_end"] || ""),
         true <- Time.before?(from, until) do
      cond do
        not (is_integer(owner) and
                 (owner == p.owner_id or Enum.any?(owners(s), &(&1.id == owner)))) ->
          {:error, t("Choose an owner from your contacts.")}

        params["property_type"] not in types() ->
          {:error, t("Choose a property type.")}

        Enum.any?(~w(name address area), &blank?(params[&1])) ->
          {:error, t("Complete the property name, address and area.")}

        true ->
          attrs = %{
            name: String.trim(params["name"]),
            address: String.trim(params["address"]),
            area: String.trim(params["area"]),
            property_type: params["property_type"],
            owner_id: owner,
            access_start: from,
            access_end: until,
            access_notes: params["access_notes"]
          }

          case p
               |> Ecto.Changeset.change(Map.merge(attrs, extras))
               |> Ecto.Changeset.unique_constraint(:address, name: :private_address)
               |> Repo.insert_or_update() do
            {:ok, record} ->
              {:ok, record}

            {:error, _} ->
              {:error,
               t("A property with this address already exists. Choose one of its spaces.")}
          end
      end
    else
      {:error, _} = error -> error
      _ -> {:error, t("Enter an access window with an end time after the start.")}
    end
  end

  defp blank?(v), do: is_nil(v) or String.trim(v) == ""

  defp add_space(s, p, type, name) do
    if blank?(name) do
      {:error, t("Name the room to distinguish it from other spaces.")}
    else
      sp = %Space{
        agency_id: s.agency_id,
        property_id: p.id,
        name: String.trim(name),
        space_type: type
      }

      case sp
           |> Ecto.Changeset.change()
           |> Ecto.Changeset.unique_constraint(:name, name: :unique_space_name)
           |> Repo.insert() do
        {:ok, space} -> {:ok, %{space | property: p}}
        {:error, _} -> {:error, t("That room already exists. Choose it from the space list.")}
      end
    end
  end
end
