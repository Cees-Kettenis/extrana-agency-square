defmodule SquareWeb.PassportComponents do
  use SquareWeb, :html
  alias Square.{Clock, Passport}

  attr :token, :string, required: true
  attr :refresh, :integer, default: 0

  def portal(assigns) do
    groups =
      assigns.token
      |> Passport.shared()
      |> Enum.chunk_by(&{&1.property, &1.tenancy_id})
      |> Enum.map(fn [first | _] = files ->
        %{
          property: first.property,
          space: Square.Inventory.space_name(%{space_type: first.space_type, name: first.space}),
          start: first.term_start,
          documents: Enum.filter(files, &(&1.kind == "document")),
          rooms: Passport.rooms(files)
        }
      end)

    assigns = assign(assigns, groups: groups)

    ~H"""
    <section :if={@groups != []} id="portal-passport" class="panel stack">
      <h2>{t("Shared files")}</h2>
      <div :for={group <- @groups} class="stack">
        <h3>
          {group.property}<span :if={group.start}> · {group.space} · {t("From %{date}",
            date: date(group.start)
          )}</span>
        </h3>
        <.document :for={file <- group.documents} file={file} token={@token} />
        <.room :for={room <- group.rooms} room={room} token={@token} />
      </div>
    </section>
    """
  end

  attr :room, :map, required: true
  attr :token, :string, default: nil

  def room(assigns) do
    ~H"""
    <div class="stack">
      <strong>{@room.label}</strong>
      <div class="pass-comparison">
        <div
          :for={{stage, photos} <- [{"arrival", @room.arrival}, {"departure", @room.departure}]}
          class="stack"
        >
          <span class="muted">{if stage == "arrival", do: t("Move-in"), else: t("Move-out")}</span>
          <span :if={photos == [] && @token} class="muted">{t("No photo")}</span>
          <button
            :if={photos == [] && !@token}
            type="button"
            id={"compare-#{@room.id}"}
            phx-click={
              JS.push("compare",
                value: %{
                  term: @room.term,
                  label: @room.label,
                  stage: stage
                }
              )
              |> JS.focus(to: "#file_condition")
            }
          >
            {if stage == "arrival", do: t("Add move-in photo"), else: t("Add move-out photo")}
          </button>
          <figure :for={photo <- photos} class="stack">
            <a href={file_url(photo, @token)} target="_blank" rel="noopener noreferrer">
              <img
                src={file_url(photo, @token)}
                alt={
                  if stage == "arrival",
                    do: t("%{room} at move-in", room: @room.label),
                    else: t("%{room} at move-out", room: @room.label)
                }
                loading="lazy"
              />
            </a>
            <figcaption>
              {photo.condition}<small>{date(Clock.local(photo.logged_at))}</small>
            </figcaption>
            <.access :if={is_nil(@token)} file={photo} />
          </figure>
        </div>
      </div>
    </div>
    """
  end

  attr :file, :map, required: true
  attr :token, :string, default: nil

  def document(assigns) do
    ~H"""
    <div class="page-head">
      <a class="pass-doc" href={file_url(@file, @token)} download>
        <.icon name="hero-arrow-down-tray" class="pass-icon" />
        {@file.label} · {date(Clock.local(@file.logged_at))}
      </a>
      <.access :if={is_nil(@token)} file={@file} />
    </div>
    """
  end

  defp access(assigns) do
    options =
      [{t("Staff only"), "staff"}, {t("Owner"), "owner"}] ++
        if(assigns.file.tenancy_id,
          do: [{t("Tenants"), "tenant"}, {t("Owner and tenants"), "both"}],
          else: []
        )

    assigns =
      assign(assigns,
        options: options,
        current:
          Enum.find_value(options, fn {label, value} ->
            if value == assigns.file.audience, do: label
          end),
        form:
          to_form(%{"audience" => assigns.file.audience},
            as: :access,
            id: "access-#{assigns.file.id}"
          )
      )

    ~H"""
    <details class="pass-access" id={"sharing-#{@file.id}"}>
      <summary>{@current} · {t("Change access")}</summary>
      <.form
        for={@form}
        id={"access-#{@file.id}"}
        class="stack"
        phx-submit="share"
        phx-value-id={@file.id}
      >
        <.input field={@form[:audience]} type="select" label={t("Portal access")} options={@options} />
        <button phx-disable-with={t("Saving…")}>{t("Save access")}</button>
      </.form>
    </details>
    """
  end

  defp file_url(file, nil), do: "/passport-files/#{file.id}"
  defp file_url(file, token), do: file_url(file, nil) <> "?" <> URI.encode_query(%{token: token})
  defp date(day), do: local_date(day, "%-d %b %Y")
end
