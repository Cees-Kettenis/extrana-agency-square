defmodule Square.Collections do
  @moduledoc "Share a live CRM shortlist without exposing the opportunity, customer or agency records."
  import Ecto.Query
  import Square.I18n, only: [t: 1]
  alias Square.{Activity, Clock, CRM, Dashboard, Inventory, Repo, Scope, Tasks}
  alias Square.Collections.{Link, Response}
  alias Square.CRM.Enquiry

  @lifetime 14
  defp invalid, do: t("This collection is unavailable. Ask the agent for a new link.")

  def active(s, id) do
    with %{id: id, status: status, pending_review: false} when status not in ["won", "lost"] <-
           CRM.enquiry(s, id),
         %Link{} = link <- current(s.agency_id, id) do
      Map.take(link, [:id, :expires_at])
    else
      _ -> nil
    end
  end

  def responses(s, id) do
    if e = CRM.enquiry(s, id) do
      Repo.all(
        from r in Response,
          where: r.agency_id == ^s.agency_id and r.enquiry_id == ^e.id,
          select: {r.listing_id, map(r, [:reaction, :reason, :question])}
      )
      |> Map.new()
    else
      %{}
    end
  end

  @doc "Create a link or explicitly replace the exact one the agent reviewed."
  def share(s, id, previous_id \\ nil) do
    locked(s.agency_id, fn ->
      with %{id: id} <- CRM.enquiry(s, id),
           %{preview: text} when is_binary(text) <- CRM.matches(s, id) do
        old = current(s.agency_id, id)

        if (old && old.id) == previous_id do
          token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
          expires = DateTime.add(Clock.now(s), @lifetime, :day)

          Repo.delete_all(
            from l in Link, where: l.agency_id == ^s.agency_id and l.enquiry_id == ^id
          )

          link =
            Repo.insert!(%Link{
              agency_id: s.agency_id,
              enquiry_id: id,
              digest: digest(token),
              expires_at: expires
            })

          Activity.log(
            s,
            "enquiry",
            id,
            if(old, do: "Replaced shortlist link", else: "Created shortlist link")
          )

          {:ok, %{id: link.id, token: token, expires_at: expires}}
        else
          {:error, t("The link changed. Check the current link and try again.")}
        end
      else
        %{preview: nil} -> {:error, t("Shortlist at least one available property first.")}
        _ -> {:error, :not_found}
      end
    end)
  end

  def revoke(s, id, link_id) do
    locked(s.agency_id, fn ->
      with %{id: id} <- CRM.enquiry(s, id),
           %Link{id: ^link_id} = link <- current(s.agency_id, id) do
        Repo.delete!(link)
        Activity.log(s, "enquiry", id, "Stopped sharing shortlist")
        {:ok, :revoked}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp current(agency, id) do
    now = Clock.now(%{agency_id: agency})

    Repo.one(
      from l in Link,
        where: l.agency_id == ^agency and l.enquiry_id == ^id and l.expires_at > ^now
    )
  end

  defp digest(token), do: :crypto.hash(:sha256, token)
  defp agency_id, do: Application.fetch_env!(:square, :public_agency_id)

  # Derive the assigned scope from the open opportunity, never from a guest.
  # Reuse CRM eligibility, including availability on the requested move-in date.
  defp resolve(token) when is_binary(token) and byte_size(token) == 43 do
    agency = agency_id()

    row =
      Repo.one(
        from l in Link,
          join: e in Enquiry,
          on: e.agency_id == l.agency_id and e.id == l.enquiry_id,
          where: l.agency_id == ^agency and l.digest == ^digest(token),
          select: {l, e.agent_id}
      )

    with {%Link{} = link, agent_id} <- row,
         %Scope{} = s <- Scope.fetch(agency, agent_id),
         true <- DateTime.after?(link.expires_at, Clock.now(s)),
         %{items: items} <- CRM.matches(s, link.enquiry_id) do
      {:ok, s, link, for(item <- items, item.selected, do: item.home)}
    else
      _ -> {:error, invalid()}
    end
  end

  defp resolve(_), do: {:error, invalid()}

  def fetch(token) do
    with {:ok, s, link, homes} <- resolve(token) do
      reactions =
        Repo.all(
          from r in Response,
            where: r.agency_id == ^s.agency_id and r.enquiry_id == ^link.enquiry_id,
            select: {r.listing_id, r.reaction}
        )
        |> Map.new()

      cards = for home <- homes, do: %{id: home.id, home: home, reaction: reactions[home.id]}
      {:ok, %{expires_at: link.expires_at, cards: cards}}
    end
  end

  def respond(token, listing_id, action, text \\ "") do
    locked(agency_id(), fn ->
      with {:ok, s, link, homes} <- resolve(token),
           id when is_integer(id) <- Dashboard.id(listing_id),
           home when not is_nil(home) <- Enum.find(homes, &(&1.id == id)) do
        previous =
          Repo.get_by(Response,
            agency_id: s.agency_id,
            enquiry_id: link.enquiry_id,
            listing_id: id
          ) ||
            %Response{agency_id: s.agency_id, enquiry_id: link.enquiry_id, listing_id: id}

        with {:ok, fields, label, comment} <- feedback(action, text) do
          changeset = Ecto.Changeset.change(previous, fields)

          if map_size(changeset.changes) > 0 do
            changeset
            |> Ecto.Changeset.put_change(:updated_at, Clock.now(s))
            |> Repo.insert_or_update!()

            detail = Enum.join(Enum.reject([home.title, comment], &is_nil/1), " · ")
            Activity.log(s, "enquiry", link.enquiry_id, label, detail)
            assign_feedback(s, link.enquiry_id, home, label, detail)
          else
            {:ok, :unchanged}
          end
        end
      else
        {:error, _} = error -> error
        _ -> {:error, t("That property is no longer in this collection.")}
      end
    end)
  end

  defp feedback("favourite", _),
    do: {:ok, %{reaction: "favourite", reason: nil}, "Guest favourited", nil}

  defp feedback("clear", _),
    do: {:ok, %{reaction: nil, reason: nil}, "Guest cleared a choice", nil}

  defp feedback(action, text) when action in ["dismiss", "question"] and is_binary(text) do
    text = String.trim(text)

    cond do
      String.length(text) > 500 or String.contains?(text, <<0>>) ->
        {:error, t("Use up to 500 characters.")}

      action == "dismiss" ->
        reason = if text != "", do: text
        {:ok, %{reaction: "dismissed", reason: reason}, "Guest passed on a property", reason}

      text == "" ->
        {:error, t("Enter your question.")}

      true ->
        {:ok, %{question: text}, "Guest asked a question", text}
    end
  end

  defp feedback(_, _), do: {:error, t("Choose a valid response.")}

  defp assign_feedback(s, id, home, label, detail) do
    e = CRM.enquiry(s, id)
    property_id = Inventory.public_listing(s.agency_id, home.id).property_id

    with {:ok, _} <-
           Tasks.put(s, %{
             key: "shortlist:#{id}",
             kind: "shortlist",
             agent_id: e.agent_id,
             property_id: property_id,
             contact_id: e.contact_id,
             title: "Review #{e.contact.name}’s shortlist",
             detail: "#{label} · #{detail}",
             path: "/enquiries/#{id}",
             due_on: Clock.today(s)
           }) do
      {:ok, :recorded}
    end
  end

  defp locked(agency, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [agency])
        fun.()
      end)

    if match?({:ok, _}, result) and not Repo.in_transaction?(),
      do: Activity.notify(%{agency_id: agency})

    result
  end

  # Runs inside CRM's locked transaction. A separate task preserves the agent's
  # original next action when a guest gets in touch.
  def sync_task(s, e) do
    key = "shortlist:#{e.id}"

    case Tasks.lookup(s, key) do
      %{status: "open"} when e.status in ["won", "lost"] ->
        Tasks.resolve(s, key)

      %{status: "open"} = task when task.agent_id != e.agent_id ->
        fields =
          Map.take(task, [:key, :kind, :contact_id, :property_id, :title, :detail, :path, :due_on])

        {:ok, _} = Tasks.put(s, Map.put(fields, :agent_id, e.agent_id))
        :ok

      _ ->
        :ok
    end
  end
end
