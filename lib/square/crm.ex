defmodule Square.CRM do
  @moduledoc """
  Agency address book and opportunity pipeline. New website submissions never
  overwrite an existing person's details. A suspected match stays provisional
  until staff confirm the identity or explicitly keep the records separate.
  """
  import Ecto.Query
  import Square.I18n, only: [t: 1, t: 2]
  alias Square.{Activity, Clock, Inventory, Money, Repo, Scope, Tasks, Viewings}
  alias Square.CRM.{Contact, Enquiry, Matching}

  @roles ~w(owner tenant buyer renter)
  @stages ~w(new contacted viewing negotiation won lost)
  @closed ~w(won lost)
  @owner_stages ~w(prospect follow_up interested secured declined)
  def roles, do: @roles
  def stages, do: @stages
  def owner_stages, do: @owner_stages
  def seed!(s), do: Square.CRM.Seeds.contacts(s)
  def seed_enquiries!(s), do: Square.CRM.Seeds.enquiries(s)

  defp transaction(agency_id, fun) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [agency_id])
        {:ok, fun.()}
      end)

    if match?({:ok, _}, result) and not Repo.in_transaction?(),
      do: Activity.notify(%{agency_id: agency_id})

    result
  end

  defp assigned(s, schema) do
    query = from x in schema, where: x.agency_id == ^s.agency_id
    if Scope.manager?(s), do: query, else: where(query, [x], x.agent_id == ^s.actor_id)
  end

  defp visible_contacts(s) do
    base = from c in Contact, where: c.agency_id == ^s.agency_id and not c.pending_review

    if Scope.manager?(s) do
      base
    else
      linked = select(assigned(s, Enquiry), [e], e.contact_id)
      where(base, [c], c.agent_id == ^s.actor_id or c.id in subquery(linked))
    end
  end

  @doc "Internal agency lookup for other contexts after checking access to the linked record."
  def contact(s, id), do: Repo.get_by(Contact, agency_id: s.agency_id, id: record_id(id))
  def assigned_contact(s, id), do: Repo.get(visible_contacts(s), record_id(id))

  def contacts(s),
    do: Repo.all(from c in assigned(s, Contact), where: not c.pending_review, order_by: c.name)

  def directory(s), do: Repo.all(from c in visible_contacts(s), order_by: c.name)
  def enquiry(s, id), do: Repo.get(assigned(s, Enquiry), record_id(id)) |> Repo.preload(:contact)

  def enquiries(s),
    do: Repo.all(from e in assigned(s, Enquiry), order_by: [desc: e.id], preload: [:contact])

  def for_contact(s, id),
    do:
      Repo.all(from e in assigned(s, Enquiry), where: e.contact_id == ^id, order_by: [desc: e.id])

  def contact_history(s, id) do
    case assigned_contact(s, id) do
      nil ->
        []

      person ->
        entries =
          if Scope.allowed?(s, person.agent_id),
            do: Activity.list(s, "contact", person.id),
            else: []

        events =
          for e <- for_contact(s, person.id),
              item <- Activity.list(s, "enquiry", e.id),
              item.action != "handled" do
            Map.put(item, :listing_title, e.listing_title)
          end

        Enum.sort_by(entries ++ events, &{DateTime.to_unix(&1.at), Map.get(&1, :id)}, :desc)
    end
  end

  # Only system-suggested actions have translations. Free text is kept verbatim.
  def display_action("Contact owner"), do: t("Contact owner")
  def display_action("Reply to enquiry"), do: t("Reply to enquiry")
  def display_action("Offer a viewing time"), do: t("Offer a viewing time")
  def display_action("Contact customer"), do: t("Contact customer")
  def display_action("Discuss terms"), do: t("Discuss terms")
  def display_action("Follow up after viewing"), do: t("Follow up after viewing")
  def display_action("Offer another viewing"), do: t("Offer another viewing")
  def display_action("Confirm viewing"), do: t("Confirm viewing")
  def display_action("Attend viewing"), do: t("Attend viewing")
  def display_action("Offer another property"), do: t("Offer another property")
  def display_action(value), do: value

  def display_stage("new"), do: t("New")
  def display_stage("contacted"), do: t("Contacted")
  def display_stage("viewing"), do: t("Viewing")
  def display_stage("negotiation"), do: t("Negotiation")
  def display_stage("won"), do: t("Won")
  def display_stage("lost"), do: t("Lost")

  def today(s, filters) do
    query =
      from e in assigned(s, Enquiry),
        where: e.status == "new",
        preload: [:contact],
        order_by: [desc: e.id]

    query =
      if filters.property_id,
        do: where(query, [e], e.property_id == ^filters.property_id),
        else: query

    query =
      if filters.agent_id, do: where(query, [e], e.agent_id == ^filters.agent_id), else: query

    Repo.all(query)
    |> Enum.filter(
      &(Date.compare(Clock.local(&1.created_at) |> NaiveDateTime.to_date(), filters.date) != :gt)
    )
    |> Enum.map(fn e ->
      %{
        kind: :unanswered,
        id: e.id,
        agent_id: e.agent_id,
        property_id: e.property_id,
        title: e.contact.name,
        detail: Enum.join(Enum.reject([e.listing_title, e.message], &is_nil/1), " · "),
        due: e.follow_up || NaiveDateTime.to_date(Clock.local(e.created_at)),
        path: "/enquiries/#{e.id}",
        action:
          if(e.pending_review,
            do: t("Review contact"),
            else: display_action(e.next_action) || t("Respond")
          ),
        amount: nil
      }
    end)
  end

  def search(s, text) do
    term = "%" <> text <> "%"

    people =
      Repo.all(
        from c in visible_contacts(s),
          where: ilike(c.name, ^term) or ilike(c.phone, ^term) or ilike(c.email, ^term),
          limit: 20
      )

    deals =
      Repo.all(
        from e in assigned(s, Enquiry),
          join: c in Contact,
          on: c.id == e.contact_id and c.agency_id == e.agency_id,
          where: ilike(c.name, ^term) or ilike(e.listing_title, ^term),
          preload: [contact: c],
          limit: 20
      )

    Enum.map(
      deals,
      &%{
        title: &1.contact.name,
        detail: "#{&1.listing_title} · #{String.downcase(display_stage(&1.status))}",
        path: "/enquiries/#{&1.id}"
      }
    ) ++
      Enum.map(
        people,
        &%{
          title: &1.name,
          detail: t("Contact") <> " · " <> (&1.phone || &1.email || ""),
          path: "/contacts/#{&1.id}"
        }
      )
  end

  defp identity(attrs) do
    case contact_identity(attrs) do
      {:ok, identity} -> identity
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  @doc "Validate and normalise a contact for both intake and spreadsheet review."
  def contact_identity(attrs) do
    with {:ok, name} <- checked_text(attrs["name"], 100),
         {:ok, phone} <- checked_text(attrs["phone"], 40),
         {:ok, email} <- checked_text(attrs["email"], 180) do
      digits = if phone, do: String.replace(phone, ~r/[^0-9]/, "")

      cond do
        digits && byte_size(digits) not in 7..15 ->
          {:error, t("Enter a phone number with 7 to 15 digits.")}

        !name ->
          {:error, t("Enter a contact name.")}

        !phone and !email ->
          {:error, t("Enter a phone number or email address.")}

        email && !Regex.match?(~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/, email) ->
          {:error, t("Check the email address.")}

        true ->
          key =
            case digits do
              "00" <> intl -> intl
              "0" <> national -> "60" <> national
              other -> other
            end

          {:ok,
           %{
             name: name,
             phone: phone,
             phone_key: key,
             email: email,
             email_key: email && String.downcase(email)
           }}
      end
    end
  end

  defp candidates(s, identity) do
    phone = identity.phone_key || ""
    email = identity.email_key || ""

    Repo.all(
      from c in Contact,
        where:
          c.agency_id == ^s.agency_id and not c.pending_review and
            (c.phone_key == ^phone or c.email_key == ^email),
        order_by: c.name
    )
  end

  defp open_enquiry(s, id) do
    case enquiry(s, id) do
      %Enquiry{pending_review: false, status: stage} = e when stage not in @closed -> e
      _ -> nil
    end
  end

  defp selections(s, id) do
    from item in "shortlist_items",
      where: item.agency_id == ^s.agency_id and item.enquiry_id == ^id
  end

  @doc "Rank current inventory and build a preview from the still-eligible shortlist only."
  def matches(s, id) do
    if e = open_enquiry(s, id) do
      ids = Repo.all(from item in selections(s, e.id), order_by: item.id, select: item.listing_id)
      results = Matching.rank(s, e, ids)
      Map.put(results, :preview, Matching.preview(e, results.items))
    end
  end

  def save_preferences(s, id, attrs) do
    transaction(s.agency_id, fn ->
      e = open_enquiry(s, id) || Repo.rollback(:not_found)

      unless attrs["transaction"] in ~w(rent sale) and attrs["space"] in ~w(room whole any),
        do: Repo.rollback(t("Choose a transaction and space type."))

      move_in = date(attrs["move_in"])

      if move_in && Date.before?(move_in, Clock.today(s)),
        do:
          Repo.rollback(
            t("Choose a move-in date from today onwards, or leave the date flexible.")
          )

      updated =
        change(e, %{
          budget: amount(attrs["budget"]),
          move_in: move_in,
          areas: text(attrs["areas"], 200),
          preferred_transaction: attrs["transaction"],
          preferred_space_type: attrs["space"]
        })

      Activity.log(
        s,
        "enquiry",
        e.id,
        "Matching preferences updated",
        history([
          updated.preferred_transaction,
          updated.preferred_space_type,
          updated.budget && Money.format(updated.budget),
          updated.areas,
          move_in
        ])
      )

      updated
    end)
  end

  def shortlist(s, id, listing_id, selected) when is_boolean(selected) do
    transaction(s.agency_id, fn ->
      e = open_enquiry(s, id) || Repo.rollback(:not_found)
      listing_id = record_id(listing_id)

      if selected do
        relevant = Matching.rank(s, e, []).items
        item = Enum.find(relevant, &(&1.id == listing_id)) || Repo.rollback(:unavailable)
        fields = %{agency_id: s.agency_id, enquiry_id: e.id, listing_id: listing_id}
        {count, _} = Repo.insert_all("shortlist_items", [fields], on_conflict: :nothing)
        if count > 0, do: Activity.log(s, "enquiry", e.id, "Shortlisted", item.home.title)
      else
        {count, _} =
          Repo.delete_all(from item in selections(s, e.id), where: item.listing_id == ^listing_id)

        if count > 0,
          do: Activity.log(s, "enquiry", e.id, "Removed from shortlist", "Listing ##{listing_id}")
      end

      e
    end)
  end

  def possible_matches(s, id) do
    case enquiry(s, id) do
      %Enquiry{pending_review: true, contact: c} ->
        candidates(s, c) |> Enum.filter(&Scope.allowed?(s, &1.agent_id))

      _ ->
        []
    end
  end

  def review(s, id, target) do
    transaction(s.agency_id, fn ->
      e = enquiry(s, id) || Repo.rollback(:not_found)
      if !e.pending_review, do: Repo.rollback(t("This contact has already been reviewed."))
      current = e.contact

      {contact, detail} =
        if target == "separate" do
          if Enum.any?(candidates(s, current), &(!Scope.allowed?(s, &1.agent_id))) do
            Repo.rollback(
              t(
                "A manager must compare all possible matches before keeping these contacts separate."
              )
            )
          end

          {change(current, %{pending_review: false}), "Kept #{current.name} as a separate person"}
        else
          candidate =
            Enum.find(possible_matches(s, id), &(&1.id == record_id(target))) ||
              Repo.rollback(:forbidden)

          kept =
            change(candidate, %{
              roles: Enum.uniq(candidate.roles ++ current.roles),
              phone: candidate.phone || current.phone,
              phone_key: candidate.phone_key || current.phone_key,
              email: candidate.email || current.email,
              email_key: candidate.email_key || current.email_key
            })

          {kept, "Matched #{current.name} (#{current.phone || current.email}) with #{kept.name}"}
        end

      updated = change(e, %{contact_id: contact.id, pending_review: false})
      if contact.id != current.id, do: Repo.delete!(current)
      if updated.follow_up, do: enquiry_task(s, %{updated | contact: contact})
      Activity.log(s, "enquiry", e.id, "Contact reviewed", detail)
      Activity.log(s, "contact", contact.id, "Enquiry linked", e.listing_title)
      Repo.preload(updated, :contact, force: true)
    end)
  end

  def create_contact(s, attrs), do: save_contact(s, nil, attrs)
  def update_contact(s, id, attrs), do: save_contact(s, id, attrs)

  defp save_contact(s, id, attrs) do
    transaction(s.agency_id, fn ->
      current =
        if id, do: Repo.get(assigned(s, Contact), record_id(id)) || Repo.rollback(:not_found)

      if current && current.pending_review, do: Repo.rollback(:forbidden)
      ident = identity(attrs)
      other = Enum.find(candidates(s, ident), &(&1.id != record_id(id)))

      if other && (attrs["distinct"] != "true" || !Scope.allowed?(s, other.agent_id)) do
        hint =
          if Scope.allowed?(s, other.agent_id),
            do: t("Check %{name} in Contacts.", name: other.name),
            else: t("Ask the manager to review.")

        Repo.rollback(
          Enum.join(
            [
              t("This phone or email already appears on another record."),
              hint,
              t("Only confirm a separate person after checking.")
            ],
            " "
          )
        )
      end

      roles = Enum.filter(@roles, &(&1 in List.wrap(attrs["roles"])))
      if roles == [], do: Repo.rollback(t("Choose at least one role."))

      if current && current.roles -- roles != [],
        do: Repo.rollback(t("Keep existing roles so linked records stay available."))

      agent_id = agent(s, attrs["agent_id"], if(current, do: current.agent_id, else: s.actor_id))

      fields =
        Map.merge(ident, %{
          agent_id: agent_id,
          roles: roles,
          owner_stage: if("owner" in roles, do: (current && current.owner_stage) || "prospect")
        })

      record =
        if current do
          change(current, fields)
        else
          Repo.insert!(
            struct!(%Contact{agency_id: s.agency_id, created_at: Clock.now(s)}, fields)
          )
        end

      if record.follow_up, do: owner_task(s, record)

      Activity.log(
        s,
        "contact",
        record.id,
        if(id, do: "Contact updated", else: "Contact added"),
        Enum.join(roles, ", ")
      )

      record
    end)
  end

  def update_owner(s, id, attrs) do
    transaction(s.agency_id, fn ->
      owner = Repo.get(assigned(s, Contact), record_id(id)) || Repo.rollback(:not_found)
      if "owner" not in owner.roles or owner.pending_review, do: Repo.rollback(:not_found)
      stage = attrs["owner_stage"]
      if stage not in @owner_stages, do: Repo.rollback(t("Choose a valid owner stage."))
      follow_up = unless stage in ["secured", "declined"], do: date(attrs["follow_up"])

      if stage == "follow_up" and !follow_up,
        do: Repo.rollback(t("Set a date for the follow-up."))

      action = text(attrs["next_action"], 200)
      note = text(attrs["note"])

      updated =
        change(owner, %{
          owner_stage: stage,
          follow_up: follow_up,
          next_action: if(follow_up, do: action || "Contact owner")
        })

      owner_task(s, updated)

      Activity.log(
        s,
        "contact",
        record_id(id),
        "Owner · " <> String.replace(stage, "_", " "),
        history([note, updated.next_action, follow_up])
      )

      updated
    end)
  end

  defp owner_task(s, c) do
    key = "owner:#{c.id}"

    if c.follow_up do
      {:ok, _} =
        Tasks.put(s, %{
          key: key,
          kind: "follow_up",
          agent_id: c.agent_id,
          contact_id: c.id,
          property_id: nil,
          title: c.next_action,
          detail: c.name,
          path: "/contacts/#{c.id}",
          due_on: c.follow_up
        })
    else
      Tasks.resolve(s, key)
    end
  end

  def intake(agency_id, listing_id, attrs) do
    transaction(agency_id, fn ->
      listing =
        Inventory.public_listing(agency_id, record_id(listing_id)) || Repo.rollback(:unavailable)

      agent_id = Square.Tools.cover(%{agency_id: agency_id}, listing.agent_id)
      listing = %{listing | agent_id: agent_id}
      s = Scope.fetch(agency_id, agent_id) || Repo.rollback(:unavailable)
      insert_enquiry(s, listing, attrs, nil, "Website")
    end)
  end

  def create_enquiry(s, attrs) do
    transaction(s.agency_id, fn ->
      listing =
        Inventory.public_listing(s.agency_id, record_id(attrs["listing_id"])) ||
          Repo.rollback(:unavailable)

      # A new customer uses the same identity, role and duplicate review as website intake.
      c =
        case attrs["contact_id"] do
          "new" -> nil
          id -> assigned_contact(s, id) || Repo.rollback(:not_found)
        end

      agent_id = agent(s, attrs["agent_id"], s.actor_id)
      source = attrs["source"]

      unless source in ["Call", "Referral", "Walk-in", "WhatsApp"],
        do: Repo.rollback(t("Choose an enquiry source."))

      insert_enquiry(s, %{listing | agent_id: agent_id}, attrs, c, source)
    end)
  end

  defp insert_enquiry(s, listing, attrs, existing, source) do
    role = if listing.transaction == "sale", do: "buyer", else: "renter"

    c =
      if existing do
        change(existing, %{roles: Enum.uniq([role | existing.roles])})
      else
        ident = identity(attrs)
        pending = candidates(s, ident) != []

        struct!(
          %Contact{
            agency_id: s.agency_id,
            agent_id: listing.agent_id,
            roles: [role],
            created_at: Clock.now(s),
            pending_review: pending
          },
          ident
        )
        |> Repo.insert!()
      end

    move_in = date(attrs["move_in"])

    if move_in && Date.before?(move_in, Clock.today(s)),
      do: Repo.rollback(t("Choose a move-in date from today onwards."))

    e =
      Repo.insert!(%Enquiry{
        agency_id: s.agency_id,
        agent_id: listing.agent_id,
        contact_id: c.id,
        listing_id: listing.id,
        property_id: listing.property_id,
        space_id: listing.space_id,
        listing_title: listing.title,
        source: source,
        status: "new",
        transaction: listing.transaction,
        budget: amount(attrs["budget"]),
        move_in: move_in,
        areas: text(attrs["areas"], 200) || listing.area,
        message: text(attrs["message"]),
        next_action: "Reply to enquiry",
        pending_review: c.pending_review,
        created_at: Clock.now(s)
      })

    Activity.log(s, "enquiry", e.id, "#{source} enquiry", e.message || listing.title)
    e
  end

  def update_enquiry(s, id, attrs), do: edit_enquiry(s, id, attrs, :internal)

  @doc "An agent confirms the first reply was sent outside the workspace."
  def record_reply(s, id), do: edit_enquiry(s, id, %{"status" => "contacted"}, :reply)

  defp edit_enquiry(s, id, attrs, intent) do
    transaction(s.agency_id, fn ->
      e = enquiry(s, id) || Repo.rollback(:not_found)
      if e.status in @closed, do: Repo.rollback(t("This enquiry is closed."))
      if e.pending_review, do: Repo.rollback(t("Review the contact match first."))

      if intent == :reply and e.status != "new",
        do: Repo.rollback(t("This enquiry has already moved on."))

      stage = Map.get(attrs, "status", e.status)
      reason = text(attrs["reason"], 500)
      note = text(attrs["note"], 1500)
      if stage not in @stages, do: Repo.rollback(t("Choose a valid stage."))

      if stage in @closed and !reason,
        do: Repo.rollback(t("Give a reason for closing this enquiry."))

      agent_id = agent(s, attrs["agent_id"], e.agent_id)

      if stage == "won" do
        case Inventory.public_listing(s.agency_id, e.listing_id) do
          %{space_id: space, transaction: type}
          when space == e.space_id and type == e.transaction ->
            :ok

          _ ->
            Repo.rollback(
              t("The original listing is no longer available. Offer another property.")
            )
        end
      end

      if stage in @closed, do: :ok = Viewings.close_enquiry(s, e.id)

      agreed_value =
        if stage == "won" and e.transaction == "sale" do
          price =
            amount(attrs["agreed_value"]) || Repo.rollback(t("Enter the agreed sale value."))

          case Inventory.withdraw(s, e.space_id, "sale", nil, nil) do
            {:ok, ids} -> flag_affected(s, ids, e.id)
            {:error, reason} -> Repo.rollback(reason)
          end

          price
        end

      if agent_id != e.agent_id do
        case Viewings.reassign(s, e.id, agent_id) do
          :ok -> :ok
          {:error, reason} -> Repo.rollback(reason)
        end

        transfer_contact(s, e, agent_id)

        Activity.log(
          s,
          "enquiry",
          e.id,
          "Reassigned",
          "#{agent_name(s, e.agent_id)} to #{agent_name(s, agent_id)}"
        )
      end

      follow_up = if stage not in @closed, do: date(Map.get(attrs, "follow_up", e.follow_up))

      next_action =
        if stage not in @closed do
          entered = text(Map.get(attrs, "next_action", e.next_action), 200)

          cond do
            stage == "contacted" and stage != e.status and entered == "Reply to enquiry" ->
              "Offer a viewing time"

            is_nil(entered) and (e.next_action != nil or follow_up != nil) ->
              "Contact customer"

            true ->
              entered
          end
        end

      updated =
        change(e, %{
          agent_id: agent_id,
          status: stage,
          reason: if(stage in @closed, do: reason),
          agreed_value: agreed_value,
          next_action: next_action,
          follow_up: follow_up,
          areas: text(Map.get(attrs, "areas", e.areas), 200),
          move_in: date(Map.get(attrs, "move_in", e.move_in)),
          budget: amount(Map.get(attrs, "budget", Money.input(e.budget)))
        })

      if updated != e do
        enquiry_task(s, updated)
        :ok = Square.Collections.sync_task(s, updated)
        track_stage(s, e, stage)
        log_enquiry_changes(s, e, updated, intent)
      end

      if note do
        request = Map.get_lazy(attrs, "note_request", &Ecto.UUID.generate/0)

        case Square.Insights.post(s, "enquiry", e.id, %{"body" => note}, request) do
          {:ok, _} -> :ok
          {:error, error} -> Repo.rollback(error)
        end
      end

      updated
    end)
  end

  defp log_enquiry_changes(s, before, after_edit, intent) do
    if before.status != after_edit.status do
      action =
        if intent == :reply,
          do: "Reply recorded manually",
          else: String.capitalize(after_edit.status)

      detail =
        history([
          after_edit.reason,
          after_edit.agreed_value && Money.format(after_edit.agreed_value)
        ])

      Activity.log(s, "enquiry", before.id, action, detail)
    end

    if after_edit.status not in @closed and
         (before.next_action != after_edit.next_action or before.follow_up != after_edit.follow_up) do
      Activity.log(
        s,
        "enquiry",
        before.id,
        "Next task updated",
        history([after_edit.next_action, after_edit.follow_up])
      )
    end

    if Enum.any?(
         [:budget, :areas, :move_in],
         &(Map.fetch!(before, &1) != Map.fetch!(after_edit, &1))
       ) do
      Activity.log(s, "enquiry", before.id, "Customer preferences updated")
    end
  end

  defp transfer_contact(s, e, agent_id) do
    c = e.contact

    others =
      Repo.exists?(
        from x in Enquiry,
          where: x.agency_id == ^s.agency_id and x.contact_id == ^c.id and x.id != ^e.id
      )

    if !others and c.agent_id == e.agent_id and Enum.all?(c.roles, &(&1 in ["buyer", "renter"])) do
      change(c, %{agent_id: agent_id})
      Activity.log(s, "contact", c.id, "Reassigned", agent_name(s, agent_id))
    end
  end

  defp track_stage(s, %{status: "new"} = e, stage) when stage != "new",
    do: Activity.log(s, "enquiry", e.id, "handled", stage)

  defp track_stage(_, _, _), do: :ok

  def viewing_update(s, id, status, feedback, follow_up) do
    transaction(s.agency_id, fn ->
      e = enquiry(s, id) || Repo.rollback(:not_found)

      Activity.log(
        s,
        "enquiry",
        e.id,
        "Viewing " <> String.replace(status, "_", " "),
        history([feedback, follow_up])
      )

      if e.status in @closed do
        e
      else
        {stage, action, due} =
          case status do
            "completed" when is_nil(follow_up) ->
              {"negotiation", "Discuss terms", nil}

            "completed" ->
              {"viewing", "Follow up after viewing", follow_up}

            status when status in ["cancelled", "no_show"] ->
              {"contacted", "Offer another viewing", follow_up || Clock.today(s)}

            st when st in ["proposed", "rescheduled"] ->
              {"viewing", "Confirm viewing", nil}

            _ ->
              {"viewing", "Attend viewing", nil}
          end

        track_stage(s, e, stage)
        updated = change(e, %{status: stage, next_action: action, follow_up: due})
        enquiry_task(s, updated, feedback)
        updated
      end
    end)
  end

  defp enquiry_task(s, e, feedback \\ nil) do
    key = "enquiry:#{e.id}"

    if e.follow_up && !e.pending_review do
      {:ok, _} =
        Tasks.put(s, %{
          key: key,
          kind: "follow_up",
          agent_id: e.agent_id,
          property_id: e.property_id,
          contact_id: e.contact_id,
          title: e.next_action,
          detail: history([e.contact.name, e.listing_title, feedback]),
          path: "/enquiries/#{e.id}",
          due_on: e.follow_up
        })
    else
      Tasks.resolve(s, key)
    end
  end

  def flag_affected(s, ids, except) do
    affected =
      Repo.all(
        from e in Enquiry,
          where:
            e.agency_id == ^s.agency_id and e.listing_id in ^ids and e.id != ^except and
              e.status not in @closed,
          preload: [:contact]
      )

    for e <- affected do
      :ok = Viewings.close_enquiry(s, e.id)
      updated = change(e, %{next_action: "Offer another property", follow_up: Clock.today(s)})
      enquiry_task(s, updated)
      Activity.log(s, "enquiry", e.id, "Listing withdrawn", "Offer another property")
    end

    :ok
  end

  def converted(s, id, tenancy_id) do
    e = enquiry(s, id) || Repo.rollback(:not_found)

    if e.status != "won" or e.transaction != "rent" or e.tenancy_id not in [nil, tenancy_id],
      do: Repo.rollback(:invalid)

    if !e.tenancy_id do
      change(e, %{tenancy_id: tenancy_id})
      change(e.contact, %{roles: Enum.uniq(["tenant" | e.contact.roles])})
      Activity.log(s, "enquiry", id, "Tenancy activated", e.listing_title)
      Activity.log(s, "contact", e.contact_id, "Tenant added", e.listing_title)
    end

    :ok
  end

  @doc "Transfer the underlying work when a manager reassigns it from Today."
  def reassign_task(s, task, agent_id) do
    if Scope.manager?(s) and Scope.agent?(s, agent_id) and Repo.in_transaction?() and
         s.agency_id == task.agency_id do
      case task do
        %{key: "shortlist:" <> id} ->
          reassign_opportunity(s, id, agent_id)

        %{key: "enquiry:" <> id} ->
          reassign_opportunity(s, id, agent_id)

        %{contact_id: id, kind: kind} when kind in ["reply", "follow_up"] ->
          case assigned_contact(s, id) do
            nil ->
              {:error, :not_found}

            c ->
              owner = change(c, %{agent_id: agent_id})
              if c.follow_up, do: owner_task(s, owner)
              Activity.log(s, "contact", id, "Assigned", agent_name(s, agent_id))
          end

        _ ->
          :ok
      end
    else
      {:error, :forbidden}
    end
  end

  defp reassign_opportunity(s, id, agent_id) do
    case update_enquiry(s, id, %{"agent_id" => agent_id}) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  @doc "Reflect a task snooze or completion on its originating record."
  def sync_task(s, task) do
    next_date = if task.status == "open", do: task.due_on
    attrs = if next_date, do: %{follow_up: next_date}, else: %{follow_up: nil, next_action: nil}

    case task.key do
      "enquiry:" <> id -> sync(s, Enquiry, id, "enquiry", attrs)
      "owner:" <> id -> sync(s, Contact, id, "contact", attrs)
      _ -> :ok
    end
  end

  defp sync(s, schema, id, type, attrs) do
    if item = Repo.get(assigned(s, schema), record_id(id)) do
      change(item, attrs)

      Activity.log(
        s,
        type,
        item.id,
        "Follow-up",
        if(attrs.follow_up, do: "Due #{attrs.follow_up}", else: "Completed")
      )
    end

    :ok
  end

  defp agent(s, raw, default) do
    id = if raw, do: record_id(raw), else: default
    if !Scope.allowed?(s, id) or !Scope.agent?(s, id), do: Repo.rollback(:forbidden)
    id
  end

  defp agent_name(s, id), do: Enum.find(Scope.agents(s), &(&1.id == id)).name
  defp change(record, updates), do: Ecto.Changeset.change(record, updates) |> Repo.update!()
  defp history(parts), do: parts |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" · ")

  defp record_id(val) do
    case Ecto.Type.cast(:integer, val) do
      {:ok, id} when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 -> id
      _ -> 0
    end
  end

  defp amount(value) when value in [nil, ""], do: nil

  defp amount(value) when is_binary(value) do
    case Money.parse(value) do
      {:ok, sen} when sen > 0 -> sen
      _ -> Repo.rollback(t("Enter a positive RM amount with up to two decimal places."))
    end
  end

  defp amount(_), do: Repo.rollback(t("Enter a valid RM amount."))
  defp date(value) when value in [nil, ""], do: nil
  defp date(%Date{} = value), do: value

  defp date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, d} -> d
      _ -> Repo.rollback(t("Enter a valid date."))
    end
  end

  defp date(_), do: Repo.rollback(t("Enter a valid date."))
  defp text(value, limit \\ 2000)

  defp text(value, limit) do
    case checked_text(value, limit) do
      {:ok, trimmed} -> trimmed
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp checked_text(nil, _), do: {:ok, nil}

  defp checked_text(value, limit) when is_binary(value) do
    trimmed = String.trim(value)

    cond do
      trimmed == "" ->
        {:ok, nil}

      String.length(trimmed) > limit ->
        {:error, t("Keep each entry within %{limit} characters.", limit: limit)}

      true ->
        {:ok, trimmed}
    end
  end

  defp checked_text(_, _), do: {:error, t("Check the submitted details.")}
end
