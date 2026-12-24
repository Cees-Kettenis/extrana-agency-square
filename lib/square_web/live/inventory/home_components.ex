defmodule SquareWeb.HomeComponents do
  use SquareWeb, :html
  alias Square.Money

  def format_date(date), do: local_date(date, "%d %b %Y")
  def unit(%{transaction: "sale"}), do: t("asking price")
  def unit(%{period: period}) when period in ~w(week month year), do: "/ " <> ui_text(period)
  def unit(_), do: ""

  attr :home, :map, required: true
  attr :today, :any, required: true

  def availability(assigns) do
    ~H"""
    <span>{if Date.after?(@home.available_from, @today),
      do: t("Available from %{date}", date: format_date(@home.available_from)),
      else: t("Available now")}</span>
    """
  end

  attr :home, :map, required: true
  attr :today, :any, required: true

  slot :action
  slot :extra

  def home_details(assigns) do
    h = assigns.home

    descriptions =
      Enum.filter(
        [
          {"en", "English", h[:description]},
          {"ms", "Bahasa Melayu", h[:description_ms]},
          {"zh", "中文", h[:description_zh]}
        ],
        fn {_, _, v} -> v not in [nil, ""] end
      )

    preferred = locale()
    descriptions = Enum.sort_by(descriptions, fn {code, _, _} -> code != preferred end)
    assigns = assign(assigns, media: media(h), facts: facts(h), descriptions: descriptions)

    ~H"""
    <section class="sq-home-details">
      <h1>{@home.title}</h1>
      <div class="sq-spec">
        {@home.area} · {ui_text(@home.property_type)} · {if @home.space_type == "room",
          do: t("Room"),
          else: t("Whole home")}
      </div>
      <div class="sq-price-line">
        <div>
          <strong>{Money.format(@home.price)}</strong> {unit(@home)}
          <.availability home={@home} today={@today} />
        </div>
        {render_slot(@action)}
      </div>
      <div class="sq-gallery">
        <img
          :for={{photo, i} <- Enum.with_index(@home.photos)}
          id={"hero-#{i}"}
          class="sq-hero"
          src={photo}
          alt={t("%{title}, photo %{number}", title: @home.title, number: i + 1)}
          hidden={i != 0}
        />
      </div>
      <div :if={length(@home.photos) > 1} class="sq-thumb-row" aria-label={t("Gallery")}>
        <button
          :for={{photo, i} <- Enum.with_index(@home.photos)}
          type="button"
          id={"thumb-#{i}"}
          aria-label={t("Show photo %{number}", number: i + 1)}
          aria-pressed={if i == 0, do: "true", else: "false"}
          phx-click={
            JS.set_attribute({"hidden", ""}, to: ".sq-hero")
            |> JS.remove_attribute("hidden", to: "#hero-#{i}")
            |> JS.set_attribute({"aria-pressed", "false"}, to: ".sq-thumb-row button")
            |> JS.set_attribute({"aria-pressed", "true"})
          }
        >
          <img alt="" src={photo} />
        </button>
      </div>
      <div :if={@media != []} class="actions">
        <a
          :for={{label, url} <- @media}
          class="button"
          href={url}
          rel="noopener noreferrer"
          target="_blank"
        >{label} ↗</a>
      </div>
      <details
        :if={local_panorama?(@home[:panorama_url])}
        class="ds-tour"
        id={"tour-#{@home.id}"}
        phx-hook=".Panorama"
        phx-update="ignore"
        data-src={@home[:panorama_url]}
        data-unavailable={t("The panorama is unavailable.")}
      >
        <summary>{t("Explore in 360°")}</summary>
        <canvas
          width="900"
          height="500"
          tabindex="0"
          aria-label={t("Drag or use arrow keys to look around")}
        ></canvas>
        <small role="status">{t("Drag or use arrow keys to look around.")}</small>
      </details>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".Panorama">
        export default {
          mounted() {
            const canvas = this.el.querySelector("canvas")
            const context = canvas.getContext("2d")
            const photo = new Image()
            const {width:w, height:h} = canvas
            let yaw=0, pitch=0, start, source, width, height
            const frame = context.createImageData(w, h)
            const clamp = (n,min,max) => Math.max(min, Math.min(n, max))

            // Convert each camera ray to a point on the equirectangular image.
            const paint = () => {
              this.pending = null
              if (!source) return
              const sin = Math.sin(pitch), cos = Math.cos(pitch)
              for(let y=0; y<h; y++) {
                const sy = (h/2-y)/(w/2)
                const up = sy*cos+sin, front = cos-sy*sin
                for(let x=0; x<w; x++) {
                  const side = (x-w/2)/(w/2)
                  const a = (yaw+Math.atan2(side, front))/(Math.PI*2)
                  const b = Math.atan2(up, Math.sqrt(front*front+side*side))/Math.PI
                  const i = Math.floor(((a%1+1.5)%1)*width)
                  const j = clamp(Math.floor((0.5-b)*height), 0, height-1)
                  const src = (i+j*width)*4, dest = (x+y*w)*4
                  frame.data[dest] = source[src]
                  frame.data[dest+1] = source[src+1]
                  frame.data[dest+2] = source[src+2]
                  frame.data[dest+3] = 255
                }
              }
              context.putImageData(frame,0,0)
            }
            const move = (dx,dy) => {
              yaw += dx
              pitch = clamp(pitch+dy, -Math.PI/2, Math.PI/2)
              if(!this.pending) this.pending = requestAnimationFrame(paint)
            }
            photo.onload = () => {
              const buffer = document.createElement("canvas")
              width = buffer.width = Math.min(4096,photo.width)
              height = buffer.height = Math.min(2048,photo.height)
              const ctx = buffer.getContext("2d")
              ctx.drawImage(photo,0,0,width,height)
              source = ctx.getImageData(0,0,width,height).data
              paint()
            }
            photo.onerror = () => {
              canvas.hidden = true
              this.el.querySelector("small").textContent = this.el.dataset.unavailable
            }
            this.el.ontoggle = () => {
              if(this.el.open && !photo.src) photo.src = this.el.dataset.src
            }
            canvas.onpointerdown = e => {
              canvas.setPointerCapture(e.pointerId)
              start = e
            }
            canvas.onpointermove = e => {
              if(!start || !canvas.hasPointerCapture(e.pointerId)) return
              move((start.clientX-e.clientX)*2/canvas.clientWidth,(e.clientY-start.clientY)*2/canvas.clientWidth)
              start = e
            }
            canvas.onkeydown = e => {
              const directions = {ArrowLeft:[-0.2,0],ArrowRight:[0.2,0],ArrowUp:[0,0.2],ArrowDown:[0,-0.2]}
              if(directions[e.key]) {
                e.preventDefault()
                move(...directions[e.key])
              }
            }
          },
          destroyed() { cancelAnimationFrame(this.pending) }
        }
      </script>
      <ul :if={@facts != []} class="sq-features">
        <li :for={feature <- @facts}>{feature}</li>
      </ul>
      <div :if={@descriptions != []} class="ds-description">
        <div :if={length(@descriptions) > 1} class="row ds-choose">
          <button
            :for={{{code, name, _}, i} <- Enum.with_index(@descriptions)}
            type="button"
            lang={code}
            aria-pressed={to_string(i == 0)}
            id={"choose-#{code}"}
            aria-controls={"text-#{code}"}
            phx-click={
              JS.set_attribute({"hidden", ""}, to: ".ds-description p")
              |> JS.remove_attribute("hidden", to: "#text-#{code}")
              |> JS.set_attribute({"aria-pressed", "false"}, to: ".ds-description button")
              |> JS.set_attribute({"aria-pressed", "true"})
            }
          >{name}</button>
        </div>
        <p
          :for={{{code, _, text}, i} <- Enum.with_index(@descriptions)}
          hidden={i != 0}
          lang={code}
          id={"text-#{code}"}
        >
          {text}
        </p>
      </div>
      <p :if={@home[:amenities] not in [nil, []]}>
        <strong>{t("Nearby")}</strong> · {Enum.join(@home.amenities, " · ")}
      </p>
      <SquareWeb.ListingMap.area home={@home} />
      {render_slot(@extra)}
    </section>
    """
  end

  defp local_panorama?(value) when is_binary(value),
    do: Regex.match?(~r|^/photos/[A-Za-z0-9_.-]+$|, value)

  defp local_panorama?(_), do: false

  defp media(home) do
    for {label, url} <- [
          {t("Watch video"), home[:video_url]},
          {t("Virtual tour"), home[:tour_url]}
        ],
        is_binary(url),
        {:ok, %URI{scheme: "https", host: host, userinfo: nil}} <- [URI.new(url)],
        is_binary(host) and host != "",
        do: {label, url}
  end

  @doc "Physical details and additional features, once each, for public listing summaries."
  def facts(h) do
    physical = [
      h[:bedrooms] && tn("1 bedroom", "%{count} bedrooms", h.bedrooms),
      h[:bathrooms] && tn("1 bathroom", "%{count} bathrooms", h.bathrooms),
      h[:parking] && tn("1 parking space", "%{count} parking spaces", h.parking),
      h[:floor_area] && t("%{size} sq ft", size: h.floor_area),
      h[:furnishing] && ui_text(h.furnishing),
      h[:tenure] && ui_text(h.tenure)
    ]

    (physical ++ additional_features(h))
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.uniq_by(&String.downcase/1)
  end

  def additional_features(home) do
    labels = [
      {:bedrooms, ~r/^\d+ bedrooms?$/i},
      {:bathrooms, ~r/^\d+ bathrooms?$/i},
      {:parking, ~r/^\d+ parking spaces?$/i},
      {:floor_area, ~r/^[0-9,]+ sq ft$/i},
      {:furnishing, ~r/^(fully |partly |un)?furnished$/i},
      {:tenure, ~r/^(freehold|leasehold)$/i}
    ]

    Enum.reject(home.features, fn feature ->
      Enum.any?(labels, fn {field, regex} ->
        not is_nil(Map.get(home, field)) and Regex.match?(regex, feature)
      end)
    end)
  end
end
