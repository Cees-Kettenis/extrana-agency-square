defmodule SquareWeb.StockComponents do
  use SquareWeb, :html
  alias Square.Stock.Details

  attr :form, :any, required: true
  attr :location, :any, required: true

  def location(assigns) do
    ~H"""
    <div class="location-field">
      <div id="address-match" role="status" aria-live="polite">
        <%= case @location do %>
          <% {:matched, point} -> %>
            <span id="pin-matched">{t("Map pin added near %{name}.", name: place_name(point))}</span>
          <% {:suggested, point} -> %>
            <button type="button" id="use-location" phx-click="use_location">
              {t("Move pin to %{name}", name: place_name(point))}
            </button>
          <% :ambiguous -> %>
            {t("Add a town, state or postcode to narrow the match, or place the pin on the map.")}
          <% :unknown -> %>
            {t("No match in Malaysia. Check the address or place the pin on the map.")}
          <% _ -> %>
        <% end %>
        <small :if={is_tuple(@location)}>
          <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener noreferrer">© OpenStreetMap</a>
          · <a href="/maps/malaysia.tsv.gz" download>{t("Map data")}</a>
        </small>
      </div>
      <details class="stock-extra" id="property-area" phx-mounted={JS.ignore_attributes("open")}>
        <summary>{t("Map and neighbourhood")}</summary>
        <div class="stack">
          <div class="grid">
            <.input
              field={@form[:tenure]}
              type="select"
              label={t("Tenure")}
              options={Enum.map(Details.tenure(), &{ui_text(&1), &1})}
              prompt={t("Not specified")}
            />
            <.input
              field={@form[:amenities]}
              label={t("Nearby places, separated by commas")}
              placeholder={t("School, park, bus stop")}
              maxlength="300"
              phx-debounce="350"
            />
          </div>
          <div class="map-editor">
            <p>{t("Zoom in and tap near the property. Only the approximate area is public.")}</p>
            <SquareWeb.ListingMap.canvas
              id="location-picker"
              mode="edit"
              area={@form[:area].value}
              points={[@form[:latitude].value, @form[:longitude].value]}
            />
            <div class="row map-actions">
              <button type="button" id="clear-pin">{t("Remove pin")}</button>
              <details id="property-coordinates" phx-mounted={JS.ignore_attributes("open")}>
                <summary>{t("Enter coordinates")}</summary>
                <div class="grid">
                  <.input
                    field={@form[:latitude]}
                    type="number"
                    step="any"
                    label={t("Latitude")}
                    min="-90"
                    max="90"
                    phx-debounce="350"
                  />
                  <.input
                    field={@form[:longitude]}
                    type="number"
                    step="any"
                    label={t("Longitude")}
                    min="-180"
                    max="180"
                    phx-debounce="350"
                  />
                </div>
              </details>
            </div>
          </div>
        </div>
      </details>
    </div>
    """
  end

  defp place_name(%{name: name, state: name}), do: name
  defp place_name(point), do: "#{point.name}, #{point.state}"

  attr :form, :any, required: true

  def measurements(assigns) do
    ~H"""
    <div class="grid stock-measures">
      <.input
        field={@form[:bedrooms]}
        label={t("Bedrooms")}
        type="number"
        min="0"
        max="9999"
        phx-debounce="350"
      />
      <.input
        field={@form[:bathrooms]}
        label={t("Bathrooms")}
        type="number"
        min="0"
        max="9999"
        phx-debounce="350"
      />
      <.input
        field={@form[:parking]}
        label={t("Parking spaces")}
        type="number"
        min="0"
        max="9999"
        phx-debounce="350"
      />
      <.input
        field={@form[:floor_area]}
        label={t("Size (sq ft)")}
        type="number"
        min="1"
        max="99999999"
        phx-debounce="350"
      />
      <.input
        field={@form[:furnishing]}
        type="select"
        options={Enum.map(Details.furnishing(), &{ui_text(&1), &1})}
        label={t("Furnishing")}
        prompt={t("Not specified")}
      />
    </div>
    """
  end

  attr :form, :any, required: true

  def copy_fields(assigns) do
    ~H"""
    <.input
      field={@form[:description]}
      type="textarea"
      rows="3"
      label={t("Public description")}
      maxlength="3000"
      phx-debounce="350"
    />
    <details id="listing-translations" class="stock-extra" phx-mounted={JS.ignore_attributes("open")}>
      <summary>{t("Bahasa Malaysia and Chinese descriptions")}</summary>
      <div class="stack">
        <.input
          field={@form[:description_ms]}
          type="textarea"
          rows="3"
          label={t("Bahasa Malaysia")}
          maxlength="3000"
          phx-debounce="350"
        />
        <.input
          field={@form[:description_zh]}
          type="textarea"
          rows="3"
          label={t("Chinese")}
          maxlength="3000"
          phx-debounce="350"
        />
      </div>
    </details>
    """
  end

  attr :form, :any, required: true
  attr :photos, :any, required: true
  attr :options, :list, required: true
  attr :order, :list, required: true

  def gallery(assigns) do
    selected = Enum.filter(List.wrap(assigns.form[:photos].value), &(&1 in assigns.options))
    entries = Map.new(assigns.photos.entries, &{"file:" <> &1.ref, &1})
    keys = ordered(assigns.order, selected, assigns.photos.entries)

    assigns =
      assign(assigns,
        selected: selected,
        cards: Enum.with_index(keys),
        entries: entries,
        unused: assigns.options -- selected,
        first_new: Enum.find(keys, &Map.has_key?(entries, &1))
      )

    ~H"""
    <fieldset id="listing-photos" phx-hook=".ListingPhotos" phx-drop-target={@photos.ref}>
      <legend>{t("Photos")}</legend>
      <label for={@photos.ref} class="muted">{t(
        "Add up to 10 JPEG, PNG or WebP photos, 8 MB each. Drag to reorder. The first is your cover."
      )}</label>
      <div class="stock-upload">
        <.live_file_input upload={@photos} class="sq-photo-input" />
        <button id="use-camera" type="button">{t("Take photo")}</button>
      </div>
      <p :for={reason <- upload_errors(@photos)} class="error" role="alert">{upload_error(reason)}</p>
      <input name="listing[photos][]" type="hidden" value="" />
      <div :if={@cards != []} class="stock-previews">
        <div
          :for={{key, index} <- @cards}
          id={"gallery-entry-#{Base.url_encode64(key, padding: false)}"}
          class="stock-entry"
          draggable="true"
          data-photo={key}
        >
          <span class="stock-position">{if index == 0, do: t("Cover"), else: index + 1}</span>
          <%= if entry = @entries[key] do %>
            <div
              id={if key == @first_new, do: "new-photos", else: "photo-upload-#{entry.ref}"}
              class="sq-upload"
            >
              <.live_img_preview :if={entry.valid?} entry={entry} alt={entry.client_name} />
              <span :if={!entry.valid?}>{entry.client_name}</span>
              <progress
                :if={entry.progress > 0 and entry.progress < 100}
                value={entry.progress}
                max="100"
                aria-label={t("Upload progress")}
              />
              <p :for={reason <- upload_errors(@photos, entry)} class="error" role="alert">
                {upload_error(reason)}
              </p>
              <button
                type="button"
                phx-click="remove_upload"
                phx-value-ref={entry.ref}
                aria-label={t("Remove photo %{number}", number: index + 1)}
              >{t("Remove")}</button>
            </div>
          <% else %>
            <label>
              <img src={key} alt={t("Photo %{number}", number: index + 1)} draggable="false" />
              <span class="stock-keep"><input
                id={"keep-photo-#{index}"}
                name="listing[photos][]"
                type="checkbox"
                checked
                aria-label={t("Keep photo %{number}", number: index + 1)}
                value={key}
              /> {t("Keep photo")}</span>
            </label>
          <% end %>
          <div :if={length(@cards) > 1} class="stock-order">
            <button
              :for={{offset, label, sign} <- [{-1, "earlier", "←"}, {1, "later", "→"}]}
              type="button"
              id={"photo-#{index}-#{label}"}
              phx-click="move_photo"
              phx-value-from={key}
              phx-value-to={index + offset}
              disabled={index + offset < 0 or index + offset >= length(@cards)}
              aria-label={
                if offset < 0,
                  do: t("Move photo %{number} earlier", number: index + 1),
                  else: t("Move photo %{number} later", number: index + 1)
              }
            >{sign}</button>
            <button
              :if={index > 0}
              type="button"
              id={"photo-#{index}-cover"}
              class="stock-cover-button"
              phx-click="move_photo"
              phx-value-from={key}
              phx-value-to="0"
              aria-label={t("Make photo %{number} the cover", number: index + 1)}
            >{t("Set cover")}</button>
          </div>
        </div>
      </div>
      <div :if={@unused != []} class="sq-photo-grid stock-unused">
        <label :for={{url, i} <- Enum.with_index(@unused)}>
          <input
            id={"photo-#{i}"}
            type="checkbox"
            name="listing[photos][]"
            value={url}
            aria-label={t("Add photo %{number}", number: i + 1)}
          />
          <img src={url} alt="" />
        </label>
      </div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".ListingPhotos">
        export default {
          mounted() {
            this.el.querySelector("#use-camera").addEventListener("click", () => {
              const camera = document.createElement("input")
              camera.type = "file"
              camera.accept = "image/*"
              camera.capture = "environment"
              camera.addEventListener("change", () => {
                if (camera.files.length) this.upload("photos", Array.from(camera.files))
              })
              camera.click()
            })
            this.el.addEventListener("dragstart", event => {
              const card = event.target.closest("[data-photo]")
              if (card) event.dataTransfer.setData("application/x-square-photo", card.dataset.photo)
            })
            this.el.addEventListener("dragover", event => {
              if (event.target.closest("[data-photo]")) event.preventDefault()
            })
            this.el.addEventListener("drop", event => {
              const card = event.target.closest("[data-photo]")
              if (!card) return
              event.preventDefault()
              const from = event.dataTransfer.getData("application/x-square-photo")
              const to = [...this.el.querySelectorAll("[data-photo]")].indexOf(card)
              if (from && to >= 0) this.pushEvent("move_photo", {from, to: String(to)})
            })
          }
        }
      </script>
    </fieldset>
    <details id="listing-media" class="stock-extra" phx-mounted={JS.ignore_attributes("open")}>
      <summary>{t("Video and 360° tour")}</summary>
      <div class="stack">
        <.input
          :if={@cards != []}
          field={@form[:panorama]}
          type="select"
          label={t("Panorama photo (360°)")}
          prompt={t("None")}
          options={
            Enum.map(@cards, fn {key, index} -> {t("Photo %{number}", number: index + 1), key} end)
          }
        />
        <small>{t("Select a 2:1 panorama from your photos or link an existing tour.")}</small>
        <div class="grid">
          <.input
            field={@form[:video_url]}
            label={t("Video link")}
            type="url"
            placeholder="https://"
            maxlength="1000"
            phx-debounce="350"
          />
          <.input
            field={@form[:tour_url]}
            label={t("Tour link")}
            type="url"
            placeholder="https://"
            maxlength="1000"
            phx-debounce="350"
          />
        </div>
      </div>
    </details>
    """
  end

  def ordered(order, selected, entries) do
    keys = Enum.reject(selected, &(&1 == "")) ++ Enum.map(entries, &("file:" <> &1.ref))
    Enum.uniq(Enum.filter(order, &(&1 in keys)) ++ keys)
  end

  defp upload_error(:too_large), do: t("Choose a smaller file (8 MB maximum).")
  defp upload_error(:too_many_files), do: t("Choose up to 10 photos.")
  defp upload_error(:not_accepted), do: t("Choose a JPEG, PNG or WebP photo.")
  defp upload_error(_), do: t("Upload failed. Remove this file and try again.")
end
