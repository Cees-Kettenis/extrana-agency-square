defmodule SquareWeb.MaintenanceComponents do
  use SquareWeb, :html
  alias Square.{Clock, Money}

  attr :token, :string, required: true
  attr :refresh, :integer, default: 0

  def portal(assigns) do
    ~H"""
    <.live_component
      module={SquareWeb.MaintenancePortal}
      id="maintenance-portal"
      token={@token}
      refresh={@refresh}
    />
    """
  end

  def date(day), do: local_date(day, "%-d %b %Y")
  def timestamp(dt), do: local_date(Clock.local(dt), "%-d %b %Y · %H:%M")

  def label("quoted"), do: t("Awaiting approval")
  def label("declined"), do: t("Quote declined")
  def label("new"), do: t("Reported")
  def label("approved"), do: t("Approved")
  def label("scheduled"), do: t("Scheduled")
  def label("completed"), do: t("Completed")
  def label("cancelled"), do: t("Cancelled")
  def label(status), do: String.capitalize(status)

  attr :upload, :any, required: true
  attr :target, :any, default: nil
  attr :label, :string, required: true

  def photo_input(assigns) do
    ~H"""
    <div class="repair-input">
      <label for={@upload.ref}>{@label} <small class="muted">{t("Optional · Up to 8 MB")}</small></label>
      <.live_file_input upload={@upload} />
      <p :if={upload_errors(@upload) != []} role="alert" class="error">{t("Choose one photo.")}</p>
      <div :for={entry <- @upload.entries} class="row">
        <.live_img_preview :if={entry.valid?} entry={entry} alt={t("Selected photo")} />
        <span :if={!entry.valid?} role="alert" class="error">{t(
          "Choose a JPEG, PNG or WebP up to 8 MB."
        )}</span>
        <button type="button" phx-click="remove-photo" phx-target={@target} phx-value-ref={entry.ref}>{t(
          "Remove"
        )}</button>
      </div>
    </div>
    """
  end

  attr :r, :map, required: true
  attr :token, :string, default: nil
  attr :role, :string, default: "staff"

  def details(assigns) do
    ~H"""
    <div class="repair-details">
      <p class="repair-issue">{@r.issue}</p>
      <small class="muted">{t("Reported %{date}", date: timestamp(@r.reported_at))}</small>
      <div :if={@role != "tenant" && @r.quote} class="repair-quote">
        <div class="page-head">
          <strong>{@r.contractor}</strong>
          <span>{t("Quote · %{amount}", amount: Money.format(@r.quote))}</span>
        </div>
        <p>{@r.work}</p>
        <p :if={@r.owner_note not in [nil, ""]}>
          <strong>{t("Owner’s note")}</strong> · {@r.owner_note}
        </p>
      </div>
      <p :if={@r.status == "scheduled"}>
        <strong>{t("Repair booked for %{date}", date: date(@r.scheduled_on))}</strong>
      </p>
      <p :if={@r.status == "completed"}>
        {t("Work finished on %{date}", date: date(@r.completed_on))}
      </p>
      <p :if={@role != "tenant" && @r.status == "completed"}>
        {t("Invoice %{ref}", ref: @r.invoice_ref)} ·
        <strong>{Money.format(@r.invoice_amount)}</strong>
      </p>
      <p :if={@role != "tenant" && @r.status == "cancelled"}>{@r.cancel_reason}</p>
      <div :if={@r.photos != []} class="row">
        <a
          :for={
            {kind, title} <- [
              {"issue", t("Before")},
              {"completion", t("After")},
              {"invoice", t("Invoice")}
            ]
          }
          :if={kind in @r.photos}
          class="repair-photo"
          href={file_path(@r, kind, @token)}
          target="_blank"
          rel="noreferrer noopener"
        >
          <img
            src={file_path(@r, kind, @token)}
            alt={title}
            loading="lazy"
            referrerpolicy="no-referrer"
          />
          <small>{title}</small>
        </a>
      </div>
    </div>
    """
  end

  defp file_path(r, kind, nil), do: "/repair-files/#{r.id}/#{kind}"

  defp file_path(r, kind, token),
    do: file_path(r, kind, nil) <> "?" <> URI.encode_query(%{"token" => token})
end
