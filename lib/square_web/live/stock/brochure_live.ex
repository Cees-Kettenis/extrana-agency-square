defmodule SquareWeb.BrochureLive do
  use SquareWeb, :live_view
  alias Square.{Brand, Clock, Inventory, Money}
  import SquareWeb.HomeComponents, only: [unit: 1, availability: 1]

  def mount(%{"id" => id}, _, socket) do
    agency = Application.fetch_env!(:square, :public_agency_id)
    if connected?(socket), do: Phoenix.PubSub.subscribe(Square.PubSub, "agency:#{agency}")
    {:ok, socket |> assign(agency: agency, id: id, qr: nil) |> refresh()}
  end

  def handle_info(:changed, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    %{agency: agency, id: id} = socket.assigns

    case Inventory.public_listing(agency, id) do
      nil ->
        assign(socket, home: nil, page_title: t("Listing unavailable"))

      listing ->
        url = SquareWeb.Endpoint.url() <> "/homes/#{listing.id}"

        assign(socket,
          page_title: listing.title,
          home: Inventory.public_fields(listing),
          descriptions:
            Enum.reject(
              [
                {"English", "en", listing.description},
                {"Bahasa Melayu", "ms", listing.description_ms},
                {"中文", "zh", listing.description_zh}
              ],
              fn {_, _, copy} -> copy in [nil, ""] end
            )
            |> Enum.sort_by(fn {_, language, _} -> language != locale() end),
          today: Clock.today(%{agency_id: agency}),
          agent: Brand.agent(agency, listing.agent_id),
          brand: Brand.public(agency),
          url: url,
          qr: socket.assigns.qr || qr_code(url)
        )
    end
  end

  defp qr_code(url) do
    with command when is_binary(command) <- System.find_executable("qrencode"),
         {<<137, "PNG", _::binary>> = png, 0} <-
           System.cmd(command, ["-o", "-", "-s", "8", "-t", "PNG", "-l", "M", url],
             stderr_to_stdout: true
           ) do
      "data:image/png;base64," <> Base.encode64(png)
    else
      _ -> nil
    end
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div :if={!@home} class="empty" id="unavailable-brochure">
        <SquareWeb.Language.picker />
        <h1>{t("This listing is no longer available.")}</h1>
        <a href="/">{t("Browse other properties")}</a>
      </div>
      <div :if={@home} class="stock-brochure stack" id="brochure">
        <nav class="actions no-print" aria-label={t("Brochure")}>
          <SquareWeb.Language.picker />
          <a href={"/homes/#{@home.id}"}>{t("View listing")}</a>
          <a :if={@qr} id="download-qr" class="button" href={@qr} download={"listing-#{@home.id}.png"}>{t(
            "Save QR code"
          )}</a>
          <button class="primary" id="print-brochure" phx-click={JS.dispatch("square:print")}>{t(
            "Print or save PDF"
          )}</button>
        </nav>
        <article class="stack panel">
          <header class="page-head">
            <div class="row">
              <img :if={@brand.logo} class="stock-logo" alt="" src={@brand.logo} />
              <strong>{@brand.name}</strong>
            </div>
            <span>{if @home.transaction == "sale", do: t("For sale"), else: t("For rent")} ·
            <.availability home={@home} today={@today} /></span>
          </header>
          <div class="stock-collage">
            <img
              :for={{photo, i} <- Enum.with_index(Enum.take(@home.photos, 3))}
              src={photo}
              alt={"#{@home.title} · #{i + 1}"}
            />
          </div>
          <div class="page-head">
            <div>
              <h1>{@home.title}</h1>
              <p>
                {@home.area} · {ui_text(@home.property_type)}<span :if={@home.space_type == "room"}> · {t(
                  "Room"
                )}</span>
              </p>
            </div>
            <h2>{Money.format(@home.price)} {unit(@home)}</h2>
          </div>
          <div class="row stock-facts">
            <span :for={fact <- SquareWeb.HomeComponents.facts(@home)}>{fact}</span>
          </div>
          <div :if={@descriptions != []}>
            <nav
              :if={length(@descriptions) > 1}
              class="actions no-print"
              aria-label={t("Description language")}
            >
              <button
                :for={{{label, lang, _}, i} <- Enum.with_index(@descriptions)}
                id={"brochure-language-#{lang}"}
                aria-pressed={if i == 0, do: "true", else: "false"}
                phx-click={
                  JS.set_attribute({"hidden", ""}, to: ".stock-copy")
                  |> JS.remove_attribute("hidden", to: "#stock-copy-#{lang}")
                  |> JS.set_attribute({"aria-pressed", "false"}, to: "#brochure button[aria-pressed]")
                  |> JS.set_attribute({"aria-pressed", "true"})
                }
              >{label}</button>
            </nav>
            <p
              :for={{{_, lang, text}, i} <- Enum.with_index(@descriptions)}
              class="stock-copy"
              lang={lang}
              id={"stock-copy-#{lang}"}
              hidden={i != 0}
            >
              {text}
            </p>
          </div>
          <footer class="page-head">
            <div>
              <strong :if={@agent}>{@agent.name} · {@agent.ren}</strong>
              <p :if={(@agent && @agent.phone) || @brand.phone}>
                {(@agent && @agent.phone) || @brand.phone}
              </p>
              <p>{t("View photos or book a visit")}</p>
              <a href={@url}>{@url}</a>
            </div>
            <img
              :if={@qr}
              id="listing-qr"
              src={@qr}
              width="136"
              height="136"
              alt={t("Scan for listing and viewings")}
            />
          </footer>
        </article>
      </div>
    </Layouts.app>
    """
  end
end
