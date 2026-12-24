defmodule Square.Activity do
  import Ecto.Query
  import Square.I18n, only: [t: 1, t: 2, t_mark: 1, ui_text: 1, locale: 0, local_date: 2]
  alias Square.{Repo, Clock}

  # Activity labels are immutable English audit values. Resolve only known
  # system labels here. Business queries and stored history keep the original.
  @actions [
    t_mark("Added a team note"),
    t_mark("Internal update"),
    t_mark("Reply recorded manually"),
    t_mark("Next task updated"),
    t_mark("Customer preferences updated"),
    t_mark("Handled"),
    t_mark("Website enquiry"),
    t_mark("Call enquiry"),
    t_mark("Referral enquiry"),
    t_mark("Walk-in enquiry"),
    t_mark("WhatsApp enquiry"),
    t_mark("New"),
    t_mark("Contacted"),
    t_mark("Viewing"),
    t_mark("Negotiation"),
    t_mark("Won"),
    t_mark("Lost"),
    t_mark("Contact reviewed"),
    t_mark("Contact updated"),
    t_mark("Contact added"),
    t_mark("Enquiry linked"),
    t_mark("Assigned"),
    t_mark("Reassigned"),
    t_mark("Follow-up"),
    t_mark("Owner · prospect"),
    t_mark("Owner · follow up"),
    t_mark("Owner · interested"),
    t_mark("Owner · secured"),
    t_mark("Owner · declined"),
    t_mark("Interested"),
    t_mark("Declined"),
    t_mark("Listing withdrawn"),
    t_mark("Tenancy activated"),
    t_mark("Tenant added"),
    t_mark("Matching preferences updated"),
    t_mark("Shortlisted"),
    t_mark("Removed from shortlist"),
    t_mark("Replaced shortlist link"),
    t_mark("Created shortlist link"),
    t_mark("Stopped sharing shortlist"),
    t_mark("Guest favourited"),
    t_mark("Guest cleared a choice"),
    t_mark("Guest passed on a property"),
    t_mark("Guest asked a question"),
    t_mark("Guest requested a viewing"),
    t_mark("Guest requested a new time"),
    t_mark("Guest cancelled viewing request"),
    t_mark("Proposed"),
    t_mark("Confirmed"),
    t_mark("Cancelled"),
    t_mark("Rescheduled"),
    t_mark("Completed"),
    t_mark("No-show"),
    t_mark("Viewing proposed"),
    t_mark("Viewing confirmed"),
    t_mark("Viewing cancelled"),
    t_mark("Viewing rescheduled"),
    t_mark("Viewing completed"),
    t_mark("Viewing no show"),
    t_mark("Created calendar link"),
    t_mark("Revoked calendar link"),
    t_mark("published"),
    t_mark("withdrawn"),
    t_mark("archived"),
    t_mark("draft created"),
    t_mark("availability updated"),
    t_mark("description updated"),
    t_mark("updated"),
    t_mark("reassigned"),
    t_mark("Document added"),
    t_mark("Room inspected"),
    t_mark("File access changed to staff"),
    t_mark("File access changed to owner"),
    t_mark("File access changed to tenant"),
    t_mark("File access changed to both"),
    t_mark("Created owner portal link"),
    t_mark("Created tenant portal link"),
    t_mark("Revoked owner portal link"),
    t_mark("Revoked tenant portal link"),
    t_mark("Staff reported repair"),
    t_mark("Tenant reported repair"),
    t_mark("Owner approved quote"),
    t_mark("Owner declined quote"),
    t_mark("Quote ready for owner"),
    t_mark("Scheduled repair"),
    t_mark("Completed repair"),
    t_mark("Cancelled repair"),
    t_mark("Reassigned repair"),
    t_mark("Activated"),
    t_mark("Renewal interest"),
    t_mark("Renewal proposed"),
    t_mark("Proposal withdrawn"),
    t_mark("Renewed"),
    t_mark("Moved in"),
    t_mark("Keys returned"),
    t_mark("Rent billed"),
    t_mark("settled"),
    t_mark("Reopened"),
    t_mark("Changed rent reminders"),
    t_mark("Paused reminders"),
    t_mark("Resumed reminders"),
    t_mark("Escalated"),
    t_mark("Payment promised"),
    t_mark("Review complete"),
    t_mark("payment recorded"),
    t_mark("payment reversed"),
    t_mark("Saved message template"),
    t_mark("Granted WhatsApp marketing permission"),
    t_mark("Granted WhatsApp rent permission"),
    t_mark("Granted WhatsApp viewing permission"),
    t_mark("Withdrew WhatsApp marketing permission"),
    t_mark("Withdrew WhatsApp rent permission"),
    t_mark("Withdrew WhatsApp viewing permission"),
    t_mark("WhatsApp simulation · sent"),
    t_mark("WhatsApp simulation · skipped"),
    t_mark("WhatsApp simulation · cancelled"),
    t_mark("WhatsApp simulation · failed"),
    t_mark("WhatsApp simulation · scheduled"),
    t_mark("Recorded manual WhatsApp send"),
    t_mark("Recorded WhatsApp reply"),
    t_mark("Received simulated WhatsApp reply"),
    t_mark("Approved simulated WhatsApp outreach"),
    t_mark("Imported contacts"),
    t_mark("Imported draft listings"),
    t_mark("Exported CSV"),
    t_mark("Scheduled cover"),
    t_mark("Ended cover"),
    t_mark("Paused automatic checks"),
    t_mark("Resumed automatic checks"),
    t_mark("Processed scheduled work"),
    t_mark("Automatic check"),
    t_mark("Advanced demo clock"),
    t_mark("Updated public website"),
    t_mark("Removed public profile"),
    t_mark("Published agent profile"),
    t_mark("Started a 14-day trial"),
    t_mark("Started subscription tracking"),
    t_mark("Stopped subscription tracking"),
    t_mark("Created subscription invoice"),
    t_mark("Recorded subscription payment"),
    t_mark("Reopened subscription invoice"),
    t_mark("Invited agent"),
    t_mark("Invited manager"),
    t_mark("Changed sign-in address and issued a setup code"),
    t_mark("Edited team profile"),
    t_mark("Changed role from manager to agent"),
    t_mark("Changed role from agent to manager"),
    t_mark("Cancelled invitation"),
    t_mark("Restored demo access"),
    t_mark("Reinvited"),
    t_mark("Issued new setup code"),
    t_mark("Reissued first manager invitation"),
    t_mark("Created first manager")
  ]

  def record_label("agency"), do: t("Agency")
  def record_label("booking"), do: t("Booking")
  def record_label("campaign"), do: t("Campaign")
  def record_label("charge"), do: t("Charge")
  def record_label("commission"), do: t("Commission")
  def record_label("contact"), do: t("Contact")
  def record_label("cover"), do: t("Leave cover")
  def record_label("enquiry"), do: t("Enquiry")
  def record_label("listing"), do: t("Listing")
  def record_label("message"), do: t("WhatsApp message")
  def record_label("property"), do: t("Property")
  def record_label("repair"), do: t("Repair")
  def record_label("staff"), do: t("Staff")
  def record_label("subscription"), do: t("Subscription")
  def record_label("task"), do: t("Task")
  def record_label("template"), do: t("Template")
  def record_label("tenancy"), do: t("Tenancy")
  def record_label(other), do: other

  def display_action(%{action: label}), do: display_action(label)
  def display_action(label) when label in @actions, do: ui_text(label)
  def display_action("Set password"), do: t("Password set")
  def display_action("handled"), do: t("Handled")
  def display_action("Assigned to " <> name), do: t("Assigned to %{name}", name: name)

  def display_action("Disabled and transferred work to " <> name),
    do: t("Disabled and transferred work to %{name}", name: name)

  def display_action("duplicated from listing #" <> id),
    do: t("Duplicated from listing #%{id}", id: id)

  def display_action("Snoozed until " <> date), do: t("Snoozed until %{date}", date: day(date))

  def display_action("Deposit settled · " <> text),
    do:
      t("Deposit settled · %{amount} returned",
        amount: String.replace_suffix(text, " returned", "")
      )

  def display_action("Approved " <> text),
    do: t("Approved %{amount} commission", amount: String.replace_suffix(text, " commission", ""))

  def display_action("Voided " <> text),
    do: t("Voided %{amount} commission", amount: String.replace_suffix(text, " commission", ""))

  def display_action("Recorded " <> text = action) do
    case String.split(text, " for ", parts: 2) do
      [amount, person] -> t("Recorded %{amount} for %{person}", amount: amount, person: person)
      _ -> action
    end
  end

  def display_action("Reversed " <> text = action) do
    case String.split(text, " · ", parts: 2) do
      [amount, ref] -> t("Reversed %{amount} · %{reference}", amount: amount, reference: ref)
      _ -> action
    end
  end

  def display_action(label), do: label

  @doc "Display only the system-generated portions of a known activity detail."
  def display_detail(%{record_type: "booking", action: "Reassigned", detail: "Agent " <> id}),
    do: t("Agent %{id}", id: id)

  def display_detail(%{record_type: "enquiry", action: "Reassigned", detail: text}) do
    case String.split(text, " to ") do
      [from, recipient] -> t("%{from} to %{recipient}", from: from, recipient: recipient)
      _ -> text
    end
  end

  def display_detail(%{record_type: "task", task_kind: kind, detail: title}),
    do: Square.Tasks.display_title(%{kind: kind, title: title})

  def display_detail(%{record_type: "task", detail: title}), do: title

  def display_detail(%{action: action, detail: value}) when is_binary(value) do
    if locale() == "en", do: value, else: detail(action, value)
  end

  def display_detail(%{detail: value}), do: value

  defp detail("Cancelled", "Enquiry closed or listing withdrawn"),
    do: t("Enquiry closed or listing withdrawn")

  defp detail("withdrawn", "Tenancy activated"), do: t("Tenancy activated")
  defp detail("withdrawn", "Sale agreed"), do: t("Sale agreed")
  defp detail("Listing withdrawn", "Offer another property"), do: t("Offer another property")
  defp detail("Reopened", "Payment reversal"), do: t("Payment reversal")
  defp detail("Follow-up", "Completed"), do: t("Completed")
  defp detail("Follow-up", "Due " <> date), do: t("Follow up by %{date}", date: day(date))

  defp detail("Payment promised", "Review after " <> date),
    do: t("Review after %{date}", date: day(date))

  defp detail("Started a 14-day trial", "Through " <> date),
    do: t("Through %{date}", date: day(date))

  defp detail("Renewal interest", state), do: display_action(state)
  defp detail("handled", stage), do: display_action(String.capitalize(stage))

  defp detail("Recorded manual WhatsApp send", "Outbox entry #" <> id),
    do: t("Outbox entry #%{id}", id: id)

  defp detail("Removed from shortlist", "Listing #" <> id), do: t("Listing #%{id}", id: id)
  defp detail("Activated", "Converted enquiry #" <> id), do: t("Converted enquiry #%{id}", id: id)
  defp detail("Activated", "Renewal of term #" <> id), do: t("Renewal of term #%{id}", id: id)

  defp detail("Renewed", "Deposit carried to term #" <> id),
    do: t("Deposit carried to term #%{id}", id: id)

  defp detail("settled", text),
    do: t("%{amount} paid in full", amount: String.replace_suffix(text, " paid in full", ""))

  defp detail(action, "Access for 7 days")
       when action in ["Created owner portal link", "Created tenant portal link"],
       do: t("Access for 7 days")

  defp detail(action, date) when action in ["Scheduled repair", "Moved in", "Keys returned"],
    do: day(date)

  defp detail("Deposit settled · " <> _, date), do: day(date)

  defp detail(action, roles) when action in ["Contact added", "Contact updated"] do
    roles
    |> String.split(", ")
    |> Enum.map_join(", ", fn
      "owner" -> t("Owner")
      "tenant" -> t("Tenant")
      "buyer" -> t("Buyer")
      "renter" -> t("Prospective renter")
      role -> role
    end)
  end

  defp detail("WhatsApp simulation · " <> _, text) do
    case String.split(text, " · ", parts: 2) do
      [purpose, reason] when purpose in ["Rent", "Marketing", "Viewing"] ->
        label = if purpose == "Marketing", do: t("Marketing"), else: ui_text(purpose)
        label <> " · " <> Square.Communications.display_reason(reason)

      _ ->
        text
    end
  end

  defp detail(action, value) when action in ["Imported contacts", "Imported draft listings"],
    do: t("%{total} added", total: String.replace_suffix(value, " added", ""))

  defp detail("Approved simulated WhatsApp outreach", text) do
    case Regex.run(~r/^(\d+) eligible · (\d+) excluded$/, text) do
      [_, eligible, excluded] ->
        t("%{eligible} eligible · %{excluded} excluded", eligible: eligible, excluded: excluded)

      _ ->
        text
    end
  end

  defp detail("Started subscription tracking", text) do
    case String.split(text, " monthly from ", parts: 2) do
      [amount, date] -> t("%{amount} monthly from %{date}", amount: amount, date: day(date))
      _ -> text
    end
  end

  defp detail(action, text) when action in ["Renewal proposed", "Proposal withdrawn"] do
    case Regex.run(~r/^(\S+) to (\S+) · (.+) per month$/, text) do
      [_, first, last, amount] ->
        t("%{first} to %{last} · %{amount} per month",
          first: day(first),
          last: day(last),
          amount: amount
        )

      _ ->
        text
    end
  end

  defp detail("Rent billed", text) do
    case String.split(text, " due ", parts: 2) do
      [amount, date] -> t("%{amount} due %{date}", amount: amount, date: day(date))
      _ -> text
    end
  end

  defp detail("Escalated", text),
    do: Square.Tasks.display_detail(%{kind: "collection", detail: text})

  defp detail("Changed rent reminders", text) do
    case Regex.run(
           ~r/^(\d+) days before, due date, (\d+) days late, repeat every (\d+) days, escalate at (\d+)$/,
           text
         ) do
      [_, lead, late, interval, escalate] ->
        t(
          "%{lead} days before, due date, %{late} days late, repeat every %{interval} days, escalate at %{escalate}",
          lead: lead,
          late: late,
          interval: interval,
          escalate: escalate
        )

      _ ->
        text
    end
  end

  defp detail(action, text) when action in ["Automatic check", "Processed scheduled work"],
    do: Square.Operations.display_result(text)

  defp detail("Exported CSV", "contacts"), do: t("Contacts")
  defp detail("Exported CSV", "listings"), do: t("Listings")
  defp detail("Exported CSV", "enquiries"), do: t("Enquiries")

  defp detail("Contact reviewed", "Kept " <> text),
    do:
      t("Kept %{name} as a separate person",
        name: String.replace_suffix(text, " as a separate person", "")
      )

  defp detail("Contact reviewed", "Matched " <> text = value) do
    case String.split(text, " with ") do
      [new, existing] -> t("Matched %{new} with %{existing}", new: new, existing: existing)
      _ -> value
    end
  end

  defp detail("Matching preferences updated", text) do
    case String.split(text, " · ", parts: 3) do
      [deal, space | rest] when deal in ["rent", "sale"] and space in ["room", "whole", "any"] ->
        basis = if deal == "rent", do: t("For rent"), else: t("For sale")

        type =
          case space do
            "whole" -> t("Whole property")
            "room" -> t("Room")
            "any" -> t("Any space")
          end

        Enum.join([basis, type | rest], " · ")

      _ ->
        text
    end
  end

  defp detail("Scheduled cover", text) do
    case Regex.run(~r/^(.+) covers (.+) · (\d{1,2} [A-Z][a-z]{2} \d{4} to .+)$/, text) do
      [_, cover, agent, dates] ->
        t("%{cover} covers %{agent}", cover: cover, agent: agent) <>
          " · " <> detail("Ended cover", dates)

      _ ->
        text
    end
  end

  defp detail("Ended cover", text) do
    case String.split(text, " to ") do
      [first, last] -> t("%{first} to %{last}", first: audit_date(first), last: audit_date(last))
      _ -> text
    end
  end

  defp detail(action, text)
       when action in [
              "Guest requested a viewing",
              "Guest cancelled viewing request",
              "Guest requested a new time",
              "Proposed",
              "Confirmed",
              "Completed",
              "No-show",
              "Cancelled",
              "Rescheduled"
            ],
       do: audit_date(text)

  defp detail(action, text)
       when action in ["New", "Contacted", "Viewing", "Negotiation", "Next task updated"] do
    # Only the final action and optional date are system fields.
    parts = String.split(text, " · ")

    case Date.from_iso8601(List.last(parts)) do
      {:ok, date} ->
        parts
        |> List.update_at(-2, &Square.CRM.display_action/1)
        |> List.replace_at(-1, local_date(date, "%-d %b %Y"))
        |> Enum.join(" · ")

      _ ->
        parts |> List.update_at(-1, &Square.CRM.display_action/1) |> Enum.join(" · ")
    end
  end

  defp detail(_, value), do: value

  # An immutable appointment timestamp can have an arbitrary meeting point
  # appended. Only convert the timestamp at the front of the entry.
  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)
  defp audit_date(text) do
    with [_, d, month, year, rest] <-
           Regex.run(~r/^(\d{1,2}) ([A-Z][a-z]{2}) (\d{4})(.*)$/s, text),
         index when not is_nil(index) <- Enum.find_index(@months, &(&1 == month)),
         {:ok, date} <- Date.new(String.to_integer(year), index + 1, String.to_integer(d)) do
      local_date(date, "%-d %b %Y") <> rest
    else
      _ -> text
    end
  end

  defp day(date) do
    case Date.from_iso8601(date) do
      {:ok, parsed} -> if locale() == "en", do: date, else: local_date(parsed, "%-d %b %Y")
      _ -> date
    end
  end

  def log(s, type, id, action, detail \\ "") do
    Repo.insert_all("activities", [
      %{
        agency_id: s.agency_id,
        actor_id: s.actor_id,
        record_type: to_string(type),
        record_id: id,
        action: to_string(action),
        detail: detail,
        at: Clock.now(s)
      }
    ])

    :ok
  end

  def list(s, type, id) do
    Repo.all(
      from a in "activities",
        where: a.agency_id == ^s.agency_id and a.record_type == ^type and a.record_id == ^id,
        order_by: [desc: a.id],
        select: %{
          id: a.id,
          actor_id: a.actor_id,
          record_type: a.record_type,
          action: a.action,
          detail: a.detail,
          at: type(a.at, :utc_datetime)
        }
    )
    |> include_team_notes(s, type, id)
  end

  # Audit rows contain only a reference. Resolve it through the thread's
  # current access rules, never in the agency-wide activity feed.
  defp include_team_notes(events, s, "enquiry", id) do
    if Enum.any?(events, &(&1.action == "Added a team note")) do
      notes =
        case Square.Insights.thread(s, "enquiry", id) do
          nil -> %{}
          thread -> Map.new(thread.notes, &{"##{&1.id}", &1.body})
        end

      Enum.map(events, fn
        %{action: "Added a team note"} = event ->
          %{event | detail: Map.get(notes, event.detail, "")}

        event ->
          event
      end)
    else
      events
    end
  end

  defp include_team_notes(events, _, _, _), do: events

  def notify(s) do
    Phoenix.PubSub.broadcast_from(Square.PubSub, self(), "agency:#{s.agency_id}", :changed)
  end

  def history(s) do
    if Square.Scope.manager?(s) do
      Repo.all(
        from a in "activities",
          left_join: task in Square.WorkItem,
          on:
            a.record_type == "task" and task.id == a.record_id and task.agency_id == a.agency_id,
          where: a.agency_id == ^s.agency_id,
          order_by: [desc: a.id],
          select: %{
            id: a.id,
            task_kind: task.kind,
            actor_id: a.actor_id,
            record_type: a.record_type,
            record_id: a.record_id,
            action: a.action,
            detail: a.detail,
            at: type(a.at, :utc_datetime)
          }
      )
    else
      []
    end
  end

  def summary(s) do
    ids =
      Repo.all(
        from a in "activities",
          where:
            a.agency_id == ^s.agency_id and a.action == "handled" and a.record_type == "enquiry",
          select: a.record_id
      )
      |> MapSet.new()

    handled =
      for e <- Square.CRM.enquiries(s),
          MapSet.member?(ids, e.id),
          do: %{title: e.contact.name, detail: e.listing_title, path: "/enquiries/#{e.id}"}

    tasks =
      for t <- Square.Tasks.open(s),
          do: %{
            title: Square.Tasks.display_title(t),
            detail: Square.Tasks.display_detail(t),
            path: t.path
          }

    %{
      handled: handled,
      tasks: tasks,
      reminders: Square.Communications.stat_items(s, :reminders),
      prevented: Square.Communications.stat_items(s, :prevented)
    }
  end
end
