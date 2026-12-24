defmodule Square.Tasks do
  @moduledoc "Context-owned actions share an agency-local key. Only a reviewed charge may close collection work."
  import Ecto.Query
  import Square.I18n, only: [t: 1, t: 2, ui_text: 1, local_date: 2]
  alias Square.{Repo, Scope, WorkItem, Activity, Clock}

  def put(s, attrs) do
    if Scope.agent?(s, attrs.agent_id) do
      task = struct!(WorkItem, attrs) |> Map.merge(%{agency_id: s.agency_id, status: "open"})

      Repo.insert(task,
        conflict_target: [:agency_id, :key],
        on_conflict: {:replace_all_except, [:id, :agency_id, :key]},
        returning: true
      )
    else
      {:error, :forbidden}
    end
  end

  def update_detail(s, key, detail) do
    Repo.update_all(
      from(t in WorkItem,
        where: t.agency_id == ^s.agency_id and t.key == ^key and t.status == "open"
      ),
      set: [detail: detail]
    )

    :ok
  end

  def resolve(s, key) do
    Repo.update_all(
      from(t in WorkItem,
        where: t.agency_id == ^s.agency_id and t.key == ^key and t.status == "open"
      ),
      set: [status: "done"]
    )

    :ok
  end

  defp scoped(s) do
    query = from t in WorkItem, where: t.agency_id == ^s.agency_id
    if Scope.manager?(s), do: query, else: where(query, [t], t.agent_id == ^s.actor_id)
  end

  def lookup(s, key), do: Repo.get_by(scoped(s), key: key)

  def for_contact(s, id),
    do: Repo.all(from t in scoped(s), where: t.contact_id == ^id, order_by: [desc: t.id])

  def open(s),
    do: Repo.all(from t in scoped(s), where: t.status == "open", order_by: [t.due_on, t.id])

  # The English system labels stored with older tasks are rendered at read time.
  # The name, property, issue and free-text follow-up are never catalogue keys.
  def display_title(%{kind: "reply", title: "Reply to " <> name}),
    do: t("Reply to %{name}", name: name)

  def display_title(%{kind: "collection", title: "Review rent · " <> home}),
    do: t("Review rent · %{home}", home: home)

  def display_title(%{kind: "shortlist", title: "Review " <> name}) do
    t("Review %{name}’s shortlist", name: String.replace_suffix(name, "’s shortlist", ""))
  end

  def display_title(%{kind: "repair", title: title}) do
    parts = String.split(title, " · ")
    List.update_at(parts, -1, &ui_text/1) |> Enum.join(" · ")
  end

  def display_title(%{kind: "follow_up", title: title})
      when title in [
             "Contact owner",
             "Reply to enquiry",
             "Offer another property",
             "Discuss terms",
             "Follow up after viewing",
             "Offer another viewing",
             "Confirm viewing",
             "Attend viewing"
           ],
      do: ui_text(title)

  def display_title(%{title: title}), do: title

  def display_detail(%{kind: "shortlist", detail: detail}) do
    String.split(detail, " · ", parts: 2)
    |> List.update_at(0, &Square.Activity.display_action/1)
    |> Enum.join(" · ")
  end

  def display_detail(%{kind: "collection", detail: text}) do
    case Regex.run(~r/^(.+) · (RM[0-9., ]+) due (\d{4}-\d{2}-\d{2}) · (.*)$/, text) do
      [_, tenant, amount, date, next] ->
        action =
          case next do
            "Check promise for " <> day -> t("Check promise for %{date}", date: day_label(day))
            "Call to agree a payment date" -> t("Call to agree a payment date")
            _ -> next
          end

        t("%{tenant} · %{amount} due %{date} · %{action}",
          tenant: tenant,
          amount: amount,
          date: day_label(date),
          action: action
        )

      _ ->
        text
    end
  end

  def display_detail(%{detail: detail}), do: detail

  defp day_label(date) do
    with {:ok, d} <- Date.from_iso8601(date),
         false <- Square.I18n.locale() == "en" do
      local_date(d, "%-d %b %Y")
    else
      _ -> date
    end
  end

  def today(s, f) do
    for task <- open(s),
        is_nil(f.agent_id) or task.agent_id == f.agent_id,
        is_nil(f.property_id) or task.property_id == f.property_id,
        Date.compare(task.due_on, f.date) != :gt do
      collection = task.kind == "collection"

      %{
        kind: if(collection, do: :collection, else: :follow_up),
        id: task.id,
        agent_id: task.agent_id,
        property_id: task.property_id,
        title: display_title(task),
        detail: display_detail(task),
        due: task.due_on,
        path: task.path,
        action: if(collection, do: t("Review"), else: t("Open")),
        amount: nil,
        task: task
      }
    end
  end

  def change(s, id, action) do
    result =
      Repo.transact(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock($1)", [s.agency_id])

        case Repo.one(
               from t in scoped(s), where: t.id == ^id and t.status == "open", lock: "FOR UPDATE"
             ) do
          nil ->
            {:error, :not_found}

          task ->
            with {:ok, attrs, label} <- changes(s, task, action),
                 {:ok, updated} <- Repo.update(Ecto.Changeset.change(task, attrs)) do
              if action in [:complete, :snooze], do: Square.CRM.sync_task(s, updated)
              Activity.log(s, "task", id, label, task.title)
              {:ok, updated}
            end
        end
      end)

    if match?({:ok, _}, result) and not Repo.in_transaction?(), do: Activity.notify(s)
    result
  end

  defp changes(_, %{kind: "collection"}, :complete), do: {:error, :review_required}
  defp changes(_, _, :complete), do: {:ok, %{status: "done"}, "Completed"}

  defp changes(s, t, :snooze) do
    base = Enum.max([Clock.today(s), t.due_on], Date)
    {:ok, %{due_on: Date.add(base, 1)}, "Snoozed until #{Date.add(base, 1)}"}
  end

  defp changes(s, task, {:assign, id}) do
    if Scope.manager?(s) && Scope.agent?(s, id) do
      transfer =
        case task.kind do
          "collection" -> :ok
          "repair" -> Square.Maintenance.reassign_task(s, task, id)
          _ -> Square.CRM.reassign_task(s, task, id)
        end

      with :ok <- transfer,
           do: {:ok, %{agent_id: id}, "Assigned to #{Scope.fetch(s.agency_id, id).name}"}
    else
      {:error, :forbidden}
    end
  end
end
