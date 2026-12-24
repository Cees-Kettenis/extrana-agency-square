defmodule SquareWeb.CRMComponents do
  use SquareWeb, :html
  alias Square.{Clock, Money, Scope}

  def agents(s), do: Enum.map(Scope.agents(s), &{&1.name, &1.id})
  def agent(agents, id), do: agents |> List.keyfind(id, 1, {t("Unassigned"), nil}) |> elem(0)
  def label("secured"), do: t("Listing secured")
  def label("renter"), do: t("Prospective renter")
  def label("no_show"), do: t("No-show")
  def label("all"), do: t("All")
  def label("owner"), do: t("Owner")
  def label("tenant"), do: t("Tenant")
  def label("buyer"), do: t("Buyer")

  def label(stage) when stage in ~w(new contacted viewing negotiation won lost),
    do: Square.CRM.display_stage(stage)

  def label("prospect"), do: t("Prospect")
  def label("follow_up"), do: t("Follow up")
  def label("interested"), do: t("Interested")
  def label("declined"), do: t("Declined")
  def label("proposed"), do: t("Proposed")
  def label("confirmed"), do: t("Confirmed")
  def label("rescheduled"), do: t("Rescheduled")
  def label("cancelled"), do: t("Cancelled")
  def label("completed"), do: t("Completed")
  def label("open"), do: t("Open")
  def label("done"), do: t("Done")
  def label("scheduled"), do: t("Scheduled")
  def label("simulated_sent"), do: t("Simulated sent")
  def label("sent"), do: t("Sent")
  def label("skipped"), do: t("Skipped")
  def label("failed"), do: t("Failed")
  def label(stage), do: String.capitalize(String.replace(stage, "_", " "))
  def source("Website"), do: t("Website")
  def source("Call"), do: t("Call")
  def source("Referral"), do: t("Referral")
  def source("Walk-in"), do: t("Walk-in")
  def source(value), do: value
  def options(values), do: Enum.map(values, &{label(&1), &1})
  def day(nil), do: t("Flexible")
  def day(d), do: local_date(d, "%d %b %Y")
  def time(dt), do: local_date(Clock.local(dt), "%d %b %Y, %H:%M")

  def message(:unavailable),
    do: t("This property is no longer available. Choose another listing.")

  def message(:not_found), do: t("This record is no longer available.")
  def message(:forbidden), do: t("You do not have access to this record.")
  def message(error) when is_binary(error), do: error
  def message(_), do: t("Check your changes and try again.")

  attr :contact, :map, required: true

  def contact_links(assigns) do
    ~H"""
    <div class="row contact-links">
      <a :if={@contact.phone} href={"tel:" <> String.replace(@contact.phone, ~r/[^+0-9]/, "")}>
        {@contact.phone}
      </a>
      <a
        :if={@contact.email}
        href={"mailto:" <> URI.encode(@contact.email, &(URI.char_unreserved?(&1) or &1 == ?@))}
      >
        {@contact.email}
      </a>
    </div>
    """
  end

  attr :message, :string, required: true

  def customer_request(assigns) do
    ~H"""
    <figure id="customer-message">
      <figcaption>{t("Customer request")}</figcaption>
      <blockquote>{@message}</blockquote>
    </figure>
    """
  end

  def not_available(assigns) do
    ~H"""
    <section class="panel empty" id="crm-unavailable">
      <h1>{t("Record unavailable")}</h1>
      <p>{t("It may have been reassigned or removed.")}</p>
      <.link navigate="/today">{t("Return to Today")}</.link>
    </section>
    """
  end

  attr :form, :any, required: true

  def preferences(assigns) do
    ~H"""
    <div class="crm-fields">
      <.input field={@form[:budget]} type="number" label={t("Budget (RM)")} min="0.01" step="0.01" />
      <.input field={@form[:move_in]} type="date" label={t("Desired move-in")} />
      <.input field={@form[:areas]} label={t("Preferred areas")} maxlength="200" />
    </div>
    """
  end

  defp history_action(%{listing_title: title, action: action}),
    do: Square.Activity.display_action(action) <> " · " <> title

  defp history_action(event), do: Square.Activity.display_action(event.action)

  attr :items, :list, required: true
  attr :names, :map, required: true

  def history(assigns) do
    ~H"""
    <section class="panel">
      <h2>{t("History")}</h2>
      <p :if={@items == []} class="muted">{t("No activity recorded.")}</p>
      <ol id="crm-history" class="crm-history">
        <li :for={event <- @items}>
          <strong>{history_action(event)}</strong>
          <p :if={event.detail != ""}>{Square.Activity.display_detail(event)}</p>
          <small>{@names[event.actor_id]} · {time(event.at)}</small>
        </li>
      </ol>
    </section>
    """
  end

  attr :bookings, :list, required: true

  def bookings(assigns) do
    ~H"""
    <section :if={@bookings != []} class="panel">
      <h2>{t("Viewings")}</h2>
      <div :for={booking <- @bookings} class="crm-entry">
        <.link navigate={"/calendar/#{booking.id}"}>{time(booking.starts_at)}</.link>
        <span class="badge">{label(booking.status)}</span>
        <p :if={booking.feedback}>{booking.feedback}</p>
      </div>
    </section>
    """
  end

  attr :e, :map, required: true

  def needs(assigns) do
    ~H"""
    <dl class="crm-facts">
      <div>
        <dt>{t("Budget")}</dt><dd>
          {if @e.budget, do: Money.format(@e.budget), else: t("Flexible")}
        </dd>
      </div>
      <div>
        <dt>{t("Preferred areas")}</dt><dd>{@e.areas || t("Flexible")}</dd>
      </div>
      <div>
        <dt>{t("Move-in date")}</dt><dd>{day(@e.move_in)}</dd>
      </div>
    </dl>
    """
  end
end
