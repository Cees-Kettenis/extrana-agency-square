defmodule Square.Passport do
  @moduledoc """
  Staff property records and opt-in, per-file access for a linked owner or tenancy.
  An assignment to one room never gives access to another room's inspection.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1]

  alias Square.{
    Activity,
    Clock,
    CRM,
    Dashboard,
    Inventory,
    Maintenance,
    Portals,
    Rentals,
    Repo,
    Scope
  }

  alias Square.Inventory.{Photos, Property, Space}
  alias Square.Passport.Attachment
  alias Square.Rentals.Tenancy

  defp properties(s) do
    ids = Enum.map(Inventory.properties(s), & &1.id)

    assigned =
      from t in Tenancy,
        where: t.agency_id == ^s.agency_id and t.agent_id == ^s.actor_id,
        select: t.property_id

    from p in Property,
      where: p.agency_id == ^s.agency_id and (p.id in ^ids or p.id in subquery(assigned)),
      order_by: [p.name, p.id]
  end

  def list(s) do
    Repo.all(from p in properties(s), select: map(p, [:id, :name, :area, :property_type, :sold]))
  end

  def search(s, text) when is_binary(text) do
    match = "%#{String.trim(text)}%"

    Repo.all(
      from p in properties(s),
        where: ilike(p.name, ^match) or ilike(p.area, ^match),
        limit: 20,
        select: map(p, [:id, :name, :area])
    )
    |> Enum.map(
      &%{title: &1.name, detail: t("Property") <> " · " <> &1.area, path: "/properties/#{&1.id}"}
    )
  end

  @doc "The property manager or its assigned agent can edit notes for the entire property."
  def assigned_property(s, id) do
    if key = Dashboard.id(id) do
      Repo.one(
        from p in Property,
          where:
            p.agency_id == ^s.agency_id and p.id == ^key and
              (^Scope.manager?(s) or p.agent_id == ^s.actor_id),
          select: map(p, [:id, :name, :agent_id])
      )
    end
  end

  defp property(s, id) do
    if key = Dashboard.id(id), do: Repo.get(properties(s), key)
  end

  def summary(s, id, tab \\ nil) do
    if p = property(s, id) do
      full = Scope.allowed?(s, p.agent_id)
      summary? = tab in [nil, "overview", "history"]

      listings =
        if summary?, do: Enum.filter(Inventory.list(s), &(&1.space.property_id == p.id)), else: []

      terms =
        for row <- Rentals.property_portfolio(s, p.id),
            space = Inventory.space(s, row.tenancy.space_id),
            do: Map.put(row, :space, Inventory.space_name(space))

      files =
        if tab in [nil, "documents", "inspections"] do
          Repo.all(
            from f in staff_files(s), where: f.property_id == ^p.id, order_by: [desc: f.id]
          )
        else
          []
        end

      repairs = if summary?, do: Maintenance.for_property(s, p.id), else: []
      owner = if full && summary?, do: CRM.contact(s, p.owner_id)

      history =
        if tab in [nil, "history"], do: timeline(s, full, p, listings, terms, repairs), else: []

      %{
        property: Map.take(p, [:id, :name, :area, :address, :property_type, :sold, :agent_id]),
        owner: owner,
        contact_access: owner && Scope.allowed?(s, owner.agent_id) && !owner.pending_review,
        full: full,
        terms: terms,
        listings: listings,
        files: files,
        repairs: repairs,
        history: Enum.sort_by(history, & &1.id, :desc)
      }
    end
  end

  # Each event inherits access and its link from the authorized parent record.
  defp timeline(s, full, p, listings, terms, repairs) do
    property = if full, do: events(s, "property", p.id, "/properties/#{p.id}", p.name), else: []
    ads = Enum.flat_map(listings, &events(s, "listing", &1.id, "/listings/#{&1.id}", &1.title))
    jobs = Enum.flat_map(repairs, &events(s, "repair", &1.id, "/maintenance/#{&1.id}", &1.issue))

    rent =
      Enum.flat_map(terms, fn row ->
        path = "/rentals/#{row.tenancy.id}"
        title = "#{row.tenant.name} · #{row.space}"

        events(s, "tenancy", row.tenancy.id, path, title) ++
          Enum.flat_map(row.charge_ids, &events(s, "charge", &1, path, title))
      end)

    property ++ ads ++ jobs ++ rent
  end

  defp events(s, type, id, path, title) do
    Enum.map(Activity.list(s, type, id), &Map.merge(&1, %{path: path, title: title}))
  end

  defp files(agency) do
    from f in Attachment,
      join: p in Property,
      on: p.id == f.property_id and p.agency_id == f.agency_id,
      left_join: t in Tenancy,
      on: t.id == f.tenancy_id and t.property_id == f.property_id and t.agency_id == f.agency_id,
      where: f.agency_id == ^agency and (is_nil(f.tenancy_id) or not is_nil(t.id))
  end

  defp staff_files(s) do
    from [f, p, t] in files(s.agency_id),
      where:
        ^Scope.manager?(s) or (is_nil(f.tenancy_id) and p.agent_id == ^s.actor_id) or
          t.agent_id == ^s.actor_id
  end

  defp portal_files(%{agency_id: agency, contact_id: id, role: "owner"}) do
    from [f, p] in files(agency),
      where: f.audience in ["owner", "both"] and f.owner_id == ^id and p.owner_id == ^id
  end

  defp portal_files(%{agency_id: agency, contact_id: id, role: "tenant"}) do
    from [f, _, t] in files(agency),
      join: participant in "tenancy_tenants",
      on: participant.agency_id == f.agency_id and participant.tenancy_id == t.id,
      where: f.audience in ["tenant", "both"] and participant.contact_id == ^id
  end

  def shared(token) do
    with {:ok, grant} <- Portals.resolve(token) do
      Repo.all(
        from [f, p, t] in portal_files(grant),
          left_join: sp in Space,
          on: sp.agency_id == t.agency_id and sp.id == t.space_id and sp.property_id == p.id,
          order_by: [p.name, p.id, desc: t.start_date, desc: t.id, desc: f.id],
          select: %{
            id: f.id,
            label: f.label,
            kind: f.kind,
            condition: f.condition,
            logged_at: f.logged_at,
            property: p.name,
            space: sp.name,
            space_type: sp.space_type,
            term_start: t.start_date,
            tenancy_id: t.id
          }
      )
    else
      _ -> []
    end
  end

  defp locked(s, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

        if fresh = Scope.fetch(s.agency_id, s.actor_id),
          do: fun.(fresh),
          else: {:error, :forbidden}
      end)

    if match?({:ok, _}, result), do: Activity.notify(s)
    result
  end

  # Only temporary paths obtained from LiveView uploads are passed here.
  def attach(s, id, attrs, {temp, type}) do
    with {:ok, fields} <- details(attrs),
         {:ok, ext, content} <- clean(fields.kind, temp, type) do
      filename = Ecto.UUID.generate() <> "." <> ext
      entry = %{fields | filename: filename, agency_id: s.agency_id, actor_id: s.actor_id}

      result =
        locked(s, fn current ->
          with %Property{} = p <- property(current, id),
               {:ok, owner} <- linked_owner(current, p, entry),
               {:ok, saved} <-
                 Repo.insert(%{
                   entry
                   | property_id: p.id,
                     owner_id: owner,
                     logged_at: Clock.now(current)
                 }),
               :ok <- store(saved, content) do
            log(
              current,
              saved,
              if(saved.kind == "document", do: "Document added", else: "Room inspected")
            )

            {:ok, saved}
          else
            nil -> {:error, :forbidden}
            error -> error
          end
        end)

      if match?({:error, _}, result), do: File.rm(path(entry))
      result
    end
  end

  def attach(_, _, _, _), do: {:error, t("Choose a file to save.")}

  defp details(attrs) do
    kind = attrs["kind"]
    label = text(attrs["label"])
    condition = text(attrs["condition"])
    tenancy = Dashboard.id(attrs["tenancy_id"])

    cond do
      kind not in ~w(document arrival departure) ->
        {:error, t("Choose a document or inspection.")}

      String.length(label) not in 1..100 ->
        {:error, t("Enter a name up to 100 characters.")}

      kind != "document" && is_nil(tenancy) ->
        {:error, t("Choose a tenancy for this inspection.")}

      attrs["tenancy_id"] not in [nil, ""] && is_nil(tenancy) ->
        {:error, :forbidden}

      kind != "document" && String.length(condition) not in 1..1000 ->
        {:error, t("Describe the condition of this room in up to 1,000 characters.")}

      true ->
        {:ok,
         %Attachment{
           tenancy_id: tenancy,
           label: label,
           kind: kind,
           condition: if(kind != "document", do: condition)
         }}
    end
  end

  defp text(value) when is_binary(value), do: String.trim(value)
  defp text(_), do: ""

  defp linked_owner(s, p, %{tenancy_id: nil}) do
    if Scope.allowed?(s, p.agent_id), do: {:ok, p.owner_id}, else: {:error, :forbidden}
  end

  defp linked_owner(s, p, entry) do
    case Rentals.get(s, entry.tenancy_id) do
      %{property_id: id, owner_id: owner} when id == p.id -> {:ok, owner}
      _ -> {:error, :forbidden}
    end
  end

  def share(s, id, audience) do
    locked(s, fn current ->
      with key when is_integer(key) <- Dashboard.id(id),
           %Attachment{} = file <- Repo.get(staff_files(current), key),
           true <-
             audience in ~w(staff owner) or
               (file.tenancy_id != nil and audience in ~w(tenant both)),
           {:ok, saved} <- file |> Ecto.Changeset.change(audience: audience) |> Repo.update() do
        if file.audience != audience,
          do: log(current, saved, "File access changed to #{audience}")

        {:ok, saved}
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  defp log(s, f, event) do
    if f.tenancy_id do
      Activity.log(s, "tenancy", f.tenancy_id, event, f.label)
    else
      Activity.log(s, "property", f.property_id, event, f.label)
    end
  end

  def file(access, id) do
    with id when is_integer(id) <- Dashboard.id(id),
         %Ecto.Query{} = query <- authorized_files(access),
         %Attachment{} = entry <- Repo.get(query, id),
         filename = path(entry),
         true <- File.regular?(filename) do
      {entry.kind, filename}
    else
      _ -> nil
    end
  end

  defp authorized_files(%Scope{} = s), do: staff_files(s)

  defp authorized_files(token) when is_binary(token) do
    with {:ok, grant} <- Portals.resolve(token), do: portal_files(grant)
  end

  defp authorized_files(_), do: nil

  defp clean("document", temp, "application/pdf") do
    with {:ok, %{size: n}} when n in 1..8_000_000 <- File.stat(temp),
         {:ok, <<"%PDF-", _::binary>> = pdf} <- File.read(temp),
         true <- Regex.match?(~r/%%EOF\s*\z/, pdf) do
      {:ok, "pdf", pdf}
    else
      _ -> {:error, t("Choose a PDF up to 8 MB.")}
    end
  end

  defp clean(_, temp, type), do: Photos.clean_upload(temp, type)

  defp store(f, bytes) do
    file = path(f)

    with :ok <- File.mkdir_p(Path.dirname(file)),
         :ok <- File.write(file, bytes, [:exclusive]) do
      :ok
    else
      _ -> {:error, t("Couldn't store this file. Check disk space and try again.")}
    end
  end

  defp path(f) do
    root =
      System.get_env("SQUARE_PHOTO_DIR") ||
        Path.join([System.user_home!(), ".local", "share", "agency-square", "photos"])

    Path.join([Path.expand(root), to_string(f.agency_id), "passport", f.filename])
  end

  def rooms(files) do
    files
    |> Enum.reject(&(&1.kind == "document"))
    |> Enum.group_by(&{&1.tenancy_id, String.downcase(&1.label)})
    |> Enum.sort_by(fn {{term, name}, _} -> {-term, name} end)
    |> Enum.map(fn {_, [latest | _] = records} ->
      %{
        id: latest.id,
        label: latest.label,
        term: latest.tenancy_id,
        arrival: Enum.filter(records, &(&1.kind == "arrival")),
        departure: Enum.filter(records, &(&1.kind == "departure"))
      }
    end)
  end
end
